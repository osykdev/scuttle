import ScuttleCore
import SwiftUI

struct ActivePortsSection: View {
    let store: MonitorStore

    private var ports: [ListeningPort] { store.filteredPorts }

    var body: some View {
        VStack(spacing: 5) {
            let filter = store.isFiltering ? "matching" : store.portFilterMode.label.lowercased()
            SectionHeaderRow(store: store, section: .activePorts, subtitle: "\(ports.count) \(filter)")
            if !store.isSectionCollapsed(.activePorts) {
                ControlCenterCard {
                    if ports.isEmpty {
                        emptyView
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(ports.enumerated()), id: \.element.id) { index, item in
                                if index > 0 { HairlineDivider() }
                                portRow(item)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var emptyView: some View {
        if store.isFiltering {
            Text("No matching ports")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
        } else {
            let hidden = store.hiddenPortCount
            HStack(spacing: 6) {
                Text(store.portFilterMode == .devOnly ? "No dev servers listening" : "No ports listening")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                if hidden > 0 {
                    Button("Show \(String(hidden)) app/sys") {
                        store.portFilterMode = .all
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
    }

    private func portRow(_ item: ListeningPort) -> some View {
        let title = item.isOrphan ? item.processName : item.projectName ?? item.processName
        return RuntimeRow(store: store, item: .port(item.id)) {
            Text(verbatim: ":\(item.port)")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(item.category == .dev && !item.isProtected ? Color.accentColor : .secondary)
                .frame(width: 49, alignment: .leading)
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .truncationMode(.middle)
                .layoutPriority(1)
            if item.isOrphan {
                StatusBadge(title: "Orphan", color: .orange)
            } else if title != item.processName {
                Text(item.processName).foregroundStyle(.secondary)
            }
            if item.isProtected {
                Image(systemName: "lock").accessibilityLabel("Protected")
            }
            Spacer(minLength: 0)
            if item.memoryBytes > 0 {
                Text(ByteFormatting.memory(item.memoryBytes)).monospacedDigit().fixedSize()
            }
        } details: {
            HStack(spacing: 5) {
                if let icon = AppIconCache.icon(for: MemoryHogAggregator.extractTopAppBundlePath(from: item.executablePath)) {
                    Image(nsImage: icon)
                }
                Text(verbatim: "\(item.processName) · PID \(item.pid) · \(item.bindAddress)")
                if let uptime = item.uptimeLabel() { Text(uptime) }
            }
            if let hint = item.commandHint, hint != item.processName, !hint.isEmpty {
                Text(hint).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let path = item.shortenedCWD {
                Text(path).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(path)
            }
            HStack {
                NativePillButton(title: "Open") { store.openInBrowser(port: item.port) }
                NativePillButton(title: "Copy address") {
                    store.copyToPasteboard("localhost:\(item.port)", label: "Copied localhost:\(item.port)")
                }
                Spacer()
                if !item.isProtected {
                    NativePillButton(title: "Stop", tone: .destructive) {
                        store.terminatePort(item)
                    }
                }
            }
        }
        .contextMenu {
            Button("Open http://localhost:\(String(item.port))") {
                store.openInBrowser(port: item.port)
            }
            Button("Copy Address (localhost:\(String(item.port)))") {
                store.copyToPasteboard("localhost:\(item.port)", label: "Copied localhost:\(item.port)")
            }
            Button("Copy PID (\(String(item.pid)))") {
                store.copyToPasteboard(String(item.pid), label: "Copied PID \(item.pid)")
            }
            if let cwd = item.workingDirectory, !cwd.isEmpty {
                Button("Reveal Folder in Finder") {
                    store.revealInFinder(path: cwd)
                }
            }
            Divider()
            Button("Terminate (SIGTERM)") {
                store.terminatePort(item, force: false)
            }
            .disabled(item.isProtected)

            Button("Force Kill (SIGKILL)", role: .destructive) {
                store.terminatePort(item, force: true)
            }
            .disabled(item.isProtected)

            Divider()
            Button("Ignore Port :\(String(item.port))") {
                store.ignorePort(item.port)
            }
        }
    }
}
