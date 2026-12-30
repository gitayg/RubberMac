import Foundation
import Security

// Which computer to use as a screen, as its IT-AI hub knows it: the hub's address, the device's HC address and a token
// for it. The hub's Share gives all three in one note, so pasting that note fills them in.
struct ExtraScreenAccess: Equatable {
    var hub = ""
    var device = ""
    var token = ""
    var name: String?

    var isComplete: Bool { Self.hubURL(hub) != nil && !device.isEmpty && !token.isEmpty }
    var target: String { "relay://\(device)" }

    // A token belongs to the hub that gave it. With another hub and no token of its own given, there's none, so it's
    // never sent to a hub it isn't for.
    func changed(to next: ExtraScreenAccess, tokenGiven: Bool) -> ExtraScreenAccess {
        var next = next
        if !hub.isEmpty, next.hub != hub, !tokenGiven { next.token = "" }
        return next
    }

    // Whatever the text has of the three; what it doesn't have stays empty.
    static func parse(_ text: String) -> ExtraScreenAccess {
        var access = ExtraScreenAccess()
        access.token = first(#"\b(mcp_[A-Za-z0-9_\-]{8,})"#, in: text) ?? ""
        access.device = deviceID(first(#"relay://([A-Za-z0-9_.\-]+)"#, in: text) ?? first(#"\b(hc-[0-9a-f]{6,})\b"#, in: text) ?? "")
        let hub = first(#"HAIVE_HUB=(https://[^\s"']+)"#, in: text) ?? first(#"(https://[^\s"'?]+)/m/exec"#, in: text) ?? ""
        access.hub = hubURL(hub)?.absoluteString ?? ""
        access.name = first(#"access to "([^"]+)""#, in: text)
        return access
    }

    static func deviceID(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = trimmed.hasPrefix("relay://") ? String(trimmed.dropFirst(8)) : trimmed
        return id.range(of: #"^[A-Za-z0-9_.\-]+$"#, options: .regularExpression) == nil ? "" : id
    }

    // Only https: the token goes with every request.
    static func hubURL(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") { trimmed = "https://" + trimmed }
        guard let url = URL(string: trimmed), url.scheme == "https", url.host?.isEmpty == false, url.user == nil, url.query == nil
        else { return nil }
        return url
    }

    private static func first(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}

// The token's place in the login keychain, so it's never in RubberMAC's settings file.
struct ExtraScreenToken {
    static let shared = ExtraScreenToken(service: "app.rubbermac.RubberMAC.extra-screen")
    let service: String

    private var query: [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "token"] }

    // Kept together with the hub it's for. Which hub to use is in the settings file, and other programs can change that.
    func read(for hub: String) -> String {
        var found: CFTypeRef?
        let wanted = query.merging([kSecReturnData: true]) { $1 }
        guard SecItemCopyMatching(wanted as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return "" }
        let parts = String(decoding: data, as: UTF8.self).split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        return parts.count == 2 && parts[0] == hub ? parts[1] : ""
    }

    @discardableResult
    func write(_ token: String, for hub: String = "") -> Bool {
        guard [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(query as CFDictionary)) else { return false }
        guard !token.isEmpty else { return true }
        let item = query.merging([kSecValueData: Data("\(hub)\n\(token)".utf8), kSecAttrLabel: "RubberMAC extra screen"]) { $1 }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

// What RubberMAC learned about the other computer the last time it reached it.
struct ExtraScreenMachine: Codable, Equatable {
    struct Address: Codable, Equatable { var address: String; var wifi: Bool }
    struct Mode: Codable, Equatable {
        var id: String; var width: Int; var height: Int; var hertz: Double
        var title: String { "\(Int(hertz.rounded())) Hz" }
    }

    var device: String
    var name: String
    var user: String
    var hostKey: String
    var helper: String
    var addresses: [Address]
    var modes: [Mode] = []
    var current: String?
    var locked = false

    // Without modes no screen has, as the sizes come from the other computer.
    var checked: ExtraScreenMachine {
        var machine = self
        machine.modes = modes.filter { mode in
            (320...16384).contains(mode.width) && (200...16384).contains(mode.height) && mode.hertz.isFinite && (1...1000).contains(mode.hertz)
                && mode.id.range(of: #"^[A-Za-z0-9@.+_\-]+$"#, options: .regularExpression) != nil
        }
        return machine
    }

    var currentMode: Mode? { modes.first { $0.id == current } }
    // The rates its screen has at the size it's using.
    var rates: [Mode] {
        guard let size = currentMode else { return [] }
        return modes.filter { $0.width == size.width && $0.height == size.height }.sorted { $0.hertz < $1.hertz }
    }
}
