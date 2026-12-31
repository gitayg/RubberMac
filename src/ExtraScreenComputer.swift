import Foundation

// A computer whose screen this Mac can use. Its token isn't here but in the keychain.
struct ExtraScreenComputer: Codable, Equatable {
    struct Place: Codable, Equatable {
        var x: Int; var y: Int
        init(_ point: CGPoint) { (x, y) = (Int(point.x), Int(point.y)) }
        var point: CGPoint { CGPoint(x: x, y: y) }
    }

    var hub: String
    var device: String
    var machine: ExtraScreenMachine?
    // One of its screen's own modes; nil for its fastest.
    var rate: String?
    // On when RubberMAC last ran, so it comes back by itself.
    var isOn = false
    // Where its screen goes, from the main screen's top left corner: with each set of monitors the Mac has had, and where
    // it was put last, for a set it hasn't been used with.
    var places: [String: Place] = [:]
    var lastPlace: Place?
    // Where it goes until it's put somewhere.
    var side = ExtraScreenArrangement.Side.left

    // The size of its screen on the Mac, in points.
    var size: CGSize {
        guard let mode = machine?.currentMode else { return CGSize(width: 1920, height: 1080) }
        let points = ExtraScreenDisplay.isDense(width: mode.width, height: mode.height, scale: machine?.scale) ? 2 : 1
        return CGSize(width: mode.width / points, height: mode.height / points)
    }

    func wanted(size: CGSize, setup: String) -> ExtraScreenArrangement.Wanted {
        .init(size: size, origin: (places[setup] ?? lastPlace)?.point, side: side)
    }

    mutating func put(at origin: CGPoint, setup: String) {
        lastPlace = Place(origin)
        places[setup] = lastPlace
    }

    // The settings file can be changed by other programs. What was learned about one computer isn't used for another.
    var checked: ExtraScreenComputer? {
        guard !device.isEmpty, ExtraScreenAccess.deviceID(device) == device else { return nil }
        var computer = self
        computer.machine = machine.flatMap { $0.device == device ? $0.checked : nil }
        return computer
    }
}

// The computers, in the settings.
struct ExtraScreenStore {
    var defaults = UserDefaults.standard
    static let key = "extraScreens"
    // Up to version 1.36 there was one computer, under these.
    static let oldKeys = ["extraScreenHub", "extraScreenDevice", "extraScreenMachine", "extraScreenRate", "extraScreenOn", "extraScreenSide"]

    var computers: [ExtraScreenComputer] {
        get {
            let read = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([ExtraScreenComputer].self, from: $0) } ?? []
            var seen: Set<String> = []
            return read.compactMap(\.checked).filter { seen.insert($0.device).inserted }
        }
        nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.key) }
    }

    func takeOverOld(_ tokens: ExtraScreenToken) {
        guard defaults.object(forKey: Self.key) == nil, Self.oldKeys.contains(where: { defaults.object(forKey: $0) != nil }) else { return }
        let hub = defaults.string(forKey: "extraScreenHub") ?? "", device = defaults.string(forKey: "extraScreenDevice") ?? ""
        var computer = ExtraScreenComputer(hub: hub, device: device)
        computer.machine = defaults.data(forKey: "extraScreenMachine").flatMap { try? JSONDecoder().decode(ExtraScreenMachine.self, from: $0) }
        computer.rate = defaults.string(forKey: "extraScreenRate")
        computer.isOn = defaults.bool(forKey: "extraScreenOn")
        computer.side = defaults.string(forKey: "extraScreenSide").flatMap(ExtraScreenArrangement.Side.init) ?? .left
        if let checked = computer.checked {
            let token = tokens.read(for: hub)
            guard token.isEmpty || tokens.of(device).write(token, for: hub) else { return log("extra screen: the token couldn't be moved in the keychain") }
            computers = [checked]
            log("extra screen: took over the one set up before")
        }
        tokens.write("")
        Self.oldKeys.forEach(defaults.removeObject)
    }
}
