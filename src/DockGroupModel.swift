import AppKit

// The Dock grouped by desktop, all the time: DockArrange's grouping of the kept apps (persistent-apps), redone whenever
// it no longer holds. An open app that isn't kept, with a window, is kept while it's open, in its group, and taken off
// again once it quits. RubberMAC remembers which apps it put in, so it never takes off one the user kept, and what the
// user changed between regroups wins: an app kept by hand is the user's from then on, one taken off by hand (RubberMAC's
// or the user's) is never put in again while open, and the order the user gives apps stays within each group (the
// grouping is stable), though an app dragged into another desktop's group goes back to its own. Pure, so the self-test
// can hand it made-up Docks, windows and Spaces.
enum DockGroupModel {
    typealias Tile = DockArrange.Tile

    // A regular app that's running.
    struct App: Equatable {
        let bundleID: String?
        // Its bundle, symlinks resolved.
        let path: String
        let name: String
    }

    // What RubberMAC remembers between regroups, each app by its key.
    struct Memory: Equatable {
        // Put in the Dock by RubberMAC while open; taken off again when they quit.
        var added: [String] = []
        // Taken off by hand: never put in again while open.
        var declined: [String] = []
        // The kept apps as RubberMAC last saw or wrote them, so the user's changes since can be told from its own.
        var seen: [String] = []
    }

    struct Plan {
        var tiles: [Tile]
        var groups: [DockArrange.Group]
        // What to remember once these tiles are written: what was put in and taken off included.
        var memory: Memory
        // What to remember at once, written or not: only the user's own changes, and the Dock as it is now. What RubberMAC
        // put in stays its own until the tile that's taken off is really gone.
        var noticed: Memory
        // By name, for the log.
        var putIn: [String] = []
        var takenOff: [String] = []
        var keptByHand: [String] = []
        var removedByHand: [String] = []
    }

    static let finder = "com.apple.finder"

    // An app tile's key: its bundle ID, else its place on disk; nil for a gap.
    static func key(_ tile: Tile) -> String? {
        guard !DockArrange.isSpacer(tile) else { return nil }
        if let id = DockArrange.bundleID(tile) { return id }
        let url = ((tile["tile-data"] as? [String: Any])?["file-data"] as? [String: Any])?["_CFURLString"] as? String
        return "url:" + (url ?? DockArrange.label(tile))
    }

    static func key(_ app: App) -> String { app.bundleID ?? "url:" + URL(fileURLWithPath: app.path, isDirectory: true).absoluteString }

    static func keys(_ tiles: [Tile]) -> [String] { tiles.compactMap(key) }

    // What makes two Docks the same here: each app by its key, each gap as a gap. Not the URL string, which the Dock
    // may write its own way once it has read a tile RubberMAC made.
    static func shape(_ tiles: [Tile]) -> [String] { tiles.map { key($0) ?? "gap" } }

    // A tile for an app as the Dock writes one; the Dock fills in the rest (its bookmark, dates, GUID) as it reads it.
    static func tile(for app: App) -> Tile {
        var data: [String: Any] = ["file-label": app.name, "file-type": 41, "dock-extra": false,
                                   "file-data": ["_CFURLString": URL(fileURLWithPath: app.path, isDirectory: true).absoluteString,
                                                 "_CFURLStringType": 15] as [String: Any]]
        if let id = app.bundleID { data["bundle-identifier"] = id }
        return ["tile-type": "file-tile", "tile-data": data]
    }

    // What's in a and not in b, as many times as a has it more often.
    static func minus(_ a: [String], _ b: [String]) -> [String] {
        var left = b
        var out: [String] = []
        for key in a {
            if let found = left.firstIndex(of: key) { left.remove(at: found) } else { out.append(key) }
        }
        return out
    }

    // Never put in: Finder (always in the Dock, outside the kept apps), RubberMAC itself, one with no bundle ID (it can't
    // be placed on a desktop), and one macOS runs from a translocated copy (its path goes when it quits).
    static func mayPutIn(_ app: App, me: String?) -> Bool {
        guard let id = app.bundleID else { return false }
        return id != finder && id != me && !app.path.contains("/AppTranslocation/")
    }

    // tiles: the Dock's kept apps now; places: each app's desktop by bundle ID (DockArrange.places); spaces: Mission
    // Control's order.
    static func plan(_ tiles: [Tile], apps: [App], places: [String: UInt64], spaces: [UInt64], names: [UInt64: String],
                     memory: Memory, me: String? = Bundle.main.bundleIdentifier) -> Plan {
        var memory = memory
        var plan = Plan(tiles: [], groups: [], memory: memory, noticed: memory)
        let current = keys(tiles)

        // The user's changes since RubberMAC last looked.
        for key in Set(minus(current, memory.seen)) {
            memory.added.removeAll { $0 == key }
            memory.declined.removeAll { $0 == key }
            plan.keptByHand.append(name(of: key, in: tiles))
        }
        for key in Set(minus(memory.seen, current)) where !current.contains(key) {
            memory.added.removeAll { $0 == key }
            if !memory.declined.contains(key) { memory.declined.append(key) }
            plan.removedByHand.append(apps.first { self.key($0) == key }?.name ?? key)
        }
        memory.seen = current
        plan.noticed = memory

        // What RubberMAC put in comes off once it has quit.
        let running = Set(apps.map(key))
        var out = tiles
        for key in memory.added where !running.contains(key) {
            if let found = out.firstIndex(where: { self.key($0) == key }) {
                plan.takenOff.append(DockArrange.label(out[found]))
                out.remove(at: found)
            }
        }
        memory.added.removeAll { !running.contains($0) }

        // An open app with a window on a desktop goes in, unless it's kept already or was taken off by hand.
        var kept = Set(keys(out))
        for app in apps where mayPutIn(app, me: me) {
            let key = key(app)
            guard !kept.contains(key), !memory.declined.contains(key), let id = app.bundleID, let space = places[id],
                  spaces.contains(space) else { continue }
            out.append(tile(for: app))
            kept.insert(key)
            if !memory.added.contains(key) { memory.added.append(key) }
            plan.putIn.append(app.name)
        }

        let arranged = DockArrange.arranged(out, places: places, spaces: spaces, names: names)
        plan.tiles = arranged.tiles
        plan.groups = arranged.groups
        plan.memory = memory
        return plan
    }

    private static func name(of key: String, in tiles: [Tile]) -> String {
        tiles.first { self.key($0) == key }.map(DockArrange.label) ?? key
    }

    // Grouping turned off: the user's own kept apps back in the order saved when grouping began, its gaps included;
    // without what RubberMAC put in while open, without the ones the user took off since, and with the ones the user kept
    // since, each after the app it follows now.
    static func restored(original: [Tile], current: [Tile], added: [String]) -> [Tile] {
        var ours = added
        let users = current.filter { tile in
            guard let key = key(tile) else { return false }
            if let found = ours.firstIndex(of: key) {
                ours.remove(at: found)
                return false
            }
            return true
        }
        var left = keys(users)
        var out: [(tile: Tile, original: Bool, matched: Bool)] = original.compactMap { tile in
            guard let key = key(tile) else { return (tile, true, true) }
            guard let found = left.firstIndex(of: key) else { return nil }
            left.remove(at: found)
            return (tile, true, false)
        }
        var anchor = -1
        for tile in users {
            let key = key(tile)
            if let found = out.indices.first(where: { out[$0].original && !out[$0].matched && self.key(out[$0].tile) == key }) {
                out[found].matched = true
                anchor = found
            } else {
                out.insert((tile, false, true), at: anchor + 1)
                anchor += 1
            }
        }
        return out.map(\.tile)
    }

    // The user's own changes since grouping began, by name: kept by hand since, and taken off since.
    static func userChanges(original: [Tile], current: [Tile], added: [String]) -> (kept: [String], removed: [String]) {
        let mine = minus(keys(current), added)
        let before = keys(original)
        let kept = minus(mine, before).map { key in name(of: key, in: current) }
        let removed = minus(before, mine).map { key in name(of: key, in: original) }
        return (kept, removed)
    }

    // MARK: When to regroup

    // How long the groups must have stayed the same, and the least time between two restarts of the Dock.
    static let settleTime: TimeInterval = 2.5
    static let floor: TimeInterval = 10
    // How far the pointer must be from the Dock as it stands in view, and the band along the screen's edge where it
    // would bring an auto-hidden Dock up.
    static let margin: CGFloat = 40
    static let edgeBand: CGFloat = 8
    // How long the pointer must have been still: a hand on its way to the Dock would otherwise reach it while the Dock
    // restarts, and it comes up.
    static let stillTime: TimeInterval = 1

    // What the Dock and the pointer are doing, read when a regroup is due.
    struct Gate: Equatable {
        // An auto-hidden Dock, or the Dock of a full-screen Space.
        var dockHides = true
        var showing = DockDimModel.Showing.hidden
        var pointerNearDock = false
        var buttonDown = false
        // The Dock's own menu, or a drag of its icons, under way.
        var dockMenu = false
        // RubberMAC's own Move-to menu, its drag of a Dock icon, or its window menu.
        var ownBusy = false
        var missionControl = false
        var locked = false
        // Since the pointer last moved or a button was last pressed or let go.
        var pointerStillFor: TimeInterval = .infinity
    }

    // A Dock that hides: only while it's out of view and the pointer is away from its edge. One that stays: only while
    // the pointer is away from it (it blinks then). Only with the pointer still for stillTime. Never during a menu, a
    // drag, a press or Mission Control.
    static func allows(_ gate: Gate) -> Bool {
        guard !gate.buttonDown, !gate.dockMenu, !gate.ownBusy, !gate.missionControl, !gate.locked, !gate.pointerNearDock,
              gate.pointerStillFor >= stillTime else { return false }
        return !gate.dockHides || gate.showing == .hidden
    }

    // The last check before writing: a plan with more apps than the Dock keeps now plus the ones put in this time, or an
    // app more times than the Dock has it now (twice where it had it once, say), is refused, with why. The planner never
    // makes either (the self-test shows it); this is the guard rail should that ever change.
    static func refusal(_ plan: Plan, current: [Tile]) -> String? {
        let planned = keys(plan.tiles), now = keys(current)
        if planned.count > now.count + plan.putIn.count {
            return "it had \(planned.count) apps where the Dock keeps \(now.count) and \(plan.putIn.count) were put in"
        }
        for key in Set(planned) {
            let times = planned.filter { $0 == key }.count, before = now.filter { $0 == key }.count
            if times > max(before, 1) { return "\(name(of: key, in: plan.tiles)) would be in the Dock \(times) times, where it's \(before) now" }
        }
        return nil
    }

    // shown: the Dock's strip as it stands in view (in Accessibility's coordinates).
    static func nearDock(_ point: CGPoint, shown: CGRect, screen: CGRect?, edge: FullScreenDock.Edge) -> Bool {
        if shown.insetBy(dx: -margin, dy: -margin).contains(point) { return true }
        guard let screen, screen.insetBy(dx: -1, dy: -1).contains(point) else { return false }
        switch edge {
        case .bottom: return point.y >= screen.maxY - edgeBand
        case .left: return point.x <= screen.minX + edgeBand
        case .right: return point.x >= screen.maxX - edgeBand
        }
    }

    // since: when the groups last changed; lastRestart: when the Dock was last restarted.
    static func due(since: TimeInterval, lastRestart: TimeInterval, now: TimeInterval) -> Bool {
        now - since >= settleTime && now - lastRestart >= floor
    }

    // How a restart went: milliseconds until the new Dock answered (nil if not within restartWait), and if it came into
    // view after that (an auto-hidden one), how long after, where the pointer was then (points from the Dock's edge of
    // the screen) and whether a button was down.
    struct Back: Equatable {
        var ms: Int?
        var showedAfter: Int?
        var pointerFromEdge: Int?
        var buttonDown = false
    }

    // One line for the log: the desktops' groups, how, what came and went (the user's own changes noticed since the last
    // regroup too: kept: kept by hand; removed: taken off by hand), and how the Dock came back.
    static func line(_ plan: Plan, how: String, back: Back, kept: [String] = [], removed: [String] = []) -> String {
        let groups = plan.groups.filter { $0.space != nil }.map { "\($0.name): \(DockArrange.list($0.labels))" }
        var what = "dock order: grouped by desktop (\(groups.isEmpty ? "no desktop has an app open" : groups.joined(separator: " · "))) \(how)"
        if !plan.putIn.isEmpty { what += ", \(DockArrange.list(plan.putIn)) put in while open" }
        if !plan.takenOff.isEmpty { what += ", \(DockArrange.list(plan.takenOff)) taken off after quitting" }
        let keptByHand = kept + plan.keptByHand, removedByHand = removed + plan.removedByHand
        if !keptByHand.isEmpty { what += ", \(DockArrange.list(keptByHand)) kept by hand" }
        if !removedByHand.isEmpty { what += ", \(DockArrange.list(removedByHand)) taken off by hand" }
        return what + "; " + backText(back)
    }

    static func backText(_ back: Back) -> String {
        var text = back.ms.map { "the Dock back in \($0) ms" } ?? "the Dock didn't come back within \(Int(DockGrouper.restartWait)) s"
        if let after = back.showedAfter {
            text += ", and it showed itself \(after) ms after it came back (the pointer \(back.pointerFromEdge.map { "\($0) points" } ?? "an unknown way") "
                + "from the Dock's edge, \(back.buttonDown ? "a button down" : "no button down"))"
        }
        return text
    }
}
