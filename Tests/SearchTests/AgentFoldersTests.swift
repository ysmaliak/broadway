import AppKit
import WebKit
import Testing
@testable import Search

@Suite(.sharedWorld, .serialized, .timeLimit(.minutes(5)))
@MainActor
final class AgentFoldersTests {
    private var browser: Browser!
    private var socket: AgentSocket!
    private var server: LocalPageServer!
    private var person: Tab!
    private var made: [UUID] = []
    private var added: [UUID] = []

    init() throws {
        keepSetting(Shared.prefs, \.agentMode, "agents.mode")
        keepSetting(Shared.prefs, \.usesSpaces, "spaces")
        keepSetting(Shared.prefs, \.agentsOn, "agents.on")
        addTeardownBlock { self.tearDown() }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        browser = Browser(record: WindowRecord())
        person = Tab(configuration: Web.configuration(space: browser.spaceID))
        person.restore(url: URL(string: "https://example.com/mine")!, title: "Mine")
        browser.showRow([person], active: person.id)
        socket = AgentSocket()
        socket.box.browser = browser
        browser.prefs.agentMode = .auto
        browser.prefs.usesSpaces = true
        browser.prefs.agentsOn = true
        AgentSites.shared.reset()
        server = try LocalPageServer([
            "/one": .init(type: "text/html", body: "<!doctype html><title>One</title><h1>One</h1>"),
            "/two": .init(type: "text/html", body: "<!doctype html><title>Two</title><h1>Two</h1>"),
            "/three": .init(type: "text/html", body: "<!doctype html><title>Three</title><h1>Three</h1>"),
        ])
    }

    private func tearDown() {
        for question in AgentDesk.shared.pending { AgentDesk.shared.take(question.id, .dropped) }
        AgentKeepHold.shared.forgetAll()
        for id in made {
            AgentFolders.shared.forget(task: id)
            AgentFolders.shared.gave.remove(id)
            TaskLedger.shared.close(id)
            AgentLinks.shared.forget(id)
        }
        AgentWorkTabs.forget()
        AgentSites.shared.reset()
        if !added.isEmpty {
            browser.spaces.removeAll { added.contains($0.id) }
            Spaces.write(browser.spaces)
        }
        server?.stop()
        browser?.closeAll()
        browser = nil
    }

    private func session(_ name: String = "TestBot") -> UUID {
        let link = AgentLinks.shared.join(.named("session:\(UUID().uuidString)"), name: name)
        TaskLedger.shared.open(link.id, title: name)
        made.append(link.id)
        return link.id
    }

    private func address(_ path: String) -> String { "http://127.0.0.1:\(server.port)\(path)" }

    private func open(_ path: String, _ link: UUID, space: String? = nil) async -> String {
        var arguments: [String: Any] = ["url": address(path)]
        if let space { arguments["space"] = space }
        let said = await socket.session("open", arguments, task: link, browser: browser, preferred: nil).outcome
        return ToolReply.data(said)["id"] as? String ?? ""
    }

    private func perform(_ noun: String, _ verb: String, _ arguments: [String: Any], _ link: UUID) async -> [String: Any] {
        await PersonCommands.perform(["noun": noun, "verb": verb, "arguments": arguments], browser: browser, socket: socket,
                                     channel: PersonChannel { _ in }) { AgentLinks.shared.link(link) }
    }

    private func walled(_ noun: String, _ verb: String, _ arguments: [String: Any], _ link: UUID) async -> [String: Any] {
        await PersonCommands.perform(["noun": noun, "verb": verb, "arguments": arguments, "agent": ["id": "TestBot"]], browser: browser, socket: socket,
                                     channel: PersonChannel { _ in }) { AgentLinks.shared.link(link) }
    }

    private func data(_ reply: [String: Any]) -> [String: Any] { reply["data"] as? [String: Any] ?? [:] }

    private func code(_ reply: [String: Any]) -> String? { (reply["error"] as? [String: Any])?["code"] as? String }

    private func tab(_ id: String) -> Tab? { socket.box.find(["tab": id])?.tab }

    private func question() async -> AgentQuestion? {
        for _ in 0..<400 {
            if let front = AgentDesk.shared.front { return front }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }

    private func until(_ done: () -> Bool) async {
        for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func ending(_ link: UUID, keep: Bool) throws -> (PersonVerb, PersonCall) {
        let verb = try #require(PersonCommands.find("agents", "done"))
        var call = PersonCall(noun: "agents", verb: "done", arguments: keep ? ["keep": true] : [:], browser: browser, box: socket.box)
        call.link = AgentLinks.shared.link(link)
        call.request = ["person": "none"]
        return (verb, call)
    }

    @Test func anAgentMakesAFolderOfItsOwnTabs() async throws {
        // Given
        let link = session()
        let first = await open("/one", link)
        let second = await open("/two", link)

        // When
        let reply = await perform("folders", "new", ["name": "Creators", "tabs": "\(first), \(second)"], link)

        // Then
        #expect(reply["ok"] as? Bool == true)
        #expect(data(reply)["folder"] as? String == "Creators")
        #expect(data(reply)["tabs"] as? Int == 2)
        #expect(tab(first)?.agent == true)
        #expect(tab(first)?.agentFolder != nil)
        #expect(tab(first)?.agentFolder == tab(second)?.agentFolder)
        #expect(browser.tabGroups.isEmpty)
    }

    @Test func theSameNameAgainAddsToTheAgentsFolder() async throws {
        // Given
        let link = session()
        let first = await open("/one", link)
        let second = await open("/two", link)
        _ = await perform("folders", "new", ["name": "Creators", "tabs": first], link)

        // When
        let reply = await perform("folders", "new", ["name": "creators", "tabs": second], link)
        let listed = data(await perform("folders", "list", [:], link))["folders"] as? [[String: Any]] ?? []

        // Then
        #expect(data(reply)["tabs"] as? Int == 2)
        #expect(AgentFolders.shared.mine(link).count == 1)
        #expect(listed.filter { $0["yours"] as? Bool == true }.map { $0["tabs"] as? Int } == [2])
    }

    @Test func givingTheFolderMakesItAndItsTabsThePersons() async throws {
        // Given
        let link = session()
        let first = await open("/one", link)
        let second = await open("/two", link)
        let loose = await open("/three", link)
        _ = await perform("folders", "new", ["name": "Creators", "tabs": "\(first),\(second)"], link)

        // When
        let reply = await perform("folders", "give", ["folder": "Creators"], link)
        let done = try ending(link, keep: false)
        let ended = try await done.0.run(done.1)

        // Then
        let folder = try #require(browser.tabGroups.first { $0.name == "Creators" })
        #expect(reply["ok"] as? Bool == true)
        #expect(data(reply)["tabs"] as? [String] == [first, second])
        #expect(data(reply)["renamed"] as? Bool == false)
        #expect(tab(first)?.agent == false)
        #expect(tab(first)?.bench == false)
        #expect(tab(first)?.groupID == folder.id)
        #expect(tab(second)?.groupID == folder.id)
        #expect(AgentFolders.shared.mine(link).isEmpty)
        #expect(ended["closed"] as? [String] == [loose])
        #expect((ended["message"] as? String)?.hasPrefix("Ended. You had no tabs open.") == false)
        #expect(tab(first) != nil)
        #expect(browser.tabsInSession.contains(try #require(tab(first)).id))
    }

    @Test func aNameThePersonUsesGetsANumberAndTheirFolderStaysTheirs() async throws {
        // Given
        let theirs = try #require(browser.newFolder(with: [person], named: "Creators", editing: false))
        let link = session()
        let first = await open("/one", link)
        _ = await perform("folders", "new", ["name": "Creators", "tabs": first], link)

        // When
        let reply = await perform("folders", "give", ["folder": "Creators"], link)

        // Then
        #expect(data(reply)["folder"] as? String == "Creators 2")
        #expect(data(reply)["renamed"] as? Bool == true)
        #expect(browser.tabGroups.first { $0.id == theirs }?.name == "Creators")
        #expect(browser.tabs.filter { $0.groupID == theirs }.map(\.id) == [person.id])
        #expect(tab(first)?.groupID != theirs)
        #expect(browser.tabGroups.first { $0.id == tab(first)?.groupID }?.name == "Creators 2")
    }

    @Test func anAgentsTabNeverGoesInThePersonsFolder() async throws {
        // Given
        _ = try #require(browser.newFolder(with: [person], named: "Reading", editing: false))
        let link = session()
        let first = await open("/one", link)

        // When
        let reply = await perform("folders", "add", ["folder": "Reading", "tab": [first]], link)
        let given = await perform("folders", "give", ["folder": "Reading"], link)

        // Then
        #expect(code(reply) == "refused")
        #expect(code(given) == "not_found")
        #expect(tab(first)?.agentFolder == nil)
        #expect(tab(first)?.groupID == nil)
        #expect(tab(first)?.agent == true)
    }

    @Test func itsOwnTabsAndThePersonsCannotShareAFolder() async throws {
        // Given
        let link = session()
        let first = await open("/one", link)

        // When
        let reply = await perform("folders", "new", ["name": "Mixed", "tabs": "\(first),\(AgentWorkTabs.short(person.id))"], link)

        // Then
        #expect(code(reply) == "refused")
        #expect(AgentFolders.shared.mine(link).isEmpty)
        #expect(person.groupID == nil)
    }

    @Test func aBotSeesOnlyItsOwnTabsAndStillGivesItsFolder() async throws {
        // Given
        let link = session("TestBot")
        let first = await open("/one", link)
        let theirs = AgentWorkTabs.short(person.id)

        // When
        let mixed = await walled("folders", "new", ["name": "Creators", "tabs": "\(first),\(theirs)"], link)
        let made = await walled("folders", "new", ["name": "Creators", "tabs": first], link)
        let given = await walled("folders", "give", ["folder": "Creators"], link)
        let everything = await walled("tabs", "list", ["all": true], link)

        // Then
        #expect(code(mixed) == "not_yours")
        #expect(made["ok"] as? Bool == true)
        #expect(given["ok"] as? Bool == true)
        #expect(code(everything) == "refused")
        #expect(person.groupID == nil)
        #expect(tab(first)?.agent == false)
        #expect(browser.tabGroups.first { $0.id == tab(first)?.groupID }?.name == "Creators")
    }

    @Test func aFolderInAnotherSpaceIsGivenThere() async throws {
        // Given
        let home = browser.spaceID
        browser.addSpace(named: "Elsewhere")
        let elsewhere = browser.spaceID
        added.append(elsewhere)
        browser.switchSpace(to: home)
        let link = session()
        let first = await open("/one", link, space: "Elsewhere")
        let second = await open("/two", link, space: "Elsewhere")
        _ = await perform("folders", "new", ["name": "Creators", "tabs": "\(first),\(second)"], link)

        // When
        let reply = await perform("folders", "give", ["folder": "Creators"], link)

        // Then
        let row = try #require(browser.parked[elsewhere])
        let folder = try #require(row.groups?.first { $0.name == "Creators" })
        #expect(data(reply)["space"] as? String == "Elsewhere")
        #expect(browser.spaceID == home)
        #expect(browser.tabGroups.isEmpty)
        #expect(row.tabs.filter { $0.groupID == folder.id }.map { AgentWorkTabs.short($0.id) } == [first, second])
        #expect(row.tabs.filter { $0.groupID == folder.id }.allSatisfy { !$0.agent && !$0.bench })
    }

    @Test func givingInAskModeAsksThePersonFirst() async throws {
        // Given
        let link = session()
        let first = await open("/one", link)
        _ = await perform("folders", "new", ["name": "Creators", "tabs": first], link)
        browser.prefs.agentMode = .ask

        // When
        let giving = Task { await perform("folders", "give", ["folder": "Creators"], link) }
        let asked = await question()
        AgentDesk.shared.take(try #require(asked).id, .yes)
        let reply = await giving.value

        // Then
        #expect(asked?.title == "Keep an agent's folder as yours?")
        #expect(reply["ok"] as? Bool == true)
        #expect(tab(first)?.agent == false)
    }

    @Test func anUnansweredKeepHoldsTheTabsAndALaterYesKeepsThemInTheirFolder() async throws {
        // Given
        let link = session()
        let first = await open("/one", link)
        let second = await open("/two", link)
        _ = await perform("folders", "new", ["name": "Creators", "tabs": "\(first),\(second)"], link)
        let done = try ending(link, keep: true)

        // When
        let said = try await done.0.run(done.1)
        let asked = await question()
        let held = AgentBoard.allTabs(of: link).count
        AgentDesk.shared.take(try #require(asked).id, .yes)
        await until { AgentBoard.allTabs(of: link).isEmpty }

        // Then
        #expect(said["keep"] as? String == "waiting")
        #expect(said["waiting"] as? [String] == [first, second])
        #expect((said["closed"] as? [String])?.isEmpty == true)
        #expect(held == 2)
        #expect(asked?.task == link)
        #expect(tab(first)?.agent == false)
        #expect(browser.tabGroups.first { $0.id == tab(first)?.groupID }?.name == "Creators")
        #expect(tab(second)?.groupID == tab(first)?.groupID)
    }

    @Test func aLaterNoClosesTheHeldTabs() async throws {
        // Given
        let link = session()
        let first = await open("/one", link)
        let done = try ending(link, keep: true)
        _ = try await done.0.run(done.1)
        let asked = await question()

        // When
        AgentDesk.shared.take(try #require(asked).id, .no)
        await until { AgentBoard.allTabs(of: link).isEmpty }

        // Then
        #expect(tab(first) == nil)
        #expect(AgentKeepHold.shared.holding(link) == false)
    }

    @Test func aHoldRunsOutAfterADay() async throws {
        // Given
        let link = session()
        let first = await open("/one", link)
        let done = try ending(link, keep: true)
        _ = try await done.0.run(done.1)
        _ = await question()

        // When
        AgentKeepHold.shared.expire(at: Date().addingTimeInterval(AgentKeepHold.limit + 1))
        await until { AgentBoard.allTabs(of: link).isEmpty }

        // Then
        #expect(tab(first) == nil)
        #expect(AgentDesk.shared.pending.isEmpty)
    }

    @Test func heldTabsThePersonClosesEndTheHoldAndItsQuestion() async throws {
        // Given
        let link = session()
        _ = await open("/one", link)
        let done = try ending(link, keep: true)
        _ = try await done.0.run(done.1)
        _ = await question()

        // When
        for found in AgentBoard.allTabs(of: link) { found.browser.closeAgentTab(found.tab) }
        AgentKeepHold.shared.expire()

        // Then
        #expect(AgentKeepHold.shared.holding(link) == false)
        #expect(!AgentDesk.shared.pending.contains { $0.task == link })
    }

    @Test func anAgentThatComesBackTakesItsHeldTabsAndItsFolder() async throws {
        // Given
        let link = session()
        let first = await open("/one", link)
        _ = await perform("folders", "new", ["name": "Creators", "tabs": first], link)
        let done = try ending(link, keep: true)
        _ = try await done.0.run(done.1)
        _ = await question()
        let again = session()

        // When
        AgentWorkTabs.takeBack(again, from: [link])
        let given = await perform("folders", "give", ["folder": "Creators"], again)

        // Then
        #expect(AgentKeepHold.shared.holding(link) == false)
        #expect(!AgentDesk.shared.pending.contains { $0.task == link })
        #expect(given["ok"] as? Bool == true)
        #expect(tab(first)?.agent == false)
        #expect(browser.tabGroups.first { $0.id == tab(first)?.groupID }?.name == "Creators")
    }
}
