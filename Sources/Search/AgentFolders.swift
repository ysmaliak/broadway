import Foundation

struct AgentFolder: Equatable {
    let id: UUID
    var name: String
    let task: UUID
}

@MainActor
final class AgentFolders {
    static let shared = AgentFolders()

    struct Given: Equatable {
        var id: UUID
        var folder: String
        var space: String
        var tabs: [String]
        var renamed: Bool

        @MainActor var object: [String: Any] {
            ["id": PersonCommands.short(id), "folder": folder, "space": space, "tabs": tabs, "renamed": renamed]
        }
    }

    private(set) var folders: [AgentFolder] = []
    var gave: Set<UUID> = []

    func mine(_ task: UUID) -> [AgentFolder] { folders.filter { $0.task == task } }

    func named(_ named: String, task: UUID) -> AgentFolder? {
        let lower = named.lowercased()
        let own = mine(task)
        if let exact = own.first(where: { $0.name.lowercased() == lower }) { return exact }
        let found = own.filter { $0.id.uuidString.lowercased().hasPrefix(lower) }
        return found.count == 1 ? found.first : nil
    }

    func make(_ name: String, task: UUID) -> (folder: AgentFolder, made: Bool) {
        if let same = mine(task).first(where: { $0.name.lowercased() == name.lowercased() }) { return (same, false) }
        let folder = AgentFolder(id: UUID(), name: name, task: task)
        folders.append(folder)
        return (folder, true)
    }

    func tabs(in folder: AgentFolder) -> [(tab: Tab, browser: Browser)] {
        AgentBoard.allTabs(of: folder.task).filter { $0.tab.agentFolder == folder.id }
    }

    func forget(_ id: UUID) { folders.removeAll { $0.id == id } }

    func forget(task: UUID) { folders.removeAll { $0.task == task } }

    func move(from old: UUID, to task: UUID) {
        folders = folders.map { $0.task == old ? AgentFolder(id: $0.id, name: $0.name, task: task) : $0 }
    }

    func prune() {
        gave = gave.filter { AgentLinks.shared.link($0)?.live == true }
        folders.removeAll { folder in AgentLinks.shared.link(folder.task)?.live != true && tabs(in: folder).isEmpty }
    }

    static func unique(_ name: String, among taken: [String]) -> String {
        let used = Set(taken.map { $0.lowercased() })
        guard used.contains(name.lowercased()) else { return name }
        var number = 2
        while used.contains("\(name) \(number)".lowercased()) { number += 1 }
        return "\(name) \(number)"
    }

    static func keep(_ found: [(tab: Tab, browser: Browser)]) -> [Given] {
        var given: [Given] = []
        for folder in shared.folders {
            let members = found.filter { $0.tab.agent && $0.tab.agentFolder == folder.id }
            if !members.isEmpty { given += hand(members, named: folder.name) }
        }
        for item in found where item.tab.agent { item.browser.keepAgentTab(item.tab) }
        return given
    }

    static func hand(_ found: [(tab: Tab, browser: Browser)], named name: String) -> [Given] {
        var places: [(browser: Browser, space: UUID, tabs: [Tab])] = []
        for item in found {
            let space = item.browser.spaceOf(item.tab) ?? item.browser.spaceID
            if let at = places.firstIndex(where: { $0.browser === item.browser && $0.space == space }) {
                places[at].tabs.append(item.tab)
            } else {
                places.append((item.browser, space, [item.tab]))
            }
        }
        return places.compactMap { place in
            let browser = place.browser
            let onScreen = place.tabs.filter { tab in browser.tabs.contains { $0 === tab } }
            let space = browser.spaces.first { $0.id == place.space }?.name ?? ""
            for tab in place.tabs { browser.keepAgentTab(tab) }
            if !onScreen.isEmpty {
                let unique = unique(name, among: browser.tabGroups.map(\.name))
                guard let id = browser.newFolder(with: onScreen, named: unique, editing: false) else { return nil }
                return Given(id: id, folder: unique, space: space, tabs: onScreen.map { AgentWorkTabs.short($0.id) }, renamed: unique != name)
            }
            guard var row = browser.parked[place.space] else { return nil }
            let parked = place.tabs.filter { tab in row.tabs.contains { $0 === tab } && tab.pin == nil && !tab.shy }
            guard !parked.isEmpty else { return nil }
            var groups = row.groups ?? browser.readRow(place.space).groups ?? []
            let unique = unique(name, among: groups.map(\.name))
            var made = TabGroup(id: UUID(), name: unique, collapsed: false, parent: nil, held: false)
            made.pinned = false
            made.leads = true
            groups.insert(made, at: FolderTree.newPlace(of: made, in: groups))
            row.groups = groups
            for tab in parked { tab.groupID = made.id }
            browser.parked[place.space] = row
            browser.writeSession(now: true, space: place.space, row: row)
            browser.revision &+= 1
            return Given(id: made.id, folder: unique, space: space, tabs: parked.map { AgentWorkTabs.short($0.id) }, renamed: unique != name)
        }
    }

    static func line(_ given: [Given]) -> String? {
        guard !given.isEmpty else { return nil }
        return given.map { one in
            let count = one.tabs.count == 1 ? "1 tab" : "\(one.tabs.count) tabs"
            let place = one.space.isEmpty ? "" : " in \(one.space)"
            return "The folder \(one.folder) and its \(count) are the person's now\(place)"
        }.joined(separator: "\n")
    }
}

@MainActor
final class AgentKeepHold {
    static let shared = AgentKeepHold()
    static var limit: TimeInterval = 24 * 60 * 60
    static let why = "it waits for the person's answer about keeping it"

    private(set) var holds: [UUID: Date] = [:]
    private var questions: [UUID: UUID] = [:]

    func holding(_ link: UUID?) -> Bool {
        guard let link else { return false }
        return holds[link] != nil
    }

    func question(of link: UUID) -> UUID? { questions[link] }

    func hold(_ link: UUID, at now: Date = Date()) {
        holds[link] = now.addingTimeInterval(Self.limit)
    }

    func ask(_ link: UUID, title: String, quote: String, label: String) {
        var question = AgentQuestion(kind: .approval(.tab), title: title)
        question.task = link
        question.quote = quote
        question.quoteLabel = label
        question.offersAlways = false
        questions[link] = question.id
        Task { @MainActor in
            let answer = await AgentDesk.shared.ask(question)
            settle(link, answer, by: AgentDesk.shared.approver(of: question.id))
        }
    }

    func settle(_ link: UUID, _ answer: AgentAnswer, by approver: AgentApprover?) {
        guard holds.removeValue(forKey: link) != nil else { return }
        questions[link] = nil
        let note = AgentActNote()
        let ended = AgentLinks.shared.link(link)
        let found = AgentBoard.allTabs(of: link)
        guard !found.isEmpty else {
            AgentFolders.shared.forget(task: link)
            return
        }
        switch answer {
        case .yes, .always:
            note.take(.tab, .by(approver))
            _ = AgentFolders.keep(found)
            for item in found { AgentLinks.shared.noteGone(AgentWorkTabs.short(item.tab.id), from: ended, handed: true) }
            AgentActionLog.write("tabs keep", result: "ok", task: link, note: note)
        case .dropped:
            note.take(.tab, .waiting)
            AgentActionLog.write("tabs keep", result: "no_answer", task: link, note: note)
        case .no, .never, .picked:
            note.take(.tab, .denied)
            AgentActionLog.write("tabs keep", result: "said_no", task: link, note: note)
        }
        AgentFolders.shared.forget(task: link)
        AgentEndTabs.begin(link)
    }

    func release(_ link: UUID) {
        holds[link] = nil
        questions[link] = nil
    }

    func drop(_ link: UUID) {
        guard holds.removeValue(forKey: link) != nil else { return }
        if let question = questions.removeValue(forKey: link) { AgentDesk.shared.take(question, .dropped) }
    }

    func expire(at now: Date = Date()) {
        for (link, _) in holds where AgentBoard.allTabs(of: link).isEmpty { drop(link) }
        for (link, until) in holds where until <= now {
            if let question = questions[link] {
                AgentDesk.shared.take(question, .dropped)
            } else {
                settle(link, .dropped, by: nil)
            }
        }
    }

    func forgetAll() {
        holds = [:]
        questions = [:]
    }
}
