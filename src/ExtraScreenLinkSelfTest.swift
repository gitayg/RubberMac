import CoreVideo
import Foundation
import Network

// The part of --selftest extrascreen that's about the agent showing the picture itself: what's asked of the hub and what
// its answers lead to, and the connection, against an agent made up here.
extension ExtraScreen {
    private static let fingerprint = String(repeating: "ab", count: 32), ticket = String(repeating: "T1", count: 32)

    private static func offered(port: UInt16 = 8768, fingerprint: String = fingerprint, more: String = "") -> String {
        #"{"ok":true,"name":"pat-desk","ready":true,"missing":[],"enabled":true,"supported":true,"locked":false,"current_mode":"1920x1080@60.00","#
            + #""addresses":[{"address":"127.0.0.1","wifi":false,"port":\#(port)}],"modes":[{"id":"1920x1080@60.00","width":1920,"height":1080,"hertz":60}],"#
            + #""fingerprint":"\#(fingerprint)","ticket":"\#(ticket)","ticket_expires":1900000000\#(more)}"#
    }

    private static func offer(_ text: String) -> ExtraScreenOffer? {
        (try? ExtraScreenHub.screenAnswer(Data(text.utf8), status: 200)).flatMap { ExtraScreenOffer($0, device: sampleAccess.device) }
    }

    static func offerChecks(_ check: Check) {
        let hub = ExtraScreenHub(access: sampleAccess)
        func body(_ request: URLRequest?) -> NSDictionary? {
            (request?.httpBody).flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
        }
        let request = try? hub.screenRequest(.open)
        check(request?.url?.absoluteString == "https://hub.example.com/m/extra-screen" && request?.value(forHTTPHeaderField: "Authorization") == "Bearer \(sampleAccess.token)"
              && body(request) == ["target": "relay://hc-1a2b3c4d", "op": "open"], "the hub is asked for the screen with only what it takes, the token in a header")
        check(body(try? hub.screenRequest(.open, unattended: true)) == ["target": "relay://hc-1a2b3c4d", "op": "open", "reconnect": true]
              && body(try? hub.screenRequest(.rate, mode: "m")) == ["target": "relay://hc-1a2b3c4d", "op": "rate", "mode": "m"], "it's told when nobody pressed Connect")

        let good = offer(offered())
        check(good?.ticket == ticket && good?.machine.fingerprint == fingerprint && good?.machine.currentMode?.width == 1920 && good?.machine.isSetUpForSSH == false,
              "its leave has the ticket, the certificate and the screen's size")
        check(offer(offered(fingerprint: "ab")) == nil && offer(offered().replacingOccurrences(of: ticket, with: #"a\nb"#)) == nil, "without a whole fingerprint or ticket it's no leave")
        check(offer(offered().replacingOccurrences(of: #""hertz":60}"#, with: #""hertz":0}"#))?.machine.currentMode?.height == 1080, "a virtual machine's screen, which says 0 Hz, has a size too")
        check(offer(offered(port: 0))?.machine.addresses.isEmpty == true, "a port that isn't one is never used")
        check(offer(offered(more: #","scale":1.5"#))?.machine.scale == 1.5 && offer(offered(more: #","scale":900"#))?.machine.scale == nil && good?.machine.scale == nil,
              "how large it draws things is taken if it says, within reason")
        check(ExtraScreenDisplay.isDense(width: 2880, height: 1800, scale: 2) && !ExtraScreenDisplay.isDense(width: 2880, height: 1800, scale: nil)
              && !ExtraScreenDisplay.isDense(width: 1920, height: 1080, scale: 1.5) && !ExtraScreenDisplay.isDense(width: 2256, height: 1504, scale: 1.5), "only a dense screen with room for it gets two pixels to the point")

        func kind(_ text: String, _ status: Int) -> ExtraScreenRefusal.Kind? {
            do { _ = try ExtraScreenHub.screenAnswer(Data(text.utf8), status: status); return nil } catch { return (error as? ExtraScreenRefusal)?.kind }
        }
        let refusals: [(String, Int, ExtraScreenRefusal.Kind)] = [
            (#"{"error":"not found"}"#, 404, .old),
            (#"{"error":"a device token for hc-1a2b3c4d may not call /m/extra-screen: not on the device-token allowlist"}"#, 403, .old),
            (#"{"ok":false,"error":"extra_screen needs agent 3.65.0 or newer; this one is 3.64.0"}"#, 409, .old),
            (#"{"ok":false,"supported":false,"error":"extra_screen is not supported on Windows yet"}"#, 501, .unsupported),
            (#"{"ok":false,"error":"this token was not made with 'Can use it as an extra screen'"}"#, 403, .notAllowed),
            (#"{"ok":false,"ready":false,"error":"not ready: it is not turned on for this device: its owner does that in the dashboard","missing":["it is not turned on for this device: its owner does that in the dashboard"]}"#, 409, .turnedOff),
            (#"{"ok":false,"ready":false,"error":"not ready: nobody is signed in","missing":["nobody is signed in"]}"#, 409, .notReady),
            (#"{"ok":false,"ended_at_device":true,"error":"ended"}"#, 409, .endedThere),
            (#"{"error":"unauthorized"}"#, 401, .token), (#"{"error":"unknown device"}"#, 404, .token),
            (#"{"error":"the device did not answer"}"#, 502, .unreachable), ("<html>", 500, .unreachable), ("<html>", 200, .unreachable),
        ]
        let wrong = refusals.filter { kind($0.0, $0.1) != $0.2 }.map { "\($0.1) \($0.0)" }
        check(wrong.isEmpty, "each refusal is told from the others \(wrong)")

        let ends: [(String, Double, ExtraScreenEnd)] = [("device", 60, .byHand), ("disabled", 60, .needsTicket("disabled")), ("revoked", 60, .needsTicket("revoked")),
                                                        ("owner", 60, .failed("The computer's owner ended it in IT-AI.")), ("player", 60, .lost("player "))]
        check(ends.allSatisfy { ExtraScreenLink.end($0.0, nil, after: $0.1) == $0.2 }, "closed there it stays off, turned off it asks again, and a player that crashed is started again")
        if case .failed = ExtraScreenLink.end("player", "no codec", after: 2) { check(true, "but one that never got going isn't tried for ever") } else { check(false, "but one that never got going isn't tried for ever") }
    }

    // The way to the other computer, for each answer of the hub and whatever RubberMAC knows of the computer.
    @MainActor static func wayChecks(_ check: Check) async {
        let scratch = Scratch("way")
        defer { scratch.remove() }
        var given = sampleMachine
        given.fingerprint = fingerprint
        var limits: [TimeInterval] = [], keptAlive: ExtraScreens?
        // The answers one after another, the last one again and again.
        func way(_ answers: [(String, Int)], _ machine: ExtraScreenMachine? = nil, asked: Bool = true, rate: String? = nil) async -> (way: Way?, error: String?, asked: [String], screen: ExtraScreen) {
            var computer = ExtraScreenComputer(hub: sampleAccess.hub, device: sampleAccess.device)
            computer.machine = machine
            computer.rate = rate
            scratch.store.computers = [computer]
            let screens = scratch.screens()
            screens.take(note: sampleNote)
            let screen = screens.all[0]
            keptAlive = screens
            screen.pause = .milliseconds(1)
            var left = answers, ops: [String] = []
            limits = []
            screen.hub = { access in
                var hub = ExtraScreenHub(access: access)
                hub.send = { request in
                    let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] ?? [:]
                    let answer: (String, Int) = await MainActor.run {
                        limits.append(request.timeoutInterval)
                        ops.append([body["op"], body["mode"], (body["reconnect"] as? Bool == true ? "again" : nil)].compactMap { $0 as? String }.joined(separator: " "))
                        return body["op"] as? String == "rate" ? (#"{"ok":true}"#, 200) : left.count > 1 ? left.removeFirst() : left[0]
                    }
                    return (Data(answer.0.utf8), HTTPURLResponse(url: request.url!, statusCode: answer.1, httpVersion: nil, headerFields: nil)!)
                }
                return hub
            }
            do { return (try await screen.way(asked: asked), nil, ops, screen) } catch { return (nil, (error as? ExtraScreenError)?.message ?? "\(error)", ops, screen) }
        }
        let old = (#"{"error":"not found"}"#, 404), windows = (#"{"ok":false,"supported":false,"error":"not supported"}"#, 501), down = ("", 502)
        let off = (#"{"ok":false,"error":"not ready: it is not turned on for this device","missing":["it is not turned on for this device"]}"#, 409)
        let nobody = (#"{"ok":false,"error":"not ready: nobody is signed in","missing":["nobody is signed in"]}"#, 409), refused = ("{}", 401)

        var got = await way([(offered(), 200)])
        check(got.way == .agent(offer(offered())!) && got.asked == ["open"] && got.screen.machine?.fingerprint == fingerprint && keptAlive != nil && scratch.store.computers[0].machine?.fingerprint == fingerprint,
              "given leave, the picture goes to the agent, with nothing set up there")
        let stored = scratch.store.defaults.data(forKey: ExtraScreenStore.key).map { String(decoding: $0, as: UTF8.self) } ?? ""
        check(stored.contains(fingerprint) && !stored.contains(ticket), "the ticket is never stored")
        got = await way([(offered().replacingOccurrences(of: #""hertz":60}"#, with: #""hertz":60},{"id":"1920x1080@74.95","width":1920,"height":1080,"hertz":74.95}"#), 200)], asked: false)
        check(got.asked == ["open again", "rate 1920x1080@74.95"], "it asks for the fastest rate, and says when nobody pressed Connect: \(got.asked)")
        got = await way([(offered(), 200)], sampleMachine)
        check(got.way != .ssh && got.screen.machine?.hostKey == sampleMachine.hostKey && got.screen.machine?.isSetUpForSSH == true, "one set up over SSH goes to the agent too, and what Forget needs is kept")
        got = await way([old])
        let first = got.way
        got = await way([old], given)
        check(first == .ssh && got.way == .ssh, "with an older hub or agent it's SSH, as before")
        got = await way([windows])
        check(got.way == nil && got.error?.contains("can't show a picture on this kind of computer yet") == true && got.asked == ["open"], "Windows without an agent that can do it says so, once: \(got.error ?? "")")
        got = await way([off])
        check(got.error?.contains("Extra screen…") == true, "not turned on there, it says where to")
        var ways: [Way?] = []
        for answer in [off, refused, nobody, down] { ways.append(await way([answer], sampleMachine).way) }
        check(ways == [.ssh, .ssh, .ssh, .ssh], "a computer set up over SSH before goes on as it was")
        check(limits == [10], "and a hub out of reach holds it up for 10 seconds at most: \(limits)")
        got = await way([off], given)
        let owners = got.way
        got = await way([refused], given)
        check(owners == nil && got.way == nil && got.error?.contains("refused the token") == true, "but once the agent gave the screen, its owner's no isn't got around over SSH")
        got = await way([down], given)
        check(got.way == .ssh, "while a hub that's down doesn't stop it")
        got = await way([nobody, down, (offered(), 200)])
        check(got.way == .agent(offer(offered())!) && got.asked == ["open", "open", "open"], "until someone signs in there, it keeps trying")
        got = await way([(#"{"ok":false,"ended_at_device":true}"#, 409)], given, asked: false)
        check(got.way == .stayOff, "closed there, it stays off when RubberMAC opens")
    }

    @MainActor static func linkChecks(_ check: Check) async {
        // Which address is taken, and what becomes of the others.
        func best(_ delays: [(ms: Int, works: Bool)], patience: Duration?) async -> (host: String?, unused: [Int]) {
            let options = delays.indices.map { ExtraScreenFinder.Candidate(host: "\($0)", link: .cable, port: 1) }
            let unused = Lines()
            let found = await ExtraScreenFinder.best(of: options, patience: patience, unused: { unused.add("\($0)") }) { option -> Int? in
                let index = Int(option.host)!
                // Not cut short, like an answer that's already on its way.
                await withCheckedContinuation { done in DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(delays[index].ms)) { done.resume() } }
                return delays[index].works ? index : nil
            }
            return (found?.0.host, unused.all.compactMap(Int.init).sorted())
        }
        var got = await best([(60, true), (1, true)], patience: .milliseconds(1500))
        check(got.host == "0" && got.unused == [1], "the cable is waited for a moment though Wi-Fi was first, and Wi-Fi is let go")
        got = await best([(900, true), (1, true)], patience: .milliseconds(50))
        check(got.host == "1" && got.unused == [0], "but an address that doesn't answer doesn't hold it up")
        got = await best([(30, true), (1, true)], patience: nil)
        let whole = got.host
        got = await best([(1, false), (5, false)], patience: .milliseconds(50))
        check(whole == "0" && got.host == nil, "without a limit the first in order wins, and with none working there's none")

        guard let agent = await MadeUpAgent.start() else { return check(false, "an agent can be made up here") }
        defer { agent.stop() }
        func open(_ fingerprint: String = agent.fingerprint) async -> ExtraScreenLink.Opened {
            guard let offer = offer(offered(port: agent.port, fingerprint: fingerprint)) else { return .unreachable }
            return await ExtraScreenLink.open(offer, links: [])
        }
        func wait(until done: () -> Bool) async { for _ in 0..<300 where !done() { try? await Task.sleep(for: .milliseconds(10)) } }
        func end(_ link: ExtraScreenLink) async -> ExtraScreenEnd? {
            await withTaskGroup(of: ExtraScreenEnd?.self) { group in
                group.addTask { for await how in link.ended { return how }; return nil }
                group.addTask { try? await Task.sleep(for: .seconds(3)); return nil }
                defer { group.cancelAll() }
                return await group.next() ?? nil
            }
        }
        if case .unreachable = await open(fingerprint) { check(agent.received.isEmpty, "a computer with another certificate gets nothing, not even the ticket") } else {
            check(false, "a computer with another certificate gets nothing, not even the ticket")
        }
        agent.answer = #"{"ok":false,"reason":"expired","error":"old"}"#
        if case .refused("expired", "old") = await open() { check(true, "a refused ticket says why") } else { check(false, "a refused ticket says why") }
        agent.answer = ""
        agent.forget()
        for moment in [0, 150] {
            let begun = Date(), opening = Task { await open() }
            try? await Task.sleep(for: .milliseconds(moment))
            opening.cancel()
            var gone = false
            if case .unreachable = await opening.value { gone = true }
            check(gone && Date().timeIntervalSince(begun) < 1, "cancelled \(moment == 0 ? "at once" : "while the agent is thinking"), it ends at once")
        }
        check(agent.received == Data("\(ticket)\n".utf8), "and by then the agent had the ticket")
        agent.answer = #"{"ok":true}"#
        ExtraScreenLink.secondsToConnect = 0.4
        agent.delay = 0.8
        var isSlowOneOn = false
        if case .on(let slow, _) = await open() { isSlowOneOn = true; slow.finish() }
        check(isSlowOneOn, "an agent that takes longer to answer than to connect is waited for")
        ExtraScreenLink.secondsToConnect = 4
        agent.delay = 0
        agent.forget()
        guard case .on(let link, .cable) = await open() else { return check(false, "with its own certificate it's connected") }
        check(agent.received == Data("\(ticket)\n".utf8), "with its own certificate it's connected, and gets the ticket first")
        let picture = Data((0..<400_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }), sent = Lines()
        link.send(picture) { sent.add("\($0)") }
        await wait { agent.received.count >= picture.count + 65 && !sent.all.isEmpty }
        check(agent.received.dropFirst(65) == picture && sent.all == ["true"], "then the picture, whole")
        let wanted = Lines()
        link.onKeyframe = { wanted.add("whole") }
        agent.say(#"{"event":"key"#)
        try? await Task.sleep(for: .milliseconds(60))
        agent.say("frame\"}\n{\"event\":\"something new\"}\n")
        await wait { !wanted.all.isEmpty }
        check(wanted.all == ["whole"], "when it asks for a whole frame, in two pieces too, it's heard, and what's new to RubberMAC is passed over")
        agent.say("{\"event\":\"ended\",\"reason\":\"device\"}\n")
        let byHand = await end(link)
        check(byHand == .byHand, "Esc there ends it for good: \(byHand.map { "\($0)" } ?? "nothing")")
        guard case .on(let second, _) = await open() else { return check(false, "it connects again") }
        agent.isOver = false
        second.finish()
        await wait { agent.isOver }
        check(agent.isOver, "turned off here, the agent is told, so the picture goes at once")
        guard case .on(let third, _) = await open() else { return check(false, "it connects a third time") }
        agent.drop()
        let cut = await end(third)
        if case .lost = cut { check(true, "a cut is a lost connection, to be made again") } else { check(false, "a cut is a lost connection, to be made again: \(cut.map { "\($0)" } ?? "nothing")") }
    }

    // The way over SSH, with a shell here standing in for ssh.
    @MainActor static func playerChecks(_ check: Check) async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("extra-screen-player-\(getpid())")
        defer { try? FileManager.default.removeItem(at: file) }
        func player(_ script: String) -> ExtraScreenPlayer? { try? ExtraScreenPlayer(["-c", script, "sh", file.path], name: "pat-desk", tool: "/bin/sh") }
        func end(_ player: ExtraScreenPlayer?) async -> ExtraScreenEnd? {
            guard let player else { return nil }
            for await how in player.ended { return how }
            return nil
        }
        func send(_ data: Data, _ player: ExtraScreenPlayer?) async -> Bool {
            await withCheckedContinuation { done in player.map { $0.send(data) { done.resume(returning: $0) } } ?? done.resume(returning: false) }
        }
        let picture = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 17) })
        var now = player(#"cat > "$1""#)
        let went = await send(picture, now)
        now?.finish()
        var how = await end(now)
        check(went && how == .byHand && (try? Data(contentsOf: file)) == picture, "over SSH the whole picture goes too, and a player closed there stays closed")
        how = await end(player("echo no display >&2; exit 3"))
        check(how == .failed("pat-desk couldn't show the picture. no display"), "a player that can't start says why: \(how.map { "\($0)" } ?? "nothing")")
        now = player("exec sleep 30")
        now?.stop()
        how = await end(now)
        let after = await send(picture, now)
        now?.finish()
        if case .lost = how { check(!after, "stopped or cut, it's a lost connection, and nothing more goes out") } else { check(false, "stopped or cut, it's a lost connection, and nothing more goes out") }
    }

    static func encoderChecks(_ check: Check) {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let frames = Lines()
        // Which kinds of unit each frame has; 5 is a picture that can be shown without those before it.
        guard let image = made, let encoder = try? ExtraScreenEncoder(width: 640, height: 480, megabits: 5, output: { data in
            let bytes = [UInt8](data)
            let kinds = bytes.indices.dropLast(3).filter { bytes[$0] == 0 && bytes[$0 + 1] == 0 && bytes[$0 + 2] == 1 }.map { bytes[$0 + 3] & 31 }
            frames.add(kinds.contains(5) ? "whole" : "part")
        }) else { return check(false, "the Mac can make H.264") }
        for index in 0..<4 {
            encoder.encode(image, whole: index == 2)
            for _ in 0..<200 where frames.all.count <= index { Thread.sleep(forTimeInterval: 0.01) }
        }
        check(frames.all == ["whole", "part", "whole", "part"], "a whole frame is sent when it's asked for, and only then: \(frames.all)")
    }
}

// Texts from other threads.
private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    var all: [String] { lock.withLock { texts } }
    func add(_ text: String) { lock.withLock { texts.append(text) } }
}

// An IT-AI agent's side of the connection, on this Mac only, with a certificate made for the test.
final class MadeUpAgent: @unchecked Sendable {
    let fingerprint: String
    private let listener: NWListener, queue = DispatchQueue(label: "made-up-agent"), lock = NSLock()
    private var connection: NWConnection?, data = Data(), over = false, reply = ""
    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var received: Data { lock.withLock { data } }
    var isOver: Bool { get { lock.withLock { over } } set { lock.withLock { over = newValue } } }
    var answer: String { get { lock.withLock { reply } } set { lock.withLock { reply = newValue } } }
    var delay = 0.0
    func forget() { lock.withLock { data = Data() } }

    static func start() async -> MadeUpAgent? {
        guard let identity = makeIdentity(), let agent = try? MadeUpAgent(identity) else { return nil }
        agent.listener.start(queue: agent.queue)
        for _ in 0..<300 where agent.port == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        return agent.port == 0 ? nil : agent
    }

    private init(_ identity: SecIdentity) throws {
        var certificate: SecCertificate?
        SecIdentityCopyCertificate(identity, &certificate)
        fingerprint = certificate.map { ExtraScreenLink.fingerprint(SecCertificateCopyData($0) as Data) } ?? ""
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, sec_identity_create(identity)!)
        let parameters = NWParameters(tls: tls)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] new in
            guard let self else { return }
            lock.withLock { self.connection = new }
            new.start(queue: queue)
            receive(new, isFirst: true)
        }
    }

    private func receive(_ from: NWConnection, isFirst: Bool) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] new, _, isOver, error in
            guard let self else { return }
            lock.withLock { self.data += new ?? Data(); if isOver { self.over = true } }
            if isFirst, new != nil, !answer.isEmpty {
                queue.asyncAfter(deadline: .now() + delay) { from.send(content: Data("\(self.answer)\n".utf8), completion: .idempotent) }
            }
            if !isOver, error == nil { receive(from, isFirst: false) }
        }
    }

    func say(_ text: String) { lock.withLock { connection }?.send(content: Data(text.utf8), completion: .idempotent) }
    func drop() { lock.withLock { connection }?.forceCancel() }
    func stop() { listener.cancel(); drop() }

    // Kept out of every keychain.
    private static func makeIdentity() -> SecIdentity? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("extra-screen-agent-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout k -out c -days 2 -subj /CN=made-up && /usr/bin/openssl pkcs12 -export -inkey k -in c -out p -passout pass:test"]
        shell.currentDirectoryURL = folder
        shell.standardOutput = FileHandle.nullDevice
        shell.standardError = FileHandle.nullDevice
        guard (try? shell.run()) != nil else { return nil }
        shell.waitUntilExit()
        guard let file = try? Data(contentsOf: folder.appendingPathComponent("p")) else { return nil }
        var items: CFArray?
        let options = [kSecImportExportPassphrase: "test", kSecImportToMemoryOnly: true] as [CFString: Any]
        guard SecPKCS12Import(file as CFData, options as CFDictionary, &items) == errSecSuccess,
              let first = (items as? [[CFString: Any]])?.first, let identity = first[kSecImportItemIdentity] else { return nil }
        return (identity as! SecIdentity)
    }
}
