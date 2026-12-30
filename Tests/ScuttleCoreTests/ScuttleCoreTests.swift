import Darwin
import Foundation
import Testing
@testable import ScuttleCore

// MARK: - Memory Tests

@Test("MemoryCalculator matches Activity Monitor formula and kernel pressure levels")
func testMemoryCalculator() {
    let pageSize: UInt64 = 16_384
    let gibPages: UInt64 = 65_536 // 65,536 * 16 KiB = 1 GiB

    let input = MachMemoryStatsInput(
        totalBytes: 36 * gibPages * pageSize,
        pageSize: pageSize,
        internalPages: 12 * gibPages,
        purgeablePages: 2 * gibPages,
        wiredPages: 5 * gibPages,
        compressedPages: 3 * gibPages,
        swapUsedBytes: 1_073_741_824,
        kernelPressureLevel: 2
    )
    let snap = MemoryCalculator.compute(input)

    #expect(snap.appBytes == 10 * gibPages * pageSize)
    #expect(snap.wiredBytes == 5 * gibPages * pageSize)
    #expect(snap.compressedBytes == 3 * gibPages * pageSize)
    #expect(snap.usedBytes == 18 * gibPages * pageSize)
    #expect(snap.usedPercentage == 50)
    #expect(snap.pressure == .warn)
    #expect(snap.swapUsedBytes == 1_073_741_824)
}

@Test("MemoryCalculator falls back to ratio thresholds when kernel pressure is unavailable")
func testMemoryPressureFallback() {
    let pageSize: UInt64 = 4096
    let critical = MemoryCalculator.compute(
        MachMemoryStatsInput(
            totalBytes: 1000 * pageSize,
            pageSize: pageSize,
            internalPages: 700,
            purgeablePages: 0,
            wiredPages: 200,
            compressedPages: 0,
            swapUsedBytes: 0,
            kernelPressureLevel: nil
        )
    )
    #expect(critical.pressure == .critical)
}

// MARK: - Loopback URL Validator Tests

@Test("LoopbackURLValidator accepts localhost variants and rejects remote hosts")
func testLoopbackURLValidation() {
    #expect(LoopbackURLValidator.validate("http://127.0.0.1:11434")?.absoluteString == "http://127.0.0.1:11434")
    #expect(LoopbackURLValidator.validate("localhost:11435")?.absoluteString == "http://localhost:11435")
    #expect(LoopbackURLValidator.validate("http://[::1]:11434") != nil)
    #expect(LoopbackURLValidator.validate("")?.absoluteString == "http://127.0.0.1:11434")

    #expect(LoopbackURLValidator.validate("http://192.168.1.50:11434") == nil)
    #expect(LoopbackURLValidator.validate("https://ollama.example.com") == nil)
    #expect(LoopbackURLValidator.validate("ftp://127.0.0.1:11434") == nil)
}

// MARK: - Ollama Client Tests

private actor MockHTTPTransport: HTTPTransport {
    var recordedRequests: [URLRequest] = []
    let handler: @Sendable (URLRequest) throws -> HTTPResponseData

    init(handler: @escaping @Sendable (URLRequest) throws -> HTTPResponseData) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> HTTPResponseData {
        recordedRequests.append(request)
        return try handler(request)
    }

    func requests() -> [URLRequest] { recordedRequests }
}

@Test("OllamaClient decodes /api/ps models and computes max(size_vram, size)")
func testOllamaFetchPS() async {
    let json = """
    {
      "models": [
        {
          "name": "qwen2.5-coder:14b",
          "model": "qwen2.5-coder:14b",
          "size": 9000000000,
          "size_vram": 9500000000,
          "details": { "parameter_size": "14.8B", "quantization_level": "Q4_K_M" },
          "expires_at": "2026-12-29T18:00:00.123456Z"
        }
      ]
    }
    """
    let transport = MockHTTPTransport { _ in
        HTTPResponseData(statusCode: 200, body: Data(json.utf8))
    }
    let client = OllamaClient(transport: transport)
    let result = await client.fetchRunningModels(baseURL: URL(string: "http://127.0.0.1:11434")!)

    #expect(result.available == true)
    #expect(result.models.count == 1)
    #expect(result.models[0].name == "qwen2.5-coder:14b")
    #expect(result.models[0].memoryBytes == 9_500_000_000)
    #expect(result.models[0].quantization == "Q4_K_M")
    #expect(result.models[0].canUnloadViaAPI == true)
}

@Test("OllamaClient falls back from /api/generate to /api/embed for embedding models")
func testOllamaUnloadEmbedFallback() async throws {
    let transport = MockHTTPTransport { req in
        if req.url?.path.hasSuffix("/api/generate") == true {
            return HTTPResponseData(
                statusCode: 400,
                body: Data(#"{"error":"model does not support generate"}"#.utf8)
            )
        }
        return HTTPResponseData(statusCode: 200, body: Data(#"{"embeddings":[]}"#.utf8))
    }

    let client = OllamaClient(transport: transport)
    try await client.unloadModel(name: "nomic-embed-text", baseURL: URL(string: "http://127.0.0.1:11434")!)

    let reqs = await transport.requests()
    #expect(reqs.count == 2)
    #expect(reqs[0].url?.path.hasSuffix("/api/generate") == true)
    #expect(reqs[1].url?.path.hasSuffix("/api/embed") == true)
}

// MARK: - Process LLM Detection & Process Tree Memory Tests

@Test("ProcessLLMDetector detects llama-server & mlx_lm with process-tree footprint and deduplicates ollama runner")
func testProcessLLMDetectionAndTreeMemory() {
    let processes: [ProcessDetails] = [
        ProcessDetails(pid: 1000, ppid: 1, name: "ollama", executablePath: "/usr/local/bin/ollama", workingDirectory: "/", arguments: ["ollama", "serve"], physicalFootprintBytes: 50_000_000),
        ProcessDetails(pid: 1001, ppid: 1000, name: "ollama_llama_server", executablePath: "/usr/local/bin/ollama", workingDirectory: "/", arguments: ["ollama", "runner"], physicalFootprintBytes: 8_000_000_000),
        ProcessDetails(pid: 2000, ppid: 1, name: "llama-server", executablePath: "/opt/homebrew/bin/llama-server", workingDirectory: "/tmp", arguments: ["llama-server", "-m", "/models/gemma-3-4b-it.gguf", "--port", "8080"], physicalFootprintBytes: 2_000_000_000),
        ProcessDetails(pid: 2001, ppid: 2000, name: "llama-worker", executablePath: nil, workingDirectory: nil, arguments: [], physicalFootprintBytes: 400_000_000),
        ProcessDetails(pid: 3000, ppid: 1, name: "python3", executablePath: "/opt/homebrew/bin/python3", workingDirectory: "/tmp", arguments: ["python3", "-m", "mlx_lm.server", "--model", "mlx-community/Qwen2.5-7B-4bit", "--port", "8081"], physicalFootprintBytes: 4_100_000_000)
    ]

    let detected = ProcessLLMDetector.detect(
        processes: processes,
        listeningPortsByPID: [2000: 8080, 3000: 8081],
        ollamaAPIAvailable: true
    )

    // ollama_llama_server should be deduplicated when Ollama API is available
    #expect(detected.models.count == 2)
    #expect(detected.serverPIDs.contains(1000))
    #expect(detected.serverPIDs.contains(1001))
    #expect(detected.serverPIDs.contains(2000))
    #expect(detected.serverPIDs.contains(3000))

    let llama = detected.models.first { $0.runtime == .llamaServer }
    #expect(llama?.name == "gemma-3-4b-it")
    #expect(llama?.memoryBytes == 2_400_000_000) // root + worker summed!
    #expect(llama?.port == 8080)
    #expect(llama?.canUnloadViaAPI == false)

    let mlx = detected.models.first { $0.runtime == .mlxLM }
    #expect(mlx?.name == "Qwen2.5-7B-4bit")
    #expect(mlx?.port == 8081)
}

// MARK: - Cross-Collector Reconciliation & Guardrail Tests

@Test("SnapshotReconciler suppresses container proxies and LLM listeners from default Active Ports and locks container daemons")
func testSnapshotReconciliationAndGuardrails() {
    let rawPorts: [ListeningPort] = [
        ListeningPort(port: 3000, pid: 5000, processName: "node", executablePath: "/opt/homebrew/bin/node"),
        ListeningPort(port: 5432, pid: 6000, processName: "OrbStack Helper", executablePath: "/Applications/OrbStack.app/Contents/MacOS/OrbStack Helper"),
        ListeningPort(port: 8080, pid: 7000, processName: "llama-server", executablePath: "/opt/homebrew/bin/llama-server"),
        ListeningPort(port: 5000, pid: 412, processName: "ControlCenter", executablePath: "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter", isSystem: true, isProtected: true),
        ListeningPort(port: 9999, pid: 8000, processName: "python3", executablePath: "/opt/homebrew/bin/python3")
    ]
    let llmResult = LLMCollectionResult(models: [], serverPIDs: [7000], ollamaAvailable: false)

    let reconciled = SnapshotReconciler.reconcilePorts(
        rawPorts: rawPorts,
        llmResult: llmResult,
        ignoredPorts: [9999]
    )

    let defaultVisible = SnapshotReconciler.visiblePorts(from: reconciled, includeSystem: false)
    #expect(defaultVisible.map(\.port) == [3000])

    let withSystem = SnapshotReconciler.visiblePorts(from: reconciled, includeSystem: true)
    #expect(Set(withSystem.map(\.port)) == Set([3000, 5432, 8080, 5000]))
    #expect(!withSystem.contains { $0.port == 9999 }) // user-ignored remains hidden

    let orb = withSystem.first { $0.port == 5432 }
    #expect(orb?.isProtected == true)
    #expect(orb?.suppressionReason == .containerProxy)
}

// MARK: - HTTP Chunked Parser & Docker Log Demuxer Tests

@Test("HTTPResponseParser decodes Transfer-Encoding: chunked responses")
func testHTTPChunkedParser() throws {
    let raw = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Type: application/json\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n"
    let parsed = try HTTPResponseParser.parse(Data(raw.utf8))
    #expect(parsed.statusCode == 200)
    #expect(String(data: parsed.body, encoding: .utf8) == "hello world")
}

@Test("DockerLogDemuxer strips 8-byte multiplexed headers and supports plain TTY fallback")
func testDockerLogDemuxer() {
    var frame = Data()
    let line1 = Data("stdout line\n".utf8)
    let line2 = Data("stderr line\n".utf8)
    frame.append(contentsOf: [1, 0, 0, 0, 0, 0, 0, UInt8(line1.count)])
    frame.append(line1)
    frame.append(contentsOf: [2, 0, 0, 0, 0, 0, 0, UInt8(line2.count)])
    frame.append(line2)

    #expect(DockerLogDemuxer.decode(frame) == "stdout line\nstderr line\n")

    let plainTTY = Data("plain tty log output\n".utf8)
    #expect(DockerLogDemuxer.decode(plainTTY) == "plain tty log output\n")
}

@Test("POSIXUnixSocketHTTPClient communicates over a real temporary AF_UNIX socket")
func testRealUnixSocketRoundTrip() async throws {
    let sockPath = "/tmp/scuttle-test-\(UUID().uuidString.prefix(8)).sock"
    unlink(sockPath)
    defer { unlink(sockPath) }

    let serverFD = socket(AF_UNIX, SOCK_STREAM, 0)
    #expect(serverFD >= 0)
    defer { close(serverFD) }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(sockPath.utf8)
    withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
        rawBuf.initializeMemory(as: UInt8.self, repeating: 0)
        for (i, b) in pathBytes.enumerated() { rawBuf[i] = b }
    }
    let addrLen = socklen_t(MemoryLayout<sa_family_t>.size + pathBytes.count + 2)
    let bound = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(serverFD, $0, addrLen) }
    }
    #expect(bound == 0)
    #expect(Darwin.listen(serverFD, 1) == 0)

    let serverTask = Task.detached {
        let clientFD = Darwin.accept(serverFD, nil, nil)
        guard clientFD >= 0 else { return }
        defer { close(clientFD) }
        var reqBuf = [UInt8](repeating: 0, count: 1024)
        _ = Darwin.recv(clientFD, &reqBuf, reqBuf.count, 0)
        let body = #"[{"Id":"abc123def456","Names":["/postgres-dev"],"Image":"postgres:16","State":"running","Status":"Up 2 hours","Created":1700000000,"Ports":[{"IP":"127.0.0.1","PrivatePort":5432,"PublicPort":5432,"Type":"tcp"}]}]"#
        let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        let bytes = Array(resp.utf8)
        _ = bytes.withUnsafeBytes { Darwin.send(clientFD, $0.baseAddress!, bytes.count, 0) }
    }

    let collector = UnixSocketDockerCollector(transport: POSIXUnixSocketHTTPClient())
    let result = await collector.collectContainers(customSocketPath: sockPath)
    await serverTask.value

    #expect(result.isAvailable == true)
    #expect(result.runtime == .custom)
    #expect(result.containers.count == 1)
    #expect(result.containers[0].name == "postgres-dev")
    #expect(result.containers[0].primaryHostPort == 5432)
}

// MARK: - Adaptive Polling & Unload All Safety Tests

@Test("AdaptivePollingPolicy enforces 0-timer idle in Icon Only mode and pauses on sleep")
func testAdaptivePollingPolicy() {
    var settings = ScuttleSettings(menuBarStyle: .iconAndMemory, refreshInterval: .twoSeconds)
    #expect(AdaptivePollingPolicy.mode(isPopoverOpen: true, isSystemAsleep: false, settings: settings) == .activeFull(intervalSeconds: 2))
    #expect(AdaptivePollingPolicy.mode(isPopoverOpen: false, isSystemAsleep: false, settings: settings) == .closedMemoryOnly(intervalSeconds: 15))
    #expect(AdaptivePollingPolicy.mode(isPopoverOpen: true, isSystemAsleep: true, settings: settings) == .suspended)

    settings.menuBarStyle = .iconOnly
    #expect(AdaptivePollingPolicy.mode(isPopoverOpen: false, isSystemAsleep: false, settings: settings) == .suspended)
}

private final class SpyLLMCollector: LLMCollecting, @unchecked Sendable {
    var unloadedNames: [String] = []
    var stoppedPIDs: [Int32] = []

    func collectLLMs(ollamaBaseURL: URL) async -> LLMCollectionResult { .empty }
    func unloadOllamaModel(name: String, ollamaBaseURL: URL) async throws {
        unloadedNames.append(name)
    }
    func stopLLMServer(pid: Int32, force: Bool) throws {
        stoppedPIDs.append(pid)
    }
}

private struct DummyMemoryCollector: MemoryCollecting {
    func collectMemory() async -> MemorySnapshot { .empty }
}

private struct DummyPortCollector: PortCollecting {
    func collectListeningPorts() async -> [ListeningPort] { [] }
}

private struct DummyContainerCollector: ContainerCollecting {
    func collectContainers(customSocketPath: String?) async -> ContainerCollectionResult { .empty }
    func startContainer(id: String, socketPath: String) async throws {}
    func stopContainer(id: String, socketPath: String) async throws {}
    func restartContainer(id: String, socketPath: String) async throws {}
    func removeContainer(id: String, force: Bool, socketPath: String) async throws {}
    func fetchContainerLogs(id: String, tail: Int, socketPath: String) async throws -> String { "" }
}

private struct DummySignaler: ProcessSignaling {
    func terminate(pid: Int32, executablePath: String?, processName: String?) throws {}
    func forceKill(pid: Int32, executablePath: String?, processName: String?) throws {}
}

@Test("Unload All only unloads API-managed Ollama models and never stops CLI servers")
func testUnloadAllSafetyScope() async throws {
    let spy = SpyLLMCollector()
    let coordinator = ScuttleCoordinator(
        memoryCollector: DummyMemoryCollector(),
        llmCollector: spy,
        portCollector: DummyPortCollector(),
        containerCollector: DummyContainerCollector(),
        processSignaler: DummySignaler()
    )

    let models: [LocalLLM] = [
        LocalLLM(id: "o1", name: "qwen2.5:14b", runtime: .ollama, memoryBytes: 9_000_000_000, canUnloadViaAPI: true),
        LocalLLM(id: "o2", name: "llama3.2:3b", runtime: .ollama, memoryBytes: 2_000_000_000, canUnloadViaAPI: true),
        LocalLLM(id: "l1", name: "gemma-3-4b", runtime: .llamaServer, memoryBytes: 3_000_000_000, pid: 4242, canUnloadViaAPI: false)
    ]

    let outcome = try await coordinator.unloadAllAPIModels(from: models, settings: ScuttleSettings())
    #expect(outcome.count == 2)
    #expect(outcome.freedBytes == 11_000_000_000)
    #expect(spy.unloadedNames == ["qwen2.5:14b", "llama3.2:3b"])
    #expect(spy.stoppedPIDs.isEmpty)
}

@Test("ScuttleSettings decodes legacy payloads without sectionOrder and normalizes duplicates")
func testSettingsSectionOrderNormalization() throws {
    let legacyJSON = """
    {
      "menuBarStyle": "iconOnly",
      "refreshInterval": 5,
      "hideEmptySections": true,
      "ollamaHostURL": "http://127.0.0.1:11434",
      "customDockerSocketPath": "",
      "ignoredPorts": [5353]
    }
    """
    let decoded = try JSONDecoder().decode(ScuttleSettings.self, from: Data(legacyJSON.utf8))
    #expect(decoded.menuBarStyle == .iconOnly)
    #expect(decoded.sectionOrder == [.localLLMs, .activePorts, .containers])
    #expect(decoded.collapsedSections.isEmpty)

    var withCollapsed = decoded
    withCollapsed.collapsedSections = [.localLLMs, .containers]
    let encoded = try JSONEncoder().encode(withCollapsed)
    let roundTripped = try JSONDecoder().decode(ScuttleSettings.self, from: encoded)
    #expect(roundTripped.collapsedSections == [.localLLMs, .containers])

    let normalized = ScuttleSettings.normalizedSectionOrder([.containers, .containers, .localLLMs])
    #expect(normalized == [.containers, .localLLMs, .activePorts])
}

@Test("ProcessGuardrails classifies dev servers vs desktop/security apps and infers frameworks")
func testSmartPortClassificationAndFrameworkInference() {
    let devNext = ProcessGuardrails.classifyPort(
        pid: 52000,
        processName: "node",
        executablePath: "/opt/homebrew/bin/node",
        workingDirectory: "/Users/dev/projects/web",
        arguments: ["node", "/Users/dev/projects/web/node_modules/.bin/next", "dev"]
    )
    #expect(devNext == .dev)
    #expect(ProcessGuardrails.extractCommandHint(processName: "node", arguments: ["node", "/path/.bin/next", "dev"]) == "Next.js")
    #expect(ProcessGuardrails.extractCommandHint(processName: "python3", arguments: ["python3", "-m", "uvicorn", "main:app"]) == "Uvicorn")

    let bankingDaemon = ProcessGuardrails.classifyPort(
        pid: 43931,
        processName: "INISAFECrossWebEXSvc",
        executablePath: "/Applications/INISAFE/INISAFECrossWebEXSvc",
        workingDirectory: "/",
        arguments: []
    )
    #expect(bankingDaemon == .app)

    let desktopEditor = ProcessGuardrails.classifyPort(
        pid: 41897,
        processName: "zed",
        executablePath: "/Applications/Zed.app/Contents/MacOS/zed",
        workingDirectory: "/",
        arguments: []
    )
    #expect(desktopEditor == .app)

    let ideNodeHelper = ProcessGuardrails.classifyPort(
        pid: 80644,
        processName: "node",
        executablePath: "/opt/homebrew/bin/node",
        workingDirectory: "/",
        arguments: ["node", "/Users/dev/Library/Application Support/Cursor/language-server/index.js"]
    )
    #expect(ideNodeHelper == .app)

    let macJDKJava = ProcessGuardrails.classifyPort(
        pid: 37368,
        processName: "java",
        executablePath: "/Library/Java/JavaVirtualMachines/adoptopenjdk-8.jdk/Contents/Home/bin/java",
        workingDirectory: "/Users/dev/work/sample-service",
        arguments: ["java", "-jar", "app.jar"]
    )
    #expect(macJDKJava == .dev)
}

@Test("MemoryHogAggregator collapses app bundle helpers and sorts top consumers")
func testMemoryHogAggregation() {
    let procs: [ProcessDetails] = [
        ProcessDetails(pid: 1001, ppid: 1, name: "Google Chrome", executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", workingDirectory: nil, arguments: [], physicalFootprintBytes: 800_000_000),
        ProcessDetails(pid: 1002, ppid: 1001, name: "Google Chrome Helper (Renderer)", executablePath: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper", workingDirectory: nil, arguments: [], physicalFootprintBytes: 2_200_000_000),
        ProcessDetails(pid: 1003, ppid: 1001, name: "Google Chrome Helper (GPU)", executablePath: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper", workingDirectory: nil, arguments: [], physicalFootprintBytes: 500_000_000),
        ProcessDetails(pid: 2001, ppid: 1, name: "node", executablePath: "/opt/homebrew/bin/node", workingDirectory: nil, arguments: [], physicalFootprintBytes: 900_000_000),
        ProcessDetails(pid: 3001, ppid: 1, name: "tiny-helper", executablePath: "/usr/local/bin/tiny", workingDirectory: nil, arguments: [], physicalFootprintBytes: 1_000_000) // < 10 MiB ignored
    ]

    let hogs = MemoryHogAggregator.topHogs(from: procs, limit: 5, selfPID: 99999)
    #expect(hogs.count == 2)
    #expect(hogs[0].displayName == "Google Chrome")
    #expect(hogs[0].processCount == 3)
    #expect(hogs[0].memoryBytes == 3_500_000_000)
    #expect(hogs[0].iconPath == "/Applications/Google Chrome.app")
    #expect(hogs[1].displayName == "node")
    #expect(hogs[1].memoryBytes == 900_000_000)
}

@Test("Popover memory labels keep units visible from bytes to gigabytes")
func testPopoverMemoryFormatting() {
    #expect(ByteFormatting.memory(0) == "0 MB")
    #expect(ByteFormatting.memory(100) == "<1 MB")
    #expect(ByteFormatting.memory(86 * 1_048_576) == "86 MB")
    #expect(ByteFormatting.memory(1_073_741_824) == "1.0 GB")
}

@Test("LocalLLM metadataLine formats Ollama expires_at countdown")
func testLocalLLMExpiryFormatting() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let model = LocalLLM(
        id: "ollama:qwen",
        name: "qwen2.5:14b",
        runtime: .ollama,
        memoryBytes: 9_000_000_000,
        quantization: "Q4_K_M",
        port: 11434,
        canUnloadViaAPI: true,
        expiresAt: now.addingTimeInterval(260) // 4m 20s
    )
    #expect(model.expiryLabel(now: now) == "4m left")
    #expect(model.expiryLabel(now: now.addingTimeInterval(301)) == nil)
    #expect(model.metadataLine(now: now) == "Ollama · Q4_K_M · 4m left · :11434")
}

@Test("SnapshotReconciler filters devOnly vs devAndApps vs all cleanly")
func testThreeTierPortFiltering() {
    let raw: [ListeningPort] = [
        ListeningPort(port: 3000, pid: 5001, processName: "node", category: .dev),
        ListeningPort(port: 4441, pid: 5002, processName: "INISAFECross", category: .app),
        ListeningPort(port: 5000, pid: 412, processName: "ControlCenter", category: .system, isSystem: true, isProtected: true)
    ]
    let reconciled = SnapshotReconciler.reconcilePorts(rawPorts: raw, llmResult: .empty, ignoredPorts: [])

    #expect(SnapshotReconciler.visiblePorts(from: reconciled, filterMode: .devOnly).map(\.port) == [3000])
    #expect(SnapshotReconciler.visiblePorts(from: reconciled, filterMode: .devAndApps).map(\.port) == [3000, 4441])
    #expect(SnapshotReconciler.visiblePorts(from: reconciled, filterMode: .all).map(\.port) == [3000, 4441, 5000])
    #expect(SnapshotReconciler.hiddenNonIgnoredCount(from: reconciled, filterMode: .devOnly) == 2)
}

@Test("DockerMemoryStatsParser matches docker stats CLI formula for cgroup v2 and v1")
func testDockerMemoryStatsParser() {
    let cgroupV2 = """
    {
      "memory_stats": {
        "usage": 524288000,
        "limit": 8589934592,
        "stats": { "inactive_file": 104857600 }
      }
    }
    """
    let parsedV2 = DockerMemoryStatsParser.parse(Data(cgroupV2.utf8))
    #expect(parsedV2?.usedBytes == 419_430_400)
    #expect(parsedV2?.limitBytes == 8_589_934_592)

    let cgroupV1 = """
    {
      "memory_stats": {
        "usage": 300000000,
        "limit": 4294967296,
        "stats": { "cache": 50000000 }
      }
    }
    """
    let parsedV1 = DockerMemoryStatsParser.parse(Data(cgroupV1.utf8))
    #expect(parsedV1?.usedBytes == 250_000_000)
    #expect(parsedV1?.limitBytes == 4_294_967_296)
}

private struct MockDockerTransport: UnixSocketTransport {
    func request(socketPath: String, method: String, path: String, timeoutSeconds: Int) async throws -> RawHTTPResponse {
        if path == "/containers/json?all=true" {
            let body = #"[{"Id":"abc123def456","Names":["/postgres-dev"],"Image":"postgres:16","State":"running","Status":"Up 1h","Created":1700000000,"Ports":[{"IP":"127.0.0.1","PrivatePort":5432,"PublicPort":5432,"Type":"tcp"}]}]"#
            return RawHTTPResponse(statusCode: 200, headers: [:], body: Data(body.utf8))
        }
        if path.contains("/stats") {
            let body = #"{"memory_stats":{"usage":268435456,"limit":4294967296,"stats":{"inactive_file":67108864}}}"#
            return RawHTTPResponse(statusCode: 200, headers: [:], body: Data(body.utf8))
        }
        return RawHTTPResponse(statusCode: 404, headers: [:], body: Data())
    }
}

@Test("UnixSocketDockerCollector enriches running containers with memory stats")
func testDockerCollectorEnrichesMemoryStats() async throws {
    let tempSock = "/tmp/scuttle-fake-sock-\(UUID().uuidString.prefix(8))"
    FileManager.default.createFile(atPath: tempSock, contents: Data())
    defer { try? FileManager.default.removeItem(atPath: tempSock) }

    let collector = UnixSocketDockerCollector(transport: MockDockerTransport())
    let result = await collector.collectContainers(customSocketPath: tempSock)
    #expect(result.isAvailable == true)
    #expect(result.containers.count == 1)
    #expect(result.containers[0].memoryBytes == 201_326_592) // 256 MiB - 64 MiB
    #expect(result.containers[0].memoryLimitBytes == 4_294_967_296)
}

@Test("ProcessGuardrails detects orphan dev servers while excluding launchd services")
func testOrphanDevServerDetection() {
    #expect(ProcessGuardrails.isOrphanDevServer(ppid: 1, processName: "node", category: .dev, isProtected: false) == true)
    #expect(ProcessGuardrails.isOrphanDevServer(ppid: 1, processName: "java", category: .dev, isProtected: false) == true)
    #expect(ProcessGuardrails.isOrphanDevServer(ppid: 4200, processName: "node", category: .dev, isProtected: false) == false)
    #expect(ProcessGuardrails.isOrphanDevServer(ppid: 1, processName: "postgres", category: .dev, isProtected: false) == false)
    #expect(ProcessGuardrails.isOrphanDevServer(ppid: 1, processName: "redis-server", category: .dev, isProtected: false) == false)
}

@Test("ReclaimPlan separates safe defaults from active work and deduplicates shared PIDs")
func testReclaimPlanAndPrescription() {
    let ports: [ListeningPort] = [
        ListeningPort(port: 8080, pid: 100, ppid: 1, processName: "node", workingDirectory: "/work/app", memoryBytes: 1_500_000_000, category: .dev, isOrphan: true),
        ListeningPort(port: 8081, pid: 100, ppid: 1, processName: "node", workingDirectory: "/work/app", memoryBytes: 1_500_000_000, category: .dev, isOrphan: true),
        ListeningPort(port: 9000, pid: 200, ppid: 50, processName: "java", workingDirectory: "/work/app", memoryBytes: 900_000_000, category: .dev, isOrphan: false)
    ]
    let deadMCP = ContainerInfo(id: "c1", name: "frosty_borg", image: "mcp/fetch@sha256:abc", state: .created, statusText: "Created", ports: [], createdTimestamp: 1)
    let deadOther = ContainerInfo(id: "c3", name: "old-redis", image: "redis:7-alpine", state: .exited, statusText: "Exited", ports: [], createdTimestamp: 1)
    let runningDB = ContainerInfo(id: "c2", name: "app-db", image: "postgres:16", state: .running, statusText: "Up", ports: [], createdTimestamp: 2, memoryBytes: 200_000_000, composeProject: "app")

    let snapshot = ScuttleSnapshot(
        memory: MemorySnapshot(totalBytes: 32_000_000_000, usedBytes: 25_000_000_000, appBytes: 15_000_000_000, wiredBytes: 5_000_000_000, compressedBytes: 5_000_000_000, swapUsedBytes: 10_000_000_000, pressure: .warn),
        ports: SnapshotReconciler.reconcilePorts(rawPorts: ports, llmResult: .empty, ignoredPorts: []),
        containerResult: ContainerCollectionResult(runtime: .dockerDesktop, socketPath: "/tmp/s", containers: [runningDB, deadMCP, deadOther], isAvailable: true)
    )

    let plan = ReclaimPlan(snapshot: snapshot)
    #expect(plan.orphanBytes == 1_500_000_000) // PID 100 not double-counted across :8080 & :8081!
    #expect(plan.activeDevBytes == 900_000_000)
    #expect(plan.deadContainers.count == 2)
    #expect(plan.mcpDeadCount == 1)
    #expect(plan.otherDeadCount == 1)
    // MCP dead containers are safe default; regular stopped containers are opt-in!
    #expect(plan.defaultSelection == [.stopOrphanServers, .pruneDeadMCPContainers])

    let rx = MemoryPrescription.diagnose(snapshot: snapshot)
    #expect(rx?.actionLabel == "Stop")

    let workspaces = WorkspaceGrouper.group(ports: snapshot.ports, containers: snapshot.containerResult.containers)
    #expect(workspaces.count == 1)
    #expect(workspaces[0].name == "app")
    #expect(workspaces[0].ports.count == 3)
    #expect(workspaces[0].containers.count == 1)
    #expect(workspaces[0].memberSummary == "2 servers · 1 container")
    #expect(workspaces[0].totalMemoryBytes == 2_600_000_000)
}
