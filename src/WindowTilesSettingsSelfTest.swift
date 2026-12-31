import AppKit
import Carbon.HIToolbox

// The part of --selftest windowtiles about the Tile Windows card: the grid each screen keeps, what a press does from the
// button and from ⌃⌘T with the arranging stood in for, and the rows, off screen. Puts back every setting it changes.
enum WindowTilesSettingsSelfTest {
    typealias Check = WindowTilesSelfTest.Check
    private typealias Facts = WindowTileFacts

    private static let laptop = WindowTileScreen(id: 9001, key: "1:2:3", name: "Built-in Retina Display", area: WindowTilesSelfTest.plain)
    private static let dell = WindowTileScreen(id: 9002, key: "4:5:6", name: "DELL P2425H", area: ScreenArea(frame: CGRect(x: 1920, y: 0, width: 1920, height: 1200),
                                                                                                            visible: CGRect(x: 1920, y: 25, width: 1920, height: 1175)))
    private static let longName = "Living Room Television with a Very Long Name Indeed (2)"

    static func checks(_ check: Check) {
        let defaults = UserDefaults.standard, tiles = WindowTiles.shared, system = tiles.system
        let saved = ["windowTileGrids", "windowTilesKeyEnabled"].map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in saved { defaults.set(value, forKey: key) }
            tiles.system = system
            tiles.applyKey()
        }
        for (key, _) in saved { defaults.removeObject(forKey: key) }

        gridChecks(check)
        let delegate = AppDelegate(lockWarning: LockWarning(timeoutOverride: nil))
        rowChecks(delegate, check)
        pressChecks(delegate, check)
        keyboardChecks(delegate, check)
        draw(delegate, check)
    }

    // MARK: Each screen's grid

    private static func gridChecks(_ check: Check) {
        check(Settings.windowTileGrid(laptop.key) == .standard && Settings.windowTilesKeyEnabled, "a screen never set starts at 2 × 2, and ⌃⌘T starts on")
        Settings.setWindowTileGrid(SnapGrid(columns: 3, rows: 1), for: laptop.key)
        Settings.setWindowTileGrid(SnapGrid(columns: 6, rows: 4), for: dell.key)
        check(Settings.windowTileGrid(laptop.key) == SnapGrid(columns: 3, rows: 1) && Settings.windowTileGrid(dell.key) == SnapGrid(columns: 6, rows: 4)
              && Settings.windowTileGrid("7:8:9") == .standard, "each screen keeps its own")
        let stored = UserDefaults.standard.dictionary(forKey: "windowTileGrids")
        for junk in [[0, 2], [7, 2], [3, 5], [3, 0], [3], [3, 2, 1]] {
            UserDefaults.standard.set([laptop.key: junk], forKey: "windowTileGrids")
            if Settings.windowTileGrid(laptop.key) != .standard { check(false, "\(junk) stored reads as 2 × 2") }
        }
        UserDefaults.standard.set("junk", forKey: "windowTileGrids")
        check(Settings.windowTileGrid(laptop.key) == .standard, "a grid that can't be, or junk, reads as 2 × 2")
        UserDefaults.standard.set(stored, forKey: "windowTileGrids")

        // Unplugged and back, with another number from macOS as a reconnected screen can get.
        let tiles = WindowTiles.shared, delegate = AppDelegate(lockWarning: LockWarning(timeoutOverride: nil))
        func shown(_ screens: [WindowTileScreen]) -> [String] {
            tiles.system.screens = { screens }
            return delegate.readWindowTiles().screens.map { "\($0.name) \($0.grid.columns) × \($0.grid.rows)" }
        }
        let back = WindowTileScreen(id: 9017, key: dell.key, name: dell.name, area: dell.area)
        let steps = [shown([laptop, dell]), shown([laptop]), shown([back, laptop])]
        check(steps == [["Built-in Retina Display 3 × 1", "DELL P2425H 6 × 4"], ["Built-in Retina Display 3 × 1"], ["DELL P2425H 6 × 4", "Built-in Retina Display 3 × 1"]],
              "a screen unplugged and plugged back in has its grid again: \(steps.map { $0.joined(separator: ", ") }.joined(separator: " | "))")
    }

    // MARK: The rows

    private static func facts(_ screens: [Facts.Screen], accessibility: Bool = true) -> SettingsFacts {
        var facts = SettingsFacts()
        facts.tiles = Facts(screens: screens)
        facts.permissions = PermissionCheck(accessibility: accessibility, screenRecording: true, finder: .on, finderUsed: true)
        return facts
    }

    private static let shown = [Facts.Screen(id: laptop.id, key: laptop.key, name: laptop.name, grid: SnapGrid(columns: 3, rows: 1)),
                                Facts.Screen(id: dell.id, key: dell.key, name: dell.name, grid: SnapGrid(columns: 6, rows: 4), note: "Arranged 5 windows"),
                                Facts.Screen(id: 9003, key: "7:8:9", name: longName, note: "Arranged 6 windows; 2 are too big for their tiles (Music, System Settings)")]

    private static func rows(_ delegate: AppDelegate, _ facts: SettingsFacts) -> [SettingsRow] {
        let sections = delegate.windowTileSections(facts)
        return sections.count == 1 && sections[0].title == "Tile Windows" ? sections[0].rows : []
    }

    private static func views(_ rows: [SettingsRow]) -> [WindowTileRow] {
        rows.compactMap { if case .custom(let view) = $0.control { view as? WindowTileRow } else { nil } }
    }

    private static func rowChecks(_ delegate: AppDelegate, _ check: Check) {
        let rows = rows(delegate, facts(shown)), views = views(rows)
        check(rows.map(\.title) == [laptop.name, dell.name, longName, WindowTiles.keyTitle] && views.count == 3, "one card: a row per screen, then the ⌃⌘T switch")
        guard views.count == 3 else { return }
        check(views.allSatisfy { $0.columns.itemTitles == ["1 column", "2 columns", "3 columns", "4 columns", "5 columns", "6 columns"]
                  && $0.rows.itemTitles == ["1 row", "2 rows", "3 rows", "4 rows"] }, "Columns goes from 1 to 6 and Rows from 1 to 4")
        check(views.map { "\($0.columns.titleOfSelectedItem ?? "") \($0.rows.titleOfSelectedItem ?? "")" } == ["3 columns 1 row", "6 columns 4 rows", "2 columns 2 rows"],
              "each row shows its screen's grid")
        check(views[1].columns.accessibilityLabel() == "Columns for DELL P2425H" && views[1].rows.accessibilityLabel() == "Rows for DELL P2425H"
              && views[1].tile.accessibilityLabel() == "Tile windows on DELL P2425H", "VoiceOver hears which screen each control is for")
        check(views.map(\.note.stringValue) == ["", "Arranged 5 windows", shown[2].note!], "what the last press did is under the name")
        let off = self.views(self.rows(delegate, facts(shown, accessibility: false)))
        check(off.allSatisfy { $0.note.stringValue == WindowTiles.needsAccessibility }, "without Accessibility each says so instead: \(off.first?.note.stringValue ?? "")")
        check(self.rows(delegate, facts([])).map(\.title) == [WindowTiles.keyTitle], "with every screen asleep only the switch is left")

        let page = delegate.settingsPages(facts(shown)).first { $0.id == "windows" }
        let titles = page?.sections.compactMap(\.title) ?? []
        check(titles.prefix(2) == ["Window Snapping", "Tile Windows"], "it's on the Windows page, right after Window Snapping")
        check(["tile", "columns", "p2425h"].allSatisfy { page?.filtered($0)?.rows.contains { $0.title == dell.name } == true }, "searching for tile, columns or the screen finds its row")

        // In the page, at the width the panel gives it.
        let (detail, window) = shownPage(delegate, facts(shown))
        let placed = detail.visibleRows.filter { $0.customView is WindowTileRow }
        let misfits = placed.filter { row in
            let view = row.customView as! WindowTileRow, controls = [view.name, view.columns, view.rows, view.tile] as [NSView]
            let fits = zip(controls, controls.dropFirst()).allSatisfy { $0.frame.maxX < $1.frame.minX } && view.tile.frame.maxX <= view.bounds.width - SettingsRowView.padding + 0.5
            let upright = view.name.frame.minY >= 6 && max(view.name.frame.maxY, view.note.stringValue.isEmpty ? 0 : view.note.frame.maxY) <= view.bounds.height - 6
            return !fits || !upright || view.frame.size != row.frame.size
        }
        check(placed.count == 3 && misfits.isEmpty, "in the panel, name, Columns, Rows and Tile sit side by side inside the row, notes and all: "
              + placed.map { "\(Int($0.frame.width))×\(Int($0.frame.height))" }.joined(separator: ", "))
        if let long = placed.last?.customView as? WindowTileRow {
            check(long.name.intrinsicContentSize.width > long.name.frame.width && long.name.toolTip == longName && long.name.lineBreakMode == .byTruncatingMiddle,
                  "a long name is cut in the middle, with the whole one on hover")
        }
        check(placed.map(\.frame.height).max()! > SettingsRowView.minimumHeight && placed.first?.frame.height == SettingsRowView.minimumHeight, "a row grows only for its note")
        _ = window
    }

    private static func shownPage(_ delegate: AppDelegate, _ facts: SettingsFacts, _ appearance: NSAppearance.Name = .aqua) -> (SettingsDetailView, NSWindow) {
        let size = NSSize(width: SettingsPanel.size.width - SettingsPanel.sidebarWidth, height: SettingsPanel.size.height)
        let detail = SettingsDetailView(frame: NSRect(origin: .zero, size: size), perform: { _, _, _, _ in })
        let window = NSWindow(contentRect: detail.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = detail
        show(delegate, facts, in: detail)
        return (detail, window)
    }

    private static func show(_ delegate: AppDelegate, _ facts: SettingsFacts, in detail: SettingsDetailView) {
        var page = delegate.settingsPages(facts).first { $0.id == "windows" }!
        page.sections = Array(page.sections.prefix(2))
        detail.show(page, query: "", crossfade: false, resetScroll: false)
        detail.layoutSubtreeIfNeeded()
    }

    // MARK: Presses

    private static func pressChecks(_ delegate: AppDelegate, _ check: Check) {
        let tiles = WindowTiles.shared
        var trusted = true, asked = 0, pointer = CGPoint(x: 2500, y: 600)
        nonisolated(unsafe) var arranged: [(screen: Int, screens: Int, grid: SnapGrid)] = []
        let going = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var waits = false
        var reports: [String] = []
        tiles.system = WindowTiles.System(isTrusted: { trusted }, askForAccess: { asked += 1 }, screens: { [laptop, dell] }, pointer: { pointer }, apps: { [] },
                                          arrange: { index, areas, grid, _ in
                                              if waits { going.wait() }
                                              DispatchQueue.main.sync { arranged.append((index, areas.count, grid)) }
                                              return WindowTilesOutcome(arranged: 3)
                                          }, report: { reports.append($0) })
        func settle(_ count: Int) {
            let until = Date(timeIntervalSinceNow: 3)
            while reports.count < count, Date() < until { WindowTilesKeySelfTest.pump(0.01) }
            WindowTilesKeySelfTest.pump(0.03)
        }
        func fresh() -> [WindowTileRow] { views(rows(delegate, { var facts = facts([]); facts.tiles = delegate.readWindowTiles(); return facts }())) }

        // A choice in either popup, as the popup's own menu sends it.
        var now = fresh()
        guard now.count == 2 else { return check(false, "a row for each of the two made-up screens") }
        now[1].columns.menu?.performActionForItem(at: 3)
        now[1].rows.menu?.performActionForItem(at: 1)
        now = fresh()
        check(Settings.windowTileGrid(dell.key) == SnapGrid(columns: 4, rows: 2) && Settings.windowTileGrid(laptop.key) == SnapGrid(columns: 3, rows: 1)
              && now[1].columns.titleOfSelectedItem == "4 columns" && now[1].rows.titleOfSelectedItem == "2 rows",
              "choosing 4 columns and 2 rows for one screen is kept for that one only")

        now[0].tile.performClick(nil)
        settle(1)
        check(arranged.count == 1 && arranged[0].screen == 0 && arranged[0].screens == 2 && arranged[0].grid == SnapGrid(columns: 3, rows: 1),
              "Tile arranges its own screen into its own grid (\(arranged.map { "screen \($0.screen + 1), \($0.grid.columns) × \($0.grid.rows)" }.joined(separator: ", ")))")
        check(reports == ["window tiles: Built-in Retina Display, 3 × 1: Arranged 3 windows"], "with one log line: \(reports.joined(separator: " | "))")
        check(fresh().map(\.note.stringValue) == ["Arranged 3 windows", ""], "and that row's note says what it did")

        // ⌃⌘T: the screen under the pointer.
        delegate.toggleWindowTilesKey()
        check(!Settings.windowTilesKeyEnabled && !tiles.keys.isActive && !tiles.wantsAccess, "the switch turns ⌃⌘T off")
        delegate.toggleWindowTilesKey()
        check(Settings.windowTilesKeyEnabled && tiles.keys.isActive && tiles.wantsAccess, "and on again, when it needs Accessibility")
        let switchRow = rows(delegate, facts([])).last
        if case .toggle(let on)? = switchRow?.control {
            check(on && switchRow?.target === delegate && switchRow?.action == #selector(AppDelegate.toggleWindowTilesKey) && switchRow?.closesPanel == false
                  && rows(delegate, facts([], accessibility: false)).last?.closesPanel == true, "its row reaches it, and closes the panel only when macOS will ask for Accessibility")
        } else {
            check(false, "its row is a switch")
        }
        let frontmost = tiles.keys.frontmost
        tiles.keys.frontmost = { "com.apple.TextEdit" }
        func press() { _ = WindowTilesKeySelfTest.event(tiles.keys, true, Modifiers.control | Modifiers.command); _ = WindowTilesKeySelfTest.event(tiles.keys, false, 0) }
        press()
        settle(2)
        check(arranged.last.map { $0.screen == 1 && $0.grid == SnapGrid(columns: 4, rows: 2) } == true, "⌃⌘T with the pointer on the second screen arranges that one, into its grid")
        pointer = CGPoint(x: 300, y: 600)
        press()
        settle(3)
        check(arranged.count == 3 && arranged[2].screen == 0, "with the pointer on the first, the first")
        tiles.keys.frontmost = frontmost

        // While a slow app holds one screen up.
        waits = true
        now = fresh()
        now[0].tile.performClick(nil)
        now[0].tile.performClick(nil)
        now[1].tile.performClick(nil)
        waits = false
        going.signal(); going.signal(); going.signal()
        settle(5)
        check(arranged.count == 5 && Set(arranged.suffix(2).map(\.screen)) == [0, 1], "a second press on a screen still being arranged does nothing, one on another screen does (\(arranged.count - 3) more)")

        // The switch asks too, where this self-test isn't trusted itself.
        asked = 0
        trusted = false
        now[0].tile.performClick(nil)
        WindowTilesKeySelfTest.pump(0.1)
        check(asked == 1 && arranged.count == 5, "without Accessibility a press asks macOS for it and arranges nothing")
    }

    // MARK: The keyboard

    // Full Keyboard Access decides whether Tab stops at buttons, so this looks at the order and at who can take the keyboard.
    private static func keyboardChecks(_ delegate: AppDelegate, _ check: Check) {
        let (detail, window) = shownPage(delegate, facts(shown))
        let first = detail.visibleRows.compactMap { $0.customView as? WindowTileRow }
        window.recalculateKeyViewLoop()
        var order: [NSView] = []
        var next = first[0].columns as NSView?
        while let view = next, order.count < 200, !order.contains(view) { order.append(view); next = view.nextKeyView }
        let stops = order.filter { view in first.contains { [$0.columns, $0.rows, $0.tile].contains(view) } }
        check(stops == first.flatMap { [$0.columns, $0.rows, $0.tile] }, "Tab goes Columns, Rows, Tile, one row after another (\(stops.count) stops)")
        check(first.allSatisfy { [$0.columns, $0.rows, $0.tile].allSatisfy { $0.acceptsFirstResponder && $0.isEnabled } }, "each can take the keyboard")

        // Tile pressed with the space bar: the note is new, so the page is built again around the same row.
        window.makeFirstResponder(first[0].tile)
        let old = detail.visibleRows.first { $0.customView === first[0] }
        var after = shown
        after[0].note = "Arranged 3 windows"
        show(delegate, facts(after), in: detail)
        check(detail.visibleRows.contains { $0.customView === first[0] } && !detail.visibleRows.contains { $0 === old } && first[0].note.stringValue == "Arranged 3 windows"
              && window.firstResponder === first[0].tile, "after a press the button still has the keyboard, with the note shown")
        after[0].grid = SnapGrid(columns: 5, rows: 1)
        window.makeFirstResponder(first[0].columns)
        show(delegate, facts(after), in: detail)
        check(window.firstResponder === first[0].columns && first[0].columns.titleOfSelectedItem == "5 columns", "and so does a popup after a choice")
        window.makeFirstResponder(nil)
        show(delegate, facts(shown), in: detail)
        check(window.firstResponder === window, "a row that didn't have it doesn't take it")
    }

    // MARK: Pictures

    private static func draw(_ delegate: AppDelegate, _ check: Check) {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "windowtiles"), index + 1 < args.count else { return }
        let folder = URL(fileURLWithPath: args[index + 1])
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let (detail, window) = shownPage(delegate, facts(shown), appearance)
            let file = folder.appendingPathComponent("tile-windows-\(name).png")
            let rep = detail.bitmapImageRepForCachingDisplay(in: detail.bounds)
            rep.map { detail.cacheDisplay(in: detail.bounds, to: $0) }
            check((try? rep?.representation(using: .png, properties: [:])?.write(to: file)) != nil, "drew \(file.path)")
            _ = window
        }
    }
}
