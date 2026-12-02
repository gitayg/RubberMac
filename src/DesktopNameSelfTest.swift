import AppKit

// --selftest desktopname: how desktops and full-screen apps are named, which displays count as changed, the panel's
// make-up, and the fade's timing on a clock of its own. Nothing is shown: the HUD's system side is swapped out, and the
// watcher reads made-up Spaces.
extension DesktopNameHUD {
    static func selfTestReport() -> String {
        var lines: [String] = []
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }

        // Naming
        func desktop(_ id: UInt64, uuid: String? = nil) -> [String: Any] {
            ["ManagedSpaceID": id, "id64": id, "type": 0, "uuid": uuid ?? "UUID-\(id)"]
        }
        func fullScreen(_ id: UInt64, _ extra: [String: Any] = [:]) -> [String: Any] {
            ["ManagedSpaceID": id, "id64": id, "type": 4, "uuid": "FS-\(id)"].merging(extra) { $1 }
        }
        func tiles(_ tiles: [[String: Any]]) -> [String: Any] { ["TileLayoutManager": ["TileSpaces": tiles]] }
        // As this Mac lists a full-screen app: its tiles, each with the app, its pid and window, and the window's name.
        let row: [[String: Any]] = [desktop(4), fullScreen(10, tiles([["appName": "Claude", "pid": 503, "TileWindowID": 90]])), desktop(5),
                                    fullScreen(11, tiles([["appName": "Safari", "pid": 504], ["appName": "Notes", "pid": 505]])), desktop(6)]
        let apps: [pid_t: (name: String, bundleID: String?)] = [501: ("Xcode", "com.apple.dt.Xcode"), 502: ("Mail", "com.apple.mail"),
                                                                503: ("Claude", "com.anthropic.claudefordesktop"), 504: ("Safari", "com.apple.Safari"),
                                                                505: ("Notes", "com.apple.Notes"), 506: ("UTM", "com.utmapp.UTM"),
                                                                507: ("Mystery", nil)]
        var ownersAsked: [UInt64] = [], titlesAsked: [CGWindowID] = []
        var owners: [pid_t] = []
        var titles: [CGWindowID: String] = [:]
        var lookup = DesktopNames.Lookup()
        lookup.app = { apps[$0] }
        lookup.title = { _, id in titlesAsked.append(id); return titles[id] }
        lookup.windowOwners = { ownersAsked.append($0); return owners }
        func space(_ id: UInt64, _ spaces: [[String: Any]] = row) -> DesktopNames.Space? { DesktopNames.space(id, among: spaces, lookup: lookup) }
        func name(_ id: UInt64, _ spaces: [[String: Any]] = row) -> String? { space(id, spaces).map(DesktopNames.defaultName) }
        func key(_ id: UInt64, _ spaces: [[String: Any]] = row) -> String? { space(id, spaces).flatMap(DesktopNames.key) }
        check(name(4) == "Desktop 1" && name(5) == "Desktop 2" && name(6) == "Desktop 3",
              "desktops are numbered among desktops only, skipping full-screen apps (\(name(4) ?? "nil"), \(name(5) ?? "nil"), \(name(6) ?? "nil"))")
        check(name(10) == "Claude", "a full-screen app is its app's name (\(name(10) ?? "nil"))")
        check(name(11) == "Safari & Notes", "split view is both apps (\(name(11) ?? "nil"))")
        check(ownersAsked.isEmpty && titlesAsked.isEmpty,
              "neither the windows on a Space nor a title is looked up for an app the Space names that isn't a VM (\(ownersAsked), \(titlesAsked))")
        check(name(12, [fullScreen(12, tiles([["pid": 502]]))]) == "Mail", "a tile with only a pid: that app's name")
        check(name(13, [fullScreen(13, ["pid": 501])]) == "Xcode", "a full-screen Space with only a pid: that app's name")
        owners = [501, 501]
        check(name(14, [fullScreen(14, tiles([["appName": " "]]))]) == "Xcode" && ownersAsked == [14],
              "nothing named: the app whose windows are on it, once (\(ownersAsked))")
        owners = []
        check(name(15, [fullScreen(15, ["pid": 999])]) == "Full Screen", "no app to be found: \"Full Screen\"")
        check(name(7, [desktop(4), ["id64": 7, "type": 0]]) == "Desktop 2", "a Space listed by id64 alone")
        check(name(8, [desktop(4), ["ManagedSpaceID": 8, "type": 2]]) == nil, "a Space that's neither a desktop nor an app: no name")
        check(name(9) == nil, "a Space that isn't in the list: no name")

        // VMs and remote desktops: named after the window, the VM's name
        titles = [77: "Personal", 78: "Work"]
        let vm = fullScreen(16, tiles([["appName": "UTM", "pid": 506, "TileWindowID": 77, "name": "Old Title"]]))
        check(name(16, [vm]) == "Personal" && titlesAsked == [77],
              "a VM in full screen: its window's title through Accessibility (\(name(16, [vm]) ?? "nil"), asked for \(titlesAsked))")
        let otherVM = fullScreen(17, ["pid": 506, "fs_wid": 78])
        check(name(17, [otherVM]) == "Work", "a second VM, by its own window, has its own name")
        titles = [:]
        check(name(16, [vm]) == "Old Title", "Accessibility can't say: the window's name the window server lists")
        check(name(18, [fullScreen(18, tiles([["appName": "UTM", "pid": 506, "TileWindowID": 79]]))]) == "UTM",
              "no title anywhere: the app's name")
        titles = [77: "Personal", 78: "Work"]

        // What a rename is kept under
        check(key(5) == "desktop:UUID-5", "a desktop by its own ID (\(key(5) ?? "nil"))")
        check(key(3, [desktop(3, uuid: "")]) == "space:3", "a desktop with no ID listed: by its number in this session")
        check(key(10) == "app:com.anthropic.claudefordesktop", "a full-screen app by its bundle ID, so it's the same each time (\(key(10) ?? "nil"))")
        check(key(11) == "app:com.apple.Safari+com.apple.Notes", "split view by both")
        check(key(16, [vm]) == "app:com.utmapp.UTM|Personal" && key(17, [otherVM]) == "app:com.utmapp.UTM|Work",
              "a VM by the app and its title, one per VM (\(key(16, [vm]) ?? "nil"), \(key(17, [otherVM]) ?? "nil"))")
        check(key(19, [fullScreen(19, ["pid": 507])]) == nil && key(20, [fullScreen(20, tiles([["appName": "Claude"]]))]) == nil,
              "an app with no bundle ID, or none known: can't be renamed")

        // Displays
        func display(_ identifier: String, current: UInt64?, _ spaces: [[String: Any]]) -> [String: Any] {
            var display: [String: Any] = ["Display Identifier": identifier, "Spaces": spaces]
            if let current { display["Current Space"] = ["ManagedSpaceID": current, "id64": current, "type": 0] }
            return display
        }
        let none = DesktopNameStore.inMemory()
        let displays = [display("AAAA", current: 5, row), display("BBBB", current: 21, [desktop(20), desktop(21)]), display("CCCC", current: nil, [desktop(30)])]
        let shown = DesktopNames.current(in: displays, lookup: lookup, store: none)
        check(shown.map(\.display) == ["AAAA", "BBBB"] && shown.map(\.name) == ["Desktop 2", "Desktop 2"] && shown.map(\.space) == [5, 21],
              "each display's own desktop, numbered on that display; one with no current Space is left out (\(shown.map(\.name)))")

        // Names given in RubberMAC, in a store of the test's own
        var saved: [[String: String]] = []
        var kept: [String: String] = [:]
        let store = DesktopNameStore(load: { kept }, save: { kept = $0; saved.append($0) })
        store.set("Work", for: "desktop:UUID-5")
        check(store.name(for: "desktop:UUID-5") == "Work" && saved.count == 1, "a name is kept under its key")
        let renamed = DesktopNames.current(in: [display("AAAA", current: 5, row)], lookup: lookup, store: store).first
        check(renamed?.name == "Work" && renamed?.defaultName == "Desktop 2" && renamed?.key == "desktop:UUID-5",
              "and that desktop is called by it, its usual name kept beside (\(renamed?.name ?? "nil"), \(renamed?.defaultName ?? "nil"))")
        let neighbour = DesktopNames.current(in: [display("AAAA", current: 6, row)], lookup: lookup, store: store).first
        check(neighbour?.name == "Desktop 3", "the desktop beside it keeps its own")
        store.set("Personal VM", for: "app:com.utmapp.UTM|Personal")
        let vmShown = DesktopNames.current(in: [display("AAAA", current: 16, [desktop(4), vm])], lookup: lookup, store: store).first
        check(vmShown?.name == "Personal VM", "a VM renamed by app and title (\(vmShown?.name ?? "nil"))")
        let otherShown = DesktopNames.current(in: [display("AAAA", current: 17, [desktop(4), otherVM])], lookup: lookup, store: store).first
        check(otherShown?.name == "Work", "the other VM keeps its title (\(otherShown?.name ?? "nil"))")
        store.set("  ", for: "desktop:UUID-5")
        check(store.name(for: "desktop:UUID-5") == nil && store.all.keys.sorted() == ["app:com.utmapp.UTM|Personal"],
              "blank goes back to the usual name, and only that one (\(store.all))")
        store.set(nil, for: "nothing:here")
        check(store.all.count == 1, "taking away a name never given changes nothing")

        // What a rename comes to
        check(DesktopRename.outcome(text: "  Home ", defaultName: "Desktop 2") == .renamed("Home"),
              "a name is kept without the spaces around it")
        check(DesktopRename.outcome(text: "", defaultName: "Desktop 2") == .reset
              && DesktopRename.outcome(text: "Desktop 2", defaultName: "Desktop 2") == .reset,
              "empty, or the usual name, goes back to the usual name")
        let renameStore = DesktopNameStore.inMemory(["desktop:UUID-5": "Old"])
        DesktopRename.apply(.renamed("Home"), key: "desktop:UUID-5", store: renameStore)
        let afterRename = renameStore.name(for: "desktop:UUID-5")
        DesktopRename.apply(.reset, key: "desktop:UUID-5", store: renameStore)
        check(afterRename == "Home" && renameStore.name(for: "desktop:UUID-5") == nil, "changed by a rename, gone after a reset")
        DesktopsPageCheck.run(check)

        let before: [String: UInt64] = ["AAAA": 4, "BBBB": 21]
        let changed = DesktopNames.changed(shown, since: before)
        check(changed.map(\.display) == ["AAAA"], "only the display whose desktop changed (\(changed.map(\.display)))")
        check(DesktopNames.changed(shown, since: DesktopNames.spaces(of: shown)).isEmpty, "none when nothing changed")
        check(DesktopNames.changed(shown, since: ["AAAA": 5]).isEmpty, "a display not seen before hasn't changed (one just plugged in)")
        let screens = [DesktopNames.Screen(id: 1, identifier: "AAAA-1111", frame: NSRect(x: 0, y: 0, width: 1440, height: 900)),
                       DesktopNames.Screen(id: 2, identifier: "BBBB-2222", frame: NSRect(x: 1440, y: 0, width: 1920, height: 1080))]
        check(DesktopNames.screen(for: "bbbb-2222", in: screens)?.id == 2, "a display identifier finds its screen, whatever the case")
        check(DesktopNames.screen(for: "Main", in: screens)?.id == 1, "\"Main\" (displays share Spaces) is the first screen")
        check(DesktopNames.screen(for: "CCCC", in: screens) == nil, "an identifier no screen has: none")

        // The panel
        let panel = DesktopNamePanel()
        check(panel.styleMask == [.borderless, .nonactivatingPanel], "borderless and non-activating (\(panel.styleMask.rawValue))")
        check(panel.ignoresMouseEvents, "clicks go through it")
        check(!panel.canBecomeKey && !panel.canBecomeMain, "it can't become key or main")
        check(!panel.hidesOnDeactivate, "it doesn't hide when another app is in front (as it always is)")
        check(panel.level == level && level > .popUpMenu && level < ScreenOverlay.dimLevel,
              "level \(panel.level.rawValue): above full-screen apps and pop-up menus, below RubberMAC's dimming")
        check(panel.collectionBehavior == [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle],
              "on every Space and over full-screen apps, left out of window cycling (\(panel.collectionBehavior.rawValue))")
        check(!panel.isVisible && panel.windowNumber <= 0, "made without being shown")

        // The fade, on a clock of its own
        var now: TimeInterval = 0
        var pending: [(at: TimeInterval, run: () -> Void)] = []
        func advance(to time: TimeInterval) {
            while let next = pending.indices.filter({ pending[$0].at <= time + 1e-9 }).min(by: { pending[$0].at < pending[$1].at }) {
                let item = pending.remove(at: next)
                now = item.at
                item.run()
            }
            now = time
        }
        var fronts = 0, outs = 0, fades: [(CGFloat, TimeInterval)] = [], solid = false
        let hud = DesktopNameHUD()
        hud.hooks.orderFront = { _ in fronts += 1 }
        hud.hooks.orderOut = { _ in outs += 1 }
        hud.hooks.fade = { _, alpha, duration in fades.append((alpha, duration)) }
        hud.hooks.after = { delay, run in pending.append((now + delay, run)) }
        hud.hooks.reduceTransparency = { solid }
        let screen = screens[0]
        func fadesSoFar() -> String { fades.map { "\($0.0)/\($0.1)" }.joined(separator: " ") }

        hud.show("Desktop 2", on: screen)
        let flyout = hud.flyouts[1]
        check(fronts == 1 && fades.count == 1 && fades[0] == (1, fadeIn) && flyout?.panel.alphaValue == 0,
              "shown: put up at alpha 0, then faded in over \(fadeIn) s (\(fadesSoFar()))")
        check(flyout?.label.stringValue == "Desktop 2" && flyout?.panel.title == "Desktop 2", "with the name")
        let frame = flyout?.panel.frame ?? .zero
        check(abs(frame.midX - 720) <= 1 && abs(frame.midY - 450) <= 1 && frame.height == height && frame.width >= minWidth,
              "centered on its screen (\(frame))")
        check(flyout?.panel.contentView is NSVisualEffectView && (flyout?.panel.contentView as? NSVisualEffectView)?.material == .hudWindow,
              "on a HUD's blur")
        advance(to: 0.5)
        check(fades.count == 1 && outs == 0, "still up half a second in")
        flyout?.panel.alphaValue = 0.7
        hud.show("Desktop 3", on: screen)
        check(fronts == 1 && flyout?.panel.alphaValue == 0.7 && fades.last.map { $0 == (1, fadeIn) } == true,
              "a new name while up: not put up again or set back to 0, so no flicker; just faded to full (\(fadesSoFar()))")
        check(flyout?.label.stringValue == "Desktop 3", "and the new name replaces the old")
        advance(to: fadeIn + hold + 0.01)
        check(fades.count == 2, "the first name's fade-out doesn't happen (\(fadesSoFar()))")
        advance(to: 0.5 + fadeIn + hold + 0.01)
        check(fades.count == 3 && fades[2] == (0, fadeOut) && outs == 0, "the stay starts again from the new name, then it fades out over \(fadeOut) s")
        hud.show("Desktop 4", on: screen)
        advance(to: 0.5 + fadeIn + hold + fadeOut + 0.02)
        check(outs == 0 && fronts == 1 && fades.last.map { $0 == (1, fadeIn) } == true,
              "a new name while it fades out: faded back up, not taken down (\(fadesSoFar()))")
        advance(to: 10)
        check(outs == 1 && flyout?.isShowing == false, "taken down once the last fade-out is over")
        hud.show("Desktop 1", on: screen)
        check(fronts == 2 && flyout?.panel.alphaValue == 0, "the next change puts it up again from alpha 0")
        advance(to: 20)

        solid = true
        hud.show("Desktop 2", on: screen)
        check(hud.flyouts[1]?.panel.contentView is NSBox, "with Reduce Transparency on, a plain background instead of the blur")
        advance(to: 30)
        hud.show("A Name Far Too Long To Fit On Any Sensible Screen, Repeated: A Name Far Too Long To Fit On Any Sensible Screen", on: screen)
        let wide = hud.flyouts[1]?.panel.frame.width ?? 0
        check(wide > minWidth && wide <= 1440 * 0.8, "a long name widens it, to at most 80% of the screen (\(wide))")
        hud.show("Desktop 1", on: screens[1])
        check(hud.flyouts.count == 2 && abs((hud.flyouts[2]?.panel.frame.midX ?? 0) - 2400) <= 1, "each screen gets its own, centered on it")
        hud.hideAll()
        check(hud.flyouts.values.allSatisfy { !$0.isShowing }, "taken down at once when switched off")
        advance(to: 40)

        // The watcher, on made-up Spaces
        func spaces(_ a: UInt64, _ b: UInt64) -> [DesktopNames.Shown] {
            DesktopNames.current(in: [display("AAAA-1111", current: a, row), display("BBBB-2222", current: b, [desktop(20), desktop(21)])],
                                 lookup: lookup, store: store)
        }
        var reads: [[DesktopNames.Shown]] = []
        var readCount = 0
        var shownNames: [String] = []
        var reports: [String] = []
        let watched = DesktopNameHUD()
        watched.hooks = hud.hooks
        watched.hooks.orderFront = { shownNames.append($0.title) }
        let watcher = DesktopNameWatcher(hud: watched)
        watcher.read = { readCount += 1; return reads.isEmpty ? nil : reads.removeFirst() }
        watcher.screens = { screens }
        watcher.after = { delay, run in pending.append((now + delay, run)) }
        watcher.report = { reports.append($0) }

        reads = [spaces(4, 20)]
        watcher.spaceChanged()
        check(shownNames.isEmpty && readCount == 0, "switched off: nothing read, nothing shown")
        watcher.isEnabled = true
        check(readCount == 1 && shownNames.isEmpty, "switched on: where each display is now is noted, nothing shown")
        reads = [spaces(10, 20)]
        watcher.spaceChanged()
        check(shownNames == ["Claude"], "a change on one display shows that display's new name (\(shownNames))")
        check(watched.flyouts.keys.sorted() == [1], "on that display's screen only (\(watched.flyouts.keys.sorted()))")
        advance(to: 50)
        reads = [spaces(10, 20), spaces(10, 20), spaces(5, 21)]
        shownNames = []
        watcher.spaceChanged()
        advance(to: 50.5)
        check(shownNames.sorted() == ["Desktop 2", "Desktop 2"] && Set(watched.flyouts.keys) == [1, 2],
              "macOS said so before the window server knew: looked again until it did; both displays changed, both shown (\(shownNames))")
        check(reports.last?.contains("looked again after 150 ms") == true, "and says how long it waited (\(reports.last ?? ""))")
        advance(to: 60)
        let before4 = readCount
        reads = [spaces(5, 21), spaces(5, 21), spaces(5, 21), spaces(5, 21), spaces(5, 21)]
        shownNames = []
        watcher.spaceChanged()
        advance(to: 61)
        check(shownNames.isEmpty && readCount - before4 == 1 + DesktopNameWatcher.rechecks.count,
              "no change ever seen: \(DesktopNameWatcher.rechecks.count) looks again, then it gives up (\(readCount - before4) reads)")
        advance(to: 70)
        store.set("Work", for: "desktop:UUID-4")
        reads = [spaces(4, 21)]
        shownNames = []
        watcher.spaceChanged()
        check(shownNames == ["Work"] && watched.flyouts[1]?.label.stringValue == "Work",
              "a renamed desktop: the flyout shows the name given (\(shownNames))")
        store.set(nil, for: "desktop:UUID-4")
        advance(to: 80)
        shownNames = []
        watched.show("Desktop 9", on: screens[0])
        watcher.isEnabled = false
        check(watched.flyouts.values.allSatisfy { !$0.isShowing }, "switched off while up: taken down")
        reads = [spaces(4, 20)]
        watcher.spaceChanged()
        check(shownNames == ["Desktop 9"], "and nothing more is shown")

        // This Mac
        if let real = Desktops.managedDisplaySpaces() {
            var real0 = DesktopNames.Lookup()
            real0.windowOwners = { _ in [] }
            let names = DesktopNames.current(in: real, lookup: real0, store: DesktopNameStore.inMemory())
            lines.append("note: on this Mac now: " + names.map { "\($0.display.prefix(8)) \($0.name) (\($0.key ?? "no key"))" }.joined(separator: ", "))
            for entry in real.flatMap({ $0["Spaces"] as? [[String: Any]] ?? [] }) {
                if (entry["type"] as? NSNumber)?.intValue == 0 { lines.append("note: desktop \(entry["ManagedSpaceID"] ?? "?") uuid \(entry["uuid"] as? String ?? "none")") }
                for tile in (entry["TileLayoutManager"] as? [String: Any])?["TileSpaces"] as? [[String: Any]] ?? [] {
                    let pid = (tile["pid"] as? NSNumber)?.int32Value ?? 0, window = (tile["TileWindowID"] as? NSNumber)?.uint32Value ?? 0
                    let ax = real0.title(pid, window)
                    lines.append("note: full-screen tile \(tile["appName"] as? String ?? "?"): Accessibility's title \(ax.map { "\"\($0)\"" } ?? "none"), "
                                 + "the window server's name \((tile["name"] as? String).map { "\"\($0)\"" } ?? "none")")
                }
            }
            let kinds = real.flatMap { $0["Spaces"] as? [[String: Any]] ?? [] }.map { ($0["type"] as? NSNumber)?.intValue ?? -1 }
            lines.append("note: Space types \(kinds); keys " + Set(real.flatMap { ($0["Spaces"] as? [[String: Any]] ?? []).flatMap(\.keys) }).sorted().joined(separator: ","))
        }
        lines.append("note: Reduce Transparency \(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? "on" : "off")")

        return (lines + [failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n")
    }
}
