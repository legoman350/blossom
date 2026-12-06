import AppKit
import Carbon.HIToolbox

/// Switch Windows (⌥TAB): like ⌘TAB, but for windows on the current desktop.
///
/// Hold the modifier and press Tab to step through the windows, frontmost first; release
/// the modifier to switch. A quick tap jumps to the previous window. ⇧ steps backwards and
/// Esc cancels.
///
/// The list comes from `WindowEnumerator`, which only sees the current desktop, so picking
/// a window never switches desktops. There are no live thumbnails: window pictures need
/// Screen Recording (ruled out in AGENTS.md). Each entry shows the app icon, the window
/// title (read through Accessibility) and a small map of where the window is.
final class WindowSwitcher {
    private let modifiers: () -> UInt32  // Carbon flags of the Switch Windows shortcut

    private var windows: [TileableWindow] = []
    private var selection = 0
    private var timer: Timer?
    private var escape: [Hotkey] = []
    private var panel: SwitcherPanel?
    private var showWork: DispatchWorkItem?

    /// The panel appears only if the modifier is still held after this, so a quick tap
    /// switches without a flash.
    private static let panelDelay: TimeInterval = 0.15

    init(modifiers: @escaping () -> UInt32) {
        self.modifiers = modifiers
    }

    private var isActive: Bool { timer != nil }

    /// Called by both hotkeys. The first press opens the switcher; later presses move.
    func step(forward: Bool) {
        guard Permissions.isTrusted(prompt: true) else { return }
        if !isActive {
            windows = WindowEnumerator.tileableWindows(includeUnmovable: true)
            guard windows.count > 1 else {
                windows = []
                NSSound.beep()  // nothing to switch to
                return
            }
            selection = forward ? 1 : windows.count - 1
            start()
        } else {
            selection = (selection + (forward ? 1 : -1) + windows.count) % windows.count
            panel?.select(selection)
        }
    }

    private func start() {
        // Esc arrives while the modifier is still held, so register it with and without.
        let held = modifiers() & ~UInt32(shiftKey)
        escape = [held, 0].compactMap { mods in
            Hotkey(keyCode: UInt32(kVK_Escape), modifiers: mods) { [weak self] in self?.close() }
        }
        // Carbon hotkeys report presses, never the modifier's release, so poll the current
        // modifier state. NSEvent.modifierFlags is a plain read of the hardware state: no
        // event monitor, no Input Monitoring permission.
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            self?.checkModifiers()
        }
        let work = DispatchWorkItem { [weak self] in self?.showPanel() }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.panelDelay, execute: work)
    }

    private func checkModifiers() {
        let flags = NSEvent.modifierFlags
        let wanted = modifiers()
        // A shortcut with nothing to hold (an F-key on its own) can't be held to browse:
        // each press just switches to the previous window.
        let holdable = UInt32(optionKey | cmdKey | controlKey)
        guard wanted & holdable != 0 else { commit(selection); return }
        let stillHeld = (wanted & UInt32(optionKey) == 0 || flags.contains(.option))
            && (wanted & UInt32(cmdKey) == 0 || flags.contains(.command))
            && (wanted & UInt32(controlKey) == 0 || flags.contains(.control))
        if !stillHeld { commit(selection) }
    }

    private func showPanel() {
        guard isActive else { return }
        let screen = windows.first.flatMap { Geometry.screen(containing: $0.frame) } ?? NSScreen.main
        let panel = SwitcherPanel(windows: windows, screen: screen) { [weak self] index in self?.commit(index) }
        panel.select(selection)
        panel.present(on: screen)
        self.panel = panel
    }

    /// Raise the window first, then activate its app. In that order macOS brings forward
    /// *this* window, which is on the current desktop. Activating first can bring the app's
    /// last-used window instead, possibly on another desktop, and switch desktops.
    private func commit(_ index: Int) {
        guard isActive, windows.indices.contains(index) else { close(); return }
        let target = windows[index]
        close()
        AXUIElementSetMessagingTimeout(target.element, AX.messagingTimeout)
        AXUIElementPerformAction(target.element, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(target.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        if let app = NSRunningApplication(processIdentifier: target.pid) {
            TuckWindows.activate(app)
        }
    }

    private func close() {
        timer?.invalidate()
        timer = nil
        showWork?.cancel()
        showWork = nil
        escape = []  // deinit unregisters them
        panel?.orderOut(nil)
        panel = nil
        windows = []
    }
}

// MARK: Panel

/// The switcher's strip, laid out like ⌘TAB: one tile per window in a horizontal row, each
/// with the app icon, a small map of the window's position and the window title.
/// Non-activating, so the app you're in keeps focus until you pick.
private final class SwitcherPanel: NSPanel {
    private var tiles: [SwitcherTile] = []
    private let scroll = NSScrollView()
    private static let tileSize = NSSize(width: 128, height: 136)
    private static let spacing: CGFloat = 6
    private static let padding: CGFloat = 12

    init(windows: [TileableWindow], screen: NSScreen?, onPick: @escaping (Int) -> Void) {
        let size = Self.tileSize, spacing = Self.spacing, padding = Self.padding
        let stripWidth = CGFloat(windows.count) * size.width + CGFloat(max(0, windows.count - 1)) * spacing
        // As wide as the windows need, but never wider than the screen; beyond that it scrolls.
        let maxWidth = (screen?.visibleFrame.width ?? 1440) - 80
        let width = min(stripWidth, maxWidth - 2 * padding) + 2 * padding
        let height = size.height + 2 * padding
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]

        let background = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 18
        background.layer?.masksToBounds = true
        contentView = background

        let strip = NSView(frame: NSRect(x: 0, y: 0, width: stripWidth, height: size.height))
        for (i, window) in windows.enumerated() {
            let tile = SwitcherTile(window: window, frame: NSRect(x: CGFloat(i) * (size.width + spacing), y: 0,
                                                                 width: size.width, height: size.height))
            tile.onClick = { onPick(i) }
            strip.addSubview(tile)
            tiles.append(tile)
        }
        scroll.frame = NSRect(x: padding, y: padding, width: width - 2 * padding, height: size.height)
        scroll.documentView = strip
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false  // it follows the selection instead
        background.addSubview(scroll)
    }

    override var canBecomeKey: Bool { false }

    func select(_ index: Int) {
        for (i, tile) in tiles.enumerated() { tile.isSelected = i == index }
        if tiles.indices.contains(index) { tiles[index].scrollToVisible(tiles[index].bounds) }
    }

    func present(on screen: NSScreen?) {
        if let screen {
            let s = screen.visibleFrame
            setFrameOrigin(NSPoint(x: (s.midX - frame.width / 2).rounded(), y: (s.midY - frame.height / 2).rounded()))
        }
        orderFrontRegardless()
    }
}

private final class SwitcherTile: NSView {
    var onClick: (() -> Void)?
    var isSelected = false {
        didSet {
            needsDisplay = true
            titleField.textColor = isSelected ? .labelColor : .secondaryLabelColor
        }
    }
    private let titleField: NSTextField

    init(window: TileableWindow, frame: NSRect) {
        let app = NSRunningApplication(processIdentifier: window.pid)
        let appName = app?.localizedName ?? window.bundleID ?? "App"
        let title = AX.title(of: window.element).flatMap { $0.isEmpty ? nil : $0 } ?? appName
        titleField = NSTextField(wrappingLabelWithString: title)
        super.init(frame: frame)
        toolTip = "\(appName) — \(title)"

        // Big app icon, like ⌘TAB, with the position map as a badge in its corner.
        let icon = NSImageView(frame: NSRect(x: (frame.width - 72) / 2, y: frame.height - 82, width: 72, height: 72))
        icon.image = app?.icon
        icon.imageScaling = .scaleProportionallyUpOrDown
        addSubview(icon)

        let map = PositionMap(frame: NSRect(x: icon.frame.maxX - 30, y: icon.frame.minY - 2, width: 36, height: 24))
        map.window_ = window.frame
        addSubview(map)

        // Up to two lines of title under the icon, so windows of the same app can be told apart.
        titleField.font = .systemFont(ofSize: 11, weight: .medium)
        titleField.alignment = .center
        titleField.maximumNumberOfLines = 2
        titleField.lineBreakMode = .byTruncatingTail
        titleField.cell?.truncatesLastVisibleLine = true
        titleField.textColor = .secondaryLabelColor
        titleField.frame = NSRect(x: 6, y: 6, width: frame.width - 12, height: 30)
        addSubview(titleField)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        guard isSelected else { return }
        NSColor.labelColor.withAlphaComponent(0.15).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 12, yRadius: 12).fill()
    }

    override func mouseUp(with event: NSEvent) { onClick?() }
}

/// A tiny screen outline with the window's rectangle filled, so two windows of the same
/// app can still be told apart. Drawn on a backing plate so it reads on top of the icon.
private final class PositionMap: NSView {
    var window_: CGRect = .zero  // Accessibility coordinates

    override var isFlipped: Bool { true }  // AX coordinates grow downward too

    override func draw(_ dirtyRect: NSRect) {
        let plate = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
        plate.fill()
        let screenRect = (Geometry.screen(containing: window_) ?? NSScreen.main)
            .map { Geometry.axRect(fromCocoa: $0.frame) } ?? window_
        let outline = bounds.insetBy(dx: 3, dy: 3)
        NSColor.secondaryLabelColor.setStroke()
        NSBezierPath(roundedRect: outline, xRadius: 2, yRadius: 2).stroke()
        guard screenRect.width > 0, screenRect.height > 0 else { return }
        let sx = outline.width / screenRect.width, sy = outline.height / screenRect.height
        let r = window_.intersection(screenRect)
        guard !r.isNull else { return }
        let mapped = NSRect(x: outline.minX + (r.minX - screenRect.minX) * sx, y: outline.minY + (r.minY - screenRect.minY) * sy,
                            width: r.width * sx, height: r.height * sy).insetBy(dx: 1.5, dy: 1.5)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: mapped, xRadius: 1, yRadius: 1).fill()
    }
}
