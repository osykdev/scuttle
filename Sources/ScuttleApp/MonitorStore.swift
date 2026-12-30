import AppKit
import Foundation
import Observation
import ScuttleCore

public enum PopoverViewMode: String, CaseIterable, Identifiable, Sendable {
    case runtime
    case projects

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .runtime: return "Runtime"
        case .projects: return "Projects"
        }
    }
}

public enum PopoverSelectableItem: Hashable, Sendable {
    case llm(String)
    case port(String)
    case container(String)

    public var scrollID: String {
        switch self {
        case .llm(let id): return "llm:\(id)"
        case .port(let id): return "port:\(id)"
        case .container(let id): return "ctr:\(id)"
        }
    }
}

@MainActor
@Observable
public final class MonitorStore {
    private static let settingsKey = "dev.osyk.scuttle.settings.v1"

    public private(set) var snapshot: ScuttleSnapshot = .empty
    public private(set) var isRefreshing: Bool = false
    public private(set) var feedbackMessage: String?
    public private(set) var busyItemIDs: Set<String> = []
    public private(set) var isPopoverOpen: Bool = false
    public private(set) var isSystemAsleep: Bool = false

    public var searchText: String = ""
    public var portFilterMode: PortFilterMode = .devOnly
    public var viewMode: PopoverViewMode = .runtime
    public var isScuttleDrawerOpen: Bool = false
    public var selectedItem: PopoverSelectableItem? = nil
    public var settings: ScuttleSettings {
        didSet {
            saveSettings()
            reconfigurePolling()
            onStatusItemUpdate?()
        }
    }

    public var onStatusItemUpdate: (() -> Void)?
    public var onRequestClosePopover: (() -> Void)?
    public var onRequestOpenSettings: (() -> Void)?

    private let coordinator: ScuttleCoordinator
    private let defaults: UserDefaults
    private var pollingTask: Task<Void, Never>?
    private var feedbackTask: Task<Void, Never>?
    private var activeRefreshInFlight: Bool = false

    public init(
        coordinator: ScuttleCoordinator = ScuttleCoordinator(),
        defaults: UserDefaults = .standard
    ) {
        self.coordinator = coordinator
        self.defaults = defaults
        self.settings = Self.loadSettings(from: defaults)
    }

    // MARK: - Derived Filtered Views

    private var normalizedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public var filteredLLMs: [LocalLLM] {
        let q = normalizedQuery
        guard !q.isEmpty else { return snapshot.llmResult.models }
        return snapshot.llmResult.models.filter {
            $0.name.lowercased().contains(q) ||
            $0.runtime.rawValue.lowercased().contains(q) ||
            $0.metadataLine.lowercased().contains(q)
        }
    }

    public var filteredPorts: [ListeningPort] {
        let effectiveMode: PortFilterMode = normalizedQuery.isEmpty ? portFilterMode : .all
        let visible = SnapshotReconciler.visiblePorts(
            from: snapshot.ports,
            filterMode: effectiveMode
        )
        let q = normalizedQuery
        guard !q.isEmpty else { return visible }
        return visible.filter {
            ":\($0.port)".contains(q) ||
            String($0.port).contains(q) ||
            $0.processName.lowercased().contains(q) ||
            $0.detailLine.lowercased().contains(q) ||
            String($0.pid).contains(q)
        }
    }

    public var hiddenPortCount: Int {
        guard normalizedQuery.isEmpty else { return 0 }
        return SnapshotReconciler.hiddenNonIgnoredCount(
            from: snapshot.ports,
            filterMode: portFilterMode
        )
    }

    public var isFiltering: Bool { !normalizedQuery.isEmpty }

    private func matches(_ container: ContainerInfo, query: String) -> Bool {
        container.name.lowercased().contains(query) ||
        container.image.lowercased().contains(query) ||
        container.shortID.lowercased().contains(query) ||
        container.ports.contains { ":\($0.hostPort)".contains(query) }
    }

    public var filteredContainers: [ContainerInfo] {
        let q = normalizedQuery
        return snapshot.containerResult.containers.filter {
            q.isEmpty ? !$0.isDeadOrStopped : matches($0, query: q)
        }
    }

    public var reclaimPlan: ReclaimPlan {
        ReclaimPlan(snapshot: snapshot)
    }

    public var filteredWorkspaces: [ProjectWorkspace] {
        let all = WorkspaceGrouper.group(
            ports: snapshot.ports,
            containers: snapshot.containerResult.containers
        )
        let q = normalizedQuery
        guard !q.isEmpty else { return all }
        return all.filter { ws in
            ws.name.lowercased().contains(q) ||
            ws.ports.contains {
                ":\($0.port)".contains(q) ||
                $0.processName.lowercased().contains(q) ||
                $0.detailLine.lowercased().contains(q)
            } ||
            ws.containers.contains { matches($0, query: q) }
        }
    }

    public var visibleSections: [PopoverSection] {
        settings.sectionOrder.filter {
            $0 != .containers || !settings.hideEmptySections || snapshot.containerResult.isAvailable
        }
    }

    public func canMoveSection(_ section: PopoverSection, delta: Int) -> Bool {
        let visible = visibleSections
        guard let idx = visible.firstIndex(of: section) else { return false }
        let target = idx + delta
        return target >= 0 && target < visible.count
    }

    public func moveSection(_ section: PopoverSection, delta: Int) {
        let visible = visibleSections
        guard let visibleIdx = visible.firstIndex(of: section) else { return }
        let targetVisibleIdx = visibleIdx + delta
        guard targetVisibleIdx >= 0 && targetVisibleIdx < visible.count else { return }
        let neighbor = visible[targetVisibleIdx]

        var order = settings.sectionOrder
        guard let fromIdx = order.firstIndex(of: section),
              let toIdx = order.firstIndex(of: neighbor) else { return }
        order.swapAt(fromIdx, toIdx)
        settings.sectionOrder = ScuttleSettings.normalizedSectionOrder(order)
    }

    public func moveSection(_ source: PopoverSection, before target: PopoverSection) {
        guard source != target else { return }
        var order = settings.sectionOrder
        guard let fromIdx = order.firstIndex(of: source),
              let toIdx = order.firstIndex(of: target) else { return }
        let item = order.remove(at: fromIdx)
        order.insert(item, at: min(toIdx, order.count))
        settings.sectionOrder = ScuttleSettings.normalizedSectionOrder(order)
    }

    public func isSectionCollapsed(_ section: PopoverSection) -> Bool {
        if !normalizedQuery.isEmpty {
            return false
        }
        return settings.collapsedSections.contains(section)
    }

    public var orderedSelectableItems: [PopoverSelectableItem] {
        guard viewMode == .runtime, !isScuttleDrawerOpen else { return [] }
        var items: [PopoverSelectableItem] = []
        for section in visibleSections {
            guard !isSectionCollapsed(section) else { continue }
            switch section {
            case .localLLMs:
                items.append(contentsOf: filteredLLMs.map { .llm($0.id) })
            case .activePorts:
                items.append(contentsOf: filteredPorts.map { .port($0.id) })
            case .containers:
                items.append(contentsOf: filteredContainers.map { .container($0.id) })
            }
        }
        return items
    }

    public func moveSelection(delta: Int) {
        let items = orderedSelectableItems
        guard !items.isEmpty else {
            selectedItem = nil
            return
        }
        guard let current = selectedItem, let idx = items.firstIndex(of: current) else {
            selectedItem = delta >= 0 ? items.first : items.last
            return
        }
        let nextIdx = (idx + delta + items.count) % items.count
        selectedItem = items[nextIdx]
    }

    public func triggerPrimaryActionForSelection() -> Bool {
        guard let selectedItem, orderedSelectableItems.contains(selectedItem) else { return false }
        switch selectedItem {
        case .llm(let id):
            guard let model = filteredLLMs.first(where: { $0.id == id }) else { return false }
            unloadModel(model)
            return true
        case .port(let id):
            guard let port = filteredPorts.first(where: { $0.id == id }) else { return false }
            openInBrowser(port: port.port)
            return true
        case .container(let id):
            guard let container = filteredContainers.first(where: { $0.id == id }) else { return false }
            guard container.state != .paused else { return false }
            toggleContainer(container)
            return true
        }
    }

    public func triggerDestructiveActionForSelection() -> Bool {
        guard let selectedItem, orderedSelectableItems.contains(selectedItem) else { return false }
        switch selectedItem {
        case .llm(let id):
            guard let model = filteredLLMs.first(where: { $0.id == id }) else { return false }
            unloadModel(model)
            return true
        case .port(let id):
            guard let port = filteredPorts.first(where: { $0.id == id }) else { return false }
            terminatePort(port, force: false)
            return true
        case .container(let id):
            guard let container = filteredContainers.first(where: { $0.id == id }) else { return false }
            if container.state.isRunning {
                stopContainer(container)
                return true
            }
            return false
        }
    }

    public func availableContainerAppToLaunch() -> (name: String, path: String)? {
        let candidates: [(String, String)] = [
            ("OrbStack", "/Applications/OrbStack.app"),
            ("Docker Desktop", "/Applications/Docker.app")
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.1) }
    }

    public func launchApplication(at path: String, name: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            Task { @MainActor in
                if let error {
                    self?.postFeedback("Failed to launch \(name): \(error.localizedDescription)")
                } else {
                    self?.postFeedback("Launching \(name)…")
                }
            }
        }
    }

    public func toggleSectionCollapsed(_ section: PopoverSection) {
        if settings.collapsedSections.contains(section) {
            settings.collapsedSections.remove(section)
        } else {
            settings.collapsedSections.insert(section)
        }
    }

    // MARK: - Lifecycle & Adaptive Polling

    public func startInitialLoad() {
        Task {
            let mem = await coordinator.collectMemoryOnly()
            self.snapshot = ScuttleSnapshot(
                timestamp: Date(),
                memory: mem,
                topMemoryHogs: self.snapshot.topMemoryHogs,
                llmResult: self.snapshot.llmResult,
                ports: self.snapshot.ports,
                containerResult: self.snapshot.containerResult
            )
            self.onStatusItemUpdate?()
        }
        reconfigurePolling()
    }

    public func setPopoverOpen(_ open: Bool) {
        guard isPopoverOpen != open else { return }
        isPopoverOpen = open
        if !open {
            searchText = ""
            selectedItem = nil
            isScuttleDrawerOpen = false
        }
        reconfigurePolling()
        if open {
            Task { await refreshFull() }
        }
    }

    public func setSystemAsleep(_ asleep: Bool) {
        guard isSystemAsleep != asleep else { return }
        isSystemAsleep = asleep
        reconfigurePolling()
        if !asleep {
            Task {
                if isPopoverOpen {
                    await refreshFull()
                } else if settings.menuBarStyle.requiresClosedBackgroundMemoryCheck {
                    await refreshMemoryOnly()
                }
            }
        }
    }

    private func reconfigurePolling() {
        pollingTask?.cancel()
        pollingTask = nil

        let mode = AdaptivePollingPolicy.mode(
            isPopoverOpen: isPopoverOpen,
            isSystemAsleep: isSystemAsleep,
            settings: settings
        )

        switch mode {
        case .suspended:
            return
        case .activeFull(let seconds):
            pollingTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(seconds))
                    guard !Task.isCancelled else { break }
                    await self?.refreshFull()
                }
            }
        case .closedMemoryOnly(let seconds):
            pollingTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(seconds))
                    guard !Task.isCancelled else { break }
                    await self?.refreshMemoryOnly()
                }
            }
        }
    }

    public func refreshFull(showFeedback: Bool = false) async {
        guard !activeRefreshInFlight else { return }
        activeRefreshInFlight = true
        isRefreshing = true
        defer {
            activeRefreshInFlight = false
            isRefreshing = false
        }

        let currentSettings = settings
        let fresh = await coordinator.collectFullSnapshot(settings: currentSettings)
        snapshot = fresh
        onStatusItemUpdate?()
        if showFeedback {
            postFeedback("Refreshed all collectors")
        }
    }

    public func refreshMemoryOnly() async {
        let mem = await coordinator.collectMemoryOnly()
        snapshot = ScuttleSnapshot(
            timestamp: Date(),
            memory: mem,
            topMemoryHogs: snapshot.topMemoryHogs,
            llmResult: snapshot.llmResult,
            ports: snapshot.ports,
            containerResult: snapshot.containerResult
        )
        onStatusItemUpdate?()
    }

    private func scheduleSettleRefresh() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            await self?.refreshFull()
        }
    }

    // MARK: - Actions

    public func unloadModel(_ model: LocalLLM) {
        guard !busyItemIDs.contains(model.id) else { return }
        busyItemIDs.insert(model.id)
        let currentSettings = settings
        Task {
            defer { busyItemIDs.remove(model.id) }
            do {
                try await coordinator.unloadModel(model, settings: currentSettings)
                let verb = model.canUnloadViaAPI ? "Unloaded" : "Stopped"
                postFeedback("\(verb) \(model.name) (\(ByteFormatting.compactMemory(model.memoryBytes)))")
                scheduleSettleRefresh()
            } catch {
                postFeedback(error.localizedDescription)
            }
        }
    }

    public func forceStopLLMServer(_ model: LocalLLM) {
        do {
            try coordinator.forceStopLLMServer(model)
            postFeedback("Force-killed \(model.name)")
            scheduleSettleRefresh()
        } catch {
            postFeedback(error.localizedDescription)
        }
    }

    public func unloadAllOllamaModels() {
        let models = snapshot.llmResult.apiUnloadableModels
        guard !models.isEmpty else { return }
        let currentSettings = settings
        Task {
            do {
                let result = try await coordinator.unloadAllAPIModels(from: models, settings: currentSettings)
                postFeedback("Unloaded \(result.count) models (\(ByteFormatting.compactMemory(result.freedBytes)) freed)")
                scheduleSettleRefresh()
            } catch {
                postFeedback(error.localizedDescription)
            }
        }
    }

    public func terminatePort(_ port: ListeningPort, force: Bool = false) {
        guard !port.isProtected else {
            postFeedback("Protected system process cannot be terminated")
            return
        }
        do {
            try coordinator.terminatePort(port, force: force)
            let sig = force ? "SIGKILL" : "SIGTERM"
            postFeedback("Sent \(sig) to \(port.processName) (:\(port.port))")
            scheduleSettleRefresh()
        } catch {
            postFeedback(error.localizedDescription)
        }
    }

    public func ignorePort(_ portNumber: UInt16) {
        var updated = Set(settings.ignoredPorts)
        updated.insert(portNumber)
        settings.ignoredPorts = Array(updated).sorted()
        postFeedback("Ignored port :\(portNumber)")
        Task { await refreshFull() }
    }

    public func toggleContainer(_ container: ContainerInfo) {
        if container.state.isRunning {
            stopContainer(container)
        } else if container.isDeadOrStopped {
            startContainer(container)
        }
    }

    public func startContainer(_ container: ContainerInfo) {
        guard let socketPath = snapshot.containerResult.socketPath else { return }
        guard !busyItemIDs.contains(container.id) else { return }
        busyItemIDs.insert(container.id)
        Task {
            defer { busyItemIDs.remove(container.id) }
            do {
                try await coordinator.containerCollector.startContainer(id: container.id, socketPath: socketPath)
                postFeedback("Started \(container.name)")
                scheduleSettleRefresh()
            } catch {
                postFeedback(error.localizedDescription)
            }
        }
    }

    public func stopContainer(_ container: ContainerInfo) {
        guard let socketPath = snapshot.containerResult.socketPath else { return }
        guard !busyItemIDs.contains(container.id) else { return }
        busyItemIDs.insert(container.id)
        Task {
            defer { busyItemIDs.remove(container.id) }
            do {
                try await coordinator.containerCollector.stopContainer(id: container.id, socketPath: socketPath)
                postFeedback("Stopped \(container.name)")
                scheduleSettleRefresh()
            } catch {
                postFeedback(error.localizedDescription)
            }
        }
    }

    public func restartContainer(_ container: ContainerInfo) {
        guard let socketPath = snapshot.containerResult.socketPath else { return }
        guard !busyItemIDs.contains(container.id) else { return }
        busyItemIDs.insert(container.id)
        Task {
            defer { busyItemIDs.remove(container.id) }
            do {
                try await coordinator.containerCollector.restartContainer(id: container.id, socketPath: socketPath)
                postFeedback("Restarted \(container.name)")
                scheduleSettleRefresh()
            } catch {
                postFeedback(error.localizedDescription)
            }
        }
    }

    public func copyContainerLogs(_ container: ContainerInfo) {
        guard let socketPath = snapshot.containerResult.socketPath else { return }
        Task {
            do {
                let logs = try await coordinator.containerCollector.fetchContainerLogs(
                    id: container.id,
                    tail: 100,
                    socketPath: socketPath
                )
                let content = logs.isEmpty ? "(No logs available)" : logs
                copyToPasteboard(content, label: "Copied last 100 logs of \(container.name)")
            } catch {
                postFeedback(error.localizedDescription)
            }
        }
    }

    public func removeContainer(_ container: ContainerInfo) {
        guard let socketPath = snapshot.containerResult.socketPath else { return }
        guard !busyItemIDs.contains(container.id) else { return }
        busyItemIDs.insert(container.id)
        Task {
            defer { busyItemIDs.remove(container.id) }
            do {
                try await coordinator.containerCollector.removeContainer(id: container.id, force: false, socketPath: socketPath)
                postFeedback("Removed \(container.name)")
                scheduleSettleRefresh()
            } catch {
                postFeedback(error.localizedDescription)
            }
        }
    }

    public func stopWorkspace(_ workspace: ProjectWorkspace) {
        let socketPath = snapshot.containerResult.socketPath
        Task {
            let result = await coordinator.stopWorkspace(workspace, socketPath: socketPath)
            var parts: [String] = []
            if result.portsStopped > 0 { parts.append("\(result.portsStopped) proc") }
            if result.containersStopped > 0 { parts.append("\(result.containersStopped) ctr") }
            let detail = parts.isEmpty ? "nothing active" : parts.joined(separator: " · ")
            postFeedback("Stopped \(workspace.name) (\(detail))")
            scheduleSettleRefresh()
        }
    }

    public func executeScuttle(selection: Set<ReclaimCategory>) {
        let plan = reclaimPlan
        let currentSettings = settings
        let socketPath = snapshot.containerResult.socketPath
        isScuttleDrawerOpen = false

        Task {
            var freedBytes: UInt64 = 0
            var prunedCount = 0
            var stoppedCount = 0

            if selection.contains(.unloadOllamaLLMs), !plan.ollamaModels.isEmpty {
                if let res = try? await coordinator.unloadAllAPIModels(from: plan.ollamaModels, settings: currentSettings) {
                    freedBytes &+= res.freedBytes
                }
            }

            if selection.contains(.stopOrphanServers) {
                var seenPIDs: Set<Int32> = []
                for port in plan.orphanPorts where seenPIDs.insert(port.pid).inserted {
                    if (try? coordinator.terminatePort(port, force: false)) != nil {
                        freedBytes &+= port.memoryBytes
                        stoppedCount += 1
                    }
                }
            }

            if selection.contains(.stopActiveDevServers) {
                var seenPIDs: Set<Int32> = []
                for port in plan.activeDevPorts where seenPIDs.insert(port.pid).inserted {
                    if (try? coordinator.terminatePort(port, force: false)) != nil {
                        freedBytes &+= port.memoryBytes
                        stoppedCount += 1
                    }
                }
            }

            if selection.contains(.pruneDeadMCPContainers), let socketPath, !plan.deadMCPContainers.isEmpty {
                prunedCount += await coordinator.pruneDeadContainers(plan.deadMCPContainers, socketPath: socketPath)
            }

            if selection.contains(.pruneDeadOtherContainers), let socketPath, !plan.deadOtherContainers.isEmpty {
                prunedCount += await coordinator.pruneDeadContainers(plan.deadOtherContainers, socketPath: socketPath)
            }

            if selection.contains(.stopRunningContainers), let socketPath {
                for c in plan.runningContainers {
                    if (try? await coordinator.containerCollector.stopContainer(id: c.id, socketPath: socketPath)) != nil {
                        freedBytes &+= c.memoryBytes ?? 0
                        stoppedCount += 1
                    }
                }
            }

            var summaryParts: [String] = []
            if freedBytes >= 1_048_576 {
                summaryParts.append("Freed ~\(ByteFormatting.compactMemory(freedBytes))")
            }
            if stoppedCount > 0 {
                summaryParts.append("\(stoppedCount) stopped")
            }
            if prunedCount > 0 {
                summaryParts.append("\(prunedCount) pruned")
            }
            postFeedback(summaryParts.isEmpty ? "Nothing to scuttle" : "Scuttled · " + summaryParts.joined(separator: " · "))
            scheduleSettleRefresh()
        }
    }

    // MARK: - Desktop Helpers

    public func openInBrowser(port: UInt16) {
        guard let url = URL(string: "http://localhost:\(port)") else { return }
        NSWorkspace.shared.open(url)
        postFeedback("Opened localhost:\(port)")
    }

    public func copyToPasteboard(_ text: String, label: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        postFeedback(label)
    }

    public func revealInFinder(path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path)
    }

    public func postFeedback(_ message: String) {
        feedbackMessage = message
        feedbackTask?.cancel()
        feedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled else { return }
            self?.feedbackMessage = nil
        }
    }

    // MARK: - Persistence

    private func saveSettings() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.settingsKey)
    }

    private static func loadSettings(from defaults: UserDefaults) -> ScuttleSettings {
        guard let data = defaults.data(forKey: settingsKey),
              let decoded = try? JSONDecoder().decode(ScuttleSettings.self, from: data) else {
            return ScuttleSettings()
        }
        return decoded
    }
}
