import AppKit

// Part of --selftest dockgroup: two copies of one app running, as on 2026-11-21 (Claude twice, with --user-data-dir
// Claude and Claude-Teams), on the user's own Dock. Whether the planner can ever write more tiles of such an app than the
// Dock keeps: planning alone with 0, 1, 2 and 4 tiles of it kept and two or three copies running, round after round;
// the grouper regroup after regroup; and, with a folder of fixtures (the Dock's preferences file and RubberMAC's
// dock-order.plist and dock-group.plist exactly as they were left), the next regroup on that Dock. Then a copy kept by
// hand between regroups named in the log, the guard rail with a broken planner, the gate's wait for a still pointer,
// how a restart that came into view is told, and the fences over a desktop's group with copies of an app in it. Only
// scratch files are written.
extension DockGrouper {
    static func twinsChecks(_ check: (Bool, String) -> Void, note: (String) -> Void, fixtures: URL?) {
        typealias M = DockGroupModel
        typealias Tile = DockArrange.Tile
        let claude = "com.anthropic.claudefordesktop"
        var guid = 58_739_518
        func tile(_ id: String, _ label: String, _ path: String) -> Tile {
            guid += 1
            return ["GUID": guid, "tile-type": "file-tile",
                    "tile-data": ["bundle-identifier": id, "file-label": label, "file-type": 41, "dock-extra": false,
                                  "file-data": ["_CFURLString": URL(fileURLWithPath: path, isDirectory: true).absoluteString,
                                                "_CFURLStringType": 15] as [String: Any]] as [String: Any]]
        }
        func gap() -> Tile { ["tile-type": "small-spacer-tile", "tile-data": [String: Any]()] }
        func app(_ id: String, _ name: String, _ path: String) -> M.App { M.App(bundleID: id, path: path, name: name) }
        func count(_ tiles: [Tile], _ id: String) -> Int { M.keys(tiles).filter { $0 == id }.count }
        func claudeTile() -> Tile { tile(claude, "Claude", "/Applications/Claude.app") }

        // The user's own Dock before grouping began (dock-before-grouping-20261121-073042.plist), and what was open
        let apps: [(String, String, String)] = [
            ("com.microsoft.Outlook", "Microsoft Outlook", "/Applications/Microsoft Outlook.app"),
            ("com.microsoft.teams2", "Microsoft Teams", "/Applications/Microsoft Teams.app"),
            ("com.microsoft.Powerpoint", "Microsoft PowerPoint", "/Applications/Microsoft PowerPoint.app"),
            ("com.google.Chrome", "Google Chrome", "/Applications/Google Chrome.app"),
            ("com.opswat.gears.opswatclientui", "MetaDefender Endpoint", "/Applications/OPSWAT GEARS Client/MetaDefender Endpoint.app"),
            ("com.apple.Terminal", "Terminal", "/System/Applications/Utilities/Terminal.app"),
            ("com.microsoft.Excel", "Microsoft Excel", "/Applications/Microsoft Excel.app")]
        func userDock(claudes: Int) -> [Tile] {
            apps.map { tile($0.0, $0.1, $0.2) } + [gap()] + (0..<claudes).map { _ in claudeTile() }
                + [gap(), tile("xyz.chatboxapp.app", "Chatbox", "/Users/me/Applications/Chatbox.app"),
                   tile("com.apple.apps.launcher", "Apps", "/System/Applications/Apps.app")]
        }
        func open(claudes: Int) -> [M.App] {
            apps.map { app($0.0, $0.1, $0.2) }
                + [app("xyz.chatboxapp.app", "Chatbox", "/Users/me/Applications/Chatbox.app"),
                   app("com.electron.dockerdesktop", "Docker Desktop", "/Applications/Docker.app/Contents/MacOS/Docker Desktop.app"),
                   app("com.openai.codex", "ChatGPT", "/Applications/ChatGPT.app"),
                   app("com.apple.MobileSMS", "Messages", "/System/Applications/Messages.app")]
                + (0..<claudes).map { _ in app(claude, "Claude", "/Applications/Claude.app") }
        }
        let spaces: [UInt64] = [4, 5]
        let names: [UInt64: String] = [4: "Desktop 1", 5: "Personal"]
        var places: [String: UInt64] = Dictionary(uniqueKeysWithValues: (apps.map(\.0) + ["xyz.chatboxapp.app", "com.electron.dockerdesktop"]).map { ($0, UInt64(4)) })
        places[claude] = 5
        places["com.openai.codex"] = 5

        // Planning alone: N tiles of Claude kept, two or three copies running, five rounds, Claude's windows moving
        var results: [String] = []
        var proven = true
        for kept in [0, 1, 2, 4] {
            for copies in [2, 3] {
                var tiles = userDock(claudes: kept)
                var memory = M.Memory(seen: M.keys(tiles))
                var seen: [Int] = []
                for round in 0..<5 {
                    var moved = places
                    moved[claude] = round % 2 == 0 ? 5 : 4
                    let plan = M.plan(tiles, apps: open(claudes: copies), places: moved, spaces: spaces, names: names, memory: memory)
                    var next = plan.memory
                    next.seen = M.keys(plan.tiles)
                    let again = M.plan(plan.tiles, apps: open(claudes: copies), places: moved, spaces: spaces, names: names, memory: next)
                    proven = proven && M.shape(again.tiles) == M.shape(plan.tiles) && M.refusal(plan, current: tiles) == nil
                        && M.keys(plan.tiles).count <= M.keys(tiles).count + plan.putIn.count
                    tiles = plan.tiles
                    memory = next
                    seen.append(count(tiles, claude))
                }
                proven = proven && seen.allSatisfy { $0 == max(kept, 1) }
                results.append("\(kept) kept, \(copies) open: \(seen)")
            }
        }
        check(proven, "the planner never writes more tiles of an app than the Dock keeps (one, if it keeps none and it's open), however many copies "
              + "of it are open, round after round, planning its own output again changes nothing, and the guard rail never has to refuse it (\(results.joined(separator: "; ")))")

        // The grouper, regroup after regroup, on a scratch file: Claude kept once and four times, two copies open
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dockgroup-twins-\(getpid())")
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var time: TimeInterval = 1000
        func grouper(_ name: String, dock: [Tile], told: @escaping (String) -> Void) -> (DockGrouper, DockPreferences) {
            let prefs = DockPreferences(domain: folder.appendingPathComponent("\(name)-com.apple.dock").path)
            _ = prefs.setApps(dock)
            let grouper = DockGrouper()
            grouper.prefs = prefs
            grouper.order = DockOrderStore(url: folder.appendingPathComponent("\(name)-dock-order.plist"))
            grouper.store = DockGroupStore(url: folder.appendingPathComponent("\(name)-dock-group.plist"))
            grouper.process = DockProcess(pid: { 4242 }, quit: { _ in true }, mayQuit: { _ in true })
            grouper.usesTimers = false
            grouper.gate = { M.Gate() }
            grouper.restartedHook = {}
            grouper.trusted = { true }
            grouper.clock = { time }
            grouper.report = told
            grouper.afterQuit = { _, _, done in done(M.Back(ms: 105)) }
            return (grouper, prefs)
        }
        func reading(claudes: Int) -> DockPlaces.Reading {
            DockPlaces.Reading(apps: open(claudes: claudes), places: places, spaces: spaces, names: names, showing: [4])
        }
        for kept in [1, 4] {
            var told: [String] = []
            let (group, prefs) = grouper("day\(kept)", dock: userDock(claudes: kept), told: { told.append($0) })
            group.setEnabled(true)
            var history: [Int] = []
            for step in 0..<6 {
                if step == 2 { places[claude] = 4 }
                if step == 3 { places[claude] = 5 }
                if step == 4 { places["com.openai.codex"] = nil }
                if step == 5 { places["com.openai.codex"] = 5 }
                group.heard(reading(claudes: 2))
                group.check()
                time += 11
                group.attempt()
                history.append(count(prefs.apps() ?? [], claude))
            }
            check(history.allSatisfy { $0 == kept } && group.restarts >= 4 && !told.contains { $0.contains("not regrouped") },
                  "the grouper with Claude kept \(kept) time(s) and two copies open: \(group.restarts) regroups, Claude \(kept) time(s) in the Dock after each (\(history))")
        }

        // The Dock exactly as it was left: what the next regroup writes there
        if let fixtures {
            let plistURL = fixtures.appendingPathComponent("com.apple.dock.plist")
            if let data = try? Data(contentsOf: plistURL), let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let left = plist["persistent-apps"] as? [Tile] {
                var told: [String] = []
                let (repair, repairPrefs) = grouper("left", dock: left, told: { told.append($0) })
                try? FileManager.default.copyItem(at: fixtures.appendingPathComponent("dock-order.plist"), to: repair.order.url)
                try? FileManager.default.copyItem(at: fixtures.appendingPathComponent("dock-group.plist"), to: repair.store.url)
                repair.setEnabled(true)
                for round in 0..<3 {
                    places[claude] = round == 0 ? 4 : 5
                    places["com.openai.codex"] = round == 2 ? nil : 5
                    repair.heard(reading(claudes: 2))
                    time += 11
                    repair.attempt()
                }
                places["com.openai.codex"] = 5
                let after = repairPrefs.apps() ?? []
                note("note: the Dock as it was left: \(M.keys(left).count) kept apps, Claude \(count(left, claude)) times; after "
                     + "\(repair.restarts) regroup(s) on a copy of it: \(M.keys(after).count) kept apps, Claude \(count(after, claude)) times; "
                     + "the log: \(told.last ?? "nothing")")
                check(count(left, claude) == 4 && count(after, claude) == 4 && M.keys(after).count == M.keys(left).count && repair.restarts == 3
                      && !told.contains { $0.contains("not regrouped") },
                      "on a copy of the Dock as it was left (Claude 4 times, two copies open), three regroups (Claude's windows moved and back, ChatGPT's gone) write Claude 4 times again, never more")
            } else {
                check(false, "the fixture \(plistURL.path) reads")
            }
        } else {
            note("note: no fixtures given, so the Dock as it was left isn't checked")
        }

        // A copy kept by hand between two regroups is named in the next regroup's line
        var handTold: [String] = []
        let (hand, handPrefs) = grouper("hand", dock: userDock(claudes: 1), told: { handTold.append($0) })
        hand.setEnabled(true)
        hand.heard(reading(claudes: 2))
        time += 11
        hand.attempt()
        _ = handPrefs.setApps((handPrefs.apps() ?? []) + [claudeTile()])
        hand.check()
        places["com.openai.codex"] = nil
        hand.heard(reading(claudes: 2))
        time += 11
        hand.attempt()
        places["com.openai.codex"] = 5
        check(handTold.last?.contains("Claude kept by hand") == true && count(handPrefs.apps() ?? [], claude) == 2,
              "Claude kept a second time by hand between regroups: the next regroup keeps both and says so (\(handTold.last ?? "nothing"))")

        // The guard rail: a planner that writes Claude twice, or one app more, is refused before anything's written
        for (what, broken) in [("Claude twice", { (plan: inout M.Plan) in plan.tiles.append(claudeTile()) }),
                               ("an app nobody put in", { (plan: inout M.Plan) in plan.tiles.append(tile("com.example.extra", "Extra", "/Applications/Extra.app")) }),
                               ("Claude in Chatbox's place", { (plan: inout M.Plan) in
                                   plan.tiles = plan.tiles.map { M.key($0) == "xyz.chatboxapp.app" ? claudeTile() : $0 } })]
                                   as [(String, (inout M.Plan) -> Void)] {
            var told: [String] = []
            let (guarded, guardedPrefs) = grouper("guard-\(what.count)", dock: userDock(claudes: 1), told: { told.append($0) })
            guarded.planner = { tiles, reading, memory in
                var plan = M.plan(tiles, apps: reading.apps, places: reading.places, spaces: reading.spaces, names: reading.names, memory: memory)
                broken(&plan)
                return plan
            }
            let before = DockArrange.data(guardedPrefs.apps() ?? [])
            guarded.setEnabled(true)
            guarded.heard(reading(claudes: 2))
            time += 11
            guarded.attempt()
            let refusals = told.filter { $0.hasPrefix("dock order: not regrouped: ") }.count
            guarded.attempt()
            guarded.heard(reading(claudes: 2))
            time += 11
            guarded.attempt()
            let why = what.hasPrefix("Claude in") ? "Claude would be in the Dock 2 times, where it's 1 now" : "where the Dock keeps"
            check(guarded.restarts == 0 && DockArrange.data(guardedPrefs.apps() ?? []) == before && refusals == 1 && told.last?.contains(why) == true
                  && told.filter { $0.hasPrefix("dock order: not regrouped: ") }.count == 1,
                  "a broken planner writing \(what): not regrouped, the Dock left as it was, said once and not tried again (\(told.last ?? "nothing"))")
        }

        // A reading that didn't reach the windows on another desktop (on Personal, a fresh look hasn't found Desktop 1's yet)
        let serverWindows = [SpaceWindows.Window(id: 1, pid: 10, spaces: [4], isOnScreen: false), SpaceWindows.Window(id: 2, pid: 11, spaces: [4], isOnScreen: false),
                             SpaceWindows.Window(id: 3, pid: 12, spaces: [5], isOnScreen: true), SpaceWindows.Window(id: 4, pid: 13, spaces: [4], isOnScreen: false)]
        let pids: [pid_t: String?] = [10: "com.microsoft.Outlook", 11: "com.microsoft.teams2", 12: claude, 13: "com.microsoft.Excel"]
        let missing = DockPlaces.unresolved(serverWindows, showing: [5], listed: [2], unread: [], bundles: pids, orderedIn: { $0 != 4 })
        check(missing == ["com.microsoft.Outlook"],
              "unreached: a window the window server has on a desktop not showing, ordered in, that the reading didn't list; not one it listed, one on the desktop showing, nor a minimized one (\(missing.sorted()))")
        let earlier = reading(claudes: 2)
        var fresh = earlier
        fresh.places["com.microsoft.Outlook"] = nil
        fresh.places["com.microsoft.Excel"] = nil
        let mergedReading = DockPlaces.merged(fresh, previous: earlier, unresolved: missing)
        check(mergedReading.places["com.microsoft.Outlook"] == 4 && mergedReading.places["com.microsoft.Excel"] == nil && !mergedReading.complete
              && DockPlaces.merged(earlier, previous: nil, unresolved: []).complete,
              "a reading that didn't reach Outlook's window keeps Outlook on Desktop 1 and is marked incomplete; Excel, whose window was reached gone, loses its place")
        var waitTold: [String] = []
        let (waiting, waitingPrefs) = grouper("incomplete", dock: userDock(claudes: 1), told: { waitTold.append($0) })
        waiting.setEnabled(true)
        var partial = reading(claudes: 2)
        for id in apps.map(\.0) + ["xyz.chatboxapp.app", "com.electron.dockerdesktop"] { partial.places[id] = nil }
        partial.complete = false
        let before = DockArrange.data(waitingPrefs.apps() ?? [])
        waiting.heard(partial)
        time += 11
        waiting.attempt()
        let heldOff = waiting.pending == nil && waiting.restarts == 0 && DockArrange.data(waitingPrefs.apps() ?? []) == before
        waiting.heard(reading(claudes: 2))
        check(heldOff && waiting.pending != nil,
              "no regroup on an incomplete reading (Desktop 1's apps unreached would have gone to No Window Open); one waits once a complete reading comes")

        // An app too busy to list its windows in time, on the desktop showing (PowerPoint and Word on a loaded Mac, 2026-11-22):
        // it keeps its place and the reading is incomplete; one whose windows are really gone still loses its place
        let busyWindows = [SpaceWindows.Window(id: 21, pid: 20, spaces: [4], isOnScreen: true), SpaceWindows.Window(id: 22, pid: 20, spaces: [4], isOnScreen: true),
                           SpaceWindows.Window(id: 23, pid: 21, spaces: [4], isOnScreen: false), SpaceWindows.Window(id: 24, pid: 22, spaces: [4], isOnScreen: true)]
        let busyPids: [pid_t: String?] = [20: "com.microsoft.Powerpoint", 21: "com.microsoft.Excel", 22: "com.apple.Terminal", 23: "com.electron.dockerdesktop"]
        let busyMissing = DockPlaces.unresolved(busyWindows, showing: [4], listed: [], unread: [20, 21, 23], bundles: busyPids, orderedIn: { $0 != 23 })
        check(busyMissing == ["com.microsoft.Powerpoint"],
              "unreached: the ordered-in windows on the desktop showing of an app that didn't list its windows (PowerPoint); not a closed window of one that "
              + "didn't either (Excel), not one an app that listed its windows left out there (Terminal), and nothing for one the window server has no window of (Docker Desktop) (\(busyMissing.sorted()))")
        let busyBefore = reading(claudes: 2)
        var busyFresh = busyBefore
        for id in ["com.microsoft.Powerpoint", "com.microsoft.Excel", "com.apple.Terminal", "com.electron.dockerdesktop"] { busyFresh.places[id] = nil }
        let busyMerged = DockPlaces.merged(busyFresh, previous: busyBefore, unresolved: busyMissing)
        check(busyMerged.places["com.microsoft.Powerpoint"] == 4 && !busyMerged.complete && busyMerged.places["com.microsoft.Excel"] == nil
              && busyMerged.places["com.apple.Terminal"] == nil && busyMerged.places["com.electron.dockerdesktop"] == nil,
              "so PowerPoint keeps Desktop 1 and the reading is incomplete, to be looked at again; Excel, Terminal and Docker Desktop lose their places")
        var busyTold: [String] = []
        let (busy, busyPrefs) = grouper("busy", dock: userDock(claudes: 1), told: { busyTold.append($0) })
        busy.setEnabled(true)
        busy.heard(busyBefore)
        time += 11
        busy.attempt()
        let groupedBusy = DockArrange.data(busyPrefs.apps() ?? [])
        let restartsBefore = busy.restarts
        var onlyBusy = busyBefore
        onlyBusy.places["com.microsoft.Powerpoint"] = nil
        let onlyBusyMerged = DockPlaces.merged(onlyBusy, previous: busyBefore,
                                               unresolved: DockPlaces.unresolved(Array(busyWindows.prefix(2)), showing: [4], listed: [], unread: [20],
                                                                                 bundles: busyPids, orderedIn: { _ in true }))
        var takenAsItIs = onlyBusyMerged
        takenAsItIs.complete = true
        for heard in [onlyBusyMerged, takenAsItIs] {
            busy.heard(heard)
            time += 11
            busy.attempt()
        }
        check(restartsBefore == 1 && busy.restarts == 1 && busy.pending == nil && DockArrange.data(busyPrefs.apps() ?? []) == groupedBusy,
              "the grouper, grouped, hears a reading where only PowerPoint didn't list its windows, then the same taken as it is after the looks "
              + "again: PowerPoint stays in Desktop 1's group and nothing is regrouped (\(busy.restarts) restart(s), \(busyTold.last ?? "nothing"))")
        // The reading's side: an app that can't answer Accessibility at all (no process has the pid) is told apart from one with no windows
        var gone: pid_t = 99_000
        while kill(gone, 0) == 0 || errno != ESRCH { gone -= 1 }
        let goneRead = SwitcherSource.reading(of: [SwitcherSource.App(pid: gone, name: "Gone", isHidden: false)], recent: [])
        check(goneRead.entries.isEmpty && goneRead.unread == [gone],
              "an app whose windows Accessibility can't list (pid \(gone), no such process) is counted unread, not windowless (\(goneRead.unread.sorted()))")

        // The gate waits for a still pointer; a restart that came into view says when and where the pointer was
        check(!M.allows(M.Gate(pointerStillFor: 0.4)) && M.allows(M.Gate(pointerStillFor: M.stillTime)),
              "the gate waits until the pointer has been still \(M.stillTime) s (a hand on its way to the Dock would bring it up while it restarts)")
        let shown = M.backText(M.Back(ms: 104, showedAfter: 40, pointerFromEdge: 3, buttonDown: false))
        check(shown == "the Dock back in 104 ms, and it showed itself 40 ms after it came back (the pointer 3 points from the Dock's edge, no button down)"
              && M.backText(M.Back(ms: 104)) == "the Dock back in 104 ms",
              "a restart that came into view says how long after it came back, and where the pointer was (\(shown))")

        // The fences over Personal's group with copies of Claude in it, and over a group with an app with no window in it
        func item(_ x: CGFloat, _ path: String?, running: Bool = true, isApp: Bool = true, width: CGFloat = 66) -> DockDimModel.Item {
            DockDimModel.Item(isApp: isApp, path: path, frame: CGRect(x: x, y: 998, width: width, height: 82), isRunning: running)
        }
        var fencePlaces = places
        fencePlaces["com.apple.Terminal"] = nil
        let items = [item(100, "/System/Applications/Messages.app"), item(166, "/Applications/Google Chrome.app"),
                     item(232, "/System/Applications/Utilities/Terminal.app"), item(298, "/Applications/Microsoft Excel.app"),
                     item(364, nil, isApp: false, width: 33),
                     item(397, "/Applications/Claude.app"), item(463, "/Applications/Claude.app", running: false),
                     item(529, "/Applications/Claude.app", running: false), item(595, "/Applications/Claude.app"),
                     item(661, "/Applications/ChatGPT.app"), item(727, "/System/Applications/Messages.app"),
                     item(793, nil, isApp: false, width: 33), item(826, "/Applications/Microsoft Outlook.app"),
                     item(892, "/Applications/ChatGPT.app"), item(958, "/Applications/Claude.app", running: false),
                     item(1024, "/Applications/Microsoft Teams.app")]
        let itemSpaces = DesktopFenceModel.spaces(of: items, apps: open(claudes: 2), places: fencePlaces)
        let fences = DesktopFenceModel.fences(items, spaces: itemSpaces, names: names, showing: [4], edge: .bottom)
        check(fences.map { "\($0.name) \($0.items)" } == ["Desktop 1 1...3", "Personal 5...9", "Desktop 1 12...12", "Personal 13...14", "Desktop 1 15...15"],
              "one fence over each desktop's whole group: over Personal's Claude, its two copies that aren't running and ChatGPT; over "
              + "Chrome, Terminal with no window and Excel; not over Messages with no window at a group's end; another desktop's icon still "
              + "ends a fence; a kept copy of an open app counts as that app (\(fences.map { "\($0.name) \($0.items)" }))")
        // As the Dock was at 23:35 (live): Personal's group Claude (the copy running), then three kept copies not running
        let tail = [item(100, "/Applications/ChatGPT.app"), item(166, nil, isApp: false, width: 33), item(199, "/Applications/Claude.app"),
                    item(265, "/Applications/Claude.app", running: false), item(331, "/Applications/Claude.app", running: false),
                    item(397, "/Applications/Claude.app", running: false), item(463, nil, isApp: false, width: 33)]
        let tailFences = DesktopFenceModel.fences(tail, spaces: DesktopFenceModel.spaces(of: tail, apps: open(claudes: 2), places: fencePlaces),
                                                  names: names, showing: [4], edge: .bottom)
        // The Dock's two sections: kept apps after Finder (windowless ones in a group spanned), then its own section of open
        // apps, whose order is the Dock's (an app with no window there ends a fence)
        let sections = [item(100, "/System/Library/CoreServices/Finder.app"), item(166, "/Applications/Microsoft Outlook.app"),
                        item(232, "/System/Applications/Utilities/Terminal.app"), item(298, "/Applications/Microsoft Excel.app"),
                        item(364, nil, isApp: false, width: 33), item(397, "/Applications/Claude.app"), item(463, nil, isApp: false, width: 16),
                        item(479, "/Applications/Claude.app"), item(545, "/System/Applications/Preview.app"), item(611, "/Applications/ChatGPT.app"),
                        item(677, nil, isApp: false, width: 16), item(693, nil, isApp: false)]
        let keptPart = DesktopFenceModel.keptSection(sections, keptTiles: 5)
        let sectionFences = DesktopFenceModel.fences(sections, spaces: DesktopFenceModel.spaces(of: sections, apps: open(claudes: 2), places: fencePlaces),
                                                     names: names, showing: [4], takeIn: keptPart ?? 0..<0, edge: .bottom)
        check(keptPart == 1..<6 && DesktopFenceModel.keptSection(sections, keptTiles: 7) == nil && DesktopFenceModel.keptSection(sections, keptTiles: nil) == nil
              && sectionFences.map { "\($0.name) \($0.items)" } == ["Desktop 1 1...3", "Personal 5...5", "Personal 7...7", "Personal 9...9"],
              "Terminal with no window spanned within Desktop 1's kept group; in the Dock's own section of open apps, Preview with no window between Claude and ChatGPT ends Personal's fence (\(sectionFences.map { "\($0.name) \($0.items)" }))")
        check(tailFences.map { "\($0.name) \($0.items)" } == ["Personal 0...0", "Personal 2...5"],
              "Personal's group of Claude and its three kept copies not running, at the group's end: one fence over all four (\(tailFences.map { "\($0.name) \($0.items)" }))")
    }
}
