import Foundation

public struct HTTPResponseData: Sendable, Equatable {
    public let statusCode: Int
    public let body: Data

    public init(statusCode: Int, body: Data) {
        self.statusCode = statusCode
        self.body = body
    }
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponseData
}

public struct URLSessionHTTPTransport: HTTPTransport {
    private let session: URLSession

    public init(timeout: TimeInterval = 1.5) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 1.0
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    public func send(_ request: URLRequest) async throws -> HTTPResponseData {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ScuttleError.llmUnloadFailed("Invalid HTTP response")
        }
        return HTTPResponseData(statusCode: http.statusCode, body: data)
    }
}

public struct OllamaPSResponse: Decodable, Sendable {
    public struct ModelEntry: Decodable, Sendable {
        public struct Details: Decodable, Sendable {
            public let parameter_size: String?
            public let quantization_level: String?
        }

        public let name: String
        public let model: String?
        public let size: UInt64?
        public let size_vram: UInt64?
        public let details: Details?
        public let expires_at: String?
    }

    public let models: [ModelEntry]
}

public struct OllamaClient: Sendable {
    private let transport: HTTPTransport

    public init(transport: HTTPTransport = URLSessionHTTPTransport()) {
        self.transport = transport
    }

    public func fetchRunningModels(baseURL: URL) async -> (models: [LocalLLM], available: Bool) {
        guard LoopbackURLValidator.isValid(baseURL.absoluteString) else {
            return ([], false)
        }
        let endpoint = baseURL.appendingPathComponent("api/ps")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = 1.5

        do {
            let response = try await transport.send(request)
            guard (200..<300).contains(response.statusCode) else {
                return ([], false)
            }
            let decoded = try JSONDecoder().decode(OllamaPSResponse.self, from: response.body)
            let port = baseURL.port.map { UInt16(clamping: $0) } ?? 11434
            let isoFormatter = ISO8601DateFormatter()
            isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

            let models = decoded.models.map { entry -> LocalLLM in
                let footprint = max(entry.size_vram ?? 0, entry.size ?? 0)
                let expires = entry.expires_at.flatMap {
                    isoFormatter.date(from: $0) ?? ISO8601DateFormatter().date(from: $0)
                }
                return LocalLLM(
                    id: "ollama:\(entry.name)",
                    name: entry.name,
                    runtime: .ollama,
                    memoryBytes: footprint,
                    quantization: entry.details?.quantization_level,
                    parameterSize: entry.details?.parameter_size,
                    port: port,
                    pid: nil,
                    canUnloadViaAPI: true,
                    expiresAt: expires
                )
            }
            return (models.sorted { $0.memoryBytes > $1.memoryBytes }, true)
        } catch {
            return ([], false)
        }
    }

    public func unloadModel(name: String, baseURL: URL) async throws {
        guard LoopbackURLValidator.isValid(baseURL.absoluteString) else {
            throw ScuttleError.invalidLoopbackURL(baseURL.absoluteString)
        }

        let generateResult = try await postUnload(
            url: baseURL.appendingPathComponent("api/generate"),
            payload: ["model": name, "keep_alive": 0]
        )
        if (200..<300).contains(generateResult.statusCode) {
            return
        }

        let errorText = String(data: generateResult.body, encoding: .utf8) ?? ""
        let lowerError = errorText.lowercased()
        if generateResult.statusCode == 400 || lowerError.contains("embed") || lowerError.contains("does not support generate") {
            let embedResult = try await postUnload(
                url: baseURL.appendingPathComponent("api/embed"),
                payload: ["model": name, "input": "", "keep_alive": 0]
            )
            if (200..<300).contains(embedResult.statusCode) {
                return
            }
            let embedErr = String(data: embedResult.body, encoding: .utf8) ?? "HTTP \(embedResult.statusCode)"
            throw ScuttleError.llmUnloadFailed(embedErr)
        }

        throw ScuttleError.llmUnloadFailed(errorText.isEmpty ? "HTTP \(generateResult.statusCode)" : errorText)
    }

    private func postUnload(url: URL, payload: [String: Any]) async throws -> HTTPResponseData {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.timeoutInterval = 3.0
        return try await transport.send(request)
    }
}

public enum ProcessLLMDetector {
    public struct DetectedResult: Sendable, Equatable {
        public let models: [LocalLLM]
        public let serverPIDs: Set<Int32>
    }

    public static func detect(
        processes: [ProcessDetails],
        listeningPortsByPID: [Int32: UInt16],
        ollamaAPIAvailable: Bool
    ) -> DetectedResult {
        var models: [LocalLLM] = []
        var serverPIDs: Set<Int32> = []

        for proc in processes {
            let lowerName = proc.name.lowercased()
            let lowerExec = proc.executablePath?.lowercased() ?? ""
            let lowerArgs = proc.arguments.map { $0.lowercased() }

            if lowerName == "ollama" || lowerExec.hasSuffix("/ollama") {
                serverPIDs.insert(proc.pid)
                continue
            }

            if lowerName == "llama-server" || lowerExec.hasSuffix("/llama-server") {
                serverPIDs.insert(proc.pid)
                let footprint = ProcessTreeCalculator.totalFootprint(rootPID: proc.pid, processes: processes)
                let modelName = extractFlagValue(flags: ["-m", "--model", "-a", "--alias"], from: proc.arguments)
                    .map(cleanModelName) ?? "llama-server"
                let port = listeningPortsByPID[proc.pid] ?? extractPort(from: proc.arguments)
                models.append(
                    LocalLLM(
                        id: "llama-server:\(proc.pid)",
                        name: modelName,
                        runtime: .llamaServer,
                        memoryBytes: footprint,
                        port: port,
                        pid: proc.pid,
                        canUnloadViaAPI: false
                    )
                )
                continue
            }

            let isMlxServer = lowerName.contains("mlx_lm") ||
                lowerArgs.contains("mlx_lm.server") ||
                (lowerArgs.contains("mlx_lm") && lowerArgs.contains("server"))
            if isMlxServer {
                serverPIDs.insert(proc.pid)
                let footprint = ProcessTreeCalculator.totalFootprint(rootPID: proc.pid, processes: processes)
                let modelName = extractFlagValue(flags: ["--model"], from: proc.arguments)
                    .map(cleanModelName) ?? "mlx_lm.server"
                let port = listeningPortsByPID[proc.pid] ?? extractPort(from: proc.arguments)
                models.append(
                    LocalLLM(
                        id: "mlx-lm:\(proc.pid)",
                        name: modelName,
                        runtime: .mlxLM,
                        memoryBytes: footprint,
                        port: port,
                        pid: proc.pid,
                        canUnloadViaAPI: false
                    )
                )
                continue
            }

            // Fallback when Ollama HTTP API isn't responding but runner is alive
            let isOllamaRunner = lowerName.contains("ollama_llama_server") ||
                (lowerExec.contains("ollama") && lowerArgs.contains("runner"))
            if isOllamaRunner {
                serverPIDs.insert(proc.pid)
                if !ollamaAPIAvailable {
                    let footprint = ProcessTreeCalculator.totalFootprint(rootPID: proc.pid, processes: processes)
                    models.append(
                        LocalLLM(
                            id: "ollama-runner:\(proc.pid)",
                            name: "ollama-runner",
                            runtime: .ollama,
                            memoryBytes: footprint,
                            port: listeningPortsByPID[proc.pid],
                            pid: proc.pid,
                            canUnloadViaAPI: false
                        )
                    )
                }
            }
        }

        return DetectedResult(
            models: models.sorted { $0.memoryBytes > $1.memoryBytes },
            serverPIDs: serverPIDs
        )
    }

    public static func extractFlagValue(flags: [String], from arguments: [String]) -> String? {
        for (idx, arg) in arguments.enumerated() {
            for flag in flags {
                if arg == flag, idx + 1 < arguments.count {
                    return arguments[idx + 1]
                }
                let prefix = "\(flag)="
                if arg.hasPrefix(prefix) {
                    return String(arg.dropFirst(prefix.count))
                }
            }
        }
        return nil
    }

    public static func extractPort(from arguments: [String]) -> UInt16? {
        guard let raw = extractFlagValue(flags: ["--port", "-p"], from: arguments) else {
            return nil
        }
        return UInt16(raw)
    }

    public static func cleanModelName(_ raw: String) -> String {
        let filename = URL(fileURLWithPath: raw).lastPathComponent
        if filename.lowercased().hasSuffix(".gguf") {
            return String(filename.dropLast(5))
        }
        return filename.isEmpty ? raw : filename
    }
}

public struct CompositeLLMCollector: LLMCollecting {
    private let ollamaClient: OllamaClient
    private let inspector: LibprocProcessInspector
    private let portCollector: PortCollecting
    private let signaler: ProcessSignaling

    public init(
        ollamaClient: OllamaClient = OllamaClient(),
        inspector: LibprocProcessInspector = LibprocProcessInspector(),
        portCollector: PortCollecting = LibprocPortCollector(),
        signaler: ProcessSignaling = POSIXProcessSignaler()
    ) {
        self.ollamaClient = ollamaClient
        self.inspector = inspector
        self.portCollector = portCollector
        self.signaler = signaler
    }

    public func collectLLMs(ollamaBaseURL: URL) async -> LLMCollectionResult {
        async let ollamaTask = ollamaClient.fetchRunningModels(baseURL: ollamaBaseURL)
        async let portsTask = portCollector.collectListeningPorts()

        let processes = inspector.listAllProcesses(includeArguments: true)
        let (ollamaModels, ollamaAvailable) = await ollamaTask
        let listeningPorts = await portsTask

        var portByPID: [Int32: UInt16] = [:]
        for item in listeningPorts where portByPID[item.pid] == nil {
            portByPID[item.pid] = item.port
        }

        let detected = ProcessLLMDetector.detect(
            processes: processes,
            listeningPortsByPID: portByPID,
            ollamaAPIAvailable: ollamaAvailable
        )

        let combined = (ollamaModels + detected.models).sorted { $0.memoryBytes > $1.memoryBytes }
        return LLMCollectionResult(
            models: combined,
            serverPIDs: detected.serverPIDs,
            ollamaAvailable: ollamaAvailable
        )
    }

    public func unloadOllamaModel(name: String, ollamaBaseURL: URL) async throws {
        try await ollamaClient.unloadModel(name: name, baseURL: ollamaBaseURL)
    }

    public func stopLLMServer(pid: Int32, force: Bool) throws {
        if force {
            try signaler.forceKill(pid: pid, executablePath: nil, processName: nil)
        } else {
            try signaler.terminate(pid: pid, executablePath: nil, processName: nil)
        }
    }
}
