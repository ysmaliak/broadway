import BroadwayCLI
import Foundation
import Observation

struct ToolOutcome {
    var text: String?
    var imagePNG: Data?
    var failed = false
    var data: [String: Any]?
    var plain: String?
    var code: String?
    var hint: String?
    var retrySafe: Bool?
    var imageType = "image/png"
    var pictures: [Data] = []

    static func text(_ text: String) -> ToolOutcome { ToolOutcome(text: text) }
    static func failure(_ text: String) -> ToolOutcome { ToolOutcome(text: text, failed: true) }

    static func failure(_ text: String, code: String, hint: String? = nil, retrySafe: Bool? = nil, data: [String: Any]? = nil) -> ToolOutcome {
        ToolOutcome(text: text, failed: true, data: data, code: code, hint: hint, retrySafe: retrySafe)
    }

    static func failure(_ text: String, code: ToolCode, hint: String? = nil, retrySafe: Bool? = nil, data: [String: Any]? = nil) -> ToolOutcome {
        failure(text, code: code.rawValue, hint: hint, retrySafe: retrySafe, data: data)
    }

    static func json(_ object: Any) -> ToolOutcome {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return failure("That could not be written out")
        }
        return ToolOutcome(text: String(decoding: data, as: UTF8.self))
    }
}

struct ToolSpec {
    let name: String
    let description: String
    var properties: [String: [String: Any]] = [:]
    var required: [String] = []

    var listed: [String: Any] {
        ["name": name, "description": description,
         "inputSchema": ["type": "object", "properties": properties.mapValues { $0.filter { $0.key != "unlisted" && $0.key != "brief" } }, "required": required] as [String: Any]]
    }
}

@MainActor
protocol AgentToolbox: AnyObject {
    var open: Bool { get }
    var tools: [ToolSpec] { get }
    func call(_ name: String, _ arguments: [String: Any], task: UUID?) async -> ToolOutcome
}

enum Aimed {
    case go([String: Any])
    case refuse(ToolOutcome)
}

@MainActor
final class MCPServer {
    static let versions = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]

    static let instructions = Help.mcpInstructions
    static let offInstructions = "Agents are off in Broadway. The person can turn them on in Settings › Agents."

    static let listedNames = ["navigate": "go", "text": "read", "screenshot": "shot", "locate": "find", "fill_form": "fill"]

    static let descriptions: [String: String] = [
        "open": "Open url or urls in new tabs of yours",
        "go": "Send your current tab, or tab, to an address. Answers with the loaded page.",
        "tab": "Show your current tab, or switch to id",
        "tabs": "Your tabs, or all tabs",
        "close": "Close your current tab, or tab, or others, or all",
        "snapshot": "The page's controls and headings with refs. in, role or find keep it short, since gives only what changed.",
        "read": "Visible page text, or lines with find",
        "shot": "A picture of the page or of one element. Secret fields and frames are blanked.",
        "find": "Refs by an element's words or role, with nearby text, without a whole snapshot",
        "click": "Click by ref (e12) or by the element's words. Set final when it sends, pays, deletes or uploads. A refusal means stop.",
        "type": "Type into a box by ref, words or label. A password box takes secret_env: an env variable's name.",
        "carry": "Copy one element's value, such as a token a page shows once, into a password box of yours, here or in to_tab, without the value reaching you. The person says yes first.",
        "fill": "Fill several fields in one call, keyed by ref or label",
        "choose": "Pick an option of a select by its value or its label. Answers with what changed.",
        "press": "Press a key. Paste, copy and cut are refused.",
        "scroll": "Scroll by points, sideways too, to the top or bottom, or to an element. Answers with what came into view.",
        "hover": "Hover over an element in your own tab. Answers with what changed, such as a menu that opened.",
        "drag": "Drag one element onto another. Answers with what changed.",
        "select": "Select text on the page, inside an element",
        "upload": "Give files on this Mac to a file field, without clicking the field first. Full paths only.",
        "download": "Save a file from a link or an address into Broadway's agent folder. Answers with its path.",
        "wait": "Wait for the page to settle, or for text to come or go, an address, a title or a download. Never sleep instead.",
        "dialog": "Answer the page dialog an action reported: accept, with text for a prompt, or dismiss",
        "batch": "Run steps you already know in one call, each checked as alone. It stops at the first failure and says what landed.",
        "handoff": "Hand your tab to the person for a captcha or a code, and wait until they give it back",
        "console": "Recent console messages of the page",
        "network": "Recent network requests of the page",
        "audit": "Accessibility problems on the page from a short rule set, each with its rule, a ref and its words. A first pass, not a full audit.",
        "timings": "How the page came up: first byte, ready, load, largest paint, layout shift, main thread stalls and the slowest requests",
        "styles": "One element's box, the computed styles that explain its look, and the ancestors that clip or hide it",
        "pdf": "The page as a PDF file. Secret fields are blanked.",
        "resize": "Set the page size of your own tab",
        "skills": "Notes Broadway keeps about sites, for this page's site or an address",
        "skill": "Read one site note by its name",
        "history": "Search the person's browsing history",
        "ask": AgentAskOutside.description,
    ]

    static let arguments: [String: String] = [
        "by": "Points, negative for up", "paths": "Full paths of files on this Mac", "fields": "Fields by ref or label, with their values",
        "question": "One question, 200 characters at most", "choices": "Two to nine choices, 40 characters at most each",    ]

    private let box: AgentToolbox
    private(set) var task: UUID?
    let reply: ([String: Any]) -> Void
    var join: (() -> UUID?)?
    var named: ((String?) -> Void)?
    var aim: ((_ tool: String, _ arguments: [String: Any]) async -> Aimed)?
    var landed: ((_ tool: String, _ arguments: [String: Any], _ outcome: ToolOutcome) -> Void)?
    typealias Person = (_ tool: PersonTools.Tool, _ arguments: [String: Any]) async -> ToolOutcome
    var person: Person?

    init(box: AgentToolbox, task: UUID? = nil, reply: @escaping ([String: Any]) -> Void) {
        self.box = box
        self.task = task
        self.reply = reply
    }

    static var version: String { AgentCatalog.version }

    static let short: Set<String> = [
        "open", "go", "tabs", "close", "snapshot", "read", "shot", "find", "click", "type", "fill", "press",
        "scroll", "wait", "dialog", "batch", "run", "handoff",
    ]
    static let moreTools = "more_tools"
    static let tilesAtOnce = 8
    static let secretKey = "com.broadway/secret"
    static let moreSpec: [String: Any] = [
        "name": moreTools, "description": "More tools, such as upload, download, drag, console, pdf, history, ask, sign in, spaces, folders, bookmarks, live folders, settings and memory. Say what you need.",
        "inputSchema": ["type": "object", "properties": ["query": ["type": "string"]]] as [String: Any],
        "annotations": ["readOnlyHint": true, "openWorldHint": false],
    ]
    static let readOnly: Set<String> = ["tab", "tabs", "snapshot", "read", "shot", "find", "wait", "console", "network", "pdf", "skills", "skill", "history", "audit", "timings", "styles"]
    static let gentle: Set<String> = ["open", "go", "scroll", "hover", "select", "resize", "handoff", "download", "ask"]
    static let closed: Set<String> = ["tab", "tabs", "skills", "skill", "history", "ask"]

    static func annotations(_ name: String) -> [String: Any] {
        var found: [String: Any] = [:]
        if readOnly.contains(name) { found["readOnlyHint"] = true } else if gentle.contains(name) { found["destructiveHint"] = false }
        if closed.contains(name) { found["openWorldHint"] = false }
        return found
    }

    private var added: Set<String> = []

    var batchHere: Bool { !box.tools.contains { $0.name == AgentBatch.spec.name } }
    var specs: [ToolSpec] { box.tools + (batchHere ? [AgentBatch.spec] : []) }

    var nounTools: [PersonTools.Tool] { person != nil ? PersonTools.tools : [] }

    func nounTool(_ name: String) -> PersonTools.Tool? {
        nounTools.first { $0.name == name }
    }

    func everything() -> [[String: Any]] {
        browserTools() + nounTools.map(\.listed)
    }

    private func browserTools() -> [[String: Any]] {
        let names = Set(box.tools.map(\.name))
        return specs.compactMap { spec -> [String: Any]? in
            let name = Self.listedNames[spec.name] ?? spec.name
            if name != spec.name, names.contains(name) { return nil }
            var properties: [String: [String: Any]] = [:]
            for (key, schema) in spec.properties where schema["unlisted"] as? Bool != true && schema["brief"] as? Bool != true {
                var schema = schema
                schema["description"] = Self.arguments[key]
                properties[key] = schema
            }
            var schema: [String: Any] = ["type": "object", "properties": properties]
            let required = spec.required.filter { $0 != "tab" }
            if !required.isEmpty { schema["required"] = required }
            var tool: [String: Any] = ["name": name, "description": Self.descriptions[name] ?? Self.firstSentence(spec.description), "inputSchema": schema]
            let notes = Self.annotations(name)
            if !notes.isEmpty { tool["annotations"] = notes }
            return tool
        }
    }

    func listed() -> [[String: Any]] {
        let all = everything()
        let shown = all.filter { tool in (tool["name"] as? String).map { Self.short.contains($0) || added.contains($0) } ?? false }
        return shown.count < all.count ? shown + [Self.moreSpec] : shown
    }

    static func fit(_ tool: [String: Any], words: [String]) -> Int {
        guard !words.isEmpty else { return 1 }
        let name = (tool["name"] as? String ?? "").lowercased()
        let pieces = name.split(separator: "_").map(String.init)
        let parts = Set(pieces)
        let said = (PersonTools.tool(name).map { $0.line.summary + " " + $0.line.about } ?? tool["description"] as? String ?? "").lowercased()
        var score = words.joined(separator: "_") == name ? 100 : 0
        for word in words {
            if pieces.count > 1, pieces.first == word { score += 5 } else if parts.contains(word) || name == word { score += 3 } else if name.contains(word) { score += 2 }
            if said.contains(word) { score += 1 }
        }
        return score
    }

    private func more(_ arguments: [String: Any]) -> ToolOutcome {
        let words = (arguments["query"] as? String ?? "").lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let hidden = everything().filter { tool in (tool["name"] as? String).map { !Self.short.contains($0) && !added.contains($0) } ?? false }
        let fits = hidden.enumerated().map { (at: $0.offset, tool: $0.element, score: Self.fit($0.element, words: words)) }
            .filter { $0.score > 0 }
            .sorted { ($0.score, -$0.at) > ($1.score, -$1.at) }
        let named = (fits.first?.score ?? 0) >= 3
        let taken = fits.filter { !named || $0.score >= 2 }.prefix(6).compactMap { $0.tool["name"] as? String }
        added.formUnion(taken)
        if !taken.isEmpty { reply(["jsonrpc": "2.0", "method": "notifications/tools/list_changed"]) }
        let left = hidden.compactMap { $0["name"] as? String }.filter { !taken.contains($0) }
        let nouns = Set(nounTools.map(\.name))
        let browserLeft = left.filter { !nouns.contains($0) }
        let nounsLeft = PersonTools.nouns.filter { noun in left.contains { nouns.contains($0) && $0.hasPrefix(noun + "_") } }
        var said = taken.isEmpty ? "No more tools fit those words" : "Added \(taken.joined(separator: ", ")). They are in your tool list now."
        if !browserLeft.isEmpty { said += "\nAlso there: \(browserLeft.joined(separator: ", "))" }
        if !nounsLeft.isEmpty { said += "\nTools for \(nounsLeft.joined(separator: ", ")), named noun_verb such as bookmarks_add. Give the noun and the verb." }
        if !PersonGive.mcpWords.isDisjoint(with: words) { said += "\n" + PersonGive.mcpLine }
        return ToolOutcome(text: said, data: ["added": taken, "more": left])
    }

    func refusal(_ tool: String, _ name: String, _ arguments: [String: Any]) -> ToolOutcome? {
        let properties: [String: Any]
        let required: [String]
        if let noun = nounTool(tool) {
            properties = noun.properties
            required = noun.required
        } else if let spec = specs.first(where: { $0.name == tool }) {
            properties = spec.properties
            required = spec.required
        } else {
            return nil
        }
        let accepted = Set(properties.keys)
        guard let stray = arguments.keys.sorted().first(where: { !accepted.contains($0) && $0 != "tab" && !$0.hasPrefix("_") }) else { return nil }
        let needed = Set(required).subtracting(["tab"])
        let keys = properties.keys.filter { $0 != "tab" }.sorted { (needed.contains($0) ? 0 : 1, $0) < (needed.contains($1) ? 0 : 1, $1) }
        let takes = keys.map { needed.contains($0) ? "\($0) (required)" : $0 } + (accepted.contains("tab") ? ["tab"] : [])
        let listed = takes.isEmpty ? "It takes no arguments" : "It takes \(takes.joined(separator: ", "))"
        return .failure("\(name) has no argument \"\(stray)\". \(listed)", code: .usage, hint: "Call \(name) with only those arguments")
    }

    func resolve(_ name: String) -> String? {
        let names = Set(box.tools.map(\.name))
        if names.contains(name) { return name }
        if name == AgentBatch.spec.name, batchHere { return name }
        return Self.listedNames.first { $0.value == name && names.contains($0.key) }?.key
    }

    private static func firstSentence(_ text: String) -> String {
        guard let end = text.range(of: ". ") else { return text.hasSuffix(".") && text.filter({ $0 == "." }).count == 1 ? String(text.dropLast()) : text }
        return String(text[..<end.lowerBound])
    }

    private var started: Set<Int> = [] { didSet { stir() } }
    private var queued: [Int] = [] { didSet { stir() } }
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var stopped = false

    func stop() {
        stopped = true
        for work in running.values { work.cancel() }
        queued = []
        stir()
    }

    private func stir() {
        guard !waiters.isEmpty else { return }
        let woken = waiters
        waiters = []
        for waiter in woken { waiter.resume() }
    }

    private func turn() async {
        await withCheckedContinuation { waiter in
            waiters.append(waiter)
            withObservationTracking { _ = AgentDesk.shared.pending } onChange: { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.stir() } }
            }
        }
    }

    private func inLine(_ mine: Int, _ key: String) -> Bool {
        guard !stopped, !Task.isCancelled, !cancelled.contains(key) else { return false }
        return queued.first != mine || !(started.isEmpty || AgentDesk.shared.waits(for: task))
    }
    private var ticket = 0
    private(set) var client: String?
    var environment = ProcessInfo.processInfo.environment

    static func patience(client: String?, progress: Bool, environment: [String: String]) -> Double {
        if let asked = environment["BROADWAY_WAIT_PERSON"].flatMap(Double.init) { return min(max(asked, 0), 900) }
        if progress, client?.lowercased().contains("claude") == true { return 600 }
        return 15
    }

    static func progress(_ question: AgentQuestion) -> String {
        "Waiting for the person in Broadway: \(AgentQuestion.clean(question.title))"
    }

    private func watch(_ token: Any, until done: @escaping () -> Bool) -> Task<Void, Never> {
        Task { @MainActor in
            var told: Date?
            var count = 0
            while !done(), !Task.isCancelled {
                if let question = AgentDesk.shared.pending.first(where: { $0.task == self.task }),
                   told.map({ Date().timeIntervalSince($0) >= 20 }) ?? true {
                    count += 1
                    told = Date()
                    self.reply(["jsonrpc": "2.0", "method": "notifications/progress",
                                "params": ["progressToken": token, "progress": count, "message": Self.progress(question)] as [String: Any]])
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
    private var running: [String: Task<Void, Never>] = [:]
    private var cancelled: Set<String> = []

    func handle(_ message: [String: Any]) {
        guard let method = message["method"] as? String else { return }
        if method == "notifications/cancelled" {
            guard let asked = (message["params"] as? [String: Any])?["requestId"] else { return }
            let key = "\(asked)"
            guard let work = running[key] else { return }
            cancelled.insert(key)
            work.cancel()
            stir()
            return
        }
        guard let id = message["id"] else { return }
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            client = (params["clientInfo"] as? [String: Any])?["name"] as? String
            named?(client)
            let asked = params["protocolVersion"] as? String ?? ""
            let version = MCPServer.versions.contains(asked) ? asked : MCPServer.versions[MCPServer.versions.count - 1]
            answer(id, ["protocolVersion": version, "capabilities": ["tools": ["listChanged": true]],
                        "serverInfo": ["name": "broadway-browser", "version": Self.version],
                        "instructions": box.open ? Self.instructions : Self.offInstructions])
        case "ping":
            answer(id, [:])
        case "tools/list":
            answer(id, ["tools": box.open ? listed() : []])
        case "tools/call":
            guard let name = params["name"] as? String else { return fail(id, -32602, "tools/call needs a name") }
            guard box.open else {
                AgentTally.shared.count(AgentTally.command([name], tools: box.tools), failed: ToolCode.agentsOff.rawValue)
                return answer(id, MCPServer.result(.failure("Agents are off in Broadway", code: .agentsOff), tool: name))
            }
            if task == nil, let made = join?() {
                task = made
                join = nil
                reply(["jsonrpc": "2.0", "method": "notifications/tools/list_changed"])
            }
            var arguments = params["arguments"] as? [String: Any] ?? [:]
            if name == Self.moreTools {
                let found = more(arguments)
                AgentTally.shared.count(name, outcome: found)
                return answer(id, MCPServer.result(found, tool: name))
            }
            if PersonGive.mcpNames.contains(name) {
                let refused = ToolOutcome.failure(PersonGive.mcpLine, code: "person_only", retrySafe: true)
                AgentTally.shared.count(PersonGive.name, outcome: refused)
                return answer(id, MCPServer.result(refused, tool: name))
            }
            let noun = nounTool(name)
            guard let tool = noun?.name ?? resolve(name) else {
                AgentTally.shared.count(AgentTally.other, failed: ToolCode.unknownTool.rawValue)
                return fail(id, -32602, "Broadway \(Self.version) has no tool named \(name). \(AgentCatalog.olderHint)")
            }
            let counted = noun.map { "\($0.noun) \($0.verb)" } ?? tool
            if let refused = refusal(tool, name, arguments) {
                AgentTally.shared.count(counted, outcome: refused)
                return answer(id, MCPServer.result(refused, tool: tool))
            }
            if tool == "batch" { arguments = steps(arguments) }
            if tool == "screenshot", ShotAsk.flag(arguments["tiles"]), arguments["count"] == nil { arguments["count"] = Self.tilesAtOnce }
            let aim = noun == nil && !(tool == AgentBatch.spec.name && batchHere) ? aim : nil
            let key = "\(id)"
            let token = (params["_meta"] as? [String: Any])?["progressToken"]
            if let task, AgentLinks.shared.patience(task) != 0 {
                AgentLinks.shared.setPatience(task, Self.patience(client: client, progress: token != nil, environment: environment))
            }
            ticket += 1
            let mine = ticket
            queued.append(mine)
            let work = Task { @MainActor in
                while self.inLine(mine, key) { await self.turn() }
                self.queued.removeAll { $0 == mine }
                guard !self.cancelled.contains(key), !Task.isCancelled else {
                    self.cancelled.remove(key)
                    self.running[key] = nil
                    return
                }
                self.started.insert(mine)
                let caller = self.task
                AgentLinks.shared.calling(caller)
                defer {
                    self.started.remove(mine)
                    self.running[key] = nil
                    AgentLinks.shared.called(caller)
                }
                let note = AgentActNote()
                let batching = tool == AgentBatch.spec.name && self.batchHere
                if let aim {
                    switch await aim(tool, arguments) {
                    case .refuse(let refused):
                        AgentTally.shared.count(counted, outcome: refused)
                        AgentActionLog.write(counted, outcome: refused, task: self.task, note: note)
                        return answer(id, MCPServer.result(refused, tool: tool))
                    case .go(let aimed): arguments = aimed
                    }
                }
                var finished = false
                let watching = token.map { self.watch($0) { finished } }
                let given = arguments
                let outcome: ToolOutcome = await AgentActNote.$current.withValue(note) {
                    if let noun, let person = self.person {
                        return ToolReply.asking(await person(noun, given), task: self.task)
                    }
                    if batching { return await self.batch(given) }
                    let secret = tool == "type" ? (params["_meta"] as? [String: Any])?[MCPServer.secretKey] as? String : nil
                    return ToolReply.asking(await AgentSecretHand.$secret.withValue(secret) { await self.box.call(tool, given, task: self.task) }, task: self.task)
                }
                finished = true
                watching?.cancel()
                self.landed?(tool, arguments, outcome)
                AgentTally.shared.count(counted, outcome: outcome)
                if !batching { AgentActionLog.write(counted, outcome: outcome, task: self.task, note: note) }
                if self.cancelled.contains(key) {
                    self.cancelled.remove(key)
                    return
                }
                self.answer(id, MCPServer.result(outcome, tool: tool, tab: arguments["tab"] as? String))
            }
            running[key] = work
        default:
            fail(id, -32601, "no method \(method)")
        }
    }

    func batch(_ arguments: [String: Any]) async -> ToolOutcome {
        switch AgentBatch.parse(arguments, tools: box.tools) {
        case .failure(let refused):
            return .failure(refused.message, code: refused.code, data: refused.step.map { ["step": $0] })
        case .success(let steps):
            let shared = arguments["tab"] as? String
            let reply = await AgentBatch.run(steps, keepGoing: arguments["keep_going"] as? Bool == true) { step in
                guard self.box.open else { return ToolFailure.error(.agentsOff, "Agents are off in Broadway") }
                var given = step.arguments
                if given["tab"] == nil, let shared, self.box.tools.first(where: { $0.name == step.tool })?.properties["tab"] != nil { given["tab"] = shared }
                let note = AgentActNote()
                if let aim = self.aim {
                    switch await aim(step.tool, given) {
                    case .refuse(let refused):
                        AgentTally.shared.count(step.tool, outcome: refused)
                        AgentActionLog.write(step.tool, outcome: refused, task: self.task, note: note)
                        return ToolReply.wire(refused, tool: step.tool, tab: nil)
                    case .go(let aimed): given = aimed
                    }
                }
                let aimed = given
                let outcome = await AgentActNote.$current.withValue(note) {
                    ToolReply.asking(await self.box.call(step.tool, aimed, task: self.task), task: self.task)
                }
                self.landed?(step.tool, given, outcome)
                AgentTally.shared.count(step.tool, outcome: outcome)
                AgentActionLog.write(step.tool, outcome: outcome, task: self.task, note: note)
                return ToolReply.wire(outcome, tool: step.tool, tab: given["tab"] as? String)
            }
            return Self.batched(reply)
        }
    }

    static func batched(_ reply: [String: Any]) -> ToolOutcome {
        let data = reply["data"] as? [String: Any] ?? [:]
        let steps = data["steps"] as? [[String: Any]] ?? []
        let lines = steps.map { step -> String in
            let said: String
            if let error = step["error"] as? [String: Any] {
                said = error["message"] as? String ?? "That didn't work"
            } else if step["ran"] as? Bool == false {
                said = "didn't run"
            } else {
                said = (step["data"] as? [String: Any])?["message"] as? String ?? "done"
            }
            return "\(step["n"] as? Int ?? 0) \(step["line"] as? String ?? ""): \(said)"
        }
        let head = "Ran \(data["ran"] as? Int ?? 0) of \(data["of"] as? Int ?? steps.count) steps"
        let body = ([head] + lines).joined(separator: "\n")
        guard reply["ok"] as? Bool != true else {
            return ToolOutcome(text: body, data: data, plain: data["website"] as? Bool == true ? body : nil)
        }
        let error = reply["error"] as? [String: Any] ?? [:]
        let landed = (data["landed"] as? [Int] ?? []).map(String.init)
        let message = (error["message"] as? String ?? "That didn't work") + "\n" + (landed.isEmpty ? "Nothing landed" : "Landed: \(landed.joined(separator: ", "))")
        let from = (error["hint"] as? String)?.split(separator: " ").last.map(String.init) ?? "1"
        return .failure(message, code: error["code"] as? String ?? "failed", hint: "Fix that, then send the steps from step \(from) again",
                        retrySafe: error["retry_safe"] as? Bool, data: data)
    }

    private func steps(_ arguments: [String: Any]) -> [String: Any] {
        guard let steps = arguments["steps"] as? [[String: Any]] else { return arguments }
        var arguments = arguments
        arguments["steps"] = steps.map { step in
            var step = step
            if let name = step["tool"] as? String, let tool = resolve(name) { step["tool"] = tool }
            return step
        }
        return arguments
    }

    private func answer(_ id: Any, _ result: [String: Any]) {
        reply(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func fail(_ id: Any, _ code: Int, _ message: String) {
        reply(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message] as [String: Any]])
    }

    static let dataKey = "com.broadway/data"
    static let errorKey = "com.broadway/error"

    static func result(_ outcome: ToolOutcome, tool: String = "", tab: String? = nil) -> [String: Any] {
        let wire = ToolReply.wire(outcome, tool: tool, tab: tab)
        var content: [[String: Any]] = []
        var data = wire["data"] as? [String: Any]
        var meta: [String: Any] = [:]
        if outcome.failed {
            let error = wire["error"] as? [String: Any] ?? [:]
            meta[errorKey] = error
            var said = error["message"] as? String ?? outcome.text ?? "That didn't work"
            if let hint = error["hint"] as? String { said += "\nhint: \(hint)" }
            content.append(["type": "text", "text": AgentChange.Look.overMCP(said)])
        } else {
            data?["image"] = nil
            if let said = text(outcome, tool: tool, data: data ?? [:]) { content.append(["type": "text", "text": AgentChange.Look.overMCP(said)]) }
        }
        if let data { meta[dataKey] = data }
        if let image = outcome.imagePNG {
            content.append(["type": "image", "data": image.base64EncodedString(), "mimeType": outcome.imageType])
        }
        for picture in outcome.pictures {
            content.append(["type": "image", "data": picture.base64EncodedString(), "mimeType": outcome.imageType])
        }
        var found: [String: Any] = ["content": content, "isError": outcome.failed]
        if !meta.isEmpty { found["_meta"] = meta }
        return found
    }

    private static func text(_ outcome: ToolOutcome, tool: String, data: [String: Any]) -> String? {
        let fenced = outcome.plain != nil
        if let change = AgentChange(object: data), data["settled"] != nil {
            let parts = change.parts()
            let own = ["Tab \(change.tab), settled \(change.settled.rawValue) in \(change.ms) ms"] + parts.filter { !$0.page }.map(\.text)
            let page = parts.filter(\.page).map(\.text)
            return (page.isEmpty ? own : own + [AgentSecrets.fenced(page.joined(separator: "\n"))]).joined(separator: "\n")
        }
        guard var body = outcome.plain ?? outcome.text else { return nil }
        guard fenced else { return body }
        var own: [String] = []
        if let tab = data["tab"] as? String { own.append("Tab \(tab)") }
        if body.hasPrefix(ToolReply.notice) { body.removeFirst(ToolReply.notice.count) }
        if body.hasPrefix(ToolReply.warning) {
            body.removeFirst(ToolReply.warning.count)
            own.append(String(ToolReply.warning.dropLast()))
        }
        return (own + [AgentSecrets.fenced(body)]).joined(separator: "\n")
    }
}
