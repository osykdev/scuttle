import ScuttleCore
import SwiftUI

struct ContainersSection: View {
    let store: MonitorStore

    private var subtitle: String {
        if store.isFiltering { return "\(store.filteredContainers.count) matching" }
        let result = store.snapshot.containerResult
        guard result.isAvailable else { return "offline" }
        let stopped = result.containers.filter(\.isDeadOrStopped).count
        let paused = result.containers.count - result.runningCount - stopped
        var counts = ["\(result.runningCount) running"]
        if paused > 0 { counts.append("\(paused) paused") }
        if stopped > 0 { counts.append("\(stopped) stopped") }
        return counts.joined(separator: " · ")
    }

    var body: some View {
        let containers = store.filteredContainers
        VStack(spacing: 5) {
            SectionHeaderRow(store: store, section: .containers, subtitle: subtitle)
                .help("Search by name to manage stopped containers. Use Scuttle… for cleanup.")
            if !store.isSectionCollapsed(.containers) {
                if !store.snapshot.containerResult.isAvailable {
                    offlineView
                } else if !containers.isEmpty {
                    ControlCenterCard {
                        VStack(spacing: 0) {
                            ForEach(Array(containers.enumerated()), id: \.element.id) { index, container in
                                if index > 0 { HairlineDivider() }
                                containerRow(container)
                            }
                        }
                    }
                }
            }
        }
    }

    private var offlineView: some View {
        HStack(spacing: 6) {
            Text("No container runtime active")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            if let app = store.availableContainerAppToLaunch() {
                Button("Launch \(app.name)") {
                    store.launchApplication(at: app.path, name: app.name)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.accentColor)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
    }

    private func containerRow(_ container: ContainerInfo) -> some View {
        RuntimeRow(store: store, item: .container(container.id)) {
            Image(systemName: "cube").accessibilityHidden(true)
            Text(container.name)
                .font(.system(size: 12, weight: .semibold))
                .truncationMode(.middle)
            if container.state != .running {
                Text(container.state.rawValue).foregroundStyle(.secondary).fixedSize()
            } else if let port = container.primaryHostPort {
                Text(verbatim: ":\(port)").foregroundStyle(.secondary).fixedSize()
            }
            Spacer(minLength: 0)
            if let used = container.memoryBytes {
                Text(ByteFormatting.memory(used))
                    .monospacedDigit()
                    .fixedSize()
                    .help(memoryTooltip(used: used, limit: container.memoryLimitBytes))
            }
        } details: {
            Text([container.image, container.statusText].filter { !$0.isEmpty }.joined(separator: " · "))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if !container.ports.isEmpty {
                Text(container.ports.map { ":\($0.hostPort) → \($0.containerPort)/\($0.protocolName)" }.joined(separator: " · "))
            }
            HStack {
                if container.state.isRunning, let port = container.primaryHostPort {
                    NativePillButton(title: "Open") { store.openInBrowser(port: port) }
                }
                NativePillButton(title: "Copy logs") { store.copyContainerLogs(container) }
                Spacer()
                if container.state != .paused {
                    NativePillButton(
                        title: container.state.isRunning ? "Stop" : "Start",
                        tone: container.state.isRunning ? .destructive : .accent,
                        isBusy: store.busyItemIDs.contains(container.id)
                    ) { store.toggleContainer(container) }
                }
            }
        }
        .contextMenu {
            if container.state.isRunning {
                Button("Stop Container") { store.stopContainer(container) }
                Button("Restart Container") { store.restartContainer(container) }
            } else if container.isDeadOrStopped {
                Button("Start Container") { store.startContainer(container) }
                Button("Remove Container", role: .destructive) { store.removeContainer(container) }
            }
            if !container.ports.isEmpty {
                Divider()
                ForEach(container.ports, id: \.hostPort) { mapping in
                    Button("Open http://localhost:\(String(mapping.hostPort))") {
                        store.openInBrowser(port: mapping.hostPort)
                    }
                }
            }
            Divider()
            Button("Copy Last 100 Logs") {
                store.copyContainerLogs(container)
            }
            Button("Copy Container ID (\(container.shortID))") {
                store.copyToPasteboard(container.shortID, label: "Copied container ID \(container.shortID)")
            }
        }
    }

    private func memoryTooltip(used: UInt64, limit: UInt64?) -> String {
        if let limit, limit > 0 {
            return "\(ByteFormatting.memory(used)) / \(ByteFormatting.gigabytes(limit))"
        }
        return ByteFormatting.memory(used)
    }
}
