import Foundation

// The picture over SSH, to the player that RubberMAC's helper starts there.
final class ExtraScreenPlayer: ExtraScreenLine {
    let ended: AsyncStream<ExtraScreenEnd>
    private let process = Process()
    private let writer = DispatchQueue(label: "extra-screen.write", qos: .userInteractive)
    private let pipe: Int32

    init(_ arguments: [String], name: String, tool: String = "/usr/bin/ssh") throws {
        var ends: [Int32] = [0, 0]
        guard Darwin.pipe(&ends) == 0 else { throw ExtraScreenError(message: "macOS is out of resources.") }
        defer { close(ends[0]) }
        pipe = ends[1]
        _ = fcntl(pipe, F_SETFD, FD_CLOEXEC)
        _ = fcntl(pipe, F_SETNOSIGPIPE, 1)
        let errors = Pipe(), begun = Date(), (stream, end) = AsyncStream<ExtraScreenEnd>.makeStream()
        ended = stream
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardInput = FileHandle(fileDescriptor: ends[0], closeOnDealloc: false)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        process.terminationHandler = { process in
            let problem = String(decoding: errors.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            end.yield(Self.end(process.terminationStatus, problem, after: Date().timeIntervalSince(begun), name: name))
            end.finish()
        }
        do { try process.run() } catch { close(pipe); throw error }
    }

    static func end(_ status: Int32, _ problem: String, after seconds: TimeInterval, name: String) -> ExtraScreenEnd {
        if status == 0 { return .byHand }
        if status == 3, seconds < 10 { return .failed("\(name) couldn't show the picture. \(problem.suffix(200))") }
        return .lost("\(status) \(problem.suffix(200))")
    }

    // Writing fails at once when the other end has gone.
    func send(_ data: Data, done: @escaping (Bool) -> Void) {
        writer.async { [pipe] in
            done(data.withUnsafeBytes { buffer in
                var sent = 0
                while sent < buffer.count {
                    let count = Darwin.write(pipe, buffer.baseAddress! + sent, buffer.count - sent)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { return false }
                    sent += count
                }
                return true
            })
        }
    }

    func finish() { writer.async { [pipe] in close(pipe) } }
    func stop() { process.terminate() }
}
