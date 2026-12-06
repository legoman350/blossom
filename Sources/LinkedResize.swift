import AppKit
import ApplicationServices

/// Linked resize, after iPad's Split View: hover over the edge two windows share and a
/// handle appears in its middle; drag the handle and both windows resize. Dragging the
/// border anywhere else, or any other edge, is plain macOS: one window resizes. Works for any windows on the current desktop that touch (within the gap), whether
/// Blossom tiled them, snapped them, or you arranged them yourself. After tiling a grid, a
/// handle moves the whole column or row boundary.
///
/// No new permissions:
/// - Hover is found by polling `NSEvent.mouseLocation` and `pressedMouseButtons` (plain state
///   reads, not an event monitor, so no Input Monitoring).
/// - The handle is Blossom's own small window, so dragging it is an ordinary drag.
/// - Windows are resized through Accessibility, as everywhere else.
///
/// Hover checks run 30 times a second against a cache of this desktop's window frames, kept
/// current by an `AXObserver` per app (window moved / resized / created / minimized).
final class LinkedResize {
    private static let key = "sharedEdgeMode"
    private static let oldKey = "linkedResize"  // the on/off checkbox this setting replaced

    static var mode: SharedEdgeMode {
        if let mode = UserDefaults.standard.string(forKey: key).flatMap(SharedEdgeMode.init(rawValue:)) { return mode }
        return UserDefaults.standard.object(forKey: oldKey) as? Bool == false ? .none : .both
    }

    /// Changes which edges get a handle, straight away. None stops all watching and polling.
    func setMode(_ mode: SharedEdgeMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: Self.key)
        if mode == .none {
            stop()
        } else if started {
            refreshCache()
        } else {
            start()
        }
    }

    private struct Cached {
        let element: AXUIElement
        let bundleID: String?
        var frame: CGRect
    }

    private var observers: [pid_t: AXObserver] = [:]
    private var cache: [Cached] = []         // frontmost first
    private var shared: [SharedEdge] = []    // indices into `cache`
    private var started = false
    private var refreshScheduled = false

    private let handle = DividerHandle()
    private var hoverTimer: Timer?
    private var shown: SharedEdge?

    // The drag in progress.
    private struct Side { let element: AXUIElement; let frame: CGRect; let minSize: CGSize }
    private var before: [Side] = []
    private var after: [Side] = []
    private var dragStrip: CGRect = .zero
    private var dragVertical = true
    private var pendingDelta: CGFloat?
    private var writeTimer: Timer?

    /// How close the cursor must come to the gap for the handle to appear.
    private static let hoverSlop: CGFloat = 5
    /// Cache refresh while idle, and the most a cache may have aged before the handle shows.
    private static let idleRefresh: TimeInterval = 1.5
    private static let showRefresh: TimeInterval = 0.3
    private var lastRefresh = Date.distantPast

    init() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, self.started, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self.observe(app)
        }
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.unobserve(app.processIdentifier)
            self?.refreshSoon()
        }
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if !self.started { self.start() } else { self.refreshCache() }  // retries once Accessibility is granted
        }
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refreshSoon() }
        }

        handle.onBegin = { [weak self] in self?.beginDrag() }
        handle.onDrag = { [weak self] delta in
            self?.pendingDelta = delta
            self?.moveStrip(delta)
        }
        handle.onEnd = { [weak self] in self?.endDrag() }
    }

    /// Starts watching, if enabled and Accessibility is granted. Safe to call repeatedly.
    func start() {
        guard Self.mode != .none, !started, Permissions.isTrusted() else { return }
        started = true
        for app in NSWorkspace.shared.runningApplications { observe(app) }
        refreshCache()
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.checkHover() }
    }

    func stop() {
        started = false
        hoverTimer?.invalidate()
        hoverTimer = nil
        hideHandle()
        for pid in Array(observers.keys) { unobserve(pid) }
        cache = []
        shared = []
    }

    func refreshCache() {
        guard started, !handle.isDragging else { return }
        cache = WindowEnumerator.tileableWindows().map { Cached(element: $0.element, bundleID: $0.bundleID, frame: $0.frame) }
        lastRefresh = Date()
        recomputeShared()
    }

    private func recomputeShared() {
        // Only between windows on the same screen.
        let screens = cache.map { Geometry.screen(containing: $0.frame) }
        let mode = Self.mode
        shared = LayoutEngine.sharedEdges(cache.map(\.frame), gap: Tiler.gap)
            .filter { mode.allows($0) && screens[$0.first] == screens[$0.second] }
        if let shown, !shared.contains(shown) { hideHandle() }
    }

    /// One refresh shortly, however many notifications ask for it.
    private func refreshSoon() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.refreshScheduled = false
            self?.refreshCache()
        }
    }

    // MARK: Observers

    private func observe(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard app.activationPolicy == .regular, pid != getpid(), observers[pid] == nil else { return }
        var observer: AXObserver?
        let callback: AXObserverCallback = { _, element, _, refcon in
            guard let refcon else { return }
            Unmanaged<LinkedResize>.fromOpaque(refcon).takeUnretainedValue().changed(element)
        }
        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, AX.messagingTimeout)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        // Registered on the app, so they cover every window it has now or opens later.
        for name in [kAXWindowResizedNotification, kAXWindowMovedNotification, kAXWindowCreatedNotification,
                     kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification] {
            AXObserverAddNotification(observer, appElement, name as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
    }

    private func unobserve(_ pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    /// A window moved, resized, opened or minimized: keep the cache current. During a handle
    /// drag these are our own writes, and the cache is refreshed when it ends.
    private func changed(_ element: AXUIElement) {
        guard started, !handle.isDragging else { return }
        if let i = cache.firstIndex(where: { CFEqual($0.element, element) }), let frame = AX.frame(of: element) {
            cache[i].frame = frame
            recomputeShared()
        } else {
            refreshSoon()  // a new window, or one that went away
        }
    }

    // MARK: Hover

    private func checkHover() {
        guard !handle.isDragging else { return }
        let mouse = NSEvent.mouseLocation
        let point = CGPoint(x: mouse.x, y: (NSScreen.screens.first?.frame.height ?? 0) - mouse.y)
        let onShown = shown.map { $0.strip.insetBy(dx: -Self.hoverSlop * 2, dy: -Self.hoverSlop * 2).contains(point) } ?? false

        if NSEvent.pressedMouseButtons != 0 {
            // A press on the handle itself: the hardware state changes a moment before the
            // click reaches the handle, so keep it up or the click would fall through.
            // Anything else being dragged (a window, a selection): stay out of the way.
            if !onShown { hideHandle() }
            return
        }
        if onShown { return }

        // Some apps move windows without notifying, so refresh every so often anyway;
        // a stale cache puts the hover zones in the wrong place.
        if Date().timeIntervalSince(lastRefresh) > Self.idleRefresh { refreshCache() }
        guard var edge = edge(at: point) else {
            hideHandle()
            return
        }
        // About to offer the handle: make sure the frames and the stacking order are fresh.
        if Date().timeIntervalSince(lastRefresh) > Self.showRefresh {
            refreshCache()
            guard let fresh = self.edge(at: point) else { hideHandle(); return }
            edge = fresh
        }
        shown = edge
        handle.show(strip: edge.strip, vertical: edge.vertical)
    }

    private func edge(at point: CGPoint) -> SharedEdge? {
        shared.first { $0.strip.insetBy(dx: -Self.hoverSlop, dy: -Self.hoverSlop).contains(point) && !covered(point, $0) }
    }

    /// A window in front of the pair covers the point (the cache is frontmost first, so any
    /// window before the further back of the two is in front of at least one of them).
    private func covered(_ point: CGPoint, _ edge: SharedEdge) -> Bool {
        let back = max(edge.first, edge.second)
        return (0..<back).contains { i in
            i != edge.first && i != edge.second && cache[i].frame.contains(point)
        }
    }

    private func hideHandle() {
        shown = nil
        handle.hide()
    }

    // MARK: Drag

    private func beginDrag() {
        guard let shown else { return }
        let line = LayoutEngine.line(of: shown, in: cache.map(\.frame), shared: shared)
        func side(_ i: Int) -> Side {
            let learned = MinSizeCache.minSize(for: cache[i].bundleID)
            return Side(element: cache[i].element, frame: cache[i].frame,
                        minSize: CGSize(width: max(100, learned.width), height: max(100, learned.height)))
        }
        before = line.before.map(side)
        after = line.after.map(side)
        dragStrip = shown.strip
        dragVertical = shown.vertical
        // Coalesce writes: a slow app gets at most 30 a second however fast the mouse moves.
        writeTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.apply() }
    }

    private func clamped(_ delta: CGFloat) -> (delta: CGFloat, before: [CGRect], after: [CGRect]) {
        LayoutEngine.moveDivider(before: before.map { ($0.frame, $0.minSize) }, after: after.map { ($0.frame, $0.minSize) },
                                 vertical: dragVertical, delta: delta)
    }

    /// The handle follows the mouse straight away; the windows catch up on the next write.
    private func moveStrip(_ delta: CGFloat) {
        let d = clamped(delta).delta
        handle.move(to: dragVertical ? dragStrip.offsetBy(dx: d, dy: 0) : dragStrip.offsetBy(dx: 0, dy: d), vertical: dragVertical)
    }

    private func apply() {
        guard let delta = pendingDelta else { return }
        pendingDelta = nil
        let result = clamped(delta)
        for (side, frame) in zip(before, result.before) { AX.setFrame(side.element, frame) }
        for (side, frame) in zip(after, result.after) { AX.setFrame(side.element, frame) }
    }

    private func endDrag() {
        apply()  // the last position, if it hadn't been written yet
        writeTimer?.invalidate()
        writeTimer = nil
        before = []
        after = []
        shown = nil
        handle.hide()
        // Let the last writes land, then re-read; the handle comes back on the next hover.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.refreshCache() }
    }
}
