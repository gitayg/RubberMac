import AppKit

// Renaming a desktop from the Desktops page. Empty, or its usual name, goes back to the usual name. The name shows in
// the flyout and on that page; Mission Control keeps its own.
enum DesktopRename {
    enum Outcome: Equatable {
        case reset
        case renamed(String)
    }

    static func outcome(text: String, defaultName: String) -> Outcome {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name == defaultName ? .reset : .renamed(name)
    }

    static func apply(_ outcome: Outcome, key: String, store: DesktopNameStore) {
        switch outcome {
        case .reset: store.set(nil, for: key)
        case .renamed(let name): store.set(name, for: key)
        }
    }

    static func logLine(_ outcome: Outcome, _ desktop: DesktopNames.Shown) -> String {
        switch outcome {
        case .reset: return "desktop name: \(desktop.defaultName) has its usual name again"
        case .renamed(let name): return "desktop name: \(desktop.defaultName) is now called \"\(name)\""
        }
    }
}

// Where names are kept and renames are told, swapped out by the self-test.
struct DesktopRenaming {
    var store = DesktopNameStore()
    var report: (String) -> Void = { log($0) }
}

// The target of one desktop's name field on the Desktops page: what's typed there, when it's done, renames that desktop.
final class DesktopRenamer: NSObject {
    let desktop: DesktopNames.Shown
    let key: String
    let renaming: DesktopRenaming

    init(desktop: DesktopNames.Shown, key: String, renaming: DesktopRenaming) {
        self.desktop = desktop
        self.key = key
        self.renaming = renaming
    }

    @objc func rename(_ sender: Any) {
        guard let text = (sender as? NSTextField)?.stringValue else { return }
        rename(to: text)
    }

    // False when the name stays as it was, so a field that's left without a change says nothing.
    @discardableResult
    func rename(to text: String) -> Bool {
        let outcome = DesktopRename.outcome(text: text, defaultName: desktop.defaultName)
        let before = renaming.store.name(for: key)
        DesktopRename.apply(outcome, key: key, store: renaming.store)
        guard renaming.store.name(for: key) != before else { return false }
        renaming.report(DesktopRename.logLine(outcome, desktop))
        return true
    }
}
