import Darwin
import Foundation

public struct ProcessDetails: Sendable, Equatable {
    public let pid: Int32
    public let ppid: Int32
    public let name: String
    public let executablePath: String?
    public let workingDirectory: String?
    public let arguments: [String]
    public let physicalFootprintBytes: UInt64
    public let startedAt: Date?

    public init(
        pid: Int32,
        ppid: Int32,
        name: String,
        executablePath: String?,
        workingDirectory: String?,
        arguments: [String],
        physicalFootprintBytes: UInt64,
        startedAt: Date? = nil
    ) {
        self.pid = pid
        self.ppid = ppid
        self.name = name
        self.executablePath = executablePath
        self.workingDirectory = workingDirectory
        self.arguments = arguments
        self.physicalFootprintBytes = physicalFootprintBytes
        self.startedAt = startedAt
    }
}

public enum ProcessGuardrails {
    private static let protectedProcessNames: Set<String> = [
        "launchd",
        "windowserver",
        "controlcenter",
        "loginwindow",
        "rapportd",
        "mdnsresponder",
        "sharingd",
        "airplayxpchelper",
        "dock",
        "finder",
        "systemuiserver",
        "kernel_task"
    ]

    private static let containerRuntimeProcessNames: Set<String> = [
        "com.docker.backend",
        "com.docker.virtualization",
        "com.docker.vpnkit",
        "vpnkit",
        "docker-proxy",
        "orbstack",
        "orbstack helper",
        "orbstack-helper",
        "limactl",
        "colima",
        "vz"
    ]

    private static let systemHiddenNames: Set<String> = [
        "apsd",
        "identityservicesd",
        "remoted",
        "bluetoothd",
        "cloudd",
        "nsurlsessiond",
        "symptomsd",
        "trustd",
        "usbmuxd",
        "WiFiAgent".lowercased()
    ]

    public static func isContainerRuntimeProxy(processName: String, executablePath: String?) -> Bool {
        let lowerName = processName.lowercased()
        if containerRuntimeProcessNames.contains(lowerName) {
            return true
        }
        if lowerName.hasPrefix("qemu-system-") || lowerName.hasPrefix("com.docker.") || lowerName.hasPrefix("orbstack") {
            return true
        }
        if let path = executablePath?.lowercased() {
            if path.contains("/orbstack.app/") || path.contains("/docker.app/") || path.contains("/colima") || path.contains("/lima/") {
                return true
            }
        }
        return false
    }

    public static func isProtected(
        pid: Int32,
        processName: String?,
        executablePath: String?,
        selfPID: Int32 = getpid()
    ) -> Bool {
        if pid <= 500 || pid == selfPID {
            return true
        }
        if let path = executablePath {
            if path.hasPrefix("/System/") || path.hasPrefix("/usr/libexec/") || path.hasPrefix("/sbin/") {
                return true
            }
        }
        if let name = processName {
            let lower = name.lowercased()
            if protectedProcessNames.contains(lower) {
                return true
            }
            if isContainerRuntimeProxy(processName: name, executablePath: executablePath) {
                return true
            }
        }
        return false
    }

    public static func isSystemProcess(
        pid: Int32,
        processName: String,
        executablePath: String?,
        selfPID: Int32 = getpid()
    ) -> Bool {
        if isProtected(pid: pid, processName: processName, executablePath: executablePath, selfPID: selfPID) {
            return true
        }
        let lower = processName.lowercased()
        if systemHiddenNames.contains(lower) || lower.hasPrefix("com.apple.") {
            return true
        }
        if let path = executablePath {
            if path.hasPrefix("/Library/Apple/") || path.hasPrefix("/System/Library/") {
                return true
            }
        }
        return false
    }

    private static let knownDevProcessNames: Set<String> = [
        "node", "bun", "deno", "tsx", "ts-node", "next-server",
        "python", "python3", "uvicorn", "gunicorn", "flask", "celery",
        "ruby", "puma", "bundle", "rails",
        "java", "kotlin", "gradle", "mvn",
        "go", "air", "dlv",
        "cargo", "rustc",
        "php", "php-fpm",
        "dotnet", "beam.smp", "elixir", "erl",
        "postgres", "postmaster", "mysqld", "mariadbd", "redis-server", "valkey-server",
        "mongod", "memcached", "clickhouse", "minio", "nats-server", "etcd", "consul",
        "nginx", "caddy", "haproxy", "traefik", "envoy",
        "vite", "esbuild", "webpack", "rspack", "hugo", "jekyll", "trunk",
        "swift", "vapor", "prisma", "cloudflared", "ngrok", "mailpit", "localstack", "temporal",
        "storybook", "supabase"
    ]

    private static let desktopAppHelperKeywords: [String] = [
        "inisafe", "crossex", "eeventmanager", "touchen", "veraport", "delfino",
        "ahnlab", "v3", "wizvera", "astx", "nosstarter", "anySign".lowercased(),
        "aside-daemon", "orca", "zed", "cursor", "code helper", "electron",
        "slack", "spotify", "raycast", "figma", "dropbox", "1password", "notion",
        "discord", "zoom", "teams", "skype", "kakaotalk", "line", "wechat",
        "chrome", "safari", "firefox", "arc", "brave", "opera",
        "antigravity", "language_server", "typescript-language-server", "clangd",
        "sourcekit-lsp", "rust-analyzer", "pyright", "eslint_d"
    ]

    private static let allowedDevAppBundles: [String] = [
        "/postgres.app/",
        "/dbngin.app/",
        "/mamp.app/",
        "/herd.app/"
    ]

    private static let allowedDevSystemRoots: [String] = [
        "/library/java/javavirtualmachines/",
        "/library/frameworks/python.framework/",
        "/library/developer/",
        "/usr/local/",
        "/opt/homebrew/"
    ]

    public static func classifyPort(
        pid: Int32,
        processName: String,
        executablePath: String?,
        workingDirectory: String?,
        arguments: [String],
        selfPID: Int32 = getpid()
    ) -> PortCategory {
        if isSystemProcess(pid: pid, processName: processName, executablePath: executablePath, selfPID: selfPID) {
            return .system
        }

        let lowerName = processName.lowercased()
        let lowerPath = executablePath?.lowercased() ?? ""
        let lowerArgsJoined = arguments.joined(separator: " ").lowercased()

        // Allow dedicated local DB macOS apps (e.g. Postgres.app) as dev
        if allowedDevAppBundles.contains(where: { lowerPath.contains($0) }) {
            return .dev
        }

        // Known desktop/security/IDE helper daemons -> .app
        if desktopAppHelperKeywords.contains(where: { lowerName.contains($0) || lowerPath.contains($0) }) {
            return .app
        }

        // Node/Python/Java helpers launched by IDEs or inside Application Support -> .app
        if lowerArgsJoined.contains("/library/application support/") ||
            lowerArgsJoined.contains(".vscode") ||
            lowerArgsJoined.contains("language-server") ||
            lowerArgsJoined.contains("language_server") ||
            lowerArgsJoined.contains("mcp-server") {
            return .app
        }

        // Developer runtimes installed in standard macOS SDK/JDK/Python/Homebrew roots -> .dev
        // (e.g. /Library/Java/JavaVirtualMachines/adoptopenjdk-8.jdk/Contents/Home/bin/java)
        if allowedDevSystemRoots.contains(where: { lowerPath.hasPrefix($0) }) {
            return .dev
        }

        // Processes running inside /Applications/*.app, ~/Applications/*.app, or other /Library/ -> .app
        if lowerPath.hasPrefix("/applications/") ||
            lowerPath.hasPrefix("/library/") ||
            (lowerPath.contains("/applications/") && lowerPath.contains(".app/")) {
            return .app
        }

        // Known developer runtimes, servers, DBs, proxies -> .dev
        if knownDevProcessNames.contains(lowerName) {
            return .dev
        }

        // Binaries installed via developer version managers -> .dev
        let devPathMarkers = [
            "/.nvm/", "/.volta/", "/.fnm/", "/.asdf/", "/.mise/",
            "/.pyenv/", "/.rbenv/", "/.sdkman/", "/.jenv/",
            "/.cargo/", "/.bun/", "/.venv/", "/venv/", "/node_modules/"
        ]
        if devPathMarkers.contains(where: { lowerPath.contains($0) }) {
            return .dev
        }

        // User-compiled binary running from a home project directory (e.g., Go/Rust/Swift server)
        let home = FileManager.default.homeDirectoryForCurrentUser.path.lowercased()
        if lowerPath.hasPrefix(home) &&
            !lowerPath.contains("/library/") &&
            !lowerPath.contains("/applications/") &&
            !lowerPath.contains(".app/") {
            return .dev
        }

        if let cwd = workingDirectory?.lowercased(),
           cwd.hasPrefix(home),
           cwd != home,
           !cwd.contains("/library/") {
            return .dev
        }

        return .app
    }

    private static let launchdServiceDaemons: Set<String> = [
        "postgres", "postmaster", "mysqld", "mariadbd", "redis-server", "valkey-server",
        "mongod", "memcached", "nginx", "caddy", "haproxy", "traefik", "envoy",
        "clickhouse", "minio", "nats-server", "etcd", "consul", "mailpit", "ollama",
        "php-fpm"
    ]

    /// Detects interactive dev servers whose parent shell/terminal exited (`ppid == 1`),
    /// excluding persistent launchd/Homebrew services like postgres or redis.
    public static func isOrphanDevServer(
        ppid: Int32,
        processName: String,
        category: PortCategory,
        isProtected: Bool
    ) -> Bool {
        guard category == .dev, !isProtected, ppid == 1 else {
            return false
        }
        return !launchdServiceDaemons.contains(processName.lowercased())
    }

    public static func extractCommandHint(processName: String, arguments: [String]) -> String? {
        guard arguments.count > 1 else { return nil }
        let lowerJoined = arguments.dropFirst().joined(separator: " ").lowercased()

        // Recognize popular developer frameworks first
        let frameworkPatterns: [(String, String)] = [
            ("next-server", "Next.js"),
            ("/.bin/next", "Next.js"),
            (" next dev", "Next.js"),
            (" next start", "Next.js"),
            ("vite", "Vite"),
            ("nuxt", "Nuxt"),
            ("nitropack", "Nitro"),
            ("astro", "Astro"),
            ("remix", "Remix"),
            ("storybook", "Storybook"),
            ("webpack", "Webpack"),
            ("rspack", "Rspack"),
            ("uvicorn", "Uvicorn"),
            ("fastapi", "FastAPI"),
            ("gunicorn", "Gunicorn"),
            ("manage.py", "Django"),
            ("flask", "Flask"),
            ("puma", "Rails"),
            ("spring", "Spring Boot")
        ]
        for (pattern, label) in frameworkPatterns {
            if lowerJoined.contains(pattern) {
                return label
            }
        }

        let lowerName = processName.lowercased()
        let scriptRunners: Set<String> = ["node", "bun", "deno", "python", "python3", "ruby", "java", "php"]

        if scriptRunners.contains(lowerName) {
            for (idx, arg) in arguments.dropFirst().enumerated() {
                if arg == "-m", idx + 2 < arguments.count {
                    return arguments[idx + 2]
                }
                if arg.hasPrefix("-") || arg.contains("=") { continue }
                let last = URL(fileURLWithPath: arg).lastPathComponent
                if !last.isEmpty && last != "index.js" && last != "cli.js" {
                    return last
                }
                let parent = URL(fileURLWithPath: arg).deletingLastPathComponent().lastPathComponent
                if !parent.isEmpty && parent != "." && parent != "/" {
                    return parent
                }
            }
        }
        return nil
    }
}

public enum ProcessTreeCalculator {
    public static func totalFootprint(rootPID: Int32, processes: [ProcessDetails]) -> UInt64 {
        var childrenByParent: [Int32: [Int32]] = [:]
        var footprintByPID: [Int32: UInt64] = [:]
        for proc in processes {
            childrenByParent[proc.ppid, default: []].append(proc.pid)
            footprintByPID[proc.pid] = proc.physicalFootprintBytes
        }

        var visited: Set<Int32> = []
        var stack: [Int32] = [rootPID]
        var total: UInt64 = 0

        while let current = stack.popLast() {
            guard visited.insert(current).inserted else { continue }
            total &+= footprintByPID[current] ?? 0
            if let children = childrenByParent[current] {
                stack.append(contentsOf: children)
            }
        }
        return total
    }
}

public struct LibprocProcessInspector: Sendable {
    public init() {}

    public func listAllPIDs() -> [Int32] {
        let initialCount = proc_listallpids(nil, 0)
        guard initialCount > 0 else { return [] }
        let capacity = Int(initialCount) + 64
        var pids = [Int32](repeating: 0, count: capacity)
        let bytesWritten = proc_listallpids(&pids, Int32(capacity * MemoryLayout<Int32>.stride))
        guard bytesWritten > 0 else { return [] }
        let actualCount = min(Int(bytesWritten), pids.count)
        return pids.prefix(actualCount).filter { $0 > 0 }
    }

    public func inspectProcess(pid: Int32, includeArguments: Bool = true) -> ProcessDetails? {
        var bsdInfo = proc_bsdinfo()
        let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let res = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, bsdSize)
        guard res == bsdSize else { return nil }

        let execPath = readExecutablePath(pid: pid)
        let rawName = withUnsafePointer(to: bsdInfo.pbi_name) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) * 2) { cStr in
                String(cString: cStr)
            }
        }
        let fallbackName = execPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "pid-\(pid)"
        let name = rawName.isEmpty ? fallbackName : rawName
        let cwd = readWorkingDirectory(pid: pid)
        let footprint = readPhysicalFootprint(pid: pid)
        let args = includeArguments ? readArguments(pid: pid) : []
        let startedAt = bsdInfo.pbi_start_tvsec > 0
            ? Date(timeIntervalSince1970: TimeInterval(bsdInfo.pbi_start_tvsec))
            : nil

        return ProcessDetails(
            pid: pid,
            ppid: Int32(bsdInfo.pbi_ppid),
            name: name,
            executablePath: execPath,
            workingDirectory: cwd,
            arguments: args,
            physicalFootprintBytes: footprint,
            startedAt: startedAt
        )
    }

    public func listAllProcesses(includeArguments: Bool = true) -> [ProcessDetails] {
        listAllPIDs().compactMap { inspectProcess(pid: $0, includeArguments: includeArguments) }
    }

    public func readExecutablePath(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return Self.decodeNullTerminatedCString(buffer)
    }

    private static func decodeNullTerminatedCString(_ buffer: [CChar]) -> String {
        let endIndex = buffer.firstIndex(of: 0) ?? buffer.endIndex
        let bytes = buffer[..<endIndex].map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    public func readWorkingDirectory(pid: Int32) -> String? {
        var vnodeInfo = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        let res = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnodeInfo, size)
        guard res == size else { return nil }
        let path = withUnsafePointer(to: vnodeInfo.pvi_cdir.vip_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { cStr in
                String(cString: cStr)
            }
        }
        return path.isEmpty ? nil : path
    }

    public func readPhysicalFootprint(pid: Int32) -> UInt64 {
        var rusage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &rusage) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { _ in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self))
            }
        }
        guard result == 0 else { return 0 }
        return rusage.ri_phys_footprint
    }

    public func readArguments(pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: Int = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return []
        }

        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else {
            return []
        }

        let argc: Int32 = buffer.withUnsafeBytes { raw in
            raw.load(as: Int32.self)
        }
        guard argc > 0, argc < 256 else { return [] }

        var offset = MemoryLayout<Int32>.size
        // Skip exec path
        while offset < size && buffer[offset] != 0 {
            offset += 1
        }
        // Skip trailing NULs after exec path
        while offset < size && buffer[offset] == 0 {
            offset += 1
        }

        var args: [String] = []
        args.reserveCapacity(Int(argc))
        var parsedCount = 0
        while offset < size && parsedCount < Int(argc) {
            let start = offset
            while offset < size && buffer[offset] != 0 {
                offset += 1
            }
            parsedCount += 1
            if offset > start, let str = String(bytes: buffer[start..<offset], encoding: .utf8) {
                args.append(str)
            }
            offset += 1
        }
        return args
    }
}

public enum MemoryHogAggregator {
    /// Aggregates per-process physical footprint into app-level groups (collapsing
    /// Chrome/Electron/Cursor/Orca helper subprocesses under their parent `.app` bundle)
    /// and returns the top memory consumers.
    public static func topHogs(
        from processes: [ProcessDetails],
        limit: Int = 5,
        selfPID: Int32 = getpid()
    ) -> [MemoryHog] {
        struct GroupAcc {
            var displayName: String
            var representativePID: Int32
            var maxPIDMemory: UInt64
            var processCount: Int
            var totalBytes: UInt64
            var iconPath: String?
            var isProtected: Bool
        }

        var groups: [String: GroupAcc] = [:]

        for proc in processes {
            guard proc.physicalFootprintBytes >= 10_485_760 else { continue } // ignore <10 MiB noise
            guard proc.pid != selfPID else { continue }

            let (key, displayName, iconPath) = groupIdentity(for: proc)
            let procProtected = ProcessGuardrails.isProtected(
                pid: proc.pid,
                processName: proc.name,
                executablePath: proc.executablePath,
                selfPID: selfPID
            )

            if var existing = groups[key] {
                existing.processCount += 1
                existing.totalBytes &+= proc.physicalFootprintBytes
                if proc.physicalFootprintBytes > existing.maxPIDMemory {
                    existing.maxPIDMemory = proc.physicalFootprintBytes
                    existing.representativePID = proc.pid
                }
                existing.isProtected = existing.isProtected || procProtected
                if existing.iconPath == nil {
                    existing.iconPath = iconPath
                }
                groups[key] = existing
            } else {
                groups[key] = GroupAcc(
                    displayName: displayName,
                    representativePID: proc.pid,
                    maxPIDMemory: proc.physicalFootprintBytes,
                    processCount: 1,
                    totalBytes: proc.physicalFootprintBytes,
                    iconPath: iconPath,
                    isProtected: procProtected
                )
            }
        }

        return groups
            .map { key, acc in
                MemoryHog(
                    id: key,
                    displayName: acc.displayName,
                    representativePID: acc.representativePID,
                    processCount: acc.processCount,
                    memoryBytes: acc.totalBytes,
                    iconPath: acc.iconPath,
                    isProtected: acc.isProtected
                )
            }
            .sorted { $0.memoryBytes > $1.memoryBytes }
            .prefix(max(1, limit))
            .map { $0 }
    }

    public static func extractTopAppBundlePath(from executablePath: String?) -> String? {
        guard let path = executablePath, !path.isEmpty else { return nil }
        // Find the outermost `.app/` bundle (so `Foo.app/Contents/Frameworks/Foo Helper.app/...` maps to `Foo.app`)
        guard let range = path.range(of: ".app/") else {
            return path.hasSuffix(".app") ? path : nil
        }
        return String(path[..<range.lowerBound]) + ".app"
    }

    private static func groupIdentity(for proc: ProcessDetails) -> (key: String, displayName: String, iconPath: String?) {
        if let appBundle = extractTopAppBundlePath(from: proc.executablePath) {
            let appName = URL(fileURLWithPath: appBundle).deletingPathExtension().lastPathComponent
            return ("app:\(appBundle.lowercased())", appName, appBundle)
        }
        return ("proc:\(proc.name.lowercased())", proc.name, proc.executablePath)
    }
}

public struct LibprocMemoryHogCollector: MemoryHogCollecting {
    private let inspector: LibprocProcessInspector

    public init(inspector: LibprocProcessInspector = LibprocProcessInspector()) {
        self.inspector = inspector
    }

    public func collectTopMemoryHogs(limit: Int = 5) async -> [MemoryHog] {
        let processes = inspector.listAllProcesses(includeArguments: false)
        return MemoryHogAggregator.topHogs(from: processes, limit: limit)
    }
}

public struct POSIXProcessSignaler: ProcessSignaling {
    private let inspector: LibprocProcessInspector

    public init(inspector: LibprocProcessInspector = LibprocProcessInspector()) {
        self.inspector = inspector
    }

    public func terminate(pid: Int32, executablePath: String?, processName: String?) throws {
        try sendSignal(SIGTERM, pid: pid, executablePath: executablePath, processName: processName)
    }

    public func forceKill(pid: Int32, executablePath: String?, processName: String?) throws {
        try sendSignal(SIGKILL, pid: pid, executablePath: executablePath, processName: processName)
    }

    private func sendSignal(_ sig: Int32, pid: Int32, executablePath: String?, processName: String?) throws {
        let resolvedPath = executablePath ?? inspector.readExecutablePath(pid: pid)
        let resolvedName = processName ?? inspector.inspectProcess(pid: pid, includeArguments: false)?.name
        if ProcessGuardrails.isProtected(pid: pid, processName: resolvedName, executablePath: resolvedPath) {
            throw ScuttleError.protectedProcess(pid)
        }
        if kill(pid, sig) != 0 {
            let err = errno
            if err != ESRCH {
                throw ScuttleError.signalFailed(pid: pid, errnoValue: err)
            }
        }
    }
}
