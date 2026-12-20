import AppKit
import Foundation

@MainActor
final class PersonWatch {
    private static var live: [ObjectIdentifier: PersonWatch] = [:]
    private static let beat: Duration = .milliseconds(250)

    static let contract = "sampled"
    static let intervalMilliseconds = 250

    private let connection: LineConnection
    private weak var browser: Browser?
    private let box: BrowserToolbox
    private let only: Set<String>
    private let walled: Bool
    private let mine: UUID?
    private var seen: [String: [String: [String: Any]]] = [:]
    private var sample: UInt64 = 0
    private var running = true
    private var link: UUID?
    private var request: [String: Any] = [:]

    private init(connection: LineConnection, browser: Browser, box: BrowserToolbox, only: Set<String>, walled: Bool = false, mine: UUID? = nil) {
        self.connection = connection
        self.browser = browser
        self.box = box
        self.only = only
        self.walled = walled
        self.mine = mine
    }

    static func handle(_ request: [String: Any], browser: Browser, socket: AgentSocket, on connection: LineConnection) {
        let box = socket.box
        box.browser = browser
        guard box.open else {
            connection.send(ToolFailure.error("agents_off", "Agents are off in Broadway"))
            return connection.close()
        }
        let link = socket.link(for: request, create: false)
        if AgentPolicy.verdict(.tab, mode: AgentLimits.mode(browser.prefs.agentMode, link: link, request: request), rule: nil) == .ask {
            connection.send(ToolFailure.error("needs_task", "This needs the person's yes, and only a connected agent can ask for it. Nothing was done."))
            return connection.close()
        }
        let watch = PersonWatch(connection: connection, browser: browser, box: box, only: Set(request["only"] as? [String] ?? Self.kinds),
                                walled: AgentWall.walled(link) || AgentWall.walled(request), mine: link?.id)
        watch.link = link?.id
        watch.request = request
        let key = ObjectIdentifier(connection)
        live[key] = watch
        connection.onClose = { [previous = connection.onClose] in
            previous?()
            MainActor.assumeIsolated {
                live[key]?.running = false
                live[key] = nil
            }
        }
        connection.send(["ok": true, "data": ["watching": true, "contract": Self.contract,
                                                  "intervalMs": Self.intervalMilliseconds, "sample": 0]])
        Task { @MainActor in await watch.run() }
    }

    static let kinds = ["tabs", "spaces", "downloads", "approvals"]

    static func ending(open: Bool, mode: AgentMode?) -> [String: Any]? {
        guard open else { return ToolFailure.error("agents_off", "Agents are off in Broadway") }
        if let mode, AgentPolicy.verdict(.tab, mode: mode, rule: nil) == .ask {
            return ToolFailure.error("needs_task", "Agents are set to Ask now, so watching stopped")
        }
        return nil
    }

    private func run() async {
        _ = look()
        while running {
            try? await Task.sleep(for: Self.beat)
            guard running else { return }
            let mode = browser.map { AgentLimits.mode($0.prefs.agentMode, link: link.flatMap { AgentLinks.shared.link($0) }, request: request) }
            if let last = Self.ending(open: box.open, mode: mode) {
                connection.send(last)
                return connection.close()
            }
            for (name, fields) in look() { send(name, fields) }
        }
    }

    private func send(_ name: String, _ fields: [String: Any]) {
        var event = fields
        event["event"] = name
        event["at"] = PersonCommands.stamp(Date())
        event["sample"] = Int(sample)
        connection.send(["ok": true, "data": AgentSecrets.scrub(event, sealed: AgentSeals.all)])
    }

    private func tabs() -> [String: [String: Any]] {
        guard let browser else { return [:] }
        var found: [String: [String: Any]] = [:]
        for row in PersonTabs.everyTab(PersonCall(noun: "", verb: "", arguments: [:], browser: browser, box: box)) {
            guard !walled || AgentWall.owns(row.tab, mine) else { continue }
            found[PersonCommands.short(row.tab.id)] = Self.tabRow(row, box: box)
        }
        return found
    }

    static func tabRow(_ row: PersonTab, box: BrowserToolbox) -> [String: Any] {
        var fields = box.describe(row.tab, row.browser).filter { ["id", "title", "url", "front"].contains($0.key) }
        fields["space"] = PersonTabs.spaceName(row)
        fields["visibility"] = row.onScreen ? "visible" : "parked"
        return fields
    }

    private func spaces() -> [String: [String: Any]] {
        guard let browser else { return [:] }
        var found: [String: [String: Any]] = [:]
        for space in browser.spaces {
            found[space.id.uuidString] = ["id": PersonCommands.short(space.id), "name": space.name, "current": space.id == browser.spaceID]
        }
        return found
    }

    private func downloads() -> [String: [String: Any]] {
        guard let browser else { return [:] }
        var found: [String: [String: Any]] = [:]
        for entry in browser.fetches.entries {
            found[Self.downloadKey(entry.id)] = ["id": PersonCommands.short(entry.id), "name": entry.name,
                                                  "detail": "\(entry.state)"]
        }
        let now = Date()
        for keep in browser.loot.kept {
            let key = Self.downloadKey(keep)
            found[key] = ["id": keep.downloadID.map(PersonCommands.short) ?? PersonStuff.stableID(keep.path),
                          "name": keep.name, "detail": browser.loot.downloadStatus(keep, now: now)]
        }
        return found
    }

    static func downloadKey(_ id: UUID) -> String { id.uuidString }

    static func downloadKey(_ keep: Keep) -> String { keep.stableDownloadKey }

    private func approvals() -> [String: [String: Any]] {
        var found: [String: [String: Any]] = [:]
        for question in AgentDesk.shared.pending {
            found[question.id.uuidString] = ["id": PersonCommands.short(question.id), "title": question.title, "detail": question.site ?? ""]
        }
        return found
    }

    private func look() -> [(String, [String: Any])] {
        sample &+= 1
        var events: [(String, [String: Any])] = []
        let now: [(String, [String: [String: Any]])] = [
            ("tabs", only.contains("tabs") ? tabs() : [:]), ("spaces", only.contains("spaces") ? spaces() : [:]),
            ("downloads", only.contains("downloads") ? downloads() : [:]),
            ("approvals", only.contains("approvals") ? approvals() : [:]),
        ]
        let names = ["tabs": "tab", "spaces": "space", "downloads": "download", "approvals": "approval"]
        for (kind, rows) in now {
            let word = names[kind] ?? kind
            let before = seen[kind] ?? [:]
            for key in rows.keys.sorted() {
                guard let row = rows[key] else { continue }
                guard let old = before[key] else {
                    events.append(("\(word).added", row))
                    continue
                }
                if !NSDictionary(dictionary: old).isEqual(to: row) { events.append(("\(word).changed", row)) }
            }
            for key in before.keys.sorted() where rows[key] == nil {
                if var row = before[key] {
                    if kind == "downloads" {
                        row["reason"] = browser?.loot.removalReason(for: key) ?? browser?.fetches.removalReason(for: key) ?? "unknown"
                    }
                    events.append(("\(word).gone", row))
                }
            }
            seen[kind] = rows
        }
        return events
    }
}
