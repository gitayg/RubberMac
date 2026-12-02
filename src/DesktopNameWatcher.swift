import AppKit

// Shows the desktop's name whenever a display's desktop changes, however it changed: ⌃⌘←/→, a swipe, Mission Control,
// or ⌘Tab to an app on another desktop. Main thread only.
final class DesktopNameWatcher {
    // Right after macOS says the desktop changed, the window server can still list the one before; looked at again
    // after each of these, until one shows the change.
    static let rechecks: [TimeInterval] = [0.05, 0.1, 0.25]

    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            isEnabled ? start() : stop()
        }
    }

    // The system's side, swapped out by the self-test.
    var read: () -> [DesktopNames.Shown]? = { DesktopNames.read() }
    var screens: () -> [DesktopNames.Screen] = DesktopNames.screens
    var after: (TimeInterval, @escaping () -> Void) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }
    var report: (String) -> Void = { log($0) }
    let hud: DesktopNameHUD

    private var last: [String: UInt64] = [:]
    private var observer: NSObjectProtocol?
    // Bumped by each change macOS reports, so the look-agains of an older one stop.
    private var generation = 0

    init(hud: DesktopNameHUD = DesktopNameHUD()) {
        self.hud = hud
    }

    private func start() {
        last = read().map(DesktopNames.spaces) ?? [:]
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                                     object: nil, queue: .main) { [weak self] _ in
            self?.spaceChanged()
        }
    }

    private func stop() {
        observer.map(NSWorkspace.shared.notificationCenter.removeObserver)
        observer = nil
        generation += 1
        hud.hideAll()
    }

    func spaceChanged() {
        generation += 1
        look(generation, attempt: 0, waited: 0)
    }

    private func look(_ generation: Int, attempt: Int, waited: TimeInterval) {
        guard isEnabled, generation == self.generation, let now = read() else { return }
        let changed = DesktopNames.changed(now, since: last)
        last = DesktopNames.spaces(of: now)
        guard !changed.isEmpty else {
            guard attempt < Self.rechecks.count else { return }
            let delay = Self.rechecks[attempt]
            after(delay) { [weak self] in self?.look(generation, attempt: attempt + 1, waited: waited + delay) }
            return
        }
        let screens = screens()
        for shown in changed {
            let wait = waited > 0 ? ", looked again after \(Int(waited * 1000)) ms" : ""
            guard let screen = DesktopNames.screen(for: shown.display, in: screens) else {
                report("desktop name: \(shown.name), but no screen is display \(shown.display)\(wait)")
                continue
            }
            hud.show(shown.name, on: screen)
            report("desktop name: \(shown.name)\(screens.count > 1 ? " on display \(screen.id)" : "")\(wait)")
        }
    }
}
