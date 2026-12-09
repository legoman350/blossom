import AppKit

/// One floating app's icon. Left click tucks or shows the app; right click (or
/// control-click) opens its menu. Dimmed means tucked away (hidden or minimized).
///
/// Normally it's drawn inside Blossom's own menu bar item (`MenuBarGroup`). With grouping
/// turned off in Settings it has a menu bar item of its own.
final class TrayEntry: NSObject {
    let bundleID: String
    private var statusItem: NSStatusItem?
    private weak var controller: TuckController?
    private var image: NSImage?
    private let created = Date()

    init(bundleID: String, controller: TuckController) {
        self.bundleID = bundleID
        self.controller = controller
        super.init()
    }

    /// Gives the app its own menu bar item, or takes it away.
    func setSeparate(_ separate: Bool) {
        guard separate != (statusItem != nil) else { return }
        guard separate else { remove(); return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(clicked(_:))
        _ = item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item
    }

    var name: String { app?.localizedName ?? bundleID }

    var app: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }
    }

    /// How the icon looks right now.
    func icon() -> MenuBarGroupView.Icon {
        let hidden = app?.isHidden ?? false
        let minimized = !hidden && (app.map { TuckWindows.isMinimized(pid: $0.processIdentifier) } ?? false)
        // macOS loads app icons in the background and hands out a blank placeholder meanwhile.
        // Fetch it again on the first few refreshes so a placeholder can't stick.
        if image == nil || Date().timeIntervalSince(created) < 10 { image = app.flatMap(Self.menuBarIcon) ?? image }
        let hint = hidden ? "click to show" : minimized ? "minimized; click to restore" : "click to tuck away"
        return .init(id: bundleID, image: image, dimmed: hidden || minimized, toolTip: "\(name) — \(hint)")
    }

    func refreshAppearance() {
        guard let button = statusItem?.button, app != nil else { return }
        let icon = icon()
        button.image = icon.image
        button.alphaValue = icon.dimmed ? 0.45 : 1.0
        button.toolTip = icon.toolTip
    }

    private static func menuBarIcon(for app: NSRunningApplication) -> NSImage? {
        guard let icon = app.icon else { return nil }
        // NSImage.lockFocus is deprecated; draw through a handler instead.
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            NSGraphicsContext.current?.imageInterpolation = .high
            icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            return true
        }
        image.isTemplate = false
        return image
    }

    @objc private func clicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp || (event?.modifierFlags.contains(.control) ?? false)
        if isRightClick {
            showMenu()
        } else {
            controller?.toggle(bundleID: bundleID)
        }
    }

    private func showMenu() {
        guard let button = statusItem?.button, let controller else { return }
        let menu = controller.buildMenu(for: self)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 5), in: button)
    }

    func remove() {
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
    }
}
