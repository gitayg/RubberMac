import CoreGraphics
import Foundation

// A screen macOS treats as a real monitor. It exists only while this object does.
final class ExtraScreenDisplay {
    enum Side: String, CaseIterable {
        case left, right
        var title: String { self == .left ? "Left of the other screens" : "Right of the other screens" }
    }

    static var isAvailable: Bool { NSClassFromString("CGVirtualDisplay") != nil }

    private let display: CGVirtualDisplay
    var id: CGDirectDisplayID { display.displayID }

    init(name: String, device: String, width: Int, height: Int) throws {
        guard Self.isAvailable else { throw ExtraScreenError(message: "This version of macOS can't add a screen.", isFinal: true) }
        guard let wide = UInt32(exactly: width), let high = UInt32(exactly: height), wide > 0, high > 0 else {
            throw ExtraScreenError(message: "The other computer's screen has a size RubberMAC can't use.", isFinal: true)
        }
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.queue = .main
        descriptor.name = name
        descriptor.vendorID = 0x524D
        descriptor.productID = 1
        // The same for a computer each time, so macOS remembers its wallpaper and windows.
        descriptor.serialNum = Self.serial(device)
        descriptor.maxPixelsWide = wide
        descriptor.maxPixelsHigh = high
        // About 92 points to the inch, an ordinary desk monitor.
        descriptor.sizeInMillimeters = CGSize(width: Double(width) * 0.2745, height: Double(height) * 0.2745)
        descriptor.redPrimary = CGPoint(x: 0.640, y: 0.330)
        descriptor.greenPrimary = CGPoint(x: 0.300, y: 0.600)
        descriptor.bluePrimary = CGPoint(x: 0.150, y: 0.060)
        descriptor.whitePoint = CGPoint(x: 0.3127, y: 0.3290)
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 0
        settings.modes = [CGVirtualDisplayMode(width: wide, height: high, refreshRate: 60)]
        guard let made = CGVirtualDisplay(descriptor: descriptor), made.apply(settings), made.displayID != 0 else {
            throw ExtraScreenError(message: "macOS refused to add the screen.", isFinal: true)
        }
        display = made
    }

    static func serial(_ device: String) -> UInt32 { device.utf8.reduce(2_166_136_261) { ($0 ^ UInt32($1)) &* 16_777_619 } | 1 }

    static func active() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetActiveDisplayList(16, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }

    func waitUntilActive() async throws {
        for _ in 0..<100 {
            if Self.active().contains(id) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw ExtraScreenError(message: "macOS didn't turn the new screen on.")
    }

    // Flush against the outermost screen on that side, tops level.
    static func origin(_ side: Side, width: CGFloat, others: [CGRect]) -> CGPoint? {
        switch side {
        case .left: others.min { $0.minX < $1.minX }.map { CGPoint(x: $0.minX - width, y: $0.minY) }
        case .right: others.max { $0.maxX < $1.maxX }.map { CGPoint(x: $0.maxX, y: $0.minY) }
        }
    }

    func place(_ side: Side) {
        let others = Self.active().filter { $0 != id }.map(CGDisplayBounds)
        guard let origin = Self.origin(side, width: CGDisplayBounds(id).width, others: others) else { return }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return }
        CGConfigureDisplayOrigin(config, id, Int32(origin.x), Int32(origin.y))
        if CGCompleteDisplayConfiguration(config, .forSession) != .success { log("extra screen: macOS refused to place it on the \(side.rawValue)") }
    }
}
