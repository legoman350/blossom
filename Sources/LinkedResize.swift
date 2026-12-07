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
        let canResize: Bool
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
    private var shownPart: CGRect = .zero  // the visible part of its strip the handle covers
    private var covering: [CGRect] = []    // windows in front of the pair, when last checked
    private var lastCoverCheck = Date.distantPast

    // The drag in progress.
    private struct Side { let element: AXUIElement; let bundleID: String?; let frame: CGRect; var minSize: CGSize }
    private var before: [Side] = []
    private var after: [Side] = []
    private var dragStrip: CGRect = .zero
    private var dragVertical = true
    private var pendingDelta: CGFloat?
    private var lastDelta: CGFloat = 0
    private var dragCount = 0  // tells the check after a drag whether a newer one has started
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
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            // Apps that weren't ready to be observed when they launched get another chance.
            if self.started, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { self.observe(app) }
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
        cache = WindowEnumerator.tileableWindows().map { Cached(element: $0.element, bundleID: $0.bundleID, canResize: $0.canResize, frame: $0.frame) }
        lastRefresh = Date()
        recomputeShared()
    }

    private func recomputeShared() {
        // Only between windows on the same screen.
        let screens = cache.map { Geometry.screen(containing: $0.frame) }
        let mode = Self.mode
        shared = LayoutEngine.sharedEdges(cache.map(\.frame), gap: Tiler.gap)
            .filter { mode.allows($0) && screens[$0.first] == screens[$0.second] }
        // No handle if dragging it would involve a window that can't resize (Calculator): the
        // others would slide over it or away from it.
        shared = shared.filter { edge in
            let line = line(of: edge)
            return (line.before + line.after).allSatisfy { cache[$0].canResize }
        }
        if let shown, !shared.contains(shown) { hideHandle() }
    }

    /// The windows a drag on `edge` resizes. Only on its own screen: borders on two displays
    /// can line up by coincidence.
    private func line(of edge: SharedEdge) -> (before: [Int], after: [Int]) {
        let screen = Geometry.screen(containing: cache[edge.first].frame)
        return LayoutEngine.line(of: edge, in: cache.map(\.frame),
                                 shared: shared.filter { Geometry.screen(containing: cache[$0.first].frame) == screen })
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
            let error = AXObserverAddNotification(observer, appElement, name as CFString, refcon)
            // Still launching: don't keep a deaf observer. Tried again when the app activates.
            if error == .cannotComplete { return }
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
        let onShown = shown.map { Self.isOn(shownPart, vertical: $0.vertical, point, slop: Self.hoverSlop * 2) } ?? false

        if NSEvent.pressedMouseButtons != 0 {
            // A press on the handle itself: the hardware state changes a moment before the
            // click reaches the handle, so keep it up or the click would fall through.
            // Anything else being dragged (a window, a selection): stay out of the way.
            if !onShown { hideHandle() }
            return
        }
        if onShown {
            // A window can come to the front while the cursor rests on the handle.
            guard Date().timeIntervalSince(lastCoverCheck) > Self.showRefresh, let shown else { return }
            lastCoverCheck = Date()
            guard let inFront = windowsInFront(of: [cache[shown.first], cache[shown.second]]) else {
                hideHandle()  // one of the two closed, moved or was hidden
                refreshCache()
                return
            }
            covering = inFront
            let parts = LayoutEngine.visibleSegments(of: shown.strip, vertical: shown.vertical, covering: covering)
            if !parts.contains(shownPart) { hideHandle() }  // the next tick shows what's left
            return
        }

        // Some apps move windows without notifying, so refresh every so often anyway;
        // a stale cache puts the hover zones in the wrong place.
        if Date().timeIntervalSince(lastRefresh) > Self.idleRefresh { refreshCache() }
        guard var found = edge(at: point) else {
            hideHandle()
            return
        }
        // About to offer the handle: make sure the frames and the stacking order are fresh.
        if Date().timeIntervalSince(lastRefresh) > Self.showRefresh {
            refreshCache()
            guard let fresh = edge(at: point) else { hideHandle(); return }
            found = fresh
        }
        shown = found.edge
        shownPart = found.visible
        covering = found.covering
        lastCoverCheck = Date()
        handle.show(strip: found.visible, vertical: found.edge.vertical)
    }

    /// The shared edge under the cursor and the visible part of it the cursor is on. nil where
    /// another window is in front.
    private func edge(at point: CGPoint) -> (edge: SharedEdge, visible: CGRect, covering: [CGRect])? {
        for edge in shared where Self.isOn(edge.strip, vertical: edge.vertical, point, slop: Self.hoverSlop) {
            guard let covering = windowsInFront(of: [cache[edge.first], cache[edge.second]]) else { continue }
            if let visible = LayoutEngine.visibleSegments(of: edge.strip, vertical: edge.vertical, covering: covering)
                .first(where: { Self.isOn($0, vertical: edge.vertical, point, slop: Self.hoverSlop) }) {
                return (edge, visible, covering)
            }
        }
        return nil
    }

    /// Slop only across the border, not past its ends: there it would reach onto the window
    /// that hides the rest.
    private static func isOn(_ strip: CGRect, vertical: Bool, _ point: CGPoint, slop: CGFloat) -> Bool {
        strip.insetBy(dx: vertical ? -slop : 0, dy: vertical ? 0 : -slop).contains(point)
    }

    /// Frames of everything in front of at least one of `windows`. From the window server's
    /// list rather than the cache, because the cache only has windows Blossom can move: it
    /// misses always-on-top panels and Blossom's own Settings window. No permission needed.
    /// nil if any of `windows` isn't on screen where the cache says it is.
    private func windowsInFront(of windows: [Cached]) -> [CGRect]? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let info = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        var targets = windows.map { window -> (pid: pid_t, frame: CGRect) in
            var pid: pid_t = 0
            AXUIElementGetPid(window.element, &pid)
            return (pid, window.frame)
        }
        let screens = NSScreen.screens.map { Geometry.axRect(fromCocoa: $0.frame) }
        var inFront: [CGRect] = []  // the list is frontmost first
        for entry in info {
            guard let dict = entry[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: dict),
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t, let layer = entry[kCGWindowLayer as String] as? Int,
                  pid != getpid() || layer == 0  // our handle, maybe still fading out; Settings (layer 0) does count
            else { continue }
            if layer == 0, let found = targets.firstIndex(where: {
                $0.pid == pid && abs($0.frame.minX - frame.minX) <= 4 && abs($0.frame.maxX - frame.maxX) <= 4
                    && abs($0.frame.maxY - frame.maxY) <= 4
            }) {
                // Each matches once: the same app can have another window with the same frame
                // further back, and what's in front of that one doesn't matter.
                targets.remove(at: found)
                if targets.isEmpty { return inFront }
                continue
            }
            // Layers from 20 up are the Dock, menu bar and menus. Invisible windows and
            // see-through overlays over a whole screen don't hide anything.
            guard (0..<20).contains(layer), (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  layer == 0 || !screens.contains(where: { frame.contains($0) }) else { continue }
            inFront.append(frame)
        }
        return nil
    }

    private func hideHandle() {
        shown = nil
        handle.hide()
    }

    // MARK: Drag

    private func beginDrag() {
        // First, so a press on a handle that's already fading out can't move the windows of the
        // previous drag.
        dragCount += 1
        before = []
        after = []
        pendingDelta = nil
        lastDelta = 0
        guard let shown else { return }
        let line = line(of: shown)
        func side(_ i: Int) -> Side {
            let learned = MinSizeCache.minSize(for: cache[i].bundleID)
            return Side(element: cache[i].element, bundleID: cache[i].bundleID, frame: cache[i].frame,
                        minSize: CGSize(width: max(100, learned.width), height: max(100, learned.height)))
        }
        // Windows about to be resized don't hide the border, whatever their stacking order.
        let resized = (line.before + line.after).map { cache[$0].frame }
        covering.removeAll { frame in resized.contains { abs($0.minX - frame.minX) <= 4 && abs($0.maxX - frame.maxX) <= 4 && abs($0.maxY - frame.maxY) <= 4 } }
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
        let strip = dragVertical ? dragStrip.offsetBy(dx: d, dy: 0) : dragStrip.offsetBy(dx: 0, dy: d)
        // The border can slide behind a window in front, or out from behind it. Show the
        // visible part nearest to where the drag started, or nothing while it's all hidden.
        let start = dragVertical ? shownPart.midY : shownPart.midX
        func distance(_ r: CGRect) -> CGFloat {
            let low = dragVertical ? r.minY : r.minX, high = dragVertical ? r.maxY : r.maxX
            return max(0, low - start, start - high)
        }
        handle.move(to: LayoutEngine.visibleSegments(of: strip, vertical: dragVertical, covering: covering)
            .min { distance($0) < distance($1) }, vertical: dragVertical)
    }

    private func apply() {
        guard let delta = pendingDelta else { return }
        pendingDelta = nil
        lastDelta = delta
        let result = clamped(delta)
        for (side, frame) in zip(before, result.before) { AX.setFrame(side.element, frame) }
        for (side, frame) in zip(after, result.after) { AX.setFrame(side.element, frame) }
    }

    private func endDrag() {
        apply()  // the last position, if it hadn't been written yet
        writeTimer?.invalidate()
        writeTimer = nil
        shown = nil
        handle.hide()
        // Let the last writes land, then check them and re-read; the handle comes back on the
        // next hover.
        let drag = dragCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.dragCount == drag else { return }
            self.correctForMinimums()
            self.before = []
            self.after = []
            self.refreshCache()
        }
    }

    /// A window that stayed larger than asked has a minimum size we didn't know, and its
    /// neighbor now overlaps it. Learn the minimum and put the border where both fit.
    /// Only after the drag: during it, a slow app reads back its old size, which would be
    /// learned as a minimum, for good.
    private func correctForMinimums() {
        guard lastDelta != 0 else { return }
        let asked = clamped(lastDelta)
        var learned = false
        func check(_ sides: inout [Side], _ frames: [CGRect]) {
            for i in sides.indices {
                guard let got = AX.frame(of: sides[i].element) else { continue }
                let extra = dragVertical ? got.width - frames[i].width : got.height - frames[i].height
                // Only a window we tried to shrink can have hit its minimum.
                let shrunk = dragVertical ? frames[i].width < sides[i].frame.width : frames[i].height < sides[i].frame.height
                guard extra > 2, shrunk else { continue }
                let minimum = dragVertical ? CGSize(width: got.width, height: 0) : CGSize(width: 0, height: got.height)
                MinSizeCache.learn(minimum, for: sides[i].bundleID)
                sides[i].minSize = CGSize(width: max(sides[i].minSize.width, minimum.width), height: max(sides[i].minSize.height, minimum.height))
                learned = true
            }
        }
        check(&before, asked.before)
        check(&after, asked.after)
        guard learned else { return }
        pendingDelta = lastDelta
        apply()
    }
}
