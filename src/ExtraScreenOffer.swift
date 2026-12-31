import Foundation

// Leave to use the other computer's screen: where it is, how to know it's the right one, and a ticket for one picture.
struct ExtraScreenOffer: Equatable {
    var machine: ExtraScreenMachine
    var ticket: String
    var expires: Date

    init?(_ answer: ExtraScreenAnswer, device: String) {
        guard let ticket = answer.ticket, ticket.range(of: #"^[A-Za-z0-9]{16,120}$"#, options: .regularExpression) != nil,
              let fingerprint = answer.fingerprint, fingerprint.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil else { return nil }
        self.ticket = ticket
        expires = Date(timeIntervalSince1970: answer.ticket_expires ?? 0)
        machine = ExtraScreenMachine(device: device, name: answer.name ?? "The other computer", user: "", hostKey: "", helper: "",
                                     addresses: answer.addresses ?? [], modes: answer.modes ?? [], current: answer.current_mode,
                                     locked: answer.locked ?? false, fingerprint: fingerprint, scale: answer.scale).checked
    }
}

// The hub's answer about the other computer's screen, in its own words.
struct ExtraScreenAnswer: Decodable {
    var ok: Bool?, error: String?, missing: [String]?, enabled: Bool?, ended_at_device: Bool?, pending_approval: Bool?
    var name: String?, addresses: [ExtraScreenMachine.Address]?, modes: [ExtraScreenMachine.Mode]?, current_mode: String?, locked: Bool?
    // How much larger that computer draws things, such as 1.5; not every agent says.
    var scale: Double?
    var fingerprint: String?, ticket: String?, ticket_expires: Double?
}

// Why the screen can't be used this way now, and so what to do instead.
struct ExtraScreenRefusal: Error, Equatable {
    enum Kind {
        // The hub or the agent is from before it could do this.
        case old
        // Not on this kind of computer yet, not with this token, or not turned on there: someone has to change something.
        case unsupported, notAllowed, turnedOff, token
        // Trying again later can help.
        case notReady, unreachable
        case endedThere
    }
    var kind: Kind
    var message: String
}

extension ExtraScreenHub {
    enum Ask: String { case status, open, rate, close }

    // unattended: nobody pressed Connect, so a screen that was closed there stays closed.
    func screenRequest(_ ask: Ask, mode: String? = nil, unattended: Bool = false) throws -> URLRequest {
        var body: [String: Any] = ["target": access.target, "op": ask.rawValue]
        if let mode { body["mode"] = mode }
        if unattended { body["reconnect"] = true }
        return try post("m/extra-screen", body)
    }

    func screen(_ ask: Ask, mode: String? = nil, unattended: Bool = false, within seconds: TimeInterval = 60) async throws -> ExtraScreenAnswer {
        let data: Data, response: URLResponse
        do {
            var request = try screenRequest(ask, mode: mode, unattended: unattended)
            request.timeoutInterval = seconds
            (data, response) = try await send(request)
        } catch let error as ExtraScreenError { throw error } catch {
            throw ExtraScreenRefusal(kind: .unreachable, message: "The IT-AI hub can't be reached: \(error.localizedDescription)")
        }
        return try Self.screenAnswer(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func screenAnswer(_ data: Data, status: Int) throws -> ExtraScreenAnswer {
        let answer = try? JSONDecoder().decode(ExtraScreenAnswer.self, from: data)
        if status == 200, let answer, answer.ok == true { return answer }
        let said = answer?.error ?? ""
        func refusal(_ kind: ExtraScreenRefusal.Kind, _ message: String) -> ExtraScreenRefusal { ExtraScreenRefusal(kind: kind, message: message) }
        if answer?.pending_approval == true { throw refusal(.token, "The hub is waiting for someone to approve this. Approve it in IT-AI, then connect again.") }
        if answer?.ended_at_device == true { throw refusal(.endedThere, "Someone closed it on the other computer.") }
        switch status {
        case 501:
            throw refusal(.unsupported, "The IT-AI agent there can't show a picture on this kind of computer yet. Update the hub and the agent, then connect again.")
        case 404 where said == "unknown device": throw refusal(.token, "The IT-AI hub doesn't know this computer any more.")
        case 404, 405: throw refusal(.old, "The IT-AI hub is too old for this.")
        case 403 where said.contains("allowlist"): throw refusal(.old, "The IT-AI hub is too old for this.")
        case 403 where said.contains("extra screen"):
            throw refusal(.notAllowed, "This token isn't for using the computer as a screen. In IT-AI, make a new one with “Can use it as an extra screen” ticked, and paste its note.")
        case 401, 403: throw refusal(.token, "The hub refused the token: it may have expired, or be for another computer.")
        case 409 where said.contains("needs agent"): throw refusal(.old, "The IT-AI agent there is too old for this.")
        case 409 where said.contains("not turned on") || said.contains("turned off"):
            throw refusal(.turnedOff, "Extra screen isn't turned on for this computer. Its owner turns it on in IT-AI: open the computer there and press “Extra screen…”.")
        case 409: throw refusal(.notReady, "It isn't ready: \((answer?.missing?.joined(separator: "; ") ?? said).prefix(300)).")
        case 502, 503, 504: throw refusal(.unreachable, "IT-AI can't reach the other computer. Is it on, and connected?")
        default: throw refusal(.unreachable, said.isEmpty ? "The IT-AI hub gave an answer RubberMAC can't read (\(status))." : "The IT-AI hub said: \(said.prefix(300))")
        }
    }
}
