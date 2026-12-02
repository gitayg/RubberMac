import AppKit

// What each display shows, named as Mission Control names it unless renamed in RubberMAC: "Desktop N" for an ordinary
// desktop, counting only the desktops, and the app's name for a full-screen app ("A & B" in split view). For a VM or
// remote desktop in full screen, its window's title (the VM's name), so two VMs read differently.
enum DesktopNames {
    struct Shown: Equatable {
        let display: String
        let space: UInt64
        let name: String
        let defaultName: String
        // What a rename is saved under; nil when it can't be told apart from others (an app with no bundle ID).
        let key: String?
    }

    struct Tile: Equatable {
        let app: String
        let bundleID: String?
        let title: String?
    }

    enum Kind: Equatable {
        case desktop(number: Int)
        case fullScreen([Tile])
    }

    struct Space: Equatable {
        let id: UInt64
        let uuid: String
        let kind: Kind
    }

    struct Screen: Equatable {
        let id: CGDirectDisplayID
        let identifier: String
        let frame: NSRect
    }

    // The system's side, swapped out by the self-test.
    struct Lookup {
        var app: (pid_t) -> (name: String, bundleID: String?)? = { pid in
            NSRunningApplication(processIdentifier: pid).map { ($0.localizedName ?? "", $0.bundleIdentifier) }
        }
        // A window's title through Accessibility, which lists the windows of the Space on screen.
        var title: (pid_t, CGWindowID) -> String? = { pid, id in
            AX.windows(of: pid).first { AX.windowID(of: $0) == id }.flatMap { AX.string($0, kAXTitleAttribute) }
        }
        var windowOwners: (UInt64) -> [pid_t] = DesktopNames.owners
    }

    // Space types in SLSCopyManagedDisplaySpaces.
    static let desktopType = 0
    static let fullScreenType = 4
    // The "Display Identifier" of the one row there is when displays don't have separate Spaces.
    static let sharedDisplays = "Main"

    static func read(store: DesktopNameStore = DesktopNameStore(), lookup: Lookup = Lookup()) -> [Shown]? {
        Desktops.managedDisplaySpaces().map { current(in: $0, lookup: lookup, store: store) }
    }

    static func current(in displays: [[String: Any]], lookup: Lookup, store: DesktopNameStore) -> [Shown] {
        displays.compactMap { display in
            guard let identifier = display["Display Identifier"] as? String,
                  let current = (display["Current Space"] as? [String: Any]).flatMap(spaceID),
                  let space = space(current, among: display["Spaces"] as? [[String: Any]] ?? [], lookup: lookup) else { return nil }
            let fallback = defaultName(space)
            let key = key(space)
            return Shown(display: identifier, space: current, name: key.flatMap(store.name) ?? fallback, defaultName: fallback, key: key)
        }
    }

    // Nil for a Space that isn't in the list, or isn't a desktop or a full-screen app.
    static func space(_ id: UInt64, among spaces: [[String: Any]], lookup: Lookup) -> Space? {
        var desktops = 0
        for space in spaces {
            let type = (space["type"] as? NSNumber)?.intValue
            if type == desktopType { desktops += 1 }
            guard spaceID(space) == id else { continue }
            let uuid = space["uuid"] as? String ?? ""
            switch type {
            case desktopType: return Space(id: id, uuid: uuid, kind: .desktop(number: desktops))
            case fullScreenType: return Space(id: id, uuid: uuid, kind: .fullScreen(tiles(of: space, lookup: lookup)))
            default: return nil
            }
        }
        return nil
    }

    // The apps of its tiles; else the app it names; else the apps whose windows are on it.
    static func tiles(of space: [String: Any], lookup: Lookup) -> [Tile] {
        func tile(pid: pid_t?, appName: String?, window: CGWindowID?, windowName: String?) -> Tile? {
            let app = pid.flatMap(lookup.app)
            guard let name = nonEmpty(appName) ?? nonEmpty(app?.name) else { return nil }
            let bundleID = app?.bundleID
            let title = isRemote(bundleID) ? nonEmpty(pid.flatMap { pid in window.flatMap { lookup.title(pid, $0) } }) ?? nonEmpty(windowName) : nil
            return Tile(app: name, bundleID: bundleID, title: title)
        }
        func number<T: FixedWidthInteger>(_ value: Any?) -> T? { (value as? NSNumber).map { T(truncatingIfNeeded: $0.int64Value) } }
        let listed = (space["TileLayoutManager"] as? [String: Any])?["TileSpaces"] as? [[String: Any]] ?? []
        let tiles = listed.compactMap {
            tile(pid: number($0["pid"]), appName: $0["appName"] as? String, window: number($0["TileWindowID"] ?? $0["fs_wid"]),
                 windowName: $0["name"] as? String)
        }
        if !tiles.isEmpty { return tiles }
        if let pid: pid_t = number(space["pid"]), let only = tile(pid: pid, appName: nil, window: number(space["fs_wid"]), windowName: nil) {
            return [only]
        }
        guard let id = spaceID(space) else { return [] }
        var seen = Set<pid_t>()
        return lookup.windowOwners(id).filter { seen.insert($0).inserted }.compactMap { tile(pid: $0, appName: nil, window: nil, windowName: nil) }
    }

    static func defaultName(_ space: Space) -> String {
        switch space.kind {
        case .desktop(let number):
            return "Desktop \(number)"
        case .fullScreen(let tiles):
            var seen = Set<String>()
            let names = tiles.map { $0.title ?? $0.app }.filter { seen.insert($0).inserted }
            return names.isEmpty ? "Full Screen" : names.joined(separator: " & ")
        }
    }

    // A desktop by its own ID, which macOS keeps. A full-screen Space is made anew each time an app goes full screen,
    // so it's the app's; a VM's or remote desktop's is the app's and its window's title, one per VM.
    static func key(_ space: Space) -> String? {
        switch space.kind {
        case .desktop:
            return space.uuid.isEmpty ? "space:\(space.id)" : "desktop:\(space.uuid)"
        case .fullScreen(let tiles):
            let parts = tiles.compactMap { tile in tile.bundleID.map { isRemote($0) ? "\($0)|\(tile.title ?? "")" : $0 } }
            return parts.isEmpty || parts.count < tiles.count ? nil : "app:" + parts.joined(separator: "+")
        }
    }

    static func isRemote(_ bundleID: String?) -> Bool { bundleID.map(AppLists.remote.contains) ?? false }

    // The displays now showing a Space other than the one they showed before. One not seen before hasn't changed.
    static func changed(_ now: [Shown], since before: [String: UInt64]) -> [Shown] {
        now.filter { shown in before[shown.display].map { $0 != shown.space } ?? false }
    }

    static func spaces(of shown: [Shown]) -> [String: UInt64] {
        Dictionary(shown.map { ($0.display, $0.space) }, uniquingKeysWith: { first, _ in first })
    }

    static func screen(for identifier: String, in screens: [Screen]) -> Screen? {
        if identifier == sharedDisplays { return screens.first }
        return screens.first { $0.identifier.caseInsensitiveCompare(identifier) == .orderedSame }
    }

    static func screens() -> [Screen] {
        NSScreen.screens.compactMap { screen in
            screen.displayID.map { Screen(id: $0, identifier: BackgroundDimFront.identifier(of: $0), frame: screen.frame) }
        }
    }

    // The apps with ordinary windows on the Space, RubberMAC aside: its own name shows on every Space.
    static func owners(on space: UInt64) -> [pid_t] {
        let me = ProcessInfo.processInfo.processIdentifier
        let pids = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier).filter { $0 > 0 && $0 != me })
        return (SpaceWindows.windows(of: pids, on: [space]) ?? []).map(\.pid)
    }

    static func spaceID(_ space: [String: Any]) -> UInt64? {
        ((space["ManagedSpaceID"] ?? space["id64"]) as? NSNumber)?.uint64Value
    }

    private static func nonEmpty(_ name: String?) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        return name
    }
}

// Names given in RubberMAC, in its settings unless the self-test hands it a store of its own.
final class DesktopNameStore {
    private let load: () -> [String: String]
    private let save: ([String: String]) -> Void

    init(load: @escaping () -> [String: String] = { Settings.desktopNames },
         save: @escaping ([String: String]) -> Void = { Settings.desktopNames = $0 }) {
        self.load = load
        self.save = save
    }

    static func inMemory(_ names: [String: String] = [:]) -> DesktopNameStore {
        var names = names
        return DesktopNameStore(load: { names }, save: { names = $0 })
    }

    var all: [String: String] { load() }

    func name(for key: String) -> String? { load()[key] }

    // Nil or blank goes back to the default.
    func set(_ name: String?, for key: String) {
        var names = load()
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            names[key] = name
        } else {
            names.removeValue(forKey: key)
        }
        save(names)
    }
}
