import AppKit

// The desktop's name in the middle of its screen, as Windows shows it on Win+Ctrl+←/→: it fades in, stays a moment and
// fades out. A new name while one is showing replaces its text and starts the stay again, without fading out between.
// It never takes the keyboard or a click, and never brings RubberMAC forward. One per screen. Main thread only.
final class DesktopNameHUD {
    static let fadeIn: TimeInterval = 0.15
    static let hold: TimeInterval = 0.8
    static let fadeOut: TimeInterval = 0.35
    // Above everything, full-screen apps included, but below RubberMAC's own dimming, which should dim it too.
    static let level = NSWindow.Level(rawValue: ScreenOverlay.dimLevel.rawValue - 1)
    static let collectionBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    static let height: CGFloat = 96
    static let minWidth: CGFloat = 220
    static let padding: CGFloat = 40
    static let cornerRadius: CGFloat = 18

    // The system's side, swapped out by the self-test so nothing is shown and time is its own.
    struct Hooks {
        var orderFront: (NSPanel) -> Void = { $0.orderFrontRegardless() }
        var orderOut: (NSPanel) -> Void = { $0.orderOut(nil) }
        var fade: (NSPanel, CGFloat, TimeInterval) -> Void = { panel, alpha, duration in
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                panel.animator().alphaValue = alpha
            }
        }
        var after: (TimeInterval, @escaping () -> Void) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }
        var reduceTransparency: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
    }

    final class Flyout {
        let panel = DesktopNamePanel()
        let label = NSTextField(labelWithString: "")
        var solid: Bool?
        var isShowing = false
        // Bumped by each show, so the fade-out a newer show replaced does nothing.
        var generation = 0
    }

    var hooks = Hooks()
    private(set) var flyouts: [CGDirectDisplayID: Flyout] = [:]

    func show(_ name: String, on screen: DesktopNames.Screen) {
        let flyout = flyouts[screen.id] ?? Flyout()
        flyouts[screen.id] = flyout
        let solid = hooks.reduceTransparency()
        if flyout.solid != solid {
            flyout.panel.contentView = Self.background(solid: solid, label: flyout.label)
            flyout.solid = solid
        }
        flyout.label.stringValue = name
        flyout.panel.title = name
        flyout.panel.setFrame(Self.frame(for: flyout.label.intrinsicContentSize.width, in: screen.frame), display: false)
        flyout.generation += 1
        let generation = flyout.generation
        if !flyout.isShowing {
            flyout.panel.alphaValue = 0
            hooks.orderFront(flyout.panel)
            flyout.isShowing = true
        }
        hooks.fade(flyout.panel, 1, Self.fadeIn)
        hooks.after(Self.fadeIn + Self.hold) { [hooks] in
            guard flyout.generation == generation else { return }
            hooks.fade(flyout.panel, 0, Self.fadeOut)
            hooks.after(Self.fadeOut) {
                guard flyout.generation == generation else { return }
                hooks.orderOut(flyout.panel)
                flyout.isShowing = false
            }
        }
    }

    func hideAll() {
        for flyout in flyouts.values where flyout.isShowing {
            flyout.generation += 1
            hooks.orderOut(flyout.panel)
            flyout.isShowing = false
        }
    }

    // Wide enough for the name, centered on the screen, never wider than most of it.
    static func frame(for textWidth: CGFloat, in screen: NSRect) -> NSRect {
        let width = min(max(minWidth, ceil(textWidth) + 2 * padding), screen.width * 0.8)
        return NSRect(x: (screen.midX - width / 2).rounded(), y: (screen.midY - height / 2).rounded(), width: width, height: height)
    }

    // A HUD's blur, or with Reduce Transparency on, a plain background in the window color.
    static func background(solid: Bool, label: NSTextField) -> NSView {
        label.font = .systemFont(ofSize: 30, weight: .semibold)
        label.textColor = .labelColor
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        let view: NSView
        if solid {
            let box = NSBox()
            box.boxType = .custom
            box.borderWidth = 0
            box.cornerRadius = cornerRadius
            box.fillColor = .windowBackgroundColor
            box.contentViewMargins = .zero
            view = box
        } else {
            let effect = NSVisualEffectView()
            effect.material = .hudWindow
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.maskImage = roundedMask(cornerRadius)
            view = effect
        }
        let holder = (view as? NSBox)?.contentView ?? view
        holder.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: padding / 2),
            label.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -padding / 2),
        ])
        return view
    }

    private static func roundedMask(_ radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

// Borderless and non-activating, click-through, and never key or main, so showing it can't change the front app.
final class DesktopNamePanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: DesktopNameHUD.minWidth, height: DesktopNameHUD.height),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isMovable = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        level = DesktopNameHUD.level
        collectionBehavior = DesktopNameHUD.collectionBehavior
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
