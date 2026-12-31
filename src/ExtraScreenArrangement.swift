import Foundation

// Where the added screens go among the Mac's own. macOS wants every screen to touch another along an edge and none to
// overlap, and leaves one that doesn't where it was without a word, so that's worked out here.
enum ExtraScreenArrangement {
    enum Side: String, CaseIterable, Codable {
        case left, right, above, below
        var title: String { ["Left of", "Right of", "Above", "Below"][Self.allCases.firstIndex(of: self)!] }
    }

    struct Wanted: Equatable {
        var size: CGSize
        // Nil for one that was never put anywhere: outermost on its side.
        var origin: CGPoint?
        var side = Side.left
    }

    // How far along an edge two screens touch at least, so the pointer gets across.
    static let contact: CGFloat = 60

    // Those that fit where they're wanted stay there, also when they only touch one another. The rest go to the nearest
    // free spot.
    static func resolve(_ wanted: [Wanted], around fixed: [CGRect]) -> [CGRect] {
        var placed = fixed, result = [CGRect?](repeating: nil, count: wanted.count)
        func place(_ index: Int, _ frame: CGRect) { result[index] = frame; placed.append(frame) }
        var waiting = wanted.indices.filter { wanted[$0].origin != nil }
        while !waiting.isEmpty {
            func frame(_ index: Int) -> CGRect { CGRect(origin: wanted[index].origin!, size: wanted[index].size) }
            if let next = waiting.firstIndex(where: { fits(frame($0), among: placed) }) {
                let index = waiting.remove(at: next)
                place(index, frame(index))
            } else {
                let index = waiting.removeFirst()
                place(index, nearest(to: frame(index), among: placed))
            }
        }
        for index in wanted.indices where result[index] == nil {
            place(index, beside(outermost(wanted[index].side, of: placed), wanted[index].side, size: wanted[index].size))
        }
        return result.map { $0! }
    }

    static func fits(_ frame: CGRect, among others: [CGRect]) -> Bool {
        others.isEmpty || (!others.contains { overlap($0, frame) } && others.contains { side(of: frame, to: $0) != nil })
    }

    // Which side of the other it touches, along an edge and not just at a corner.
    static func side(of frame: CGRect, to other: CGRect) -> Side? {
        let across = min(frame.maxX, other.maxX) - max(frame.minX, other.minX), down = min(frame.maxY, other.maxY) - max(frame.minY, other.minY)
        if down > 0, frame.maxX == other.minX { return .left }
        if down > 0, frame.minX == other.maxX { return .right }
        if across > 0, frame.maxY == other.minY { return .above }
        if across > 0, frame.minY == other.maxY { return .below }
        return nil
    }

    // Edges closer than pull to being level are made level, as when one is dragged by hand.
    static func nearest(to wanted: CGRect, among others: [CGRect], pull: CGFloat = 0) -> CGRect {
        let size = wanted.size, wanted = CGPoint(x: wanted.minX.rounded(), y: wanted.minY.rounded())
        // The places along one edge of the other: where it's wanted, level with its ends, and clear of each other screen.
        func along(_ want: CGFloat, _ length: CGFloat, _ low: CGFloat, _ high: CGFloat, _ stops: [(CGFloat, CGFloat)]) -> [CGFloat] {
            let touch = min(contact, length, high - low), least = low - length + touch, most = high - touch
            let near = min(max(want, least), most), level = [low, high - length]
            let first = level.min { abs($0 - near) < abs($1 - near) }.flatMap { abs($0 - near) <= pull ? $0 : nil } ?? near
            return ([first] + level + stops.flatMap { [$0.1, $0.0 - length] }).filter { (least...most).contains($0) }
        }
        let options = others.flatMap { other -> [CGPoint] in
            let ys = along(wanted.y, size.height, other.minY, other.maxY, others.map { ($0.minY, $0.maxY) })
            let xs = along(wanted.x, size.width, other.minX, other.maxX, others.map { ($0.minX, $0.maxX) })
            return ys.flatMap { [CGPoint(x: other.minX - size.width, y: $0), CGPoint(x: other.maxX, y: $0)] }
                + xs.flatMap { [CGPoint(x: $0, y: other.minY - size.height), CGPoint(x: $0, y: other.maxY)] }
        }
        func distance(_ point: CGPoint) -> CGFloat { hypot(point.x - wanted.x, point.y - wanted.y) }
        let best = options.filter { fits(CGRect(origin: $0, size: size), among: others) }.min { distance($0) < distance($1) }
        return CGRect(origin: best ?? wanted, size: size)
    }

    // Flush against it, tops or left edges level.
    static func beside(_ other: CGRect, _ side: Side, size: CGSize) -> CGRect {
        let origin = switch side {
        case .left: CGPoint(x: other.minX - size.width, y: other.minY)
        case .right: CGPoint(x: other.maxX, y: other.minY)
        case .above: CGPoint(x: other.minX, y: other.minY - size.height)
        case .below: CGPoint(x: other.minX, y: other.maxY)
        }
        return CGRect(origin: origin, size: size)
    }

    private static func outermost(_ side: Side, of screens: [CGRect]) -> CGRect {
        let found = switch side {
        case .left: screens.min { $0.minX < $1.minX }
        case .right: screens.max { $0.maxX < $1.maxX }
        case .above: screens.min { $0.minY < $1.minY }
        case .below: screens.max { $0.maxY < $1.maxY }
        }
        return found ?? .zero
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> Bool {
        a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY
    }
}
