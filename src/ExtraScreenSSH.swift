import Foundation
import Network

// The direct link to the other computer: RubberMAC's own key, and only the host key its IT-AI agent reported.
struct ExtraScreenSSH {
    static let shared = ExtraScreenSSH(folder: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ScreenTools/extra-screen"))
    // What a computer goes by in the list of keys to trust, whatever its address is.
    static func alias(_ device: String) -> String { "rubbermac-\(device)" }
    private static let writing = NSLock()

    let folder: URL
    private var key: URL { folder.appendingPathComponent("key") }
    private var knownHosts: URL { folder.appendingPathComponent("known_hosts") }

    struct Result { var status: Int32; var output: String; var errors: String }

    // Made the first time. It never leaves this Mac.
    func publicKey() async throws -> String {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !files.fileExists(atPath: key.path) {
            let made = try await Self.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", ExtraScreenRemote.keyName, "-f", key.path], timeout: 10)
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
        try Self.writing.withLock {
            try (others(than: machine.device) + ["\(Self.alias(machine.device)) \(machine.hostKey)"]).map { $0 + "\n" }.joined()
                .write(to: knownHosts, atomically: true, encoding: .utf8)
        }
    }

    // One set up before each computer had a line of its own.
    func trustIfNew(_ machine: ExtraScreenMachine) throws {
        if !trusted().contains(where: { $0.hasPrefix("\(Self.alias(machine.device)) ") }) { try trust(machine) }
    }

    func forget(_ device: String) {
        Self.writing.withLock {
            let left = others(than: device)
            if left != trusted() { try? left.map { $0 + "\n" }.joined().write(to: knownHosts, atomically: true, encoding: .utf8) }
        }
    }

    private func trusted() -> [String] {
        ((try? String(contentsOf: knownHosts, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private func others(than device: String) -> [String] {
        trusted().filter { !$0.hasPrefix("\(Self.alias(device)) ") && !$0.hasPrefix("\(ExtraScreenRemote.keyName) ") }
    }

    func arguments(_ machine: ExtraScreenMachine, host: String, command: String) -> [String] {
        ["-F", "/dev/null", "-T", "-i", key.path, "-l", machine.user] + [
            "IdentitiesOnly=yes", "IdentityAgent=none", "BatchMode=yes", "StrictHostKeyChecking=yes", "HostKeyAlias=\(Self.alias(machine.device))",
            "HostKeyAlgorithms=ssh-ed25519", "UserKnownHostsFile=\"\(knownHosts.path)\"", "GlobalKnownHostsFile=/dev/null",
            "Compression=no", "Ciphers=^aes128-gcm@openssh.com", "IPQoS=lowdelay", "ConnectTimeout=3", "ServerAliveInterval=3",
            "ServerAliveCountMax=3", "ControlPath=none",
        ].flatMap { ["-o", $0] } + ["--", host, command]
    }

    func report(_ machine: ExtraScreenMachine, at host: String) async -> ExtraScreenMachine? {
        let result = try? await Self.run("/usr/bin/ssh", arguments(machine, host: host, command: "report"), timeout: 12)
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
    struct Candidate: Equatable { var host: String; var link: Link; var port: UInt16? }
    struct Found { var host: String; var link: Link; var machine: ExtraScreenMachine }

    // The cable first, then Wi-Fi, then its name. A permanent fe80 address says nothing about which of the Mac's ports
    // leads to it, so it's tried on each.
    static func candidates(_ machine: ExtraScreenMachine, links: [String]) -> [Candidate] {
        let known = machine.addresses.flatMap { address -> [Candidate] in
            let link: Link = address.wifi ? .wifi : .cable, port = address.port.flatMap(UInt16.init(exactly:))
            if let v6 = IPv6Address(address.address) {
                return v6.isLinkLocal ? links.map { Candidate(host: "\(address.address)%\($0)", link: link, port: port) }
                    : [Candidate(host: address.address, link: link, port: port)]
            }
            guard let v4 = IPv4Address(address.address), !v4.isLinkLocal else { return [] }
            return [Candidate(host: address.address, link: link, port: port)]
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

    // The best that answers with the right key wins.
    static func find(_ machine: ExtraScreenMachine, ssh: ExtraScreenSSH, links: [String] = activeLinks()) async -> Found? {
        await best(of: candidates(machine, links: links)) { await ssh.report(machine, at: $0.host) }
            .map { Found(host: $0.host, link: $0.link, machine: $1) }
    }

    // All are tried at once, and the first in order that works is taken. Once one does, those before it get only as long as
    // patience, when it's given: some addresses, such as a virtual machine's, never answer. What else worked goes to unused.
    static func best<Way>(of options: [Candidate], patience: Duration? = nil, unused: @escaping (Way) -> Void = { _ in },
                          _ attempt: @escaping (Candidate) async -> Way?) async -> (Candidate, Way)? {
        await withTaskGroup(of: (Int, Way?).self) { group in
            for (index, option) in options.enumerated() {
                group.addTask { (index, await attempt(option)) }
            }
            var ways: [Int: Way] = [:], waiting = Set(options.indices), best: Int?, isTimed = false
            for await (index, way) in group {
                if best != nil { way.map(unused); continue }
                if index < 0 { waiting = [] } else { waiting.remove(index) }
                if let way { ways[index] = way }
                guard let first = ways.keys.min() else { continue }
                if waiting.contains(where: { $0 < first }) {
                    if let patience, !isTimed {
                        isTimed = true
                        group.addTask { try? await Task.sleep(for: patience); return (-1, nil) }
                    }
                    continue
                }
                best = first
                group.cancelAll()
                for (index, way) in ways where index != first { unused(way) }
            }
            return best.flatMap { index in ways[index].map { (options[index], $0) } }
        }
    }
}
