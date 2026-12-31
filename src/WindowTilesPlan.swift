import CoreGraphics
import Foundation

// Which windows are arranged and which tile each gets. Pure, on frames in the Accessibility space, as ScreenArea's.
enum WindowTilesPlan {
    static let columnChoices = 1...6
    static let rowChoices = 1...4

    // A window as the window server lists it.
    struct Seen: Equatable {
        let id: CGWindowID
        let pid: pid_t
        let frame: CGRect
    }

    // Front to back, as CGWindowListCopyWindowInfo lists what's on screen. Only the ordinary level: a window kept above
    // the others isn't one to tile.
    static func seen(_ info: [[String: Any]]) -> [Seen] {
        info.compactMap { window in
            guard (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let id = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            return Seen(id: id, pid: pid, frame: frame)
        }
    }

    // Not a sheet, panel or dialog, and neither minimized nor full screen.
    static func isOrdinary(role: String?, subrole: String?, minimized: Bool, fullScreen: Bool) -> Bool {
        role == "AXWindow" && subrole == "AXStandardWindow" && !minimized && !fullScreen
    }

    // The screen with most of the window; nil if it's on none.
    static func screen(of window: CGRect, in areas: [ScreenArea]) -> Int? {
        let shares = areas.map { area -> CGFloat in
            let part = area.frame.intersection(window)
            return part.isNull ? 0 : part.width * part.height
        }
        guard let most = shares.max(), most > 0 else { return nil }
        return shares.firstIndex(of: most)
    }

    // Row by row from the top left, as snapping cuts the screen.
    static func tiles(_ area: ScreenArea, _ grid: SnapGrid) -> [CGRect] {
        (0..<grid.rows).flatMap { row in
            (0..<grid.columns).map { SnapGeometry.pane(area, grid, column: $0, row: row) }
        }
    }

    // The tile's top left; a window bigger than its tile moves back from the screen's edge until all of it shows, or as
    // much as can.
    static func origin(of size: CGSize, in tile: CGRect, within visible: CGRect) -> CGPoint {
        CGPoint(x: max(visible.minX, min(tile.minX, visible.maxX - size.width)),
                y: max(visible.minY, min(tile.minY, visible.maxY - size.height)))
    }

    // The tile for each window, front to back. The front ones get a tile each and the rest are laid out the same way
    // behind them, so no tile gets more than one window over another.
    static func assign(_ windows: [CGRect], to tiles: [CGRect], within visible: CGRect) -> [Int] {
        stride(from: 0, to: windows.count, by: tiles.count).flatMap { start in
            layer(Array(windows[start..<min(start + tiles.count, windows.count)]), tiles, visible)
        }
    }

    // A window nearest to one tile gets it, the front window first when two want the same; so windows in their tiles
    // stay, and one dragged onto another's tile takes it. Then the others get the nearest tile left, among them windows
    // as near to several tiles, like a maximized one.
    private static func layer(_ windows: [CGRect], _ tiles: [CGRect], _ visible: CGRect) -> [Int] {
        let distances = windows.map { window in tiles.map { distance(from: window, to: $0, within: visible).rounded() } }
        var free = Set(tiles.indices)
        var result = [Int?](repeating: nil, count: windows.count)
        for (window, distance) in distances.enumerated() {
            let nearest = distance.min()!
            let tile = distance.firstIndex(of: nearest)!
            guard distance.lastIndex(of: nearest) == tile, free.remove(tile) != nil else { continue }
            result[window] = tile
        }
        for (window, distance) in distances.enumerated() where result[window] == nil {
            result[window] = free.min { (distance[$0], $0) < (distance[$1], $1) }
            free.remove(result[window]!)
        }
        return result.map { $0! }
    }

    // From the window's middle to the tile, none once it's inside; for a window longer than the tile, from where it is to
    // where it would go, as an app that won't shrink one leaves it past its tile, and it must still count as there.
    static func distance(from window: CGRect, to tile: CGRect, within visible: CGRect) -> CGFloat {
        let goal = origin(of: window.size, in: tile, within: visible)
        return hypot(window.width > tile.width ? window.minX - goal.x : max(tile.minX - window.midX, 0, window.midX - tile.maxX),
                     window.height > tile.height ? window.minY - goal.y : max(tile.minY - window.midY, 0, window.midY - tile.maxY))
    }
}
