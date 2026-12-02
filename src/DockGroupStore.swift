import Foundation

// What grouping the Dock by desktop remembers across restarts of RubberMAC: which apps it put in while open, which the
// user took off by hand, the kept apps as it last saw them, and since when it has been grouping. The order the Dock had
// before is kept apart, in DockOrderStore, where Put Back finds it. The self-test points both at scratch files.
struct DockGroupStore {
    struct Saved: Equatable {
        var memory: DockGroupModel.Memory
        var since: Date
    }

    static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ScreenTools/dock-group.plist")

    var url = defaultURL

    func load() -> Saved? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let since = plist["since"] as? Date else { return nil }
        let memory = DockGroupModel.Memory(added: plist["added"] as? [String] ?? [], declined: plist["declined"] as? [String] ?? [],
                                           seen: plist["seen"] as? [String] ?? [])
        return Saved(memory: memory, since: since)
    }

    func save(_ saved: Saved) throws {
        let plist: [String: Any] = ["added": saved.memory.added, "declined": saved.memory.declined, "seen": saved.memory.seen,
                                    "since": saved.since]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    func clear() {
        try? FileManager.default.removeItem(at: url)
    }
}
