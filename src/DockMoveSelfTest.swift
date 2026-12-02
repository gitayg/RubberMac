import AppKit

// --selftest dockmove: moving apps between desktops from the Dock, on made-up inputs, with no real input posted and
// nothing moved: which icons it's offered for, the menu, which right-clicks are taken, how a press on an icon is told
// apart (click, hold, sideways, up) at the edges, the drag kept with a drop target and handed on without one, AppMover's
// moves and refusals on a made-up window server, and the switch. What would go to the log is told to the test instead.
extension DockMover {
    static func selfTestReport() -> String {
        var lines: [String] = []
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }
        func pump(_ seconds: TimeInterval) {
            let until = Date(timeIntervalSinceNow: seconds)
            repeat { RunLoop.main.run(until: min(until, Date(timeIntervalSinceNow: 0.005))) } while Date() < until
        }
        typealias Model = DockMoveModel

        // The made-up window server: a display with two desktops (the second renamed Personal) and a full-screen app.
        func desktop(_ id: UInt64) -> [String: Any] { ["ManagedSpaceID": id, "id64": id, "type": 0, "uuid": "UUID-\(id)"] }
        func fullScreen(_ id: UInt64) -> [String: Any] { ["ManagedSpaceID": id, "id64": id, "type": 4, "uuid": "FS-\(id)"] }
        let row: [[String: Any]] = [desktop(4), fullScreen(9), desktop(5)]
        let displays: [[String: Any]] = [["Display Identifier": "AAAA", "Spaces": row, "Current Space": desktop(4)]]
        let store = DesktopNameStore.inMemory(["desktop:UUID-5": "Personal"])
        let name: (UInt64, [[String: Any]]) -> String = { AppMover.name(of: $0, among: $1, store: store) }
        let url = URL(fileURLWithPath: "/Applications/Notes.app")
        let notes = Model.App(pid: 501, name: "Notes", bundleID: "com.apple.Notes", isHidden: false)
        func window(_ id: CGWindowID, _ spaces: [UInt64], shown: Bool = true, pid: pid_t = 501) -> Model.Window {
            Model.Window(id: id, pid: pid, spaces: spaces, isOrderedIn: shown)
        }
        func offer(enabled: Bool = true, url: URL? = url, apps: [Model.App] = [notes], spaces: [[String: Any]]? = row,
                   windows: [Model.Window]?) -> Result<Model.Offer, Model.Pass> {
            Model.offer(enabled: enabled, url: url, apps: apps, me: 999, spaces: spaces, fullScreen: [9], windows: windows, name: name)
        }
        func pass(_ result: Result<Model.Offer, Model.Pass>) -> Model.Pass? {
            if case .failure(let why) = result { return why }
            return nil
        }
        let onFour = [window(11, [4]), window(12, [4])]

        // Which icons it's offered for
        let offered = try? offer(windows: onFour).get()
        check(offered?.desktops == [Model.Desktop(space: 4, name: "Desktop 1"), Model.Desktop(space: 5, name: "Personal")]
              && offered?.windows.map(\.id) == [11, 12] && offered?.name == "Notes",
              "an app with windows on Desktop 1: offered, with its display's two desktops by name, the full-screen Space left out (\(offered.map { "\($0.desktops.map(\.name))" } ?? "none"))")
        check(pass(offer(enabled: false, windows: onFour)) == .off, "switched off: passed")
        check(pass(offer(url: nil, apps: [], windows: onFour)) == .notRunningApp,
              "not a running app's icon (a folder, the Trash, a kept app that isn't running): passed")
        check(pass(offer(apps: [], windows: onFour)) == .unknownApp, "an icon whose app isn't in the list of running apps: passed")
        check(pass(offer(apps: [Model.App(pid: 999, name: "RubberMAC", bundleID: "app.rubbermac.RubberMAC", isHidden: false)], windows: onFour)) == .itself,
              "RubberMAC itself: passed")
        check(pass(offer(apps: [Model.App(pid: 300, name: "Finder", bundleID: "com.apple.finder", isHidden: false)], windows: onFour)) == .finder
              && pass(offer(apps: [Model.App(pid: 301, name: "Dock", bundleID: "com.apple.dock", isHidden: false)], windows: onFour)) == .dock,
              "Finder (its desktop is its own window) and the Dock: passed")
        check(pass(offer(spaces: nil, windows: onFour)) == .unreadable && pass(offer(windows: nil)) == .unreadable,
              "the desktops or the windows can't be read: passed")
        check(pass(offer(spaces: [desktop(4), fullScreen(9)], windows: onFour)) == .oneDesktop,
              "one desktop (and a full-screen app) on the display: passed")
        check(pass(offer(windows: [])) == .noWindows, "no windows: passed")
        check(pass(offer(windows: [window(11, [4], shown: false)])) == .noWindows, "only a minimized or closed window: passed")
        let hiddenNotes = Model.App(pid: 501, name: "Notes", bundleID: "com.apple.Notes", isHidden: true)
        check((try? offer(apps: [hiddenNotes], windows: [window(11, [4], shown: false)]).get())?.windows.count == 1,
              "a hidden app's windows count, though they aren't shown")
        check(pass(offer(windows: [window(13, [9])])) == .fullScreen, "an app whose windows are all in full screen: passed")
        check(pass(offer(windows: [window(11, [4]), window(13, [9])])) == .fullScreen,
              "one with a window in full screen and one on a desktop: passed too (what the move does to a full-screen window isn't known)")
        check(pass(offer(windows: [window(11, [4, 5])])) == .everyDesktop, "a window on every desktop: passed")
        check(pass(offer(windows: [window(11, [4]), window(14, [20])])) == .otherDisplay, "a window on another display's desktop: passed")

        // The menu
        func titles(_ items: [Model.MenuItem]) -> [String] {
            items.map { item in
                switch item {
                case .move(_, let title, let checked, let enabled): return "\(checked ? "✓ " : "")\(title)\(enabled ? "" : " (off)")"
                case .separator: return "—"
                case .quit(let title), .dockMenu(let title): return title
                }
            }
        }
        let one = offered.map(Model.menu) ?? []
        check(titles(one) == ["✓ Move to Desktop 1 (off)", "Move to Personal", "—", "Quit Notes", "Dock Menu…"],
              "on one desktop: that desktop checked and not to be chosen, the other to choose, then Quit and the Dock's menu (\(titles(one)))")
        let several = (try? offer(windows: [window(11, [4]), window(12, [5])]).get()).map(Model.menu) ?? []
        check(titles(several) == ["Move to Desktop 1", "Move to Personal", "—", "Quit Notes", "Dock Menu…"],
              "on several desktops: none checked, either chosen takes them all there (\(titles(several)))")
        check((try? offer(windows: [window(13, [9])]).get()) == nil, "all in full screen: no menu of its own (the Dock's opens)")
        let menuView = DockMoveMenu()
        if let offered {
            let built = menuView.build(one, offer: offered)
            let rows = built.items
            check(!built.autoenablesItems && rows.map(\.title) == ["Move to Desktop 1", "Move to Personal", "", "Quit Notes", "Dock Menu…"]
                  && rows[2].isSeparatorItem && rows[0].state == .on && !rows[0].isEnabled && rows[1].state == .off && rows[1].isEnabled
                  && rows.filter { !$0.isSeparatorItem }.allSatisfy { $0.target === menuView && $0.action.map { menuView.responds(to: $0) } == true }
                  && rows[4].action == #selector(DockMoveMenu.dockMenu(_:)),
                  "the menu as shown: the check mark and the disabled row as worked out, each row's action RubberMAC's")
            var moved: [UInt64] = [], quit: [String] = []
            menuView.onMove = { moved.append($1) }
            menuView.onQuit = { quit.append($0.name) }
            menuView.move(rows[1])
            menuView.quit(rows[3])
            check(moved == [5] && quit == ["Notes"], "choosing Move to Personal moves to its Space; Quit quits the app (\(moved), \(quit))")
        }

        // Which right-clicks are taken
        check(Model.opensMenu(.rightMouseDown, flags: 0) && Model.opensMenu(.rightMouseDown, flags: Modifiers.control)
              && Model.opensMenu(.leftMouseDown, flags: Modifiers.control),
              "a right-click, a ⌃-right-click and a ⌃-click open it")
        check(!Model.opensMenu(.rightMouseDown, flags: Modifiers.option) && !Model.opensMenu(.rightMouseDown, flags: Modifiers.command)
              && !Model.opensMenu(.rightMouseDown, flags: Modifiers.shift) && !Model.opensMenu(.leftMouseDown, flags: 0)
              && !Model.opensMenu(.leftMouseDown, flags: Modifiers.control | Modifiers.option),
              "⌥-, ⌘- and ⇧-right-clicks (⌥ is the Dock's Force Quit), a plain click and ⌃⌥-click don't")
        let icon = CGRect(x: 100, y: 1030, width: 50, height: 50)
        let on = CGPoint(x: 125, y: 1050), off = CGPoint(x: 600, y: 400)
        func mouse(_ type: CGEventType, _ point: CGPoint, _ flags: CGEventFlags = [], button: CGMouseButton = .left) -> CGEvent {
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)!
            event.flags = flags
            return event
        }
        let clicks = DockMoveClicks()
        clicks.isEnabled = true
        clicks.offerAt = { icon.contains($0) ? offered : nil }
        var menus: [CGPoint] = []
        clicks.onMenu = { menus.append($1) }
        var menuOpen = false
        clicks.isMenuOpen = { menuOpen }
        func rightClick(_ point: CGPoint, _ flags: CGEventFlags = []) -> [CGEvent?] {
            [clicks.handle(.rightMouseDown, mouse(.rightMouseDown, point, flags, button: .right)),
             clicks.handle(.rightMouseDragged, mouse(.rightMouseDragged, CGPoint(x: point.x + 1, y: point.y), flags, button: .right)),
             clicks.handle(.rightMouseUp, mouse(.rightMouseUp, point, flags, button: .right))]
        }
        let taken = rightClick(on)
        pump(0.02)
        check(taken.allSatisfy { $0 == nil } && menus == [on], "a right-click on the icon: press, drag and release all swallowed, the menu opened once at it")
        let elsewhere = rightClick(off)
        let alt = rightClick(on, .maskAlternate)
        pump(0.02)
        check(elsewhere.allSatisfy { $0 != nil } && alt.allSatisfy { $0 != nil } && menus.count == 1,
              "a right-click elsewhere, and a ⌥-right-click on the icon, go on untouched")
        let control = [clicks.handle(.leftMouseDown, mouse(.leftMouseDown, on, .maskControl)),
                       clicks.handle(.leftMouseDragged, mouse(.leftMouseDragged, on, .maskControl)),
                       clicks.handle(.leftMouseUp, mouse(.leftMouseUp, on))]
        pump(0.02)
        check(control.allSatisfy { $0 == nil } && menus.count == 2, "a ⌃-click on the icon: taken, its release too though ⌃ was let go first")
        let plain = clicks.handle(.leftMouseDown, mouse(.leftMouseDown, on))
        let plainUp = clicks.handle(.leftMouseUp, mouse(.leftMouseUp, on))
        check(plain != nil && plainUp != nil, "a plain click isn't this handler's")
        menuOpen = true
        let whileOpen = rightClick(on)
        menuOpen = false
        clicks.isEnabled = false
        let switchedOff = rightClick(on)
        clicks.isEnabled = true
        let replayed = mouse(.rightMouseDown, on, button: .right)
        replayed.setIntegerValueField(.eventSourceUserData, value: DockIconDrag.marker)
        let marked = clicks.handle(.rightMouseDown, replayed)
        pump(0.02)
        check(whileOpen.allSatisfy { $0 != nil } && switchedOff.allSatisfy { $0 != nil } && marked != nil && menus.count == 2,
              "with its menu already open, switched off, or handed on by RubberMAC itself: untouched")

        // Telling a press apart
        check(Model.drag(from: on, to: CGPoint(x: on.x, y: on.y - 5.9)) == .undecided && Model.drag(from: on, to: CGPoint(x: on.x + 4, y: on.y + 4)) == .undecided,
              "under 6 points from where it was pressed: not yet a drag")
        check(Model.drag(from: on, to: CGPoint(x: on.x, y: on.y - 6)) == .up && Model.drag(from: on, to: CGPoint(x: on.x + 4, y: on.y - 4.5)) == .up,
              "6 points up, or more up than sideways: up")
        check(Model.drag(from: on, to: CGPoint(x: on.x + 6, y: on.y)) == .sideways && Model.drag(from: on, to: CGPoint(x: on.x - 4.5, y: on.y - 4.5)) == .sideways
              && Model.drag(from: on, to: CGPoint(x: on.x, y: on.y + 6)) == .sideways,
              "sideways, exactly as much up as sideways, or down: sideways, the Dock's")

        let drag = DockIconDrag()
        drag.isEnabled = true
        drag.offerAt = { icon.contains($0) ? offered : nil }
        var posted: [CGEvent] = []
        drag.post = { posted.append($0) }
        var takes = true
        drag.startDrop = { takes }
        var began: [CGPoint] = [], movedTo: [CGPoint] = [], ended: [CGPoint?] = []
        drag.onBegin = { began.append($1) }
        drag.onMove = { movedTo.append($0) }
        drag.onEnd = { ended.append($1) }
        func replay() -> [String] { posted.map { "\($0.type == .leftMouseDown ? "down" : $0.type == .leftMouseUp ? "up" : "drag")@\(Int($0.location.x)),\(Int($0.location.y))" } }
        func press(_ moves: [CGPoint], release: CGPoint?, wait: TimeInterval = 0) -> [CGEvent?] {
            posted = []
            var results = [drag.handle(.leftMouseDown, mouse(.leftMouseDown, on))]
            if wait > 0 { pump(wait) }
            results += moves.map { drag.handle(.leftMouseDragged, mouse(.leftMouseDragged, $0)) }
            if let release { results.append(drag.handle(.leftMouseUp, mouse(.leftMouseUp, release))) }
            pump(0.02)
            return results
        }
        let clicked = press([CGPoint(x: on.x + 2, y: on.y - 2)], release: CGPoint(x: on.x + 2, y: on.y - 2))
        check(clicked.allSatisfy { $0 == nil } && replay() == ["down@125,1050", "up@127,1048"] && drag.handled.last == .click,
              "a click (a 2-point wobble included): held back, then the Dock gets the press where it was and the release (\(replay()))")
        check(posted.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == DockIconDrag.marker && drag.handle($0.type, $0) != nil }
              && posted.allSatisfy { clicks.handle($0.type, $0) != nil },
              "what it hands on is marked, and goes back through both handlers untouched")
        // Behind it on the tap, the Dock window menu's handler holds presses back too and hands them on marked as its own;
        // those must go through this one untouched, or the two hand each other the same click forever.
        let other = mouse(.leftMouseDown, on)
        other.setIntegerValueField(.eventSourceUserData, value: 0x5354_4443_4C4B)
        let otherUp = mouse(.leftMouseUp, on)
        otherUp.setIntegerValueField(.eventSourceUserData, value: 0x5354_4443_4C4B)
        let otherRight = mouse(.rightMouseDown, on, button: .right)
        otherRight.setIntegerValueField(.eventSourceUserData, value: 0x5354_4443_4C4B)
        check(drag.handle(.leftMouseDown, other) != nil && drag.handle(.leftMouseUp, otherUp) != nil && clicks.handle(.rightMouseDown, otherRight) != nil,
              "a press another handler marked goes through both untouched")
        let picker = DockClicks()
        picker.isEnabled = true
        picker.itemAt = { icon.contains($0) ? DockItems.Item(url: url, frame: icon) : nil }
        var chain: [CGEvent] = []
        posted = []
        drag.post = { chain.append($0) }
        picker.post = { chain.append($0) }
        // As the picker does for an app with one window: the click handed on to the Dock where it was let go.
        picker.onRelease = { [picker] _, point in picker.handOn(at: point) }
        var toDock: [String] = []
        func through(_ event: CGEvent) {
            guard let passed = drag.handle(event.type, event), let last = picker.handle(passed.type, passed) else { return }
            toDock.append(last.type == .leftMouseDown ? "down" : last.type == .leftMouseUp ? "up" : "other")
        }
        through(mouse(.leftMouseDown, on))
        through(mouse(.leftMouseUp, on))
        // Round after round of what was handed on fed back through, till three rounds in a row hand nothing on.
        var rounds = 0, quiet = 0
        repeat {
            pump(0.02)
            let batch = chain
            chain = []
            batch.forEach(through)
            rounds += 1
            quiet = batch.isEmpty ? quiet + 1 : 0
        } while quiet < 3 && rounds < 30
        check(toDock == ["down", "up"] && quiet == 3 && rounds < 30,
              "with the Dock window menu's handler after it: a click reaches the Dock once, one press and one release, and nothing goes round again (\(toDock.count) events, \(rounds) rounds)")
        drag.post = { posted.append($0) }
        posted = []
        let held = drag.handle(.leftMouseDown, mouse(.leftMouseDown, on))
        pump(0.15)
        let early = posted.count
        pump(0.2)
        let afterHold = [drag.handle(.leftMouseDragged, mouse(.leftMouseDragged, CGPoint(x: on.x, y: on.y - 30))),
                         drag.handle(.leftMouseUp, mouse(.leftMouseUp, CGPoint(x: on.x, y: on.y - 30)))]
        check(held == nil && early == 0 && replay() == ["down@125,1050"] && afterHold.allSatisfy { $0 != nil } && drag.handled.last == .hold,
              "held still: nothing for 0.15 s, the press handed on by 0.35 s, and everything after it the Dock's, even a move up (\(replay()))")
        let sideways = press([CGPoint(x: on.x + 3, y: on.y), CGPoint(x: on.x + 7, y: on.y - 1), CGPoint(x: on.x + 20, y: on.y)], release: CGPoint(x: on.x + 20, y: on.y))
        check(sideways[0] == nil && sideways[1] == nil && sideways[2] == nil && sideways[3] != nil && sideways[4] != nil
              && replay() == ["down@125,1050", "drag@132,1049"] && drag.handled.last == .sideways,
              "moved sideways: the press and that move handed on, the rest the Dock's, so it can reorder (\(replay()))")
        let down = press([CGPoint(x: on.x, y: on.y + 8)], release: CGPoint(x: on.x, y: on.y + 8))
        check(down[1] == nil && down[2] != nil && replay() == ["down@125,1050", "drag@125,1058"] && drag.handled.last == .sideways,
              "moved down: the Dock's too")
        let upPath = [CGPoint(x: on.x, y: on.y - 5.9), CGPoint(x: on.x, y: on.y - 6), CGPoint(x: on.x - 30, y: on.y - 80), CGPoint(x: on.x - 30, y: on.y - 90)]
        let upResult = press(upPath, release: CGPoint(x: on.x - 30, y: on.y - 90))
        check(upResult.allSatisfy { $0 == nil } && posted.isEmpty && drag.handled.last == .up && began == [upPath[1]]
              && movedTo == [upPath[2], upPath[3]] && ended == [upPath[3]],
              "moved up, 5.9 points then 6: kept whole, the Dock sees none of it; begun at 6, each move after followed, ended where let go (\(movedTo.count) moves)")
        takes = false
        let refused = press([CGPoint(x: on.x, y: on.y - 10), CGPoint(x: on.x, y: on.y - 40)], release: CGPoint(x: on.x, y: on.y - 40))
        check(refused[1] == nil && refused[2] != nil && refused[3] != nil && replay() == ["down@125,1050", "drag@125,1040"] && drag.handled.last == .refused
              && began.count == 1,
              "moved up with no drop target to take it: handed on as a sideways drag would be, the Dock's")
        takes = true
        let modified = drag.handle(.leftMouseDown, mouse(.leftMouseDown, on, .maskCommand))
        let modifiedUp = drag.handle(.leftMouseUp, mouse(.leftMouseUp, on, .maskCommand))
        let notOffered = drag.handle(.leftMouseDown, mouse(.leftMouseDown, off))
        let notOfferedUp = drag.handle(.leftMouseUp, mouse(.leftMouseUp, off))
        var busy = true
        drag.isBusy = { busy }
        let whileBusy = drag.handle(.leftMouseDown, mouse(.leftMouseDown, on))
        let whileBusyUp = drag.handle(.leftMouseUp, mouse(.leftMouseUp, on))
        busy = false
        check(modified != nil && modifiedUp != nil && notOffered != nil && notOfferedUp != nil && whileBusy != nil && whileBusyUp != nil,
              "a ⌘-press, a press on an icon it can't move, and any press while its menu is open: untouched")
        _ = drag.handle(.leftMouseDown, mouse(.leftMouseDown, on))
        _ = drag.handle(.leftMouseDragged, mouse(.leftMouseDragged, CGPoint(x: on.x, y: on.y - 20)))
        drag.tapWasDisabled()
        pump(0.02)
        let after = drag.handle(.leftMouseDragged, mouse(.leftMouseDragged, CGPoint(x: on.x, y: on.y - 30)))
        check(ended.count == 2 && ended.last! == nil && after != nil, "the tap cut off mid-drag: the drag ends with no drop, and the next moves go on")

        // Asking the main thread whether the bar comes up
        let target = FakeDropTarget()
        // Far off every screen, so the icon's picture this shows is never seen.
        target.chips = [(CGRect(x: -5940, y: -4060, width: 60, height: 30), 4), (CGRect(x: -5870, y: -4060, width: 60, height: 30), 5)]
        func askedOffMain(_ answer: @escaping () -> Bool) -> (Bool, Int) {
            var result: Bool?
            let begin = Date()
            DispatchQueue.global().async {
                let ok = DockIconDrag.askMain(timeout: DockIconDrag.answerTime, answer)
                DispatchQueue.main.async { result = ok }
            }
            while result == nil && -begin.timeIntervalSinceNow < 2 { pump(0.005) }
            return (result ?? false, Int(-begin.timeIntervalSinceNow * 1000))
        }
        DesktopDrop.target = nil
        let none = askedOffMain { DesktopDrop.target?.beginDrop() == true }
        DesktopDrop.target = target
        target.takes = false
        let no = askedOffMain { DesktopDrop.target?.beginDrop() == true }
        target.takes = true
        let yes = askedOffMain { DesktopDrop.target?.beginDrop() == true }
        check(!none.0 && !no.0 && yes.0 && target.calls == ["begin", "begin"],
              "from the tap's thread: no target, one that won't come up, one that does (answered in \(none.1), \(no.1), \(yes.1) ms)")
        target.calls = []
        let begin = Date()
        let blocked = DockIconDrag.askMain(timeout: DockIconDrag.answerTime) { DesktopDrop.target?.beginDrop() == true }
        let waited = Int(-begin.timeIntervalSinceNow * 1000)
        pump(0.05)
        check(!blocked && waited >= 140 && waited < 400 && target.calls.isEmpty,
              "the main thread too busy to answer: given up after \(waited) ms, and the bar then never brought up")

        // The drag kept: the icon follows, the chip under it is marked, a drop moves
        let session = DockDropSession()
        session.target = { target }
        var dropped: [UInt64] = []
        session.onDrop = { dropped.append($1) }
        if let offered {
            session.begin(offered, at: CGPoint(x: -5875, y: -4000))
            let shown = session.ghost.isShown
            session.move(to: CGPoint(x: -5840, y: -4045))
            session.move(to: CGPoint(x: -5840, y: -4100))
            session.end(offered, at: CGPoint(x: -5860, y: -4050))
            check(shown && !session.ghost.isShown && target.marked == [nil, 5, nil, nil] && target.calls == ["end"] && dropped == [5],
                  "the icon follows the pointer, the chip under it is marked (\(target.marked.map { $0.map(String.init) ?? "none" })), the drop moves to its desktop, the bar let go")
            target.calls = []
            target.marked = []
            session.begin(offered, at: CGPoint(x: -5875, y: -4000))
            session.end(offered, at: CGPoint(x: -5600, y: -4500))
            session.begin(offered, at: CGPoint(x: -5875, y: -4000))
            session.end(offered, at: nil)
            check(target.calls == ["end", "end"] && dropped == [5], "let go off the bar, or cut short: nothing moves, the bar is let go of all the same")
            let ghost = session.ghost.panel
            check(ghost.ignoresMouseEvents && !ghost.canBecomeKey && !ghost.canBecomeMain && ghost.styleMask.contains(.nonactivatingPanel)
                  && ghost.collectionBehavior.contains(.canJoinAllSpaces), "the icon's picture is click-through, never key, never brings RubberMAC forward")
        }
        DesktopDrop.target = nil

        // AppMover on a made-up window server
        var told: [String] = []
        var assigned: [(pid_t, UInt64)] = []
        var where_: [CGWindowID: [UInt64]] = [:]
        var clock = 0
        var listed: [Model.Window]? = onFour
        var arriveAfter = 2
        var rc: Int32 = 0
        var system = AppMover.System()
        system.displays = { displays }
        system.name = name
        system.windows = { _, _ in listed }
        system.assign = { pid, space in
            assigned.append((pid, space))
            return rc
        }
        system.spaces = { id in
            if arriveAfter > 0 { arriveAfter -= 1; return where_[id] }
            return where_[id].map { _ in [assigned.last { $0.1 != 0 }?.1 ?? 0] }
        }
        system.wait = { clock += Int(($0 * 1000).rounded()) }
        system.now = { Date(timeIntervalSince1970: Double(clock) / 1000) }
        system.report = { told.append($0) }
        func reset(_ windows: [Model.Window]?) {
            listed = windows
            where_ = Dictionary(uniqueKeysWithValues: (windows ?? []).map { ($0.id, $0.spaces) })
            assigned = []
            told = []
            arriveAfter = 2
            rc = 0
        }
        reset(onFour)
        let moved = AppMover.move([notes], name: "Notes", to: 5, system: system)
        check(moved == .moved(windows: 2, ms: 20) && assigned.map(\.0) == [501, 501] && assigned.map(\.1) == [5, 0]
              && told == ["desktops: moved Notes to Personal (2 windows in 20 ms)"],
              "moved: the app assigned to Personal, its windows read again until both are there, then let go (0) (\(told))")
        reset([window(11, [4]), window(12, [5])])
        let both = AppMover.move([notes], name: "Notes", to: 5, system: system)
        check(both == .moved(windows: 2, ms: 20), "windows on both desktops: all go to the one chosen")
        reset([window(11, [5]), window(12, [5]), window(15, [4], shown: false)])
        let there = AppMover.move([notes], name: "Notes", to: 5, system: system)
        check(there == .alreadyThere && assigned.isEmpty && told == ["desktops: Notes is already on Personal"],
              "all its shown windows there already: nothing asked of the window server")
        reset(onFour)
        let toFullScreen = AppMover.move([notes], name: "Notes", to: 9, system: system)
        let nowhere = AppMover.move([notes], name: "Notes", to: 77, system: system)
        check(toFullScreen == .refused("that's a full-screen app's Space, not a desktop") && nowhere == .refused("there's no such desktop") && assigned.isEmpty,
              "a full-screen Space as the target, or a Space that isn't there: refused")
        let finder = AppMover.move([Model.App(pid: 300, name: "Finder", bundleID: "com.apple.finder", isHidden: false)], name: "Finder", to: 5, system: system)
        let itself = AppMover.move([Model.App(pid: getpid(), name: "RubberMAC", bundleID: nil, isHidden: false)], name: "RubberMAC", to: 5, system: system)
        check(finder == .refused("its desktop windows would go too") && itself == .refused("it's RubberMAC itself") && assigned.isEmpty,
              "Finder and RubberMAC itself: refused")
        reset([window(11, [4]), window(13, [9])])
        let partly = AppMover.move([notes], name: "Notes", to: 5, system: system)
        reset([window(11, [4, 5])])
        let sticky = AppMover.move([notes], name: "Notes", to: 5, system: system)
        reset([window(11, [4], shown: false)])
        let unseen = AppMover.move([notes], name: "Notes", to: 5, system: system)
        check(partly == .refused("a window of it is in full screen") && sticky == .refused("a window of it is on every desktop")
              && unseen == .refused("it has no window on a desktop") && assigned.isEmpty,
              "a window in full screen, one on every desktop, or none shown: refused")
        reset(onFour)
        rc = 1000
        let said = AppMover.move([notes], name: "Notes", to: 5, system: system)
        check(said == .failed("the window server said 1000") && assigned.map(\.1) == [5, 0], "the window server says no: failed, and the app let go of all the same")
        reset(onFour)
        arriveAfter = 1000
        let stuck = AppMover.move([notes], name: "Notes", to: 5, system: system)
        check(stuck == .failed("2 of 2 windows still elsewhere after 1000 ms") && assigned.map(\.1) == [5, 0]
              && told == ["desktops: couldn't move Notes to Personal: 2 of 2 windows still elsewhere after 1000 ms"],
              "windows that don't arrive within a second: failed, said so, let go (\(told))")
        reset(onFour)
        let mover = DockMover()
        mover.system = system
        if let offered {
            let other = mover.move(offered, to: 21)
            check(other == .refused("that isn't a desktop of its display") && assigned.isEmpty, "a desktop that isn't one of the icon's display's: refused")
        }

        // The switch
        let delegate = AppDelegate(lockWarning: LockWarning(timeoutOverride: nil))
        let page = delegate.settingsPages(SettingsFacts()).first { $0.id == AppDelegate.desktopsPageID }
        let switchRow = page?.sections.first?.rows.first { $0.action == #selector(AppDelegate.toggleDockMove) }
        var isSwitch = false
        if case .toggle? = switchRow?.control { isSwitch = true }
        check(isSwitch && switchRow?.title == "Moves Apps Between Desktops from the Dock" && switchRow?.target === delegate,
              "a switch on the Multi-Desktop page (\(switchRow?.title ?? "none"))")
        check(UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)["dockMoveEnabled"] as? Bool == true,
              "on unless turned off")
        let both2 = DockMover()
        both2.isEnabled = true
        let onBoth = both2.clicks.isActive && both2.drags.isActive
        both2.isEnabled = false
        check(onBoth && !both2.clicks.isActive && !both2.drags.isActive, "the one switch covers the right-click menu and the drag")

        return (lines + ["\(lines.filter { $0.hasPrefix("ok") }.count) ok", failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n")
    }
}

// A drop target of the tests' own: chips at made-up places (CGEvent coordinates) standing for desktops, every call
// remembered. With show, a small panel of its own draws them just above the Dock while a drop is under way.
final class FakeDropTarget: DesktopDropTarget {
    var takes = true
    var chips: [(rect: CGRect, space: UInt64)] = []
    var calls: [String] = []
    var marked: [UInt64?] = []
    var shows = false
    private var panel: NSPanel?

    func beginDrop() -> Bool {
        calls.append("begin")
        if takes && shows { show() }
        return takes
    }

    func dropSpace(at point: CGPoint) -> UInt64? {
        chips.first { $0.rect.contains(point) }?.space
    }

    func markDrop(_ space: UInt64?) {
        marked.append(space)
    }

    func endDrop() {
        calls.append("end")
        panel?.orderOut(nil)
    }

    private func show() {
        guard let first = chips.first?.rect else { return }
        let all = chips.map(\.rect).reduce(first) { $0.union($1) }.insetBy(dx: -6, dy: -6)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let frame = NSRect(x: all.minX, y: primaryHeight - all.maxY, width: all.width, height: all.height)
        let panel = self.panel ?? NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.setFrame(frame, display: false)
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 2)
        panel.backgroundColor = NSColor.black.withAlphaComponent(0.5)
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        for chip in chips {
            let label = NSTextField(labelWithString: "Space \(chip.space)")
            label.alignment = .center
            label.wantsLayer = true
            label.layer?.backgroundColor = NSColor.systemTeal.cgColor
            label.frame = NSRect(x: chip.rect.minX - all.minX, y: all.maxY - chip.rect.maxY, width: chip.rect.width, height: chip.rect.height)
            view.addSubview(label)
        }
        panel.contentView = view
        panel.orderFrontRegardless()
        self.panel = panel
    }
}
