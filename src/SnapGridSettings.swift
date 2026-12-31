import AppKit

// The snapping grid of each screen, a computer's extra screen included: vendor, model and serial tell them apart, as
// CameraArea keys a screen. One never set has the single grid that all screens had up to 1.36.
extension Settings {
    private static var snapGrids: [String: [Int]] {
        get { UserDefaults.standard.dictionary(forKey: "snapGrids") as? [String: [Int]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "snapGrids") }
    }

    static func snapGrid(_ screen: String) -> SnapGrid {
        guard let saved = snapGrids[screen], saved.count == 2, case let grid = SnapGrid(columns: saved[0], rows: saved[1]),
              snapGridChoices.contains(grid) else { return snapGridBefore }
        return grid
    }

    static func setSnapGrid(_ grid: SnapGrid, for screen: String) {
        snapGrids[screen] = [grid.columns, grid.rows]
    }
}

extension AppDelegate {
    // One screen: "Grid". More: one row each, by the screen's name.
    func snapGridRows(_ facts: SettingsFacts) -> [SettingsRow] {
        let screens = facts.tiles.screens
        return screens.map { screen in
            popup(screens.count == 1 ? "Grid" : "Grid on \(screen.name)", snapGridItems(screen.key))
        }
    }

    // Grouped by column count; 2 × 2 is halves and quarters, 3 × 2 thirds and sixths.
    private func snapGridItems(_ screen: String) -> [NSMenuItem] {
        let current = Settings.snapGrid(screen)
        return Settings.snapGridChoices.enumerated().flatMap { index, grid in
            let item = action("\(grid.columns) columns × \(grid.rows) row\(grid.rows == 1 ? "" : "s")",
                              #selector(setSnapGrid(_:)), on: grid == current, tag: index)
            item.representedObject = screen
            return index > 0 && grid.rows == 1 ? [.separator(), item] : [item]
        }
    }

    @objc func setSnapGrid(_ sender: NSMenuItem) {
        guard let screen = sender.representedObject as? String else { return }
        Settings.setSnapGrid(Settings.snapGridChoices[sender.tag], for: screen)
    }
}
