import Foundation

struct ExtraScreenError: Error, Equatable {
    let message: String
    // Trying again later can't help: the person has to change something.
    var isFinal = false
}

// The other computer's IT-AI hub. It gives leave to use the screen (ExtraScreenOffer.swift); where the hub or the agent is
// older, it runs the commands that set the computer up. The picture never goes this way.
struct ExtraScreenHub {
    let access: ExtraScreenAccess
    var send: (URLRequest) async throws -> (Data, URLResponse) = { try await session.data(for: $0) }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    // A redirect could carry the token to another server.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    func request(_ command: String) throws -> URLRequest { try post("m/exec", ["target": access.target, "cmd": command]) }

    func post(_ path: String, _ body: [String: Any]) throws -> URLRequest {
        guard let hub = ExtraScreenAccess.hubURL(access.hub) else {
            throw ExtraScreenError(message: "The hub's address isn't a web address starting with https://.", isFinal: true)
        }
        var request = URLRequest(url: hub.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(access.token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    func run(_ command: String) async throws -> String {
        let data: Data, response: URLResponse
        do { (data, response) = try await send(request(command)) } catch let error as ExtraScreenError { throw error } catch {
            throw ExtraScreenError(message: "The IT-AI hub can't be reached: \(error.localizedDescription)")
        }
        return try Self.output(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func output(_ data: Data, status: Int) throws -> String {
        let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        if answer?["pending_approval"] as? Bool == true {
            throw ExtraScreenError(message: "The token is read-only, so the hub is waiting for someone to approve this. "
                                   + "Approve it in the hub, or use a read/write token, then connect again.", isFinal: true)
        }
        if status == 401 || status == 403 {
            throw ExtraScreenError(message: "The hub refused the token: it may have expired, or be for another computer.", isFinal: true)
        }
        guard let answer else { throw ExtraScreenError(message: "The IT-AI hub gave an answer RubberMAC can't read (\(status)).") }
        if answer["ok"] as? Bool == false, answer["stdout"] == nil, answer["output"] == nil {
            throw ExtraScreenError(message: "The IT-AI hub said: \(answer["error"] as? String ?? "error \(status)")")
        }
        return answer["stdout"] as? String ?? answer["output"] as? String ?? ""
    }
}
