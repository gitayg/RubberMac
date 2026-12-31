import CoreGraphics
import Foundation

// A screen macOS treats as a real monitor. It exists only while this object does.
final class ExtraScreenDisplay {
    static var isAvailable: Bool { NSClassFromString("CGVirtualDisplay") != nil }

    private let display: CGVirtualDisplay
    // The size in points of a dense one.
    private let densePoints: (width: Int, height: Int)?
    var id: CGDirectDisplayID { display.displayID }

    // width and height are the other screen's pixels. One that's dense, going by how large its own computer draws things, gets
    // two pixels to the point, like the Mac's own.
    init(name: String, device: String, width: Int, height: Int, scale: Double? = nil) throws {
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
        let dense = Self.isDense(width: width, height: height, scale: scale)
        settings.hiDPI = dense ? 1 : 0
        settings.modes = [CGVirtualDisplayMode(width: dense ? wide / 2 : wide, height: dense ? high / 2 : high, refreshRate: 60)]
        guard let made = CGVirtualDisplay(descriptor: descriptor), made.apply(settings), made.displayID != 0 else {
            throw ExtraScreenError(message: "macOS refused to add the screen.", isFinal: true)
        }
        display = made
        densePoints = dense ? (width / 2, height / 2) : nil
    }

    static func isDense(width: Int, height: Int, scale: Double?) -> Bool {
        (scale ?? 1) >= 1.5 && width >= 2400 && height >= 1400 && width % 2 == 0 && height % 2 == 0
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
            if Self.active().contains(id) { return useDensePoints() }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw ExtraScreenError(message: "macOS didn't turn the new screen on.")
    }

    // macOS offers the dense mode, but starts with the one that has a point to the pixel.
    private func useDensePoints() {
        guard let densePoints else { return }
        let modes = CGDisplayCopyAllDisplayModes(id, [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary) as? [CGDisplayMode] ?? []
        guard let mode = modes.first(where: { $0.width == densePoints.width && $0.height == densePoints.height && $0.pixelWidth == $0.width * 2 }),
              CGDisplaySetDisplayMode(id, mode, nil) == .success else { return log("extra screen: macOS has no dense mode for it") }
    }

    // All in one go: where one may be can depend on another. macOS says nothing when it leaves one where it was.
    static func place(_ origins: [CGDirectDisplayID: CGPoint]) {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return }
        for (id, origin) in origins { CGConfigureDisplayOrigin(config, id, Int32(origin.x), Int32(origin.y)) }
        if CGCompleteDisplayConfiguration(config, .forSession) != .success { log("extra screen: macOS refused to arrange the screens") }
    }
}
