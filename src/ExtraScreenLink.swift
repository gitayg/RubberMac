import CryptoKit
import Foundation
import Network

// The picture straight to the other computer's IT-AI agent: TLS with the one certificate the hub told of, the ticket,
// then H.264. The agent answers in lines of JSON. Its side of it is docs/EXTRA-SCREEN.md in haive-agent.
final class ExtraScreenLink: ExtraScreenLine {
    enum Opened {
        case on(ExtraScreenLink, ExtraScreenFinder.Link)
        case refused(reason: String, String)
        case unreachable
    }

    private struct Line: Decodable { var ok: Bool?; var event: String?; var reason: String?; var error: String? }

    static var secondsToConnect = 4.0
    // The agent dropped frames and can go on only from a whole one.
    var onKeyframe: (() -> Void)?
    let ended: AsyncStream<ExtraScreenEnd>
    private let end: AsyncStream<ExtraScreenEnd>.Continuation
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "extra-screen.link", qos: .userInteractive)
    private let begun = Date()
    private var connected: ((Bool) -> Void)?
    private var answered: ((Line?) -> Void)?
    private var received = Data()
    private var isCancelled = false

    private init(host: String, port: UInt16, fingerprint: String) {
        (ended, end) = AsyncStream.makeStream()
        let tls = NWProtocolTLS.Options(), options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_verify_block(options, { _, trust, done in
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
            done(chain?.first.map { Self.fingerprint(SecCertificateCopyData($0) as Data) } == fingerprint)
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 3
        tcp.keepaliveInterval = 1
        tcp.keepaliveCount = 3
        tcp.connectionDropTime = 6
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.serviceClass = .interactiveVideo
        parameters.preferNoProxies = true
        connection = NWConnection(host: .init(host), port: .init(rawValue: port)!, using: parameters)
    }

    static func fingerprint(_ certificate: Data) -> String { SHA256.hash(data: certificate).map { String(format: "%02x", $0) }.joined() }

    static func open(_ offer: ExtraScreenOffer, links: [String] = ExtraScreenFinder.activeLinks()) async -> Opened {
        guard let fingerprint = offer.machine.fingerprint else { return .unreachable }
        let options = ExtraScreenFinder.candidates(offer.machine, links: links).filter { $0.port != nil }
        let found = await ExtraScreenFinder.best(of: options, patience: .milliseconds(500), unused: { $0.connection.cancel() }) { option -> ExtraScreenLink? in
            let link = ExtraScreenLink(host: option.host, port: option.port ?? 0, fingerprint: fingerprint)
            return await link.connect() ? link : nil
        }
        guard let (option, link) = found else { return .unreachable }
        // Only now, as only now it's known to be the right computer.
        guard let answer = await link.present(offer.ticket) else {
            link.connection.cancel()
            return .unreachable
        }
        guard answer.ok == true else {
            link.connection.cancel()
            return .refused(reason: answer.reason ?? "", answer.error ?? "The other computer refused the picture.")
        }
        return .on(link, option.link)
    }

    private func connect() async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    connected = { [weak self] in self?.connected = nil; continuation.resume(returning: $0) }
                    guard !isCancelled else { return giveUp() }
                    connection.stateUpdateHandler = { [weak self] in self?.changed($0) }
                    connection.start(queue: queue)
                    queue.asyncAfter(deadline: .now() + Self.secondsToConnect) { [weak self] in if self?.connected != nil { self?.giveUp() } }
                }
            }
        } onCancel: { queue.async { self.isCancelled = true; self.giveUp() } }
    }

    // One that's cancelled before it was started never says so.
    private func giveUp() {
        guard connected != nil || answered != nil else { return }
        connection.cancel()
        connected?(false)
        answered?(nil)
    }

    private func changed(_ state: NWConnection.State) {
        switch state {
        case .ready:
            connected?(true)
            receive()
        case .waiting where connected != nil: connection.cancel()
        case .failed(let error):
            over(.lost(error.localizedDescription))
            connection.cancel()
        case .cancelled: over(.lost("closed"))
        default: break
        }
    }

    private func over(_ how: ExtraScreenEnd) {
        connected?(false)
        answered?(nil)
        end.yield(how)
        end.finish()
    }

    // The agent looks at its desktop first, which can take a while.
    private func present(_ ticket: String) async -> Line? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    answered = { [weak self] in self?.answered = nil; continuation.resume(returning: $0) }
                    guard connection.state == .ready, !isCancelled else { return giveUp() }
                    connection.send(content: Data("\(ticket)\n".utf8), completion: .idempotent)
                    queue.asyncAfter(deadline: .now() + 20) { [weak self] in if self?.answered != nil { self?.giveUp() } }
                }
            }
        } onCancel: { queue.async { self.isCancelled = true; self.giveUp() } }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isOver, error in
            guard let self else { return }
            received += data ?? Data()
            while let end = received.firstIndex(of: 10) {
                let line = try? JSONDecoder().decode(Line.self, from: received[received.startIndex..<end])
                received = Data(received[(end + 1)...])
                line.map(said)
            }
            if isOver || error != nil || received.count > 65536 {
                over(.lost(error?.localizedDescription ?? "the other computer closed it"))
                connection.cancel()
            } else { receive() }
        }
    }

    private func said(_ line: Line) {
        if let answered { return answered(line) }
        switch line.event {
        case "keyframe": onKeyframe?()
        case "ended":
            over(Self.end(line.reason ?? "", line.error, after: Date().timeIntervalSince(begun)))
            connection.cancel()
        default: break
        }
    }

    static func end(_ reason: String, _ error: String?, after seconds: TimeInterval) -> ExtraScreenEnd {
        switch reason {
        case "device", "mac": .byHand
        case "replaced": .failed("Another Mac is using that screen now.")
        case "owner": .failed("The computer's owner ended it in IT-AI.")
        case "revoked", "expired", "disabled": .needsTicket(reason)
        case "player" where seconds < 10, "stream" where seconds < 10: .failed("The other computer couldn't show the picture. \((error ?? "").prefix(200))")
        default: .lost("\(reason) \((error ?? "").prefix(200))")
        }
    }

    func send(_ data: Data, done: @escaping (Bool) -> Void) {
        connection.send(content: data, completion: .contentProcessed { done($0 == nil) })
    }

    // Closed the proper way, so the picture there goes at once instead of waiting for this Mac to come back.
    func finish() {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [connection] _ in connection.cancel() })
        queue.asyncAfter(deadline: .now() + 1) { [connection] in connection.cancel() }
    }

    func stop() { queue.async { self.over(.lost("stopped here")) } }
}
