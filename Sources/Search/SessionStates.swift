import Foundation

@MainActor
enum SessionStates {
    struct Kept: Codable, Equatable {
        var url: String
        var state: Data
    }

    private static var known: [UUID: [String: Kept]] = [:]
    private static var written: [UUID: [ObjectIdentifier: Set<String>]] = [:]

    private static func file(_ space: UUID) -> URL {
        Store.file(space == Space.firstID ? "session-states.plist" : "session-states-\(space.uuidString).plist")
    }

    static func read(space: UUID, naming row: Session.Shape? = nil) -> [String: Kept] {
        if let kept = known[space] { return kept }
        let stored = (try? Data(contentsOf: file(space)))
            .flatMap { try? PropertyListDecoder().decode([String: Kept].self, from: $0) } ?? [:]
        var named = Set(row?.tabs.compactMap(\.state) ?? [])
        named.formUnion(Session.read(space: space).tabs.compactMap(\.state))
        for record in Browsers.read() { named.formUnion(record.rows[space.uuidString]?.tabs.compactMap(\.state) ?? []) }
        named.formUnion(liveKeys())
        let kept = stored.filter { named.contains($0.key) }
        known[space] = kept
        if kept.count != stored.count { save(space, kept, now: false) }
        return kept
    }

    static func state(for entry: Session.Entry, in kept: [String: Kept]) -> Data? {
        guard let key = entry.state, let found = kept[key], found.url == entry.url else { return nil }
        return found.state
    }

    static func keep(_ tabs: [Tab], space: UUID, from browser: Browser, now: Bool, shown: Set<Tab.ID> = [], all: Bool = true) {
        var kept = read(space: space)
        var changed = false
        let owner = ObjectIdentifier(browser)
        let before = written[space]?[owner] ?? []
        let row = Set(tabs.map(\.stateKey))
        for key in before.subtracting(row).subtracting(liveKeys()) {
            if kept.removeValue(forKey: key) != nil { changed = true }
        }
        for tab in tabs {
            let key = tab.stateKey
            guard all || tab.stateDirty || tab.asleep || shown.contains(tab.id) || kept[key] == nil else { continue }
            if let state = tab.keptState {
                let fresh = Kept(url: state.url.absoluteString, state: state.state)
                if kept[key] != fresh {
                    kept[key] = fresh
                    changed = true
                }
                tab.stateDirty = false
            } else if tab.asleep, kept.removeValue(forKey: key) != nil {
                changed = true
            }
        }
        written[space, default: [:]][owner] = before.union(row).filter { kept[$0] != nil }
        guard changed else { return }
        known[space] = kept
        save(space, kept, now: now)
    }

    static func erase(space: UUID) {
        known[space] = nil
        written[space] = nil
        Disk.remove(file(space))
    }

    static func unload() {
        precondition(Store.unitTests)
        known = [:]
        written = [:]
    }

    private static func liveKeys() -> Set<String> {
        Set(Browsers.all.flatMap { ($0.tabs + $0.parkedTabs).map(\.stateKey) })
    }

    private static func save(_ space: UUID, _ kept: [String: Kept], now: Bool) {
        Disk.write(file(space), now: now) {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            return try? encoder.encode(kept)
        }
    }
}
