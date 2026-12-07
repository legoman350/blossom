import CoreGraphics
import Foundation

// Plain assert-style runner rather than XCTest, because the Command Line Tools don't
// reliably ship XCTest. Run with `./build.sh test`.

@main
struct LayoutEngineTests {
    static var failures = 0

    static func check(_ condition: Bool, _ message: @autoclosure () -> String, line: Int = #line) {
        if !condition {
            failures += 1
            print("FAIL (line \(line)): \(message())")
        }
    }

    static func noOverlaps(_ frames: [CGRect]) -> Bool {
        for i in frames.indices {
            for j in frames.indices where j > i {
                let o = frames[i].intersection(frames[j])
                if !o.isNull && o.width > 0 && o.height > 0 { return false }
            }
        }
        return true
    }

    static func main() {
        let area = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let gap: CGFloat = 8
        let inner = area.insetBy(dx: gap, dy: gap)

        check(LayoutEngine.frames(count: 0, in: area, gap: gap).isEmpty, "n=0 should produce no frames")

        let one = LayoutEngine.frames(count: 1, in: area, gap: gap)
        check(one == [inner], "n=1 should fill the inset area, got \(one)")

        let two = LayoutEngine.frames(count: 2, in: area, gap: gap)
        check(two.count == 2, "n=2 count")
        if two.count == 2 {
            check(two[0].minY == inner.minY && two[1].minY == inner.minY, "n=2 halves share a top edge")
            check(two[0].height == inner.height && two[1].height == inner.height, "n=2 halves are full height")
            check(two[1].minX - two[0].maxX == gap, "n=2 halves are separated by exactly the gap")
            check(abs(two[0].width - two[1].width) <= 1, "n=2 halves have equal width")
        }

        // On a typical laptop screen, unconstrained layouts keep the familiar shapes.
        let rowCounts: [Int: Int] = [3: 2, 4: 2, 5: 2, 6: 2]
        for (n, expectedRows) in rowCounts {
            let rows = Set(LayoutEngine.frames(count: n, in: area, gap: gap).map(\.minY)).count
            check(rows == expectedRows, "n=\(n) on 1440×875: \(rows) rows, expected \(expectedRows)")
        }

        // Ultrawide: 3 windows become one row of 3 columns, not a 2×2 with a stretched row.
        let wide = CGRect(x: 0, y: 0, width: 3440, height: 1440)
        let wide3 = LayoutEngine.frames(count: 3, in: wide, gap: gap)
        check(Set(wide3.map(\.minY)).count == 1, "3 windows on an ultrawide should form one row: \(wide3)")

        // distribute(): water filling.
        check(LayoutEngine.distribute(300, mins: [0, 0, 0]) == [100, 100, 100], "even split")
        check(LayoutEngine.distribute(300, mins: [200, 0, 0]) == [200, 50, 50], "big minimum keeps its share")
        check(LayoutEngine.distribute(300, mins: [200, 200]) == [200, 200], "overflow returns the minimums")

        // A stubborn window gets at least its minimum, and nothing overlaps.
        do {
            var items = Array(repeating: LayoutItem(), count: 4)
            items[0].minSize = CGSize(width: 900, height: 300)
            let frames = LayoutEngine.frames(for: items, in: area, gap: gap)
            check(frames.count == 4, "min-size: 4 frames")
            check(frames[0].width >= 900, "min-size: window 0 got \(frames[0].width) wide, needs 900")
            check(noOverlaps(frames), "min-size: cells overlap \(frames)")
            check(frames.allSatisfy { inner.contains($0) }, "min-size: a cell escapes the area")
        }

        // Fixed-size window: centered in a cell at exactly its size, no overlap.
        do {
            var items = Array(repeating: LayoutItem(), count: 3)
            let fixed = CGSize(width: 230, height: 400)
            items[1].fixedSize = fixed
            let frames = LayoutEngine.frames(for: items, in: area, gap: gap)
            check(frames.count == 3, "fixed: 3 frames")
            check(frames[1].size == fixed, "fixed: size changed to \(frames[1].size)")
            check(noOverlaps(frames), "fixed: cells overlap \(frames)")
        }

        // Infeasible: minimums can't all fit. Still n frames with positive sizes, no crash.
        do {
            let items = Array(repeating: LayoutItem(minSize: CGSize(width: 1000, height: 700)), count: 4)
            let frames = LayoutEngine.frames(for: items, in: area, gap: gap)
            check(frames.count == 4, "infeasible: got \(frames.count) frames")
            check(frames.allSatisfy { $0.width >= 1000 && $0.height >= 700 }, "infeasible: minimums not honored")
        }

        let areas = [
            area,
            CGRect(x: -1920, y: 0, width: 1919, height: 1053),   // secondary display left of primary
            CGRect(x: 0, y: 0, width: 301, height: 203),         // tiny, odd dimensions
        ]
        for a in areas {
            let inset = a.insetBy(dx: gap, dy: gap)
            for n in 1...LayoutEngine.maxWindows {
                let frames = LayoutEngine.frames(count: n, in: a, gap: gap)
                check(frames.count == n, "n=\(n) in \(a): got \(frames.count) frames")
                for f in frames {
                    check(f.width > 0 && f.height > 0, "n=\(n): empty cell \(f)")
                    check(inset.contains(f), "n=\(n): cell \(f) escapes \(inset)")
                    check(f == f.integral, "n=\(n): cell \(f) is not pixel-aligned")
                }
                for i in frames.indices {
                    for j in frames.indices where j > i {
                        let overlap = frames[i].intersection(frames[j])
                        check(overlap.isNull || overlap.width <= 0 || overlap.height <= 0,
                              "n=\(n): cells \(frames[i]) and \(frames[j]) overlap")
                    }
                }
                // Every row spans the full width, including a short last row.
                let rows = Dictionary(grouping: frames, by: { $0.minY })
                for (_, row) in rows {
                    check(row.map(\.minX).min() == inset.minX, "n=\(n): row doesn't start at left edge")
                    check(row.map(\.maxX).max() == inset.maxX, "n=\(n): row doesn't reach right edge")
                }
                // Rows fill the full height, top first.
                check(frames.first?.minY == inset.minY, "n=\(n): first cell not at top")
                check(frames.map(\.maxY).max() == inset.maxY, "n=\(n): grid doesn't reach bottom")
            }
        }

        // Every style keeps the basic invariants for 1...8 unconstrained windows.
        for style in LayoutStyle.allCases {
            for n in 1...LayoutEngine.maxWindows {
                let frames = LayoutEngine.frames(count: n, in: area, style: style, gap: gap)
                check(frames.count == n, "\(style) n=\(n): \(frames.count) frames")
                check(frames.allSatisfy { inner.contains($0) && $0.width > 0 && $0.height > 0 },
                      "\(style) n=\(n): a cell escapes or is empty")
                check(noOverlaps(frames), "\(style) n=\(n): overlap")
            }
            check(LayoutEngine.frames(count: 1, in: area, style: style, gap: gap) == [inner], "\(style) n=1 fills")
        }

        // Master + stack: master on the left at ~60%, the stack shares one column on the right.
        do {
            let frames = LayoutEngine.frames(count: 4, in: area, style: .masterStack, gap: gap)
            let master = frames[0], stack = Array(frames.dropFirst())
            check(master.minX == inner.minX && master.height == inner.height, "master: full-height left column")
            check(abs(master.width - (inner.width - gap) * LayoutEngine.masterRatio) <= 1, "master: ~60% width, got \(master.width)")
            check(Set(stack.map(\.minX)).count == 1 && stack.allSatisfy { $0.maxX == inner.maxX }, "stack: one right column")
            check(stack.first?.minY == inner.minY && stack.last?.maxY == inner.maxY, "stack: spans full height")
        }

        // Master + stack honors minimums: a wide stack window takes width from the master.
        do {
            var items = Array(repeating: LayoutItem(), count: 3)
            items[2].minSize = CGSize(width: 700, height: 0)
            let frames = LayoutEngine.frames(for: items, in: area, style: .masterStack, gap: gap)
            check(frames[2].width >= 700, "stack min: got \(frames[2].width)")
            check(noOverlaps(frames), "stack min: overlap")
        }

        // Master + stack with too many windows for one column falls back to the grid
        // rather than producing slivers.
        do {
            let short = CGRect(x: 0, y: 0, width: 1440, height: 400)
            let frames = LayoutEngine.frames(count: 8, in: short, style: .masterStack, gap: gap)
            check(frames.count == 8 && frames.allSatisfy { $0.height >= 60 }, "stack fallback: slivers \(frames)")
        }

        // Columns: one row, equal widths.
        do {
            let frames = LayoutEngine.frames(count: 4, in: area, style: .columns, gap: gap)
            check(Set(frames.map(\.minY)).count == 1, "columns: single row")
            check((frames.map(\.width).max() ?? 0) - (frames.map(\.width).min() ?? 0) <= 1, "columns: equal widths")
        }

        // freeArea: tiling around floating windows.
        do {
            let usable = CGRect(x: 0, y: 25, width: 1440, height: 875)
            check(LayoutEngine.freeArea(in: usable, avoiding: []) == usable, "free: no obstacles → whole area")

            // Docked on the right: the left part remains.
            let right = CGRect(x: 1040, y: 25, width: 400, height: 875)
            check(LayoutEngine.freeArea(in: usable, avoiding: [right]) == CGRect(x: 0, y: 25, width: 1040, height: 875),
                  "free: right-docked float")

            // Small float in the bottom-right corner: the strip beside it (1140×875) beats
            // the strip above it (1440×575).
            let corner = CGRect(x: 1140, y: 600, width: 300, height: 300)
            check(LayoutEngine.freeArea(in: usable, avoiding: [corner]) == CGRect(x: 0, y: 25, width: 1140, height: 875),
                  "free: corner float → \(LayoutEngine.freeArea(in: usable, avoiding: [corner]))")

            // Floats on both edges: the middle column.
            let left = CGRect(x: 0, y: 25, width: 300, height: 875)
            check(LayoutEngine.freeArea(in: usable, avoiding: [left, right]) == CGRect(x: 300, y: 25, width: 740, height: 875),
                  "free: two edge floats → middle")

            // A float on another display doesn't count.
            check(LayoutEngine.freeArea(in: usable, avoiding: [CGRect(x: 2000, y: 0, width: 500, height: 500)]) == usable,
                  "free: off-area obstacle ignored")

            // A float in the middle leaves only strips too small to use, so the result
            // falls below Tiler's 40% threshold and the caller tiles full screen instead.
            let middle = CGRect(x: 300, y: 150, width: 840, height: 600)
            let free = LayoutEngine.freeArea(in: usable, avoiding: [middle])
            check(free.width * free.height < 0.4 * usable.width * usable.height, "free: mid-screen float → too small (\(free))")

            // Everything covered → zero.
            check(LayoutEngine.freeArea(in: usable, avoiding: [usable]) == .zero, "free: fully covered → zero")

            // Fill Empty Space: the free area, one gap in from everything around it.
            check(LayoutEngine.fillFrame(in: usable, avoiding: [right], gap: 8) == CGRect(x: 8, y: 33, width: 1024, height: 859),
                  "fill: left of a right-docked window → \(String(describing: LayoutEngine.fillFrame(in: usable, avoiding: [right], gap: 8)))")
            check(LayoutEngine.fillFrame(in: usable, avoiding: [], gap: 8) == usable.insetBy(dx: 8, dy: 8), "fill: empty screen → maximize")
            check(LayoutEngine.fillFrame(in: usable, avoiding: [usable], gap: 8) == nil, "fill: no room → nil")
        }

        // Snap positions.
        do {
            let size = CGSize(width: 600, height: 400)
            let current = CGRect(x: 300, y: 200, width: size.width, height: size.height)
            func snap(_ p: SnapPosition, from window: CGRect? = nil) -> CGRect {
                LayoutEngine.snapFrame(p, in: area, gap: gap, window: window ?? current)
            }

            check(snap(.maximize) == inner, "snap: maximize fills the inset area")
            let left = snap(.leftHalf), right = snap(.rightHalf)
            check(left.minX == inner.minX && right.maxX == inner.maxX, "snap: halves reach the edges")
            check(right.minX - left.maxX == gap, "snap: halves one gap apart, got \(right.minX - left.maxX)")
            check(left.height == inner.height && abs(left.width - right.width) <= 1, "snap: halves equal and full height")
            // Top/bottom halves keep the window's x and width; only the vertical changes.
            let top = snap(.topHalf), bottom = snap(.bottomHalf)
            check(top.minX == current.minX && top.width == current.width, "snap: top half keeps x/width, got \(top)")
            check(bottom.minX == current.minX && bottom.width == current.width, "snap: bottom half keeps x/width")
            check(top.minY == inner.minY && bottom.maxY == inner.maxY, "snap: top/bottom reach the edges")
            check(bottom.minY - top.maxY == gap, "snap: top/bottom one gap apart")
            // A left-third window snapped to the top becomes the top-left third.
            let third = snap(.firstThird)
            check(snap(.topHalf, from: third).minX == third.minX && snap(.topHalf, from: third).width == third.width,
                  "snap: left third + top half = top-left third")
            // Hanging off the right edge: pulled back inside, width kept.
            let offRight = snap(.topHalf, from: CGRect(x: 1300, y: 100, width: 600, height: 400))
            check(offRight.maxX == inner.maxX && offRight.width == 600, "snap: off-screen window pulled inside (\(offRight))")
            // Wider than the screen: narrowed to fit.
            check(snap(.bottomHalf, from: CGRect(x: -100, y: 0, width: 3000, height: 400)).width == inner.width,
                  "snap: too-wide window narrowed to the screen")

            let corners = [snap(.topLeft), snap(.topRight), snap(.bottomLeft), snap(.bottomRight)]
            check(noOverlaps(corners), "snap: corners overlap")
            check(corners[0].minX == inner.minX && corners[0].minY == inner.minY, "snap: top-left in the corner")
            check(corners[3].maxX == inner.maxX && corners[3].maxY == inner.maxY, "snap: bottom-right in the corner")

            let thirds = [snap(.firstThird), snap(.centerThird), snap(.lastThird)]
            check(noOverlaps(thirds), "snap: thirds overlap")
            check(thirds[1].minX - thirds[0].maxX == gap && thirds[2].minX - thirds[1].maxX == gap, "snap: thirds one gap apart")
            check(snap(.firstTwoThirds).maxX == thirds[1].maxX, "snap: left two-thirds ends where the center third does")
            check(snap(.lastTwoThirds).minX == thirds[1].minX, "snap: right two-thirds starts where the center third does")

            // Stretch vertically: x and width kept, full height.
            let stretched = snap(.stretchVertical)
            check(stretched.minX == current.minX && stretched.width == current.width, "snap: stretch keeps x/width")
            check(stretched.minY == inner.minY && stretched.maxY == inner.maxY, "snap: stretch is full height")

            // Cycling thirds: none → first → center → last → first.
            let cycle: [SnapPosition] = [.firstThird, .centerThird, .lastThird]
            func next(_ w: CGRect) -> SnapPosition { LayoutEngine.nextSnap(in: cycle, window: w, area: area, gap: gap) }
            check(next(current) == .firstThird, "cycle: from elsewhere starts at the first third")
            check(next(snap(.firstThird)) == .centerThird, "cycle: first → center")
            check(next(snap(.centerThird)) == .lastThird, "cycle: center → last")
            check(next(snap(.lastThird)) == .firstThird, "cycle: last wraps to first")
            // A few points off (Terminal's grid snapping) still counts as being there.
            check(next(snap(.centerThird).insetBy(dx: 4, dy: 3)) == .lastThird, "cycle: tolerance")
            // Top half → full height → top half, keeping the window's x and width.
            let vertical: [SnapPosition] = [.topHalf, .stretchVertical]
            func nextV(_ w: CGRect) -> SnapPosition { LayoutEngine.nextSnap(in: vertical, window: w, area: area, gap: gap) }
            check(nextV(current) == .topHalf, "cycle: top key starts at top half")
            check(nextV(snap(.topHalf)) == .stretchVertical, "cycle: top half → full height")
            check(nextV(snap(.stretchVertical)) == .topHalf, "cycle: full height → top half")
            check(LayoutEngine.nextSnap(in: [.bottomHalf, .stretchVertical], window: snap(.bottomHalf), area: area, gap: gap)
                  == .stretchVertical, "cycle: bottom half → full height")


            let pair: [SnapPosition] = [.firstTwoThirds, .lastTwoThirds]
            check(LayoutEngine.nextSnap(in: pair, window: snap(.firstTwoThirds), area: area, gap: gap) == .lastTwoThirds,
                  "cycle: two thirds toggles")

            let centered = snap(.center)
            check(centered.size == size, "snap: center keeps size")
            check(abs(centered.midX - inner.midX) <= 1 && abs(centered.midY - inner.midY) <= 1, "snap: center is centered")
            let huge = LayoutEngine.snapFrame(.center, in: area, gap: gap, window: CGRect(x: 0, y: 0, width: 5000, height: 5000))
            check(huge == inner, "snap: oversized window centered is clamped to the area")
        }

        // Smart Columns. Describe a layout as its columns, left to right, top to bottom.
        do {
            func shape(_ frames: [CGRect]) -> [[Int]] {
                Dictionary(grouping: frames.indices, by: { frames[$0].minX }).sorted { $0.key < $1.key }
                    .map { $0.value.sorted { frames[$0].minY < frames[$1].minY }.map { $0 + 1 } }
            }
            let wide = CGSize(width: 3127, height: 1309), normal = CGSize(width: 1920, height: 1080)
            // Usable areas without the menu bar and Dock. The normal one is 1.97:1 on its own.
            let wideArea = CGRect(x: 0, y: 25, width: 3127, height: 1204), normalArea = CGRect(x: 0, y: 25, width: 1920, height: 975)
            let wideShapes: [[[Int]]] = [[[1]], [[1], [2]], [[1], [2], [3]], [[1], [2], [3, 4]], [[1], [2, 5], [3, 4]],
                                         [[1, 6], [2, 5], [3, 4]], [[1], [2, 7], [3, 6], [4, 5]], [[1, 8], [2, 7], [3, 6], [4, 5]]]
            let normalShapes: [[[Int]]] = [[[1]], [[1], [2]], [[1], [2, 3]], [[1, 4], [2, 3]], [[1], [2, 5], [3, 4]],
                                           [[1, 6], [2, 5], [3, 4]], [[1], [2, 7], [3, 6], [4, 5]], [[1, 8], [2, 7], [3, 6], [4, 5]]]
            for (screen, usable, shapes) in [(wide, wideArea, wideShapes), (normal, normalArea, normalShapes)] {
                for (i, expected) in shapes.enumerated() {
                    let frames = LayoutEngine.frames(count: i + 1, in: usable, style: .smartColumns, gap: gap, screen: screen)
                    check(shape(frames) == expected, "smart columns: n=\(i + 1) on \(screen), got \(shape(frames))")
                    check(noOverlaps(frames), "smart columns: n=\(i + 1) overlaps")
                    check(frames.allSatisfy { usable.insetBy(dx: gap, dy: gap).contains($0) }, "smart columns: n=\(i + 1) leaves the area")
                }
            }
            check(!LayoutEngine.isUltrawide(normal) && !LayoutEngine.isUltrawide(CGSize(width: 1366, height: 768)), "16:9 isn't ultrawide")
            check(LayoutEngine.isUltrawide(CGSize(width: 2560, height: 1080)), "21:9 is ultrawide")

            // Part of the screen (Tile Others): columns stay near their full-screen width.
            check(LayoutEngine.majorColumns(areaWidth: 2085, screen: wide) == 2, "two thirds of an ultrawide: 2 columns")
            check(LayoutEngine.majorColumns(areaWidth: 1563, screen: wide) == 2, "half of an ultrawide: 2 columns")
            check(LayoutEngine.majorColumns(areaWidth: 1042, screen: wide) == 1, "a third of an ultrawide: 1 column")
            check(LayoutEngine.majorColumns(areaWidth: 960, screen: normal) == 1, "half of a 16:9 screen: 1 column")

            // A minimum height gives an uneven split, a minimum width an uneven column.
            var items = Array(repeating: LayoutItem(), count: 4)
            items[3].minSize = CGSize(width: 1200, height: 800)
            let uneven = LayoutEngine.frames(for: items, in: wideArea, style: .smartColumns, gap: gap, screen: wide)
            check(shape(uneven) == [[1], [2], [3, 4]] && uneven[3].width >= 1199 && uneven[3].height >= 799 && noOverlaps(uneven),
                  "smart columns: honors minimums, got \(uneven)")
            // Two tall windows can't share a column: same result as the grid.
            let tall = Array(repeating: LayoutItem(minSize: CGSize(width: 300, height: 700)), count: 4)
            check(LayoutEngine.frames(for: tall, in: wideArea, style: .smartColumns, gap: gap, screen: wide)
                  == LayoutEngine.frames(for: tall, in: wideArea, style: .grid, gap: gap), "smart columns: falls back to the grid")
        }

        // Settle
        do {
            func settle(_ frames: [CGRect], mins: [CGSize] = [], in a: CGRect? = nil) -> [CGRect] {
                let items = frames.indices.map { LayoutItem(minSize: $0 < mins.count ? mins[$0] : .zero, current: frames[$0]) }
                return LayoutEngine.frames(for: items, in: a ?? area, style: .settle, gap: gap)
            }
            func covers(_ frames: [CGRect], _ name: String) {
                check(noOverlaps(frames), "settle: \(name) overlaps, got \(frames)")
                check(frames.allSatisfy { inner.contains($0) }, "settle: \(name) leaves the area, got \(frames)")
                // Each cut loses one gap strip at most as long as the area is wide.
                let total = frames.reduce(0) { $0 + $1.width * $1.height }
                check(total >= inner.width * inner.height - CGFloat(frames.count - 1) * gap * inner.width, "settle: \(name) leaves a hole")
            }
            func near(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> Bool {
                abs(a.minX - b.minX) <= t && abs(a.maxX - b.maxX) <= t && abs(a.minY - b.minY) <= t && abs(a.maxY - b.maxY) <= t
            }

            check(settle([CGRect(x: 300, y: 200, width: 400, height: 300)]) == [inner], "settle: one window fills the area")

            // Already tiled, any layout: nothing moves.
            for style in LayoutStyle.allCases where style != .settle {
                for n in 1...8 {
                    let tiled = LayoutEngine.frames(count: n, in: area, style: style, gap: gap)
                    let again = settle(tiled)
                    check(zip(tiled, again).allSatisfy { near($0, $1, 2) }, "settle: \(style) n=\(n) should stay put")
                }
            }

            // Nudged: every window ends up close to where it was, whatever the window order.
            let jitter: [(CGFloat, CGFloat)] = [(9, -7), (-12, 10), (6, 12), (-8, -11), (11, 5), (-5, 8), (7, -9), (-10, 6)]
            for style in [LayoutStyle.grid, .masterStack, .smartColumns] {
                for n in 2...6 {
                    let tiled = Array(LayoutEngine.frames(count: n, in: area, style: style, gap: gap).reversed())
                    let messy = tiled.enumerated().map { $1.offsetBy(dx: jitter[$0].0, dy: jitter[$0].1).insetBy(dx: 4, dy: 3) }
                    let result = settle(messy)
                    covers(result, "\(style) n=\(n) nudged")
                    check(zip(tiled, result).allSatisfy { near($0, $1, 30) }, "settle: \(style) n=\(n) nudged moved too far")
                }
            }

            // Proportions survive: a 70/30 split stays 70/30.
            let uneven = settle([CGRect(x: 20, y: 60, width: 970, height: 800), CGRect(x: 1010, y: 40, width: 400, height: 820)])
            covers(uneven, "70/30")
            check(abs(uneven[0].width / inner.width - 0.69) < 0.03, "settle: keeps 70/30, got \(uneven)")

            // A closed window's space goes to its neighbors.
            let grid4 = LayoutEngine.frames(count: 4, in: area, gap: gap)
            let closed = settle(Array(grid4.prefix(3)))
            covers(closed, "after closing one of four")

            // A roughly 2×2 arrangement comes out as a straight cross.
            let cross = settle([grid4[0], grid4[1].insetBy(dx: 0, dy: 8), grid4[2], grid4[3].offsetBy(dx: 0, dy: 9)])
            check(cross[0].maxY == cross[1].maxY && cross[0].maxX == cross[2].maxX, "settle: 2×2 lines up, got \(cross)")

            // A pile: tiled evenly, no slivers.
            for n in 2...8 {
                let pile = settle(Array(repeating: inner, count: n))
                covers(pile, "pile of \(n)")
                let sizes = pile.map { $0.width * $0.height }
                check(sizes.max()! / sizes.min()! < 2.2, "settle: pile of \(n) is uneven, got \(pile)")
                check(pile.allSatisfy { $0.width >= 250 && $0.height >= 180 }, "settle: pile of \(n) has slivers, got \(pile)")
            }

            // Minimum sizes push the border; windows outside the area are brought in.
            let halves = LayoutEngine.frames(count: 2, in: area, gap: gap)
            let pushed = settle(halves, mins: [.zero, CGSize(width: 900, height: 0)])
            check(pushed[1].width >= 899 && noOverlaps(pushed), "settle: honors minimums, got \(pushed)")
            covers(settle([CGRect(x: -500, y: 100, width: 700, height: 500), CGRect(x: 1300, y: 600, width: 900, height: 700)]), "off-screen windows")

            let start = Date()
            _ = settle((0..<8).map { CGRect(x: CGFloat($0) * 90, y: 30 + CGFloat(($0 * 5) % 8) * 60, width: 600, height: 400) })
            print("LayoutEngine: settling 8 windows took \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        }

        // A gap larger than the area leaves no room: produce nothing rather than negative sizes.
        check(LayoutEngine.frames(count: 4, in: CGRect(x: 0, y: 0, width: 20, height: 20), gap: 30).isEmpty,
              "oversized gap should produce no frames")

        // Divider handle
        let leftWin = CGRect(x: 8, y: 33, width: 708, height: 859)
        let rightWin = CGRect(x: 724, y: 33, width: 708, height: 859)
        let pair = LayoutEngine.sharedEdges([leftWin, rightWin], gap: gap)
        check(pair.count == 1 && pair[0].first == 0 && pair[0].second == 1 && pair[0].vertical,
              "divider: side-by-side windows share a vertical edge, got \(pair)")
        check(pair.first?.strip == CGRect(x: 715, y: 33, width: 10, height: 859), "divider: strip covers the gap, got \(String(describing: pair.first?.strip))")
        check(LayoutEngine.sharedEdges([leftWin, rightWin.offsetBy(dx: 100, dy: 0)], gap: gap).isEmpty, "divider: too far apart")
        check(LayoutEngine.sharedEdges([leftWin, rightWin.offsetBy(dx: 18, dy: 0)], gap: gap).count == 1, "divider: terminal-sized gap still counts")
        check(LayoutEngine.sharedEdges([leftWin, CGRect(x: 724, y: 880, width: 300, height: 100)], gap: gap).isEmpty, "divider: needs overlap")

        // 2×2 grid: the left/right divider moves the whole column boundary.
        let grid4 = LayoutEngine.frames(count: 4, in: area, gap: gap)
        let shared4 = LayoutEngine.sharedEdges(grid4, gap: gap)
        check(shared4.count == 4, "divider: a 2×2 grid has 4 shared edges, got \(shared4.count)")
        if let firstVertical = shared4.first(where: \.vertical) {
            let line = LayoutEngine.line(of: firstVertical, in: grid4, shared: shared4)
            check(line.before.count == 2 && line.after.count == 2, "divider: column boundary moves 2 + 2 windows, got \(line)")
        }

        // A window in front hides part of the border: only the visible parts get the handle.
        do {
            let strip = CGRect(x: 715, y: 33, width: 10, height: 859)
            func parts(_ covering: [CGRect]) -> [CGRect] { LayoutEngine.visibleSegments(of: strip, vertical: true, covering: covering) }
            let float = CGRect(x: 600, y: 300, width: 300, height: 200)
            check(parts([]) == [strip], "divider: nothing in front, whole strip")
            check(parts([float]) == [CGRect(x: 715, y: 33, width: 10, height: 267), CGRect(x: 715, y: 500, width: 10, height: 392)],
                  "divider: a float in the middle leaves two parts, got \(parts([float]))")
            check(parts([float, CGRect(x: 700, y: 350, width: 50, height: 250)]).last?.minY == 600, "divider: overlapping floats merge")
            check(parts([CGRect(x: 0, y: 300, width: 715, height: 200)]) == [strip], "divider: a window beside the strip doesn't hide it")
            check(parts([area]).isEmpty, "divider: fully hidden")
            check(parts([CGRect(x: 600, y: 50, width: 300, height: 900)]).isEmpty, "divider: a 17 pt leftover is too short")
            let flat = LayoutEngine.visibleSegments(of: CGRect(x: 0, y: 400, width: 1000, height: 10), vertical: false,
                                                    covering: [CGRect(x: 0, y: 300, width: 400, height: 200)])
            check(flat == [CGRect(x: 400, y: 400, width: 600, height: 10)], "divider: horizontal strip, got \(flat)")
        }

        // Modes are named after the drag direction: 2 side-by-side and 2 stacked borders in a 2×2.
        check(SharedEdgeMode.allCases.map { mode in shared4.filter(mode.allows).count } == [4, 2, 2, 0], "divider: modes filter edges")
        check(SharedEdgeMode.horizontal.allows(pair[0]) && !SharedEdgeMode.vertical.allows(pair[0]), "divider: side by side is horizontal")

        let moved = LayoutEngine.moveDivider(before: [(leftWin, CGSize(width: 100, height: 100))],
                                             after: [(rightWin, CGSize(width: 100, height: 100))], vertical: true, delta: 100)
        check(moved.delta == 100 && moved.before == [CGRect(x: 8, y: 33, width: 808, height: 859)]
              && moved.after == [CGRect(x: 824, y: 33, width: 608, height: 859)], "divider: both windows resize, got \(moved)")
        let clampedMove = LayoutEngine.moveDivider(before: [(leftWin, .zero)], after: [(rightWin, CGSize(width: 600, height: 0))],
                                                   vertical: true, delta: 300)
        check(clampedMove.delta == 108 && clampedMove.after.first?.width == 600, "divider: clamped to the minimum, got \(clampedMove)")
        // Already below its minimum: no jump on the first pixel, may grow, can't shrink.
        for (delta, expected) in [(CGFloat(1), CGFloat(1)), (-50, 0), (0, 0), (40, 40)] {
            let small = LayoutEngine.moveDivider(before: [(CGRect(x: 0, y: 0, width: 300, height: 500), CGSize(width: 600, height: 0))],
                                                 after: [(CGRect(x: 308, y: 0, width: 1000, height: 500), .zero)], vertical: true, delta: delta)
            check(small.delta == expected, "divider: below minimum, delta \(delta) gave \(small.delta)")
        }
        let up = LayoutEngine.moveDivider(before: [(CGRect(x: 0, y: 0, width: 100, height: 400), .zero)],
                                          after: [(CGRect(x: 0, y: 408, width: 100, height: 400), .zero)], vertical: false, delta: -50)
        check(up.before.first?.height == 350 && up.after.first?.minY == 358 && up.after.first?.height == 450, "divider: horizontal divider, got \(up)")

        if failures == 0 {
            print("LayoutEngine: all tests passed")
            exit(0)
        } else {
            print("LayoutEngine: \(failures) failure(s)")
            exit(1)
        }
    }
}
