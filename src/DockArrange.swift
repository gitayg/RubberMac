import AppKit

// The Dock's kept apps arranged by desktop, once, when asked: the ones with windows on each desktop together, in Mission
// Control's order, with a small gap between groups, then the ones with no window open, in the order they had. Only the
// kept apps (the Dock's persistent-apps) can be ordered; open apps that aren't kept sit in the Dock's own section, in an
// order no app sets. Nothing is added to the Dock or taken off it, and the user's own gaps go until Put Back.
enum DockArrange {
    typealias Tile = [String: Any]

    static let domain = "com.apple.dock"
    static let key = "persistent-apps"
    // The Dock's half-width gap, as `defaults write com.apple.dock persistent-apps -array-add` makes it.
    static let spacer: Tile = ["tile-type": "small-spacer-tile", "tile-data": [String: Any]()]
    static let noWindows = "No Window Open"
    static let shownPerGroup = 4

    struct Group: Equatable {
        // Nil for the apps with no window open, or none the window server can place.
        let space: UInt64?
        let name: String
        let labels: [String]
    }

    // What the Desktops page shows; preview is nil until the Dock and the windows have been read for it.
    struct Facts: Equatable {
        var readable = true
        var preview: String?
        var alreadyArranged = false
        var hasSaved = false
        // The Dock grouped by desktop all the time (DockGrouper): Arrange has nothing to do then.
        var grouping = false
    }

    // A window as the arrangement sees it: its app, and the Spaces the window server has it on.
    struct Window: Equatable {
        let bundleID: String?
        let spaces: [UInt64]
    }

    static func isSpacer(_ tile: Tile) -> Bool { (tile["tile-type"] as? String)?.hasSuffix("spacer-tile") == true }

    static func bundleID(_ tile: Tile) -> String? { (tile["tile-data"] as? [String: Any])?["bundle-identifier"] as? String }

    static func label(_ tile: Tile) -> String {
        (tile["tile-data"] as? [String: Any])?["file-label"] as? String ?? bundleID(tile) ?? "?"
    }

    // Each app's desktop: that of its most recently used window. windows: in switch order, the most recently used
    // first; spaces: Mission Control's order. A window on several Spaces goes by the first of them in that order.
    static func places(_ windows: [Window], spaces: [UInt64]) -> [String: UInt64] {
        let position = Dictionary(spaces.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var places: [String: UInt64] = [:]
        for window in windows {
            guard let id = window.bundleID, places[id] == nil,
                  let space = window.spaces.filter({ position[$0] != nil }).min(by: { position[$0]! < position[$1]! }) else { continue }
            places[id] = space
        }
        return places
    }

    static func arranged(_ tiles: [Tile], places: [String: UInt64], spaces: [UInt64],
                         names: [UInt64: String] = [:]) -> (tiles: [Tile], groups: [Group]) {
        var bySpace: [UInt64: [Tile]] = [:]
        var rest: [Tile] = []
        for tile in tiles where !isSpacer(tile) {
            if let id = bundleID(tile), let space = places[id], spaces.contains(space) {
                bySpace[space, default: []].append(tile)
            } else {
                rest.append(tile)
            }
        }
        var ordered: [(space: UInt64?, tiles: [Tile])] = []
        for space in spaces where bySpace[space] != nil && !ordered.contains(where: { $0.space == space }) {
            ordered.append((space, bySpace[space]!))
        }
        if !rest.isEmpty { ordered.append((nil, rest)) }
        var out: [Tile] = []
        for (index, group) in ordered.enumerated() {
            if index > 0 { out.append(spacer) }
            out += group.tiles
        }
        let groups = ordered.map { group in
            Group(space: group.space, name: group.space.map { names[$0] ?? "Desktop" } ?? noWindows, labels: group.tiles.map(label))
        }
        return (out, groups)
    }

    // What makes two orders the same to the user: each app by its bundle and place on disk, each gap as a gap. The Dock
    // fills in its own details (dates, bookmarks, a gap's GUID) as it reads them.
    static func identity(_ tiles: [Tile]) -> [String] {
        tiles.map { tile in
            if isSpacer(tile) { return "gap" }
            let url = ((tile["tile-data"] as? [String: Any])?["file-data"] as? [String: Any])?["_CFURLString"] as? String
            return "app:\(bundleID(tile) ?? label(tile))|\(url ?? "")"
        }
    }

    // Exactly what was read, for comparing: XML property lists write a dictionary's keys sorted.
    static func data(_ tiles: [Tile]) -> Data? {
        try? PropertyListSerialization.data(fromPropertyList: tiles, format: .xml, options: 0)
    }

    static func preview(_ groups: [Group]) -> String {
        groups.map { "\($0.name): \(list($0.labels))" }.joined(separator: " · ")
    }

    static func list(_ labels: [String]) -> String {
        guard labels.count > shownPerGroup else { return labels.joined(separator: ", ") }
        return labels.prefix(shownPerGroup).joined(separator: ", ") + " and \(labels.count - shownPerGroup) more"
    }

    // Since it was arranged: the apps put in the Dock and taken off it, by name.
    static func changes(from arranged: [Tile], to now: [Tile]) -> (added: [String], removed: [String], moved: Bool) {
        let before = identity(arranged), after = identity(now)
        var left = after
        var removed: [String] = []
        for (index, id) in before.enumerated() where id != "gap" {
            if let found = left.firstIndex(of: id) { left.remove(at: found) } else { removed.append(label(arranged[index])) }
        }
        var right = before
        var added: [String] = []
        for (index, id) in after.enumerated() where id != "gap" {
            if let found = right.firstIndex(of: id) { right.remove(at: found) } else { added.append(label(now[index])) }
        }
        return (added, removed, before != after && added.isEmpty && removed.isEmpty)
    }
}

protocol DockApps {
    func apps() -> [DockArrange.Tile]?
    func setApps(_ tiles: [DockArrange.Tile]) -> Bool
}

// The Dock's kept apps, read and written as `defaults` does; the self-test points it at a scratch file instead.
struct DockPreferences: DockApps {
    var domain = DockArrange.domain

    func apps() -> [DockArrange.Tile]? {
        CFPreferencesAppSynchronize(domain as CFString)
        return CFPreferencesCopyAppValue(DockArrange.key as CFString, domain as CFString) as? [DockArrange.Tile]
    }

    func setApps(_ tiles: [DockArrange.Tile]) -> Bool {
        CFPreferencesSetAppValue(DockArrange.key as CFString, tiles as CFArray, domain as CFString)
        return CFPreferencesAppSynchronize(domain as CFString)
    }
}

// The order the Dock had before it was arranged, and the one it was given, kept until Put Back.
struct DockOrderStore {
    struct Saved {
        let original: [DockArrange.Tile]
        let arranged: [DockArrange.Tile]
        let date: Date
    }

    static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ScreenTools/dock-order.plist")

    var url = defaultURL

    func load() -> Saved? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let original = plist["original"] as? [DockArrange.Tile], let arranged = plist["arranged"] as? [DockArrange.Tile] else { return nil }
        return Saved(original: original, arranged: arranged, date: plist["date"] as? Date ?? .distantPast)
    }

    func save(_ saved: Saved) throws {
        let plist: [String: Any] = ["original": saved.original, "arranged": saved.arranged, "date": saved.date]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    func clear() {
        try? FileManager.default.removeItem(at: url)
    }

    // The order to save as the one from before: what the Dock has now, unless it's still as it was last arranged (or
    // grouped), and then the one from before that.
    static func original(_ saved: Saved?, current: [DockArrange.Tile]) -> [DockArrange.Tile] {
        saved.flatMap { DockArrange.identity($0.arranged) == DockArrange.identity(current) ? $0.original : nil } ?? current
    }
}

// The Dock's process: it reads its kept apps as it starts, so a new order shows once it's quit; launchd starts it again
// at once, as after `killall Dock`.
struct DockProcess {
    var pid: () -> pid_t? = {
        NSRunningApplication.runningApplications(withBundleIdentifier: DockArrange.domain).first?.processIdentifier
    }
    var quit: (pid_t) -> Bool = { kill($0, SIGTERM) == 0 }
    // Whether it may be signalled, without signalling it.
    var mayQuit: (pid_t) -> Bool = { kill($0, 0) == 0 }
}
