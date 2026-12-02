import AppKit

protocol SwitcherPlaced: SwitcherOrderable {
    var spaces: [UInt64] { get }
}

extension SwitcherEntry: SwitcherPlaced {}

// Alt-Tab's windows by desktop. The ones on the desktop showing come first (on every display, as those need no switch),
// so a quick Alt-Tab stays on it; then each other desktop and full-screen Space, the one used last first; then any the
// window server can't place. Each group keeps the switch order of its windows.
enum SwitcherGroups {
    struct Space: Equatable {
        let id: UInt64
        let display: String
        let isCurrent: Bool
    }

    enum Place: Hashable {
        case current
        case space(UInt64)
        case unknown
    }

    struct Group: Equatable {
        let place: Place
        // The Spaces its header names: for the desktop showing, those of its Spaces that hold one of its windows.
        let spaces: [UInt64]
        let range: Range<Int>
        var name = ""
    }

    static let thisDesktop = "This Desktop"
    static let otherDesktop = "Another Desktop"
    static let otherWindows = "Other Windows"

    // Desktops and full-screen Spaces in Mission Control's order, display by display.
    static func spaces(in displays: [[String: Any]]) -> [Space] {
        displays.flatMap { display -> [Space] in
            let identifier = display["Display Identifier"] as? String ?? ""
            let current = (display["Current Space"] as? [String: Any]).flatMap(spaceID)
            return (display["Spaces"] as? [[String: Any]] ?? []).compactMap { space in
                guard let id = spaceID(space), let type = (space["type"] as? NSNumber)?.intValue,
                      type == DesktopNames.desktopType || type == DesktopNames.fullScreenType else { return nil }
                return Space(id: id, display: identifier, isCurrent: id == current)
            }
        }
    }

    // ordered: in switch order. With no Spaces to go by, one group as it came.
    static func grouped<T: SwitcherPlaced>(_ ordered: [T], recent: [CGWindowID], onScreen: Set<CGWindowID>,
                                           spaces: [Space]) -> (items: [T], groups: [Group]) {
        let showing = spaces.filter(\.isCurrent).map(\.id)
        guard !ordered.isEmpty else { return ([], []) }
        guard !spaces.isEmpty else { return (ordered, [Group(place: .current, spaces: showing, range: ordered.indices)]) }
        let position = Dictionary(spaces.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let current = Set(showing)
        let rank = Dictionary(recent.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        func place(_ item: T) -> Place {
            let known = item.spaces.filter { position[$0] != nil }
            if known.contains(where: current.contains) { return .current }
            if let first = known.min(by: { position[$0]! < position[$1]! }) { return .space(first) }
            return item.windowID.map(onScreen.contains) == true ? .current : .unknown
        }
        var members: [Place: [Int]] = [:]
        for (i, item) in ordered.enumerated() { members[place(item), default: []].append(i) }
        func key(_ place: Place) -> (Int, Int, Int) {
            switch place {
            case .current: return (0, 0, 0)
            case .unknown: return (2, 0, 0)
            case .space(let id):
                let used = members[place, default: []].compactMap { ordered[$0].windowID.flatMap { rank[$0] } }.min()
                return (1, used ?? Int.max, position[id] ?? Int.max)
            }
        }
        var items: [T] = []
        var groups: [Group] = []
        for place in members.keys.sorted(by: { key($0) < key($1) }) {
            let start = items.count
            let indices = members[place, default: []]
            items += indices.map { ordered[$0] }
            let named: [UInt64]
            switch place {
            case .current:
                let holding = Set(indices.flatMap { ordered[$0].spaces })
                let held = showing.filter(holding.contains)
                named = held.isEmpty ? showing : held
            case .space(let id): named = [id]
            case .unknown: named = []
            }
            groups.append(Group(place: place, spaces: named, range: start..<items.count))
        }
        return (items, groups)
    }

    // Each header names its Spaces as the desktop-name card does, adding the screen's name to one that a Space on
    // another display shares.
    static func named(_ groups: [Group], spaces: [Space], names: [UInt64: String], screenName: (String) -> String?) -> [Group] {
        let display = Dictionary(spaces.map { ($0.id, $0.display) }, uniquingKeysWith: { first, _ in first })
        var displaysOf: [String: Set<String>] = [:]
        for id in Set(groups.flatMap(\.spaces)) {
            if let name = names[id], let on = display[id] { displaysOf[name, default: []].insert(on) }
        }
        func label(_ id: UInt64) -> String? {
            guard let name = names[id] else { return nil }
            guard displaysOf[name, default: []].count > 1, let screen = display[id].flatMap(screenName) else { return name }
            return "\(name) (\(screen))"
        }
        return groups.map { group in
            var group = group
            let labels = group.spaces.compactMap(label)
            switch group.place {
            case .current: group.name = labels.isEmpty ? thisDesktop : labels.joined(separator: " · ")
            case .space: group.name = labels.first ?? otherDesktop
            case .unknown: group.name = otherWindows
            }
            return group
        }
    }

    // The names of these Spaces, as the desktop-name card shows them.
    static func names(in displays: [[String: Any]], of wanted: Set<UInt64>, store: DesktopNameStore = DesktopNameStore(),
                      lookup: DesktopNames.Lookup) -> [UInt64: String] {
        var names: [UInt64: String] = [:]
        for display in displays {
            let list = display["Spaces"] as? [[String: Any]] ?? []
            for id in list.compactMap(spaceID) where wanted.contains(id) {
                guard let space = DesktopNames.space(id, among: list, lookup: lookup) else { continue }
                names[id] = DesktopNames.key(space).flatMap(store.name) ?? DesktopNames.defaultName(space)
            }
        }
        return names
    }

    // The card's way of naming Spaces, with Accessibility calls that give up on a hung app, as Alt-Tab must.
    static var boundedLookup: DesktopNames.Lookup {
        var lookup = DesktopNames.Lookup()
        lookup.title = { pid, id in
            let app = AX.app(pid)
            AXUIElementSetMessagingTimeout(app, 0.25)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
                  let windows = value as? [AXUIElement] else { return nil }
            windows.forEach { AXUIElementSetMessagingTimeout($0, 0.25) }
            return windows.first { AX.windowID(of: $0) == id }.flatMap { AX.string($0, kAXTitleAttribute) }
        }
        return lookup
    }

    static func screenName(_ identifier: String) -> String? {
        guard let screen = DesktopNames.screen(for: identifier, in: DesktopNames.screens()) else { return nil }
        return NSScreen.screens.first { $0.displayID == screen.id }?.localizedName
    }

    private static func spaceID(_ space: [String: Any]) -> UInt64? {
        ((space["ManagedSpaceID"] ?? space["id64"]) as? NSNumber)?.uint64Value
    }
}
