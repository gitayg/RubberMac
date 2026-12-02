import AppKit

// The Desktops page's Dock card: arrange the kept apps by desktop once, and put the order from before back. While the
// Dock is grouped by desktop all the time, Arrange has nothing to do, and Put Back turns the grouping off.
extension AppDelegate {
    func dockArrangeSection(_ facts: SettingsFacts) -> SettingsSection {
        let dock = facts.dock
        let note: String
        if dock.grouping {
            note = "Not needed while Groups the Dock by Desktop is on: the Dock stays in that order"
        } else if !dock.readable {
            note = "The Dock's list of apps can't be read"
        } else if let preview = dock.preview {
            note = dock.alreadyArranged ? "Already in this order: \(preview)" : preview
        } else {
            note = "The apps kept in the Dock, grouped by the desktop their windows are on"
        }
        let putBack: String
        if dock.grouping {
            putBack = dock.hasSaved ? "As it was before grouping began; grouping turns off" : "Once the Dock has been grouped"
        } else {
            putBack = dock.hasSaved ? "As it was before it was arranged" : "Once the Dock has been arranged"
        }
        let footer = dock.grouping
            ? "Grouping restarts the Dock while it's out of view, so it's gone for a moment then. Open apps that aren't kept in the "
                + "Dock are kept in their group while they're open and come off when they quit; turning grouping off takes them "
                + "off and puts your own apps back in the order from before, with what you kept or took off since."
            : "The Dock restarts once, so it's gone for a moment. Only the apps kept in the Dock move; open apps that "
                + "aren't kept stay in the Dock's own section."
        return SettingsSection(title: "Dock", rows: [
            SettingsRow(title: "Arrange the Dock by Desktop", note: note,
                        control: .button("Arrange…", enabled: dock.readable && !dock.alreadyArranged && !dock.grouping),
                        target: dockArranger, action: #selector(DockArranger.arrange(_:)), closesPanel: true),
            SettingsRow(title: "Put Back the Dock's Order", note: putBack,
                        control: .button("Put Back…", enabled: dock.hasSaved),
                        target: dockArranger, action: #selector(DockArranger.putBack(_:)), closesPanel: true),
            .note(footer),
        ])
    }

    // The preview reads every app's windows, so only while the Desktops page is the one chosen, and not while grouping.
    func readDockFacts() -> DockArrange.Facts {
        dockArranger.facts(preview: Settings.settingsPage == Self.desktopsPageID && !Settings.dockGroupEnabled)
    }
}
