import AppKit
import CryptoKit

// --selftest dockgroup [folder]: the Dock grouped by desktop, on made-up Docks, windows and Spaces: the groups, their
// order and gaps; open apps put in while open and taken off once they quit; the user's own changes respected (kept by
// hand, taken off by hand, dragged); when a regroup is due (the groups the same for settleTime, at most once per floor
// seconds) and when the gate lets it happen (hidden, pointer away, no press, menu, drag or Mission Control); what turning
// it off puts back; then the fences over the icons (which runs, where, the labels), dropSpace over them, that they're
// drawn without colour, the dimming's default, the switches and the Dock card. A grouper of the test's own works on a
// scratch preferences file, with the restart and the gate stood in for. The real Dock's apps, its preferences file and
// RubberMAC's saved orders are compared before and after, to show none was written. With a folder, the fences are drawn
// to PNGs there.
extension DockGrouper {
    static func selfTestReport(folder: URL?, fixtures: URL? = nil) -> String {
        var lines: [String] = []
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }
        typealias M = DockGroupModel
        typealias Tile = DockArrange.Tile
        let plistURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/com.apple.dock.plist")
        func md5(_ url: URL) -> String {
            (try? Data(contentsOf: url)).map { Insecure.MD5.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "none"
        }
        let realBefore = DockPreferences().apps().flatMap(DockArrange.data)
        let plistBefore = md5(plistURL)
        let orderBefore = md5(DockOrderStore.defaultURL), groupBefore = md5(DockGroupStore.defaultURL)

        // A made-up Dock: two desktops, Desktop 1 (11) and Personal (12)
        func app(_ id: String, _ label: String, guid: Int) -> Tile {
            ["GUID": guid, "tile-type": "file-tile",
             "tile-data": ["bundle-identifier": id, "file-label": label, "dock-extra": false, "file-type": 41,
                           "file-data": ["_CFURLString": "file:///Applications/\(label).app/", "_CFURLStringType": 15],
                           "book": Data([0x62, 0x6f, 0x6f, 0x6b, UInt8(guid)])] as [String: Any]]
        }
        func running(_ id: String?, _ name: String, path: String? = nil) -> M.App {
            M.App(bundleID: id, path: path ?? "/Applications/\(name).app", name: name)
        }
        let outlook = app("com.microsoft.Outlook", "Outlook", guid: 1), apps = app("com.apple.apps.launcher", "Apps", guid: 9)
        let chrome = app("com.google.Chrome", "Chrome", guid: 3), claude = app("com.anthropic.claudefordesktop", "Claude", guid: 4)
        let teams = app("com.microsoft.teams2", "Teams", guid: 2), notes = app("com.apple.Notes", "Notes", guid: 5)
        let slack = app("com.tinyspeck.slackmacgap", "Slack", guid: 6)
        let userGap: Tile = ["GUID": 99, "tile-type": "spacer-tile", "tile-data": [String: Any]()]
        let kept = [outlook, apps, chrome, userGap, claude, teams, notes]
        let spaces: [UInt64] = [11, 12]
        let names: [UInt64: String] = [11: "Desktop 1", 12: "Personal"]
        let me = "app.rubbermac.RubberMAC"
        var open = [running("com.microsoft.Outlook", "Outlook"), running("com.microsoft.teams2", "Teams"), running("com.google.Chrome", "Chrome"),
                    running("com.anthropic.claudefordesktop", "Claude"), running("us.zoom.xos", "Zoom", path: "/Applications/zoom.us.app"),
                    running("com.openai.codex", "Codex"), running("com.apple.finder", "Finder", path: "/System/Library/CoreServices/Finder.app"),
                    running(me, "RubberMAC"), running("com.example.translocated", "Moved",
                                                       path: "/private/var/folders/xy/AppTranslocation/ABC/d/Moved.app"),
                    running(nil, "NoID")]
        var places: [String: UInt64] = ["com.microsoft.Outlook": 11, "com.microsoft.teams2": 11, "com.google.Chrome": 12,
                                        "com.anthropic.claudefordesktop": 12, "us.zoom.xos": 11, "com.apple.finder": 11,
                                        "app.rubbermac.RubberMAC": 11, "com.example.translocated": 12]
        func plan(_ tiles: [Tile], _ memory: M.Memory) -> M.Plan {
            M.plan(tiles, apps: open, places: places, spaces: spaces, names: names, memory: memory, me: me)
        }
        func shape(_ tiles: [Tile]) -> String { M.shape(tiles).map { $0 == "gap" ? "|" : String($0.split(separator: ".").last ?? "") }.joined(separator: " ") }

        // Groups, their order and the gaps between them
        let first = plan(kept, M.Memory(seen: M.keys(kept)))
        check(shape(first.tiles) == "Outlook teams2 xos | Chrome claudefordesktop | launcher Notes",
              "each desktop's apps together in Mission Control's order, a gap between groups, the ones with no window open last as they were (\(shape(first.tiles)))")
        check(first.groups.map(\.name) == ["Desktop 1", "Personal", DockArrange.noWindows], "the groups by the desktops' names (\(first.groups.map(\.name)))")
        check(first.tiles.filter(DockArrange.isSpacer).count == 2 && first.tiles.filter(DockArrange.isSpacer).allSatisfy { NSDictionary(dictionary: $0).isEqual(to: DockArrange.spacer) }
              && !first.tiles.contains { ($0["GUID"] as? Int) == 99 },
              "the gaps are the Dock's small spacer tiles, DockArrange's own, and the user's own gap goes while grouped")

        // Put in while open
        let zoom = first.tiles.first { M.key($0) == "us.zoom.xos" }
        let zoomData = zoom?["tile-data"] as? [String: Any], zoomFile = zoomData?["file-data"] as? [String: Any]
        check(first.putIn == ["Zoom"] && first.memory.added == ["us.zoom.xos"],
              "an open app that isn't kept, with a window, is put in, in its desktop's group, and remembered as RubberMAC's (\(first.putIn))")
        check(zoom?["tile-type"] as? String == "file-tile" && zoomData?["bundle-identifier"] as? String == "us.zoom.xos"
              && zoomData?["file-label"] as? String == "Zoom" && zoomFile?["_CFURLString"] as? String == "file:///Applications/zoom.us.app/"
              && zoomFile?["_CFURLStringType"] as? Int == 15,
              "its tile is one as the Dock writes it: a file tile with its bundle ID, name and file URL (\(zoomFile?["_CFURLString"] ?? "none"))")
        check(!M.shape(first.tiles).contains("com.openai.codex") && !M.shape(first.tiles).contains("com.apple.finder")
              && !M.shape(first.tiles).contains(me) && !M.shape(first.tiles).contains("com.example.translocated") && M.keys(first.tiles).count == 7,
              "never put in: an app with no window open, Finder, RubberMAC itself, a translocated copy, one with no bundle ID")

        // Taken off once it quits
        var memory = first.memory
        memory.seen = M.keys(first.tiles)
        open.removeAll { $0.bundleID == "us.zoom.xos" }
        places["us.zoom.xos"] = nil
        let quit = plan(first.tiles, memory)
        check(shape(quit.tiles) == "Outlook teams2 | Chrome claudefordesktop | launcher Notes" && quit.takenOff == ["Zoom"] && quit.memory.added.isEmpty,
              "once it quits, what RubberMAC put in comes off again (\(shape(quit.tiles)))")
        open.removeAll { $0.bundleID == "com.google.Chrome" }
        places["com.google.Chrome"] = nil
        let userQuit = plan(quit.tiles, quit.memory)
        check(M.keys(userQuit.tiles).contains("com.google.Chrome") && shape(userQuit.tiles).hasSuffix("| Chrome launcher Notes")
              && userQuit.takenOff.isEmpty, "a kept app of the user's that quits stays, with the ones with no window open (\(shape(userQuit.tiles)))")
        open.append(running("com.google.Chrome", "Chrome"))
        places["com.google.Chrome"] = 12
        open.append(running("us.zoom.xos", "Zoom", path: "/Applications/zoom.us.app"))
        places["us.zoom.xos"] = 11

        // The user's own changes between regroups
        let shown = first.tiles
        let takenOff = shown.filter { M.key($0) != "us.zoom.xos" }
        let declined = plan(takenOff, memory)
        check(!M.keys(declined.tiles).contains("us.zoom.xos") && declined.memory.declined == ["us.zoom.xos"] && declined.memory.added.isEmpty
              && declined.removedByHand == ["Zoom"], "Zoom taken off by hand while it's open: not put in again (\(declined.removedByHand))")
        var later = declined.memory
        later.seen = M.keys(declined.tiles)
        check(!M.keys(plan(declined.tiles, later).tiles).contains("us.zoom.xos"), "nor later, as long as it's open")
        let byHand = declined.tiles + [app("us.zoom.xos", "Zoom", guid: 40)]
        let keptByHand = plan(byHand, later)
        check(keptByHand.keptByHand == ["Zoom"] && keptByHand.memory.declined.isEmpty && keptByHand.memory.added.isEmpty,
              "kept again by hand: it's the user's now (\(keptByHand.keptByHand))")
        var afterKeep = keptByHand.memory
        afterKeep.seen = M.keys(keptByHand.tiles)
        open.removeAll { $0.bundleID == "us.zoom.xos" }
        places["us.zoom.xos"] = nil
        check(M.keys(plan(keptByHand.tiles, afterKeep).tiles).contains("us.zoom.xos"), "so when it quits, it stays")
        open.append(running("us.zoom.xos", "Zoom", path: "/Applications/zoom.us.app"))
        places["us.zoom.xos"] = 11
        let ownRemoved = shown.filter { M.key($0) != "com.google.Chrome" }
        let ownPlan = plan(ownRemoved, memory)
        check(!M.keys(ownPlan.tiles).contains("com.google.Chrome") && ownPlan.memory.declined.contains("com.google.Chrome"),
              "an app of the user's own taken off by hand while it's open isn't put in either")
        let dragged = [shown[1], shown[0]] + shown.dropFirst(2)
        check(M.shape(plan(dragged, memory).tiles) == M.shape(dragged), "dragged within its group: that order stays, so there's nothing to regroup")
        let claudeTile = shown.first { M.key($0) == "com.anthropic.claudefordesktop" }!
        let across = [shown[0], claudeTile] + shown.dropFirst().filter { M.key($0) != "com.anthropic.claudefordesktop" }
        let acrossPlan = plan(across, memory)
        check(shape(across).hasPrefix("Outlook claudefordesktop teams2") && shape(acrossPlan.tiles) == "Outlook teams2 xos | claudefordesktop Chrome | launcher Notes",
              "Claude dragged into Desktop 1's group: it goes back to its own on the next regroup, where it was dragged to among its own, before Chrome (\(shape(acrossPlan.tiles)))")

        // Turned off: what's put back
        let slackTile = slack
        var current = shown.filter { M.key($0) != "com.apple.Notes" }
        current.insert(slackTile, at: (current.firstIndex { M.key($0) == "com.google.Chrome" } ?? 0) + 1)
        let restored = M.restored(original: kept, current: current, added: ["us.zoom.xos"])
        check(shape(restored) == "Outlook launcher Chrome slackmacgap | claudefordesktop teams2",
              "back in the order from before, the user's own gap too, without what RubberMAC put in, without Notes (taken off since), with Slack (kept since) after the app it follows now (\(shape(restored)))")
        check(restored.contains { ($0["GUID"] as? Int) == 99 } && DockArrange.data(restored.filter { ($0["GUID"] as? Int) == 1 }) == DockArrange.data([outlook]),
              "the user's own tiles come back exactly as they were saved")
        let changes = M.userChanges(original: kept, current: current, added: ["us.zoom.xos"])
        check(changes.kept == ["Slack"] && changes.removed == ["Notes"], "the user's changes since, by name (\(changes))")

        // When a regroup is due, and the gate
        check(!M.due(since: 0, lastRestart: -.infinity, now: 2.4) && M.due(since: 0, lastRestart: -.infinity, now: 2.5)
              && !M.due(since: 0, lastRestart: -5, now: 4.9) && M.due(since: 0, lastRestart: -5, now: 5),
              "due once the groups have stayed the same \(M.settleTime) s, and \(M.floor) s after the last restart")
        let open0 = M.Gate()
        check(M.allows(open0), "an auto-hidden Dock out of view, the pointer away, nothing under way: the gate is open")
        var closed: [String] = []
        for (what, change) in [("the Dock in view", { (g: inout M.Gate) in g.showing = .fully }), ("the Dock sliding", { $0.showing = .partly }),
                               ("the pointer at the Dock's edge", { $0.pointerNearDock = true }), ("a press", { $0.buttonDown = true }),
                               ("a Dock menu", { $0.dockMenu = true }), ("RubberMAC's own menu or drag", { $0.ownBusy = true }),
                               ("Mission Control", { $0.missionControl = true }), ("the screen locked", { $0.locked = true })] as [(String, (inout M.Gate) -> Void)] {
            var gate = open0
            change(&gate)
            if !M.allows(gate) { closed.append(what) }
        }
        check(closed.count == 8, "closed by each of: \(closed.joined(separator: ", "))")
        var stays = M.Gate(dockHides: false, showing: .fully)
        let staysOpen = M.allows(stays)
        stays.pointerNearDock = true
        check(staysOpen && !M.allows(stays), "a Dock that stays: open while the pointer is away from it, though it's in view; closed with the pointer at it")
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let strip = CGRect(x: 163, y: 988, width: 1594, height: 82)
        check(M.nearDock(CGPoint(x: 900, y: 960), shown: strip, screen: screen, edge: .bottom) && M.nearDock(CGPoint(x: 20, y: 1078), shown: strip, screen: screen, edge: .bottom)
              && !M.nearDock(CGPoint(x: 900, y: 900), shown: strip, screen: screen, edge: .bottom)
              && !M.nearDock(CGPoint(x: 20, y: 1060), shown: strip, screen: screen, edge: .bottom),
              "the pointer near the Dock: within \(Int(M.margin)) points of it as it stands in view, or on the screen's last \(Int(M.edgeBand)) points where it comes up")

        // The grouper itself, on a scratch file
        let scratchFolder = FileManager.default.temporaryDirectory.appendingPathComponent("dockgroup-selftest-\(getpid())")
        try? FileManager.default.removeItem(at: scratchFolder)
        try? FileManager.default.createDirectory(at: scratchFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchFolder) }
        let scratch = DockPreferences(domain: scratchFolder.appendingPathComponent("com.apple.dock").path)
        _ = scratch.setApps(kept)
        var time: TimeInterval = 100
        var gate = M.Gate()
        var quits: [pid_t] = []
        var told: [String] = []
        var hooks = 0
        func grouper() -> DockGrouper {
            let grouper = DockGrouper()
            grouper.prefs = scratch
            grouper.order = DockOrderStore(url: scratchFolder.appendingPathComponent("dock-order.plist"))
            grouper.store = DockGroupStore(url: scratchFolder.appendingPathComponent("dock-group.plist"))
            grouper.process = DockProcess(pid: { 4242 }, quit: { quits.append($0); return true }, mayQuit: { _ in true })
            grouper.usesTimers = false
            grouper.clock = { time }
            grouper.now = { Date(timeIntervalSince1970: 2_000_000_000) }
            grouper.gate = { gate }
            grouper.report = { told.append($0) }
            grouper.afterQuit = { _, _, done in done(M.Back(ms: 321)) }
            grouper.restartedHook = { hooks += 1 }
            grouper.trusted = { true }
            return grouper
        }
        func reading() -> DockPlaces.Reading {
            DockPlaces.Reading(apps: open.filter { $0.bundleID != me }, places: places, spaces: spaces, names: names, showing: [11])
        }
        let group = grouper()
        group.setEnabled(true)
        let saved = group.order.load()
        check(group.mode == .grouping && saved.flatMap { DockArrange.data($0.original) } == DockArrange.data(kept) && group.store.load() != nil
              && told.last == "dock order: grouping by desktop; the order from before is saved for Put Back",
              "the first time it's on, the order the Dock had is saved as Arrange saves it (dock-order.plist), for Put Back (\(told.last ?? "nothing"))")
        group.heard(reading())
        check(group.pending?.since == 100 && quits.isEmpty, "the groups differ from the Dock: a regroup waits")
        time = 102.4
        group.attempt()
        check(quits.isEmpty, "not before the groups have stayed the same \(M.settleTime) s (2.4 s)")
        places["com.anthropic.claudefordesktop"] = 11
        time = 102.45
        group.heard(reading())
        places["com.anthropic.claudefordesktop"] = 12
        time = 102.5
        group.heard(reading())
        time = 104.9
        group.attempt()
        check(quits.isEmpty && group.pending?.since == 102.5, "the groups changed meanwhile: they wait \(M.settleTime) s again from then (since \(group.pending?.since ?? -1))")
        time = 105.1
        var refused: [String] = []
        for (what, change) in [("Dock in view", { (g: inout M.Gate) in g.showing = .fully }), ("pointer near", { $0.pointerNearDock = true }),
                               ("press", { $0.buttonDown = true }), ("Dock menu", { $0.dockMenu = true }), ("own menu", { $0.ownBusy = true }),
                               ("Mission Control", { $0.missionControl = true })] as [(String, (inout M.Gate) -> Void)] {
            gate = M.Gate()
            change(&gate)
            group.attempt()
            if quits.isEmpty { refused.append(what) }
        }
        check(refused.count == 6, "due, but the gate shut: nothing written (\(refused.joined(separator: ", ")))")
        check(DockArrange.data(scratch.apps() ?? []) == DockArrange.data(kept), "and the Dock's apps as they were")
        gate = M.Gate()
        group.attempt()
        check(quits == [4242] && shape(scratch.apps() ?? []) == "Outlook teams2 xos | Chrome claudefordesktop | launcher Notes",
              "the gate open: written, and the Dock restarted once (\(shape(scratch.apps() ?? [])))")
        check(told.last == "dock order: grouped by desktop (Desktop 1: Outlook, Teams, Zoom · Personal: Chrome, Claude) while hidden, Zoom put in while open; the Dock back in 321 ms",
              "one line in the log (\(told.last ?? "nothing"))")
        check(hooks == 1 && group.memory.added == ["us.zoom.xos"] && group.memory.seen == M.keys(scratch.apps() ?? []),
              "then what holds the Dock's elements finds them again, and what was written is remembered")
        open.removeAll { $0.bundleID == "us.zoom.xos" }
        places["us.zoom.xos"] = nil
        time = 106
        group.check()
        group.heard(reading())
        time = 114
        group.attempt()
        check(quits.count == 1, "Zoom quit: due by \(M.settleTime) s, but not \(M.floor) s since the last restart, so not yet")
        time = 115.2
        group.attempt()
        check(quits.count == 2 && !M.keys(scratch.apps() ?? []).contains("us.zoom.xos") && told.last?.contains("Zoom taken off after quitting") == true,
              "\(M.floor) s on: Zoom comes off (\(told.last ?? "nothing"))")
        time = 140
        gate = M.Gate(dockHides: false, showing: .fully)
        _ = scratch.setApps([teams, outlook, chrome, claude, apps, notes])
        group.check()
        time = 143
        group.attempt()
        check(quits.count == 3 && told.last?.contains(") while the pointer was away;") == true && told.last?.contains("taken off by hand") == false,
              "a Dock that stays: regrouped while the pointer is away from it (\(told.last ?? "nothing"))")

        // Nothing while no window can be read: no Accessibility, or a reading with no app placed
        let groupedSoFar = scratch.apps() ?? []
        let blind = grouper()
        _ = blind.prefs.setApps(kept)
        blind.trusted = { false }
        blind.order = DockOrderStore(url: scratchFolder.appendingPathComponent("blind-order.plist"))
        blind.store = DockGroupStore(url: scratchFolder.appendingPathComponent("blind-group.plist"))
        blind.setEnabled(true)
        blind.heard(reading())
        let untrusted = blind.pending == nil
        blind.trusted = { true }
        var empty = reading()
        empty.places = [:]
        blind.heard(empty)
        let nothingPlaced = blind.pending == nil
        blind.heard(reading())
        let readable = blind.pending != nil
        blind.endForPutBack()
        _ = scratch.setApps(groupedSoFar)
        check(untrusted && nothingPlaced && readable,
              "no regroup waits while Accessibility isn't allowed (\(untrusted)) or no app is placed on any desktop (\(nothingPlaced)); one does once they are (\(readable))")
        let stripless = grouper()
        stripless.readStrip = { nil }
        let blindGate = stripless.liveGate()
        check(blindGate.pointerNearDock && !M.allows(blindGate), "the Dock's strip can't be read: the gate stays shut")

        // Turned off: put back once, while hidden
        let before = scratch.apps() ?? []
        let kept2 = Array(before.prefix(3)) + [slackTile] + Array(before.dropFirst(3))
        _ = scratch.setApps(kept2)
        open.append(running("us.zoom.xos", "Zoom", path: "/Applications/zoom.us.app"))
        places["us.zoom.xos"] = 11
        time = 150
        group.heard(reading())
        gate = M.Gate()
        time = 160
        group.attempt()
        let groupedNow = scratch.apps() ?? []
        check(group.memory.added == ["us.zoom.xos"] && M.keys(groupedNow).contains("us.zoom.xos") && M.keys(groupedNow).contains("com.tinyspeck.slackmacgap"),
              "Slack kept by hand and Zoom open again: both in the Dock (\(shape(groupedNow)))")
        group.setEnabled(false)
        time = 165
        group.attempt()
        check(group.mode == .restoring && quits.count == 4, "turned off: the put-back waits \(M.floor) s after the last restart")
        time = 171
        gate.showing = .fully
        group.attempt()
        check(quits.count == 4, "and for the gate")
        gate = M.Gate()
        group.attempt()
        let back = scratch.apps() ?? []
        check(quits.count == 5 && group.mode == .off && shape(back) == "Outlook launcher Chrome | claudefordesktop slackmacgap teams2 Notes",
              "then put back once: the user's own apps in the order from before with their gap, Slack (kept since) after Claude, which it follows now, Zoom taken off (\(shape(back)))")
        check(group.order.load() == nil && group.store.load() == nil, "and the saved order and what grouping remembered are gone")
        check(told.last?.hasPrefix("dock order: put back as it was before it was grouped by desktop (Zoom put in while open taken off, Slack kept since) while hidden; the Dock back in 321 ms") == true,
              "one line in the log (\(told.last ?? "nothing"))")

        // Put Back pressed while grouping: grouping turns off, and the order from before comes back exactly
        _ = scratch.setApps(kept)
        let again = grouper()
        again.setEnabled(true)
        again.heard(reading())
        time = 300
        again.attempt()
        time = 303
        again.attempt()
        let arranger = DockArranger()
        arranger.prefs = scratch
        arranger.store = again.order
        arranger.process = again.process
        arranger.report = { told.append($0) }
        arranger.afterQuit = { _, done in done(true) }
        arranger.grouping = { again.mode == .grouping }
        arranger.addedWhileOpen = { again.memory.added }
        var ended = 0
        arranger.endGrouping = { ended += 1; again.endForPutBack() }
        var asked: NSAlert?
        arranger.confirm = { asked = $0; return .alertFirstButtonReturn }
        arranger.putBack(nil)
        check(asked?.informativeText.contains("Grouping by desktop turns off") == true && asked?.informativeText.contains("Put in while open: Zoom. They come off it.") == true,
              "Put Back while grouped says grouping turns off and what was put in while open comes off (\(asked?.informativeText.prefix(70) ?? "not asked"))")
        check(ended == 1 && again.mode == .off && again.store.load() == nil && DockArrange.data(scratch.apps() ?? []) == DockArrange.data(kept)
              && arranger.store.load() == nil, "then grouping is off and the Dock is exactly as it was before grouping began")

        // Fences over made-up icons: a bottom Dock, 66 × 82 items, gaps of 33
        func item(_ x: CGFloat, _ path: String?, running: Bool = true, isApp: Bool = true, width: CGFloat = 66) -> DockDimModel.Item {
            DockDimModel.Item(isApp: isApp, path: path, frame: CGRect(x: x, y: 998, width: width, height: 82), isRunning: running)
        }
        let items = [item(100, "/System/Library/CoreServices/Finder.app"), item(166, "/Applications/Outlook.app"), item(232, "/Applications/Teams.app"),
                     item(298, nil, isApp: false, width: 33), item(331, "/Applications/Chrome.app"), item(397, "/Applications/Outlook2.app"),
                     item(463, "/Applications/Claude.app"), item(529, nil, isApp: false, width: 33), item(562, "/Applications/Apps.app", running: false),
                     item(628, "/Applications/Notes.app"), item(694, nil, isApp: false, width: 16), item(710, "/Applications/zoom.us.app"),
                     item(776, "/Applications/Codex.app")]
        let fenceApps = [running("com.apple.finder", "Finder", path: "/System/Library/CoreServices/Finder.app"), running("com.microsoft.Outlook", "Outlook"),
                         running("com.microsoft.teams2", "Teams"), running("com.google.Chrome", "Chrome"), running("com.microsoft.Outlook2", "Outlook2"),
                         running("com.anthropic.claudefordesktop", "Claude"), running("com.apple.Notes", "Notes"),
                         running("us.zoom.xos", "Zoom", path: "/Applications/zoom.us.app"), running("com.openai.codex", "Codex")]
        let fencePlaces: [String: UInt64] = ["com.microsoft.Outlook": 11, "com.microsoft.teams2": 11, "com.google.Chrome": 12, "com.microsoft.Outlook2": 11,
                                             "com.anthropic.claudefordesktop": 12, "us.zoom.xos": 11, "com.openai.codex": 12]
        let itemSpaces = DesktopFenceModel.spaces(of: items, apps: fenceApps, places: fencePlaces)
        let fences = DesktopFenceModel.fences(items, spaces: itemSpaces, names: names, showing: [12], edge: .bottom)
        check(fences.map(\.name) == ["Desktop 1", "Personal", "Desktop 1", "Personal", "Desktop 1", "Personal"]
              && fences.map(\.items) == [1...2, 4...4, 5...5, 6...6, 11...11, 12...12],
              "a fence over each run of one desktop's icons; another desktop's icon in the middle splits the run (\(fences.map { "\($0.name) \($0.items)" }))")
        let square = { (i: Int) in DockDimModel.iconSquare(of: items[i].frame) }
        check(fences[0].start == square(1).minX && fences[0].end == square(2).maxX && fences.allSatisfy { fence in
            items.indices.allSatisfy { i in fence.items.contains(i) || itemSpaces[i] == nil || itemSpaces[i] == fence.space
                || square(i).maxX <= fence.start || square(i).minX >= fence.end }
        }, "each spans exactly its icons, from the first's left edge to the last's right (\(fences[0].start)–\(fences[0].end)), and none spans another desktop's")
        check(!fences.contains { $0.items.contains(0) || $0.items.contains(8) || $0.items.contains(9) },
              "no fence for Finder or Notes with no window open, nor for an app that isn't running")
        check(fences.map(\.isCurrent) == [false, true, false, true, false, true], "the desktop showing (Personal) known as current")
        let layouts = DesktopFenceModel.layouts(fences, textWidths: Array(repeating: 52, count: fences.count), stripStart: 100, edge: .bottom)
        let stripRect = CGRect(x: 100, y: 998, width: 742, height: 82)
        let frames = layouts.map { DesktopFenceModel.frame($0, strip: stripRect, edge: .bottom) }
        check(frames.allSatisfy { $0.maxY == stripRect.minY - DesktopBarModel.gap && $0.height == DesktopFenceModel.height },
              "the fences just above the strip, \(Int(DesktopBarModel.gap)) points clear of it (\(frames[0]))")
        check(zip(fences, zip(layouts, frames)).allSatisfy { fence, pair in
            abs(pair.1.minX + pair.0.from - fence.start) < 0.01 && abs(pair.1.minX + pair.0.to - fence.end) < 0.01
                && abs(pair.1.minX + pair.0.label.midX - (fence.start + fence.end) / 2) <= 0.5
        }, "each bracket where its icons are, its name centred on it")
        check(layouts.count == 6 && zip(frames, frames.dropFirst()).allSatisfy { a, b in a.maxX <= b.minX } && layouts[3].label.width < 66 && layouts[0].label.width == 66,
              "a name cut short where it would reach into the next fence's (\(layouts.count > 3 ? layouts[3].label.width : -1) for one icon between two), in full where there's room")
        let left = DesktopFenceModel.layouts(fences, textWidths: Array(repeating: 52, count: fences.count), stripStart: 100, edge: .left)
        let leftFrame = DesktopFenceModel.frame(left[0], strip: CGRect(x: 0, y: 100, width: 82, height: 742), edge: .left)
        let rightFrame = DesktopFenceModel.frame(left[0], strip: CGRect(x: 1838, y: 100, width: 82, height: 742), edge: .right)
        check(leftFrame.minX == 82 + DesktopBarModel.gap && rightFrame.maxX == 1838 - DesktopBarModel.gap && left[0].size.height == fences[0].end - fences[0].start,
              "beside a Dock on the left, to its right; on the right, to its left; as tall as its icons (\(leftFrame), \(rightFrame))")
        check(DesktopFenceModel.signature(items, strip: stripRect, edge: .bottom)
              == DesktopFenceModel.signature(items.map { DockDimModel.Item(isApp: $0.isApp, path: $0.path, frame: $0.frame.offsetBy(dx: 0, dy: 82), isRunning: $0.isRunning) },
                                             strip: stripRect.offsetBy(dx: 0, dy: 82), edge: .bottom),
              "the icons read hidden or in view are the same icons: the fences aren't made again as the Dock comes and goes")

        // dropSpace over the fences, and clicks
        let realScreen = DockDimmer.screens().first ?? screen
        let liveStrip = CGRect(x: realScreen.minX + 100, y: realScreen.maxY - 92, width: 742, height: 82)
        let bar = DesktopBar()
        var fronted = 0, moves: [DesktopKeys.Direction] = []
        bar.orderFront = { _ in fronted += 1 }
        bar.orderOut = { _ in }
        bar.dockEdge = { .bottom }
        bar.row = { Desktops.Row(display: "AAAA", spaces: [11, 12], index: 1) }
        bar.move = { moves.append($0); return .moved(to: 0, of: 2) }
        let shifted = fences.map { DesktopFenceModel.Fence(space: $0.space, name: $0.name, isCurrent: $0.isCurrent, items: $0.items,
                                                            start: $0.start - 100 + liveStrip.minX, end: $0.end - 100 + liveStrip.minX) }
        bar.strip = liveStrip
        bar.show(shifted, stripStart: liveStrip.minX)
        bar.isEnabled = true
        let dropping = bar.beginDrop()
        let up = bar.fenceFrames
        check(dropping && bar.isUp && up.count == 6 && fronted == 6, "beginDrop: a window per fence comes up (\(up.count))")
        let nowhere = CGPoint(x: -99_999, y: -99_999)
        func labelPoint(_ i: Int) -> CGPoint {
            i < up.count && i < bar.layouts.count ? CGPoint(x: up[i].minX + bar.layouts[i].label.midX, y: up[i].minY + bar.layouts[i].label.midY) : nowhere
        }
        func bracketPoint(_ i: Int) -> CGPoint { i < up.count && i < bar.layouts.count ? CGPoint(x: up[i].minX + bar.layouts[i].from + 2, y: up[i].maxY - 2) : nowhere }
        check(bar.dropSpace(at: labelPoint(0)) == 11 && bar.dropSpace(at: labelPoint(1)) == 12 && bar.dropSpace(at: bracketPoint(0)) == 11
              && bar.dropSpace(at: bracketPoint(3)) == 12, "dropSpace: the Space of the fence under the point, its name or its bracket")
        check(up.count > 1 && bar.dropSpace(at: CGPoint(x: (up[0].maxX + up[1].minX) / 2, y: up[0].midY)) == nil && bar.dropSpace(at: CGPoint(x: up[0].midX, y: up[0].minY - 3)) == nil
              && bar.dropSpace(at: CGPoint(x: up[0].midX, y: liveStrip.midY)) == nil, "nil between fences, above them and on the icons")
        bar.markDrop(11)
        check(bar.panels.map(\.fence.marked) == [true, false, true, false, true, false], "markDrop marks every fence of that desktop")
        bar.markDrop(nil)
        bar.endDrop()
        bar.isEnabled = false
        check(DesktopDrop.target == nil && !bar.panels.contains(where: \.fence.marked), "turned off: no longer the drop target, nothing marked")
        bar.isEnabled = true
        let clickedOther = bar.click(0), clickedCurrent = bar.click(1)
        check(clickedOther.count == 1 && moves == [.left] && clickedCurrent.isEmpty, "a click on Desktop 1's fence slides left once; one on the desktop showing does nothing")
        bar.isEnabled = false
        let refreshesBefore = bar.refreshes, itemsBefore = DockItems.refreshes
        bar.isEnabled = true
        let afterStart = bar.refreshes
        DockGrouper().restartedHook()
        check(bar.refreshes == afterStart + 1 && DockItems.refreshes == itemsBefore + 1 && afterStart == refreshesBefore + 1,
              "after RubberMAC restarts the Dock, DockItems finds it again and the fences are read again (the strip reader and the window picker go by the Dock's pid)")
        bar.isEnabled = false

        // No colour
        check(DesktopFenceView.palette.allSatisfy { [.labelColor, .secondaryLabelColor, .tertiaryLabelColor, .separatorColor, .windowBackgroundColor].contains($0) },
              "the fences draw only with the system's label, separator and window colours")
        var worst = 0
        var standsOut: [Double] = []
        for dark in [false, true] {
            for (current, hovered, marked) in [(false, false, false), (false, true, false), (false, false, true), (true, false, false), (true, false, true)] {
                guard let image = render(fences[0], layout: layouts[0], dark: dark, current: current, hovered: hovered, marked: marked) else { continue }
                worst = max(worst, chroma(image))
            }
            if let plain = render(fences[0], layout: layouts[0], dark: dark, current: false, hovered: false, marked: false),
               let lit = render(fences[0], layout: layouts[0], dark: dark, current: true, hovered: false, marked: false) {
                let scale = CGFloat(plain.width) / (layouts[0].size.width + 40)
                standsOut.append(DockDimmer.meanDifference(DockDimmer.gray(plain), DockDimmer.gray(lit), width: plain.width, height: plain.height,
                                                           in: layouts[0].label.offsetBy(dx: 20, dy: 10), scale: scale))
            }
        }
        check(worst <= 3, "drawn in light and dark, plain, hovered, marked and current, no pixel has colour (most a channel differs: \(worst) of 255)")
        check(standsOut.count == 2 && standsOut.allSatisfy { $0 > 60 },
              "the desktop you're on stands out by its filled label (mean change \(standsOut.map { String(format: "%.0f", $0) }) of 255), not by colour")

        // Dimming, the switches, the Dock card
        let registered = UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)
        check(registered["dockDimEnabled"] as? Bool == false, "dimming the Dock is off unless turned on")
        check(registered["dockGroupEnabled"] as? Bool == true, "grouping the Dock by desktop is on unless turned off")
        let delegate = AppDelegate(lockWarning: LockWarning(timeoutOverride: nil))
        let page = delegate.settingsPages(SettingsFacts()).first { $0.id == AppDelegate.desktopsPageID }
        let rows = page?.sections.first?.rows ?? []
        let groupRow = rows.first { $0.action == #selector(AppDelegate.toggleDockGroup) }
        var isSwitch = false
        if case .toggle? = groupRow?.control { isSwitch = true }
        check(isSwitch && groupRow?.title == "Groups the Dock by Desktop" && (groupRow?.target as AnyObject?) === delegate
              && delegate.responds(to: #selector(AppDelegate.toggleDockGroup)),
              "on the Multi-Desktop page, a switch \"Groups the Dock by Desktop\", its target answering it")
        check(rows.contains { $0.action == #selector(AppDelegate.toggleDockDim) && $0.title == "Dims Dock Apps on Other Desktops" },
              "the dimming's switch is still on the page (\(rows.map(\.title)))")
        var facts = SettingsFacts()
        facts.dock = DockArrange.Facts(readable: true, preview: "Desktop 1: Outlook", alreadyArranged: false, hasSaved: true, grouping: true)
        let card = delegate.settingsPages(facts).first { $0.id == AppDelegate.desktopsPageID }?.sections.last { $0.title == "Dock" }?.rows ?? []
        func enabled(_ row: SettingsRow?) -> Bool? {
            if case .button(_, let on) = row?.control { return on }
            return nil
        }
        check(enabled(card.first) == false && card.first?.note?.hasPrefix("Not needed while Groups the Dock by Desktop is on") == true
              && enabled(card.dropFirst().first) == true && card.dropFirst().first?.note == "As it was before grouping began; grouping turns off",
              "while grouping: Arrange… off with a note, Put Back… on, saying grouping turns off (\(card.first?.note ?? "none"))")

        if let folder {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for dark in [false, true] {
                for (name, current, marked) in [("", false, false), ("-current", true, false), ("-drop", false, true)] {
                    let url = folder.appendingPathComponent("fence\(name)-\(dark ? "dark" : "light").png")
                    let width = DesktopFenceView.textWidth(fences[0].name, current: current)
                    let layout = DesktopFenceModel.layouts([fences[0]], textWidths: [width], stripStart: 100, edge: .bottom)[0]
                    if let image = render(fences[0], layout: layout, dark: dark, current: current, hovered: false, marked: marked) {
                        DockDimmer.save(image, url)
                    }
                    check(FileManager.default.fileExists(atPath: url.path), "drawn to \(url.lastPathComponent)")
                }
            }
        }

        // Two copies of one app running, as on 2026-11-21
        twinsChecks(check, note: { lines.append($0) }, fixtures: fixtures)

        // Nothing real written
        check(DockPreferences().apps().flatMap(DockArrange.data) == realBefore && realBefore != nil && md5(plistURL) == plistBefore,
              "the real Dock's apps and its preferences file weren't written (md5 \(plistBefore) before, \(md5(plistURL)) after)")
        check(md5(DockOrderStore.defaultURL) == orderBefore && md5(DockGroupStore.defaultURL) == groupBefore,
              "RubberMAC's own saved Dock order and grouping memory weren't touched")
        return (lines + [failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n")
    }

    // A fence drawn on a Dock-like grey, 20 points in from the left and 10 down from the top.
    static func render(_ fence: DesktopFenceModel.Fence, layout: DesktopFenceModel.Layout, dark: Bool, current: Bool, hovered: Bool,
                       marked: Bool) -> CGImage? {
        let canvas = NSView(frame: NSRect(x: 0, y: 0, width: layout.size.width + 40, height: layout.size.height + 20))
        canvas.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        canvas.wantsLayer = true
        canvas.layer?.backgroundColor = (dark ? NSColor(white: 0.18, alpha: 1) : NSColor(white: 0.86, alpha: 1)).cgColor
        let view = DesktopFenceView(frame: NSRect(x: 20, y: 10, width: layout.size.width, height: layout.size.height))
        view.fence = DesktopFenceModel.Fence(space: fence.space, name: fence.name, isCurrent: current, items: fence.items, start: fence.start, end: fence.end)
        view.layout = layout
        view.marked = marked
        view.hovered = hovered
        canvas.addSubview(view)
        guard let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) else { return nil }
        canvas.appearance?.performAsCurrentDrawingAppearance { canvas.cacheDisplay(in: canvas.bounds, to: rep) }
        return rep.cgImage
    }

    // The most any pixel's channels differ from one another, 0 for pure greys.
    static func chroma(_ image: CGImage) -> Int {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        var worst = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
            worst = max(worst, max(r, g, b) - min(r, g, b))
        }
        return worst
    }
}
