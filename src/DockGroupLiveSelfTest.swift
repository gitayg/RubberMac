import AppKit

// --selftest dockgroup-live --no-dock-writes | --with-dock-writes: the real thing on this Mac's Dock, with a throwaway
// helper app (DockGroupHelper.app in livehelper/ beside the app's folder: its own Dock icon, not kept, two windows).
//
// --no-dock-writes never writes the Dock's preferences and never restarts the Dock (its md5, its kept apps and its pid
// are compared at the end). The test's own reading of where the apps are, and its own fences: how long the groups take
// to settle after the helper starts, after a slide and after it quits (what the debounce is chosen from); an auto-hidden
// Dock brought up by pushing the pointer at its edge; the fences on screen (window server, and a picture with and
// without them) over the right runs of real icons, by an independent reading, with the right names, the helper's own
// under the desktop showing, just above the strip and under the Dock's label window; held while the pointer goes up to
// them; a click on another desktop's fence (on the test's own window only) slides there and back; as the drop target,
// up with the Dock out of view and marked; a quit app's Accessibility element answering as a restarted Dock's would; what
// it all costs.
//
// --with-dock-writes then also groups the Dock for real with a grouper of the test's own (only the helper may be put in;
// its saved order and memory in scratch files): the com.apple.dock.plist file copied first, a regroup while hidden with
// the helper put in its group, the Dock back in N ms and kept out of view, the helper's minimized window still minimized,
// the fences again after the restart; the helper quit and taken off; grouping turned off and put back; then the file put
// back byte for byte (defaults import) and both md5s printed.
extension DockGrouper {
    static let helperBundleID = "local.probe.dockgroup-helper"

    static func helperURL() -> URL {
        Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("livehelper/DockGroupHelper.app")
    }

    static func liveSelfTestReport(mode: String, folder: URL? = nil) -> String {
        let writes: Bool
        switch mode {
        case "--no-dock-writes": writes = false
        case "--with-dock-writes": writes = true
        default: return "skipped: say --no-dock-writes (looks only) or --with-dock-writes (writes the Dock's preferences and restarts it)"
        }
        if let reason = DockLiveRig.skipReason() { return reason }
        guard let start = Desktops.row() else { return "skipped: the list of desktops can't be read" }
        let rig = DockLiveRig()
        let trail = rig.trail
        func say(_ line: String) { rig.say(line) }
        func check(_ ok: Bool, _ what: String) { rig.check(ok, what) }
        func pump(_ seconds: TimeInterval) { rig.pump(seconds) }
        func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
        // The picture of the fences goes to a folder of the test's own unless one is given.
        let folder = folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("dockgroup-live-pictures-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let md5Before = DockLiveRig.md5()
        let appsBefore = DockPreferences().apps()
        let dockBefore = DockProcess().pid()
        let orderBefore = try? Data(contentsOf: DockOrderStore.defaultURL), groupBefore = try? Data(contentsOf: DockGroupStore.defaultURL)
        let home = start.spaces[start.index]
        say("note: \(writes ? "WITH writes to the Dock" : "read only: nothing is written to the Dock and it isn't restarted"); "
            + "\(start.spaces.count) desktops, on number \(start.index + 1) (Space \(home)); Dock auto-hide \(DockScreenDock.autohide ? "on" : "off"); "
            + "Dock pid \(dockBefore.map(String.init) ?? "none"); Dock plist md5 \(md5Before)")

        // The Dock's preferences file, kept to put back byte for byte, before anything could change it.
        let backup = FileManager.default.temporaryDirectory.appendingPathComponent("dockgroup-live-\(getpid())-com.apple.dock.plist")
        if writes {
            do {
                try? FileManager.default.removeItem(at: backup)
                try FileManager.default.copyItem(at: DockLiveRig.plistURL, to: backup)
            } catch {
                return "FAIL: the Dock's preferences file couldn't be copied first (\(error.localizedDescription)), so nothing was written"
            }
            say("note: the Dock's preferences file copied to \(backup.path) (md5 \(md5Before))")
        }
        func putBackFile() -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
            process.arguments = ["import", "com.apple.dock", backup.path]
            try? process.run()
            process.waitUntilExit()
            return "defaults import exited \(process.terminationStatus)"
        }

        // The helper, not started yet; a watchdog that ends the test if it runs long, the pointer and the Dock put back
        let helperURL = helperURL()
        let helperPath = helperURL.resolvingSymlinksInPath().path
        // A RubberMAC running beside this one that groups the Dock would put the helper in the Dock for real (and restart
        // it), so then the helper isn't started.
        let besideGroups = Settings.dockGroupEnabled && NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .contains { $0.processIdentifier != getpid() }
        if writes && besideGroups { return "skipped: the RubberMAC running beside this test groups the Dock; quit it before --with-dock-writes" }
        let hasHelper = FileManager.default.isExecutableFile(atPath: helperURL.path + "/Contents/MacOS/DockGroupHelper") && !besideGroups
        if besideGroups { say("note: the RubberMAC running beside this test groups the Dock and would put the helper in it for real, so the helper isn't started and the checks that need it are left out") }
        if writes && !hasHelper { return "skipped: the throwaway helper isn't at \(helperURL.path), and writes need it" }
        let startedAt = Date(timeIntervalSinceNow: -2)
        let helperFolder = FileManager.default.temporaryDirectory.appendingPathComponent("dockgroup-live-helper-\(getpid())")
        try? FileManager.default.createDirectory(at: helperFolder, withIntermediateDirectories: true)
        func tell(_ command: String) { FileManager.default.createFile(atPath: helperFolder.appendingPathComponent(command).path, contents: nil) }
        let helper = Process()
        let helperPID = DockLivePID()
        let savedPointer = rig.savedPointer
        Thread.detachNewThread {
            let deadline = Date(timeIntervalSinceNow: writes ? 280 : 175)
            while !trail.isFinished {
                usleep(200_000)
                guard Date() > deadline else { continue }
                trail.add("FAIL: the test ran too long and ended itself", failed: true)
                let pid = helperPID.value
                if pid > 0 { kill(pid, SIGTERM) }
                if writes { trail.add("note: the Dock's preferences file put back: \(putBackFile()); md5 now \(DockLiveRig.md5())") }
                CGWarpMouseCursorPosition(savedPointer)
                print(trail.report())
                fflush(stdout)
                exit(2)
            }
        }
        defer {
            if helper.isRunning {
                tell("quit")
                if rig.waitFor(2, { !helper.isRunning }) == nil { helper.terminate() }
            }
            rig.putPointerBack()
        }

        // The test's own reading and fences, and each change of the groups the reading makes
        let places = DockPlaces()
        let listener = NSObject()
        var changes: [TimeInterval] = []
        var lastShape: [String]?
        func shape(_ reading: DockPlaces.Reading) -> [String] {
            let tiles = DockPreferences().apps() ?? []
            return DockGroupModel.shape(DockGroupModel.plan(tiles, apps: reading.apps, places: reading.places, spaces: reading.spaces, names: reading.names,
                                                            memory: DockGroupModel.Memory(seen: DockGroupModel.keys(tiles))).tiles)
        }
        places.listen(listener) { reading in
            let now = shape(reading)
            if now != lastShape {
                lastShape = now
                changes.append(uptime())
            }
        }
        let bar = DesktopBar()
        bar.places = places
        // Its slides told to the test, not RubberMAC's log.
        bar.move = { Desktops.move($0, via: "a click on a desktop's fence in the Dock (\($0.arrow))", report: { rig.say("note: \($0)") }) }
        bar.isEnabled = true
        defer {
            bar.isEnabled = false
            places.stopListening(listener)
        }
        let first = rig.waitFor(5) { places.latest != nil }
        let whole = rig.waitFor(6) { places.latest?.complete == true }
        say("note: the first reading of where the apps are after \(first.map { "\($0) ms" } ?? "never"), one that reached every window "
            + "after \(whole.map { "\($0) ms more" } ?? "never") (\(places.lookTimes.count) looks)")
        // How long the groups go on changing after something happens: the time of the last change, once they've been
        // the same for 3 s.
        func settle(after event: TimeInterval, _ what: String) -> Int? {
            _ = rig.waitFor(12) { uptime() - max(event, changes.last ?? 0) >= 3 }
            let after = changes.filter { $0 > event }
            let last = after.last.map { Int(($0 - event) * 1000) }
            say("note: settle: after \(what), the groups changed \(after.count) time(s), the last \(last.map { "\($0) ms" } ?? "never") after it")
            return last
        }
        var settles: [Int] = []

        var helperWindows: [UInt32] = []
        if hasHelper {
            helper.executableURL = URL(fileURLWithPath: helperURL.path + "/Contents/MacOS/DockGroupHelper")
            let height = NSScreen.screens.first?.frame.height ?? 1000
            helper.arguments = [helperFolder.path, "140", "\(Int(height * 0.55))"]
            let launched = uptime()
            do { try helper.run() } catch { say("FAIL: the helper didn't start (\(error))") }
            helperPID.value = helper.processIdentifier
            _ = rig.waitFor(5) {
                let words = (try? String(contentsOf: helperFolder.appendingPathComponent("info"), encoding: .utf8))?.split(whereSeparator: \.isWhitespace) ?? []
                helperWindows = words.compactMap { UInt32($0) }
                return helperWindows.count == 3
            }
            check(helperWindows.count == 3, "the throwaway helper is up (pid \(helper.processIdentifier))")
            let placed = rig.waitFor(8) { places.latest?.places[helperBundleID] == home }
            check(placed != nil, "the reading has the helper on the desktop showing (\(placed.map { "\($0) ms" } ?? "never") after it started)")
            if let ms = settle(after: launched, "the helper started") { settles.append(ms) }
        } else {
            say("note: no helper at \(helperURL.path): the checks that need it are left out")
        }

        // Up with the Dock
        let hides = DockScreenDock.autohide
        let up = rig.bringUp()
        if hides { check(up != nil, "the hidden Dock comes up when the pointer pushes at its edge (\(up.map { "\($0) ms" } ?? "never"))") }
        guard let strip = rig.shown() else {
            rig.check(false, "the Dock isn't in view, so the fences can't be looked at")
            return trail.report()
        }
        let ready = rig.waitFor(4) { bar.strip == strip && !bar.fences.isEmpty && bar.isUp && bar.fenceFrames.count == bar.fences.count }
        check(ready != nil, "the fences come up with the Dock (\(ready.map { "\($0) ms" } ?? "never") after it stopped): \(bar.fences.map(\.name))")
        pump(0.2)

        // An independent reading: the Dock's icons, and where each app is, read here on the main thread as Arrange reads them
        let items = DockDimDock().items()?.items ?? []
        let reading = DockArranger.liveReading()
        let running = NSWorkspace.shared.runningApplications.compactMap { app -> DockGroupModel.App? in
            guard app.activationPolicy == .regular, let url = app.bundleURL else { return nil }
            return DockGroupModel.App(bundleID: app.bundleIdentifier, path: url.resolvingSymlinksInPath().path, name: app.localizedName ?? "")
        }
        let truePlaces = reading.map { DockArrange.places($0.windows, spaces: $0.spaces) } ?? [:]
        let itemSpaces = DesktopFenceModel.spaces(of: items, apps: running, places: truePlaces)
        let kept = DesktopFenceModel.keptSection(items, keptTiles: DockPreferences().apps()?.count)
        let expected = DesktopFenceModel.fences(items, spaces: itemSpaces, names: reading?.names ?? [:], showing: Set(reading?.showing ?? []),
                                                takeIn: kept ?? 0..<0, edge: .bottom)
        say("note: the kept apps' section of the Dock: items \(kept.map { "\($0.lowerBound)…\($0.upperBound - 1)" } ?? "not told apart")")
        say("note: the Dock's \(items.count) items: " + items.indices.map { i in
            let name = items[i].path.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? (items[i].isApp ? "app" : "-")
            return "\(name)\(itemSpaces[i].map { "@\($0)" } ?? "")"
        }.joined(separator: " "))
        check(bar.fences.map(\.space) == expected.map(\.space) && bar.fences.map(\.items) == expected.map(\.items),
              "a fence over each run of one desktop's icons, as an independent reading has them: \(bar.fences.map { "\($0.name) \($0.items)" })")
        check(bar.fences.map(\.name) == expected.map(\.name) && bar.fences.allSatisfy { reading?.names[$0.space] == $0.name },
              "each by its desktop's name, as the name card names it")
        check(bar.fences.map(\.isCurrent) == bar.fences.map { $0.space == home }, "the desktop showing filled in, the others not")
        let ids = bar.panels.map { CGWindowID(truncatingIfNeeded: max(0, $0.windowNumber)) }
        let onScreen = ids.map(rig.onScreen)
        check(onScreen.count == bar.fenceFrames.count && zip(onScreen, bar.fenceFrames).allSatisfy { $0 == $1 },
              "the window server has each fence's window on screen where it should be (\(onScreen.map { $0.map { "\(Int($0.minX))…\(Int($0.maxX))" } ?? "off" }))")
        var spans: [String] = []
        let spansRight = bar.fences.indices.allSatisfy { index in
            let fence = bar.fences[index]
            guard let shownAt = onScreen[index], index < bar.layouts.count else { return false }
            let from = shownAt.minX + bar.layouts[index].from, to = shownAt.minX + bar.layouts[index].to
            let squares = fence.items.map { DockDimModel.iconSquare(of: items[$0].frame) }
            let covers = abs(from - (squares.first?.minX ?? 0)) <= 1 && abs(to - (squares.last?.maxX ?? 0)) <= 1
            let othersClear = items.indices.allSatisfy { i in
                fence.items.contains(i) || itemSpaces[i] == nil || itemSpaces[i] == fence.space
                    || DockDimModel.iconSquare(of: items[i].frame).maxX <= from || DockDimModel.iconSquare(of: items[i].frame).minX >= to
            }
            // The whole group: past either end, over icons with no window placed, the next placed icon before a gap or the
            // divider is another desktop's.
            func beyond(_ start: Int, _ step: Int) -> UInt64? {
                var i = start
                while items.indices.contains(i), items[i].isApp {
                    if let space = itemSpaces[i] { return space }
                    guard kept?.contains(i) == true else { return nil }
                    i += step
                }
                return nil
            }
            let ends = itemSpaces[fence.items.lowerBound] == fence.space && itemSpaces[fence.items.upperBound] == fence.space
                && beyond(fence.items.lowerBound - 1, -1) != fence.space && beyond(fence.items.upperBound + 1, 1) != fence.space
            spans.append("\(fence.name) \(Int(from))–\(Int(to))")
            return covers && othersClear && ends && fence.items.allSatisfy { itemSpaces[$0] == fence.space || (itemSpaces[$0] == nil && kept?.contains($0) == true) }
                && fence.items.allSatisfy { items[$0].isApp }
        }
        check(spansRight, "each fence's bracket, on screen, spans exactly its desktop's whole group of icons (with any icons with no window placed inside it), and no other desktop's icon (\(spans.joined(separator: ", ")))")
        check(bar.fenceFrames.allSatisfy { abs($0.maxY - (strip.minY - DesktopBarModel.gap)) <= 1 },
              "just above the Dock's strip (strip top \(Int(strip.minY)), fences' bottom \(bar.fenceFrames.map { Int($0.maxY) }))")
        if hasHelper, let index = items.firstIndex(where: { $0.isApp && $0.path == helperPath }) {
            let fence = bar.fences.first { $0.items.contains(index) }
            check(fence?.space == home && fence?.isCurrent == true,
                  "the helper's icon is under the desktop showing's fence (\(fence.map { "\($0.name) \($0.items)" } ?? "none"), the icon at \(index))")
        } else if hasHelper {
            check(false, "the helper's icon is in the Dock")
        }
        // Pictures: the screen where each fence is, with and without the test's windows; one with something else's window
        // over it (the desktop bar of the RubberMAC running beside this test, say) is left out.
        let front = rig.windows()
        // The RubberMAC running beside this test draws the same fences in the same places: its windows are left out of
        // both pictures, and don't count as covering the test's own.
        let others = rig.otherRubberMACWindows()
        var measured: [String] = []
        for (index, frame) in bar.fenceFrames.enumerated() where index < ids.count {
            let mine = front.firstIndex { DockLiveRig.number($0) == ids[index] } ?? Int.max
            let covered = front.prefix(max(0, min(mine, front.count))).contains { info in
                guard let bounds = DockLiveRig.bounds(info), bounds.intersects(frame), !others.contains(DockLiveRig.number(info) ?? 0),
                      ((info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) >= 0.05 else { return false }
                return !(info[kCGWindowOwnerName as String] as? String == "Dock" && bounds.width >= (rig.screens.first?.width ?? 0) - 1)
            }
            guard !covered, let plain = DockDimmer.capture(frame, excluding: ids + others), let with = DockDimmer.capture(frame, excluding: others) else {
                measured.append("\(bar.fences[index].name): covered")
                continue
            }
            let change = DockDimmer.meanDifference(DockDimmer.gray(plain), DockDimmer.gray(with), width: with.width, height: with.height,
                                                   in: CGRect(origin: .zero, size: frame.size), scale: CGFloat(with.width) / frame.width)
            measured.append("\(bar.fences[index].name) \(String(format: "%.1f", change))")
        }
        let seen = measured.filter { !$0.hasSuffix("covered") }
        check(!seen.isEmpty && seen.allSatisfy { (Double($0.split(separator: " ").last ?? "") ?? 0) > 5 },
              "and they're in the picture of the screen (mean change of 255 where each is: \(measured.joined(separator: ", ")))")
        if let union = bar.fenceFrames.reduce(nil as CGRect?, { $0?.union($1) ?? $1 }),
           let image = DockDimmer.capture(union.union(strip).insetBy(dx: -10, dy: -10), excluding: []) {
            DockDimmer.save(image, folder.appendingPathComponent("fences-here.png"))
            say("note: a picture of the fences and the Dock: \(folder.appendingPathComponent("fences-here.png").path)")
        }
        let windows = rig.windows()
        let dockWindow = windows.firstIndex { $0[kCGWindowOwnerName as String] as? String == "Dock" && ($0[kCGWindowLayer as String] as? Int ?? 0) >= 20 }
        let mineAt = ids.compactMap { id in windows.firstIndex { DockLiveRig.number($0) == id } }
        check(dockWindow != nil && mineAt.count == ids.count && mineAt.allSatisfy { $0 > dockWindow! },
              "the Dock's window, where it draws its name labels, is in front of every fence (Dock at \(dockWindow.map(String.init) ?? "-"), fences at \(mineAt), front to back)")
        check(!SwitcherSource.snapshot(of: SwitcherSource.regularApps(), recent: []).contains { $0.pid == getpid() }, "out of Alt-Tab")

        // From the Dock up to a fence: an auto-hidden Dock hides, the fences stay; a click on another desktop's fence
        let row = Desktops.row() ?? start
        if let target = bar.fences.firstIndex(where: { !$0.isCurrent && row.spaces.contains($0.space) }), target < bar.fenceFrames.count {
            let frame = bar.fenceFrames[target], label = bar.layouts[target].label
            let point = CGPoint(x: (frame.minX + label.midX).rounded(), y: (frame.minY + label.midY).rounded())
            rig.move(to: CGPoint(x: point.x, y: strip.midY))
            pump(0.3)
            rig.move(to: CGPoint(x: point.x, y: strip.minY - 2))
            pump(0.03)
            let heldAt = bar.fenceFrames
            rig.move(to: point)
            pump(0.6)
            let dockNow = rig.dock.stripFrame().map { DockDimModel.showing(strip: $0, screens: rig.screens) } ?? .hidden
            check(bar.isUp && bar.fenceFrames == heldAt, "the pointer on its way up to a fence and on it: the fences stay where they were (Dock now \(dockNow))")
            let space = bar.fences[target].space, name = bar.fences[target].name
            let clicked = uptime()
            if rig.click(at: point, mine: Set(ids)) {
                let arrived = rig.waitFor(4) { Desktops.row().map { $0.spaces[$0.index] } == space }
                check(arrived != nil, "a click on \(name)'s fence slides there (\(arrived.map { "\($0) ms" } ?? "still on Space \(Desktops.row().map { $0.spaces[$0.index] } ?? 0)"))")
                let lit = rig.waitFor(4) { bar.fences.contains { $0.space == space && $0.isCurrent } }
                check(lit != nil, "and its fence is filled in there (\(lit.map { "\($0) ms" } ?? "never"))")
                check(!NSRunningApplication.current.isActive, "RubberMAC didn't come forward")
                if let ms = settle(after: clicked, "a slide to another desktop") { settles.append(ms) }
                rig.bringUp()
                _ = rig.waitFor(3) { bar.isUp && !bar.fenceFrames.isEmpty && bar.fences.contains { $0.space == home } }
                if let back = bar.fences.firstIndex(where: { $0.space == home }), back < bar.fenceFrames.count {
                    let backFrame = bar.fenceFrames[back], backLabel = bar.layouts[back].label
                    let backPoint = CGPoint(x: (backFrame.minX + backLabel.midX).rounded(), y: (backFrame.minY + backLabel.midY).rounded())
                    if let stripNow = rig.shown() {
                        rig.move(to: CGPoint(x: backPoint.x, y: stripNow.midY))
                        pump(0.3)
                        rig.move(to: CGPoint(x: backPoint.x, y: stripNow.minY - 2))
                        pump(0.03)
                    }
                    rig.move(to: backPoint)
                    pump(0.6)
                    rig.click(at: backPoint, mine: Set(bar.panels.map { CGWindowID(truncatingIfNeeded: max(0, $0.windowNumber)) }))
                }
                var returned = rig.waitFor(4) { Desktops.row().map { $0.spaces[$0.index] } == home }
                if returned == nil, let row = Desktops.row(), let index = row.spaces.firstIndex(of: home),
                   let steps = DesktopBarModel.steps(from: row.index, to: index) {
                    // No click could be made (another window on top): back the way a click would have gone, never left elsewhere.
                    for _ in 0..<steps.count {
                        _ = bar.move(steps.direction)
                        pump(DesktopSwipe.slideTime + DesktopSwipe.gap + 0.1)
                    }
                    let slid = rig.waitFor(4) { Desktops.row().map { $0.spaces[$0.index] } == home }
                    say("note: back by the slide a click would have made, not by a click (\(slid.map { "\($0) ms" } ?? "not back"))")
                    returned = slid.map { _ in -1 }
                    check(slid != nil, "back on the first desktop, by the slide a click on its fence would have made")
                } else {
                    check(returned != nil, "a click on the first desktop's fence goes back (\(returned.map { "\($0) ms" } ?? "not back"))")
                }
            }
        } else {
            say("note: no fence of another desktop of this screen to click")
        }

        // The pointer away: the fences go with the Dock
        rig.away()
        if hides {
            let gone = rig.waitFor(3) { rig.shown() == nil && !bar.isUp }
            pump(0.3)
            check(bar.isUp == (rig.shown() != nil), "the pointer away: the fences are up exactly when the Dock is (\(gone.map { "both gone after \($0) ms" } ?? "Dock \(rig.shown() == nil ? "hidden" : "up"), fences \(bar.isUp ? "up" : "gone")"))")
        }

        // The real gate, with a dry grouper: the Dock's kept apps copied into a scratch file it writes instead, its saved
        // order and memory in scratch files, its restart stood in for, only the helper to be put in. Held while the Dock
        // is up with the pointer on it, however long; done once the pointer is away and the Dock has hidden.
        if hides, hasHelper, helper.isRunning, let real = appsBefore {
            let dryFolder = FileManager.default.temporaryDirectory.appendingPathComponent("dockgroup-live-dry-\(getpid())")
            try? FileManager.default.createDirectory(at: dryFolder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dryFolder) }
            let dryPrefs = DockPreferences(domain: dryFolder.appendingPathComponent("com.apple.dock").path)
            _ = dryPrefs.setApps(real)
            let dry = DockGrouper()
            dry.prefs = dryPrefs
            dry.order = DockOrderStore(url: dryFolder.appendingPathComponent("dock-order.plist"))
            dry.store = DockGroupStore(url: dryFolder.appendingPathComponent("dock-group.plist"))
            var standIns = 0
            dry.process = DockProcess(pid: { 1 }, quit: { _ in standIns += 1; return true }, mayQuit: { _ in true })
            dry.afterQuit = { _, _, done in done(DockGroupModel.Back(ms: 0)) }
            dry.restartedHook = {}
            dry.mayPutIn = { $0.bundleID == helperBundleID }
            dry.places = places
            dry.report = { say("note: dry grouper: \($0)") }
            rig.bringUp()
            let atDock = rig.shown().map { CGPoint(x: $0.midX.rounded(), y: $0.midY.rounded()) }
            dry.setEnabled(true)
            let began = uptime()
            if let atDock {
                while uptime() - began < DockGroupModel.settleTime + 2.5 {
                    rig.move(to: atDock)
                    pump(0.25)
                }
            }
            let heldUp = rig.shown() != nil
            check(atDock != nil && heldUp && dry.pending != nil && standIns == 0 && dryPrefs.apps().flatMap(DockArrange.data) == DockArrange.data(real),
                  "the real gate: a regroup due (\(String(format: "%.1f", uptime() - began)) s, the groups the same for \(DockGroupModel.settleTime) s) waits while the Dock is up with the pointer on it")
            rig.away()
            let hidden = rig.waitFor(3) { rig.shown() == nil && rig.dock.stripFrame().map { DockDimModel.showing(strip: $0, screens: rig.screens) == .hidden } == true }
            let hiddenAt = uptime()
            let done = rig.waitFor(4) { standIns == 1 }
            let written = dryPrefs.apps() ?? []
            check(hidden != nil && done != nil && DockGroupModel.keys(written).contains(helperBundleID),
                  "and goes ahead once the pointer is away and the Dock hidden (\(done.map { "\($0) ms" } ?? "not") after it hid, \(String(format: "%.1f", hiddenAt - began)) s in), the helper put in: \(DockGroupModel.shape(written).map { $0 == "gap" ? "|" : String($0.split(separator: ".").last ?? "") }.joined(separator: " "))")
            dry.endForPutBack()
        }

        // As the place to drop a Dock icon
        let fencesBack = rig.waitFor(4) { !bar.fences.isEmpty && bar.strip != nil }
        if fencesBack == nil { say("note: no fences to drop on (the Dock's icons not read again yet)") }
        if hides, DesktopDrop.target === bar, fencesBack != nil {
            check(bar.beginDrop(), "beginDrop with the Dock out of view")
            pump(0.4)
            let frames = bar.fenceFrames
            let rest = bar.lastShownStrip ?? strip
            let shownIDs = bar.panels.map { CGWindowID(truncatingIfNeeded: max(0, $0.windowNumber)) }
            check(!frames.isEmpty && zip(shownIDs, frames).allSatisfy { rig.onScreen($0) == $1 } && frames.allSatisfy { abs($0.maxY - (rest.minY - DesktopBarModel.gap)) <= 1 },
                  "the fences are up where they stand with the Dock in view, and the window server has them there")
            // Taken now: the fences can be read again meanwhile (the RubberMAC beside this test may restart the Dock).
            if let index = bar.fences.indices.first(where: { $0 < frames.count && $0 < bar.layouts.count }) {
                let fence = bar.fences[index]
                let label = bar.layouts[index].label
                let point = CGPoint(x: frames[index].minX + label.midX, y: frames[index].minY + label.midY)
                check(bar.dropSpace(at: point) == fence.space && bar.dropSpace(at: CGPoint(x: frames[index].midX, y: frames[index].minY - 8)) == nil,
                      "dropSpace there is \(fence.name)'s Space, and nothing just above it")
                let unmarked = DockDimmer.capture(frames[index], excluding: [])
                bar.markDrop(fence.space)
                pump(0.25)
                if let unmarked, let marked = DockDimmer.capture(frames[index], excluding: []) {
                    let change = DockDimmer.meanDifference(DockDimmer.gray(unmarked), DockDimmer.gray(marked), width: marked.width, height: marked.height,
                                                           in: CGRect(origin: .zero, size: frames[index].size), scale: CGFloat(marked.width) / frames[index].width)
                    check(change > 3, "markDrop shows on \(fence.name)'s fence on the screen (mean change \(String(format: "%.1f", change)) of 255)")
                }
            }
            pump(1)
            check(bar.isUp && bar.fenceFrames == frames, "still up a second later, the Dock hidden and the pointer away")
            bar.endDrop()
            _ = rig.waitFor(2) { !bar.isUp }
            check(!bar.isUp, "endDrop: the fences go with the Dock again")
        }

        // What a restarted Dock's old element answers, seen with the helper's: what DockItems then has to find again
        if hasHelper, helperWindows.count == 3, let window = AX.windows(of: helper.processIdentifier).first, let frame = AX.frame(of: window) {
            let element = AX.app(helper.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.2)
            var hit: AXUIElement?
            let alive = AXUIElementCopyElementAtPosition(element, Float(frame.midX), Float(frame.midY), &hit)
            let quitAt = uptime()
            tell("quit")
            _ = rig.waitFor(3) { !helper.isRunning }
            pump(0.3)
            let dead = AXUIElementCopyElementAtPosition(element, Float(frame.midX), Float(frame.midY), &hit)
            say("note: an app's Accessibility element asked what's at a point: \(alive.rawValue) while it runs, \(dead.rawValue) once it has quit "
                + "(DockItems finds the Dock again on -25202 invalid element and -25204 cannot complete)")
            check(dead == .invalidUIElement || dead == .cannotComplete, "a quit app's element answers as DockItems expects (\(dead.rawValue))")
            if let ms = settle(after: quitAt, "the helper quit") { settles.append(ms) }
        }

        let draw = bar.panels.first.map { panel -> Double in
            let begin = uptime()
            for _ in 0..<50 { panel.fence.needsDisplay = true; panel.fence.display() }
            return (uptime() - begin) * 1000 / 50
        }
        say("note: costs: a reading of where the apps are \(DockLiveRig.median(places.lookTimes)); the Dock's icons read and the fences made "
            + "\(DockLiveRig.median(bar.refreshTimes)); following the Dock, per frame \(DockLiveRig.median(bar.tickTimes)); drawing a fence "
            + "\(draw.map { String(format: "%.2f ms", $0) } ?? "-")")
        say("note: settle times measured: \(settles.map { "\($0) ms" }); grouping waits \(DockGroupModel.settleTime) s after the last change")

        if writes, hasHelper {
            writingHalf(rig: rig, places: places, bar: bar, helperURL: helperURL, helperPath: helperPath, home: home, putBackFile: putBackFile, md5Before: md5Before)
        }

        // Nothing written, when it mustn't be. If the Dock changed anyway, what the RubberMAC beside this test logged meanwhile.
        // A RubberMAC restarting the Dock logs its line only once the Dock is back and has been watched a second.
        if DockProcess().pid() != dockBefore { pump(2.5) }
        let unchanged = DockLiveRig.md5() == md5Before && DockPreferences().apps().flatMap(DockArrange.data) == appsBefore.flatMap(DockArrange.data)
            && DockProcess().pid() == dockBefore
        // What the RubberMAC beside this test logged from 10 s before the start (a restart it began then shows its line
        // only once the Dock is back).
        let stamp = ISO8601DateFormatter().string(from: startedAt.addingTimeInterval(-10))
        let regroupsBeside = ((try? String(contentsOf: logURL, encoding: .utf8)) ?? "").split(separator: "\n")
            .filter { $0.contains(" dock order: ") && String($0.prefix(20)) >= stamp }
        if !writes && !unchanged {
            say("note: the Dock's file or pid changed during the run; RubberMAC's log from 10 s before the start: \(regroupsBeside.isEmpty ? "nothing" : regroupsBeside.joined(separator: " | "))")
        }
        if !writes {
            check(unchanged || (besideGroups && !regroupsBeside.isEmpty),
                  "the Dock's preferences file is unchanged (md5 \(md5Before) before, \(DockLiveRig.md5()) after), its kept apps too, and it wasn't restarted "
                  + "(pid \(dockBefore.map(String.init) ?? "none") before, \(DockProcess().pid().map(String.init) ?? "none") after)"
                  + (unchanged ? "" : ", or every change is the RubberMAC beside this test's own regroup, logged above"))
        }
        let storesSame = (try? Data(contentsOf: DockOrderStore.defaultURL)) == orderBefore && (try? Data(contentsOf: DockGroupStore.defaultURL)) == groupBefore
        if besideGroups {
            say("note: RubberMAC's saved Dock order and grouping memory are the RubberMAC beside this test's to write; \(storesSame ? "unchanged" : "changed") during the run")
        } else {
            check(storesSame, "RubberMAC's own saved Dock order and grouping memory weren't touched")
        }
        rig.putPointerBack()
        if Desktops.row().map({ $0.spaces[$0.index] }) != home { say("note: left on another desktop; press ⌃⌘← or ⌃⌘→ to get back") }
        return trail.report()
    }

    // --with-dock-writes only. A grouper of the test's own on the real Dock, putting in only the helper.
    private static func writingHalf(rig: DockLiveRig, places: DockPlaces, bar: DesktopBar, helperURL: URL, helperPath: String, home: UInt64,
                                    putBackFile: () -> String, md5Before: String) {
        func say(_ line: String) { rig.say(line) }
        func check(_ ok: Bool, _ what: String) { rig.check(ok, what) }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("dockgroup-live-stores-\(getpid())")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dockgroup-live-helper2-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: helperURL.path + "/Contents/MacOS/DockGroupHelper")
        helper.arguments = [folder.path, "160", "\(Int((NSScreen.screens.first?.frame.height ?? 1000) * 0.5))"]
        defer {
            if helper.isRunning {
                FileManager.default.createFile(atPath: folder.appendingPathComponent("quit").path, contents: nil)
                if rig.waitFor(2, { !helper.isRunning }) == nil { helper.terminate() }
            }
        }
        do { try helper.run() } catch { return check(false, "the helper didn't start again (\(error))") }
        _ = rig.waitFor(5) { FileManager.default.fileExists(atPath: folder.appendingPathComponent("info").path) }
        _ = rig.waitFor(8) { places.latest?.places[helperBundleID] == home }
        FileManager.default.createFile(atPath: folder.appendingPathComponent("minimize").path, contents: nil)
        let minimized = rig.waitFor(3) { AX.windows(of: helper.processIdentifier).contains { AX.bool($0, kAXMinimizedAttribute) == true } }
        check(minimized != nil, "the helper's second window is minimized")

        var lines: [String] = []
        let grouper = DockGrouper()
        grouper.order = DockOrderStore(url: scratch.appendingPathComponent("dock-order.plist"))
        grouper.store = DockGroupStore(url: scratch.appendingPathComponent("dock-group.plist"))
        grouper.places = places
        grouper.report = { lines.append($0); rig.say("note: grouper: \($0)") }
        grouper.mayPutIn = { $0.bundleID == helperBundleID }
        let original = DockPreferences().apps() ?? []
        rig.away()
        grouper.setEnabled(true)
        let regrouped = rig.waitFor(30) { grouper.restarts >= 1 && !grouper.restarting }
        let after = DockPreferences().apps() ?? []
        check(regrouped != nil && DockGroupModel.keys(after).contains(helperBundleID),
              "a regroup while hidden puts the helper in the Dock (\(regrouped.map { "\($0) ms after grouping began" } ?? "none within 30 s"))")
        check(grouper.lastBack?.ms != nil, "the Dock back in \(grouper.lastBack?.ms.map(String.init) ?? "-") ms")
        check(grouper.lastBack?.ms != nil && grouper.lastBack?.showedAfter == nil, "and it stayed out of view while it came back (\(lines.last ?? "none"))")
        check(lines.last?.hasPrefix("dock order: grouped by desktop (") == true && lines.last?.contains(" while hidden") == true, "one line in the log (\(lines.last ?? "none"))")
        say("note: the Dock's kept apps now: \(DockGroupModel.shape(after).joined(separator: " "))")
        check(AX.windows(of: helper.processIdentifier).contains { AX.bool($0, kAXMinimizedAttribute) == true },
              "the helper's minimized window is still minimized after the restart")
        DockItems.refresh()
        rig.bringUp()
        let fenced = rig.waitFor(5) {
            guard let items = DockDimDock().items()?.items, let index = items.firstIndex(where: { $0.isApp && $0.path == helperPath }) else { return false }
            return bar.isUp && bar.fences.contains { $0.items.contains(index) && $0.space == home }
        }
        check(fenced != nil, "after the restart the fences are back, the helper's under the desktop showing (\(fenced.map { "\($0) ms" } ?? "not seen"))")
        rig.away()

        FileManager.default.createFile(atPath: folder.appendingPathComponent("quit").path, contents: nil)
        _ = rig.waitFor(3) { !helper.isRunning }
        let removed = rig.waitFor(40) { grouper.restarts >= 2 && !grouper.restarting }
        check(removed != nil && !DockGroupModel.keys(DockPreferences().apps() ?? []).contains(helperBundleID),
              "the helper quit: taken off again at the next regroup (\(lines.last ?? "none"))")
        grouper.setEnabled(false)
        let restored = rig.waitFor(40) { grouper.mode == .off && !grouper.restarting }
        check(restored != nil && DockGroupModel.shape(DockPreferences().apps() ?? []) == DockGroupModel.shape(original),
              "turned off: put back as it was (\(lines.last ?? "none"))")
        rig.pump(3)
        say("note: the Dock's preferences file put back: \(putBackFile())")
        let md5After = DockLiveRig.md5()
        check(md5After == md5Before, "the Dock's preferences file byte for byte as it was: md5 \(md5Before) before, \(md5After) after")
        try? FileManager.default.removeItem(at: scratch)
    }
}
