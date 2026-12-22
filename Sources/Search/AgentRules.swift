import BroadwayCLI
import Foundation
import Observation

struct AgentRule: Codable, Equatable {
    var name: String
    var mode: AgentMode?
    var allow: [String] = []
    var deny: [String] = []
}

extension AgentMode {
    var rank: Int { AgentMode.allCases.firstIndex(of: self) ?? 0 }

    func capped(by ceiling: AgentMode?) -> AgentMode {
        guard let ceiling, ceiling.rank < rank else { return self }
        return ceiling
    }
}

@MainActor
@Observable
final class AgentRules {
    static let shared = AgentRules(file: Store.file("agent-rules.json"))
    static let remoteTarget = "--remote"

    struct Book: Codable, Equatable {
        var agents: [String: AgentRule] = [:]
        var remote: AgentRule?
    }

    private(set) var book = Book()
    @ObservationIgnored private let file: URL

    init(file: URL) {
        self.file = file
        if let data = try? Data(contentsOf: file), let read = try? JSONDecoder().decode(Book.self, from: data) { book = read }
    }

    nonisolated static func usable(_ identity: String) -> Bool {
        let lowered = identity.lowercased()
        return !lowered.isEmpty && !lowered.hasPrefix("ssh:") && !lowered.hasPrefix("session:")
    }

    func rule(for identity: String) -> AgentRule? { book.agents[identity.lowercased()] }

    var remote: AgentRule? { book.remote }

    func set(_ rule: AgentRule?, for identity: String?) {
        if let identity { book.agents[identity.lowercased()] = rule } else { book.remote = rule }
        let snapshot = book
        Disk.write(file, mode: 0o600) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            return try? encoder.encode(snapshot)
        }
    }

    func reset() {
        book = Book()
        let snapshot = book
        Disk.write(file, mode: 0o600) { try? JSONEncoder().encode(snapshot) }
    }
}

struct AgentLimit: Equatable {
    var rule: AgentRule
    var remote: Bool

    var target: String { remote ? AgentRules.remoteTarget : rule.name }
    var owner: String { remote ? "sessions from another machine" : rule.name }
}

@MainActor
enum AgentLimits {
    static func identity(of link: AgentLink?) -> String? {
        guard let identity = link?.identity, AgentRules.usable(identity) else { return nil }
        return identity
    }

    static func limit(for link: AgentLink?, request: [String: Any]? = nil) -> AgentLimit? {
        let remote = link?.remote == true || request.map(PersonGive.remote) == true
        if let link, link.person, !remote { return nil }
        let said = request?["agent"] as? [String: Any] ?? [:]
        let declared = (said["id"] as? String).map { $0.lowercased() }.flatMap { AgentRules.usable($0) ? $0 : nil }
        let rules = AgentRules.shared
        if let declared, let rule = rules.rule(for: declared) { return AgentLimit(rule: rule, remote: false) }
        if let identity = identity(of: link), let rule = rules.rule(for: identity) { return AgentLimit(rule: rule, remote: false) }
        if remote, let rule = rules.remote { return AgentLimit(rule: rule, remote: true) }
        return nil
    }

    static func limit(task: UUID?) -> AgentLimit? {
        guard let task, let link = AgentLinks.shared.link(task) else { return nil }
        return limit(for: link)
    }

    static func mode(_ base: AgentMode, task: UUID?) -> AgentMode {
        base.capped(by: limit(task: task)?.rule.mode)
    }

    static func mode(_ base: AgentMode, call: PersonCall) -> AgentMode {
        base.capped(by: limit(for: call.link, request: call.request)?.rule.mode)
    }

    static func mode(_ base: AgentMode, link: AgentLink?, request: [String: Any]?) -> AgentMode {
        base.capped(by: limit(for: link, request: request)?.rule.mode)
    }

    static func covers(_ host: String, _ pattern: String) -> Bool {
        host == pattern || host.hasSuffix("." + pattern)
    }

    enum Reach: Equatable {
        case open
        case denied(String)
        case notAllowed
    }

    static func reach(_ host: String?, rule: AgentRule) -> Reach {
        guard let host = host?.lowercased(), !host.isEmpty else { return .open }
        let bare = host.hasSuffix(".") ? String(host.dropLast()) : host
        if let hit = rule.deny.first(where: { covers(bare, $0) }) { return .denied(hit) }
        if !rule.allow.isEmpty, !rule.allow.contains(where: { covers(bare, $0) }) { return .notAllowed }
        return .open
    }


    static func refusal(_ url: URL?, limit: AgentLimit?) -> ToolOutcome? {
        guard let limit, let host = url?.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
        switch reach(host, rule: limit.rule) {
        case .open:
            return nil
        case .denied(let hit):
            let why = hit == host ? host : "\(host), as part of \(hit)"
            return .failure("The person's rule for \(limit.owner) keeps agents off \(why)", code: .siteRefused, hint: ToolCode.siteRefused.hint, retrySafe: true)
        case .notAllowed:
            let hosts = limit.rule.allow.joined(separator: ", ")
            return .failure("The person's rule for \(limit.owner) lets it reach only \(hosts), not \(host)", code: .siteRefused, hint: ToolCode.siteRefused.hint, retrySafe: true)
        }
    }

    static func refusal(_ url: URL?, task: UUID?) -> ToolOutcome? {
        refusal(url, limit: limit(task: task))
    }

    static func destinations(_ name: String, _ arguments: [String: Any]) -> [URL] {
        guard ["open", "navigate", "download"].contains(name) else { return [] }
        let given = [arguments["url"]] + (arguments["urls"] as? [Any] ?? [])
        return given.compactMap { ($0 as? String).flatMap(Address.url(from:)) }
    }

    static func refusal(_ name: String, _ arguments: [String: Any], tab: Tab?, task: UUID?) -> ToolOutcome? {
        guard !["close", "ask", "handoff"].contains(name), let limit = limit(task: task) else { return nil }
        for url in destinations(name, arguments) {
            if let refused = refusal(url, limit: limit) { return refused }
        }
        guard name != "navigate", name != "open", let tab else { return nil }
        return refusal(tab.pageAddress, limit: limit)
    }

    static func refusal(_ call: PersonCall) -> PersonRefusal? {
        guard let limit = limit(for: call.link, request: call.request) else { return nil }
        var urls = [call.arguments["url"]].compactMap { ($0 as? String).flatMap(Address.url(from:)) }
        if let tab = call.tab?.tab, !(call.noun == "tabs" && ["close", "keep"].contains(call.verb)) { urls.append(contentsOf: [tab.pageAddress].compactMap { $0 }) }
        for url in urls {
            guard let refused = refusal(url, limit: limit) else { continue }
            return PersonRefusal(refused.code ?? ToolCode.siteRefused.rawValue, refused.text ?? "", hint: refused.hint)
        }
        return nil
    }

    private static var stopped: [Tab.ID: String] = [:]

    static func stops(_ url: URL, tab: Tab) -> Bool {
        guard tab.agent, let refused = refusal(url, task: tab.agentTask) else { return false }
        stopped[tab.id] = "Broadway stopped this tab going to \(url.host(percentEncoded: false) ?? "that site"). " + (refused.text ?? "")
        return true
    }

    static func takeStopped(_ tab: Tab.ID) -> String? {
        stopped.removeValue(forKey: tab)
    }

    static func status(_ call: PersonCall) -> [String: Any] {
        let base = call.browser.prefs.agentMode
        guard let limit = limit(for: call.link, request: call.request) else { return ["applies": "none", "mode": base.rawValue] }
        var found: [String: Any] = ["applies": limit.target, "mode": base.capped(by: limit.rule.mode).rawValue, "allow": limit.rule.allow, "deny": limit.rule.deny]
        if let ceiling = limit.rule.mode { found["ceiling"] = ceiling.rawValue }
        return found
    }
}

enum AgentApproval: String {
    case none, auto
    case siteRule = "site_rule"
    case earlierYes = "earlier_yes"
    case person, notification
    case refusedByRule = "refused_by_rule"
    case denied, waiting

    var refused: Bool { [.refusedByRule, .denied, .waiting].contains(self) }

    static func by(_ approver: AgentApprover?) -> AgentApproval {
        approver == .notification ? .notification : .person
    }
}

final class AgentActNote: @unchecked Sendable {
    @TaskLocal static var current: AgentActNote?

    private(set) var act: AgentAct?
    private(set) var approval: AgentApproval?
    var url: URL?

    static func note(_ act: AgentAct?, _ approval: AgentApproval) {
        current?.take(act, approval)
    }

    static func place(_ url: URL?) {
        guard let current, current.url == nil else { return }
        current.url = url
    }

    func take(_ act: AgentAct?, _ approval: AgentApproval) {
        if self.approval?.refused == true { return }
        guard approval.refused || self.act == nil || (act?.rank ?? -1) >= (self.act?.rank ?? -1) else { return }
        if let act { self.act = act }
        self.approval = approval
    }
}

@MainActor
enum AgentActionLog {
    private static let queue = DispatchQueue(label: "agent-actions", qos: .utility)

    static var file: URL { Store.file(ActionLog.name) }

    static func result(_ outcome: ToolOutcome) -> String {
        outcome.failed ? outcome.code ?? ToolFailure.code(outcome.text ?? "") : "ok"
    }

    static func result(_ reply: [String: Any]) -> String {
        reply["ok"] as? Bool == true ? "ok" : (reply["error"] as? [String: Any])?["code"] as? String ?? "failed"
    }

    static func line(_ action: String, result: String, task: UUID?, note: AgentActNote?, at time: Date = Date()) -> ActionLogLine {
        let link = task.flatMap { AgentLinks.shared.link($0) }
        return ActionLogLine(time: time, agent: link?.title ?? "unknown", identity: AgentLimits.identity(of: link),
                             session: link.map { PersonCommands.short($0.id) } ?? "", action: action, act: note?.act?.rawValue,
                             url: ActionLog.address(note?.url), result: result, approval: (note?.approval ?? .none).rawValue)
    }

    static func write(_ action: String, result: String, task: UUID?, note: AgentActNote?) {
        let entry = line(action, result: result, task: task, note: note)
        let file = file
        queue.async { ActionLog.append(entry, to: file) }
    }

    static func write(_ action: String, outcome: ToolOutcome, task: UUID?, note: AgentActNote?) {
        write(action, result: result(outcome), task: task, note: note)
    }

    static func settle() { queue.sync {} }

    static func lines() -> [ActionLogLine] {
        settle()
        return ActionLog.read(file)
    }

    static func forget() {
        let file = file
        queue.async { ActionLog.clear(file) }
    }
}

@MainActor
enum PersonAgentRules {
    static func fromPerson(_ call: PersonCall) -> Bool {
        if PersonGive.remote(call) { return false }
        if let link = call.link { return link.person }
        let said = call.request["agent"] as? [String: Any] ?? [:]
        guard said["id"] == nil, (said["session"] as? String ?? "").isEmpty, AgentSocket.process(said) != nil else { return false }
        return !AgentLinks.agentExecutable(said["executable"] as? String)
    }

    static func action(_ call: PersonCall) -> String { call.string("action")?.lowercased() ?? "list" }

    static func target(_ call: PersonCall) throws -> String? {
        let name = call.string("name")
        if call.flag("remote") {
            guard name == nil else { throw PersonRefusal.usage("Give a name or --remote, not both") }
            return nil
        }
        guard let name else { throw PersonRefusal.usage("agents rules \(action(call)) needs the agent's name, or --remote") }
        guard AgentRules.usable(name), name.count <= 64, !name.hasPrefix("-") else {
            throw PersonRefusal.usage("\(name) isn't an agent's name", hint: "Use the name the agent gives in BROADWAY_AGENT, or the id its MCP connection declares")
        }
        return name
    }

    static func host(_ given: String) -> String? {
        var text = given.trimmingCharacters(in: .whitespaces).lowercased()
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        if let slash = text.firstIndex(where: { "/?#".contains($0) }) { text = String(text[..<slash]) }
        if let at = text.lastIndex(of: "@") { text = String(text[text.index(after: at)...]) }
        if text.hasPrefix("["), let end = text.firstIndex(of: "]") {
            text = String(text[text.index(after: text.startIndex)..<end])
        } else if text.filter({ $0 == ":" }).count == 1, let colon = text.firstIndex(of: ":") {
            text = String(text[..<colon])
        }
        while text.hasPrefix("*.") || text.hasPrefix(".") { text = String(text.drop { $0 == "*" || $0 == "." }) }
        if text.hasSuffix(".") { text = String(text.dropLast()) }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-.:_")
        guard !text.isEmpty, text.unicodeScalars.allSatisfy({ allowed.contains($0) || $0.value > 127 }) else { return nil }
        return text
    }

    static func hosts(_ call: PersonCall, _ key: String) throws -> [String] {
        let given = (call.arguments[key] as? String).map { [$0] } ?? call.strings(key)
        var found: [String] = []
        for piece in given.flatMap({ $0.split(whereSeparator: { $0 == "," || $0 == " " }) }) {
            guard let host = host(String(piece)) else { throw PersonRefusal.usage("\(piece) isn't a host", hint: "Give hosts like example.com, split by commas") }
            if !found.contains(host) { found.append(host) }
        }
        return found
    }

    static func rule(_ call: PersonCall, name: String?) throws -> AgentRule {
        let mode = try call.string("mode").map { said -> AgentMode in
            guard let mode = AgentMode(rawValue: said.lowercased()) else { throw PersonRefusal.usage("--mode is ask, auto or bypass") }
            return mode
        }
        let allow = try hosts(call, "allow")
        let deny = try hosts(call, "deny")
        guard mode != nil || !allow.isEmpty || !deny.isEmpty else {
            throw PersonRefusal.usage("Give --mode, --allow or --deny", hint: "broadway agents rules clear NAME removes a rule")
        }
        return AgentRule(name: name ?? AgentRules.remoteTarget, mode: mode, allow: allow, deny: deny)
    }

    static func row(_ rule: AgentRule, remote: Bool) -> [String: Any] {
        ["agent": remote ? AgentRules.remoteTarget : rule.name, "mode": rule.mode?.rawValue ?? "", "allow": rule.allow.joined(separator: ","),
         "deny": rule.deny.joined(separator: ",")]
    }

    static func listing() -> [String: Any] {
        let book = AgentRules.shared.book
        let rows = book.agents.values.sorted { $0.name.lowercased() < $1.name.lowercased() }.map { row($0, remote: false) }
        return ["rules": rows + (book.remote.map { [row($0, remote: true)] } ?? [])]
    }

    static func check(_ call: PersonCall) throws {
        let action = action(call)
        guard action != "list" else { return }
        guard ["set", "clear"].contains(action) else { throw PersonRefusal.usage("agents rules takes list, set or clear, not \(action)") }
        if PersonGive.remote(call) {
            throw PersonRefusal("person_only", "Only the person changes the rules for agents, and never from another machine",
                                hint: "The person can run broadway agents rules on the Mac that runs Broadway")
        }
        let name = try target(call)
        if action == "set" { _ = try rule(call, name: name) }
    }

    static func run(_ call: PersonCall) throws -> [String: Any] {
        let action = action(call)
        guard action != "list" else { return listing() }
        let name = try target(call)
        let owner = name ?? "sessions from another machine"
        if action == "clear" {
            let had = name.map { AgentRules.shared.rule(for: $0) } ?? AgentRules.shared.remote
            guard had != nil else { throw PersonRefusal("not_found", "No rule for \(owner)", hint: "broadway agents rules lists them") }
            AgentRules.shared.set(nil, for: name)
            return listing().merging(["message": "Cleared the rule for \(owner)"]) { _, new in new }
        }
        let made = try rule(call, name: name)
        AgentRules.shared.set(made, for: name)
        return listing().merging(["message": "Set the rule for \(owner)"]) { _, new in new }
    }

    static func log(_ call: PersonCall) throws -> [String: Any] {
        let since = try call.string("since").map { text -> Date in
            guard let found = ActionLog.since(text) else { throw PersonRefusal.usage("--since takes 30m, 2h, 1d or a date like 2026-12-01T09:00:00Z") }
            return found
        }
        let limit = call.number("limit").map(Int.init) ?? ActionLog.shown
        guard limit > 0 else { throw PersonRefusal.usage("--limit is a number above 0") }
        let session = fromPerson(call) ? nil : call.link.map { PersonCommands.short($0.id) } ?? "-"
        let picked = ActionLog.pick(AgentActionLog.lines(), agent: call.string("agent"), session: session, since: since, limit: limit)
        return ["actions": picked.map(\.object)]
    }

    static let verbs: [PersonVerb] = [
        PersonVerb("agents", "rules", .person(.mac), softer: { call in
            action(call) == "list" || fromPerson(call) ? .tool : nil
        }, first: { try check($0) }) { try run($0) },
        PersonVerb("agents", "log", .tool) { try log($0) },
    ]
}
