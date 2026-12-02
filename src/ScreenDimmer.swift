import AppKit

// Fades every screen down before the lock warning, and back up instantly on activity.
final class ScreenDimmer {
    var screens: () -> [NSScreen] = { NSScreen.screens }
    private let overlay = ScreenOverlay(level: ScreenOverlay.dimLevel)
    private(set) var isDimmed = false
    private var darkness: CGFloat = 0

    init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main) { [weak self] _ in self?.screensChanged() }
    }

    // `level` is the fraction of normal brightness left after the fade.
    func dim(to level: Double, over duration: TimeInterval) {
        guard !isDimmed else { return }
        isDimmed = true
        darkness = CGFloat(1 - level)
        screens().forEach { overlay.set(darkness, on: $0, duration: duration) }
    }

    // While dimmed, a screen that came or moved is dimmed where it is now, and one that went loses its layer.
    func screensChanged() {
        guard isDimmed else { return }
        let current = screens()
        overlay.keep(only: Set(current.compactMap(\.displayID)))
        current.forEach { overlay.set(darkness, on: $0) }
    }

    func restore() {
        guard isDimmed else { return }
        overlay.clear()
        isDimmed = false
    }
}
