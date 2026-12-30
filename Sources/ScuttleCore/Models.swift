import Foundation

// MARK: - Memory

public enum MemoryPressure: String, Sendable, Equatable, Codable {
    case normal
    case warn
    case critical

    public var label: String {
        switch self {
        case .normal: return "Normal"
        case .warn: return "Warn"
        case .critical: return "Critical"
        }
    }
}

public struct MemorySnapshot: Sendable, Equatable {
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let appBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64
    public let swapUsedBytes: UInt64
    public let pressure: MemoryPressure

    public init(
        totalBytes: UInt64,
        usedBytes: UInt64,
        appBytes: UInt64,
        wiredBytes: UInt64,
        compressedBytes: UInt64,
        swapUsedBytes: UInt64,
        pressure: MemoryPressure
    ) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.appBytes = appBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.swapUsedBytes = swapUsedBytes
        self.pressure = pressure
    }

    public static let empty = MemorySnapshot(
        totalBytes: 0,
        usedBytes: 0,
        appBytes: 0,
        wiredBytes: 0,
        compressedBytes: 0,
        swapUsedBytes: 0,
        pressure: .normal
    )

    public var usedRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }

    public var usedPercentage: Int {
        Int((usedRatio * 100.0).rounded())
    }
}

public enum ByteFormatting {
    private static let bytesPerGiB: Double = 1_073_741_824.0
    private static let bytesPerMiB: Double = 1_048_576.0

    public static func gigabytes(_ bytes: UInt64, decimals: Int = 1) -> String {
        let gb = Double(bytes) / bytesPerGiB
        return String(format: "%.\(decimals)f GB", gb)
    }

    public static func memory(_ bytes: UInt64) -> String {
        if bytes >= UInt64(bytesPerGiB) { return gigabytes(bytes) }
        if bytes == 0 { return "0 MB" }
        let mb = Double(bytes) / bytesPerMiB
        return mb < 1 ? "<1 MB" : String(format: "%.0f MB", mb)
    }

    public static func compactMemory(_ bytes: UInt64) -> String {
        if bytes >= UInt64(bytesPerGiB) {
            return String(format: "%.1fG", Double(bytes) / bytesPerGiB)
        }
        let mb = Double(bytes) / bytesPerMiB
        if mb >= 1 {
            return String(format: "%.0fM", mb)
        }
        return "<1M"
    }
}

// MARK: - Local LLMs

public enum LLMRuntimeKind: String, Sendable, Equatable, Codable {
    case ollama = "Ollama"
    case llamaServer = "llama-server"
    case mlxLM = "mlx_lm"
}

public struct LocalLLM: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let runtime: LLMRuntimeKind
    public let memoryBytes: UInt64
    public let quantization: String?
    public let parameterSize: String?
    public let port: UInt16?
    public let pid: Int32?
    public let canUnloadViaAPI: Bool
    public let expiresAt: Date?

    public init(
        id: String,
        name: String,
        runtime: LLMRuntimeKind,
        memoryBytes: UInt64,
        quantization: String? = nil,
        parameterSize: String? = nil,
        port: UInt16? = nil,
        pid: Int32? = nil,
        canUnloadViaAPI: Bool,
        expiresAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.runtime = runtime
        self.memoryBytes = memoryBytes
        self.quantization = quantization
        self.parameterSize = parameterSize
        self.port = port
        self.pid = pid
        self.canUnloadViaAPI = canUnloadViaAPI
        self.expiresAt = expiresAt
    }

    public var metadataLine: String {
        metadataLine(now: Date())
    }

    public func metadataLine(now: Date) -> String {
        var parts: [String] = [runtime.rawValue]
        if let q = quantization, !q.isEmpty {
            parts.append(q)
        } else if let p = parameterSize, !p.isEmpty {
            parts.append(p)
        }
        if let expiry = expiryLabel(now: now) { parts.append(expiry) }
        if let pid, !canUnloadViaAPI {
            parts.append("PID \(pid)")
        }
        if let port {
            parts.append(":\(port)")
        }
        return parts.joined(separator: " · ")
    }

    public func expiryLabel(now: Date = Date()) -> String? {
        guard let expiresAt else { return nil }
        let remaining = expiresAt.timeIntervalSince(now)
        if remaining > 365 * 24 * 3600 { return "pinned" }
        if remaining >= 3600 { return "\(Int(remaining / 3600))h left" }
        if remaining >= 60 { return "\(Int(remaining / 60))m left" }
        return remaining > 0 ? "<1m left" : nil
    }
}

public struct LLMCollectionResult: Sendable, Equatable {
    public let models: [LocalLLM]
    public let serverPIDs: Set<Int32>
    public let ollamaAvailable: Bool

    public init(models: [LocalLLM], serverPIDs: Set<Int32>, ollamaAvailable: Bool) {
        self.models = models
        self.serverPIDs = serverPIDs
        self.ollamaAvailable = ollamaAvailable
    }

    public static let empty = LLMCollectionResult(models: [], serverPIDs: [], ollamaAvailable: false)

    public var totalMemoryBytes: UInt64 {
        models.reduce(0) { $0 &+ $1.memoryBytes }
    }

    public var apiUnloadableModels: [LocalLLM] {
        models.filter(\.canUnloadViaAPI)
    }
}

// MARK: - Listening Ports

public struct MemoryHog: Identifiable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let representativePID: Int32
    public let processCount: Int
    public let memoryBytes: UInt64
    public let iconPath: String?
    public let isProtected: Bool

    public init(
        id: String,
        displayName: String,
        representativePID: Int32,
        processCount: Int,
        memoryBytes: UInt64,
        iconPath: String?,
        isProtected: Bool
    ) {
        self.id = id
        self.displayName = displayName
        self.representativePID = representativePID
        self.processCount = processCount
        self.memoryBytes = memoryBytes
        self.iconPath = iconPath
        self.isProtected = isProtected
    }
}

public enum PortCategory: String, Sendable, Equatable, Codable {
    case dev
    case app
    case system
}

public enum PortFilterMode: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case devOnly
    case devAndApps
    case all

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .devOnly: return "Dev"
        case .devAndApps: return "Dev + Apps"
        case .all: return "All"
        }
    }
}

public enum PortSuppressionReason: String, Sendable, Equatable {
    case systemProcess
    case desktopApp
    case containerProxy
    case llmServer
    case userIgnored
}

public struct ListeningPort: Identifiable, Sendable, Equatable {
    public let id: String
    public let port: UInt16
    public let pid: Int32
    public let ppid: Int32
    public let processName: String
    public let executablePath: String?
    public let workingDirectory: String?
    public let commandHint: String?
    public let bindAddress: String
    public let memoryBytes: UInt64
    public let startedAt: Date?
    public let category: PortCategory
    public let isOrphan: Bool
    public let isSystem: Bool
    public let isProtected: Bool
    public let suppressionReason: PortSuppressionReason?

    public init(
        port: UInt16,
        pid: Int32,
        ppid: Int32 = 0,
        processName: String,
        executablePath: String? = nil,
        workingDirectory: String? = nil,
        commandHint: String? = nil,
        bindAddress: String = "127.0.0.1",
        memoryBytes: UInt64 = 0,
        startedAt: Date? = nil,
        category: PortCategory = .dev,
        isOrphan: Bool = false,
        isSystem: Bool = false,
        isProtected: Bool = false,
        suppressionReason: PortSuppressionReason? = nil
    ) {
        self.id = "\(pid):\(port)"
        self.port = port
        self.pid = pid
        self.ppid = ppid
        self.processName = processName
        self.executablePath = executablePath
        self.workingDirectory = workingDirectory
        self.commandHint = commandHint
        self.bindAddress = bindAddress
        self.memoryBytes = memoryBytes
        self.startedAt = startedAt
        self.category = category
        self.isOrphan = isOrphan
        self.isSystem = isSystem
        self.isProtected = isProtected
        self.suppressionReason = suppressionReason
    }

    public func with(
        category: PortCategory? = nil,
        isSystem: Bool? = nil,
        isProtected: Bool? = nil,
        suppressionReason: PortSuppressionReason?
    ) -> ListeningPort {
        ListeningPort(
            port: port,
            pid: pid,
            ppid: ppid,
            processName: processName,
            executablePath: executablePath,
            workingDirectory: workingDirectory,
            commandHint: commandHint,
            bindAddress: bindAddress,
            memoryBytes: memoryBytes,
            startedAt: startedAt,
            category: category ?? self.category,
            isOrphan: isOrphan,
            isSystem: isSystem ?? self.isSystem,
            isProtected: isProtected ?? self.isProtected,
            suppressionReason: suppressionReason
        )
    }

    public func uptimeLabel(now: Date = Date()) -> String? {
        guard let startedAt else { return nil }
        let elapsed = Int(now.timeIntervalSince(startedAt))
        guard elapsed >= 60 else { return nil }
        if elapsed >= 86400 {
            return "\(elapsed / 86400)d"
        }
        if elapsed >= 3600 {
            return "\(elapsed / 3600)h"
        }
        return "\(elapsed / 60)m"
    }

    public var shortenedCWD: String? {
        guard let cwd = workingDirectory, !cwd.isEmpty else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if cwd.hasPrefix(home) {
            return "~" + cwd.dropFirst(home.count)
        }
        return cwd
    }

    public var projectName: String? {
        guard let cwd = workingDirectory, !cwd.isEmpty, cwd != "/" else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if cwd == home { return nil }
        let last = URL(fileURLWithPath: cwd).lastPathComponent
        return last.isEmpty ? nil : last
    }

    public var detailLine: String {
        var parts: [String] = []
        if let hint = commandHint, !hint.isEmpty, hint.lowercased() != processName.lowercased() {
            parts.append(hint)
        }
        if let project = projectName {
            parts.append(project)
        } else if let cwd = shortenedCWD, cwd != "/" {
            parts.append(cwd)
        }
        if parts.isEmpty {
            return bindAddress
        }
        return parts.joined(separator: " · ")
    }

    public var localhostURLString: String {
        "http://localhost:\(port)"
    }
}

// MARK: - Containers

public enum ContainerRuntimeKind: String, Sendable, Equatable, Codable {
    case orbStack = "OrbStack"
    case dockerDesktop = "Docker Desktop"
    case colima = "Colima"
    case custom = "Custom"
    case none = "Unavailable"
}

public enum ContainerState: String, Sendable, Equatable, Codable {
    case running
    case paused
    case restarting
    case exited
    case created
    case dead
    case unknown

    public var isRunning: Bool {
        self == .running || self == .restarting
    }

    public init(dockerState: String) {
        self = ContainerState(rawValue: dockerState.lowercased()) ?? .unknown
    }
}

public struct ContainerPortMapping: Sendable, Equatable {
    public let hostIP: String?
    public let hostPort: UInt16
    public let containerPort: UInt16
    public let protocolName: String

    public init(hostIP: String?, hostPort: UInt16, containerPort: UInt16, protocolName: String) {
        self.hostIP = hostIP
        self.hostPort = hostPort
        self.containerPort = containerPort
        self.protocolName = protocolName
    }
}

public struct ContainerInfo: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let image: String
    public let state: ContainerState
    public let statusText: String
    public let ports: [ContainerPortMapping]
    public let createdTimestamp: Int64
    public let memoryBytes: UInt64?
    public let memoryLimitBytes: UInt64?
    public let composeProject: String?

    public init(
        id: String,
        name: String,
        image: String,
        state: ContainerState,
        statusText: String,
        ports: [ContainerPortMapping],
        createdTimestamp: Int64,
        memoryBytes: UInt64? = nil,
        memoryLimitBytes: UInt64? = nil,
        composeProject: String? = nil
    ) {
        self.id = id
        self.name = name
        self.image = image
        self.state = state
        self.statusText = statusText
        self.ports = ports
        self.createdTimestamp = createdTimestamp
        self.memoryBytes = memoryBytes
        self.memoryLimitBytes = memoryLimitBytes
        self.composeProject = composeProject
    }

    public func withMemoryStats(memoryBytes: UInt64?, memoryLimitBytes: UInt64?) -> ContainerInfo {
        ContainerInfo(
            id: id,
            name: name,
            image: image,
            state: state,
            statusText: statusText,
            ports: ports,
            createdTimestamp: createdTimestamp,
            memoryBytes: memoryBytes,
            memoryLimitBytes: memoryLimitBytes,
            composeProject: composeProject
        )
    }

    public var isDeadOrStopped: Bool {
        !state.isRunning && state != .paused
    }

    public var isMCPContainer: Bool {
        let lowerImage = image.lowercased()
        let lowerName = name.lowercased()
        return lowerImage.hasPrefix("mcp/") || lowerImage.contains("/mcp-") || lowerName.contains("mcp")
    }

    public var shortID: String {
        String(id.prefix(12))
    }

    public var primaryHostPort: UInt16? {
        ports.first?.hostPort
    }

    public var detailLine: String {
        var parts: [String] = [image]
        if let port = primaryHostPort {
            let extra = ports.count > 1 ? " +\(ports.count - 1)" : ""
            parts.append(":\(port)\(extra)")
        } else if !state.isRunning, !statusText.isEmpty {
            parts.append(statusText)
        }
        return parts.joined(separator: " · ")
    }
}

public struct ContainerCollectionResult: Sendable, Equatable {
    public let runtime: ContainerRuntimeKind
    public let socketPath: String?
    public let containers: [ContainerInfo]
    public let isAvailable: Bool

    public init(
        runtime: ContainerRuntimeKind,
        socketPath: String?,
        containers: [ContainerInfo],
        isAvailable: Bool
    ) {
        self.runtime = runtime
        self.socketPath = socketPath
        self.containers = containers
        self.isAvailable = isAvailable
    }

    public static let empty = ContainerCollectionResult(
        runtime: .none,
        socketPath: nil,
        containers: [],
        isAvailable: false
    )

    public var runningCount: Int {
        containers.filter(\.state.isRunning).count
    }
}

// MARK: - Snapshot & Settings

public struct ScuttleSnapshot: Sendable, Equatable {
    public let timestamp: Date
    public let memory: MemorySnapshot
    public let topMemoryHogs: [MemoryHog]
    public let llmResult: LLMCollectionResult
    public let ports: [ListeningPort]
    public let containerResult: ContainerCollectionResult

    public init(
        timestamp: Date = Date(),
        memory: MemorySnapshot = .empty,
        topMemoryHogs: [MemoryHog] = [],
        llmResult: LLMCollectionResult = .empty,
        ports: [ListeningPort] = [],
        containerResult: ContainerCollectionResult = .empty
    ) {
        self.timestamp = timestamp
        self.memory = memory
        self.topMemoryHogs = topMemoryHogs
        self.llmResult = llmResult
        self.ports = ports
        self.containerResult = containerResult
    }

    public static let empty = ScuttleSnapshot()
}

public enum MenuBarDisplayStyle: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case iconAndMemory
    case memoryOnly
    case dotOnly
    case iconAndGauge
    case iconAndDot
    case iconOnly

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .iconAndMemory: return "Icon + Memory %"
        case .memoryOnly: return "Memory % Only"
        case .dotOnly: return "Dot Only"
        case .iconAndGauge: return "Icon + Mini Gauge"
        case .iconAndDot: return "Icon + Pressure Dot"
        case .iconOnly: return "Icon Only (0% Idle)"
        }
    }

    public var requiresClosedBackgroundMemoryCheck: Bool {
        self != .iconOnly
    }
}

public enum RefreshInterval: Int, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case oneSecond = 1
    case twoSeconds = 2
    case fiveSeconds = 5

    public var id: Int { rawValue }

    public var label: String { "\(rawValue)s" }

    public var nanoseconds: UInt64 {
        UInt64(rawValue) * 1_000_000_000
    }
}

public enum PopoverSection: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case localLLMs
    case activePorts
    case containers

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .localLLMs: return "Local LLMs"
        case .activePorts: return "Active Ports"
        case .containers: return "Containers"
        }
    }

    public var symbolName: String {
        switch self {
        case .localLLMs: return "cpu"
        case .activePorts: return "network"
        case .containers: return "shippingbox"
        }
    }
}

public struct ScuttleSettings: Sendable, Equatable, Codable {
    public static let defaultOllamaHostURL = "http://127.0.0.1:11434"
    public static let defaultSectionOrder: [PopoverSection] = [.localLLMs, .activePorts, .containers]

    public var menuBarStyle: MenuBarDisplayStyle
    public var refreshInterval: RefreshInterval
    public var hideEmptySections: Bool
    public var ollamaHostURL: String
    public var customDockerSocketPath: String
    public var ignoredPorts: [UInt16]
    public var sectionOrder: [PopoverSection]
    public var collapsedSections: Set<PopoverSection>

    public init(
        menuBarStyle: MenuBarDisplayStyle = .iconAndMemory,
        refreshInterval: RefreshInterval = .twoSeconds,
        hideEmptySections: Bool = false,
        ollamaHostURL: String = ScuttleSettings.defaultOllamaHostURL,
        customDockerSocketPath: String = "",
        ignoredPorts: [UInt16] = [],
        sectionOrder: [PopoverSection] = ScuttleSettings.defaultSectionOrder,
        collapsedSections: Set<PopoverSection> = []
    ) {
        self.menuBarStyle = menuBarStyle
        self.refreshInterval = refreshInterval
        self.hideEmptySections = hideEmptySections
        self.ollamaHostURL = ollamaHostURL
        self.customDockerSocketPath = customDockerSocketPath
        self.ignoredPorts = ignoredPorts
        self.sectionOrder = Self.normalizedSectionOrder(sectionOrder)
        self.collapsedSections = collapsedSections
    }

    private enum CodingKeys: String, CodingKey {
        case menuBarStyle
        case refreshInterval
        case hideEmptySections
        case ollamaHostURL
        case customDockerSocketPath
        case ignoredPorts
        case sectionOrder
        case collapsedSections
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.menuBarStyle = try container.decodeIfPresent(MenuBarDisplayStyle.self, forKey: .menuBarStyle) ?? .iconAndMemory
        self.refreshInterval = try container.decodeIfPresent(RefreshInterval.self, forKey: .refreshInterval) ?? .twoSeconds
        self.hideEmptySections = try container.decodeIfPresent(Bool.self, forKey: .hideEmptySections) ?? false
        self.ollamaHostURL = try container.decodeIfPresent(String.self, forKey: .ollamaHostURL) ?? Self.defaultOllamaHostURL
        self.customDockerSocketPath = try container.decodeIfPresent(String.self, forKey: .customDockerSocketPath) ?? ""
        self.ignoredPorts = try container.decodeIfPresent([UInt16].self, forKey: .ignoredPorts) ?? []
        let decodedOrder = try container.decodeIfPresent([PopoverSection].self, forKey: .sectionOrder) ?? Self.defaultSectionOrder
        self.sectionOrder = Self.normalizedSectionOrder(decodedOrder)
        self.collapsedSections = try container.decodeIfPresent(Set<PopoverSection>.self, forKey: .collapsedSections) ?? []
    }

    public static func normalizedSectionOrder(_ order: [PopoverSection]) -> [PopoverSection] {
        var seen: Set<PopoverSection> = []
        var result: [PopoverSection] = []
        for item in order where seen.insert(item).inserted {
            result.append(item)
        }
        for item in defaultSectionOrder where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    public var ignoredPortsText: String {
        ignoredPorts.sorted().map(String.init).joined(separator: ", ")
    }

    public static func parseIgnoredPorts(_ raw: String) -> [UInt16] {
        let values = raw
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" || $0 == "\n" })
            .compactMap { UInt16($0.trimmingCharacters(in: .whitespaces)) }
            .filter { $0 > 0 }
        return Array(Set(values)).sorted()
    }
}

public enum LoopbackURLValidator {
    private static let allowedHosts: Set<String> = [
        "127.0.0.1",
        "localhost",
        "::1",
        "[::1]"
    ]

    public static func validate(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return URL(string: ScuttleSettings.defaultOllamaHostURL)
        }
        let withScheme = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        guard var components = URLComponents(string: withScheme) else { return nil }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        guard let host = components.host?.lowercased(), allowedHosts.contains(host) else {
            return nil
        }
        if let port = components.port, !(1...65535).contains(port) {
            return nil
        }
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.url
    }

    public static func isValid(_ raw: String) -> Bool {
        validate(raw) != nil
    }
}

// MARK: - Protocols & Errors

public enum ScuttleError: Error, LocalizedError, Sendable, Equatable {
    case invalidLoopbackURL(String)
    case protectedProcess(Int32)
    case signalFailed(pid: Int32, errnoValue: Int32)
    case llmUnloadFailed(String)
    case dockerUnavailable
    case dockerRequestFailed(statusCode: Int, message: String)
    case socketError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidLoopbackURL(let raw):
            return "Ollama URL must target localhost/127.0.0.1 (got: \(raw))."
        case .protectedProcess(let pid):
            return "PID \(pid) is protected and cannot be terminated."
        case .signalFailed(let pid, let code):
            return "Failed to signal PID \(pid) (errno \(code))."
        case .llmUnloadFailed(let msg):
            return "Failed to unload model: \(msg)"
        case .dockerUnavailable:
            return "No container runtime socket available."
        case .dockerRequestFailed(let status, let msg):
            return "Container runtime error (\(status)): \(msg)"
        case .socketError(let msg):
            return "Socket error: \(msg)"
        }
    }
}

public protocol MemoryCollecting: Sendable {
    func collectMemory() async -> MemorySnapshot
}

public protocol LLMCollecting: Sendable {
    func collectLLMs(ollamaBaseURL: URL) async -> LLMCollectionResult
    func unloadOllamaModel(name: String, ollamaBaseURL: URL) async throws
    func stopLLMServer(pid: Int32, force: Bool) throws
}

public protocol PortCollecting: Sendable {
    func collectListeningPorts() async -> [ListeningPort]
}

public protocol ContainerCollecting: Sendable {
    func collectContainers(customSocketPath: String?) async -> ContainerCollectionResult
    func startContainer(id: String, socketPath: String) async throws
    func stopContainer(id: String, socketPath: String) async throws
    func restartContainer(id: String, socketPath: String) async throws
    func removeContainer(id: String, force: Bool, socketPath: String) async throws
    func fetchContainerLogs(id: String, tail: Int, socketPath: String) async throws -> String
}

public protocol MemoryHogCollecting: Sendable {
    func collectTopMemoryHogs(limit: Int) async -> [MemoryHog]
}

public protocol ProcessSignaling: Sendable {
    func terminate(pid: Int32, executablePath: String?, processName: String?) throws
    func forceKill(pid: Int32, executablePath: String?, processName: String?) throws
}
