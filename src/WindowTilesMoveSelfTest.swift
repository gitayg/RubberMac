import AppKit

// The part of --selftest windowtiles about the windows themselves: which count, how one is put in its tile, and what's
// said about it afterwards.
enum WindowTilesMoveSelfTest {
    typealias Check = WindowTilesSelfTest.Check
    private static let text: (CGRect?) -> String = WindowTilesSelfTest.text

    static func windowChecks(_ check: Check) {
        func kept(_ role: String? = kAXWindowRole, _ subrole: String? = kAXStandardWindowSubrole, minimized: Bool = false, fullScreen: Bool = false) -> Bool {
            WindowTilesPlan.isOrdinary(role: role, subrole: subrole, minimized: minimized, fullScreen: fullScreen)
        }
        let left: [(String, Bool)] = [
            ("a sheet", kept(kAXSheetRole, nil)), ("a dialog", kept(kAXWindowRole, kAXDialogSubrole)), ("a system dialog", kept(kAXWindowRole, kAXSystemDialogSubrole)),
            ("a floating panel", kept(kAXWindowRole, kAXFloatingWindowSubrole)), ("one of no kind", kept(kAXWindowRole, nil)), ("one that says nothing", kept(nil, nil)),
            ("a minimized window", kept(minimized: true)), ("a full-screen window", kept(fullScreen: true)),
        ]
        let wrong = left.filter(\.1).map(\.0)
        check(kept() && wrong.isEmpty, "an ordinary window counts; left alone: \(left.map(\.0).joined(separator: ", "))"
              + (wrong.isEmpty ? "" : "; counted anyway: " + wrong.joined(separator: ", ")))

        // The window server's list, front to back, of what's on the desktops showing: no minimized or hidden windows.
        func entry(_ id: Int, _ pid: Int, layer: Int = 0, _ frame: CGRect) -> [String: Any] {
            [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer,
             kCGWindowBounds as String: frame.dictionaryRepresentation as NSDictionary]
        }
        let frame = CGRect(x: 10, y: 40, width: 500, height: 300)
        let seen = WindowTilesPlan.seen([entry(7, 100, layer: 25, frame), entry(9, 200, frame), entry(3, 100, layer: 3, frame), entry(5, 100, frame.offsetBy(dx: 5, dy: 0)),
                                         [kCGWindowLayer as String: 0]])
        check(seen == [WindowTilesPlan.Seen(id: 9, pid: 200, frame: frame), WindowTilesPlan.Seen(id: 5, pid: 100, frame: frame.offsetBy(dx: 5, dy: 0))],
              "from the window server's list, front to back: only windows at the ordinary level (\(seen.map { "\($0.id)" }.joined(separator: ", ")))")

        let screens = [WindowTilesSelfTest.plain, ScreenArea(frame: CGRect(x: 1920, y: -180, width: 2560, height: 1440), visible: CGRect(x: 1920, y: -155, width: 2560, height: 1415))]
        func on(_ frame: CGRect) -> Int? { WindowTilesPlan.screen(of: frame, in: screens) }
        check(on(CGRect(x: 1500, y: 200, width: 800, height: 600)) == 0 && on(CGRect(x: 1600, y: 200, width: 800, height: 600)) == 1,
              "a window across two screens belongs to the one with most of it")
        check(on(CGRect(x: 5000, y: 200, width: 800, height: 600)) == nil, "one off every screen belongs to none")
    }

    static func placeChecks(_ check: Check) {
        let area = WindowTilesSelfTest.plain, visible = area.visible
        let thirds = WindowTilesPlan.tiles(area, SnapGrid(columns: 3, rows: 2)), last = thirds[5]
        let start = CGRect(x: 200, y: 100, width: 900, height: 700)

        let easy = StandInWindow(start)
        let placed = easy.place(in: last, area)
        check(placed == .placed(tooBig: false) && easy.frame == last, "a window that takes any size fills its tile: \(text(easy.frame))")
        easy.seen = []
        let before = easy.changes
        check(easy.place(in: last, area) == .placed(tooBig: false) && easy.changes == before, "already there, it isn't touched")

        let fixed = StandInWindow(start, fixed: CGSize(width: 300, height: 200))
        check(fixed.place(in: last, area) == .placed(tooBig: false) && fixed.frame == CGRect(origin: last.origin, size: CGSize(width: 300, height: 200)),
              "one of a fixed size goes to the tile's top left: \(text(fixed.frame))")

        let wide = StandInWindow(start, minimum: CGSize(width: 800, height: 600))
        let result = wide.place(in: last, area)
        check(result == .placed(tooBig: true) && wide.frame == CGRect(x: visible.maxX - 800, y: visible.maxY - 600, width: 800, height: 600),
              "one that won't go as small as the bottom right tile stays all on the screen, against its edges: \(text(wide.frame)), and is counted as too big")
        let stops = wide.seen.map(\.origin).reduce(into: [start.origin]) { if $0.last != $1 { $0.append($1) } }
        check(wide.seen.allSatisfy(visible.contains) && stops.count == 2, "and it got there in one move, never past the edge (\(wide.seen.map { text($0) }.joined(separator: " | ")))")
        let first = StandInWindow(start, minimum: CGSize(width: 800, height: 600))
        check(first.place(in: thirds[0], area) == .placed(tooBig: true) && first.frame.origin == thirds[0].origin, "in the first tile it's at the tile's top left: \(text(first.frame))")
        let huge = StandInWindow(start, minimum: CGSize(width: 2400, height: 1300))
        check(huge.place(in: last, area) == .placed(tooBig: true) && huge.frame.origin == visible.origin, "one bigger than the screen has its top left on it: \(text(huge.frame))")
        // Terminal keeps whole character cells.
        let cells = StandInWindow(start, fixed: CGSize(width: 634, height: 485))
        check(cells.place(in: last, area) == .placed(tooBig: false) && cells.frame.origin == last.origin, "one that comes out a few points small is at the tile's top left")

        let stuck = StandInWindow(start)
        stuck.stays = true
        check(stuck.place(in: last, area) == .stuck && stuck.frame == start, "one that won't move is noted as that")
        let silent = StandInWindow(start)
        silent.answers = 0
        check(silent.place(in: last, area) == .silent && silent.changes == 1, "an app that stops answering is asked once, not over and over (\(silent.changes))")
    }

    static func noteChecks(_ check: Check) {
        typealias Outcome = WindowTilesOutcome
        let notes = [Outcome(arranged: 5), Outcome(arranged: 1), Outcome(), Outcome(arranged: 5, tooBig: ["Xcode"]), Outcome(arranged: 6, tooBig: ["Xcode", "Music", "Xcode"]),
                     Outcome(arranged: 4, stuck: ["Preview"]), Outcome(arranged: 4, silent: ["Word"]), Outcome(silent: ["Word"])].map(\.note)
        check(notes == ["Arranged 5 windows", "Arranged 1 window", "No open windows on this screen", "Arranged 5 windows; 1 is too big for its tile (Xcode)",
                        "Arranged 6 windows; 3 are too big for their tiles (Music, Xcode)", "Arranged 4 windows; 1 wouldn't move (Preview)",
                        "Arranged 4 windows; Word didn't answer", "No window could be moved; Word didn't answer"], "the notes: \(notes.joined(separator: " | "))")
        let line = Outcome(arranged: 5, tooBig: ["Xcode"]).logLine(screen: "DELL P2425H", grid: SnapGrid(columns: 3, rows: 2))
        check(line == "window tiles: DELL P2425H, 3 × 2: Arranged 5 windows; 1 is too big for its tile (Xcode)", "the log line, with no window's title: \(line)")
    }
}
