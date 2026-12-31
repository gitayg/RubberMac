import AppKit
import Carbon.HIToolbox

// --selftest windowtiles-live [folder]: the real thing on the main screen, with a scratch app of its own open twice. Its
// windows are arranged through Accessibility into a grid, again (nothing may move), after two were dragged onto each
// other's tiles, into fewer tiles than windows, with one that won't shrink and one of a fixed size, by ⌃⌘T through the
// handler, and while one of the two copies hangs. Each time the front app and the order of every window must stay the
// same, and no window but its own may move. Changes no setting and posts no key. Puts windows on the screen, so it waits
// for an idle, ordinary desktop.
enum WindowTilesLiveSelfTest {
    static func report() -> String {
        guard AX.isTrusted else { return "skipped: accessibility not trusted" }
        guard (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true else {
            return "skipped: the screen is locked"
        }
        if let spaces = SpaceWindows.spaces(), !spaces.current.isDisjoint(with: spaces.fullScreen) {
            return "skipped: a full-screen app's desktop is showing; switch to an ordinary desktop and run again"
        }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle >= 20 else { return "skipped: the Mac was in use \(Int(idle)) s ago; run it after 20 s without typing or the mouse" }

        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let run = Run()
        run.start()
        run.cleanUp()
        return (run.lines + [run.failures == 0 ? "PASS" : "FAIL: \(run.failures) failed"]).joined(separator: "\n")
    }

    private final class Run {
        typealias Listed = WindowTilesPlan.Seen
        // A copy of the scratch app, its folder and what its windows' titles start with.
        struct Copy {
            let app: NSRunningApplication
            let folder: URL
            let name: String
            var pid: pid_t { app.processIdentifier }
        }

        var lines: [String] = []
        var failures = 0
        let fm = FileManager.default
        let folder: URL
        let app: URL
        let screens = WindowTileScreen.connected()
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let stored = WindowTilesSelfTest.settings()
        var copies: [Copy] = []

        var area: ScreenArea { screens[0].area }

        init() {
            let args = CommandLine.arguments
            let base = args.firstIndex(of: "windowtiles-live").flatMap { $0 + 1 < args.count ? URL(fileURLWithPath: args[$0 + 1]) : nil } ?? fm.temporaryDirectory
            folder = base.appendingPathComponent("windowtiles-live-\(UUID().uuidString.prefix(6))")
            app = folder.appendingPathComponent("\(WindowTilesScratch.name).app")
        }

        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }

        func note(_ text: String) { lines.append("note: \(text)") }

        func pump(_ seconds: TimeInterval) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

        // Milliseconds until the condition held, nil if it didn't in time.
        func waitFor(_ seconds: TimeInterval, _ condition: () -> Bool) -> Int? {
            let start = Date()
            while -start.timeIntervalSinceNow < seconds {
                if condition() { return Int(-start.timeIntervalSinceNow * 1000) }
                pump(0.02)
            }
            return nil
        }

        func text(_ rect: CGRect?) -> String { WindowTilesSelfTest.text(rect) }

        // Every ordinary-level window on screen, front to back, as the window server has it.
        func listed() -> [Listed] {
            WindowTilesPlan.seen(CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
        }

        // The scratch app's windows by title, which are the test's own; never a window of yours.
        func windows(_ copy: Copy) -> [String: AXUIElement] {
            Dictionary(AX.windows(of: copy.pid).compactMap { window in AX.string(window, kAXTitleAttribute).map { ($0, window) } }, uniquingKeysWith: { first, _ in first })
        }

        func frames(_ copy: Copy) -> [String: CGRect] { windows(copy).compactMapValues(AX.frame) }

        func press(_ grid: SnapGrid, _ copies: [Copy]) -> WindowTilesOutcome {
            nonisolated(unsafe) var outcome: WindowTilesOutcome?
            let areas = screens.map(\.area), apps = copies.map { WindowResetMover.App(pid: $0.pid, name: WindowTilesScratch.name) }
            DispatchQueue.global(qos: .userInitiated).async {
                let done = WindowTilesMover.arrange(on: 0, of: areas, grid: grid, apps: apps)
                DispatchQueue.main.async { outcome = done }
            }
            _ = waitFor(30) { outcome != nil }
            return outcome ?? WindowTilesOutcome()
        }

        // Presses, and checks what must hold after any press: the front app, the order of all windows, and yours unmoved.
        func pressed(_ what: String, _ grid: SnapGrid, _ copies: [Copy], arranged: Int) -> WindowTilesOutcome {
            let before = listed(), began = Date()
            let outcome = press(grid, copies)
            let took = Int(-began.timeIntervalSinceNow * 1000)
            pump(0.3)
            let after = listed(), mine = Set(copies.map(\.pid))
            check(outcome.arranged == arranged && outcome.stuck.isEmpty && outcome.silent.isEmpty, "\(what), \(grid.columns) × \(grid.rows): \(outcome.note), in \(took) ms")
            check(after.map(\.id) == before.map(\.id) && NSWorkspace.shared.frontmostApplication?.processIdentifier == front,
                  "the front app and the order of all \(after.count) windows on screen stay the same")
            check(after.filter { !mine.contains($0.pid) } == before.filter { !mine.contains($0.pid) }, "and no other window moved")
            return outcome
        }

        func start() {
            guard !screens.isEmpty else { return check(false, "a screen") }
            let began = Date()
            if let problem = WindowTilesScratch.build(app) { return check(false, "build the scratch app: \(problem)") }
            check(true, "built the scratch app with swiftc in \(Int(-began.timeIntervalSinceNow)) s")

            let at = area.visible.origin
            func place(_ kind: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> String {
                "\(kind) \(at.x + x) \(at.y + y) \(width) \(height)"
            }
            guard let first = open("First", [place("plain", 20, 20, 500, 320), place("plain", 60, 50, 520, 340), place("plain", 100, 80, 640, 400),
                                             place("plain", 420, 200, 560, 360), place("plain", 500, 260, 700, 420),
                                             place("panel", 200, 120, 240, 160), place("minimized", 140, 140, 480, 300)], showing: 6) else { return }
            waitForDock(first)
            gridChecks(first)
            guard let second = open("Second", [place("big", 80, 60, 760, 540), place("fixed", 160, 100, 300, 200)], showing: 2) else { return }
            sizeChecks(first, second)
            keyChecks(first)
            hangChecks(first, second)
        }

        // A RubberMAC that's running puts the new app in its Dock group, which restarts the Dock, and macOS then brings
        // minimized windows back. That's let happen first, and the window is minimized again.
        func waitForDock(_ copy: Copy) {
            func dock() -> pid_t? { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier }
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").filter { $0.processIdentifier != getpid() }
            let before = dock()
            guard !others.isEmpty, waitFor(12, { dock().map { $0 != before } == true }) != nil else { return }
            pump(1.5)
            guard let window = windows(copy)["\(copy.name) 7"], AX.bool(window, kAXMinimizedAttribute) == false else { return }
            AX.setMinimized(window, true)
            _ = waitFor(5) { listed().filter { $0.pid == copy.pid }.count == 6 }
            note("the Dock restarted to group the new app and brought its minimized window back; minimized again")
            pump(1)
        }

        // Opened without coming to the front, once its windows show.
        func open(_ name: String, _ windows: [String], showing: Int) -> Copy? {
            let folder = folder.appendingPathComponent(name)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try? windows.joined(separator: "\n").write(to: folder.appendingPathComponent("windows"), atomically: true, encoding: .utf8)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.createsNewApplicationInstance = true
            config.arguments = ["--folder", folder.path, "--parent", "\(getpid())", "--name", name]
            var launched: NSRunningApplication?
            var failure: Error?
            NSWorkspace.shared.openApplication(at: app, configuration: config) { app, error in
                DispatchQueue.main.async { launched = app; failure = error }
            }
            guard waitFor(15, { launched != nil || failure != nil }) != nil, let launched else {
                check(false, "open the scratch app (\(failure.map { "error \(($0 as NSError).code)" } ?? "no answer in 15 s"))")
                return nil
            }
            let copy = Copy(app: launched, folder: folder, name: name)
            copies.append(copy)
            let up = waitFor(20) { self.windows(copy).count == windows.count && listed().filter { $0.pid == copy.pid }.count == showing }
            check(up != nil, "its \(name.lowercased()) copy has its \(windows.count) windows up")
            pump(0.5)
            return up == nil ? nil : copy
        }

        func plain(_ copy: Copy) -> [String] { (1...5).map { "\(copy.name) \($0)" } }

        func gridChecks(_ copy: Copy) {
            let six = SnapGrid(columns: 3, rows: 2), tiles = WindowTilesPlan.tiles(area, six), names = plain(copy)
            let others = ["\(copy.name) 6", "\(copy.name) 7"], untouched = frames(copy).filter { others.contains($0.key) }
            _ = pressed("five windows", six, [copy], arranged: 5)
            let placed = frames(copy)
            check(Set(names.compactMap { name in tiles.firstIndex { $0 == placed[name] } }).count == 5, "each fills a tile of its own to the point: "
                  + names.map { text(placed[$0]) }.joined(separator: " | "))
            check(placed.filter { others.contains($0.key) } == untouched, "its panel and its minimized window stay as they were")
            _ = pressed("again", six, [copy], arranged: 5)
            check(frames(copy) == placed, "nothing moved")

            let elements = windows(copy)
            guard let one = elements[names[0]], let two = elements[names[1]], let a = placed[names[0]], let b = placed[names[1]] else { return check(false, "two windows to swap") }
            AX.setFrame(one, b.offsetBy(dx: 25, dy: 15))
            AX.setFrame(two, a.offsetBy(dx: 25, dy: 15))
            _ = pressed("two dragged onto each other's tiles", six, [copy], arranged: 5)
            let swapped = frames(copy)
            check(swapped[names[0]] == b && swapped[names[1]] == a && names.dropFirst(2).allSatisfy { swapped[$0] == placed[$0] }, "those two swapped and the rest stayed")

            let two2 = SnapGrid(columns: 2, rows: 1), halves = WindowTilesPlan.tiles(area, two2)
            _ = pressed("five windows in two tiles", two2, [copy], arranged: 5)
            // Read from the window server, which has them front to back.
            let panel = untouched[others[0]]
            let shared = listed().filter { $0.pid == copy.pid && $0.frame != panel }.map { window in halves.firstIndex(of: window.frame) ?? -1 }
            check(Set(shared.prefix(2)) == [0, 1] && [2, 3].contains(shared.filter { $0 == 0 }.count) && !shared.contains(-1),
                  "the front two have a tile each, the rest are behind them, front to back in tiles \(shared.map { "\($0 + 1)" }.joined(separator: ", "))")
        }

        func sizeChecks(_ first: Copy, _ second: Copy) {
            let eight = SnapGrid(columns: 4, rows: 2), tiles = WindowTilesPlan.tiles(area, eight), visible = area.visible
            let outcome = pressed("both copies", eight, [first, second], arranged: 7)
            let placed = frames(second), big = placed["\(second.name) 1"], fixed = placed["\(second.name) 2"]
            let tooBig = tiles[0].width < WindowTilesScratch.smallest.width || tiles[0].height < WindowTilesScratch.smallest.height
            check(outcome.tooBig.count == (tooBig ? 1 : 0) && big.map { visible.contains($0) } == true,
                  "the one that won't go under \(Int(WindowTilesScratch.smallest.width)) × \(Int(WindowTilesScratch.smallest.height)) stays all on the screen: \(text(big))")
            check(fixed.map { fixed in fixed.width == 300 && tiles.contains { $0.origin == fixed.origin } } == true, "the fixed one keeps its size, at a tile's top left: \(text(fixed))")
            let all = [frames(first), placed]
            _ = pressed("both again", eight, [first, second], arranged: 7)
            check([frames(first), frames(second)] == all, "nothing moved")
        }

        // ⌃⌘T with this screen's own grid, handed to the handler: a posted key wouldn't reach a tap.
        func keyChecks(_ copy: Copy) {
            let tiles = WindowTiles(), screen = screens[0]
            var reports: [String] = []
            tiles.system.pointer = { [area] in CGPoint(x: area.frame.midX, y: area.frame.midY) }
            tiles.system.apps = { [WindowResetMover.App(pid: copy.pid, name: WindowTilesScratch.name)] }
            tiles.system.report = { reports.append($0) }
            tiles.keys.frontmost = { nil }
            tiles.keys.isEnabled = true
            let swallowed = WindowTilesKeySelfTest.event(tiles.keys, true, Modifiers.control | Modifiers.command) == nil
                && WindowTilesKeySelfTest.event(tiles.keys, false, 0) == nil
            let done = waitFor(15) { !reports.isEmpty }
            check(swallowed && tiles.notes[screen.id] == "Arranged 5 windows", "⌃⌘T with the pointer on this screen: \(tiles.notes[screen.id] ?? "nothing"), after \(done ?? -1) ms; the log would say: \(reports.first ?? "")")
        }

        func hangChecks(_ first: Copy, _ second: Copy) {
            let eight = SnapGrid(columns: 4, rows: 2), tiles = WindowTilesPlan.tiles(area, eight)
            _ = press(SnapGrid(columns: 2, rows: 1), [first])
            pump(0.3)
            let hang = second.folder.appendingPathComponent("hang")
            try? "8".write(to: hang, atomically: true, encoding: .utf8)
            guard waitFor(5, { !fm.fileExists(atPath: hang.path) }) != nil else { return check(false, "the second copy hangs when told to") }
            let began = Date()
            nonisolated(unsafe) var outcome: WindowTilesOutcome?
            let areas = screens.map(\.area), apps = [second, first].map { WindowResetMover.App(pid: $0.pid, name: WindowTilesScratch.name) }
            DispatchQueue.global(qos: .userInitiated).async {
                let done = WindowTilesMover.arrange(on: 0, of: areas, grid: eight, apps: apps)
                DispatchQueue.main.async { outcome = done }
            }
            // From the window server, which answers whatever the apps do.
            let arrived = waitFor(6) { listed().filter { $0.pid == first.pid && tiles.contains($0.frame) }.count == 5 }
            check(arrived.map { $0 < 2500 } == true, "with the other copy hung, these five are in their tiles after \(arrived.map { "\($0) ms" } ?? "over 6 s")")
            _ = waitFor(10) { outcome != nil }
            check(outcome?.arranged == 5 && outcome?.silent.isEmpty == false && -began.timeIntervalSinceNow < 5,
                  "and the press is over in \(Int(-began.timeIntervalSinceNow * 1000)) ms: \(outcome?.note ?? "not over")")
        }

        func cleanUp() {
            copies.forEach { $0.app.forceTerminate() }
            _ = waitFor(5) { copies.allSatisfy { kill($0.pid, 0) != 0 } }
            _ = WindowResetScratchApp.run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", ["-u", app.path])
            let places = WindowResetSavedFrames.realPlaces()
            try? fm.removeItem(at: places.savedState.appendingPathComponent("\(WindowTilesScratch.bundleID).savedState"))
            _ = WindowResetForget.Steps.defaults(["delete", WindowTilesScratch.bundleID])
            try? fm.removeItem(at: folder)
            check(copies.allSatisfy { kill($0.pid, 0) != 0 } && !fm.fileExists(atPath: folder.path), "cleaned up: both copies quit and their folder is gone")
            let after = WindowTilesSelfTest.settings()
            check(stored?.isEqual(after) ?? (after == nil), "no stored setting changed")
        }
    }
}
