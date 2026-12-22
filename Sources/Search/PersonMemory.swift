import Foundation

@MainActor
enum PersonMemory {
    static func who(_ call: PersonCall) -> AgentMemoryWho {
        let said = call.request["agent"] as? [String: Any] ?? [:]
        let remote = PersonGive.remote(call)
        func given(_ key: String) -> String? {
            guard let text = (said[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        let name = call.link?.name ?? given("name") ?? given("executable").map(AgentLinks.displayName(executable:)) ?? given("id")
        let folder = remote ? nil : AgentWish(said).folder ?? call.link?.folder
        return AgentMemoryWho(name: name, folder: folder, remote: remote)
    }

    static func refusal(_ refused: AgentMemoryRefusal) -> PersonRefusal {
        switch refused {
        case .empty:
            return PersonRefusal.usage("memory add needs text", hint: "For example: broadway memory add \"The staging site signs in with the Work space\"")
        case .tooLong(let count):
            return PersonRefusal("refused", "A note is \(AgentMemory.entryMost) characters at most, and this one is \(count). Nothing was kept.",
                                 hint: "Keep one fact to a note")
        case .full:
            return PersonRefusal("refused", "That memory file is full at 64 KB. Nothing was kept.",
                                 hint: "Ask the person to trim it in Settings › Agents › Memory")
        case .noAgent:
            return PersonRefusal("no_agent", "Broadway couldn't tell which agent this is, so it has no memory of its own",
                                 hint: "Set BROADWAY_AGENT_NAME, or use --shared")
        case .noFolder:
            return PersonRefusal("refused", "Broadway doesn't know your folder", hint: "Run broadway from your project's folder")
        case .remote:
            return PersonRefusal("refused", "A session from another machine keeps only its own memory",
                                 hint: "Leave out --shared and --folder")
        case .failed:
            return PersonRefusal("failed", "It couldn't be saved")
        case .unreadable(let path):
            return PersonRefusal("failed", "That memory file can't be read as text, so nothing was added",
                                 hint: "Ask the person to save \(path) again as UTF-8 text")
        }
    }

    static func chosen(_ call: PersonCall) -> [AgentMemoryScope] {
        AgentMemoryScope.allCases.filter { call.flag($0.rawValue) }
    }

    static func files(_ call: PersonCall, store: AgentMemoryStore = .shared) throws -> [AgentMemoryFile] {
        let who = who(call)
        let picked = chosen(call)
        guard !picked.isEmpty else { return store.visible(for: who) }
        do {
            return try picked.map { store.file($0, key: try store.key($0, for: who)) }
        } catch let refused as AgentMemoryRefusal {
            throw refusal(refused)
        }
    }

    static let empty = "No memory yet. To keep a note, run broadway memory add with its text."

    static let verbs: [PersonVerb] = [
        PersonVerb("memory", "show", .tool) { call in
            let found = try files(call)
            let text = found.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .joined(separator: "\n\n")
            return ["files": found.map(\.row), "text": text.isEmpty ? empty : text, "empty": text.isEmpty]
        },
        PersonVerb("memory", "add", .tool) { call in
            let picked = chosen(call).filter { $0 != .agent }
            guard picked.count < 2 else { throw PersonRefusal.usage("Pick one of --shared and --folder") }
            let scope = picked.first ?? .agent
            do {
                let kept = try AgentMemoryStore.shared.add(call.string("text") ?? "", to: scope, who: who(call))
                return ["scope": scope.rawValue, "name": kept.file.name, "entry": kept.entry, "path": kept.file.url.path,
                        "message": "Kept in \(scope == .shared ? "shared memory" : scope == .folder ? "the memory of \(kept.file.name)" : "your memory")"]
            } catch let refused as AgentMemoryRefusal {
                throw refusal(refused)
            }
        },
        PersonVerb("memory", "search", .tool) { call in
            let query = try call.need("query")
            let limit = min(200, max(1, Int(call.number("limit") ?? 20)))
            let store = AgentMemoryStore.shared
            let found = store.search(query, in: try files(call, store: store), limit: limit)
            var data: [String: Any] = ["hits": found.hits.map(\.row), "close": found.close]
            if found.hits.isEmpty {
                data["message"] = "Nothing in memory fits those words"
            } else if found.close {
                data["message"] = "No note has every word. These have some."
            }
            return data
        },
        PersonVerb("memory", "list", .tool) { call in
            ["files": AgentMemoryStore.shared.visible(for: who(call)).map(\.row)]
        },
    ]
}
