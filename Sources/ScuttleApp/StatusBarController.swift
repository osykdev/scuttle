import AppKit
import ScuttleCore
import ServiceManagement
import SwiftUI

@MainActor
public final class StatusBarController: NSObject, NSPopoverDelegate, NSMenuDelegate {
    private let store: MonitorStore
    private let settingsController: SettingsWindowController
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private var contextMenu: NSMenu!
    private var launchAtLoginMenuItem: NSMenuItem!

    public init(store: MonitorStore, settingsController: SettingsWindowController) {
        self.store = store
        self.settingsController = settingsController
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        configurePopover()
        configureContextMenu()
        configureStatusButton()
        bindStoreCallbacks()
        observeWorkspaceNotifications()
        updateStatusItemAppearance()
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentSize = NSSize(width: 360, height: 500)

        let rootView = PopoverRootView(store: store)
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusButtonClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.imagePosition = .imageLeading
        button.toolTip = "Scuttle — Local Runtime & LLM Monitor"
    }

    private func configureContextMenu() {
        let menu = NSMenu()
        menu.delegate = self

        let refreshItem = NSMenuItem(title: "Refresh Now", action: #selector(refreshNow), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        self.launchAtLoginMenuItem = loginItem
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Scuttle", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        self.contextMenu = menu
    }

    private func bindStoreCallbacks() {
        store.onStatusItemUpdate = { [weak self] in
            self?.updateStatusItemAppearance()
        }
        store.onRequestClosePopover = { [weak self] in
            self?.closePopover()
        }
        store.onRequestOpenSettings = { [weak self] in
            self?.openSettings()
        }
    }

    private func observeWorkspaceNotifications() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(
            self,
            selector: #selector(handleSystemSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleSystemWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    public func updateStatusItemAppearance() {
        guard let button = statusItem.button else { return }
        let style = store.settings.menuBarStyle
        let memory = store.snapshot.memory

        switch style {
        case .memoryOnly:
            button.image = nil
            button.imagePosition = .noImage
            let pct = memory.totalBytes > 0 ? memory.usedPercentage : 0
            button.attributedTitle = Self.buildPercentageOnlyTitle(usedPercentage: pct)

        case .dotOnly:
            button.image = Self.buildStandaloneDotImage(pressure: memory.pressure)
            button.imagePosition = .imageOnly
            button.attributedTitle = NSAttributedString(string: "")

        case .iconOnly:
            button.image = ScuttleBrandIcon.menuBarTemplateImage()
            button.imagePosition = .imageOnly
            button.attributedTitle = NSAttributedString(string: "")

        case .iconAndDot:
            button.image = ScuttleBrandIcon.menuBarTemplateImage()
            button.imagePosition = .imageLeading
            button.attributedTitle = Self.buildDotAndMemoryTitle(
                pressure: memory.pressure,
                usedPercentage: nil
            )

        case .iconAndGauge:
            button.image = ScuttleBrandIcon.menuBarTemplateImage()
            button.imagePosition = .imageLeading
            button.attributedTitle = Self.buildMiniGaugeTitle(
                usedRatio: memory.usedRatio,
                pressure: memory.pressure
            )

        case .iconAndMemory:
            button.image = ScuttleBrandIcon.menuBarTemplateImage()
            button.imagePosition = .imageLeading
            let pct = memory.totalBytes > 0 ? memory.usedPercentage : nil
            button.attributedTitle = Self.buildDotAndMemoryTitle(
                pressure: memory.pressure,
                usedPercentage: pct
            )
        }
    }

    private static func buildStandaloneDotImage(pressure: MemoryPressure) -> NSImage {
        let canvas = NSSize(width: 14, height: 16)
        let dotDiameter: CGFloat = 7.5
        let color = pressureColor(for: pressure)
        let image = NSImage(size: canvas, flipped: false) { _ in
            let rect = NSRect(
                x: (canvas.width - dotDiameter) / 2.0,
                y: (canvas.height - dotDiameter) / 2.0,
                width: dotDiameter,
                height: dotDiameter
            )
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func buildPercentageOnlyTitle(usedPercentage: Int) -> NSAttributedString {
        let digitFont = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .semibold)
        let pctFont = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        let result = NSMutableAttributedString()
        result.append(NSAttributedString(string: "\(usedPercentage)", attributes: [.font: digitFont]))
        result.append(NSAttributedString(string: "%", attributes: [.font: pctFont, .baselineOffset: 0.5]))
        return result
    }

    private static func pressureColor(for pressure: MemoryPressure) -> NSColor {
        switch pressure {
        case .normal: return .systemGreen
        case .warn: return .systemOrange
        case .critical: return .systemRed
        }
    }

    private static func spacerAttachment(width: CGFloat) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.image = NSImage(size: NSSize(width: width, height: 1))
        attachment.bounds = NSRect(x: 0, y: 0, width: width, height: 1)
        return NSAttributedString(attachment: attachment)
    }

    private static func buildDotAndMemoryTitle(
        pressure: MemoryPressure,
        usedPercentage: Int?
    ) -> NSAttributedString {
        let digitFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        let pctFont = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        let result = NSMutableAttributedString()

        // Tight 3pt optical spacing after bespoke Scuttle glyph
        result.append(spacerAttachment(width: 3.0))

        let dotDiameter: CGFloat = 5.5
        let dotColor = pressureColor(for: pressure)
        let dotImage = NSImage(size: NSSize(width: dotDiameter, height: dotDiameter), flipped: false) { rect in
            dotColor.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        dotImage.isTemplate = false

        let attachment = NSTextAttachment()
        attachment.image = dotImage
        let yOffset = ((digitFont.capHeight - dotDiameter) / 2.0).rounded(.toNearestOrAwayFromZero)
        attachment.bounds = NSRect(x: 0, y: yOffset, width: dotDiameter, height: dotDiameter)
        result.append(NSAttributedString(attachment: attachment))

        if let usedPercentage {
            result.append(spacerAttachment(width: 3.0))
            result.append(
                NSAttributedString(
                    string: "\(usedPercentage)",
                    attributes: [.font: digitFont]
                )
            )
            result.append(
                NSAttributedString(
                    string: "%",
                    attributes: [.font: pctFont, .baselineOffset: 0.4]
                )
            )
        }

        return result
    }

    private static func buildMiniGaugeTitle(
        usedRatio: Double,
        pressure: MemoryPressure
    ) -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        let result = NSMutableAttributedString()
        result.append(spacerAttachment(width: 4.0))

        let gaugeSize = NSSize(width: 22.0, height: 6.5)
        let fillColor = pressureColor(for: pressure)
        let clamped = max(0.08, min(1.0, usedRatio))

        let gaugeImage = NSImage(size: gaugeSize, flipped: false) { rect in
            let track = NSBezierPath(roundedRect: rect, xRadius: 3.25, yRadius: 3.25)
            NSColor.gray.withAlphaComponent(0.35).setFill()
            track.fill()

            let fillRect = NSRect(x: 0, y: 0, width: rect.width * clamped, height: rect.height)
            let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 3.25, yRadius: 3.25)
            fillColor.setFill()
            fillPath.fill()
            return true
        }
        gaugeImage.isTemplate = false

        let attachment = NSTextAttachment()
        attachment.image = gaugeImage
        let yOffset = ((font.capHeight - gaugeSize.height) / 2.0).rounded(.toNearestOrAwayFromZero)
        attachment.bounds = NSRect(x: 0, y: yOffset, width: gaugeSize.width, height: gaugeSize.height)
        result.append(NSAttributedString(attachment: attachment))

        return result
    }

    // MARK: - User Interaction

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover(sender)
            return
        }
        if event.type == .rightMouseUp || (event.type == .leftMouseUp && event.modifierFlags.contains(.control)) {
            closePopover()
            statusItem.menu = contextMenu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            togglePopover(sender)
        }
    }

    public func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            closePopover()
        } else {
            openPopover()
        }
    }

    public func openPopover() {
        guard let button = statusItem.button else { return }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    public func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    // MARK: - NSPopoverDelegate

    public func popoverWillShow(_ notification: Notification) {
        store.setPopoverOpen(true)
    }

    public func popoverDidClose(_ notification: Notification) {
        store.setPopoverOpen(false)
    }

    // MARK: - NSMenuDelegate & Actions

    public func menuWillOpen(_ menu: NSMenu) {
        let isEnabled = (SMAppService.mainApp.status == .enabled)
        launchAtLoginMenuItem.state = isEnabled ? .on : .off
    }

    @objc private func refreshNow() {
        Task { await store.refreshFull(showFeedback: true) }
    }

    @objc private func openSettings() {
        closePopover()
        settingsController.showSettings()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            store.postFeedback("Launch at Login requires running Scuttle.app")
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    @objc private func handleSystemSleep() {
        store.setSystemAsleep(true)
    }

    @objc private func handleSystemWake() {
        store.setSystemAsleep(false)
    }
}
