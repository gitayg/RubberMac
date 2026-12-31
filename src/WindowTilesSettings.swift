import AppKit

// What the Tile Windows card shows, so the self-test can build it for any screens.
struct WindowTileFacts {
    struct Screen {
        let id: CGDirectDisplayID
        let key: String
        let name: String
        var grid = SnapGrid.standard
        var note: String?
    }

    var screens: [Screen] = []
    var keyOn = true
}

extension Settings {
    static var windowTilesKeyEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "windowTilesKeyEnabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "windowTilesKeyEnabled") }
    }

    // Each screen's columns and rows, by vendor, model and serial as CameraArea keys a screen.
    private static var windowTileGrids: [String: [Int]] {
        get { UserDefaults.standard.dictionary(forKey: "windowTileGrids") as? [String: [Int]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "windowTileGrids") }
    }

    static func windowTileGrid(_ screen: String) -> SnapGrid {
        guard let saved = windowTileGrids[screen], saved.count == 2, WindowTilesPlan.columnChoices.contains(saved[0]),
              WindowTilesPlan.rowChoices.contains(saved[1]) else { return .standard }
        return SnapGrid(columns: saved[0], rows: saved[1])
    }

    static func setWindowTileGrid(_ grid: SnapGrid, for screen: String) {
        windowTileGrids[screen] = [grid.columns, grid.rows]
    }
}

extension WindowTiles {
    static let sectionTitle = "Tile Windows"
    static let keyTitle = "⌃⌘T Tiles the Screen Under the Pointer"
    static let keyNote = "Everywhere but remote desktops, so ⌃⌘T no longer adds to Finder's sidebar"
    static let needsAccessibility = "Needs Accessibility, on the Permissions page"
    // Unseen in a screen's row, so searching for them finds it.
    static let searchWords = "Tile Windows\nColumns\nRows\nGrid"
}

extension AppDelegate {
    func readWindowTiles() -> WindowTileFacts {
        let tiles = WindowTiles.shared
        tiles.onChange = { [weak self] in
            if self?.settingsPanel.shown == "windows" { self?.settingsPanel.reloadIfShown() }
        }
        return WindowTileFacts(screens: tiles.system.screens().map {
            WindowTileFacts.Screen(id: $0.id, key: $0.key, name: $0.name, grid: Settings.windowTileGrid($0.key), note: tiles.notes[$0.id])
        }, keyOn: Settings.windowTilesKeyEnabled)
    }

    // On the Windows page, right after Window Snapping.
    func windowTileSections(_ facts: SettingsFacts) -> [SettingsSection] {
        var rows = facts.tiles.screens.map { screen in
            let note = facts.permissions.accessibility ? screen.note : WindowTiles.needsAccessibility
            let view = WindowTiles.shared.row(for: screen.id)
            view.show(screen.name, grid: screen.grid, note: note)
            view.onGrid = { [weak self] in
                Settings.setWindowTileGrid($0, for: screen.key)
                // Two screens of one model without serial numbers share a grid.
                self?.settingsPanel.reloadIfShown()
            }
            view.onTile = { [weak self] in self?.tileWindows(on: screen.id) }
            return SettingsRow(title: screen.name, note: [note, WindowTiles.searchWords].compactMap { $0 }.joined(separator: "\n"),
                               control: .custom(view))
        }
        rows.append(accessToggle(WindowTiles.keyTitle, #selector(toggleWindowTilesKey), on: facts.tiles.keyOn, facts, note: WindowTiles.keyNote))
        return [SettingsSection(title: WindowTiles.sectionTitle, rows: rows)]
    }

    // Without Accessibility the press brings up macOS's question, so the panel gets out of the way.
    func tileWindows(on screen: CGDirectDisplayID) {
        let tiles = WindowTiles.shared
        guard tiles.system.isTrusted() else {
            settingsPanel.close(returningFocus: false)
            tiles.system.askForAccess()
            return
        }
        tiles.arrange(screen)
    }

    @objc func toggleWindowTilesKey() {
        Settings.windowTilesKeyEnabled.toggle()
        WindowTiles.shared.applyKey()
        if needsAccess { WindowTiles.shared.system.askForAccess() }
    }
}
