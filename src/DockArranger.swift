import AppKit

// The Desktops page's Arrange and Put Back buttons. Each asks first. The order the Dock has is saved before anything is
// written, what's written is read back before the Dock is restarted, and if it doesn't read back the Dock keeps the order
// it had. The self-test swaps out every side.
final class DockArranger: NSObject {
    struct Reading {
        let windows: [DockArrange.Window]
        let spaces: [UInt64]
        let names: [UInt64: String]
        // The Spaces on screen, one per display.
        var showing: [UInt64] = []
        // The windows the reading reached (a window on another desktop is reached only once its element has been found).
        var listed: Set<CGWindowID> = []
        // The apps that didn't answer in time for their window list or a window's details: any of their windows may be unreached.
        var unread: Set<pid_t> = []
    }

    typealias Changes = (added: [String], removed: [String], moved: Bool)

    static let restartWait: TimeInterval = 5

    var prefs: DockApps = DockPreferences()
    var store = DockOrderStore()
    var process = DockProcess()
    var read: () -> Reading? = DockArranger.liveReading
    var confirm: (NSAlert) -> NSApplication.ModalResponse = { alert in
        // A menu-bar app isn't in front by itself, and the question would open behind.
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }
    var report: (String) -> Void = { log($0) }
    var beep: () -> Void = { NSSound.beep() }
    // Calls back on the main thread once a new Dock is running, false if none is within restartWait.
    var afterQuit: (pid_t, @escaping (Bool) -> Void) -> Void = DockArranger.waitForNewDock
    var now: () -> Date = Date.init
    // Grouping by desktop (DockGrouper): whether it's on, what it put in while open, and turning it off for Put Back.
    var grouping: () -> Bool = { false }
    var addedWhileOpen: () -> [String] = { [] }
    var endGrouping: () -> Void = {}

    func facts(preview: Bool) -> DockArrange.Facts {
        var facts = DockArrange.Facts()
        facts.hasSaved = store.load() != nil
        facts.grouping = grouping()
        guard let tiles = prefs.apps() else {
            facts.readable = false
            return facts
        }
        guard preview, let reading = read() else { return facts }
        let plan = plan(tiles, reading)
        facts.preview = DockArrange.preview(plan.groups)
        facts.alreadyArranged = DockArrange.identity(plan.tiles) == DockArrange.identity(tiles)
        return facts
    }

    func plan(_ tiles: [DockArrange.Tile], _ reading: Reading) -> (tiles: [DockArrange.Tile], groups: [DockArrange.Group]) {
        DockArrange.arranged(tiles, places: DockArrange.places(reading.windows, spaces: reading.spaces), spaces: reading.spaces,
                             names: reading.names)
    }

    @objc func arrange(_ sender: Any?) {
        guard let current = prefs.apps() else { return fail("dock order: the Dock's apps can't be read, so nothing changed") }
        guard let reading = read() else { return fail("dock order: the desktops can't be read, so nothing changed") }
        let plan = plan(current, reading)
        guard confirm(Self.arrangeAlert(plan.groups)) == .alertFirstButtonReturn else { return }
        // Arranged again with nothing changed since: Put Back still goes to the order from before the first time.
        let saved = store.load()
        let original = DockOrderStore.original(saved, current: current)
        do {
            try store.save(.init(original: original, arranged: plan.tiles, date: now()))
        } catch {
            return fail("dock order: the order from before couldn't be saved (\(error.localizedDescription)), so nothing changed")
        }
        guard write(plan.tiles, else: current) else {
            if let saved { try? store.save(saved) } else { store.clear() }
            return fail("dock order: the new order didn't read back as written, so the Dock keeps the one it had")
        }
        restart(plan.tiles, "arranged by desktop (\(DockArrange.preview(plan.groups)))")
    }

    @objc func putBack(_ sender: Any?) {
        guard let saved = store.load() else { return fail("dock order: there's no order saved to put back") }
        guard let current = prefs.apps() else { return fail("dock order: the Dock's apps can't be read, so nothing changed") }
        let grouped = grouping()
        let alert: NSAlert
        if grouped {
            let added = addedWhileOpen()
            let changes = DockGroupModel.userChanges(original: saved.original, current: current, added: added)
            let ours = current.filter { DockGroupModel.key($0).map(added.contains) == true }.map(DockArrange.label)
            alert = Self.putBackGroupedAlert(kept: changes.kept, removed: changes.removed, putIn: ours)
        } else {
            let changes = DockArrange.identity(current) == DockArrange.identity(saved.arranged) ? nil
                : DockArrange.changes(from: saved.arranged, to: current)
            alert = Self.putBackAlert(changes)
        }
        guard confirm(alert) == .alertFirstButtonReturn else { return }
        // Off first, so grouping doesn't put its order back over this one.
        if grouped { endGrouping() }
        guard write(saved.original, else: current) else {
            return fail("dock order: the order from before didn't read back as written, so the Dock keeps the one it has")
        }
        store.clear()
        restart(saved.original, grouped ? "put back as it was before it was grouped by desktop, and grouping turned off"
                                        : "put back as it was before it was arranged")
    }

    // Writes, and reads it back exactly; if it doesn't, writes back what was there.
    private func write(_ tiles: [DockArrange.Tile], else previous: [DockArrange.Tile]) -> Bool {
        if prefs.setApps(tiles), let back = prefs.apps(), DockArrange.data(back) == DockArrange.data(tiles) { return true }
        _ = prefs.setApps(previous)
        return false
    }

    private func restart(_ written: [DockArrange.Tile], _ what: String) {
        guard let pid = process.pid() else { return report("dock order: \(what); the Dock isn't running, so it shows when it starts") }
        guard process.quit(pid) else { return report("dock order: \(what); the Dock couldn't be restarted, so it shows at its next start") }
        afterQuit(pid) { [weak self] running in
            guard let self else { return }
            let kept = self.prefs.apps().map(DockArrange.identity) == DockArrange.identity(written)
            self.report("dock order: \(what); "
                        + (running ? "the Dock restarted" : "the Dock didn't come back within \(Int(Self.restartWait)) s")
                        + (kept ? "" : ", and its apps read back different"))
        }
    }

    private func fail(_ line: String) {
        report(line)
        beep()
    }

    static func waitForNewDock(_ old: pid_t, _ done: @escaping (Bool) -> Void) {
        let deadline = Date().addingTimeInterval(restartWait)
        func check() {
            if let pid = DockProcess().pid(), pid != old { return done(true) }
            guard Date() < deadline else { return done(false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: check)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: check)
    }

    // Main thread: each open window's app and Spaces, the most recently used first, as Alt-Tab lists them; one the window
    // server can't place but that's on screen counts as on the desktop showing.
    static func liveReading() -> Reading? {
        let bundles = Dictionary(NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0.bundleIdentifier) },
                                 uniquingKeysWith: { first, _ in first })
        return reading(of: SwitcherSource.regularApps(), bundles: bundles, recent: Settings.focusHistory)
    }

    // Any thread, with the apps, their bundle IDs and the focus order read on the main thread.
    static func reading(of apps: [SwitcherSource.App], bundles: [pid_t: String?], recent: [CGWindowID]) -> Reading? {
        guard let displays = Desktops.managedDisplaySpaces() else { return nil }
        let spaces = SwitcherGroups.spaces(in: displays)
        let showing = spaces.filter(\.isCurrent).map(\.id)
        let (entries, unread) = SwitcherSource.reading(of: apps, recent: recent)
        let windows = entries.map { entry in
            DockArrange.Window(bundleID: bundles[entry.pid] ?? nil,
                               spaces: entry.spaces.isEmpty && entry.isOnCurrentSpace ? showing : entry.spaces)
        }
        let ids = spaces.map(\.id)
        return Reading(windows: windows, spaces: ids,
                       names: SwitcherGroups.names(in: displays, of: Set(ids), lookup: SwitcherGroups.boundedLookup), showing: showing,
                       listed: Set(entries.compactMap(\.windowID)), unread: unread)
    }

    static func arrangeAlert(_ groups: [DockArrange.Group]) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Arrange the Dock by Desktop?"
        alert.informativeText = groups.map { "\($0.name): \($0.labels.joined(separator: ", "))" }.joined(separator: "\n")
            + "\n\nThe Dock restarts once, so it's gone for a moment. Only the apps kept in the Dock move; open apps that "
            + "aren't kept stay where the Dock puts them. Put Back the Dock's Order, on the Desktops page, brings back the "
            + "order it has now."
        alert.addButton(withTitle: "Arrange")
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    // Put Back while the Dock is grouped by desktop: what the user changed since grouping began undone, and what grouping
    // put in while open taken off.
    static func putBackGroupedAlert(kept: [String], removed: [String], putIn: [String]) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Put Back the Dock's Order?"
        var lines = ["Grouping by desktop turns off, and the Dock goes back to the order it had before grouping began, its gaps included."]
        if !putIn.isEmpty { lines.append("Put in while open: \(putIn.joined(separator: ", ")). They come off it.") }
        if !kept.isEmpty { lines.append("Put in the Dock since: \(kept.joined(separator: ", ")). They come off it again.") }
        if !removed.isEmpty { lines.append("Taken off since: \(removed.joined(separator: ", ")). They come back.") }
        alert.informativeText = lines.joined(separator: "\n") + "\n\nThe Dock restarts once. To keep your own changes since, "
            + "turn off Groups the Dock by Desktop instead."
        alert.addButton(withTitle: "Put Back")
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    static func putBackAlert(_ changes: Changes?) -> NSAlert {
        let alert = NSAlert()
        if let changes {
            alert.messageText = "The Dock Has Changed Since It Was Arranged"
            var lines: [String] = []
            if !changes.added.isEmpty { lines.append("Put in the Dock since: \(changes.added.joined(separator: ", ")). They come off it again.") }
            if !changes.removed.isEmpty { lines.append("Taken off since: \(changes.removed.joined(separator: ", ")). They come back.") }
            if changes.moved { lines.append("Its apps have been moved since, and that order goes.") }
            alert.informativeText = lines.joined(separator: "\n")
                + "\n\nPut back the order from before it was arranged anyway? The Dock restarts once."
        } else {
            alert.messageText = "Put Back the Dock's Order?"
            alert.informativeText = "The Dock goes back to the order it had before it was arranged, its gaps included, and restarts once."
        }
        alert.addButton(withTitle: "Put Back")
        alert.addButton(withTitle: "Cancel")
        return alert
    }
}
