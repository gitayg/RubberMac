import AppKit

// --selftest desktopname-live: the real thing. A swipe to the next desktop must put the name up on the menu bar's screen,
// centered, the right name, and take it down again; going back must show the first desktop's name. Shown on its own it
// must leave the front app and the menu bar alone and stay out of RubberMAC's own switcher, Dock menu and layouts. Last,
// a full-screen window of its own must be named after the app. It switches desktops and puts a window up, so it waits
// for an idle Mac, and ends on the desktop it started on.
extension DesktopNameHUD {
    static func liveSelfTestReport() -> String {
        guard AX.isTrusted else { return "skipped: accessibility not trusted" }
        guard (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true else {
            return "skipped: the screen is locked"
        }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle >= 20 else { return "skipped: the Mac was in use \(Int(idle)) s ago; run it after 20 s without typing or the mouse" }
        guard let row = Desktops.row() else { return "skipped: the window server's list of Spaces can't be read" }
        guard row.spaces.count > 1 else { return "skipped: this screen has one desktop and no full-screen app, so there's nowhere to move" }
        guard let screen = DesktopNames.screen(for: row.display, in: DesktopNames.screens()) else {
            return "skipped: no screen is the menu bar's display \(row.display)"
        }
        NSApp.finishLaunching()

        var lines: [String] = []
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }
        // Events too, as the app's own loop handles them: AppKit tells of a desktop change, and of full screen, through them.
        func pump(_ seconds: TimeInterval) {
            let until = Date(timeIntervalSinceNow: seconds)
            repeat {
                if let event = NSApp.nextEvent(matching: .any, until: min(until, Date(timeIntervalSinceNow: 0.005)), inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            } while Date() < until
        }
        func ms(_ from: Date, _ to: Date?) -> String { to.map { "\(Int($0.timeIntervalSince(from) * 1000)) ms" } ?? "never" }
        let me = ProcessInfo.processInfo.processIdentifier
        let start = row.spaces[row.index]
        let there: DesktopKeys.Direction = row.index + 1 < row.spaces.count ? .right : .left
        let back: DesktopKeys.Direction = there == .right ? .left : .right
        let neighbour = row.spaces[row.index + (there == .right ? 1 : -1)]
        func current() -> UInt64? { Desktops.row().map { $0.spaces[$0.index] } }
        func spacesOfRow() -> [[String: Any]] {
            Desktops.managedDisplaySpaces()?.first { $0["Display Identifier"] as? String == row.display }?["Spaces"] as? [[String: Any]] ?? []
        }
        // Worked out here, not by DesktopNames: a desktop's number among the desktops; any name for a full-screen app.
        func expected(_ space: UInt64) -> String? {
            var desktops = 0
            for entry in spacesOfRow() {
                let type = (entry["type"] as? NSNumber)?.intValue
                if type == 0 { desktops += 1 }
                if ((entry["ManagedSpaceID"] ?? entry["id64"]) as? NSNumber)?.uint64Value == space { return type == 0 ? "Desktop \(desktops)" : nil }
            }
            return nil
        }
        struct Seen { let bounds: CGRect; let name: String?; let alpha: Double }
        func hud() -> Seen? {
            let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            for window in info where (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == me
                && (window[kCGWindowLayer as String] as? NSNumber)?.intValue == Int(level.rawValue) {
                guard let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) else { continue }
                return Seen(bounds: bounds, name: window[kCGWindowName as String] as? String,
                            alpha: (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0)
            }
            return nil
        }
        let display = CGDisplayBounds(screen.id)
        func centered(_ seen: Seen) -> Bool { abs(seen.bounds.midX - display.midX) <= 2 && abs(seen.bounds.midY - display.midY) <= 2 }
        func front() -> pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        func menuBar() -> pid_t? { NSWorkspace.shared.menuBarOwningApplication?.processIdentifier }
        func appName(_ pid: pid_t?) -> String { pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "none" }

        // Names only this test knows: the user's own stay as they are.
        let store = DesktopNameStore.inMemory()
        let watcher = DesktopNameWatcher()
        watcher.read = { DesktopNames.read(store: store) }
        var reports: [String] = []
        watcher.report = { reports.append($0); log($0) }
        watcher.isEnabled = true
        var notified: Date?
        let observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                                         object: nil, queue: .main) { _ in if notified == nil { notified = Date() } }
        defer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }

        func waitFor(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
            let begin = Date()
            while -begin.timeIntervalSinceNow < seconds {
                if condition() { return true }
                pump(0.01)
            }
            return condition()
        }
        // A swipe there, the name up and down again; leaves the HUD's own look at the front app in `took`.
        var took: [String] = []
        func switchAndWatch(_ direction: DesktopKeys.Direction, to space: UInt64, _ label: String, named given: String? = nil) {
            notified = nil
            reports = []
            let name = given ?? expected(space)
            let began = Date()
            let outcome = Desktops.move(direction)
            var arrived: Date?, up: Date?, full: Date?, seen: Seen?
            var fronts = Set<pid_t>(), owners = Set<pid_t>(), activeOrKey = false
            while -began.timeIntervalSinceNow < 3 && full == nil {
                if arrived == nil && current() == space { arrived = Date() }
                if let now = hud(), now.alpha > 0 {
                    if up == nil { up = Date() }
                    seen = now
                    if now.alpha >= 0.99 { full = Date() }
                }
                if up != nil {
                    front().map { _ = fronts.insert($0) }
                    menuBar().map { _ = owners.insert($0) }
                    if NSApp.isActive || watcher.hud.flyouts.values.contains(where: { $0.panel.isKeyWindow }) { activeOrKey = true }
                }
                pump(0.005)
            }
            check(outcome == .moved(to: row.spaces.firstIndex(of: space)!, of: row.spaces.count) && arrived != nil,
                  "\(label): ⌃⌘\(direction.arrow)'s swipe got there (\(outcome)), after \(ms(began, arrived))")
            lines.append("note: \(label): macOS said so after \(ms(began, notified)); the name was up after \(ms(began, up)), "
                         + "\(notified.map { "\(ms($0, up)) after macOS said so" } ?? "macOS never said so"), fully in after \(ms(began, full))")
            if let report = reports.last { lines.append("note: \(label): logged \"\(report)\"") }
            guard let seen else {
                check(false, "\(label): the name is up on the screen (no window of its own at level \(level.rawValue) on screen in 3 s)")
                return
            }
            let shownName = watcher.hud.flyouts[screen.id]?.label.stringValue
            check(name.map { shownName == $0 } ?? (shownName?.isEmpty == false),
                  "\(label): it says \"\(shownName ?? "nil")\"\(name.map { ", as Mission Control would (\"\($0)\")" } ?? ", a full-screen app's name")")
            check(seen.name == nil || seen.name == shownName, "\(label): the window server has it as \"\(seen.name ?? "no name it will give")\"")
            check(centered(seen), "\(label): centered on the menu bar's screen (\(seen.bounds) on \(display))")
            for _ in 0..<40 {
                front().map { _ = fronts.insert($0) }
                menuBar().map { _ = owners.insert($0) }
                pump(0.02)
            }
            took.append("\(label): front \(fronts.map(appName).sorted()), menu bar \(owners.map(appName).sorted())")
            check(!fronts.contains(me) && !owners.contains(me) && !activeOrKey,
                  "\(label): while up, RubberMAC is never the front app or the menu bar's, and never active or key")
            let shownAt = Date()
            let gone = waitFor(2.5) { hud() == nil }
            check(gone, "\(label): and gone again \(ms(shownAt, gone ? Date() : nil)) after that (fade in, stay, fade out: "
                  + "\(Int((fadeIn + hold + fadeOut) * 1000)) ms in all)")
        }

        lines.append("note: \(row.spaces.count) Spaces on the menu bar's screen, starting on number \(row.index + 1); "
                     + "front \(appName(front())), menu bar \(appName(menuBar()))")
        switchAndWatch(there, to: neighbour, "there")
        pump(1.2)
        // Back to a desktop renamed in the test's own store: the flyout must say the name given.
        let startKey = DesktopNames.space(start, among: spacesOfRow(), lookup: DesktopNames.Lookup()).flatMap(DesktopNames.key)
        if let startKey { store.set("Test Name \(Int.random(in: 100...999))", for: startKey) }
        lines.append("note: the first desktop is kept under \(startKey ?? "no key") in a store of the test's own")
        if current() == neighbour { switchAndWatch(back, to: start, "back", named: startKey.flatMap(store.name)) }
        lines += took.map { "note: \($0)" }
        pump(1)

        // On its own: the front app and the menu bar stay as they were, and RubberMAC's lists leave it out.
        let frontBefore = front(), menuBefore = menuBar()
        watcher.hud.show("Desktop Name Test", on: screen)
        var changedWhileUp = false
        let upNow = waitFor(1) { hud() != nil }
        let regular = SwitcherSource.regularApps()
        let switcher = SwitcherSource.snapshot(of: regular, recent: [])
        let layouts = LayoutWindows.snapshot()
        let dockMenu = DockWindowPicker.apps(at: Bundle.main.bundleURL)
        let mine = Bundle.main.bundleIdentifier ?? ""
        _ = waitFor(2.5) {
            if front() != frontBefore || menuBar() != menuBefore { changedWhileUp = true }
            return hud() == nil
        }
        check(upNow, "shown on its own, it's up")
        check(!changedWhileUp && front() == frontBefore && menuBar() == menuBefore,
              "the front app (\(appName(frontBefore))) and the menu bar's (\(appName(menuBefore))) are the same before, during and after")
        check(!regular.contains { $0.pid == me } && !switcher.contains { $0.pid == me },
              "while up, Alt-Tab's list leaves RubberMAC out (\(switcher.count) windows, none of them its own)")
        check(!layouts.contains { $0.bundleID == mine }, "saved layouts leave it out (\(layouts.count) windows, none of them its own)")
        check(dockMenu.isEmpty, "and the Dock menu finds no copy of RubberMAC with windows to list (\(dockMenu.count))")

        // A full-screen window of its own: a Space named after the app.
        let ownName = NSRunningApplication.current.localizedName ?? ""
        NSApp.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: NSRect(x: screen.frame.minX + 200, y: screen.frame.minY + 200, width: 400, height: 300), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        pump(0.5)
        reports = []
        window.toggleFullScreen(nil)
        let inFullScreen = waitFor(4) { window.styleMask.contains(.fullScreen) && current() != start }
        let fullScreenSpace = current()
        let named = waitFor(3) { watcher.hud.flyouts[screen.id]?.label.stringValue == ownName && hud() != nil }
        check(inFullScreen && named, "a full-screen window of its own: named \"\(watcher.hud.flyouts[screen.id]?.label.stringValue ?? "nil")\", "
              + "the app's name (\(ownName))")
        if let fullScreenSpace, let entry = spacesOfRow().first(where: { ((($0["ManagedSpaceID"] ?? $0["id64"]) as? NSNumber)?.uint64Value) == fullScreenSpace }) {
            lines.append("note: a full-screen Space's keys: " + entry.keys.sorted().joined(separator: ", ") + "; type \((entry["type"] as? NSNumber)?.intValue ?? -1)")
            if let manager = entry["TileLayoutManager"] as? [String: Any] {
                lines.append("note: TileLayoutManager keys: " + manager.keys.sorted().joined(separator: ", "))
                for tile in manager["TileSpaces"] as? [[String: Any]] ?? [] {
                    lines.append("note: a tile's keys: " + tile.keys.sorted().joined(separator: ", ") + "; appName \(tile["appName"] as? String ?? "none")")
                }
            }
        }
        if let report = reports.first { lines.append("note: full screen: logged \"\(report)\"") }
        window.toggleFullScreen(nil)
        let leaving = Date()
        let out = waitFor(8) { !window.styleMask.contains(.fullScreen) }
        lines.append("note: out of full screen after \(ms(leaving, out ? Date() : nil))")
        pump(1)
        window.close()
        NSApp.setActivationPolicy(.accessory)
        check(out, "and out of full screen again")
        pump(1.5)
        watcher.isEnabled = false
        if current() != start {
            lines.append("note: ended on another Space (number \(Desktops.row().map { "\($0.index + 1)" } ?? "?")); press ⌃⌘\(back.arrow) or swipe to get back")
        }
        check(current() == start, "back on the desktop it started on")
        return (lines + [failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n")
    }
}
