import Foundation

extension Settings {
    private static var store: UserDefaults { .standard }

    static var extraScreenHub: String {
        get { store.string(forKey: "extraScreenHub") ?? "" }
        set { store.set(newValue, forKey: "extraScreenHub") }
    }

    static var extraScreenDevice: String {
        get { store.string(forKey: "extraScreenDevice") ?? "" }
        set { store.set(newValue, forKey: "extraScreenDevice") }
    }

    // On when RubberMAC last ran, so it comes back by itself.
    static var extraScreenOn: Bool {
        get { store.bool(forKey: "extraScreenOn") }
        set { store.set(newValue, forKey: "extraScreenOn") }
    }

    static var extraScreenSide: ExtraScreenDisplay.Side {
        get { store.string(forKey: "extraScreenSide").flatMap(ExtraScreenDisplay.Side.init) ?? .left }
        set { store.set(newValue.rawValue, forKey: "extraScreenSide") }
    }

    // One of the other screen's own modes; nil for its fastest.
    static var extraScreenRate: String? {
        get { store.string(forKey: "extraScreenRate") }
        set { store.set(newValue, forKey: "extraScreenRate") }
    }

    static var extraScreenMachine: ExtraScreenMachine? {
        get { store.data(forKey: "extraScreenMachine").flatMap { (try? JSONDecoder().decode(ExtraScreenMachine.self, from: $0))?.checked } }
        set { store.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "extraScreenMachine") }
    }
}
