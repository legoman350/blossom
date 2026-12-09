import AppKit

/// Blossom's icon and the floating apps' icons inside ONE menu bar item.
///
/// macOS decides where each menu bar item goes, and there's no public way to keep several
/// next to each other: other apps' icons end up in between. Inside a single item nothing can.
/// A faint capsule and a divider show that they belong together.
///
/// The view only draws. Clicks go to the status item's button, which asks `index(at:)` which
/// icon was hit; that keeps the system's own behavior (⌘-drag to move the item) working.
final class MenuBarGroupView: NSView {
    struct Icon {
        let id: String  // bundle ID
        let image: NSImage?
        let dimmed: Bool
        let toolTip: String
    }

    private static let cell: CGFloat = 26      // width per icon
    private static let iconSize: CGFloat = 18
    private static let padding: CGFloat = 3    // between the background and the item's edge
    private static let radius: CGFloat = 6     // a softly rounded rectangle, not a full capsule
    private static let dividerSpace: CGFloat = 5

    private(set) var icons: [Icon] = []
    private let blossom = NSImageView()
    private var views: [NSImageView] = []

    /// The pressed icon (0 = Blossom), lit while its menu is open.
    var highlighted: Int? { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        blossom.image = MenuBarIcon.make(size: Self.iconSize)
        addSubview(blossom)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    static func width(icons: Int) -> CGFloat { 2 * padding + cell * CGFloat(icons + 1) + dividerSpace }

    /// Returns false if nothing changed, so the regular refresh doesn't redraw for nothing.
    @discardableResult
    func update(_ new: [Icon]) -> Bool {
        let same = new.count == icons.count && zip(new, icons).allSatisfy {
            $0.id == $1.id && $0.image === $1.image && $0.dimmed == $1.dimmed && $0.toolTip == $1.toolTip
        }
        guard !same else { return false }
        icons = new
        views.forEach { $0.removeFromSuperview() }
        views = new.map { icon in
            let view = NSImageView()
            view.image = icon.image
            view.alphaValue = icon.dimmed ? 0.45 : 1
            addSubview(view)
            return view
        }
        needsLayout = true
        needsDisplay = true
        return true
    }

    /// Clicks belong to the button underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The area of one icon: 0 is Blossom, 1... are the apps.
    func rect(of index: Int) -> NSRect {
        let x = Self.padding + CGFloat(index) * Self.cell + (index > 0 ? Self.dividerSpace : 0)
        return NSRect(x: x, y: 0, width: Self.cell, height: bounds.height)
    }

    /// Always an icon: the few points around them count toward the nearest one.
    func index(at x: CGFloat) -> Int {
        let first = rect(of: 0).maxX + Self.dividerSpace / 2
        guard !icons.isEmpty, x >= first else { return 0 }
        return min(icons.count, max(1, 1 + Int((x - rect(of: 1).minX) / Self.cell)))
    }

    override func layout() {
        super.layout()
        for (i, view) in ([blossom] + views).enumerated() {
            let r = rect(of: i)
            view.frame = NSRect(x: r.midX - Self.iconSize / 2, y: ((bounds.height - Self.iconSize) / 2).rounded(),
                                width: Self.iconSize, height: Self.iconSize)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let capsule = bounds, height = bounds.height  // the full height of the menu bar
        // labelColor follows the menu bar: dark on a light bar, light on a dark one.
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: capsule, xRadius: Self.radius, yRadius: Self.radius).fill()
        if let highlighted {
            NSColor.labelColor.withAlphaComponent(0.18).setFill()
            let r = rect(of: highlighted)
            NSBezierPath(roundedRect: NSRect(x: r.minX, y: capsule.minY + 2, width: r.width, height: height - 4), xRadius: Self.radius - 2, yRadius: Self.radius - 2).fill()
        }
        NSColor.labelColor.withAlphaComponent(0.3).setFill()
        NSRect(x: rect(of: 0).maxX + Self.dividerSpace / 2 - 0.5, y: capsule.midY - 7, width: 1, height: 14).fill()
    }
}

/// Owns Blossom's menu bar item, in either form: the plain icon with its menu, or the group.
final class MenuBarController: NSObject {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu: NSMenu
    private let group = MenuBarGroupView()
    private var isGrouped = false

    var onAppClick: ((String) -> Void)?
    var appMenu: ((String) -> NSMenu?)?

    init(menu: NSMenu) {
        self.menu = menu
        super.init()
        statusItem.button?.image = MenuBarIcon.make()
        statusItem.menu = menu
        statusItem.button?.target = self
        statusItem.button?.action = #selector(clicked)
        _ = statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    /// The floating apps to show in the group. Empty: just Blossom's plain icon.
    func show(_ icons: [MenuBarGroupView.Icon]) {
        guard let button = statusItem.button else { return }
        guard !icons.isEmpty else {
            guard isGrouped else { return }
            isGrouped = false
            group.update([])
            group.removeFromSuperview()
            button.removeAllToolTips()
            button.image = MenuBarIcon.make()
            statusItem.length = NSStatusItem.squareLength
            statusItem.menu = menu
            return
        }
        let changed = group.update(icons)
        defer { layoutGroup(in: button, icons: icons.count) }  // every time: the menu bar's height can change with the display
        guard changed else { return }
        if !isGrouped {
            isGrouped = true
            // With a menu attached the button never reports clicks; we open it ourselves.
            statusItem.menu = nil
            button.image = nil
            button.clipsToBounds = false  // the group is taller than the button
            button.addSubview(group)
        }
        statusItem.length = MenuBarGroupView.width(icons: icons.count)
        button.setAccessibilityLabel("Blossom")
        button.removeAllToolTips()
        for i in 1...icons.count {  // the text is looked up when it shows, below
            button.addToolTip(group.rect(of: i), owner: self, userData: UnsafeMutableRawPointer(bitPattern: i))
        }
    }

    /// The button is shorter than the menu bar (22 pt in a 30 pt bar), but its window isn't.
    /// Stretch the group over the window's full height so the capsule fills the bar.
    private func layoutGroup(in button: NSButton, icons: Int) {
        var frame = NSRect(x: 0, y: 0, width: MenuBarGroupView.width(icons: icons), height: button.bounds.height)
        if let content = button.window?.contentView {
            let full = button.convert(content.bounds, from: content)
            if full.height >= frame.height { frame.origin.y = full.minY; frame.size.height = full.height }
        }
        if group.frame != frame {
            group.frame = frame
            group.needsLayout = true
            group.needsDisplay = true
        }
    }

    @objc private func clicked() {
        guard isGrouped, let button = statusItem.button else { return }
        let event = NSApp.currentEvent
        // No mouse event (VoiceOver pressing the button): Blossom's menu.
        let isMouse = event?.type == .leftMouseUp || event?.type == .rightMouseUp
        let index = isMouse ? clickedIndex(in: button) : 0
        guard index > 0 else { open(menu, under: 0, of: button); return }

        let id = group.icons[index - 1].id
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            if let menu = appMenu?(id) { open(menu, under: index, of: button) }
        } else {
            onAppClick?(id)
        }
    }

    /// Which icon the cursor is on. Not from the event's `locationInWindow`: the system hosts menu
    /// bar items outside our process, and the clicks it passes on don't carry the real position
    /// (every one landed on the same icon). The cursor and the item's screen frame are real.
    private func clickedIndex(in button: NSButton) -> Int {
        guard let window = button.window else { return 0 }
        let onScreen = window.convertToScreen(group.convert(group.bounds, to: nil))
        return group.index(at: NSEvent.mouseLocation.x - onScreen.minX)
    }

    private func open(_ menu: NSMenu, under index: Int, of button: NSButton) {
        group.highlighted = index
        menu.popUp(positioning: nil, at: NSPoint(x: group.rect(of: index).minX, y: button.bounds.height + 5), in: button)
        group.highlighted = nil  // popUp returns when the menu closes
    }
}

extension MenuBarController: NSViewToolTipOwner {
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        let index = Int(bitPattern: data)
        return group.icons.indices.contains(index - 1) ? group.icons[index - 1].toolTip : "Blossom"
    }
}
