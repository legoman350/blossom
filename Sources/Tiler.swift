import AppKit
import ApplicationServices

/// Owns the snapshot and the strict toggle:
/// no snapshot → tile and save one; snapshot → restore it and drop it.
/// The snapshot stays until restored or explicitly forgotten. If the user hand-moves
/// windows while tiled, restore still puts them back. That's deliberate.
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
        if snapshot != nil, Permissions.isTrusted() { tile(aroundFocused: lastTileAroundFocused) }
    }

    private var snapshot: [(element: AXUIElement, frame: CGRect)]?

    var hasSnapshot: Bool { snapshot != nil }

    private static let styleKey = "layoutStyle"
    private static let floatModeKey = "floatMode"

    /// Below this share of the screen, the space left beside floating windows is too
    /// cramped to tile into. We use the whole screen instead and let the floats overlap.
    static let minFreeShare: CGFloat = 0.4

    /// How tiling treats floating apps (All Desktops in the Dock, or the manual list).
    var floatMode: FloatMode {
        get { UserDefaults.standard.string(forKey: Self.floatModeKey).flatMap(FloatMode.init(rawValue:)) ?? .ignore }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.floatModeKey) }
    }

    /// Switches float mode; re-tiles straight away if already tiled (see `setStyle`).
    func setFloatMode(_ mode: FloatMode) {
        floatMode = mode
        if snapshot != nil, Permissions.isTrusted() { tile(aroundFocused: lastTileAroundFocused) }
    }

    private static let autoTileOthersKey = "autoTileOthersAfterSnap"

    /// After snapping a window, tile the other windows into the space it leaves. Off by
    /// default: snapping on its own shouldn't move windows you didn't touch.
    var autoTileOthers: Bool {
        get { UserDefaults.standard.bool(forKey: Self.autoTileOthersKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.autoTileOthersKey) }
    }

    /// Whether the current tiled state came from "Tile Others", so a style or float-mode
    /// change while tiled re-tiles the same way.
    private var lastTileAroundFocused = false

    /// The Tile Others hotkey: a strict toggle like `toggle()`. Untiled → leave the focused
    /// window where it is and tile every other window beside it. Tiled (either way) →
    /// restore. ⌃⌥A and ⌃⌥Q restore the same snapshot.
    func toggleTileOthers() {
        guard Permissions.isTrusted(prompt: true) else { return }
        if let saved = snapshot {
            restore(saved)
            snapshot = nil
            lastTileAroundFocused = false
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
        if snapshot != nil, Permissions.isTrusted() { tile(aroundFocused: lastTileAroundFocused) }
    }

    func toggle() {
        guard Permissions.isTrusted(prompt: true) else { return }
        if let saved = snapshot {
            restore(saved)
            snapshot = nil
            lastTileAroundFocused = false
        } else {
            tile(aroundFocused: false)
        }
    }

    func forgetSnapshot() {
        snapshot = nil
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
        let onScreen = WindowEnumerator.tileableWindows()
            .filter { screenRect.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }

        // Floating windows are pulled out before the cap, so they don't use up any of the
        // 8 slots. They never enter the snapshot, so restore never moves them either.
        let floatingIDs = floatMode == .tileNormally ? [] : SpacesPrefs.floatingBundleIDs()  // lowercased
        let isFloating = { (w: TileableWindow) in w.bundleID.map { floatingIDs.contains($0.lowercased()) } ?? false }
        let isFocused = { (w: TileableWindow) in focused.map { CFEqual($0, w.element) } ?? false }
        let windows = Array(onScreen.filter { !isFloating($0) && !isFocused($0) }.prefix(LayoutEngine.maxWindows))

        // Tile around: lay out in the largest rectangle the floating windows leave free.
        // Tucked (hidden) or minimized floats aren't on screen, so they don't take space.
        var area = usable
        if floatMode == .tileAround {
            let obstacles = onScreen.filter(isFloating).map(\.frame)
            let free = LayoutEngine.freeArea(in: usable, avoiding: obstacles)
            if free.width * free.height >= Self.minFreeShare * usable.width * usable.height {
                area = free
            } else if !obstacles.isEmpty {
                NSLog("Blossom: floating window leaves too little room; tiling full screen")
            }
        }

        // Tile Others: the focused window must never be covered. Avoid it together with
        // the floats if that leaves room; otherwise avoid just the focused window. If even
        // that leaves nothing usable (the focused window is maximized), do nothing.
        if let focusedFrame {
            let floats = floatMode == .tileAround ? onScreen.filter(isFloating).map(\.frame) : []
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
        lastTileAroundFocused = aroundFocused

        // Minimums known before we start: learned on earlier presses, or the window's own
        // size if it can't be resized at all.
        var items = windows.map { window in
            LayoutItem(minSize: MinSizeCache.minSize(for: window.bundleID),
                       fixedSize: window.canResize ? nil : window.frame.size)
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
        var saved = snapshot ?? []
        for (i, window) in windows.enumerated() where actual[i] != nil {
            if !saved.contains(where: { CFEqual($0.element, window.element) }) {
                saved.append((window.element, window.frame))
            }
        }

        // If nothing moved, stay untiled. Otherwise the next press would "restore" nothing
        // and the user would have to press twice to tile.
        if saved.isEmpty {
            NSSound.beep()
        } else {
            snapshot = saved
        }
    }

    /// If the window came back more than 2px larger than asked in either dimension, the
    /// minimum it enforced (0 for the dimension that fit). Smaller is step snapping and
    /// teaches nothing.
    private static func clampedMinimum(_ got: CGRect, asked: CGRect) -> CGSize? {
        let w = got.width > asked.width + 2 ? got.width : 0
        let h = got.height > asked.height + 2 ? got.height : 0
        return (w > 0 || h > 0) ? CGSize(width: w, height: h) : nil
    }

    private func restore(_ saved: [(element: AXUIElement, frame: CGRect)]) {
        // Windows closed while tiled fail the write and are skipped silently. Windows
        // opened while tiled aren't in the snapshot, so they're left where they are.
        for entry in saved {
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
