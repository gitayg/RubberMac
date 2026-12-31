import Foundation

// The first connection: through the IT-AI agent, puts RubberMAC's helper and key on the other computer and learns what
// it needs to reach it directly.
struct ExtraScreenSetup {
    let hub: ExtraScreenHub
    let ssh: ExtraScreenSSH
    // Whether installing these there is all right. Not asked when nothing's missing.
    var mayInstall: @MainActor ([String]) -> Bool
    var progress: @MainActor (String) -> Void
    var pause: Duration = .seconds(3)

    func run() async throws -> ExtraScreenMachine {
        await progress("Reaching the other computer through IT-AI…")
        let found = ExtraScreenRemote.Found(try await hub.run(ExtraScreenRemote.look))
        try Self.check(found)
        let key = try await ssh.publicKey()
        let missing = found.missing
        if !missing.isEmpty, await !mayInstall(missing) { throw CancellationError() }
        if !missing.isEmpty || found.helper != ExtraScreenRemote.helperHash || !found.keys.contains(Self.blob(key)) {
            await progress("Setting up the other computer…")
            let answer = try await hub.run(ExtraScreenRemote.setUp(publicKey: key, missing: missing))
            if answer.contains("NOSUDO") {
                throw ExtraScreenError(message: "RubberMAC can't install software there. On that computer, run “\(ExtraScreenRemote.installByHand)”, which installs "
                                       + "\(missing.joined(separator: " and ")), then connect again.", isFinal: true)
            }
            if answer.contains("INSTALLING") { try await waitForInstall(missing) } else if !answer.contains("READY") {
                throw ExtraScreenError(message: "Setting up the other computer failed: \(answer.suffix(200))", isFinal: true)
            }
        }
        await progress("Finding it on your network…")
        guard let machine = ExtraScreenRemote.machine(from: try await hub.run(ExtraScreenRemote.report), device: hub.access.device) else {
            throw ExtraScreenError(message: "The other computer didn't say where it is. Is someone signed in on it?")
        }
        try ssh.trust(machine)
        return machine
    }

    static func blob(_ publicKey: String) -> String { publicKey.split(separator: " ").dropFirst().first.map(String.init) ?? "" }

    static func check(_ found: ExtraScreenRemote.Found) throws {
        guard !found.os.isEmpty, found.have.contains("python3") || found.hasApt else {
            throw ExtraScreenError(message: "This IT-AI hub or agent is too old to show a picture itself, and RubberMAC can set up only Ubuntu and Debian computers. Update both, then connect again.", isFinal: true)
        }
        guard found.hasApt, found.have.contains("python3") else {
            throw ExtraScreenError(message: "Extra Screens works with Ubuntu and Debian computers with Python; this one has \(found.os).", isFinal: true)
        }
        guard found.hasDesktop else {
            throw ExtraScreenError(message: "The IT-AI agent there doesn't run as the person using the computer, so it can't show a picture. "
                                   + "Sign in on it, or run the agent as that person.", isFinal: true)
        }
    }

    private func waitForInstall(_ missing: [String]) async throws {
        for _ in 0..<200 {
            await progress("Installing \(missing.joined(separator: " and ")) on the other computer…")
            try await Task.sleep(for: pause)
            // One missed answer isn't a failed installation.
            guard let state = try? await hub.run(ExtraScreenRemote.installState),
                  let done = state.split(separator: "\n").last(where: { $0.hasPrefix("DONE ") }) else { continue }
            guard done == "DONE 0" else {
                throw ExtraScreenError(message: "Installing on the other computer failed: \(state.suffix(200))", isFinal: true)
            }
            return
        }
        throw ExtraScreenError(message: "Installing on the other computer is taking too long. Try again in a while.", isFinal: true)
    }
}
