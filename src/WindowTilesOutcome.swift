// What a press did. App names only, never a window's title: the note and the log are made from it.
struct WindowTilesOutcome: Equatable {
    // Windows now in their tiles, those too big for theirs included.
    var arranged = 0
    // The app of each window still bigger than its tile, and of each that isn't where it was asked to go.
    var tooBig: [String] = []
    var stuck: [String] = []
    // Apps that didn't answer in time.
    var silent: [String] = []

    var note: String {
        var parts: [String] = []
        if arranged > 0 {
            parts.append("Arranged \(arranged) window\(arranged == 1 ? "" : "s")")
        } else {
            parts.append(stuck.isEmpty && silent.isEmpty ? "No open windows on this screen" : "No window could be moved")
        }
        if !tooBig.isEmpty { parts.append("\(tooBig.count) \(tooBig.count == 1 ? "is too big for its tile" : "are too big for their tiles") (\(Self.names(tooBig)))") }
        if !stuck.isEmpty { parts.append("\(stuck.count) wouldn't move (\(Self.names(stuck)))") }
        if !silent.isEmpty { parts.append("\(Self.names(silent)) didn't answer") }
        return parts.joined(separator: "; ")
    }

    func logLine(screen: String, grid: SnapGrid) -> String {
        "window tiles: \(screen), \(grid.columns) × \(grid.rows): \(note)"
    }

    private static func names(_ apps: [String]) -> String {
        Set(apps).sorted().joined(separator: ", ")
    }
}
