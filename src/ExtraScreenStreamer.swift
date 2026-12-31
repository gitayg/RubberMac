import CoreMedia
import Foundation
import ScreenCaptureKit

// Captures the screen when it changes and sends it. When the link is slower than the screen, frames in
// between are skipped rather than queued, so the picture never falls behind.
final class ExtraScreenStreamer: NSObject, SCStreamOutput, SCStreamDelegate {
    struct Counts { var captured = 0, sent = 0, skipped = 0, bytes = 0 }

    // Capturing stopped without being asked to here, such as with Stop in the menu bar.
    var onStop: ((Error) -> Void)?
    private let queue = DispatchQueue(label: "extra-screen.frames", qos: .userInteractive)
    private let line: ExtraScreenLine
    private var stream: SCStream?
    private var encoder: ExtraScreenEncoder?
    private var latest: CVImageBuffer?
    private var writing = 0
    private var owed = false
    private var wholeDue = false
    private var settle: DispatchWorkItem?
    private var tally = Counts()

    var counts: Counts { queue.sync { tally } }

    // Finishes the line when done.
    init(line: ExtraScreenLine) { self.line = line }

    func start(display id: CGDirectDisplayID, width: Int, height: Int) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == id }) else {
            throw ExtraScreenError(message: "Screen Recording can't see the new screen.")
        }
        let encoder = try ExtraScreenEncoder(width: width, height: height, megabits: Self.megabits(width: width, height: height)) {
            [weak self] in self?.write($0)
        }
        queue.sync { self.encoder = encoder }
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.queueDepth = 5
        config.showsCursor = true
        let made = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: self)
        try made.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await made.startCapture()
        stream = made
    }

    static func megabits(width: Int, height: Int) -> Int { min(100, max(20, 40 * width * height / (1920 * 1080))) }

    func stop() async {
        try? await stream?.stopCapture()
        stream = nil
        queue.sync {
            settle?.cancel()
            encoder = nil
            latest = nil
        }
        line.finish()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let image = CMSampleBufferGetImageBuffer(sample) else { return }
        latest = image
        tally.captured += 1
        send()
        // Two more passes once the picture rests, so text left soft by fast movement sharpens.
        settle?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.send(); self?.send() }
        settle = work
        queue.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { onStop?(error) }

    static func isByHand(_ error: Error) -> Bool { (error as? SCStreamError)?.code == .userStopped }

    private func send() {
        guard let latest, let encoder else { return }
        guard writing < 2 else { owed = true; tally.skipped += 1; return }
        writing += 1
        encoder.encode(latest, whole: wholeDue)
        wholeDue = false
    }

    // The next frame is one that can be shown without those before it.
    func sendWhole() {
        queue.async { [self] in
            wholeDue = true
            send()
        }
    }

    private func write(_ data: Data) {
        line.send(data) { [self] whole in
            queue.async { [self] in
                if whole { tally.sent += 1; tally.bytes += data.count }
                writing -= 1
                if owed { owed = false; send() }
            }
        }
    }
}
