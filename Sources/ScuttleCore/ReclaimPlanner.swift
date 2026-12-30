import Foundation

// MARK: - Scuttle One-Click Reclaim Plan

public enum ReclaimCategory: String, CaseIterable, Hashable, Sendable, Identifiable {
    case unloadOllamaLLMs
    case stopOrphanServers
    case pruneDeadMCPContainers
    case pruneDeadOtherContainers
    case stopActiveDevServers
    case stopRunningContainers

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .unloadOllamaLLMs: return "Unload Local LLMs"
        case .stopOrphanServers: return "Stop Orphan Dev Servers"
        case .pruneDeadMCPContainers: return "Prune Dead MCP Containers"
        case .pruneDeadOtherContainers: return "Prune Stopped Containers"
        case .stopActiveDevServers: return "Stop Active Dev Servers"
        case .stopRunningContainers: return "Stop Running Containers"
        }
    }

    public var isSafeDefault: Bool {
        switch self {
        case .unloadOllamaLLMs, .stopOrphanServers, .pruneDeadMCPContainers:
            return true
        case .pruneDeadOtherContainers, .stopActiveDevServers, .stopRunningContainers:
            return false
        }
    }
}

public struct ReclaimPlan: Sendable, Equatable {
    public let ollamaModels: [LocalLLM]
    public let orphanPorts: [ListeningPort]
    public let activeDevPorts: [ListeningPort]
    public let deadMCPContainers: [ContainerInfo]
    public let deadOtherContainers: [ContainerInfo]
    public let runningContainers: [ContainerInfo]

    public init(snapshot: ScuttleSnapshot) {
        self.ollamaModels = snapshot.llmResult.apiUnloadableModels
        let visibleDev = SnapshotReconciler.visiblePorts(from: snapshot.ports, filterMode: .devOnly)
            .filter { !$0.isProtected }
        self.orphanPorts = visibleDev.filter(\.isOrphan)
        self.activeDevPorts = visibleDev.filter { !$0.isOrphan }
        let allDead = snapshot.containerResult.containers.filter(\.isDeadOrStopped)
        self.deadMCPContainers = allDead.filter(\.isMCPContainer)
        self.deadOtherContainers = allDead.filter { !$0.isMCPContainer }
        self.runningContainers = snapshot.containerResult.containers.filter(\.state.isRunning)
    }

    public var deadContainers: [ContainerInfo] {
        deadMCPContainers + deadOtherContainers
    }

    public var ollamaBytes: UInt64 {
        ollamaModels.reduce(0) { $0 &+ $1.memoryBytes }
    }

    public var orphanBytes: UInt64 {
        Self.uniquePIDMemory(orphanPorts)
    }

    public var activeDevBytes: UInt64 {
        Self.uniquePIDMemory(activeDevPorts)
    }

    public var runningContainerBytes: UInt64 {
        runningContainers.compactMap(\.memoryBytes).reduce(0, &+)
    }

    public var mcpDeadCount: Int {
        deadMCPContainers.count
    }

    public var otherDeadCount: Int {
        deadOtherContainers.count
    }

    public var availableCategories: [ReclaimCategory] {
        ReclaimCategory.allCases.filter { count(for: $0) > 0 }
    }

    public var defaultSelection: Set<ReclaimCategory> {
        Set(availableCategories.filter(\.isSafeDefault))
    }

    public var hasAnyActionableItems: Bool {
        !availableCategories.isEmpty
    }

    public var safeReclaimBytes: UInt64 {
        ollamaBytes &+ orphanBytes
    }

    public func count(for category: ReclaimCategory) -> Int {
        switch category {
        case .unloadOllamaLLMs: return ollamaModels.count
        case .stopOrphanServers: return Set(orphanPorts.map(\.pid)).count
        case .pruneDeadMCPContainers: return deadMCPContainers.count
        case .pruneDeadOtherContainers: return deadOtherContainers.count
        case .stopActiveDevServers: return Set(activeDevPorts.map(\.pid)).count
        case .stopRunningContainers: return runningContainers.count
        }
    }

    public func bytes(for category: ReclaimCategory) -> UInt64 {
        switch category {
        case .unloadOllamaLLMs: return ollamaBytes
        case .stopOrphanServers: return orphanBytes
        case .pruneDeadMCPContainers, .pruneDeadOtherContainers: return 0
        case .stopActiveDevServers: return activeDevBytes
        case .stopRunningContainers: return runningContainerBytes
        }
    }

    public func estimatedBytes(for selection: Set<ReclaimCategory>) -> UInt64 {
        selection.reduce(0) { $0 &+ bytes(for: $1) }
    }

    public static func uniquePIDMemory(_ ports: [ListeningPort]) -> UInt64 {
        var seen: Set<Int32> = []
        var total: UInt64 = 0
        for port in ports where seen.insert(port.pid).inserted {
            total &+= port.memoryBytes
        }
        return total
    }
}

// MARK: - Active Memory Pressure Prescription

public enum PrescriptionAction: Sendable, Equatable {
    case unloadOllamaModels
    case stopPort(ListeningPort)
    case stopRunningContainers
    case pruneDeadMCPContainers
    case pruneDeadOtherContainers
}

public struct MemoryPrescription: Sendable, Equatable {
    public let headline: String
    public let actionLabel: String
    public let action: PrescriptionAction

    public init(headline: String, actionLabel: String, action: PrescriptionAction) {
        self.headline = headline
        self.actionLabel = actionLabel
        self.action = action
    }

    public static func diagnose(snapshot: ScuttleSnapshot) -> MemoryPrescription? {
        let plan = ReclaimPlan(snapshot: snapshot)
        let mem = snapshot.memory
        let highSwap = mem.swapUsedBytes >= 4_294_967_296 // 4 GiB
        let elevated = mem.pressure != .normal || highSwap
        let swapPrefix = highSwap ? "Swap \(ByteFormatting.compactMemory(mem.swapUsedBytes))" : "Memory \(mem.pressure.label)"

        // 1. Highest leverage: Loaded Ollama models (>= 512 MiB) when under pressure or >= 4 GiB anytime
        if plan.ollamaBytes >= 536_870_912 && (elevated || plan.ollamaBytes >= 4_294_967_296) {
            return MemoryPrescription(
                headline: "\(swapPrefix) · \(plan.ollamaModels.count) LLM holding \(ByteFormatting.compactMemory(plan.ollamaBytes))",
                actionLabel: "Unload \(ByteFormatting.compactMemory(plan.ollamaBytes))",
                action: .unloadOllamaModels
            )
        }

        // 2. Orphan dev server holding >= 256 MiB (even if pressure is normal!)
        if let topOrphan = plan.orphanPorts.max(by: { $0.memoryBytes < $1.memoryBytes }),
           topOrphan.memoryBytes >= 268_435_456 {
            return MemoryPrescription(
                headline: "Orphan \(topOrphan.processName) :\(topOrphan.port) holding \(ByteFormatting.compactMemory(topOrphan.memoryBytes))",
                actionLabel: "Stop",
                action: .stopPort(topOrphan)
            )
        }

        // 3. Elevated memory pressure: largest active dev server >= 512 MiB
        if elevated,
           let topDev = plan.activeDevPorts.max(by: { $0.memoryBytes < $1.memoryBytes }),
           topDev.memoryBytes >= 536_870_912 {
            return MemoryPrescription(
                headline: "\(swapPrefix) · \(topDev.processName) :\(topDev.port) using \(ByteFormatting.compactMemory(topDev.memoryBytes))",
                actionLabel: "Stop",
                action: .stopPort(topDev)
            )
        }

        // 4. Elevated memory pressure: running containers >= 512 MiB
        if elevated && plan.runningContainerBytes >= 536_870_912 {
            return MemoryPrescription(
                headline: "\(swapPrefix) · \(plan.runningContainers.count) containers using \(ByteFormatting.compactMemory(plan.runningContainerBytes))",
                actionLabel: "Stop All",
                action: .stopRunningContainers
            )
        }

        // 5. Dead MCP container buildup (>= 3 dead MCP containers)
        if plan.mcpDeadCount >= 3 {
            return MemoryPrescription(
                headline: "\(plan.mcpDeadCount) dead MCP containers lingering",
                actionLabel: "Prune \(plan.mcpDeadCount) MCP",
                action: .pruneDeadMCPContainers
            )
        }

        // 6. Regular stopped container buildup (>= 5 stopped containers)
        if plan.otherDeadCount >= 5 {
            return MemoryPrescription(
                headline: "\(plan.otherDeadCount) stopped containers lingering",
                actionLabel: "Prune \(plan.otherDeadCount)",
                action: .pruneDeadOtherContainers
            )
        }

        return nil
    }
}

// MARK: - Project-Centric Workspace Grouping

public struct ProjectWorkspace: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let rootPath: String?
    public let isStandalone: Bool
    public let ports: [ListeningPort]
    public let containers: [ContainerInfo]

    public init(
        id: String,
        name: String,
        rootPath: String?,
        isStandalone: Bool,
        ports: [ListeningPort],
        containers: [ContainerInfo]
    ) {
        self.id = id
        self.name = name
        self.rootPath = rootPath
        self.isStandalone = isStandalone
        self.ports = ports
        self.containers = containers
    }

    public var memberSummary: String {
        let servers = Set(ports.map(\.pid)).count
        var parts: [String] = []
        if servers > 0 { parts.append("\(servers) server\(servers == 1 ? "" : "s")") }
        if !containers.isEmpty { parts.append("\(containers.count) container\(containers.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    public var totalMemoryBytes: UInt64 {
        let portMem = ReclaimPlan.uniquePIDMemory(ports)
        let ctrMem = containers.compactMap(\.memoryBytes).reduce(0, &+)
        return portMem &+ ctrMem
    }

    public var hasOrphans: Bool {
        ports.contains(where: \.isOrphan)
    }

    public var stoppableCount: Int {
        let pids = Set(ports.filter { !$0.isProtected }.map(\.pid)).count
        let running = containers.filter(\.state.isRunning).count
        return pids + running
    }
}

public enum WorkspaceGrouper {
    public static func group(
        ports: [ListeningPort],
        containers: [ContainerInfo]
    ) -> [ProjectWorkspace] {
        struct Bucket {
            var name: String
            var rootPath: String?
            var isStandalone: Bool
            var ports: [ListeningPort]
            var containers: [ContainerInfo]
        }

        var buckets: [String: Bucket] = [:]
        let devPorts = SnapshotReconciler.visiblePorts(from: ports, filterMode: .devOnly)

        for port in devPorts {
            let projectName = port.projectName
            let key = projectName.map { "proj:\($0.lowercased())" } ?? "standalone"
            let displayName = projectName ?? "Standalone"
            let isStandalone = (projectName == nil)

            if var existing = buckets[key] {
                existing.ports.append(port)
                if existing.rootPath == nil { existing.rootPath = port.workingDirectory }
                buckets[key] = existing
            } else {
                buckets[key] = Bucket(
                    name: displayName,
                    rootPath: port.workingDirectory,
                    isStandalone: isStandalone,
                    ports: [port],
                    containers: []
                )
            }
        }

        // Only include running containers (plus compose-tagged containers) in Workspaces view
        for container in containers where container.state.isRunning {
            let projectName = container.composeProject?.trimmingCharacters(in: .whitespacesAndNewlines)
            let validProject = (projectName?.isEmpty == false) ? projectName : nil
            let key = validProject.map { "proj:\($0.lowercased())" } ?? "standalone"
            let displayName = validProject ?? "Standalone"
            let isStandalone = (validProject == nil)

            if var existing = buckets[key] {
                existing.containers.append(container)
                buckets[key] = existing
            } else {
                buckets[key] = Bucket(
                    name: displayName,
                    rootPath: nil,
                    isStandalone: isStandalone,
                    ports: [],
                    containers: [container]
                )
            }
        }

        return buckets.map { key, b in
            ProjectWorkspace(
                id: key,
                name: b.name,
                rootPath: b.rootPath,
                isStandalone: b.isStandalone,
                ports: b.ports.sorted { $0.port < $1.port },
                containers: b.containers.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            )
        }
        .sorted { lhs, rhs in
            if lhs.isStandalone != rhs.isStandalone {
                return !lhs.isStandalone
            }
            if lhs.totalMemoryBytes != rhs.totalMemoryBytes {
                return lhs.totalMemoryBytes > rhs.totalMemoryBytes
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}
