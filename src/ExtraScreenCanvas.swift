import AppKit

// The screens as they stand, as in System Settings › Displays: the Mac's own stay where they are, and the other
// computers' are dragged to where they stand on the desk.
final class ExtraScreenCanvas: NSView, SettingsSlider {
    struct Tile: Equatable {
        enum Kind { case own, on, off }
        var id: String
        var name: String
        var frame: CGRect
        var kind: Kind
        var isMain = false
    }

    static let height: CGFloat = 210
    private static let margin = CGSize(width: 56, height: 30)
    // How close to level two edges are, on the canvas, for a dragged screen to be made level.
    private static let pull: CGFloat = 7

    var onPut: ((String, CGPoint) -> Void)?
    var onDragEnd: (() -> Void)?
    private(set) var tiles: [Tile] = []
    private var drag: (id: String, from: CGPoint, by: CGSize)?
    var isDragging: Bool { drag != nil }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: Self.height))
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ new: [Tile]) {
        guard new != tiles else { return }
        tiles = new
        setAccessibilityLabel("The screens, from left to right: " + new.sorted { $0.frame.minX < $1.frame.minX }
            .map { $0.name + ($0.kind == .off ? ", off" : "") }.joined(separator: "; "))
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    // MARK: Between the screens' points and the canvas

    private var union: CGRect { tiles.map(\.frame).reduce(CGRect.null) { $0.union($1) } }

    var scale: CGFloat {
        guard union.width > 0, union.height > 0 else { return 0.06 }
        return min((bounds.width - 2 * Self.margin.width) / union.width, (bounds.height - 2 * Self.margin.height) / union.height, 0.075)
    }

    func rect(_ frame: CGRect) -> CGRect {
        let scale = scale, union = union
        return CGRect(x: bounds.midX + (frame.minX - union.midX) * scale, y: bounds.midY + (frame.minY - union.midY) * scale,
                      width: frame.width * scale, height: frame.height * scale)
    }

    // Where the one being dragged goes when it's let go.
    private var landing: CGRect? {
        guard let drag, let tile = tiles.first(where: { $0.id == drag.id }) else { return nil }
        let wanted = tile.frame.offsetBy(dx: drag.by.width / scale, dy: drag.by.height / scale)
        return ExtraScreenArrangement.nearest(to: wanted, among: tiles.filter { $0.id != drag.id }.map(\.frame), pull: Self.pull / scale)
    }

    // MARK: Dragging

    private func movable(at point: CGPoint) -> Tile? { tiles.last { $0.kind != .own && rect($0.frame).contains(point) } }

    override func mouseDown(with event: NSEvent) { begin(convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) { go(to: convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) { end() }

    func begin(_ point: CGPoint) {
        drag = movable(at: point).map { ($0.id, point, .zero) }
        if drag != nil { NSCursor.closedHand.set() }
        needsDisplay = true
    }

    func go(to point: CGPoint) {
        guard let from = drag?.from else { return }
        drag?.by = CGSize(width: point.x - from.x, height: point.y - from.y)
        needsDisplay = true
    }

    func end() {
        guard let drag else { return }
        let landing = landing, isMoved = hypot(drag.by.width, drag.by.height) >= 2
        self.drag = nil
        NSCursor.openHand.set()
        needsDisplay = true
        if isMoved, let landing {
            if let index = tiles.firstIndex(where: { $0.id == drag.id }) { tiles[index].frame = landing }
            onPut?(drag.id, landing.origin)
        }
        onDragEnd?()
    }

    override func resetCursorRects() {
        for tile in tiles where tile.kind != .own { addCursorRect(rect(tile.frame), cursor: .openHand) }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        for tile in tiles where tile.id != drag?.id { draw(tile, in: rect(tile.frame)) }
        guard let drag, let tile = tiles.first(where: { $0.id == drag.id }) else { return }
        if let landing {
            let outline = NSBezierPath(roundedRect: rect(landing).insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
            outline.lineWidth = 1.5
            NSColor.controlAccentColor.setStroke()
            outline.stroke()
        }
        draw(tile, in: rect(tile.frame).offsetBy(dx: drag.by.width, dy: drag.by.height), alpha: 0.75)
    }

    private func draw(_ tile: Tile, in rect: CGRect, alpha: CGFloat = 1) {
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
        let fill: NSColor = switch tile.kind {
        case .own: .systemGray.withAlphaComponent(0.35)
        case .on: .controlAccentColor
        case .off: .quaternarySystemFill
        }
        fill.withAlphaComponent(fill.alphaComponent * alpha).setFill()
        shape.fill()
        (tile.kind == .off ? NSColor.tertiaryLabelColor : NSColor.separatorColor).setStroke()
        if tile.kind == .off { shape.setLineDash([4, 3], count: 2, phase: 0) }
        shape.lineWidth = 1
        shape.stroke()
        if tile.isMain {
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            NSColor.labelColor.withAlphaComponent(0.55).setFill()
            NSRect(x: rect.minX + 1, y: rect.minY + 1, width: rect.width - 2, height: 4).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        func line(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style])
        }
        let color: NSColor = switch tile.kind { case .own: .labelColor; case .on: .alternateSelectedControlTextColor; case .off: .secondaryLabelColor }
        var lines = [line(tile.name, 11, .medium, color)]
        if tile.kind == .off, rect.height > 40 { lines.append(line("Off", 10, .regular, color)) }
        // A long name takes two lines where the screen is tall enough.
        let width = max(0, rect.width - 12), most = CGSize(width: width, height: rect.height > 40 ? 30 : 15), options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        let heights = lines.map { min(most.height, $0.boundingRect(with: CGSize(width: width, height: 1000), options: options).height.rounded(.up)) }
        var y = rect.midY - heights.reduce(0, +) / 2
        for (text, height) in zip(lines, heights) {
            text.draw(with: NSRect(x: rect.minX + 6, y: y, width: width, height: height), options: options)
            y += height
        }
    }
}
