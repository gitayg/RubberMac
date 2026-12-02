import AppKit
import CoreMedia
import ScreenCaptureKit

// For desktopkeys-live: a recording of the menu bar's screen at a tenth of its size, every frame the window server
// draws, so a test can tell a slide (many frames part way across) from a jump (none). Only with Screen Recording
// already allowed; it never asks. Frames are kept in memory as brightness only, never saved.
final class DesktopSlideRecorder: NSObject, SCStreamOutput {
    struct Frame {
        let time: CFTimeInterval
        let luma: [UInt8]
    }

    private let lock = NSLock()
    private var frames: [Frame] = []
    private(set) var size = (width: 0, height: 0)
    private var stream: SCStream?

    // Nil when Screen Recording isn't allowed or the stream doesn't start in 5 s. Pumps the main run loop meanwhile.
    static func start(pump: (TimeInterval) -> Void) -> DesktopSlideRecorder? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        let recorder = DesktopSlideRecorder()
        var done = false
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { content, _ in
            guard let display = content?.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
                return DispatchQueue.main.async { done = true }
            }
            let config = SCStreamConfiguration()
            config.width = display.width / 10
            config.height = display.height / 10
            config.minimumFrameInterval = CMTime(value: 1, timescale: 120)
            config.queueDepth = 8
            config.showsCursor = false
            config.pixelFormat = kCVPixelFormatType_32BGRA
            let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: nil)
            guard (try? stream.addStreamOutput(recorder, type: .screen, sampleHandlerQueue: DispatchQueue(label: "RubberMAC.slideframes"))) != nil
            else { return DispatchQueue.main.async { done = true } }
            stream.startCapture { error in
                DispatchQueue.main.async {
                    if error == nil { recorder.stream = stream }
                    done = true
                }
            }
        }
        let until = Date(timeIntervalSinceNow: 5)
        while !done && Date() < until { pump(0.02) }
        guard recorder.stream != nil else { return nil }
        pump(0.3)
        return recorder
    }

    func stop(pump: (TimeInterval) -> Void) {
        guard let stream else { return }
        var done = false
        stream.stopCapture { _ in DispatchQueue.main.async { done = true } }
        let until = Date(timeIntervalSinceNow: 2)
        while !done && Date() < until { pump(0.02) }
        self.stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let image = buffer.imageBuffer else { return }
        let time = CACurrentMediaTime()
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image), row = CVPixelBufferGetBytesPerRow(image)
        guard let base = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self) else { return }
        var luma = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let o = y * row + x * 4
                luma[y * width + x] = UInt8((Int(base[o + 2]) * 299 + Int(base[o + 1]) * 587 + Int(base[o]) * 114) / 1000)
            }
        }
        lock.lock()
        size = (width, height)
        frames.append(Frame(time: time, luma: luma))
        lock.unlock()
    }

    func recorded() -> [Frame] {
        lock.lock()
        defer { lock.unlock() }
        return frames
    }

    // How far the old desktop has slid, 0 to 1, from 4×4-averaged frames: the frame read as the old desktop moved
    // over by some columns with the new one coming in behind it, either way, the shift that fits best, and how badly
    // it fits (mean brightness difference, 0–255). Not the menu bar, the Dock's strip or the middle, where the
    // desktop's name shows.
    static func position(_ frame: [UInt8], before: [UInt8], after: [UInt8], width: Int, height: Int) -> (at: Double, misfit: Double) {
        let w = width / 4, h = height / 4
        guard w > 0, h > 0 else { return (0, .infinity) }
        func shrink(_ luma: [UInt8]) -> [Double] {
            var out = [Double](repeating: 0, count: w * h)
            for y in 0..<h * 4 { for x in 0..<w * 4 { out[(y / 4) * w + x / 4] += Double(luma[y * width + x]) / 16 } }
            return out
        }
        let f = shrink(frame), b = shrink(before), a = shrink(after)
        let rows = h * 8 / 100 ..< h * 89 / 100
        let middle = (x: w / 2 - w / 12 ... w / 2 + w / 12, y: h / 2 - h / 8 ... h / 2 + h / 8)
        var best = (at: 0.0, misfit: Double.infinity)
        for mirrored in [false, true] {
            for shift in 0...w {
                var sum = 0.0, count = 0
                for y in rows {
                    for x in 0..<w where !(middle.x.contains(x) && middle.y.contains(y)) {
                        let model: Double
                        if !mirrored { model = x < w - shift ? b[y * w + x + shift] : a[y * w + x - (w - shift)] }
                        else { model = x >= shift ? b[y * w + x - shift] : a[y * w + x + (w - shift)] }
                        sum += abs(f[y * w + x] - model)
                        count += 1
                    }
                }
                let misfit = sum / Double(max(1, count))
                if misfit < best.misfit { best = (Double(shift) / Double(w), misfit) }
            }
        }
        return best
    }
}
