import AppKit

// Every desktop and full-screen app of each display, in Mission Control's order, named and keyed as the name card does,
// so each can be renamed without going to it.
extension DesktopNames {
    struct Listed: Equatable {
        let desktop: Shown
        let isShowing: Bool
        let isFullScreen: Bool
    }

    struct Display: Equatable {
        let identifier: String
        let name: String?
        let desktops: [Listed]
    }

    static func all(in displays: [[String: Any]], lookup: Lookup, store: DesktopNameStore,
                    screenName: (String) -> String? = { _ in nil }) -> [Display] {
        displays.compactMap { display in
            guard let identifier = display["Display Identifier"] as? String else { return nil }
            let current = (display["Current Space"] as? [String: Any]).flatMap(spaceID)
            let list = display["Spaces"] as? [[String: Any]] ?? []
            let desktops = list.compactMap(spaceID).compactMap { id -> Listed? in
                guard let space = space(id, among: list, lookup: lookup) else { return nil }
                let fallback = defaultName(space)
                let key = key(space)
                let shown = Shown(display: identifier, space: id, name: key.flatMap(store.name) ?? fallback, defaultName: fallback, key: key)
                let fullScreen: Bool
                if case .fullScreen = space.kind { fullScreen = true } else { fullScreen = false }
                return Listed(desktop: shown, isShowing: id == current, isFullScreen: fullScreen)
            }
            return Display(identifier: identifier, name: screenName(identifier), desktops: desktops)
        }
    }
}

extension AppDelegate {
    static let desktopsPageID = "desktops"

    func desktopsPage(_ facts: SettingsFacts) -> SettingsPage {
        var sections = [SettingsSection(title: nil, rows: [
            toggle("Shows the Desktop's Name When It Changes", #selector(toggleDesktopName), on: Settings.desktopNameEnabled,
                   note: "In the middle of the screen for a moment, however the desktop changed"),
            toggle("Groups the Dock by Desktop", #selector(toggleDockGroup), on: Settings.dockGroupEnabled,
                   note: "Each desktop's apps together in the Dock, open ones too while they're open; regrouped while the Dock is out of view"),
            toggle("Shows Each Desktop's Name over Its Apps", #selector(toggleDesktopBar), on: Settings.desktopBarEnabled,
                   note: "A fence over each desktop's apps in the Dock, the one you're on filled in; click one to go there"),
            toggle("Moves Apps Between Desktops from the Dock", #selector(toggleDockMove), on: Settings.dockMoveEnabled,
                   note: "Right-click an app in the Dock to move all its windows to another desktop, or drag its icon up onto another desktop's fence"),
            toggle("Dims Dock Apps on Other Desktops", #selector(toggleDockDim), on: Settings.dockDimEnabled,
                   note: "An app whose windows are all on other desktops looks faded in the Dock"),
        ])]
        let intro = SettingsRow.note("Type a name for any desktop and press ↩ to rename it; leave it empty for its usual name. "
                                     + "Mission Control keeps its own labels.")
        let displays = (facts.desktops ?? []).filter { !$0.desktops.isEmpty }
        if displays.isEmpty {
            sections.append(SettingsSection(title: "Names", rows: [.note("The list of desktops can't be read right now")]))
        }
        for (index, display) in displays.enumerated() {
            let title = displays.count > 1 ? display.name ?? "Display \(index + 1)" : "Names"
            sections.append(SettingsSection(title: title, rows: (index == 0 ? [intro] : []) + display.desktops.map(desktopRow)))
        }
        sections.append(dockArrangeSection(facts))
        return SettingsPage(id: Self.desktopsPageID, title: "Multi-Desktop", symbol: "rectangle.split.3x1.fill", tint: .systemGreen,
                            sections: sections)
    }

    // Its usual name, and in the field the one given; one that can't be told apart from others can't be renamed.
    private func desktopRow(_ listed: DesktopNames.Listed) -> SettingsRow {
        let desktop = listed.desktop
        var about = [listed.isFullScreen ? "Full screen" : nil, listed.isShowing ? "Showing now" : nil].compactMap { $0 }
        guard let key = desktop.key else {
            about.append("Can't be told apart from others, so it can't be renamed")
            return SettingsRow(title: desktop.defaultName, note: about.joined(separator: " · "), control: .none)
        }
        return SettingsRow(title: desktop.defaultName, note: about.isEmpty ? nil : about.joined(separator: " · "),
                           control: .textField(desktop.name == desktop.defaultName ? "" : desktop.name, placeholder: desktop.defaultName),
                           target: DesktopRenamer(desktop: desktop, key: key, renaming: desktopRenaming),
                           action: #selector(DesktopRenamer.rename(_:)))
    }

    func readDesktops() -> [DesktopNames.Display]? {
        Desktops.managedDisplaySpaces().map {
            DesktopNames.all(in: $0, lookup: SwitcherGroups.boundedLookup, store: desktopRenaming.store, screenName: SwitcherGroups.screenName)
        }
    }

    @objc func toggleDesktopName() {
        Settings.desktopNameEnabled.toggle()
        desktopName.isEnabled = Settings.desktopNameEnabled
    }
}

// While the Desktops page is showing: a desktop switched to, added, removed, or an app going full screen or leaving it
// shows on the page. macOS says when the desktop on screen changes; for the rest the window server's list is looked at
// again each second, and the page drawn again only when it differs.
final class DesktopsPageWatcher {
    static let interval: TimeInterval = 1

    var read: () -> [[String: Any]]? = Desktops.managedDisplaySpaces
    var onChange: () -> Void = {}
    private var timer: Timer?
    private var observer: NSObjectProtocol?
    private var last: [String] = []

    var isWatching: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        last = Self.signature(read())
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in self?.check() }
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                                     object: nil, queue: .main) { [weak self] _ in self?.check() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        observer.map(NSWorkspace.shared.notificationCenter.removeObserver)
        observer = nil
    }

    func check() {
        let now = Self.signature(read())
        guard now != last else { return }
        last = now
        onChange()
    }

    // What the page is made from: each display's Spaces, their kinds and apps, and the one on screen.
    static func signature(_ displays: [[String: Any]]?) -> [String] {
        guard let displays else { return ["unreadable"] }
        return displays.map { display in
            let current = (display["Current Space"] as? [String: Any]).flatMap(DesktopNames.spaceID).map(String.init) ?? "-"
            let spaces = (display["Spaces"] as? [[String: Any]] ?? []).map { space in
                let tiles = ((space["TileLayoutManager"] as? [String: Any])?["TileSpaces"] as? [[String: Any]] ?? []).map {
                    "\($0["pid"] ?? "")/\($0["appName"] ?? "")/\($0["name"] ?? "")"
                }
                return "\(DesktopNames.spaceID(space).map(String.init) ?? "?"):\(space["type"] ?? "")" + "[\(tiles.joined(separator: ","))]"
            }
            return "\(display["Display Identifier"] ?? "")@\(current)=" + spaces.joined(separator: ";")
        }
    }
}
