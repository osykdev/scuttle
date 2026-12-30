import ScuttleCore
import SwiftUI

struct WorkspacesView: View {
    let store: MonitorStore

    var body: some View {
        let workspaces = store.filteredWorkspaces
        VStack(spacing: 10) {
            LocalLLMsSection(store: store)
            VStack(spacing: 5) {
                HStack {
                    Text("Projects").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text("\(workspaces.count) active").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .frame(height: 18)
                .padding(.horizontal, 3)
                if workspaces.isEmpty {
                    Text(store.isFiltering ? "No matching projects" : "No active projects")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 10)
                } else {
                    ControlCenterCard {
                        VStack(spacing: 0) {
                            ForEach(Array(workspaces.enumerated()), id: \.element.id) { index, workspace in
                                if index > 0 { HairlineDivider() }
                                WorkspaceRow(store: store, workspace: workspace)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct WorkspaceRow: View {
    let store: MonitorStore
    let workspace: ProjectWorkspace
    @State private var expanded = false

    var body: some View {
        VStack(spacing: 0) {
            Button {
                expanded.toggle()
            } label: {
                NativeHoverRow {
                    HStack(spacing: 9) {
                        Image(systemName: workspace.isStandalone ? "cube" : "folder")
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(workspace.name)
                                .font(.system(size: 12, weight: .semibold))
                                .truncationMode(.middle)
                            Text(workspace.memberSummary)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if workspace.hasOrphans { StatusBadge(title: "Orphan", color: .orange) }
                        if workspace.totalMemoryBytes > 0 {
                            Text(ByteFormatting.memory(workspace.totalMemoryBytes)).fixedSize()
                        }
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 10)
                    }
                    .frame(minHeight: 33)
                }
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .contextMenu {
                if let root = workspace.rootPath {
                    Button("Reveal Folder in Finder") { store.revealInFinder(path: root) }
                }
            }
            if expanded {
                VStack(spacing: 7) {
                    ForEach(workspace.ports) { port in
                        member(name: port.processName, port: port.port, bytes: port.memoryBytes)
                            .help("PID \(port.pid) · \(port.detailLine)")
                            .contextMenu {
                                Button("Open in Browser") { store.openInBrowser(port: port.port) }
                                Button("Stop Server", role: .destructive) { store.terminatePort(port) }
                                    .disabled(port.isProtected)
                            }
                    }
                    ForEach(workspace.containers) { container in
                        member(name: container.name, port: container.primaryHostPort, bytes: container.memoryBytes)
                            .help(container.detailLine)
                            .contextMenu {
                                ForEach(container.ports, id: \.hostPort) { mapping in
                                    Button("Open :\(String(mapping.hostPort))") { store.openInBrowser(port: mapping.hostPort) }
                                }
                                Button("Stop Container", role: .destructive) { store.stopContainer(container) }
                            }
                    }
                    if workspace.stoppableCount > 0 {
                        NativePillButton(title: workspace.stoppableCount > 1 ? "Stop project" : "Stop", tone: .accent) {
                            store.stopWorkspace(workspace)
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .padding(.leading, 34)
                .padding(.trailing, 9)
                .padding(.bottom, 9)
            }
        }
        .font(.system(size: 11.5))
        .monospacedDigit()
        .lineLimit(1)
    }

    private func member(name: String, port: UInt16?, bytes: UInt64?) -> some View {
        HStack(spacing: 5) {
            Text(verbatim: port.map { ":\($0)" } ?? "—")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.accentColor)
                .frame(width: 48, alignment: .leading)
            Text(name).truncationMode(.middle)
            Spacer(minLength: 0)
            if let bytes, bytes > 0 {
                Text(ByteFormatting.memory(bytes)).foregroundStyle(.secondary).fixedSize()
            }
        }
        .contentShape(Rectangle())
    }
}
