import AppKit
import Observation
import SwiftUI

public enum SettingsPane: String, CaseIterable {
    case general
    case collectors
    case about

    var toolbarItemIdentifier: NSToolbarItem.Identifier {
        NSToolbarItem.Identifier("dev.osyk.scuttle.settings.\(rawValue)")
    }

    var title: String {
        switch self {
        case .general: return "General"
        case .collectors: return "Collectors"
        case .about: return "About"
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .collectors: return "slider.horizontal.3"
        case .about: return "info.circle"
        }
    }

    var preferredSize: NSSize {
        switch self {
        case .general: return NSSize(width: 480, height: 325)
        case .collectors: return NSSize(width: 480, height: 470)
        case .about: return NSSize(width: 480, height: 290)
        }
    }
}

@MainActor
@Observable
final class SettingsRouter {
    var selectedPane: SettingsPane = .general
}

@MainActor
public final class SettingsWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private let store: MonitorStore
    private let router = SettingsRouter()
    private var window: NSWindow?

    public init(store: MonitorStore) {
        self.store = store
    }

    public func showSettings() {
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let initialPane = router.selectedPane
        let hosting = NSHostingController(rootView: SettingsPaneContainer(router: router, store: store))
        // Disable automatic NSHostingController window resizing so our top-left anchored
        // frame transition owns window geometry cleanly without upward drift.
        hosting.sizingOptions = []

        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialPane.preferredSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = initialPane.title
        win.toolbarStyle = .preference
        win.isReleasedWhenClosed = false
        win.delegate = self

        let toolbar = NSToolbar(identifier: "dev.osyk.scuttle.settings.toolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.selectedItemIdentifier = initialPane.toolbarItemIdentifier
        win.toolbar = toolbar

        win.contentViewController = hosting
        win.setContentSize(initialPane.preferredSize)
        win.center()

        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func selectPane(_ pane: SettingsPane, animate: Bool) {
        guard let win = window else { return }
        guard router.selectedPane != pane else { return }

        // Snapshot exact current top-left anchor BEFORE switching SwiftUI content
        let previousFrame = win.frame
        let topY = previousFrame.maxY
        let leftX = previousFrame.minX

        router.selectedPane = pane
        win.title = pane.title
        win.toolbar?.selectedItemIdentifier = pane.toolbarItemIdentifier

        let targetFrameSize = win.frameRect(forContentRect: NSRect(origin: .zero, size: pane.preferredSize)).size
        let updatedFrame = NSRect(
            x: leftX,
            y: topY - targetFrameSize.height,
            width: targetFrameSize.width,
            height: targetFrameSize.height
        )
        win.setFrame(updatedFrame, display: true, animate: animate)
    }

    @objc private func didSelectToolbarItem(_ sender: NSToolbarItem) {
        guard let pane = SettingsPane.allCases.first(where: { $0.toolbarItemIdentifier == sender.itemIdentifier }) else {
            return
        }
        selectPane(pane, animate: true)
    }

    // MARK: - NSToolbarDelegate

    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(\.toolbarItemIdentifier)
    }

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(\.toolbarItemIdentifier)
    }

    public func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(\.toolbarItemIdentifier)
    }

    public func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let pane = SettingsPane.allCases.first(where: { $0.toolbarItemIdentifier == itemIdentifier }) else {
            return nil
        }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = pane.title
        item.paletteLabel = pane.title
        item.image = NSImage(systemSymbolName: pane.symbolName, accessibilityDescription: pane.title)
        item.target = self
        item.action = #selector(didSelectToolbarItem(_:))
        return item
    }
}
