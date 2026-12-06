import AppKit

/// The handle between two windows that share an edge, after iPad's Split View: a faint strip
/// over the whole shared border with a pill in its middle. Dragging anywhere on it resizes
/// both windows. It's Blossom's own little window, so dragging it is an ordinary drag in our own view (no
/// event monitor). `LinkedResize` decides where it shows and resizes the windows.
final class DividerHandle {
    var onBegin: (() -> Void)?
    var onDrag: ((CGFloat) -> Void)?  // movement since the drag began, along the divider's axis (AX units)
    var onEnd: (() -> Void)?

    private var panel: NSPanel?
    private(set) var isDragging = false

    var isVisible: Bool { panel != nil }

    /// At least this thick, so a narrow gap is still easy to grab.
    private static let thickness: CGFloat = 12

    private static func frame(in strip: CGRect, vertical: Bool) -> NSRect {
        let rect = vertical ? strip.insetBy(dx: min(0, (strip.width - thickness) / 2), dy: 0)
                            : strip.insetBy(dx: 0, dy: min(0, (strip.height - thickness) / 2))
        return Geometry.cocoaRect(fromAX: rect)
    }

    /// Shows the handle over `strip` (Accessibility coordinates), or moves it there.
    func show(strip: CGRect, vertical: Bool) {
        let frame = Self.frame(in: strip, vertical: vertical)
        if let panel {
            panel.setFrame(frame, display: true)
            (panel.contentView as? HandleView)?.vertical = vertical
            return
        }
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        let view = HandleView(frame: NSRect(origin: .zero, size: frame.size))
        view.vertical = vertical
        view.autoresizingMask = [.width, .height]
        view.owner = self
        panel.contentView = view
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            panel.animator().alphaValue = 1
        }
        self.panel = panel
    }

    func hide() {
        guard let panel, !isDragging else { return }
        self.panel = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: { panel.orderOut(nil) })
    }

    /// Moves the strip along with the divider during a drag. nil makes it invisible but keeps
    /// the panel, which has to stay for the drag to continue.
    func move(to strip: CGRect?, vertical: Bool) {
        panel?.alphaValue = strip == nil ? 0 : 1
        if let strip { panel?.setFrame(Self.frame(in: strip, vertical: vertical), display: true) }
    }

    fileprivate func began() { isDragging = true; onBegin?() }
    fileprivate func dragged(_ delta: CGFloat) { onDrag?(delta) }
    fileprivate func ended() { isDragging = false; onEnd?() }
}

private final class HandleView: NSView {
    weak var owner: DividerHandle?
    var vertical = true { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    private var start: NSPoint?

    private static let pill = CGSize(width: 6, height: 56)

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }  // drag on the first click

    override func draw(_ dirtyRect: NSRect) {
        // A faint strip along the whole border, so you can see which edge is shared. Not
        // just decoration: fully transparent pixels let clicks fall through to the windows
        // below, so the whole grab area needs some paint.
        NSColor.black.withAlphaComponent(0.15).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()

        let size = vertical ? Self.pill : CGSize(width: Self.pill.height, height: Self.pill.width)
        let rect = NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        let path = NSBezierPath(roundedRect: rect, xRadius: Self.pill.width / 2, yRadius: Self.pill.width / 2)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 3
        shadow.set()
        NSColor.white.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.black.withAlphaComponent(0.25).setStroke()
        path.lineWidth = 0.5
        path.stroke()
    }

    // The resize cursor. Blossom is never the active app, so cursor rects alone don't
    // apply; an always-active tracking area does.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.cursorUpdate, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    private var cursor: NSCursor { vertical ? .resizeLeftRight : .resizeUpDown }
    override func cursorUpdate(with event: NSEvent) { cursor.set() }
    override func mouseEntered(with event: NSEvent) { cursor.set() }

    override func mouseDown(with event: NSEvent) {
        start = NSEvent.mouseLocation
        cursor.set()
        owner?.began()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let now = NSEvent.mouseLocation
        cursor.set()
        // Accessibility y grows downward, Cocoa's upward.
        owner?.dragged(vertical ? now.x - start.x : start.y - now.y)
    }

    override func mouseUp(with event: NSEvent) {
        start = nil
        owner?.ended()
    }
}
