import AppKit

// One fence's window: exactly the fence's bracket and label, so a click anywhere else by the Dock goes where it always
// went. One level under the Dock's, so the name the Dock shows over an icon (in the Dock's own windows) draws over the
// fence, and still above every app's windows. It takes clicks but never the keyboard, never becomes key or main and
// never brings RubberMAC forward, so a click leaves the front app and the menu bar as they were. It's RubberMAC's own
// window, so Alt-Tab, layouts and the Dock menu leave it out.
final class DesktopBarPanel: NSPanel {
    static let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
    static let collection: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

    let fence = DesktopFenceView()

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1, height: DesktopFenceModel.height), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovable = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        level = Self.level
        collectionBehavior = Self.collection
        title = "Desktop Fence"
        fence.autoresizingMask = [.width, .height]
        contentView = fence
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// A fence: a thin bracket over a desktop's icons, with the desktop's name on it. No colour anywhere: the system's own
// label, separator and window colours, so it's grey in light and dark. The desktop you're on stands out by a filled
// label and a heavier bracket, the one under the pointer lightly, and the one a dragged Dock icon would be dropped on by
// a dashed ring. The first click counts even though RubberMAC isn't in front.
final class DesktopFenceView: NSView {
    var fence: DesktopFenceModel.Fence? { didSet { if fence != oldValue { needsDisplay = true } } }
    var layout: DesktopFenceModel.Layout? { didSet { if layout != oldValue { needsDisplay = true } } }
    var edge: FullScreenDock.Edge = .bottom { didSet { if edge != oldValue { needsDisplay = true } } }
    var marked = false { didSet { if marked != oldValue { needsDisplay = true } } }
    var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    var onClick: () -> Void = {}
    var onExit: () -> Void = {}
    private var tracking: NSTrackingArea?

    static let font = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let currentFont = NSFont.systemFont(ofSize: 11, weight: .bold)
    // Every colour a fence is drawn with.
    static let palette: [NSColor] = [.labelColor, .secondaryLabelColor, .separatorColor, .windowBackgroundColor]

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static func textWidth(_ name: String, current: Bool = false) -> CGFloat {
        (name as NSString).size(withAttributes: [.font: current ? currentFont : font]).width
    }

    override func mouseDown(with event: NSEvent) { onClick() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        tracking.map(removeTrackingArea)
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        onExit()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let fence, let layout else { return }
        let current = fence.isCurrent
        let label = layout.label
        // The bracket: a line along the icons with its ends turned toward them; under it a wider stroke in the window
        // colour, so it reads on a light background and a dark one.
        let bracket = NSBezierPath()
        let lineWidth: CGFloat = current ? 2 : 1.5
        switch edge {
        case .bottom:
            let y = label.midY, from = layout.from + lineWidth / 2, to = layout.to - lineWidth / 2, end = bounds.height - 1
            bracket.move(to: NSPoint(x: from, y: end))
            bracket.line(to: NSPoint(x: from, y: y))
            bracket.line(to: NSPoint(x: to, y: y))
            bracket.line(to: NSPoint(x: to, y: end))
        case .left, .right:
            let x = edge == .left ? DesktopFenceModel.tick : bounds.width - DesktopFenceModel.tick
            let near = edge == .left ? 1 : bounds.width - 1
            let from = layout.from + lineWidth / 2, to = layout.to - lineWidth / 2
            bracket.move(to: NSPoint(x: near, y: from))
            bracket.line(to: NSPoint(x: x, y: from))
            bracket.line(to: NSPoint(x: x, y: to))
            bracket.line(to: NSPoint(x: near, y: to))
        }
        bracket.lineCapStyle = .round
        bracket.lineJoinStyle = .round
        NSColor.windowBackgroundColor.withAlphaComponent(0.75).setStroke()
        bracket.lineWidth = lineWidth + 2
        bracket.stroke()
        (current ? NSColor.labelColor : NSColor.secondaryLabelColor).setStroke()
        bracket.lineWidth = lineWidth
        if marked { bracket.setLineDash([4, 2], count: 2, phase: 0) }
        bracket.stroke()

        // The label, over the line.
        let radius = label.height / 2
        let pill = NSBezierPath(roundedRect: label.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
        (current ? NSColor.labelColor : NSColor.windowBackgroundColor).setFill()
        pill.fill()
        if !current && hovered {
            NSColor.labelColor.withAlphaComponent(0.12).setFill()
            pill.fill()
        }
        if !current {
            NSColor.separatorColor.setStroke()
            pill.lineWidth = 1
            pill.stroke()
        }
        if marked {
            let ring = NSBezierPath(roundedRect: label.insetBy(dx: 1.5, dy: 1.5), xRadius: radius - 1.5, yRadius: radius - 1.5)
            ring.lineWidth = 2
            ring.setLineDash([3, 2], count: 2, phase: 0)
            (current ? NSColor.windowBackgroundColor : NSColor.labelColor).setStroke()
            ring.stroke()
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let font = current ? Self.currentFont : Self.font
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph,
                                                         .foregroundColor: current ? NSColor.windowBackgroundColor : NSColor.labelColor]
        let textHeight = ceil(font.ascender - font.descender)
        let text = CGRect(x: label.minX + DesktopFenceModel.labelPadding, y: label.midY - textHeight / 2,
                          width: label.width - 2 * DesktopFenceModel.labelPadding, height: textHeight)
        (fence.name as NSString).draw(with: text, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }
}
