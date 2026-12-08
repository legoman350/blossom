import AppKit
import ApplicationServices

/// Owns the snapshot and the strict toggle:
/// no snapshot → tile and save one; snapshot → restore it and drop it.
/// The snapshot stays until restored or explicitly forgotten. If the user hand-moves
/// windows while tiled, restore still puts them back. That's deliberate.
/// The exception is the Settle layout: there a press after something changed settles again,
/// and only a press with nothing changed restores.
/// There's one snapshot per desktop and display, so tiling one never touches another.
final class Tiler {
    private static let gapKey = "tileGap"
    static let gapRange: ClosedRange<CGFloat> = 0...12

    /// Space between windows, and between windows and the screen edge, in points. Shared
    /// by tiling and snapping. Default 8.
    static var gap: CGFloat {
        get {
            let stored = UserDefaults.standard.object(forKey: gapKey) as? Double
            return min(max(CGFloat(stored ?? 8), gapRange.lowerBound), gapRange.upperBound)
        }
        set { UserDefaults.standard.set(Double(newValue.rounded()), forKey: gapKey) }
    }

    /// Changes the gap; re-tiles straight away if already tiled (see `setStyle`).
    func setGap(_ gap: CGFloat) {
        Self.gap = gap
        retileIfTiled()
    }

    /// One tiled desktop on one display.
    private final class SavedLayout {
        /// Where each tiled window was before tiling.
        var originals: [(element: AXUIElement, bundleID: String?, frame: CGRect)] = []
        /// Settle only: every window that was on the screen after the last tile, and where it
        /// ended up (read back, not asked for). Tells "still settled" from "something changed".
        var settled: [(element: AXUIElement, frame: CGRect)] = []
        /// Whether it came from "Tile Others", so a style, gap or float-mode change re-tiles
        /// the same way.
        var aroundFocused = false
    }
    private var layouts: [SavedLayout] = []

    /// Moves smaller than this don't count as a change: some apps adjust their own size a
    /// little after being resized.
    private static let settledTolerance: CGFloat = 10

    /// For the menu: is this desktop tiled, and would the next press of either tiling hotkey
    /// restore it? They differ only in Settle, after a change.
    var state: (tiled: Bool, restores: Bool) {
        guard let saved = savedLayout() else { return (false, false) }
        return (true, restoresNext(saved))
    }

    private func restoresNext(_ saved: SavedLayout) -> Bool { !(style == .settle && changed(since: saved.settled)) }

    /// Was a window opened, closed, moved or resized since the last settle?
    private func changed(since settled: [(element: AXUIElement, frame: CGRect)]) -> Bool {
        guard let screen = focusedScreen() else { return false }
        let now = nonFloatingWindows(on: screen)
        guard now.count == settled.count else { return true }
        let t = Self.settledTolerance
        return !now.allSatisfy { window in
            settled.contains {
                CFEqual($0.element, window.element)
                    && abs($0.frame.minX - window.frame.minX) <= t && abs($0.frame.maxX - window.frame.maxX) <= t
                    && abs($0.frame.minY - window.frame.minY) <= t && abs($0.frame.maxY - window.frame.maxY) <= t
            }
        }
    }

    private func retileIfTiled() {
        guard Permissions.isTrusted(), let saved = savedLayout() else { return }
        tile(aroundFocused: saved.aroundFocused)
    }

    /// The saved layout of the desktop and display you're on, if it's tiled.
    private func savedLayout() -> SavedLayout? {
        guard !layouts.isEmpty, let screen = focusedScreen() else { return nil }
        return savedLayout(for: windows(on: screen))
    }

    /// macOS has no public way to ask which desktop this is, so a tiled desktop is recognized
    /// by its windows: at least half of the layout's windows that are showing anywhere must be
    /// in `here`. Half, because you can drag one to another desktop or display. Closed,
    /// minimized and hidden windows don't count either way. Floating apps' windows are on every
    /// desktop and prove nothing, unless the layout has no others.
    private func savedLayout(for here: [TileableWindow]) -> SavedLayout? {
        let floating = SpacesPrefs.floatingBundleIDs()
        var best: (layout: SavedLayout, matches: Int)?
        for layout in layouts {
            let fixed = layout.originals.filter { !($0.bundleID.map { floating.contains($0.lowercased()) } ?? false) }
            let candidates = fixed.isEmpty ? layout.originals : fixed
            let matches = candidates.filter { c in here.contains { CFEqual($0.element, c.element) } }.count
            guard matches > (best?.matches ?? 0) else { continue }
            let elsewhere = candidates.filter { c in
                !here.contains { CFEqual($0.element, c.element) } && AX.isShowing(c.element)
            }.count
            if matches >= elsewhere { best = (layout, matches) }
        }
        return best?.layout
    }

    private func windows(on screen: NSScreen) -> [TileableWindow] {
        let rect = Geometry.axRect(fromCocoa: screen.frame)
        return WindowEnumerator.tileableWindows().filter { rect.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
    }

    /// How tiling treats each floating app, by lowercased bundle ID: its own choice, or the
    /// Floating windows setting.
    private func floatModes() -> [String: FloatMode] {
        let chosen = TuckSettings.floatModes(), fallback = floatMode
        return Dictionary(uniqueKeysWithValues: SpacesPrefs.floatingBundleIDs().map { ($0, chosen[$0] ?? fallback) })
    }

    private func nonFloatingWindows(on screen: NSScreen) -> [TileableWindow] {
        let modes = floatModes()
        return windows(on: screen).filter { Self.isTiled($0, modes) }
    }

    /// Ordinary windows, and floating apps set to be tiled like them.
    private static func isTiled(_ window: TileableWindow, _ modes: [String: FloatMode]) -> Bool {
        let mode = window.bundleID.flatMap { modes[$0.lowercased()] }
        return mode == nil || mode == .tileNormally
    }

    private static let styleKey = "layoutStyle"
    private static let floatModeKey = "floatMode"

    /// Below this share of the screen, the space left beside floating windows is too
    /// cramped to tile into. We use the whole screen instead and let the floats overlap.
    static let minFreeShare: CGFloat = 0.4

    /// How tiling treats floating apps (All Desktops in the Dock, or the manual list) that
    /// don't have their own choice in `TuckSettings`.
    var floatMode: FloatMode {
        get { UserDefaults.standard.string(forKey: Self.floatModeKey).flatMap(FloatMode.init(rawValue:)) ?? .ignore }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.floatModeKey) }
    }

    /// Switches float mode; re-tiles straight away if already tiled (see `setStyle`).
    func setFloatMode(_ mode: FloatMode) {
        floatMode = mode
        retileIfTiled()
    }

    /// Sets one app's own choice (nil: follow the setting above); re-tiles if already tiled.
    func setFloatMode(_ mode: FloatMode?, for bundleID: String) {
        TuckSettings.setFloatMode(mode, for: bundleID)
        retileIfTiled()
    }

    private static let autoTileOthersKey = "autoTileOthersAfterSnap"

    /// After snapping a window, tile the other windows into the space it leaves. Off by
    /// default: snapping on its own shouldn't move windows you didn't touch.
    var autoTileOthers: Bool {
        get { UserDefaults.standard.bool(forKey: Self.autoTileOthersKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.autoTileOthersKey) }
    }

    /// The Tile Others hotkey: a strict toggle like `toggle()`. Untiled → leave the focused
    /// window where it is and tile every other window beside it. Tiled (either way) →
    /// restore. ⌃⌥A and ⌃⌥Q restore the same snapshot.
    func toggleTileOthers() {
        guard Permissions.isTrusted(prompt: true) else { return }
        if let saved = savedLayout(), restoresNext(saved) {
            restore(saved)
        } else {
            tile(aroundFocused: true)
        }
    }

    /// Tile Others without the toggle: always (re)tiles, keeping an existing snapshot.
    /// Used after a snap, where a second snap must re-tile, not undo the layout.
    func tileOthers() {
        guard Permissions.isTrusted(prompt: true) else { return }
        tile(aroundFocused: true)
    }

    /// The chosen layout style, remembered across launches.
    var style: LayoutStyle {
        get { UserDefaults.standard.string(forKey: Self.styleKey).flatMap(LayoutStyle.init(rawValue:)) ?? .grid }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.styleKey) }
    }

    /// Switches style. If already tiled, re-tiles straight away in the new style. The
    /// snapshot keeps each window's ORIGINAL frame, so restore still returns to the layout
    /// from before the first tile, not the previous style.
    func setStyle(_ newStyle: LayoutStyle) {
        style = newStyle
        retileIfTiled()
    }

    func toggle() {
        guard Permissions.isTrusted(prompt: true) else { return }
        if let saved = savedLayout(), restoresNext(saved) {
            restore(saved)
        } else {
            tile(aroundFocused: false)
        }
    }

    /// Forgets this desktop's saved layout. Others keep theirs.
    func forgetSnapshot() {
        guard let saved = savedLayout() else { return }
        layouts.removeAll { $0 === saved }
    }

    private func tile(aroundFocused: Bool) {
        // Tile Others: the focused window stays put and acts as an obstacle.
        let focused = aroundFocused ? AX.focusedWindow() : nil
        let focusedFrame = focused.flatMap { AX.frame(of: $0) }
        if aroundFocused && focusedFrame == nil {
            NSSound.beep()  // nothing focused to tile around
            return
        }
        guard let screen = focusedScreen() else { return }
        let screenRect = Geometry.axRect(fromCocoa: screen.frame)
        let usable = Geometry.axRect(fromCocoa: screen.visibleFrame)  // already excludes menu bar and Dock

        // Phase 1: only the display with keyboard focus. Windows are frontmost first, so if
        // there are more than the cap, the ones buried at the back are left alone.
        let onScreen = windows(on: screen)
        let saved = savedLayout(for: onScreen) ?? SavedLayout()

        // Floating windows are pulled out before the cap, so they don't use up any of the
        // 8 slots. They never enter the snapshot, so restore never moves them either.
        let modes = floatModes()
        let isFloating = { (w: TileableWindow) in !Self.isTiled(w, modes) }
        // The floats to keep clear of. "Leave Alone" ones aren't: they just overlap.
        let obstacles = onScreen.filter { $0.bundleID.flatMap { modes[$0.lowercased()] } == .tileAround }
        let isFocused = { (w: TileableWindow) in focused.map { CFEqual($0, w.element) } ?? false }
        let windows = Array(onScreen.filter { !isFloating($0) && !isFocused($0) }.prefix(LayoutEngine.maxWindows))

        // Tile around: lay out in the largest rectangle the floating windows leave free.
        // Tucked (hidden) or minimized floats aren't on screen, so they don't take space.
        var area = usable
        if !obstacles.isEmpty {
            let free = LayoutEngine.freeArea(in: usable, avoiding: obstacles.map(\.frame))
            if free.width * free.height >= Self.minFreeShare * usable.width * usable.height {
                area = free
            } else {
                NSLog("Blossom: floating window leaves too little room; tiling full screen")
            }
        }

        // Tile Others: the focused window must never be covered. Avoid it together with
        // the floats if that leaves room; otherwise avoid just the focused window. If even
        // that leaves nothing usable (the focused window is maximized), do nothing.
        if let focusedFrame {
            let floats = obstacles.map(\.frame)
            let withFloats = LayoutEngine.freeArea(in: usable, avoiding: floats + [focusedFrame])
            let focusedOnly = LayoutEngine.freeArea(in: usable, avoiding: [focusedFrame])
            if withFloats.width * withFloats.height >= Self.minFreeShare * focusedOnly.width * focusedOnly.height,
               withFloats.width > 0 {
                area = withFloats
            } else if focusedOnly.width > 0 {
                area = focusedOnly
            } else {
                NSSound.beep()
                return
            }
        }

        // Minimums known before we start: learned on earlier presses, or the window's own
        // size if it can't be resized at all.
        var items = windows.map { window in
            LayoutItem(minSize: MinSizeCache.minSize(for: window.bundleID),
                       fixedSize: window.canResize ? nil : window.frame.size,
                       current: window.frame)
        }
        var targets = LayoutEngine.frames(for: items, in: area, style: style, gap: Self.gap, screen: screenRect.size)
        var actual = [CGRect?](repeating: nil, count: windows.count)

        // Pass 1: apply, read back, and learn from any window that came back larger than
        // its cell. That's a minimum size the app enforced silently.
        var learnedSomething = false
        for (i, window) in windows.enumerated() where i < targets.count {
            actual[i] = AX.setFrame(window.element, targets[i])
            guard window.canResize, let got = actual[i], let observed = Self.clampedMinimum(got, asked: targets[i]) else { continue }
            MinSizeCache.learn(observed, for: window.bundleID)
            items[i].minSize = CGSize(width: max(items[i].minSize.width, observed.width),
                                      height: max(items[i].minSize.height, observed.height))
            learnedSomething = true
        }

        // Pass 2 (at most once): re-lay out with what we just learned, so the stubborn
        // windows get bigger cells and nothing overlaps. Next time the cache makes pass 1
        // right, so this costs extra round-trips only the first time an app clamps.
        if learnedSomething {
            let retargets = LayoutEngine.frames(for: items, in: area, style: style, gap: Self.gap, screen: screenRect.size)
            if retargets.count == targets.count {
                for (i, window) in windows.enumerated() where actual[i] != nil && retargets[i] != targets[i] {
                    actual[i] = AX.setFrame(window.element, retargets[i])
                }
                targets = retargets
            }
        }

        // Center windows that came out smaller than their cell: Terminal snapping to its
        // character grid, or a fixed-size window the engine already centered but the app
        // nudged. One position write each, no resize.
        for (i, window) in windows.enumerated() where i < targets.count {
            guard let got = actual[i],
                  got.width < targets[i].width - 1 || got.height < targets[i].height - 1 else { continue }
            let origin = CGPoint(x: (targets[i].midX - got.width / 2).rounded(),
                                 y: (targets[i].midY - got.height / 2).rounded())
            if abs(origin.x - got.minX) > 1 || abs(origin.y - got.minY) > 1 {
                AX.setPosition(window.element, origin)
            }
        }

        // Re-tiling (a style change while tiled) keeps the frames already in the snapshot:
        // those are the originals. Only windows tiled for the first time add their current
        // frame.
        for (i, window) in windows.enumerated() where actual[i] != nil {
            if !saved.originals.contains(where: { CFEqual($0.element, window.element) }) {
                saved.originals.append((window.element, window.bundleID, window.frame))
            }
            // Dragged here from another tiled desktop or display: it belongs to this one now.
            for other in layouts where other !== saved { other.originals.removeAll { CFEqual($0.element, window.element) } }
        }
        // Drop layouts with nothing left to restore. Judged by whether the apps are running, not
        // by asking the windows: one that's slow to answer must not lose its saved place.
        layouts.removeAll { $0 !== saved && $0.originals.allSatisfy { AX.app(of: $0.element) == nil } }

        // If nothing moved, stay untiled. Otherwise the next press would "restore" nothing
        // and the user would have to press twice to tile.
        if saved.originals.isEmpty {
            NSSound.beep()
            return
        }
        if !layouts.contains(where: { $0 === saved }) { layouts.append(saved) }
        saved.aroundFocused = aroundFocused
        // Read from the windows we already have, not a fresh enumeration: just after a move the
        // window server's list lags behind Accessibility and windows would fail to match up.
        saved.settled = style == .settle ? onScreen.filter { !isFloating($0) }.map { ($0.element, AX.frame(of: $0.element) ?? $0.frame) } : []
    }

    /// If the window came back more than 2px larger than asked in either dimension, the
    /// minimum it enforced (0 for the dimension that fit). Smaller is step snapping and
    /// teaches nothing.
    private static func clampedMinimum(_ got: CGRect, asked: CGRect) -> CGSize? {
        let w = got.width > asked.width + 2 ? got.width : 0
        let h = got.height > asked.height + 2 ? got.height : 0
        return (w > 0 || h > 0) ? CGSize(width: w, height: h) : nil
    }

    private func restore(_ saved: SavedLayout) {
        layouts.removeAll { $0 === saved }
        // Windows closed while tiled fail the write and are skipped silently. Windows
        // opened while tiled aren't in the snapshot, so they're left where they are.
        for entry in saved.originals {
            AX.setFrame(entry.element, entry.frame)
        }
    }

    /// The screen holding the focused window of the frontmost app. Falls back to
    /// NSScreen.main when there is no focused window, for example on an empty desktop.
    private func focusedScreen() -> NSScreen? {
        if let window = AX.focusedWindow(), let frame = AX.frame(of: window), let screen = Geometry.screen(containing: frame) {
            return screen
        }
        return NSScreen.main
    }
}

enum Geometry {
    /// The screen holding the center of an Accessibility-space rect.
    static func screen(containing frame: CGRect) -> NSScreen? {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return NSScreen.screens.first { axRect(fromCocoa: $0.frame).contains(center) }
    }

    /// NSScreen uses a bottom-left origin; Accessibility uses a top-left origin anchored to
    /// the primary display (screens[0], the one with the menu bar). Skip this and windows
    /// land off-screen.
    static func axRect(fromCocoa rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The reverse: the flip is its own inverse.
    static func cocoaRect(fromAX rect: CGRect) -> CGRect { axRect(fromCocoa: rect) }
}
