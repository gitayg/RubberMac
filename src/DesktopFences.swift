import AppKit

// The fences over the Dock's icons: a thin bracket over each desktop's group of icons, with the desktop's name centred on
// it. Which desktop an icon is comes from where its app is (DockPlaces), not from how the Dock was last grouped. A fence
// goes from an icon of its desktop to the last icon of that desktop before anything that ends the group: another
// desktop's icon, a gap, the divider, a folder or the Trash. Among the kept apps, which RubberMAC groups, icons in between
// with no window placed (an app whose windows closed since the regroup, one kept but not open) are spanned with the rest,
// as they stand in that desktop's group; none of them starts or ends a fence. In the Dock's own section of open apps,
// whose order is the Dock's, such an icon ends the fence. So a fence never spans another desktop's icon, and an
// app with no window open, on its own, has none. Pure, so the self-test can hand it made-up Docks. Rectangles are in
// Accessibility's coordinates (top left of the primary screen).
enum DesktopFenceModel {
    struct Fence: Equatable {
        let space: UInt64
        let name: String
        let isCurrent: Bool
        // Its icons: their indices among the Dock's items, and from the first icon's near edge to the last's far edge
        // along the strip (left to right under a Dock at the bottom, top to bottom beside one on the left or right).
        let items: ClosedRange<Int>
        let start: CGFloat
        let end: CGFloat
    }

    // A fence's window, in its own coordinates (top-left origin), and where it goes along the strip.
    struct Layout: Equatable {
        let size: CGSize
        // The bracket, along the strip, from and to.
        let from: CGFloat
        let to: CGFloat
        let label: CGRect
        // The window's near edge along the strip, from the strip's start as it was when the icons were read.
        let offset: CGFloat
    }

    static let labelHeight: CGFloat = 16
    // The window's depth: the label, and the bracket's ends reaching down toward the icons.
    static let height: CGFloat = 20
    static let labelPadding: CGFloat = 7
    static let maxTextWidth: CGFloat = 150
    // Past its icons on either side, a label may reach into the room beside them, up to half of it less this.
    static let labelSpacing: CGFloat = 6
    static let outerRoom: CGFloat = 40
    // Beside a Dock on the left or right: the bracket's ends reach this far toward the icons, the label beyond.
    static let tick: CGFloat = 6

    // Each Dock item's desktop: its app's, by the app's most recently used window (places, by bundle ID), as the grouping
    // places it, so a kept copy of an open app that isn't the copy running (Claude kept four times, two copies open) is
    // that app's desktop too; nil for everything else (an app with no window, one not open at all, a gap, a folder, the Trash).
    static func spaces(of items: [DockDimModel.Item], apps: [DockGroupModel.App], places: [String: UInt64]) -> [UInt64?] {
        let byPath = Dictionary(apps.map { ($0.path, $0.bundleID) }, uniquingKeysWith: { first, _ in first })
        return items.map { item in
            guard item.isApp, let path = item.path, let id = byPath[path] ?? nil else { return nil }
            return places[id]
        }
    }

    // The kept apps' stretch of the Dock's items: after Finder, as many items as the Dock keeps tiles (gaps included),
    // when the item after them is the divider; nil when that can't be told.
    static func keptSection(_ items: [DockDimModel.Item], keptTiles: Int?) -> Range<Int>? {
        guard let keptTiles, keptTiles > 0, items.count > keptTiles + 1, items[0].isApp, !items[keptTiles + 1].isApp else { return nil }
        return 1..<(keptTiles + 1)
    }

    // takeIn: where icons with no window placed are spanned (the kept section; everywhere by default).
    static func fences(_ items: [DockDimModel.Item], spaces: [UInt64?], names: [UInt64: String], showing: Set<UInt64>,
                       takeIn: Range<Int> = 0..<Int.max, edge: FullScreenDock.Edge) -> [Fence] {
        var fences: [Fence] = []
        var index = 0
        while index < items.count {
            guard let space = index < spaces.count ? spaces[index] : nil else { index += 1; continue }
            var last = index
            var next = index + 1
            while next < items.count, next < spaces.count, items[next].isApp {
                if let other = spaces[next] {
                    guard other == space else { break }
                    last = next
                } else if !takeIn.contains(next) {
                    break
                }
                next += 1
            }
            let first = DockDimModel.iconSquare(of: items[index].frame), final = DockDimModel.iconSquare(of: items[last].frame)
            fences.append(Fence(space: space, name: names[space] ?? "Desktop", isCurrent: showing.contains(space), items: index...last,
                                start: edge == .bottom ? first.minX : first.minY, end: edge == .bottom ? final.maxX : final.maxY))
            index = last + 1
        }
        return fences
    }

    // Each fence's window. Under a Dock at the bottom the label is centred on the bracket and as wide as its text,
    // unless that reaches past half the room to the next fence, when it's cut; beside one on the left or right it's
    // beside the bracket. stripStart: the strip's left (or top) when the icons were read.
    static func layouts(_ fences: [Fence], textWidths: [CGFloat], stripStart: CGFloat, edge: FullScreenDock.Edge) -> [Layout] {
        fences.indices.map { index in
            let fence = fences[index]
            let text = index < textWidths.count ? textWidths[index] : 0
            let wanted = (min(text, maxTextWidth) + 2 * labelPadding).rounded(.up)
            let span = fence.end - fence.start
            switch edge {
            case .bottom:
                let before = index > 0 ? (fence.start - fences[index - 1].end) / 2 - labelSpacing / 2 : outerRoom
                let after = index + 1 < fences.count ? (fences[index + 1].start - fence.end) / 2 - labelSpacing / 2 : outerRoom
                let width = min(wanted, span + 2 * max(0, min(before, after)))
                let labelStart = ((fence.start + fence.end) / 2 - width / 2).rounded()
                let near = min(fence.start, labelStart), far = max(fence.end, labelStart + width)
                return Layout(size: CGSize(width: far - near, height: height), from: fence.start - near, to: fence.end - near,
                              label: CGRect(x: labelStart - near, y: 0, width: width, height: labelHeight), offset: near - stripStart)
            case .left, .right:
                let labelY = ((span - labelHeight) / 2).rounded()
                let x = edge == .left ? tick + 2 : 0
                return Layout(size: CGSize(width: tick + 2 + wanted, height: span), from: 0, to: span,
                              label: CGRect(x: x, y: labelY, width: wanted, height: labelHeight), offset: fence.start - stripStart)
            }
        }
    }

    // Where a fence's window goes by the strip as it stands now: just past it on the screen's side, clear of magnified
    // icons (lift), at its place along the strip.
    static func frame(_ layout: Layout, strip: CGRect, edge: FullScreenDock.Edge, lift: CGFloat = 0) -> CGRect {
        let away = DesktopBarModel.gap + lift
        switch edge {
        case .bottom:
            return CGRect(x: strip.minX + layout.offset, y: strip.minY - away - layout.size.height, width: layout.size.width, height: layout.size.height)
        case .left:
            return CGRect(x: strip.maxX + away, y: strip.minY + layout.offset, width: layout.size.width, height: layout.size.height)
        case .right:
            return CGRect(x: strip.minX - away - layout.size.width, y: strip.minY + layout.offset, width: layout.size.width, height: layout.size.height)
        }
    }

    // The strip's start and its length along the Dock, which the fences' places are measured from.
    static func start(of strip: CGRect, edge: FullScreenDock.Edge) -> CGFloat { edge == .bottom ? strip.minX : strip.minY }
    static func length(of strip: CGRect, edge: FullScreenDock.Edge) -> CGFloat { edge == .bottom ? strip.width : strip.height }

    // What the fences are made from, to tell when the Dock's icons changed: each item's bundle, whether it's running,
    // and its place and size along the strip (not across it, which changes as an auto-hidden Dock comes and goes).
    static func signature(_ items: [DockDimModel.Item], strip: CGRect, edge: FullScreenDock.Edge) -> [String] {
        let start = start(of: strip, edge: edge)
        return ["\(Int(length(of: strip, edge: edge)))"] + items.map { item in
            let along = edge == .bottom ? (item.frame.minX - start, item.frame.width) : (item.frame.minY - start, item.frame.height)
            return "\(item.path ?? (item.isApp ? "app" : "-")) \(item.isRunning) \(Int(along.0)) \(Int(along.1))"
        }
    }
}
