import AppKit

// Part of --selftest desktopname: the Desktops page on made-up displays, a desktop renamed through its own field as a
// click and typing would, and what makes the page draw again. Names go to a store of the test's own and renames are
// told to the test, never the log.
enum DesktopsPageCheck {
    static func run(_ check: (Bool, String) -> Void) {
        func desktop(_ id: UInt64) -> [String: Any] { ["ManagedSpaceID": id, "id64": id, "type": 0, "uuid": "UUID-\(id)"] }
        func fullScreen(_ id: UInt64, _ tiles: [[String: Any]]) -> [String: Any] {
            ["ManagedSpaceID": id, "id64": id, "type": 4, "uuid": "FS-\(id)", "TileLayoutManager": ["TileSpaces": tiles]]
        }
        func display(_ identifier: String, current: UInt64?, _ spaces: [[String: Any]]) -> [String: Any] {
            var display: [String: Any] = ["Display Identifier": identifier, "Spaces": spaces]
            if let current { display["Current Space"] = ["ManagedSpaceID": current, "id64": current, "type": 0] }
            return display
        }
        let apps: [pid_t: (name: String, bundleID: String?)] = [503: ("Claude", "com.anthropic.claudefordesktop"), 506: ("UTM", "com.utmapp.UTM"),
                                                                507: ("Mystery", nil)]
        var lookup = DesktopNames.Lookup()
        lookup.app = { apps[$0] }
        lookup.title = { _, id in [77: "Personal"][id] }
        lookup.windowOwners = { _ in [] }
        let screenNames = ["AAAA": "Built-in Retina Display", "BBBB": "LG ULTRAWIDE"]
        var displays = [
            display("AAAA", current: 5, [desktop(4), fullScreen(10, [["appName": "Claude", "pid": 503, "TileWindowID": 90]]), desktop(5), desktop(6)]),
            display("BBBB", current: 21, [desktop(20), fullScreen(16, [["appName": "UTM", "pid": 506, "TileWindowID": 77]]),
                                          fullScreen(19, [["appName": "Mystery", "pid": 507]]), desktop(21)]),
            display("CCCC", current: nil, []),
        ]
        let store = DesktopNameStore.inMemory(["desktop:UUID-5": "Work"])

        // Every desktop, not just the ones showing
        let all = DesktopNames.all(in: displays, lookup: lookup, store: store, screenName: { screenNames[$0] })
        let first = all.first?.desktops ?? [], second = all.dropFirst().first?.desktops ?? []
        check(all.map(\.identifier) == ["AAAA", "BBBB", "CCCC"] && all.map(\.name) == ["Built-in Retina Display", "LG ULTRAWIDE", nil],
              "each display, with its screen's name (\(all.map { $0.name ?? "nil" }))")
        check(first.map(\.desktop.name) == ["Desktop 1", "Claude", "Work", "Desktop 3"]
              && first.map(\.desktop.defaultName) == ["Desktop 1", "Claude", "Desktop 2", "Desktop 3"],
              "a display's desktops and full-screen apps in Mission Control's order, a renamed one by its name, its usual one kept (\(first.map(\.desktop.name)))")
        check(first.map(\.isShowing) == [false, false, true, false] && first.map(\.isFullScreen) == [false, true, false, false],
              "which one is showing, and which are full screen")
        check(second.map(\.desktop.defaultName) == ["Desktop 1", "Personal", "Mystery", "Desktop 2"]
              && second.map(\.desktop.key) == ["desktop:UUID-20", "app:com.utmapp.UTM|Personal", nil, "desktop:UUID-21"],
              "the other display numbered on its own; a VM by its window's title; an app with no bundle ID has no key (\(second.map { $0.desktop.key ?? "nil" }))")
        check(all.last?.desktops.isEmpty == true, "a display with no Spaces listed has none")

        // The page
        let delegate = AppDelegate(lockWarning: LockWarning(timeoutOverride: nil))
        var told: [String] = []
        delegate.desktopRenaming = DesktopRenaming(store: store, report: { told.append($0) })
        func facts(_ shown: [[String: Any]]? = nil) -> SettingsFacts {
            var facts = SettingsFacts()
            facts.desktops = (shown ?? displays).isEmpty ? nil
                : DesktopNames.all(in: shown ?? displays, lookup: lookup, store: store, screenName: { screenNames[$0] })
            return facts
        }
        // The names part of the page; the Dock card at its end has its own test, in --selftest dockarrange.
        func page(_ facts: SettingsFacts) -> SettingsPage? {
            guard var page = delegate.settingsPages(facts).first(where: { $0.id == AppDelegate.desktopsPageID }) else { return nil }
            page.sections.removeAll { $0.title == "Dock" }
            return page
        }
        let ids = delegate.settingsPages(facts()).map(\.id)
        check(ids.firstIndex(of: "desktops").map { ids[$0 - 1] == "windows" && ids[$0 + 1] == "keyboard" } == true,
              "a Multi-Desktop page in the sidebar, between Windows and Keyboard (\(ids))")
        let desktops = page(facts())
        check(desktops?.title == "Multi-Desktop", "titled Multi-Desktop (\(desktops?.title ?? "nil"))")
        check(desktops?.sections.map(\.title) == [nil, "Built-in Retina Display", "LG ULTRAWIDE"],
              "the name switch, then a card per display named after its screen, the one with none left out (\(desktops?.sections.map { $0.title ?? "nil" } ?? []))")
        let switchRow = desktops?.sections.first?.rows.first
        var switchOn = false
        if case .toggle? = switchRow?.control { switchOn = true }
        check(switchOn && switchRow?.title == "Shows the Desktop's Name When It Changes"
              && switchRow?.action == #selector(AppDelegate.toggleDesktopName), "the switch for the name card is here")
        let rows = (desktops?.sections.dropFirst().flatMap(\.rows) ?? []).filter { !$0.isNote }
        check(rows.map(\.title) == ["Desktop 1", "Claude", "Desktop 2", "Desktop 3", "Desktop 1", "Personal", "Mystery", "Desktop 2"],
              "every desktop of every display, by its usual name (\(rows.map(\.title)))")
        func field(_ row: SettingsRow?) -> (text: String, placeholder: String)? {
            if case .textField(let text, let placeholder)? = row?.control { (text, placeholder) } else { nil }
        }
        check(field(rows[safe: 2])?.text == "Work" && field(rows[safe: 2])?.placeholder == "Desktop 2" && rows[safe: 2]?.note == "Showing now",
              "the renamed one: its name in the field, the usual one behind it, marked as showing")
        check(field(rows[safe: 3])?.text == "" && field(rows[safe: 3])?.placeholder == "Desktop 3" && rows[safe: 3]?.note == nil,
              "one not renamed: an empty field with its usual name behind it")
        check(field(rows[safe: 1])?.text == "" && rows[safe: 1]?.note == "Full screen" && field(rows[safe: 5])?.placeholder == "Personal",
              "a full-screen app says so; a VM goes by its window's title")
        var none = false
        if case .none? = rows[safe: 6]?.control { none = true }
        check(none && rows[safe: 6]?.note?.contains("can't be renamed") == true, "one that can't be told apart says why, with no field (\(rows[safe: 6]?.note ?? "nil"))")
        check(rows[safe: 7]?.note == "Showing now", "the other display's showing desktop is marked too")
        let fields = rows.filter { field($0) != nil }
        check(fields.count == 7 && fields.allSatisfy { row in row.action.map { row.target?.responds(to: $0) == true } == true && !row.closesPanel },
              "each field renames through its own target, leaving the panel open (\(fields.count) fields)")
        check(page(facts([displays[0]]))?.sections.map(\.title) == [nil, "Names"], "one display: a single card called Names")
        let unreadable = page(facts([]))
        check(unreadable?.sections.map(\.title) == [nil, "Names"] && unreadable?.rows.last?.title == "The list of desktops can't be read right now",
              "the list can't be read: it says so")
        check(desktops?.filtered("rename") != nil && desktops?.filtered("Work")?.rows.map(\.title) == ["Desktop 2"]
              && desktops?.filtered("desktop") != nil, "search finds it by \"rename\" and \"desktop\", and a given name finds its desktop")

        let keyboard = delegate.settingsPages(facts()).first { $0.id == "keyboard" }?.rows ?? []
        check(!keyboard.contains { $0.title == "Shows the Desktop's Name When It Changes" || $0.title.hasPrefix("This Desktop") }
              && keyboard.contains { $0.title.hasPrefix("⌃⌘←/→ Switches Desktops") },
              "the Keyboard page keeps ⌃⌘←/→ and no longer has the name switch or the rename row")

        // A rename through the field, as typing and ↩ would: a desktop that isn't showing, without going to it
        let panel = SettingsPanel()
        panel.pages = { delegate.settingsPages(facts()) }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: SettingsPanel.size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel.root
        panel.choose(AppDelegate.desktopsPageID)
        func nameField(_ title: String) -> NSTextField? {
            panel.detail.visibleRows.first { $0.row.title == title }?.subviews.compactMap { $0 as? NSTextField }.first { $0.isEditable }
        }
        func type(_ text: String, in title: String) {
            guard let field = nameField(title) else { return }
            field.stringValue = text
            field.sendAction(field.action, to: field.target)
        }
        check(nameField("Desktop 3")?.placeholderString == "Desktop 3" && nameField("Desktop 3")?.frame.width == SettingsRowView.fieldWidth,
              "the field is on the page, \(SettingsRowView.fieldWidth) points wide")
        type("Home", in: "Desktop 3")
        check(store.name(for: "desktop:UUID-6") == "Home" && store.name(for: "desktop:UUID-5") == "Work",
              "typing a name renames that desktop and no other (\(store.all))")
        check(told == ["desktop name: Desktop 3 is now called \"Home\""], "and says so once (\(told))")
        check(nameField("Desktop 3")?.stringValue == "Home", "the page drawn again shows it")
        type("Home", in: "Desktop 3")
        check(told.count == 1, "the same name again changes nothing and says nothing")
        type("  ", in: "Desktop 3")
        check(store.name(for: "desktop:UUID-6") == nil && told.last == "desktop name: Desktop 3 has its usual name again",
              "emptied, it goes back to its usual name")
        type("Claude", in: "Claude")
        check(store.name(for: "app:com.anthropic.claudefordesktop") == nil && told.count == 2, "its usual name typed in is no rename")

        // Typing isn't lost when the page is drawn again, and Esc puts back what was there
        if let field = nameField("Desktop 3"), window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView,
           let row = panel.detail.visibleRows.first(where: { $0.row.title == "Desktop 3" }) {
            editor.string = "Typ"
            panel.reload()
            check(field.currentEditor() === editor && editor.string == "Typ" && nameField("Desktop 3") === field,
                  "a field being typed in keeps its text when the page is drawn again")
            var closed = 0
            panel.root.onClose = { closed += 1 }
            _ = row.control(field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
            check(editor.string == "" && closed == 0, "Esc puts back what the field had, and the panel stays (\"\(editor.string)\")")
            _ = row.control(field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
            check(closed == 1, "Esc again, with nothing to put back, closes the panel as Esc does anywhere in it")
            window.makeFirstResponder(nil)
            check(told.count == 2 && store.name(for: "desktop:UUID-6") == nil, "leaving the field after Esc renames nothing")
        } else {
            check(false, "a name field could be typed in off screen")
        }

        // What makes the page draw again while it's showing
        let watcher = DesktopsPageWatcher()
        var listed: [[String: Any]]? = displays
        watcher.read = { listed }
        var changes = 0
        watcher.onChange = { changes += 1 }
        watcher.start()
        watcher.check()
        check(watcher.isWatching && changes == 0, "watching, and nothing changed: not drawn again")
        displays[0]["Current Space"] = ["ManagedSpaceID": 4, "id64": 4, "type": 0]
        listed = displays
        watcher.check()
        watcher.check()
        check(changes == 1, "another desktop on screen: drawn again, once")
        displays[1]["Spaces"] = (displays[1]["Spaces"] as? [[String: Any]] ?? []) + [desktop(22)]
        listed = displays
        watcher.check()
        check(changes == 2, "a desktop added: drawn again")
        displays[0]["Spaces"] = [desktop(4), fullScreen(11, [["appName": "Claude", "pid": 503, "TileWindowID": 91]]), desktop(5), desktop(6)]
        listed = displays
        watcher.check()
        check(changes == 3, "an app gone full screen anew: drawn again")
        listed = nil
        watcher.check()
        check(changes == 4, "the list unreadable: drawn again, to say so")
        watcher.stop()
        check(!watcher.isWatching, "stopped when the page goes")
        _ = window
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
