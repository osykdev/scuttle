import Foundation

public struct ScuttleCoordinator: Sendable {
    public let memoryCollector: MemoryCollecting
    public let memoryHogCollector: MemoryHogCollecting
    public let llmCollector: LLMCollecting
    public let portCollector: PortCollecting
    public let containerCollector: ContainerCollecting
    public let processSignaler: ProcessSignaling

    public init(
        memoryCollector: MemoryCollecting = MachMemoryCollector(),
        memoryHogCollector: MemoryHogCollecting = LibprocMemoryHogCollector(),
        llmCollector: LLMCollecting = CompositeLLMCollector(),
        portCollector: PortCollecting = LibprocPortCollector(),
        containerCollector: ContainerCollecting = UnixSocketDockerCollector(),
        processSignaler: ProcessSignaling = POSIXProcessSignaler()
    ) {
        self.memoryCollector = memoryCollector
        self.memoryHogCollector = memoryHogCollector
        self.llmCollector = llmCollector
        self.portCollector = portCollector
        self.containerCollector = containerCollector
        self.processSignaler = processSignaler
    }

    public func collectMemoryOnly() async -> MemorySnapshot {
        await memoryCollector.collectMemory()
    }

    public func collectFullSnapshot(settings: ScuttleSettings) async -> ScuttleSnapshot {
        let ollamaURL = LoopbackURLValidator.validate(settings.ollamaHostURL)
            ?? URL(string: ScuttleSettings.defaultOllamaHostURL)!
        let customSocket = settings.customDockerSocketPath.trimmingCharacters(in: .whitespacesAndNewlines)

        async let memory = memoryCollector.collectMemory()
        async let memoryHogs = memoryHogCollector.collectTopMemoryHogs(limit: 5)
        async let llmResult = llmCollector.collectLLMs(ollamaBaseURL: ollamaURL)
        async let rawPorts = portCollector.collectListeningPorts()
        async let containerResult = containerCollector.collectContainers(
            customSocketPath: customSocket.isEmpty ? nil : customSocket
        )

        let resolvedMemory = await memory
        let resolvedHogs = await memoryHogs
        let resolvedLLM = await llmResult
        let resolvedRawPorts = await rawPorts
        let resolvedContainers = await containerResult

        let reconciledPorts = SnapshotReconciler.reconcilePorts(
            rawPorts: resolvedRawPorts,
            llmResult: resolvedLLM,
            ignoredPorts: Set(settings.ignoredPorts)
        )

        return ScuttleSnapshot(
            timestamp: Date(),
            memory: resolvedMemory,
            topMemoryHogs: resolvedHogs,
            llmResult: resolvedLLM,
            ports: reconciledPorts,
            containerResult: resolvedContainers
        )
    }

    public func unloadModel(_ model: LocalLLM, settings: ScuttleSettings) async throws {
        if model.canUnloadViaAPI {
            guard let url = LoopbackURLValidator.validate(settings.ollamaHostURL) else {
                throw ScuttleError.invalidLoopbackURL(settings.ollamaHostURL)
            }
            try await llmCollector.unloadOllamaModel(name: model.name, ollamaBaseURL: url)
        } else if let pid = model.pid {
            try llmCollector.stopLLMServer(pid: pid, force: false)
        }
    }

    public func forceStopLLMServer(_ model: LocalLLM) throws {
        guard let pid = model.pid else { return }
        try llmCollector.stopLLMServer(pid: pid, force: true)
    }

    /// Safely unloads ONLY non-destructive API-managed models (Ollama `keep_alive: 0`).
    /// Never terminates standalone CLI server processes in bulk.
    public func unloadAllAPIModels(from models: [LocalLLM], settings: ScuttleSettings) async throws -> (count: Int, freedBytes: UInt64) {
        guard let url = LoopbackURLValidator.validate(settings.ollamaHostURL) else {
            throw ScuttleError.invalidLoopbackURL(settings.ollamaHostURL)
        }
        let targets = models.filter(\.canUnloadViaAPI)
        var unloadedCount = 0
        var freedBytes: UInt64 = 0
        var lastError: Error?

        for model in targets {
            do {
                try await llmCollector.unloadOllamaModel(name: model.name, ollamaBaseURL: url)
                unloadedCount += 1
                freedBytes &+= model.memoryBytes
            } catch {
                lastError = error
            }
        }
        if unloadedCount == 0, let lastError {
            throw lastError
        }
        return (unloadedCount, freedBytes)
    }

    public func terminatePort(_ port: ListeningPort, force: Bool = false) throws {
        if port.isProtected {
            throw ScuttleError.protectedProcess(port.pid)
        }
        if force {
            try processSignaler.forceKill(pid: port.pid, executablePath: port.executablePath, processName: port.processName)
        } else {
            try processSignaler.terminate(pid: port.pid, executablePath: port.executablePath, processName: port.processName)
        }
    }

    public func pruneDeadContainers(_ containers: [ContainerInfo], socketPath: String) async -> Int {
        var removed = 0
        for container in containers where container.isDeadOrStopped {
            if (try? await containerCollector.removeContainer(id: container.id, force: false, socketPath: socketPath)) != nil {
                removed += 1
            }
        }
        return removed
    }

    public func stopWorkspace(_ workspace: ProjectWorkspace, socketPath: String?) async -> (portsStopped: Int, containersStopped: Int) {
        var stoppedPIDs: Set<Int32> = []
        for port in workspace.ports where !port.isProtected {
            guard stoppedPIDs.insert(port.pid).inserted else { continue }
            _ = try? terminatePort(port, force: false)
        }

        var stoppedContainers = 0
        if let socketPath {
            for container in workspace.containers where container.state.isRunning {
                if (try? await containerCollector.stopContainer(id: container.id, socketPath: socketPath)) != nil {
                    stoppedContainers += 1
                }
            }
        }
        return (stoppedPIDs.count, stoppedContainers)
    }
}
