import AppKit

// The part of --selftest settings about each screen's snapping grid. Puts back every setting it changes.
enum SnapGridSelfTest {
    static func checks(_ delegate: AppDelegate, _ check: (Bool, String) -> Void) {
        let defaults = UserDefaults.standard, domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        let stored = defaults.persistentDomain(forName: domain) ?? [:]
        let names = ["snapGrids", "snapColumns", "snapRows"]
        defer { names.forEach { defaults.set(stored[$0], forKey: $0) } }
        names.forEach { defaults.removeObject(forKey: $0) }

        let laptop = WindowTileFacts.Screen(id: 9001, key: "1:2:3", name: "Built-in Retina Display")
        // A computer's extra screen, with the numbers RubberMAC gives it.
        let network = WindowTileFacts.Screen(id: 9002, key: "\(0x524D):1:\(ExtraScreenDisplay.serial("hc-1a2b3c4d"))", name: "pat-desk")
        func facts(_ screens: [WindowTileFacts.Screen]) -> SettingsFacts {
            var facts = SettingsFacts()
            facts.tiles.screens = screens
            return facts
        }
        func shown(_ screens: [WindowTileFacts.Screen]) -> [String] {
            delegate.snapGridRows(facts(screens)).map { row in
                guard case .popup(let items) = row.control else { return row.title }
                return "\(row.title): \(items.filter { $0.state == .on }.map(\.title).joined(separator: " and "))"
            }
        }
        func choose(_ title: String, in row: Int, _ screens: [WindowTileFacts.Screen]) {
            guard case .popup(let items) = delegate.snapGridRows(facts(screens))[row].control,
                  let item = items.first(where: { $0.title == title }) else { return check(false, "\(title) can be chosen") }
            delegate.setSnapGrid(item)
        }

        check(shown([laptop]) == ["Grid: 2 columns × 2 rows"], "with one screen it's just Grid, 2 × 2 to begin with")
        defaults.set(3, forKey: "snapColumns")
        check(shown([laptop, network]) == ["Grid on Built-in Retina Display: 3 columns × 2 rows", "Grid on pat-desk: 3 columns × 2 rows"],
              "with more, one each, and all start with the grid chosen in 1.36: \(shown([laptop, network]))")
        choose("4 columns × 1 row", in: 1, [laptop, network])
        choose("2 columns × 3 rows", in: 0, [laptop, network])
        check(shown([laptop, network]) == ["Grid on Built-in Retina Display: 2 columns × 3 rows", "Grid on pat-desk: 4 columns × 1 row"],
              "a computer's extra screen and the Mac's own each keep their own: \(shown([laptop, network]))")
        check(shown([laptop]) == ["Grid: 2 columns × 3 rows"] && shown([network, laptop])[0] == "Grid on pat-desk: 4 columns × 1 row", "also after one goes and comes back")
        for junk in [[1, 2], [5, 1], [2, 4], [2]] as [Any] + ["junk"] {
            defaults.set([laptop.key: junk], forKey: "snapGrids")
            if Settings.snapGrid(laptop.key) != SnapGrid(columns: 3, rows: 2) { check(false, "\(junk) stored isn't used") }
        }

        // On the screens that are here now, through what snapping itself reads.
        let keys = NSScreen.screens.compactMap { $0.displayID.map(CameraArea.key) }
        let grids = keys.indices.map { Settings.snapGridChoices[($0 + 5) % Settings.snapGridChoices.count] }
        for (key, grid) in zip(keys, grids) { Settings.setSnapGrid(grid, for: key) }
        check(WindowSnapper.screenAreas().map(\.grid) == keys.map(Settings.snapGrid) && (Set(keys).count < keys.count || keys.map(Settings.snapGrid) == grids),
              "⌘+arrows use each connected screen's own grid (\(keys.count) here)")
    }
}
