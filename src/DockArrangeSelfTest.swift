import AppKit

// --selftest dockarrange: the Dock arranged by desktop on made-up apps, windows and Spaces; Arrange and Put Back through
// their buttons' actions against a scratch preferences file, never the Dock's, with the questions answered by the test
// and the restart stood in for; the Desktops page's Dock card; then, read only, what this Mac's Dock would become. The
// real Dock's apps and RubberMAC's saved order are compared before and after, to show neither was written.
extension DockArrange {
    // Reads like the Dock's preferences, but the first write doesn't read back as it was written.
    private final class Garbling: DockApps {
        let inner: DockPreferences
        var writes = 0
        init(inner: DockPreferences) { self.inner = inner }
        func apps() -> [Tile]? { inner.apps() }
        func setApps(_ tiles: [Tile]) -> Bool {
            writes += 1
            return inner.setApps(writes == 1 && !tiles.isEmpty ? Array(tiles.dropLast()) : tiles)
        }
    }

    static func selfTestReport() -> String {
        var lines: [String] = []
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }
        let realBefore = DockPreferences().apps().flatMap(data)
        let realStoreBefore = try? Data(contentsOf: DockOrderStore.defaultURL)

        func app(_ id: String, _ label: String, guid: Int) -> Tile {
            ["GUID": guid, "tile-type": "file-tile",
             "tile-data": ["bundle-identifier": id, "file-label": label, "dock-extra": false, "file-type": 41,
                           "file-data": ["_CFURLString": "file:///Applications/\(label).app/", "_CFURLStringType": 15],
                           "file-mod-date": 3_000_000_000 + guid, "book": Data([0x62, 0x6f, 0x6f, 0x6b, UInt8(guid)])] as [String: Any]]
        }
        let launcher = app("com.apple.apps.launcher", "Apps", guid: 9)
        let mail = app("com.apple.mail", "Mail", guid: 1)
        let chrome = app("com.google.Chrome", "Chrome", guid: 5)
        let gap: Tile = ["GUID": 99, "tile-type": "spacer-tile", "tile-data": [String: Any]()]
        let music = app("com.apple.Music", "Music", guid: 3)
        let claude = app("com.anthropic.claudefordesktop", "Claude", guid: 6)
        let notes = app("com.apple.Notes", "Notes", guid: 4)
        let slack = app("com.tinyspeck.slackmacgap", "Slack", guid: 2)
        let claude2 = app("com.anthropic.claudefordesktop", "Claude", guid: 7)
        let utm = app("com.utmapp.UTM", "UTM", guid: 8)
        let pinned = [launcher, mail, chrome, gap, music, claude, notes, slack, claude2, utm]
        // Mission Control's order: the first display's desktops 11 and 12, then the second's desktop 21 and UTM in full screen.
        let spaces: [UInt64] = [11, 12, 21, 31]
        let names: [UInt64: String] = [11: "Work", 12: "Personal", 21: "Desktop 1", 31: "UTM"]
        let windows = [
            Window(bundleID: "com.google.Chrome", spaces: [12]),
            Window(bundleID: "com.apple.mail", spaces: [11]),
            Window(bundleID: "com.google.Chrome", spaces: [11]),
            Window(bundleID: "com.anthropic.claudefordesktop", spaces: [21, 11]),
            Window(bundleID: "com.tinyspeck.slackmacgap", spaces: [11]),
            Window(bundleID: "com.apple.Music", spaces: [12]),
            Window(bundleID: "com.utmapp.UTM", spaces: [31]),
            Window(bundleID: "com.apple.Safari", spaces: [11]),
            Window(bundleID: nil, spaces: [21]),
            Window(bundleID: "com.apple.Terminal", spaces: [77]),
        ]

        // Which desktop each app is on
        let placed = places(windows, spaces: spaces)
        check(placed["com.google.Chrome"] == 12, "an app on two desktops goes by its most recently used window (Chrome: \(placed["com.google.Chrome"].map(String.init) ?? "nil"))")
        check(placed["com.anthropic.claudefordesktop"] == 11, "a window on two Spaces at once goes by the first in Mission Control's order (\(placed["com.anthropic.claudefordesktop"].map(String.init) ?? "nil"))")
        check(placed["com.apple.Terminal"] == nil && placed.count == 7, "a window on a Space not listed places nothing, and one with no app is skipped (\(placed.count) placed)")

        // The arrangement
        let result = arranged(pinned, places: placed, spaces: spaces, names: names)
        let expected = [mail, claude, slack, claude2, spacer, chrome, music, spacer, utm, spacer, launcher, notes]
        check(data(result.tiles) == data(expected),
              "each desktop's kept apps together in Mission Control's order, a gap between groups, the ones with no window open last as they were (\(result.tiles.map { isSpacer($0) ? "|" : label($0) }))")
        check(result.groups.map(\.name) == ["Work", "Personal", "UTM", noWindows]
              && result.groups.map(\.labels) == [["Mail", "Claude", "Slack", "Claude"], ["Chrome", "Music"], ["UTM"], ["Apps", "Notes"]],
              "the groups named as the desktops are, a full-screen app by its name, a desktop with none of them left out (\(result.groups.map(\.name)))")
        let kept = identity(pinned).filter { $0 != "gap" }.sorted(), now = identity(result.tiles).filter { $0 != "gap" }.sorted()
        check(kept == now, "nothing added to the Dock or taken off it, the same app kept twice included (\(now.count) apps)")
        check(result.tiles.filter(isSpacer).allSatisfy { NSDictionary(dictionary: $0).isEqual(to: spacer) } && !result.tiles.contains { ($0["GUID"] as? Int) == 99 },
              "the gaps are the Dock's small spacer tiles, and the user's own gap goes for now")
        let none = arranged(pinned, places: [:], spaces: spaces, names: names)
        check(none.tiles.filter(isSpacer).isEmpty && none.tiles.map(label) == ["Apps", "Mail", "Chrome", "Music", "Claude", "Notes", "Slack", "Claude", "UTM"]
              && none.groups.map(\.name) == [noWindows], "with no windows placed, one group as it was, no gaps")
        check(identity(arranged(result.tiles, places: placed, spaces: spaces).tiles) == identity(result.tiles), "arranging again changes nothing")
        check(preview(result.groups) == "Work: Mail, Claude, Slack, Claude · Personal: Chrome, Music · UTM: UTM · No Window Open: Apps, Notes",
              "the preview (\(preview(result.groups)))")
        check(list(["A", "B", "C", "D", "E", "F"]) == "A, B, C, D and 2 more", "a long group is cut short")
        let moved = changes(from: result.tiles, to: [result.tiles[1], result.tiles[0]] + result.tiles.dropFirst(2))
        let swapped = changes(from: result.tiles, to: result.tiles.filter { label($0) != "Slack" } + [app("com.apple.TextEdit", "TextEdit", guid: 30)])
        check(moved.added.isEmpty && moved.removed.isEmpty && moved.moved && swapped.added == ["TextEdit"] && swapped.removed == ["Slack"] && !swapped.moved,
              "what changed since: apps moved, or put in and taken off (\(swapped))")

        // Arrange and Put Back, against a scratch file
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dockarrange-selftest-\(getpid())")
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let scratch = DockPreferences(domain: folder.appendingPathComponent("com.apple.dock").path)
        _ = scratch.setApps(pinned)
        let written = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        check(scratch.apps().flatMap(data) == data(pinned) && written.contains("com.apple.dock.plist"),
              "the scratch Dock reads back as written, in its own file (\(written))")
        let original = scratch.apps() ?? []
        var answers: [NSApplication.ModalResponse] = []
        var asked: [NSAlert] = []
        var quits: [pid_t] = []
        var told: [String] = []
        var beeps = 0
        let arranger = DockArranger()
        arranger.prefs = scratch
        arranger.store = DockOrderStore(url: folder.appendingPathComponent("dock-order.plist"))
        arranger.process = DockProcess(pid: { 4242 }, quit: { quits.append($0); return true }, mayQuit: { _ in true })
        arranger.read = { DockArranger.Reading(windows: windows, spaces: spaces, names: names) }
        arranger.confirm = { alert in
            asked.append(alert)
            return answers.isEmpty ? .alertSecondButtonReturn : answers.removeFirst()
        }
        arranger.report = { told.append($0) }
        arranger.beep = { beeps += 1 }
        arranger.afterQuit = { _, done in done(true) }
        func dock() -> Data? { scratch.apps().flatMap(data) }

        arranger.arrange(nil)
        check(asked.count == 1 && asked[0].messageText == "Arrange the Dock by Desktop?" && asked[0].buttons.map(\.title) == ["Arrange", "Cancel"]
              && asked[0].informativeText.hasPrefix("Work: Mail, Claude, Slack, Claude\nPersonal: Chrome, Music\nUTM: UTM\nNo Window Open: Apps, Notes"),
              "Arrange asks first, every group listed in full (\(asked.first?.informativeText.prefix(60) ?? "not asked"))")
        check(dock() == data(original) && arranger.store.load() == nil && quits.isEmpty && told.isEmpty,
              "Cancel: nothing written, nothing saved, no restart, nothing logged")

        answers = [.alertFirstButtonReturn]
        arranger.arrange(nil)
        check(dock() == data(expected), "Arrange writes exactly the arrangement")
        check(arranger.store.load().flatMap { data($0.original) } == data(original) && arranger.store.load().flatMap { data($0.arranged) } == data(expected),
              "the order from before is saved, with the one given")
        check(quits == [4242] && told.last == "dock order: arranged by desktop (\(preview(result.groups))); the Dock restarted",
              "the Dock restarted once, and the log says what was done (\(told.last ?? "nothing"))")
        let facts = arranger.facts(preview: true)
        check(facts.hasSaved && facts.alreadyArranged && facts.readable && facts.preview == preview(result.groups)
              && arranger.facts(preview: false).preview == nil,
              "the page's facts: saved, already in this order, the preview only when asked for")

        answers = [.alertFirstButtonReturn]
        arranger.arrange(nil)
        check(arranger.store.load().flatMap { data($0.original) } == data(original) && quits.count == 2,
              "arranged again with nothing changed: Put Back still goes to the order from before the first time")

        answers = [.alertFirstButtonReturn]
        arranger.putBack(nil)
        check(asked.last?.messageText == "Put Back the Dock's Order?" && asked.last?.buttons.map(\.title) == ["Put Back", "Cancel"],
              "Put Back asks first (\(asked.last?.messageText ?? "not asked"))")
        check(dock() == data(original), "Put Back gives the order from before exactly, the user's own gap included")
        check(arranger.store.load() == nil && quits.count == 3 && told.last == "dock order: put back as it was before it was arranged; the Dock restarted",
              "then the saved order is gone, and the Dock restarted (\(told.last ?? "nothing"))")
        check(!arranger.facts(preview: false).hasSaved, "with nothing saved, Put Back can't be pressed")

        // Changed since it was arranged
        answers = [.alertFirstButtonReturn]
        arranger.arrange(nil)
        let changed = (scratch.apps() ?? []).filter { label($0) != "Slack" } + [app("com.apple.TextEdit", "TextEdit", guid: 30)]
        _ = scratch.setApps(changed)
        let quitsBefore = quits.count
        arranger.putBack(nil)
        let warning = asked.last
        check(warning?.messageText == "The Dock Has Changed Since It Was Arranged"
              && warning?.informativeText.contains("Put in the Dock since: TextEdit. They come off it again.") == true
              && warning?.informativeText.contains("Taken off since: Slack. They come back.") == true,
              "changed since: Put Back says what, before anything (\(warning?.informativeText.replacingOccurrences(of: "\n", with: " ").prefix(90) ?? "not asked"))")
        check(dock() == data(changed) && arranger.store.load() != nil && quits.count == quitsBefore, "and Cancel leaves the Dock as the user changed it")
        answers = [.alertFirstButtonReturn]
        arranger.putBack(nil)
        check(dock() == data(original) && arranger.store.load() == nil, "Put Back anyway: the order from before, exactly")

        answers = [.alertFirstButtonReturn]
        arranger.arrange(nil)
        let arrangedNow = scratch.apps() ?? []
        _ = scratch.setApps([arrangedNow[1], arrangedNow[0]] + arrangedNow.dropFirst(2))
        arranger.putBack(nil)
        check(asked.last?.informativeText.contains("Its apps have been moved since, and that order goes.") == true, "apps only moved since: it says so")
        answers = [.alertFirstButtonReturn]
        arranger.putBack(nil)

        // A write that doesn't read back
        let unchanged = dock()
        let garbling = DockArranger()
        garbling.prefs = Garbling(inner: scratch)
        garbling.store = arranger.store
        garbling.process = arranger.process
        garbling.read = arranger.read
        garbling.confirm = { _ in .alertFirstButtonReturn }
        garbling.report = { told.append($0) }
        garbling.beep = { beeps += 1 }
        garbling.afterQuit = arranger.afterQuit
        let quitsBeforeFailure = quits.count
        garbling.arrange(nil)
        check(dock() == unchanged && garbling.store.load() == nil && quits.count == quitsBeforeFailure && beeps == 1
              && told.last == "dock order: the new order didn't read back as written, so the Dock keeps the one it had",
              "a write that doesn't read back: the Dock keeps its order, nothing stays saved, no restart (\(told.last ?? "nothing"))")

        // The Desktops page's Dock card
        let delegate = AppDelegate(lockWarning: LockWarning(timeoutOverride: nil))
        delegate.dockArranger = arranger
        func card(_ dock: Facts) -> [SettingsRow] {
            var settings = SettingsFacts()
            settings.dock = dock
            let page = delegate.settingsPages(settings).first { $0.id == AppDelegate.desktopsPageID }
            return page?.sections.last { $0.title == "Dock" }?.rows ?? []
        }
        var plain = SettingsFacts()
        plain.desktops = []
        check(delegate.settingsPages(plain).first { $0.id == AppDelegate.desktopsPageID }?.sections.last?.title == "Dock",
              "the Dock card is the last on the Desktops page, after the names")
        func enabled(_ row: SettingsRow?) -> Bool? {
            if case .button(_, let on) = row?.control { return on }
            return nil
        }
        let fresh = card(Facts(readable: true, preview: preview(result.groups), alreadyArranged: false, hasSaved: false))
        check(fresh.map(\.title).prefix(2) == ["Arrange the Dock by Desktop", "Put Back the Dock's Order"] && enabled(fresh.first) == true
              && enabled(fresh.dropFirst().first) == false && fresh.first?.note == preview(result.groups),
              "the Desktops page's Dock card: Arrange with the preview, Put Back off until there's an order saved")
        check(fresh.prefix(2).allSatisfy { ($0.target as? NSObject)?.responds(to: $0.action!) == true && $0.closesPanel },
              "both buttons reach the arranger and close the panel, as they ask a question")
        let done = card(Facts(readable: true, preview: "Work: Mail", alreadyArranged: true, hasSaved: true))
        check(enabled(done.first) == false && done.first?.note == "Already in this order: Work: Mail" && enabled(done.dropFirst().first) == true,
              "already arranged: Arrange is off and says so; Put Back is on")
        let unreadable = card(Facts(readable: false, preview: nil, alreadyArranged: false, hasSaved: false))
        check(enabled(unreadable.first) == false && unreadable.first?.note == "The Dock's list of apps can't be read", "the Dock unreadable: Arrange is off")
        check(DockOrderStore.defaultURL.path.hasSuffix("Library/Application Support/ScreenTools/dock-order.plist"),
              "the order from before is kept in RubberMAC's data folder")

        // This Mac, read only
        let real = DockPreferences().apps()
        let started = Date()
        let reading = DockArranger.liveReading()
        let took = Int(-started.timeIntervalSinceNow * 1000)
        if let real, let reading {
            let plan = DockArranger().plan(real, reading)
            lines.append("note: this Mac's Dock keeps \(real.filter { !isSpacer($0) }.count) apps and \(real.filter(isSpacer).count) gaps; "
                         + "\(reading.windows.count) windows on \(reading.spaces.count) Spaces read in \(took) ms")
            lines.append("note: arranged, it would be: " + plan.tiles.map { isSpacer($0) ? "|" : label($0) }.joined(separator: " "))
            lines.append("note: preview: " + preview(plan.groups))
            check(identity(plan.tiles).filter { $0 != "gap" }.sorted() == identity(real).filter { $0 != "gap" }.sorted(),
                  "on this Mac too, nothing would be added or taken off")
        } else {
            check(false, "this Mac's Dock (\(real == nil ? "unreadable" : "read")) and windows (\(reading == nil ? "unreadable" : "read"))")
        }
        let process = DockProcess()
        if let pid = process.pid() {
            lines.append("note: the Dock is pid \(pid); RubberMAC \(process.mayQuit(pid) ? "may" : "may NOT") signal it (asked with signal 0, nothing sent)")
        } else {
            lines.append("note: no Dock process found")
        }
        check(DockPreferences().apps().flatMap(data) == realBefore && realBefore != nil, "the real Dock's apps weren't written")
        check((try? Data(contentsOf: DockOrderStore.defaultURL)) == realStoreBefore, "RubberMAC's own saved Dock order wasn't touched")
        return (lines + [failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n")
    }
}
