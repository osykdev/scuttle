import Foundation

public struct DiscoveredDockerSocket: Sendable, Equatable {
    public let path: String
    public let runtime: ContainerRuntimeKind

    public init(path: String, runtime: ContainerRuntimeKind) {
        self.path = path
        self.runtime = runtime
    }
}

public enum DockerSocketDiscovery {
    public static func candidateSockets(
        customSocketPath: String?,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> [DiscoveredDockerSocket] {
        var candidates: [DiscoveredDockerSocket] = []

        if let custom = customSocketPath?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            let expanded = (custom as NSString).expandingTildeInPath
            candidates.append(DiscoveredDockerSocket(path: expanded, runtime: .custom))
        }

        if let dockerHost = environment["DOCKER_HOST"], dockerHost.hasPrefix("unix://") {
            let path = String(dockerHost.dropFirst("unix://".count))
            if !path.isEmpty {
                candidates.append(DiscoveredDockerSocket(path: path, runtime: inferRuntime(for: path)))
            }
        }

        candidates.append(contentsOf: [
            DiscoveredDockerSocket(path: "\(homeDirectory)/.orbstack/run/docker.sock", runtime: .orbStack),
            DiscoveredDockerSocket(path: "/var/run/docker.sock", runtime: .dockerDesktop),
            DiscoveredDockerSocket(path: "\(homeDirectory)/.docker/run/docker.sock", runtime: .dockerDesktop),
            DiscoveredDockerSocket(path: "\(homeDirectory)/.colima/default/docker.sock", runtime: .colima)
        ])

        var seen: Set<String> = []
        return candidates.filter { seen.insert($0.path).inserted }
    }

    public static func discoverFirstExisting(
        customSocketPath: String?,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> DiscoveredDockerSocket? {
        candidateSockets(
            customSocketPath: customSocketPath,
            environment: environment,
            homeDirectory: homeDirectory
        ).first { fileExists($0.path) }
    }

    public static func inferRuntime(for path: String) -> ContainerRuntimeKind {
        let lower = path.lowercased()
        if lower.contains("orbstack") { return .orbStack }
        if lower.contains("colima") { return .colima }
        if lower.contains("docker") { return .dockerDesktop }
        return .custom
    }
}

public enum DockerLogDemuxer {
    /// Strips Docker's 8-byte multiplexed stream header (`[stream_type, 0, 0, 0, size_be32]`)
    /// when present; falls back cleanly to plain UTF-8 for TTY containers.
    public static func decode(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }

        if isMultiplexedStream(data) {
            var output = Data()
            var offset = data.startIndex
            while offset + 8 <= data.endIndex {
                let b0 = data[offset]
                let b1 = data[offset + 1]
                let b2 = data[offset + 2]
                let b3 = data[offset + 3]
                guard (b0 == 0 || b0 == 1 || b0 == 2) && b1 == 0 && b2 == 0 && b3 == 0 else {
                    // Fallback to plain text if framing diverges unexpectedly
                    return String(decoding: data, as: UTF8.self)
                }

                let size =
                    (Int(data[offset + 4]) << 24) |
                    (Int(data[offset + 5]) << 16) |
                    (Int(data[offset + 6]) << 8) |
                    Int(data[offset + 7])

                let payloadStart = offset + 8
                let payloadEnd = min(payloadStart + size, data.endIndex)
                if payloadStart < payloadEnd {
                    output.append(data[payloadStart..<payloadEnd])
                }
                offset = payloadEnd
            }
            return String(decoding: output, as: UTF8.self)
        }

        return String(decoding: data, as: UTF8.self)
    }

    private static func isMultiplexedStream(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        let s = data.startIndex
        let b0 = data[s]
        guard (b0 == 0 || b0 == 1 || b0 == 2),
              data[s + 1] == 0,
              data[s + 2] == 0,
              data[s + 3] == 0 else {
            return false
        }
        let firstSize =
            (Int(data[s + 4]) << 24) |
            (Int(data[s + 5]) << 16) |
            (Int(data[s + 6]) << 8) |
            Int(data[s + 7])
        return firstSize > 0 && (8 + firstSize) <= data.count
    }
}

private struct DockerStatsDTO: Decodable {
    struct MemoryStats: Decodable {
        struct DetailStats: Decodable {
            let inactive_file: UInt64?
            let total_inactive_file: UInt64?
            let cache: UInt64?
        }

        let usage: UInt64?
        let limit: UInt64?
        let stats: DetailStats?
    }

    let memory_stats: MemoryStats?
}

public enum DockerMemoryStatsParser {
    /// Computes container resident memory matching Docker CLI (`usage - inactive_file` on cgroup v2,
    /// falling back to `usage - cache` on cgroup v1).
    public static func parse(_ data: Data) -> (usedBytes: UInt64, limitBytes: UInt64?)? {
        guard let dto = try? JSONDecoder().decode(DockerStatsDTO.self, from: data),
              let mem = dto.memory_stats,
              let usage = mem.usage else {
            return nil
        }
        let reclaimableCache = mem.stats?.inactive_file
            ?? mem.stats?.total_inactive_file
            ?? mem.stats?.cache
            ?? 0
        let used = usage > reclaimableCache ? (usage - reclaimableCache) : usage
        return (used, mem.limit)
    }
}

private struct DockerContainerDTO: Decodable {
    struct PortDTO: Decodable {
        let IP: String?
        let PrivatePort: UInt16
        let PublicPort: UInt16?
        let `Type`: String?
    }

    let Id: String
    let Names: [String]?
    let Image: String
    let State: String
    let Status: String?
    let Created: Int64?
    let Ports: [PortDTO]?
    let Labels: [String: String]?
}

public struct UnixSocketDockerCollector: ContainerCollecting {
    private let transport: UnixSocketTransport
    private let maxStoppedContainers: Int

    public init(
        transport: UnixSocketTransport = POSIXUnixSocketHTTPClient(),
        maxStoppedContainers: Int = 50
    ) {
        self.transport = transport
        self.maxStoppedContainers = maxStoppedContainers
    }

    public func collectContainers(customSocketPath: String?) async -> ContainerCollectionResult {
        guard let socket = DockerSocketDiscovery.discoverFirstExisting(customSocketPath: customSocketPath) else {
            return .empty
        }

        do {
            let response = try await transport.request(
                socketPath: socket.path,
                method: "GET",
                path: "/containers/json?all=true",
                timeoutSeconds: 2
            )
            guard (200..<300).contains(response.statusCode) else {
                return ContainerCollectionResult(
                    runtime: socket.runtime,
                    socketPath: socket.path,
                    containers: [],
                    isAvailable: false
                )
            }

            let dtos = try JSONDecoder().decode([DockerContainerDTO].self, from: response.body)
            let mapped = dtos.map { dto -> ContainerInfo in
                let rawName = dto.Names?.first ?? String(dto.Id.prefix(12))
                let cleanName = rawName.hasPrefix("/") ? String(rawName.dropFirst()) : rawName
                let state = ContainerState(dockerState: dto.State)

                var seenHostPorts: Set<UInt16> = []
                let ports: [ContainerPortMapping] = (dto.Ports ?? []).compactMap { p in
                    guard let hostPort = p.PublicPort, hostPort > 0 else { return nil }
                    guard seenHostPorts.insert(hostPort).inserted else { return nil }
                    return ContainerPortMapping(
                        hostIP: p.IP,
                        hostPort: hostPort,
                        containerPort: p.PrivatePort,
                        protocolName: p.Type ?? "tcp"
                    )
                }.sorted { $0.hostPort < $1.hostPort }

                return ContainerInfo(
                    id: dto.Id,
                    name: cleanName,
                    image: dto.Image,
                    state: state,
                    statusText: dto.Status ?? dto.State,
                    ports: ports,
                    createdTimestamp: dto.Created ?? 0,
                    composeProject: dto.Labels?["com.docker.compose.project"]
                )
            }

            let running = mapped
                .filter(\.state.isRunning)
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            let stopped = mapped
                .filter { !$0.state.isRunning }
                .sorted { $0.createdTimestamp > $1.createdTimestamp }
                .prefix(maxStoppedContainers)

            let enrichedRunning = await fetchMemoryStatsForRunning(
                containers: running,
                socketPath: socket.path
            )

            return ContainerCollectionResult(
                runtime: socket.runtime,
                socketPath: socket.path,
                containers: enrichedRunning + stopped,
                isAvailable: true
            )
        } catch {
            return ContainerCollectionResult(
                runtime: socket.runtime,
                socketPath: socket.path,
                containers: [],
                isAvailable: false
            )
        }
    }

    public func startContainer(id: String, socketPath: String) async throws {
        try await performAction(path: "/containers/\(escapedID(id))/start", socketPath: socketPath)
    }

    public func stopContainer(id: String, socketPath: String) async throws {
        try await performAction(path: "/containers/\(escapedID(id))/stop?t=5", socketPath: socketPath)
    }

    public func restartContainer(id: String, socketPath: String) async throws {
        try await performAction(path: "/containers/\(escapedID(id))/restart?t=5", socketPath: socketPath)
    }

    public func removeContainer(id: String, force: Bool = false, socketPath: String) async throws {
        let query = force ? "?force=true" : ""
        let response = try await transport.request(
            socketPath: socketPath,
            method: "DELETE",
            path: "/containers/\(escapedID(id))\(query)",
            timeoutSeconds: 8
        )
        // 204 No Content on success, 404 if already removed
        guard (200..<300).contains(response.statusCode) || response.statusCode == 404 else {
            let msg = String(data: response.body, encoding: .utf8) ?? ""
            throw ScuttleError.dockerRequestFailed(statusCode: response.statusCode, message: msg)
        }
    }

    public func fetchContainerLogs(id: String, tail: Int = 100, socketPath: String) async throws -> String {
        let clampedTail = max(1, min(tail, 1000))
        let response = try await transport.request(
            socketPath: socketPath,
            method: "GET",
            path: "/containers/\(escapedID(id))/logs?stdout=true&stderr=true&tail=\(clampedTail)",
            timeoutSeconds: 3
        )
        guard (200..<300).contains(response.statusCode) else {
            let msg = String(data: response.body, encoding: .utf8) ?? ""
            throw ScuttleError.dockerRequestFailed(statusCode: response.statusCode, message: msg)
        }
        return DockerLogDemuxer.decode(response.body)
    }

    private func fetchMemoryStatsForRunning(
        containers: [ContainerInfo],
        socketPath: String
    ) async -> [ContainerInfo] {
        guard !containers.isEmpty else { return [] }
        let statsTargets = Set(containers.prefix(12).map(\.id))

        let statsByID = await withTaskGroup(
            of: (String, UInt64, UInt64?)?.self,
            returning: [String: (UInt64, UInt64?)].self
        ) { group in
            for container in containers where statsTargets.contains(container.id) {
                let id = container.id
                let path = "/containers/\(escapedID(id))/stats?stream=false&one-shot=true"
                group.addTask { [transport] in
                    guard let resp = try? await transport.request(
                        socketPath: socketPath,
                        method: "GET",
                        path: path,
                        timeoutSeconds: 2
                    ),
                    (200..<300).contains(resp.statusCode),
                    let parsed = DockerMemoryStatsParser.parse(resp.body) else {
                        return nil
                    }
                    return (id, parsed.usedBytes, parsed.limitBytes)
                }
            }

            var result: [String: (UInt64, UInt64?)] = [:]
            for await entry in group {
                if let (id, used, limit) = entry {
                    result[id] = (used, limit)
                }
            }
            return result
        }

        return containers.map { container in
            guard let stats = statsByID[container.id] else { return container }
            return container.withMemoryStats(memoryBytes: stats.0, memoryLimitBytes: stats.1)
        }
    }

    private func performAction(path: String, socketPath: String) async throws {
        let response = try await transport.request(
            socketPath: socketPath,
            method: "POST",
            path: path,
            timeoutSeconds: 8
        )
        // Docker returns 204 No Content on success, 304 Not Modified if already started/stopped
        guard (200..<300).contains(response.statusCode) || response.statusCode == 304 else {
            let msg = String(data: response.body, encoding: .utf8) ?? ""
            throw ScuttleError.dockerRequestFailed(statusCode: response.statusCode, message: msg)
        }
    }

    private func escapedID(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
    }
}
