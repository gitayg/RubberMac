import AppKit
import Carbon.HIToolbox
import CryptoKit
import Synchronization

// --selftest dockmove-live <DockMoveHelper.app>: the real thing, on this Mac's Dock, with only a throwaway helper app
// launched for it (its own Dock icon, two windows). An auto-hidden Dock is brought up by pushing the pointer at its edge.
// Before every press posted on the Dock, the helper's icon is read again and the point must be inside the Dock's strip
// and the Dock's own hit test must say it's the helper's icon; otherwise that step is left out. Checks: a right-click on
// the icon opens RubberMAC's menu, not the Dock's; Move to the other desktop takes both windows there within a second
// with the desktop and the app in front unchanged, and back; Dock Menu… opens the Dock's own; a drag up onto a test
// drop target's chip moves the windows there, and the icon stays in the Dock; switched off, a right-click is the Dock's;
// a press held still still opens the Dock's menu; a plain click still brings the helper forward (and how much later than
// without this); Quit quits it. No sideways drag is ever posted on the Dock. The Dock's preferences file must be
// unchanged at the end. What would go to the log is told to the test instead.
extension DockMover {
    static func liveSelfTestReport(helper: String?) -> String {
        guard AX.isTrusted else { return "skipped: accessibility not trusted" }
        guard (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true else {
            return "skipped: the screen is locked"
        }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle >= 20 else { return "skipped: the Mac was in use \(Int(idle)) s ago; run it after 20 s without typing or the mouse" }
        guard FullScreenDock.dockEdge() == .bottom else { return "skipped: the Dock isn't at the bottom, where this test looks for it" }
        guard let helper, FileManager.default.isExecutableFile(atPath: helper + "/Contents/MacOS/DockMoveHelper") else {
            return "skipped: give the helper app's path: --selftest dockmove-live <DockMoveHelper.app>"
        }
        guard AppMover.canMove else { return "FAIL: the window server's SLSProcessAssignToSpace or SLSCopySpacesForWindows is missing" }
        guard let row = Desktops.row(), let displays = Desktops.managedDisplaySpaces(),
              let display = displays.first(where: { $0["Display Identifier"] as? String == row.display }) ?? displays.first else {
            return "skipped: the list of desktops can't be read"
        }
        let spaces = display["Spaces"] as? [[String: Any]] ?? []
        let ordinary = spaces.filter { ($0["type"] as? NSNumber)?.intValue == DockMoveModel.desktopType }.compactMap(DockMoveModel.spaceID)
        let current = row.spaces[row.index]
        guard ordinary.contains(current) else { return "skipped: the screen shows a full-screen app, not a desktop" }
        guard let other = ordinary.first(where: { $0 != current }) else { return "skipped: one desktop, so there's nowhere to move to" }
        let currentName = AppMover.name(of: current, among: spaces), otherName = AppMover.name(of: other, among: spaces)

        // Every line also goes to stderr at once, so a run cut short still shows how far it got.
        let trail = DockMoveTrail()
        func say(_ line: String) { trail.add(line) }
        func check(_ ok: Bool, _ what: String) { trail.add("\(ok ? "ok  " : "FAIL") \(what)", failed: !ok) }
        func pump(_ seconds: TimeInterval) {
            let until = Date(timeIntervalSinceNow: seconds)
            repeat {
                if let event = NSApp.nextEvent(matching: .any, until: min(until, Date(timeIntervalSinceNow: 0.002)), inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            } while Date() < until
        }
        func waitFor(_ seconds: TimeInterval, _ condition: () -> Bool) -> Int? {
            let begin = Date()
            while -begin.timeIntervalSinceNow < seconds {
                if condition() { return Int(-begin.timeIntervalSinceNow * 1000) }
                pump(0.003)
            }
            return condition() ? Int(seconds * 1000) : nil
        }
        func md5() -> String {
            let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/com.apple.dock.plist")
            return (try? Data(contentsOf: url)).map { Insecure.MD5.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "unreadable"
        }
        let plistBefore = md5()
        let savedPointer = CGEvent(source: nil)?.location ?? .zero
        let frontBefore = NSWorkspace.shared.frontmostApplication
        say("note: on \(currentName) (Space \(current)), moving to \(otherName) (Space \(other)); \(ordinary.count) desktops; "
                     + "Dock auto-hide \(DockScreenDock.autohide ? "on" : "off"); in front: \(frontBefore?.localizedName ?? "none"); Dock plist md5 \(plistBefore)")

        // The helper, two windows on the desktop showing
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dockmove-live-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: helper + "/Contents/MacOS/DockMoveHelper")
        let screenHeight = NSScreen.screens.first?.frame.height ?? 1000
        process.arguments = [folder.path, "120", "\(Int(screenHeight * 0.5))"]
        do { try process.run() } catch { return "FAIL: the helper didn't start (\(error))" }
        func tell(_ command: String) { FileManager.default.createFile(atPath: folder.appendingPathComponent(command).path, contents: nil) }
        defer {
            if process.isRunning {
                tell("quit")
                if waitFor(2, { !process.isRunning }) == nil { process.terminate() }
            }
        }
        var ids: [UInt32] = []
        _ = waitFor(5) {
            let words = (try? String(contentsOf: folder.appendingPathComponent("info"), encoding: .utf8))?.split(whereSeparator: \.isWhitespace) ?? []
            ids = words.compactMap { UInt32($0) }
            return ids.count == 3
        }
        guard ids.count == 3, let helperApp = NSRunningApplication(processIdentifier: pid_t(ids[0])) else {
            say("FAIL: the helper didn't say its windows")
            return trail.report()
        }
        let pid = pid_t(ids[0]), windows = Array(ids.dropFirst())
        // RubberMAC's menu holds the main thread while it's open, and nothing queued for the main thread runs then; if it
        // stays open (or the whole test runs long), the only sure way to close it is for this process to end. So a thread of
        // its own ends it then: the helper quit, the pointer put back, what was found so far printed.
        Thread.detachNewThread {
            let deadline = Date(timeIntervalSinceNow: 200)
            while !trail.isFinished {
                usleep(200_000)
                let stuck = trail.menuOpenFor() > 25
                guard stuck || Date() > deadline else { continue }
                trail.add(stuck ? "FAIL: RubberMAC's menu stayed open \(Int(trail.menuOpenFor())) s, so the test ended itself to close it"
                          : "FAIL: the test ran over 200 s and ended itself", failed: true)
                kill(pid, SIGTERM)
                CGWarpMouseCursorPosition(savedPointer)
                print(trail.report())
                fflush(stdout)
                exit(2)
            }
        }
        let helperPath = URL(fileURLWithPath: helper).resolvingSymlinksInPath().path
        let helperURL = URL(fileURLWithPath: helperPath)
        func on(_ space: UInt64) -> Bool { windows.allSatisfy { AppMover.spaces(of: $0) == [space] } }
        func whereNow() -> String { windows.map { "\($0): \(AppMover.spaces(of: $0) ?? [])" }.joined(separator: ", ") }
        let started = waitFor(3) { on(current) && helperApp.localizedName != nil }
        let helperName = helperApp.localizedName ?? "DockMove Probe"
        check(started != nil, "the helper \(helperName) is up with both its windows on \(currentName) (\(whereNow()))")
        func desktopNow() -> UInt64? { Desktops.row().map { $0.spaces[$0.index] } }
        func front() -> pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

        // RubberMAC's side: a mover of the test's own on a tap of its own, a net after it that catches any left press
        // that gets past it while a drag is posted, and a drop target with two chips
        let mover = DockMover()
        var told: [String] = []
        mover.system.report = { told.append($0) }
        var opened = 0, openFront: pid_t?, openActive = false
        var openRows: [(title: String, mark: String, enabled: Bool)] = []
        mover.menu.onOpen = { menu in
            opened += 1
            openFront = front()
            openActive = NSApp.isActive
            openRows = menu.items.filter { !$0.isSeparatorItem }.map { ($0.title, $0.state == .on ? "✓" : "", $0.isEnabled) }
            trail.menuOpened(true)
            say("note: RubberMAC's menu opening (\(menu.items.count) rows; RubberMAC active: \(NSApp.isActive))")
        }
        mover.menu.onClose = { trail.menuOpened(false) }
        mover.menu.onHighlight = { item in trail.highlighted = item?.title }
        mover.isEnabled = true
        let net = DockMoveNet()
        let tap = EventTap(name: "dock move test", types: [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged],
                           location: .cgSessionEventTap, ownThread: true, handlers: [mover.clicks, mover.drags, net])
        net.isOn.store(true, ordering: .relaxed)
        tap.update()
        let target = FakeDropTarget()
        target.shows = true
        DesktopDrop.target = target
        defer {
            DesktopDrop.target = nil
            mover.isEnabled = false
            net.isOn.store(false, ordering: .relaxed)
            tap.update()
        }

        // The Dock and the helper's icon on it
        let dock = DockDimDock()
        let screens = DockDimmer.screens()
        let source = CGEventSource(stateID: .hidSystemState)
        func post(_ type: CGEventType, _ point: CGPoint, button: CGMouseButton = .left, dy: Int64 = 0) {
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
            event?.setIntegerValueField(.mouseEventClickState, value: 1)
            if dy != 0 { event?.setIntegerValueField(.mouseEventDeltaY, value: dy) }
            event?.post(tap: .cghidEventTap)
        }
        func shown() -> CGRect? {
            dock.stripFrame().flatMap { DockDimModel.showing(strip: $0, screens: screens) == .fully ? $0 : nil }
        }
        let bottomEdge = (screens.first?.maxY ?? 0) - 1
        // A Dock that has just hidden doesn't always come up for a push (seen for some 8 s after a choice in RubberMAC's
        // menu), so it's tried again, arriving at the edge afresh from the middle of the screen (only the pointer moves).
        func bringUp() {
            let begin = Date()
            var attempts = 0
            for attempt in 0..<5 where shown() == nil {
                guard let hidden = dock.stripFrame() else { break }
                attempts = attempt + 1
                if attempt > 0 {
                    post(.mouseMoved, CGPoint(x: hidden.midX.rounded(), y: (bottomEdge / 2).rounded()))
                    pump(1)
                }
                let edge = CGPoint(x: hidden.midX.rounded(), y: bottomEdge)
                _ = waitFor(2) {
                    post(.mouseMoved, edge, dy: 6)
                    pump(0.015)
                    return shown() != nil
                }
            }
            if attempts > 1 { say("note: the Dock came up \(shown() != nil ? "" : "NOT ")after \(attempts) pushes, \(Int(-begin.timeIntervalSinceNow * 1000)) ms") }
            var settled: CGRect?
            _ = waitFor(2) {
                let now = shown()
                defer { settled = now; pump(0.05) }
                return now != nil && now == settled
            }
        }
        func helperIcon() -> CGRect? {
            dock.items()?.items.first { $0.isApp && $0.isRunning && $0.path == helperPath && $0.frame.width > 10 }?.frame
        }
        // The point to press: the helper's icon, read again, inside the Dock's strip, and the Dock's hit test agreeing.
        func safe(_ step: String) -> CGPoint? {
            // A Dock just about to hide can read as up, then go: tried again till it's up with the icon on it.
            for _ in 0..<3 {
                bringUp()
                if helperIcon() != nil, shown() != nil { break }
                pump(0.6)
            }
            guard let frame = helperIcon(), shown() != nil else {
                check(false, "\(step): left out, the Dock isn't up or the helper's icon isn't on it (strip \(dock.stripFrame().map { "\($0)" } ?? "nil"))")
                return nil
            }
            let center = CGPoint(x: frame.midX.rounded(), y: frame.midY.rounded())
            post(.mouseMoved, center)
            pump(0.3)
            DockItems.refresh()
            guard let strip = shown(), let again = helperIcon(), again.contains(center), strip.contains(center), center.y > 100,
                  DockItems.runningApp(at: center)?.url.resolvingSymlinksInPath().path == helperPath else {
                check(false, "\(step): left out, \(center) isn't the helper's icon in the Dock now (icon \(helperIcon().map { "\($0)" } ?? "nil"), "
                      + "strip \(shown().map { "\($0)" } ?? "nil"), hit \(DockItems.runningApp(at: center)?.url.lastPathComponent ?? "nil"))")
                return nil
            }
            return center
        }
        // How long DockMover takes to work out what a press on the icon could move (it does this on the tap's thread).
        func timeOffer() -> String {
            guard let frame = helperIcon() else { return "-" }
            let center = CGPoint(x: frame.midX.rounded(), y: frame.midY.rounded())
            DockItems.refresh()
            var times: [Double] = [], result = "-"
            for _ in 0..<5 {
                let begin = Date()
                switch mover.offerResult(at: center) {
                case .success(let offer): result = "offered, \(offer.windows.count) windows"
                case .failure(let why): result = "passed (\(why))"
                }
                times.append(-begin.timeIntervalSinceNow * 1000)
            }
            return "\(times.map { String(format: "%.1f", $0) }) ms (\(result))"
        }
        // The Dock's own menu on the helper's icon, and closing it.
        func dockMenu() -> AXUIElement? {
            guard let icon = DockMoveMenu.dockIcon(for: helperURL) else { return nil }
            var children: CFTypeRef?
            AXUIElementCopyAttributeValue(icon, kAXChildrenAttribute as CFString, &children)
            return (children as? [AXUIElement])?.first { AX.string($0, kAXRoleAttribute) == kAXMenuRole }
        }
        let dockPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier ?? -1
        func dockMenuWindows() -> Int {
            (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).filter {
                ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == dockPID
                    && ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == Int(CGWindowLevelForKey(.popUpMenuWindow))
            }.count
        }
        func closeDockMenu() -> String {
            guard let menu = dockMenu() else { return dockMenuWindows() == 0 ? "none open" : "a menu window but no menu element" }
            let error = AXUIElementPerformAction(menu, kAXCancelAction as CFString)
            if let gone = waitFor(1.5, { dockMenu() == nil && dockMenuWindows() == 0 }) { return "closed with AXCancel after \(gone) ms" }
            return "AXCancel (\(error.rawValue)) left it open"
        }

        // RubberMAC's menu, driven from another thread while it's open (it holds the main thread till it closes): one row
        // chosen by a real click on it, found by moving the pointer down the menu's own window until the menu lights that
        // row up. What it shows is read from the menu itself as it opens. Each step is said.
        struct Seen {
            var rows: [(title: String, mark: String, enabled: Bool)] = []
            var dockMenuOpen = false
            var chosen: String?
            var problem: String?
        }
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var seen: Seen?
            func set(_ value: Seen) { lock.lock(); seen = value; lock.unlock() }
            func get() -> Seen? { lock.lock(); defer { lock.unlock() }; return seen }
        }
        let isOpen = { mover.menu.isOpen.load(ordering: .relaxed) }
        let me = getpid()
        func ownMenuWindow() -> CGRect? {
            (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).first {
                ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == me
                    && ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == Int(CGWindowLevelForKey(.popUpMenuWindow))
            }.flatMap { ($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } }
        }
        func topWindowOwner(at point: CGPoint) -> String {
            let top = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).first {
                // A veil all but invisible (RubberMAC's own software dimming, alpha 0.009, ignores the mouse) isn't on top.
                ($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }?.contains(point) == true
                    && (($0[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) >= 0.05
            }
            return (top?[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == me ? "me" : "\(top?[kCGWindowOwnerName as String] ?? "none")"
        }
        func drive(choose: String) -> Box {
            let box = Box()
            DispatchQueue.global(qos: .userInitiated).async {
                var seen = Seen()
                defer { box.set(seen) }
                let begin = Date()
                func ms() -> Int { Int(-begin.timeIntervalSinceNow * 1000) }
                func closed(within seconds: TimeInterval) -> Bool {
                    let until = Date(timeIntervalSinceNow: seconds)
                    while isOpen() && Date() < until { usleep(10_000) }
                    return !isOpen()
                }
                while !isOpen() && ms() < 2000 { usleep(5000) }
                guard isOpen() else { seen.problem = "RubberMAC's menu never opened"; return }
                usleep(250_000)
                let window = ownMenuWindow()
                seen.dockMenuOpen = dockMenuWindows() > 0
                say("note: driver: the menu open by \(ms()) ms, its window \(window.map { "\($0)" } ?? "not found"), a Dock menu window too: \(seen.dockMenuOpen)")
                // Accessibility doesn't see this process's own menu while it's open (measured: no menu found), so a real click.
                guard let window, isOpen() else {
                    let own = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                        .filter { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == me }
                        .map { "L\(($0[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1) \(($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero)" }
                    seen.problem = "the menu's window isn't found (open: \(isOpen()); this process's windows: \(own))"
                    return
                }
                let source = CGEventSource(stateID: .hidSystemState)
                func send(_ type: CGEventType, _ point: CGPoint) {
                    let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
                    event?.setIntegerValueField(.mouseEventClickState, value: 1)
                    event?.post(tap: .cghidEventTap)
                }
                // Rows are over 20 points tall, so 6-point steps land in each.
                var found: CGPoint?
                var y = window.minY + 3
                let scan = Date()
                while y < window.maxY - 2 && isOpen() {
                    let point = CGPoint(x: window.midX.rounded(), y: y.rounded())
                    send(.mouseMoved, point)
                    usleep(30_000)
                    if trail.highlighted == choose {
                        found = CGPoint(x: point.x, y: point.y + 3)
                        break
                    }
                    y += 6
                }
                say("note: driver: \"\(choose)\" \(found == nil ? "not lit" : "lit") after \(Int(-scan.timeIntervalSinceNow * 1000)) ms of moving down the menu")
                guard let found, window.contains(found) else {
                    seen.problem = "no row \"\(choose)\" lit up under the pointer (last lit: \(trail.highlighted ?? "none"))"
                    return
                }
                send(.mouseMoved, found)
                usleep(60_000)
                let owner = topWindowOwner(at: found)
                guard owner == "me", trail.highlighted == choose else {
                    seen.problem = "at \(found) the window on top is \(owner) and the row lit is \(trail.highlighted ?? "none"), so nothing was clicked"
                    return
                }
                send(.leftMouseDown, found)
                usleep(70_000)
                send(.leftMouseUp, found)
                let gone = closed(within: 1.5)
                say("note: driver: \"\(choose)\" clicked at \(found), menu closed: \(gone), at \(ms()) ms")
                if gone { seen.chosen = "\(choose) (clicked)" } else { seen.problem = "clicked \(found), and the menu stayed open" }
            }
            return box
        }
        // Right-clicks the helper's icon and has the menu's row chosen; nil when the step was left out.
        func rightClick(_ step: String, choose: String) -> Seen? {
            guard let at = safe(step) else { return nil }
            say("note: \(step): right-click at \(at)")
            let openedBefore = opened
            let box = drive(choose: choose)
            // A quick click: the release goes before the menu can open (the main thread isn't run in between).
            post(.rightMouseDown, at, button: .right)
            usleep(60_000)
            post(.rightMouseUp, at, button: .right)
            _ = waitFor(8) { box.get() != nil && !isOpen() }
            if opened == openedBefore, dockMenu() != nil { say("note: \(step): the Dock's menu opened instead: \(closeDockMenu())") }
            var seen = box.get() ?? Seen(problem: "nothing came back from the menu")
            if opened > openedBefore { seen.rows = openRows }
            if let problem = seen.problem { say("note: \(step): \(problem)") }
            return seen
        }
        // What the Dock, the helper and RubberMAC's handler were doing, for a step that failed.
        func state(since handled: Int) -> String {
            let ownWindows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                .filter { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == me }
                .map { "L\(($0[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1)" }
            return "Dock \(shown().map { "up at \($0)" } ?? "not up (strip \(dock.stripFrame().map { "\($0)" } ?? "nil"))"), Dock menu windows \(dockMenuWindows()), "
                + "handler did \(mover.drags.handled.dropFirst(handled).map { "\($0)" }), helper active \(helperApp.isActive) hidden \(helperApp.isHidden), "
                + "in front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"), desktop \(desktopNow().map(String.init) ?? "?"), "
                + "pointer \(CGEvent(source: nil)?.location ?? .zero), RubberMAC's windows \(ownWindows)"
        }
        func rows(_ seen: Seen?) -> String {
            (seen?.rows ?? []).map { "\($0.mark.isEmpty ? "" : $0.mark + " ")\($0.title)\($0.enabled ? "" : " (off)")" }.joined(separator: " | ")
        }

        // The helper's icon arrives in the Dock
        bringUp()
        let iconUp = waitFor(5) { helperIcon() != nil }
        say("note: the helper's icon in the Dock after \(iconUp.map { "\($0) ms" } ?? "never") at \(helperIcon().map { "\($0)" } ?? "-"); "
                     + "working out a press there takes \(timeOffer()) on the tap's thread")

        // Right-click: RubberMAC's menu, and Move to the other desktop by clicking its row
        let frontNow = front()
        let firstOpened = opened
        let first = rightClick("the first right-click", choose: "Move to \(otherName)")
        let expected = ordinary.map { $0 == current ? "✓ Move to \(currentName) (off)" : "Move to \(AppMover.name(of: $0, among: spaces))" }
            + ["Quit \(helperName)", "Dock Menu…"]
        let shownRows = (first?.rows ?? []).filter { $0.title.hasPrefix("Move to") || $0.title.hasPrefix("Quit") || $0.title == "Dock Menu…" }
            .map { "\($0.mark.isEmpty ? "" : $0.mark + " ")\($0.title)\($0.enabled ? "" : " (off)")" }
        check(first != nil && opened == firstOpened + 1 && shownRows == expected && first?.dockMenuOpen == false && first?.problem == nil,
              "a right-click on the helper's icon opens RubberMAC's menu, not the Dock's: [\(rows(first))]\(first?.problem.map { "; \($0)" } ?? "")")
        check(first != nil && openFront == frontNow && !openActive,
              "while it's open the app in front is still \(NSRunningApplication(processIdentifier: frontNow ?? 0)?.localizedName ?? "none") and RubberMAC isn't brought forward (active: \(openActive))")
        let there = waitFor(1) { on(other) }
        pump(0.1)
        check(first?.chosen != nil && there != nil, "\(first?.chosen ?? "Move to \(otherName) (not chosen)"): both windows on \(otherName) after "
              + "\(there.map { "\($0) ms" } ?? "more than a second") (\(whereNow())); outcome \(mover.lastOutcome.map { "\($0)" } ?? "none")")
        check(desktopNow() == current && front() == frontNow,
              "still on \(currentName), and the app in front unchanged (\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"))")

        // Back the same way, through Accessibility; now the other desktop is the checked one
        let second = rightClick("the second right-click", choose: "Move to \(currentName)")
        let otherRow = second?.rows.first { $0.title == "Move to \(otherName)" }, currentRow = second?.rows.first { $0.title == "Move to \(currentName)" }
        check(otherRow?.mark == "✓" && otherRow?.enabled == false && currentRow?.mark == "" && currentRow?.enabled == true,
              "the menu now checks \(otherName), where both windows are, and offers \(currentName): [\(rows(second))]")
        let back = waitFor(1) { on(current) }
        check(second?.chosen != nil && back != nil && desktopNow() == current && front() == frontNow,
              "\(second?.chosen ?? "Move to \(currentName) (not chosen)"): both back on \(currentName) after \(back.map { "\($0) ms" } ?? "more than a second"), desktop and front app unchanged")

        // Dock Menu… opens the Dock's own
        let third = rightClick("the right-click for the Dock's menu", choose: "Dock Menu…")
        let dockOpened = waitFor(2) { dockMenu() != nil }
        check(third?.chosen != nil && dockOpened != nil && !isOpen(),
              "Dock Menu… closes RubberMAC's menu and opens the Dock's own for the icon (after \(dockOpened.map { "\($0) ms" } ?? "never"))")
        if dockOpened != nil { say("note: the Dock's menu: \(closeDockMenu())") }

        // A drag up onto a chip of the test's drop target, and back
        let session = mover.session
        func dragUp(to space: UInt64, _ step: String) {
            guard let at = safe(step), let strip = shown() else { return }
            let chipB = CGRect(x: at.x - 50, y: strip.minY - 90, width: 100, height: 40)
            let chipA = at.x - 170 > 0 ? chipB.offsetBy(dx: -115, dy: 0) : chipB.offsetBy(dx: 115, dy: 0)
            target.chips = [(chipA, current), (chipB, other)]
            target.calls = []
            target.marked = []
            let goalRect = space == other ? chipB : chipA
            let goal = CGPoint(x: goalRect.midX.rounded(), y: goalRect.midY.rounded())
            net.caught.store(0, ordering: .relaxed)
            net.armed.store(true, ordering: .relaxed)
            let before = mover.drags.handled.count
            post(.leftMouseDown, at)
            pump(0.03)
            // Up out of the Dock first, then across to the chip, as a hand does.
            var ghost = false
            let path = (1...8).map { CGPoint(x: at.x, y: (at.y + (goal.y - at.y) * CGFloat($0) / 8).rounded()) }
                + (1...6).map { CGPoint(x: (at.x + (goal.x - at.x) * CGFloat($0) / 6).rounded(), y: goal.y) }
            for point in path {
                post(.leftMouseDragged, point)
                pump(0.015)
                ghost = ghost || session.ghost.isShown
            }
            pump(0.1)
            let marked = target.marked.last ?? nil
            post(.leftMouseUp, goal)
            let moved = waitFor(1.5) { on(space) }
            pump(0.2)
            net.armed.store(false, ordering: .relaxed)
            let name = space == other ? otherName : currentName
            check(mover.drags.handled.dropFirst(before) == [.up] && net.caught.load(ordering: .relaxed) == 0,
                  "\(step): RubberMAC kept the whole drag, the Dock got none of it (\(net.caught.load(ordering: .relaxed)) presses got past)")
            check(ghost && marked == space && target.calls == ["begin", "end"] && !session.ghost.isShown,
                  "\(step): the bar came up, the icon followed the pointer, the \(name) chip was marked, the bar let go (\(target.calls))")
            check(moved != nil, "\(step): dropped on the \(name) chip, both windows on \(name) after \(moved.map { "\($0) ms" } ?? "more than 1.5 s") (\(whereNow()))")
            bringUp()
            check(helperIcon() != nil && desktopNow() == current, "\(step): the helper's icon is still in the Dock, and the desktop showing unchanged")
        }
        dragUp(to: other, "the drag up to \(otherName)")
        dragUp(to: current, "the drag up to \(currentName)")

        // Switched off: the Dock's own menu
        mover.isEnabled = false
        let openedBefore = opened
        if let at = safe("the right-click switched off") {
            post(.rightMouseDown, at, button: .right)
            usleep(60_000)
            post(.rightMouseUp, at, button: .right)
            let theirs = waitFor(2) { dockMenu() != nil }
            check(theirs != nil && opened == openedBefore, "switched off, a right-click on the icon opens the Dock's own menu (after \(theirs.map { "\($0) ms" } ?? "never"))"
                  + (theirs == nil ? "; \(state(since: mover.drags.handled.count))" : ""))
            say("note: the Dock's menu: \(closeDockMenu())")
        }
        mover.isEnabled = true

        // From here on the icon gets plain presses, which bring the app forward and so switch to the desktop its windows
        // are on: first they're put back on this one (only the helper's), and nothing is pressed if that fails.
        if !on(current) {
            let home = AppMover.move([DockMoveModel.App(pid: pid, name: helperName, bundleID: helperApp.bundleIdentifier, isHidden: helperApp.isHidden)],
                                     name: helperName, to: current, system: mover.system)
            say("note: the helper's windows weren't on \(currentName); put back: \(home)")
        }
        let home = on(current) && desktopNow() == current
        check(home, "before any plain press, both the helper's windows and the desktop showing are \(currentName) (\(whereNow()))")

        // One window left (RubberMAC's installed Dock window menu would open for two), then a press held still
        tell("close")
        let closed = waitFor(2) {
            AppMover.windows(of: [pid], on: Set(ordinary))?.filter(\.isOrderedIn).count == 1
        }
        check(closed != nil, "the helper is down to one window")
        if home, let at = safe("the press held still") {
            let before = mover.drags.handled.count
            post(.leftMouseDown, at)
            let menuAfter = waitFor(3) { dockMenu() != nil }
            post(.leftMouseUp, at)
            pump(0.2)
            check(menuAfter != nil && mover.drags.handled.dropFirst(before).first == .hold,
                  "a press held still on the icon still opens the Dock's own menu (after \(menuAfter.map { "\($0) ms" } ?? "never"), handed on at \(Int(DockMoveModel.holdTime * 1000)) ms)"
                  + (menuAfter == nil ? "; \(state(since: before))" : ""))
            say("note: the Dock's menu: \(closeDockMenu())")
        }

        // Plain clicks, without this and with it, each pressed for 80 ms: the helper comes forward each time. Timed from
        // the press. RubberMAC's installed Dock window menu, when it's running and on, holds presses on a running app's
        // icon back till they're let go as well, so the difference between the two is what this adds on top of it.
        var off: [Int] = [], with: [Int] = []
        var cameEach = home
        for trial in 0..<3 where cameEach {
            for enabled in [false, true] where cameEach {
                mover.isEnabled = enabled
                if helperApp.isActive {
                    tell("aside")
                    _ = waitFor(2) { !helperApp.isActive }
                }
                guard on(current), desktopNow() == current, let at = safe("plain click \(trial + 1) \(enabled ? "with" : "without") it") else {
                    cameEach = false
                    break
                }
                let before = mover.drags.handled.count
                let pressed = Date()
                post(.leftMouseDown, at)
                var came: Int?
                let until = Date(timeIntervalSinceNow: 2)
                var released = false
                while came == nil && Date() < until {
                    if !released && -pressed.timeIntervalSinceNow >= 0.08 {
                        post(.leftMouseUp, at)
                        released = true
                    }
                    pump(0.002)
                    if helperApp.isActive { came = Int(-pressed.timeIntervalSinceNow * 1000) }
                }
                if !released { post(.leftMouseUp, at) }
                pump(0.1)
                if let came { enabled ? with.append(came) : off.append(came) } else {
                    cameEach = false
                    say("note: plain click \(trial + 1) \(enabled ? "with" : "without") it: the helper didn't come forward in 2 s; \(state(since: before))")
                }
                if desktopNow() != current {
                    check(false, "plain click \(trial + 1): the desktop showing changed, so no more clicks")
                    cameEach = false
                }
            }
        }
        mover.isEnabled = true
        func median(_ values: [Int]) -> Int { values.isEmpty ? -1 : values.sorted()[values.count / 2] }
        let delays = mover.drags.replayDelays.map { String(format: "%.2f", $0) }
        check(cameEach && off.count == 3 && with.count == 3,
              "a plain click (pressed 80 ms) on the icon still reaches the Dock: the helper comes forward each time (press to in front: without \(off) ms, "
              + "with \(with) ms; medians \(median(off)) and \(median(with)) ms)")
        say("note: what holding the press back adds at the tap: the release handed on came back through it after \(delays) ms")

        // Quit, from RubberMAC's menu
        let quit = rightClick("the right-click to quit", choose: "Quit \(helperName)")
        let gone = waitFor(3) { !process.isRunning }
        check(quit?.chosen != nil && gone != nil, "Quit \(helperName) quits it (after \(gone.map { "\($0) ms" } ?? "never"))")

        // Left as found
        pump(0.3)
        CGWarpMouseCursorPosition(savedPointer)
        post(.mouseMoved, savedPointer)
        pump(0.3)
        check(!isOpen() && dockMenuWindows() == 0 && !session.ghost.isShown,
              "no menu left open, RubberMAC's or the Dock's, and no picture of an icon left up")
        let pointer = CGEvent(source: nil)?.location ?? .zero
        check(hypot(pointer.x - savedPointer.x, pointer.y - savedPointer.y) < 2, "the pointer is back where it was (\(pointer))")
        let plistAfter = md5()
        check(plistAfter == plistBefore, "the Dock's preferences file is unchanged (md5 \(plistBefore) before, \(plistAfter) after)")
        say("note: in front at the end: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none") (at the start: \(frontBefore?.localizedName ?? "none"))")
        told.forEach { say("note: said (kept out of the log): \($0)") }
        return trail.report()
    }
}

// The live test's net, after RubberMAC's handlers on the same tap: while armed, any left press, move or release that
// reaches it is swallowed and counted, so the Dock never gets a drag RubberMAC failed to keep.
final class DockMoveNet: TapHandler {
    let isOn = Atomic<Bool>(false)
    let armed = Atomic<Bool>(false)
    let caught = Atomic<Int>(0)
    var isActive: Bool { isOn.load(ordering: .relaxed) }

    func handle(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        guard armed.load(ordering: .relaxed), [.leftMouseDown, .leftMouseUp, .leftMouseDragged].contains(type) else { return event }
        caught.add(1, ordering: .relaxed)
        return nil
    }
}

// The live test's lines: kept for its report and written to stderr as they come, so a run cut short still shows how far
// it got; its watchdog reads them, and how long RubberMAC's menu has been open, from its own thread.
final class DockMoveTrail: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private var failures = 0
    private var openSince: Date?
    private var lit: String?
    private var finished = false

    func add(_ line: String, failed: Bool = false) {
        lock.lock()
        lines.append(line)
        if failed { failures += 1 }
        lock.unlock()
        FileHandle.standardError.write(Data("\(ISO8601DateFormatter().string(from: Date())) \(line)\n".utf8))
    }

    func menuOpened(_ open: Bool) {
        lock.lock()
        openSince = open ? Date() : nil
        lock.unlock()
    }

    func menuOpenFor() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return openSince.map { -$0.timeIntervalSinceNow } ?? 0
    }

    var highlighted: String? {
        get { lock.lock(); defer { lock.unlock() }; return lit }
        set { lock.lock(); lit = newValue; lock.unlock() }
    }

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    func report() -> String {
        lock.lock()
        defer { lock.unlock() }
        finished = true
        return (lines + [failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n")
    }
}
