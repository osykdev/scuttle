import AppKit
import ScuttleCore
import SwiftUI

struct PopoverRootView: View {
    @Bindable var store: MonitorStore
    @FocusState private var isSearchFocused: Bool

    @State private var searching = false
    @State private var listHeight: CGFloat = 370

    var body: some View {
        VStack(spacing: 0) {
            if store.isScuttleDrawerOpen {
                ScuttleReclaimSheet(store: store)
            } else {
                VStack(spacing: 9) {
                    UnifiedMemoryCard(
                        memory: store.snapshot.memory,
                        llmBytes: store.snapshot.llmResult.totalMemoryBytes,
                        topHogs: store.snapshot.topMemoryHogs
                    )
                    HairlineDivider()
                    controls.frame(height: 27)
                }
                .padding(.horizontal, 13)
                .padding(.top, 10)
                .padding(.bottom, 11)
                results
                HairlineDivider()
                footerBar
            }
        }
        .frame(width: 360)
        .background(keyboardShortcutsLayer)
        .focusable()
        .focusEffectDisabled()
        .onChange(of: store.viewMode) { store.selectedItem = nil }
        .onChange(of: store.searchText) { store.selectedItem = nil }
        .onChange(of: store.isPopoverOpen) {
            if !store.isPopoverOpen { searching = false }
        }
        .onChange(of: store.isScuttleDrawerOpen) { store.selectedItem = nil }
        .onKeyPress(.downArrow) {
            guard !store.isScuttleDrawerOpen, store.viewMode == .runtime else { return .ignored }
            store.moveSelection(delta: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard !store.isScuttleDrawerOpen, store.viewMode == .runtime else { return .ignored }
            store.moveSelection(delta: -1)
            return .handled
        }
        .onKeyPress(.return) {
            guard !store.isScuttleDrawerOpen, store.viewMode == .runtime else { return .ignored }
            return store.triggerPrimaryActionForSelection() ? .handled : .ignored
        }
        .onKeyPress(keys: [.delete]) { press in
            guard !store.isScuttleDrawerOpen, store.viewMode == .runtime else { return .ignored }
            guard press.modifiers.contains(.command) else { return .ignored }
            return store.triggerDestructiveActionForSelection() ? .handled : .ignored
        }
        .onKeyPress(.escape) {
            if store.isScuttleDrawerOpen {
                store.isScuttleDrawerOpen = false
            } else if !store.searchText.isEmpty {
                store.searchText = ""
            } else if searching {
                searching = false
            } else if store.selectedItem != nil {
                store.selectedItem = nil
            } else {
                store.onRequestClosePopover?()
            }
            return .handled
        }
    }

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                Group {
                    if store.viewMode == .projects {
                        WorkspacesView(store: store)
                    } else {
                        VStack(spacing: 10) {
                            ForEach(store.visibleSections) { section in
                                sectionView(for: section)
                                    .draggable(section.rawValue)
                                    .dropDestination(for: String.self) { items, _ in
                                        guard let raw = items.first,
                                              let source = PopoverSection(rawValue: raw),
                                              source != section else { return false }
                                        store.moveSection(source, before: section)
                                        return true
                                    }
                            }
                        }
                    }
                }
                .padding(.horizontal, 13)
                .padding(.bottom, 12)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { listHeight = $0 }
            }
            .frame(height: min(listHeight, 400))
            .onChange(of: store.selectedItem) { _, newValue in
                if let scrollID = newValue?.scrollID {
                    proxy.scrollTo(scrollID)
                }
            }
        }
    }

    private var controls: some View {
        HStack {
            if searching {
                TextField("Filter…", text: $store.searchText)
                    .textFieldStyle(.roundedBorder)
                    .focused($isSearchFocused)
                    .onAppear { isSearchFocused = true }
                NativePillButton(title: "Done") {
                    store.searchText = ""
                    searching = false
                }
            } else {
                HStack(spacing: 0) {
                    ForEach(PopoverViewMode.allCases) { mode in
                        let selected = store.viewMode == mode
                        Button {
                            store.viewMode = mode
                        } label: {
                            Text(mode.label)
                                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? .primary : .secondary)
                                .frame(width: 71, height: 23)
                                .background(selected ? Color.primary.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(2)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
                Spacer()
                Button {
                    searching = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 27, height: 27)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Filter")
                .help("Filter models, ports, projects and containers, including stopped containers (⌘F)")
            }
        }
    }

    @ViewBuilder
    private func sectionView(for section: PopoverSection) -> some View {
        switch section {
        case .localLLMs:
            LocalLLMsSection(store: store)
        case .activePorts:
            ActivePortsSection(store: store)
        case .containers:
            ContainersSection(store: store)
        }
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            Button {
                store.isScuttleDrawerOpen = true
            } label: {
                HStack(spacing: 7) {
                    Image(nsImage: ScuttleBrandIcon.menuBarTemplateImage())
                        .renderingMode(.template)
                        .accessibilityHidden(true)
                    Text("Scuttle…").font(.system(size: 12, weight: .semibold))
                }
                .fixedSize()
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .help("Review memory and container cleanup")
            if let feedback = store.feedbackMessage {
                Text(feedback)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(height: 28)
                    .help(feedback)
            }
            Spacer(minLength: 0)
            utilityButtons
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
    }

    private var utilityButtons: some View {
        HStack(spacing: 2) {
            FooterButton(symbol: "arrow.clockwise", title: "Refresh (⌘R)") {
                Task { await store.refreshFull(showFeedback: true) }
            }
            .keyboardShortcut("r")
            FooterButton(symbol: "gearshape", title: "Settings (⌘,)") {
                store.onRequestOpenSettings?()
            }
            .keyboardShortcut(",")
            FooterButton(symbol: "power", title: "Quit Scuttle (⌘Q)", isDestructive: true) {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .fixedSize()
    }

    private var keyboardShortcutsLayer: some View {
        Group {
            Button("") {
                guard !store.isScuttleDrawerOpen else { return }
                searching = true
                isSearchFocused = true
            }
            .keyboardShortcut("f", modifiers: .command)
            Button("") { store.isScuttleDrawerOpen.toggle() }
                .keyboardShortcut("k", modifiers: .command)
            if store.isScuttleDrawerOpen { utilityButtons }
        }
        .labelsHidden()
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
}

private struct FooterButton: View {
    let symbol: String
    let title: String
    var isDestructive = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 22, height: 22)
                .foregroundStyle(hovered ? (isDestructive ? Color.red : .primary) : .secondary)
                .background {
                    if hovered {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(isDestructive ? Color.red.opacity(0.16) : Color.primary.opacity(0.09))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
        .onHover { hovered = $0 }
    }
}
