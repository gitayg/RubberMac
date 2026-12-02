import AppKit

// The dimming: a window lying on the Dock's strip of icons, just above the Dock's own level, with a veil over each
// dimmed icon in the Dock's own shade, so the icon reads as faded in a light Dock and a dark one. Clicks, drags and
// the pointer go through it to the Dock (the Dock's hit test still finds the icon under it, measured), and it never
// takes the keyboard or brings RubberMAC forward. It's RubberMAC's own window, so Alt-Tab, layouts and the Dock menu
// leave it out as they leave out all of RubberMAC's.
final class DockDimPanel: NSPanel {
    static let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
    static let collection: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

    let veils = DockDimView()

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isMovable = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        level = Self.level
        collectionBehavior = Self.collection
        contentView = veils
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class DockDimView: NSView {
    // Fraction of the Dock's shade laid over a dimmed icon.
    static let strength: CGFloat = 0.6

    // In the view's coordinates, top-left origin, as the Dock's items are measured.
    var squares: [CGRect] = [] {
        didSet { if squares != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    static func shade(dark: Bool) -> NSColor {
        dark ? NSColor(white: 0.12, alpha: strength) : NSColor(white: 0.96, alpha: strength)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        Self.shade(dark: dark).setFill()
        for square in squares {
            let radius = DockDimModel.cornerRadius(of: square)
            NSBezierPath(roundedRect: square, xRadius: radius, yRadius: radius).fill()
        }
    }
}
