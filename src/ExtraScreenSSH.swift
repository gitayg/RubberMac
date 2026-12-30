import Foundation
import Network

// The direct link to the other computer: RubberMAC's own key, and only the host key its IT-AI agent reported.
struct ExtraScreenSSH {
    static let shared = ExtraScreenSSH(folder: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ScreenTools/extra-screen"))
    static let alias = "rubbermac-extra-screen"

    let folder: URL
    private var key: URL { folder.appendingPathComponent("key") }
    private var knownHosts: URL { folder.appendingPathComponent("known_hosts") }

    struct Result { var status: Int32; var output: String; var errors: String }

    // Made the first time. It never leaves this Mac.
    func publicKey() async throws -> String {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !files.fileExists(atPath: key.path) {
            let made = try await Self.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", Self.alias, "-f", key.path], timeout: 10)
            guard made.status == 0 else { throw ExtraScreenError(message: "RubberMAC couldn't make its key: \(made.errors)", isFinal: true) }
        }
        return try String(contentsOf: key.appendingPathExtension("pub"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isHostKey(_ text: String) -> Bool { text.range(of: #"^ssh-ed25519 [A-Za-z0-9+/=]+$"#, options: .regularExpression) != nil }
    static func isUser(_ text: String) -> Bool { text.range(of: #"^[A-Za-z_][A-Za-z0-9_.\-]*$"#, options: .regularExpression) != nil }

    func trust(_ machine: ExtraScreenMachine) throws {
        guard Self.isHostKey(machine.hostKey), Self.isUser(machine.user) else {
            throw ExtraScreenError(message: "\(machine.name) reported an SSH key RubberMAC can't use.", isFinal: true)
        }
        try "\(Self.alias) \(machine.hostKey)\n".write(to: knownHosts, atomically: true, encoding: .utf8)
    }

    func arguments(user: String, host: String, command: String) -> [String] {
        ["-F", "/dev/null", "-T", "-i", key.path, "-l", user] + [
            "IdentitiesOnly=yes", "IdentityAgent=none", "BatchMode=yes", "StrictHostKeyChecking=yes", "HostKeyAlias=\(Self.alias)",
            "HostKeyAlgorithms=ssh-ed25519", "UserKnownHostsFile=\"\(knownHosts.path)\"", "GlobalKnownHostsFile=/dev/null",
            "Compression=no", "Ciphers=^aes128-gcm@openssh.com", "IPQoS=lowdelay", "ConnectTimeout=3", "ServerAliveInterval=3",
            "ServerAliveCountMax=3", "ControlPath=none",
        ].flatMap { ["-o", $0] } + ["--", host, command]
    }

    func report(_ machine: ExtraScreenMachine, at host: String) async -> ExtraScreenMachine? {
        let result = try? await Self.run("/usr/bin/ssh", arguments(user: machine.user, host: host, command: "report"), timeout: 12)
        guard let result, result.status == 0 else { return nil }
        return ExtraScreenRemote.machine(from: result.output, device: machine.device)
    }

    // Ends early when its task is cancelled or the time is up.
    static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) async throws -> Result {
        let process = Process()
        let running = NSLock()
        var stopped = false
        func stop() {
            running.withLock {
                stopped = true
                if process.isRunning { process.terminate() }
            }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let output = Pipe(), errors = Pipe()
                    process.executableURL = URL(fileURLWithPath: tool)
                    process.arguments = arguments
                    process.standardInput = FileHandle.nullDevice
                    process.standardOutput = output
                    process.standardError = errors
                    do {
                        try running.withLock {
                            if stopped { throw CancellationError() }
                            try process.run()
                        }
                    } catch { return continuation.resume(throwing: error) }
                    let limit = DispatchWorkItem { stop() }
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: limit)
                    let text = output.fileHandleForReading.readDataToEndOfFile()
                    let problem = errors.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    limit.cancel()
                    continuation.resume(returning: Result(status: process.terminationStatus, output: String(decoding: text, as: UTF8.self),
                                                          errors: String(decoding: problem, as: UTF8.self)))
                }
            }
        } onCancel: { stop() }
    }
}

// Where the other computer is on the network.
enum ExtraScreenFinder {
    enum Link: String { case cable, wifi, unknown }
    struct Candidate: Equatable { var host: String; var link: Link }
    struct Found { var host: String; var link: Link; var machine: ExtraScreenMachine }

    // The cable first, then Wi-Fi, then its name. A permanent fe80 address says nothing about which of the Mac's ports
    // leads to it, so it's tried on each.
    static func candidates(_ machine: ExtraScreenMachine, links: [String]) -> [Candidate] {
        let known = machine.addresses.flatMap { address -> [Candidate] in
            let link: Link = address.wifi ? .wifi : .cable
            if let v6 = IPv6Address(address.address) {
                return v6.isLinkLocal ? links.map { Candidate(host: "\(address.address)%\($0)", link: link) }
                    : [Candidate(host: address.address, link: link)]
            }
            guard let v4 = IPv4Address(address.address), !v4.isLinkLocal else { return [] }
            return [Candidate(host: address.address, link: link)]
        }
        let byName = machine.name.range(of: #"^[A-Za-z0-9][A-Za-z0-9\-]*$"#, options: .regularExpression) == nil ? []
            : [Candidate(host: "\(machine.name).local", link: .unknown)]
        return known.filter { $0.link == .cable } + known.filter { $0.link == .wifi } + byName
    }

    // The Mac's network ports that are connected now.
    static func activeLinks() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var names: [String] = []
        for entry in sequence(first: first, next: { $0?.pointee.ifa_next }).compactMap({ $0?.pointee }) {
            let name = String(cString: entry.ifa_name), flags = Int32(entry.ifa_flags)
            if name.hasPrefix("en"), entry.ifa_addr?.pointee.sa_family == UInt8(AF_INET6), flags & IFF_RUNNING != 0,
               !names.contains(name) { names.append(name) }
        }
        return names
    }

    // All are tried at once; the best that answers with the right key wins.
    static func find(_ machine: ExtraScreenMachine, ssh: ExtraScreenSSH, links: [String] = activeLinks()) async -> Found? {
        let options = candidates(machine, links: links)
        return await withTaskGroup(of: (Int, ExtraScreenMachine?).self) { group in
            for (index, option) in options.enumerated() {
                group.addTask { (index, await ssh.report(machine, at: option.host)) }
            }
            var answers: [Int: ExtraScreenMachine?] = [:]
            for await (index, answer) in group {
                answers[index] = .some(answer)
                for (index, option) in options.enumerated() {
                    guard let answer = answers[index] else { break }
                    if let answer { group.cancelAll(); return Found(host: option.host, link: option.link, machine: answer) }
                }
            }
            return nil
        }
    }
}
