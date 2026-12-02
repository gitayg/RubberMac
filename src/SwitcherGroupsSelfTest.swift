import AppKit

// --selftest previews, the part about desktops: Alt-Tab's windows grouped by desktop on made-up Spaces and windows
// (two displays, a renamed desktop, a full-screen app, windows that can't be placed), then the grouped grid drawn off
// screen, light and dark, to PNGs beside the other one.
extension WindowThumbnails {
    private struct Placed: SwitcherPlaced {
        let windowID: CGWindowID?
        var isMinimized = false
        let spaces: [UInt64]
    }

    static func groupingChecks(png: URL, check: (Bool, String) -> Void) -> [String] {
        var lines: [String] = []
        func ids<T: SwitcherOrderable>(_ items: [T]) -> [CGWindowID] { items.compactMap(\.windowID) }
        func space(_ id: UInt64, _ type: Int, _ extra: [String: Any] = [:]) -> [String: Any] {
            let base: [String: Any] = ["ManagedSpaceID": id, "type": type, "uuid": "U\(id)"]
            return base.merging(extra) { first, _ in first }
        }
        let displays: [[String: Any]] = [
            ["Display Identifier": "AAAA", "Current Space": ["ManagedSpaceID": 10],
             "Spaces": [space(10, 0), space(11, 0), space(12, 4, ["TileLayoutManager": ["TileSpaces": [["appName": "Safari", "pid": 900_001] as [String: Any]]]])]],
            ["Display Identifier": "BBBB", "Current Space": ["ManagedSpaceID": 20], "Spaces": [space(20, 0), space(21, 0)]],
        ]
        let spaces = SwitcherGroups.spaces(in: displays)
        check(spaces.map(\.id) == [10, 11, 12, 20, 21] && spaces.filter(\.isCurrent).map(\.id) == [10, 20],
              "the Spaces in Mission Control's order, display by display, the showing ones known (\(spaces.map(\.id)))")

        // The hard case: the desktop showing has a minimized window, which the old order put after another desktop's.
        let three = [Placed(windowID: 1, spaces: [10]), Placed(windowID: 2, spaces: [11]),
                     Placed(windowID: 3, isMinimized: true, spaces: [10])]
        let flat = SwitcherModel.ordered(three, recent: [1, 3, 2], zOrder: [1])
        let byDesktop = SwitcherGroups.grouped(flat, recent: [1, 3, 2], onScreen: [1], spaces: spaces).items
        let quick = SwitcherModel.initialSelection(count: byDesktop.count, reverse: false) ?? 0
        check(ids(flat) == [1, 2, 3] && ids(byDesktop) == [1, 3, 2] && byDesktop[quick].windowID == 3,
              "a quick Alt-Tab stays on this desktop: \(ids(byDesktop)) picks \(byDesktop[quick].windowID ?? 0), "
              + "where the order across desktops (\(ids(flat))) went to another desktop")

        // In switch order, as SwitcherModel.ordered gives it.
        let ordered = [
            Placed(windowID: 1, spaces: [10]), Placed(windowID: 2, spaces: [20]), Placed(windowID: 3, spaces: [11]),
            Placed(windowID: 4, spaces: [21]), Placed(windowID: 5, spaces: [12]),
            Placed(windowID: 6, isMinimized: true, spaces: [10]), Placed(windowID: 7, spaces: []),
            Placed(windowID: 8, isMinimized: true, spaces: [11]), Placed(windowID: 9, spaces: []),
            Placed(windowID: 10, spaces: [10, 11, 20, 21]),
        ]
        let recent: [CGWindowID] = [1, 4, 3, 5]
        let result = SwitcherGroups.grouped(ordered, recent: recent, onScreen: [1, 2, 9, 10], spaces: spaces)
        let groups = result.groups
        func members(_ g: Int) -> [CGWindowID] { groups.indices.contains(g) ? ids(Array(result.items[groups[g].range])) : [] }
        check(members(0) == [1, 2, 6, 9, 10],
              "first, every display's showing desktop, in switch order: its minimized window, an on-screen one the window "
              + "server can't place and one on all desktops too (\(members(0)))")
        check(groups.map(\.place) == [.current, .space(21), .space(11), .space(12), .unknown],
              "then the other desktops, the one used last first, and the windows that can't be placed last (\(groups.map(\.place)))")
        check(members(1) == [4] && members(2) == [3, 8] && members(3) == [5] && members(4) == [7],
              "each other group keeps the switch order, minimized last (\((1..<groups.count).map(members)))")
        check(ids(result.items).sorted() == Array(1...10) && result.items.count == ordered.count,
              "every window is in exactly one group")
        check(groups.first?.spaces == [10, 20], "the first group is named after the showing desktops that hold its windows (\(groups.first?.spaces ?? []))")
        let unused = SwitcherGroups.grouped(ordered, recent: [], onScreen: [1, 2, 9, 10], spaces: spaces).groups.map(\.place)
        check(unused == [.current, .space(11), .space(12), .space(21), .unknown],
              "with no window used yet, the other desktops in Mission Control's order (\(unused))")
        let unread = SwitcherGroups.grouped(ordered, recent: recent, onScreen: [1], spaces: [])
        check(unread.groups.count == 1 && ids(unread.items) == ids(ordered),
              "without the window server's Spaces, one group in the order it came")
        let alone = SwitcherGroups.grouped(Array(ordered.prefix(1)) + [Placed(windowID: 6, isMinimized: true, spaces: [10])],
                                           recent: recent, onScreen: [1], spaces: spaces)
        check(alone.groups.count == 1, "all on the desktop showing: one group, so the grid has no headers")

        // Names as the desktop-name card gives them: a renamed desktop, a full-screen app, a name two displays share.
        var lookup = DesktopNames.Lookup()
        lookup.app = { $0 == 900_001 ? ("Safari", "com.apple.Safari") : nil }
        lookup.title = { _, _ in nil }
        lookup.windowOwners = { _ in [] }
        let store = DesktopNameStore.inMemory(["desktop:U11": "Work"])
        let names = SwitcherGroups.names(in: displays, of: [10, 11, 12, 20, 21], store: store, lookup: lookup)
        check(names == [10: "Desktop 1", 11: "Work", 12: "Safari", 20: "Desktop 1", 21: "Desktop 2"],
              "each desktop's name: \(names.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" })")
        let headers = SwitcherGroups.named(groups, spaces: spaces, names: names, screenName: { "Screen \($0)" }).map(\.name)
        check(headers == ["Desktop 1 (Screen AAAA) · Desktop 1 (Screen BBBB)", "Desktop 2", "Work", "Safari", SwitcherGroups.otherWindows],
              "headers, the screen added where two displays' desktops share a name: \(headers)")

        // The grid: up to four groups fit on a 14-inch screen with nothing to scroll.
        let area = NSSize(width: 1512 * 0.96 - 24, height: 949 * 0.96 - 24)
        let sets = [[6, 3, 1], [4, 4], [2, 1, 1, 1], [9, 5, 2, 1], [12, 3]]
        let fitting = sets.map { counts -> (fits: Bool, width: Int) in
            let (tile, columns, height) = SwitcherPanel.layout(groups: counts, fitting: area)
            let rows = counts.reduce(0) { $0 + ($1 + columns - 1) / columns }
            let full = CGFloat(rows) * tile.height + CGFloat(counts.count) * SwitcherPanel.headerHeight
            return (full <= area.height && height == full && CGFloat(columns) * tile.width <= area.width,
                    Int(tile.width - 2 * SwitcherTileView.padding))
        }
        check(fitting.allSatisfy(\.fits), "groups of \(sets) fit with nothing to scroll, pictures \(fitting.map(\.width)) points wide")

        // The made-up windows of the other picture, on Desktop 1 (showing), Work and the full-screen Safari.
        let me = getpid()
        let screen = NSScreen.screens.first?.frame.size ?? NSSize(width: 1512, height: 982)
        let (w, h) = (screen.width, screen.height)
        let fake: [(String, String, Bool, [UInt64])] = [
            ("Microsoft Teams", "Chat", false, [10]), ("Microsoft Outlook", "Inbox", false, [10]),
            ("Finder", "Downloads", true, [10]), ("Notes", "Plans", false, [11]), ("Terminal", "Build", false, [11]),
            ("Calendar", "Week", false, [11]), ("Safari", "A wide page", false, [12]),
        ]
        let entries = fake.enumerated().map { i, item in
            SwitcherEntry(window: AX.app(me), pid: me, windowID: CGWindowID(905_000 + i), appName: item.0, title: item.1,
                          isMinimized: item.2, frame: CGRect(x: w * 0.1, y: h * 0.1, width: w * 0.6, height: h * 0.6),
                          isOnCurrentSpace: item.3 == [10], spaces: item.3)
        }
        let oneDisplay = Array(spaces.prefix(3))
        let drawn = SwitcherGroups.grouped(entries, recent: [905_000, 905_006, 905_003], onScreen: [905_000, 905_001],
                                           spaces: oneDisplay)
        let drawnGroups = SwitcherGroups.named(drawn.groups, spaces: oneDisplay, names: names, screenName: { _ in nil })
        let pictures = WindowThumbnails()
        for i in fake.indices where i != 2 {
            pictures.pictures[CGWindowID(905_000 + i)] = sample(NSSize(width: w * 0.6, height: h * 0.6), hue: CGFloat(i) / 7)
        }
        let panel = SwitcherPanel()
        var clicked: [Int] = []
        panel.onClick = { clicked.append($0) }
        var views: [NSView] = []
        for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            NSApp.appearance = NSAppearance(named: look)
            let view = panel.makeContent(drawn.items, selected: 1, fitting: NSScreen.screens.first?.visibleFrame.size ?? screen,
                                         pictures: pictures, groups: drawnGroups)
            view.appearance = NSAppearance(named: look)
            let file = png.deletingPathExtension().appendingPathExtension("grouped-\(name).png")
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: file)
            }
            check(FileManager.default.fileExists(atPath: file.path), "drew the grouped switcher, \(name): \(file.path)")
            views.append(view)
        }
        NSApp.appearance = nil

        func grid(in view: NSView) -> NSView? {
            (view.subviews.compactMap { $0 as? NSScrollView }.first)?.documentView
        }
        let document = views.last.flatMap(grid)
        let headerViews = (document?.subviews ?? []).compactMap { $0 as? NSTextField }
        let tiles = (document?.subviews ?? []).compactMap { $0 as? SwitcherTileView }
        check(headerViews.map(\.stringValue) == drawnGroups.map(\.name),
              "a header over each group, in order: \(headerViews.map(\.stringValue))")
        let rowsApart = zip(drawnGroups, drawnGroups.dropFirst()).allSatisfy { earlier, later in
            let lastTop = tiles[earlier.range.upperBound - 1].frame.minY
            let header = headerViews[drawnGroups.firstIndex(of: later)!].frame
            return header.minY >= lastTop + tiles[0].frame.height - 1 && tiles[later.range.lowerBound].frame.minY >= header.maxY
        }
        check(tiles.count == entries.count && rowsApart,
              "each group starts a row of its own, under its header (tile tops \(tiles.map { Int($0.frame.minY) }))")
        let tabOrder = (0..<drawn.items.count).reduce(into: [1]) { order, _ in
            order.append(SwitcherModel.step(order.last!, count: drawn.items.count, reverse: false))
        }.dropLast()
        check(tabOrder.map { tiles[$0].windowID } == tabOrder.map { drawn.items[$0].windowID },
              "Tab goes through the tiles in the groups' order")
        if let later = drawnGroups.last {
            let target = tiles[later.range.lowerBound]
            let down = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                          context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            clicked = []
            views.last.flatMap { $0.hitTest(target.convert(NSPoint(x: 40, y: 20), to: $0)) }?.mouseDown(with: down)
            check(clicked == [later.range.lowerBound], "a click on the last group's first window picks it (picked \(clicked))")
        }
        let single = panel.makeContent(Array(drawn.items.prefix(3)), selected: 1, fitting: screen, pictures: nil,
                                       groups: [SwitcherGroups.Group(place: .current, spaces: [10], range: 0..<3, name: "Desktop 1")])
        check((grid(in: single)?.subviews ?? []).allSatisfy { !($0 is NSTextField) }, "one group has no header, as before")
        lines.append("grouped picture: \(drawnGroups.map { "\($0.name) \($0.range.count)" })")
        return lines
    }
}
