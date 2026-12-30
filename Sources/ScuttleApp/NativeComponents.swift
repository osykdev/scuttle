import AppKit
import ScuttleCore
import SwiftUI

@MainActor
enum AppIconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(for path: String?) -> NSImage? {
        guard let path, !path.isEmpty else { return nil }
        if let cached = cache[path] {
            return cached
        }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 16, height: 16)
        cache[path] = icon
        return icon
    }
}

struct ControlCenterCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct SectionHeaderRow: View {
    let store: MonitorStore
    let section: PopoverSection
    let subtitle: String
    var canCollapse = true

    @State private var isHovered = false

    var body: some View {
        let collapsed = store.isSectionCollapsed(section)
        let reorder = store.viewMode == .runtime
        HStack(spacing: 5) {
            if canCollapse && !store.isFiltering {
                Button {
                    store.toggleSectionCollapsed(section)
                } label: {
                    HStack(spacing: 4) {
                        Text(section.title)
                        if collapsed {
                            Image(systemName: "chevron.right").font(.caption2)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
            } else {
                Text(section.title)
            }
            if reorder {
                HStack(spacing: 1) {
                    if store.canMoveSection(section, delta: -1) {
                        reorderButton(systemName: "chevron.up", tooltip: "Move \(section.title) up") {
                            store.moveSection(section, delta: -1)
                        }
                    }
                    if store.canMoveSection(section, delta: 1) {
                        reorderButton(systemName: "chevron.down", tooltip: "Move \(section.title) down") {
                            store.moveSection(section, delta: 1)
                        }
                    }
                }
                .opacity(isHovered ? 1 : 0)
                .allowsHitTesting(isHovered)
            }
            Spacer(minLength: 2)
            Group {
                if section == .activePorts && !store.isFiltering {
                    @Bindable var store = store
                    Menu {
                        Picker("Port filter", selection: $store.portFilterMode) {
                            ForEach(PortFilterMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: { Text(subtitle) }
                    .controlSize(.small)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Filter ports")
                } else {
                    Text(subtitle)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
        .font(.system(size: 12, weight: .semibold))
        .frame(height: 18)
        .padding(.horizontal, 3)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu {
            if canCollapse && !store.isFiltering {
                Button(collapsed ? "Expand Section" : "Collapse Section") {
                    store.toggleSectionCollapsed(section)
                }
            }
            if reorder {
                Button("Move Up") { store.moveSection(section, delta: -1) }
                    .disabled(!store.canMoveSection(section, delta: -1))
                Button("Move Down") { store.moveSection(section, delta: 1) }
                    .disabled(!store.canMoveSection(section, delta: 1))
            }
        }
    }

    private func reorderButton(systemName: String, tooltip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.07))
                )
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }
}

struct NativeHoverRow<Content: View>: View {
    let isSelected: Bool
    let content: Content
    @State private var isHovered = false

    init(isSelected: Bool = false, @ViewBuilder content: () -> Content) {
        self.isSelected = isSelected
        self.content = content()
    }

    var body: some View {
        content
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(rowBackground)
            .contentShape(Rectangle())
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.12)) {
                    isHovered = hovering
                }
            }
    }

    private var rowBackground: Color {
        if isSelected {
            return Color.accentColor.opacity(0.14)
        }
        return isHovered ? Color.primary.opacity(0.055) : Color.clear
    }
}

struct RuntimeRow<Heading: View, Details: View>: View {
    let store: MonitorStore
    let item: PopoverSelectableItem
    @ViewBuilder let heading: Heading
    @ViewBuilder let details: Details
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                expanded.toggle()
                store.selectedItem = item
            } label: {
                NativeHoverRow(isSelected: store.selectedItem == item) {
                    HStack(spacing: 7) {
                        heading
                        Image(systemName: expanded ? "chevron.up" : "ellipsis")
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                    }
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                    .frame(height: 20)
                }
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityHint("Show or hide details and actions")
            if expanded {
                VStack(alignment: .leading, spacing: 6) { details }
                    .font(.system(size: 11))
                    .padding([.horizontal, .bottom], 9)
            }
        }
        .id(item.scrollID)
    }
}

struct NativePillButton: View {
    enum Tone {
        case neutral
        case accent
        case destructive
    }

    let title: String
    var tone: Tone = .neutral
    var isBusy: Bool = false
    let action: () -> Void

    @Environment(\.controlSize) private var controlSize
    @State private var isHovered = false

    var body: some View {
        let mini = controlSize == .mini
        Button(action: action) {
            HStack(spacing: 4) {
                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(title)
                    .font(.system(size: mini ? 10.5 : 11, weight: .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, mini ? 5 : 8)
            .padding(.vertical, mini ? 1.5 : 3.5)
            .foregroundStyle(tone == .accent ? Color.accentColor : .primary)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(backgroundColor)
            )
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .onHover { hovering in
            isHovered = hovering
        }
    }

    private var backgroundColor: Color {
        switch tone {
        case .neutral:
            return Color.primary.opacity(isHovered ? 0.13 : 0.08)
        case .accent:
            return Color.accentColor.opacity(isHovered ? 0.24 : 0.15)
        case .destructive:
            return isHovered ? Color.red.opacity(0.18) : Color.primary.opacity(0.08)
        }
    }
}

struct StatusBadge: View {
    let title: String
    let color: Color

    var body: some View {
        HStack(spacing: 3.5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.primary)
        }
        .fixedSize()
    }
}

struct HairlineDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
    }
}
