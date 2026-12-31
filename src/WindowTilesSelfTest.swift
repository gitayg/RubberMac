import AppKit

// --selftest windowtiles [folder]: the tiles of made-up screens and which made-up window gets which; how a window is
// put in its tile, with stand-ins for its app; which windows count; what the note and the log say; the grid each screen
// keeps; ⌃⌘T; and the card's rows, drawn to PNGs if a folder is given. Looks at no real window, moves none and presses
// no key. The settings it changes are put back.
enum WindowTilesSelfTest {
    typealias Check = (Bool, String) -> Void

    static let plain = ScreenArea(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), visible: CGRect(x: 0, y: 25, width: 1920, height: 985))
    // The spot marked on this Mac's TV.
    static let camera = ScreenArea(frame: plain.frame, visible: CGRect(x: 0, y: 30, width: 1920, height: 1050),
                                   blocked: CGRect(x: 749, y: 709, width: 219, height: 371))

    static func report() -> String {
        var lines: [String] = []
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }

        NSApp.setActivationPolicy(.accessory)
        let stored = settings()
        tileChecks(check)
        assignChecks(check)
        repeatChecks(check)
        WindowTilesMoveSelfTest.windowChecks(check)
        WindowTilesMoveSelfTest.placeChecks(check)
        WindowTilesMoveSelfTest.noteChecks(check)
        WindowTilesKeySelfTest.checks(check)
        WindowTilesSettingsSelfTest.checks(check)
        let after = settings()
        check(stored?.isEqual(after) ?? (after == nil), "no stored setting changed")
        return (lines + [failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n")
    }

    // Less the focus order, which the running RubberMAC writes whenever a window comes forward.
    static func settings() -> NSDictionary? {
        UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName)
            .map { $0.filter { $0.key != "focusHistory" } as NSDictionary }
    }

    static func text(_ rect: CGRect?) -> String {
        rect.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" } ?? "none"
    }

    static var everyGrid: [SnapGrid] {
        WindowTilesPlan.columnChoices.flatMap { columns in WindowTilesPlan.rowChoices.map { SnapGrid(columns: columns, rows: $0) } }
    }

    // MARK: The tiles

    private static func tileChecks(_ check: Check) {
        let visibles = [plain.visible, CGRect(x: -1366, y: 38, width: 1366, height: 731), CGRect(x: 1920, y: -515, width: 3439, height: 1415),
                        CGRect(x: 0, y: 25, width: 1079, height: 1893)]
        var wrong: [String] = []
        for visible in visibles {
            for grid in everyGrid {
                let tiles = WindowTilesPlan.tiles(ScreenArea(frame: visible, visible: visible), grid)
                // Inside, none over another and the same area in all: no gap either.
                let covered = tiles.reduce(0) { $0 + $1.width * $1.height } == visible.width * visible.height
                let apart = tiles.indices.allSatisfy { a in
                    tiles[(a + 1)...].allSatisfy { let part = tiles[a].intersection($0); return part.isNull || part.width * part.height == 0 }
                }
                let whole = tiles.allSatisfy { visible.contains($0) && $0 == $0.integral }
                if tiles.count != grid.columns * grid.rows || !covered || !apart || !whole { wrong.append("\(grid.columns) × \(grid.rows) of \(text(visible))") }
            }
        }
        check(wrong.isEmpty, "all \(everyGrid.count) grids on \(visibles.count) screens cover what's left by the menu bar and the Dock, on whole points, "
              + "with no gap and no overlap" + (wrong.isEmpty ? "" : "; wrong: " + wrong.joined(separator: " | ")))
        let six = WindowTilesPlan.tiles(plain, SnapGrid(columns: 3, rows: 2))
        check(six == [CGRect(x: 0, y: 25, width: 640, height: 492), CGRect(x: 640, y: 25, width: 640, height: 492), CGRect(x: 1280, y: 25, width: 640, height: 492),
                      CGRect(x: 0, y: 517, width: 640, height: 493), CGRect(x: 640, y: 517, width: 640, height: 493), CGRect(x: 1280, y: 517, width: 640, height: 493)],
              "3 × 2 goes row by row from the top left: \(six.map(text).joined(separator: " | "))")

        let clear = WindowTilesPlan.tiles(camera, SnapGrid(columns: 3, rows: 2)), whole = WindowTilesPlan.tiles(ScreenArea(frame: camera.frame, visible: camera.visible), SnapGrid(columns: 3, rows: 2))
        check(clear[4] == CGRect(x: 968, y: 555, width: 312, height: 525) && clear.indices.filter { clear[$0] != whole[$0] } == [4],
              "with the camera marked, the tile behind it keeps to the bigger part beside it (\(text(clear[4]))) and the others don't change")
        let touching = everyGrid.filter { grid in
            WindowTilesPlan.tiles(camera, grid).contains { let part = $0.intersection(camera.blocked!); return !part.isNull && part.width * part.height > 0 && !camera.blocked!.contains($0) }
        }
        check(touching.isEmpty, "in every grid the tiles keep clear of the camera, but for one it covers entirely")
        check(SnapGrid.standard.columns == 2 && SnapGrid.standard.rows == 2
              && WindowTilesPlan.tiles(camera, .standard) == [0, 1].flatMap { row in [0, 1].map { SnapGeometry.pane(camera, .standard, column: $0, row: row) } },
              "the tiles are the panes snapping uses")
    }

    // MARK: Who goes where

    private static func assign(_ windows: [CGRect], _ grid: SnapGrid, _ area: ScreenArea = plain) -> [Int] {
        WindowTilesPlan.assign(windows, to: WindowTilesPlan.tiles(area, grid), within: area.visible)
    }

    private static func assignChecks(_ check: Check) {
        let quarters = WindowTilesPlan.tiles(plain, .standard), thirds = WindowTilesPlan.tiles(plain, SnapGrid(columns: 3, rows: 1))
        func expect(_ windows: [CGRect], _ grid: SnapGrid, _ wanted: [Int], _ what: String) {
            let got = assign(windows, grid)
            check(got == wanted, "\(what): \(got.map { "\($0 + 1)" }.joined(separator: ", "))")
        }
        expect([CGRect(x: 1300, y: 600, width: 500, height: 350), CGRect(x: 40, y: 60, width: 500, height: 350), CGRect(x: 60, y: 580, width: 700, height: 400),
                CGRect(x: 1200, y: 90, width: 700, height: 420)], .standard, [3, 0, 2, 1], "four windows, one in each corner, each go to their corner's tile")
        expect([quarters[1], quarters[0], quarters[2], quarters[3]], .standard, [1, 0, 2, 3], "two windows dragged onto each other's tiles keep them")
        let nearly = quarters[1].offsetBy(dx: -70, dy: 30)
        expect([nearly, quarters[1], quarters[2], quarters[3]], .standard, [1, 0, 2, 3],
               "one dragged most of the way onto another's tile gets it, and the other takes the tile left empty")
        expect([thirds[1], thirds[0], thirds[1]], SnapGrid(columns: 3, rows: 1), [1, 0, 2],
               "dragged from the last of three onto the middle one: those two swap and the first stays")
        expect([thirds[1], thirds[1], thirds[2]], SnapGrid(columns: 3, rows: 1), [1, 0, 2],
               "and from the first onto the middle one: the last stays")
        let pile = CGRect(x: 100, y: 100, width: 600, height: 380)
        expect([pile, pile, pile], .standard, [0, 2, 1], "three in one place: the front one gets that tile, then the tile below, which is nearer than the one beside it")
        expect([plain.visible, plain.visible, plain.visible], .standard, [0, 1, 2], "maximized windows, as near to every tile, go front to back in reading order")
        expect([plain.visible, quarters[0], quarters[1], quarters[3]], .standard, [2, 0, 1, 3], "a maximized one in front of tiled ones gets the tile that's free")

        // More windows than tiles.
        let halves = SnapGrid(columns: 2, rows: 1), left = CGRect(x: 100, y: 100, width: 600, height: 700), right = CGRect(x: 1200, y: 100, width: 600, height: 700)
        expect([left, left, left, left, left, left, left], halves, [0, 1, 0, 1, 0, 1, 0], "seven windows on the left in two tiles: the front two get one each, "
               + "the rest go behind them in pairs")
        let shared = assign([left, right, right, right, left, right], halves)
        check(shared == [0, 1, 1, 0, 0, 1], "each pair by where it is: \(shared.map { "\($0 + 1)" }.joined(separator: ", "))")
        var uneven: [String] = []
        for grid in everyGrid {
            for count in 0...30 {
                let tiles = grid.columns * grid.rows, got = assign(scattered(count, seed: UInt64(count)), grid)
                let counts = (0..<tiles).map { tile in got.filter { $0 == tile }.count }
                if got.count != count || counts.max()! - counts.min()! > 1 || Set(got.prefix(tiles)).count != min(count, tiles) { uneven.append("\(count) in \(grid.columns) × \(grid.rows)") }
            }
        }
        check(uneven.isEmpty, "0 to 30 windows in every grid: the front ones all have tiles of their own, and no tile has more than one window over another"
              + (uneven.isEmpty ? "" : "; wrong: " + uneven.joined(separator: " | ")))
        expect([CGRect(x: 1300, y: 600, width: 500, height: 350), CGRect(x: 40, y: 60, width: 500, height: 350)], SnapGrid(columns: 3, rows: 2), [5, 0],
               "two windows in six tiles: each to its nearest, the others stay empty")
        check(assign([], .standard).isEmpty, "no windows: nothing to do")
    }

    // Anywhere on the screen or half off it, any size up to a maximized window; the same ones for a seed.
    static func scattered(_ count: Int, seed: UInt64, on area: ScreenArea = plain) -> [CGRect] {
        var state = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        func random(_ upTo: CGFloat) -> CGFloat {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (CGFloat(state >> 40) / CGFloat(1 << 24) * upTo).rounded()
        }
        return (0..<count).map { _ in
            if random(1) == 0, random(4) == 0 { return area.visible }
            let width = 200 + random(area.visible.width - 200), height = 120 + random(area.visible.height - 120)
            return CGRect(x: area.visible.minX - width / 2 + random(area.visible.width), y: area.visible.minY + random(area.visible.height - height / 2),
                          width: width, height: height)
        }
    }

    // MARK: Twice

    // Every window in place after one press must be left alone by the next, whatever its app made of its size.
    private static func repeatChecks(_ check: Check) {
        var runs = 0
        var moved: [String] = []
        for (name, area) in [("plain", plain), ("with the camera", camera)] {
            for grid in everyGrid {
                for count in [1, 3, 5, 9, 14] {
                    let windows = scattered(count, seed: UInt64(count * 100 + grid.columns * 10 + grid.rows), on: area).enumerated().map { index, frame in
                        // Some take any size, some stop at a minimum, some keep the size they have.
                        StandInWindow(frame, minimum: index % 4 == 1 ? CGSize(width: 700, height: 300) : index % 4 == 2 ? CGSize(width: 400, height: 560) : .zero,
                                      fixed: index % 7 == 3 ? CGSize(width: 260, height: 180) : nil)
                    }
                    press(windows, grid, area)
                    let settled = windows.map(\.frame)
                    windows.forEach { $0.seen = [] }
                    press(windows, grid, area)
                    runs += 1
                    let restless = windows.indices.filter { index in windows[index].seen.contains { $0 != settled[index] } }
                    if !restless.isEmpty { moved.append("\(count) in \(grid.columns) × \(grid.rows) \(name): " + restless.map { "\(text(settled[$0])) → \(text(windows[$0].frame))" }.joined(separator: ", ")) }
                }
            }
        }
        check(moved.isEmpty, "pressed twice, the second press moves nothing, not even for a moment (\(runs) made-up screens of windows, some with a smallest or a fixed size)"
              + (moved.isEmpty ? "" : "; \(moved.count) moved: " + moved.prefix(5).joined(separator: " | ")))
    }

    static func press(_ windows: [StandInWindow], _ grid: SnapGrid, _ area: ScreenArea) {
        let tiles = WindowTilesPlan.tiles(area, grid)
        for (window, tile) in zip(windows, WindowTilesPlan.assign(windows.map(\.frame), to: tiles, within: area.visible)) {
            _ = window.place(in: tiles[tile], area)
        }
    }
}

// A window as its app keeps it: no smaller than its minimum, or always one size.
final class StandInWindow {
    private(set) var frame: CGRect
    private let minimum: CGSize
    private let fixed: CGSize?
    var stays = false
    // Stops answering after this many changes.
    var answers = Int.max
    // Everywhere it has been.
    var seen: [CGRect] = []
    private(set) var changes = 0

    init(_ frame: CGRect, minimum: CGSize = .zero, fixed: CGSize? = nil) {
        self.frame = CGRect(origin: frame.origin, size: fixed ?? CGSize(width: max(frame.width, minimum.width), height: max(frame.height, minimum.height)))
        self.minimum = minimum
        self.fixed = fixed
    }

    // Size, move, size, as AX.setFrame does.
    func set(_ wanted: CGRect) {
        changes += 1
        guard !stays, changes <= answers else { return }
        let size = fixed ?? CGSize(width: max(wanted.width, minimum.width), height: max(wanted.height, minimum.height))
        frame.size = size
        seen.append(frame)
        frame.origin = wanted.origin
        seen.append(frame)
    }

    func place(in tile: CGRect, _ area: ScreenArea) -> WindowTilesMover.Placing {
        WindowTilesMover.place(frame, in: tile, within: area.visible, frame: { self.changes <= self.answers ? self.frame : nil }, set: set)
    }
}
