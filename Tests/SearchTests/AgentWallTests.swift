import AppKit
import Darwin
import WebKit
import Testing
@testable import Search

@Suite(.sharedWorld, .serialized, .timeLimit(.minutes(5)))
@MainActor
final class AgentWallTests {
    private var browser: Browser!
    private var socket: AgentSocket!
    private var server: LocalPageServer!
    private var made: [UUID] = []
    private var person: Tab!
    private var ends: [Int32] = []
    private var buffered: [Int32: Data] = [:]

    init() throws {
        keepSetting(Shared.prefs, \.agentMode, "agents.mode")
        keepSetting(Shared.prefs, \.agentsOn, "agents.on")
        addTeardownBlock { self.tearDown() }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        browser = Browser(record: WindowRecord())
        person = Tab(configuration: Web.configuration(space: browser.spaceID))
        person.restore(url: URL(string: "https://example.com/private")!, title: "Private Plans")
        browser.showRow([person], active: person.id)
        socket = AgentSocket()
        socket.box.browser = browser
        browser.prefs.agentMode = .auto
        browser.prefs.agentsOn = true
        AgentSites.shared.reset()
        server = try LocalPageServer([
            "/shop": .init(type: "text/html", body: "<!doctype html><title>Shop</title><h1>Shop</h1>"),
            "/help": .init(type: "text/html", body: "<!doctype html><title>Help</title><h1>Help</h1>"),
        ])
    }

    private func tearDown() {
        for question in AgentDesk.shared.pending { AgentDesk.shared.take(question.id, .dropped) }
        for id in made {
            TaskLedger.shared.close(id)
            AgentLinks.shared.forget(id)
        }
        AgentWorkTabs.forget()
        AgentSites.shared.reset()
        for end in ends { Darwin.close(end) }
        if let browser { Browsers.forget(browser) }
        server?.stop()
        browser?.closeAll()
        browser = nil
    }

    private func session(_ key: AgentLinkKey, name: String = "Courier", origin: String? = nil) -> UUID {
        let link = AgentLinks.shared.join(key, name: name, origin: origin)
        TaskLedger.shared.open(link.id, title: name)
        made.append(link.id)
        return link.id
    }

    private var theirs: String { AgentWorkTabs.short(person.id) }

    private func data(_ outcome: ToolOutcome) -> [String: Any] { ToolReply.data(outcome) }

    private func ids(_ rows: Any?) -> [String] {
        (rows as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
    }

    private func open(_ path: String, _ box: AgentSessionBox, _ link: UUID) async -> String {
        data(await box.call("open", ["url": "http://127.0.0.1:\(server.port)\(path)"], task: link))["id"] as? String ?? ""
    }

    private func shell(_ noun: String, _ verb: String, _ arguments: [String: Any] = [:], agent: [String: Any], link: UUID?) async -> [String: Any] {
        await PersonCommands.perform(["noun": noun, "verb": verb, "arguments": arguments, "agent": agent], browser: browser, socket: socket,
                                     channel: PersonChannel { _ in }) { link.flatMap { AgentLinks.shared.link($0) } }
    }

    private func listed(_ reply: [String: Any]) -> [String] {
        ids((reply["data"] as? [String: Any])?["tabs"])
    }

    private func code(_ reply: [String: Any]) -> String? {
        (reply["error"] as? [String: Any])?["code"] as? String
    }

    private func pair() throws -> (LineConnection, Int32) {
        var fds: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        _ = fcntl(fds[1], F_SETFL, fcntl(fds[1], F_GETFL) | O_NONBLOCK)
        ends.append(fds[1])
        return (LineConnection(fd: fds[0]), fds[1])
    }

    private func next(_ fd: Int32, tries: Int = 2000, where wanted: ([String: Any]) -> Bool = { _ in true }) async -> [String: Any]? {
        for _ in 0..<tries {
            var bytes = buffered[fd] ?? Data()
            var chunk = [UInt8](repeating: 0, count: 65536)
            let read = Darwin.read(fd, &chunk, chunk.count)
            if read > 0 { bytes.append(contentsOf: chunk[0..<read]) }
            while let newline = bytes.firstIndex(of: 0x0A) {
                let line = bytes[bytes.startIndex..<newline]
                bytes = Data(bytes[bytes.index(after: newline)...])
                if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any], wanted(object) {
                    buffered[fd] = bytes
                    return object
                }
            }
            buffered[fd] = bytes
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }

    private func watch(_ agent: [String: Any]) async throws -> (LineConnection, Int32) {
        let (connection, fd) = try pair()
        socket.handle(["op": "watch", "only": ["tabs"], "agent": agent], on: connection)
        _ = await next(fd)
        try await Task.sleep(for: .milliseconds(300))
        return (connection, fd)
    }

    private func added(_ watching: (LineConnection, Int32)) async -> [String] {
        var found: [String] = []
        while let event = await next(watching.1, tries: 200, where: { ($0["data"] as? [String: Any])?["event"] as? String == "tab.added" }) {
            if let id = (event["data"] as? [String: Any])?["id"] as? String { found.append(id) }
        }
        watching.0.close()
        return found
    }

    @Test func aDeclaredOrRemoteSessionIsWalledAndALocalOneIsNot() {
        let declared = AgentLinks.shared.join(.connection(UUID()), name: "Courier", origin: "Courier")
        let named = AgentLinks.shared.join(.named("ledger"), name: "Ledger")
        let local = AgentLinks.shared.join(.named("session:\(UUID().uuidString)"), name: "Claude Code")
        let process = AgentLinks.shared.join(.process(pid: 4242, started: 1), name: "Codex")
        let overSSH = AgentLinks.shared.join(.named("ssh:100.64.0.10"), name: "SSH from 100.64.0.10")
        AgentLinks.shared.setRemote(overSSH.id)
        made += [declared.id, named.id, local.id, process.id, overSSH.id]

        #expect(AgentWall.walled(declared.id))
        #expect(AgentWall.walled(named.id))
        #expect(AgentWall.walled(overSSH.id))
        #expect(!AgentWall.walled(local.id))
        #expect(!AgentWall.walled(process.id))
        #expect(AgentWall.walled(["agent": ["id": "Courier"]]))
        #expect(AgentWall.walled(["agent": ["remote": true]]))
        #expect(!AgentWall.walled(["agent": ["session": "abc"]]))
        #expect(!AgentWall.walled([:]))
    }

    @Test func overMCPADeclaredBotListsOnlyItsOwnTabsAndIsRefusedTheRest() async {
        let link = session(.connection(UUID()), origin: "courier")
        let box = AgentSessionBox(socket: socket, browser: browser)
        let mine = await open("/shop", box, link)

        let listed = await box.call("tabs", [:], task: link)
        let all = await box.call("tabs", ["all": true], task: link)
        let read = await box.call("snapshot", ["tab": theirs], task: link)
        let front = await box.call("snapshot", ["tab": "front"], task: link)
        let picked = await box.call("tab", ["id": theirs], task: link)

        #expect(!listed.failed)
        #expect(ids(data(listed)["tabs"]) == [mine])
        #expect(data(listed)["others"] == nil)
        #expect(listed.text?.contains("person") == false)
        #expect(data(listed)["message"] as? String == "Your current tab is \(mine)")
        #expect(all.code == "refused")
        #expect(all.text?.contains("only your own tabs") == true)
        #expect(all.hint == AgentWall.ownHint)
        #expect(read.code == "not_yours")
        #expect(read.text?.contains("Private Plans") == false)
        #expect(front.code == "refused")
        #expect(picked.code == "not_yours")
        #expect(socket.current(link) == mine)
    }

    @Test func aWalledBotWithoutATabNeverFallsBackToThePersonsTab() async {
        let link = session(.connection(UUID()), origin: "courier")
        let box = AgentSessionBox(socket: socket, browser: browser)

        let read = await box.call("read", [:], task: link)
        let listed = await box.call("tabs", [:], task: link)

        #expect(read.code == "no_tab")
        #expect(read.text?.contains("Private Plans") == false)
        #expect(ids(data(listed)["tabs"]).isEmpty)
        #expect(data(listed)["message"] as? String == AgentWall.noTab)
    }

    @Test func aBotOverSSHSeesOnlyItsOwnTabs() async {
        let link = session(.named("ssh:100.64.0.10"), name: "SSH from 100.64.0.10")
        AgentLinks.shared.setRemote(link)
        let box = AgentSessionBox(socket: socket, browser: browser)
        let mine = await open("/help", box, link)

        let listed = await box.call("tabs", [:], task: link)
        let all = await box.call("tabs", ["all": true], task: link)

        #expect(ids(data(listed)["tabs"]) == [mine])
        #expect(all.code == "refused")
    }

    @Test func aLocalSessionStillListsEveryTabWithAll() async {
        let link = session(.named("session:\(UUID().uuidString)"), name: "Claude Code")
        let box = AgentSessionBox(socket: socket, browser: browser)
        let mine = await open("/shop", box, link)

        let all = await box.call("tabs", ["all": true], task: link)

        #expect(!all.failed)
        #expect(ids(data(all)["tabs"]).contains(theirs))
        #expect(ids(data(all)["tabs"]).contains(mine))
    }

    @Test func overTheCommandANamedBotBeforeItsFirstTabSeesNothingOfThePersons() async {
        let agent: [String: Any] = ["id": "Courier"]

        let bare = await shell("tabs", "list", ["mine": true], agent: agent, link: nil)
        let spelled = await shell("tabs", "list", agent: agent, link: nil)
        let all = await shell("tabs", "list", ["all": true], agent: agent, link: nil)
        let pinned = await shell("tabs", "list", ["pinned": true], agent: agent, link: nil)
        let space = await shell("tabs", "list", ["space": browser.space.name], agent: agent, link: nil)
        let shown = await shell("tabs", "show", ["tab": theirs], agent: agent, link: nil)
        let closed = await shell("tabs", "closed", agent: agent, link: nil)
        let completed = await shell("complete", "values", ["of": "tab"], agent: agent, link: nil)

        #expect(listed(bare).isEmpty)
        #expect(listed(spelled).isEmpty)
        #expect((spelled["data"] as? [String: Any])?["others"] == nil)
        #expect(code(all) == "refused")
        #expect(code(pinned) == "refused")
        #expect(code(space) == "refused")
        #expect(code(shown) == "not_yours")
        #expect(code(closed) == "refused")
        #expect(((completed["data"] as? [String: Any])?["values"] as? [Any])?.isEmpty == true)
    }

    @Test func overTheCommandANamedBotListsAndShowsOnlyItsOwnTabs() async {
        let link = session(.named("courier"))
        let box = AgentSessionBox(socket: socket, browser: browser)
        let mine = await open("/shop", box, link)
        let agent: [String: Any] = ["id": "courier"]

        let listed = await shell("tabs", "list", agent: agent, link: link)
        let shown = await shell("tabs", "show", ["tab": mine], agent: agent, link: link)
        let other = await shell("tabs", "show", ["tab": theirs], agent: agent, link: link)
        let renamed = await shell("tabs", "rename", ["tab": theirs, "name": "Mine now"], agent: agent, link: link)
        let completed = await shell("complete", "values", ["of": "tab"], agent: agent, link: link)

        #expect(self.listed(listed) == [mine])
        #expect((shown["data"] as? [String: Any])?["id"] as? String == mine)
        #expect(code(other) == "not_yours")
        #expect(code(renamed) == "not_yours")
        #expect(person.name == nil)
        #expect((((completed["data"] as? [String: Any])?["values"] as? [[String: Any]]) ?? []).map { $0["value"] as? String } == [mine])
    }

    @Test func overTheCommandALocalAgentKeepsTodaysView() async {
        let link = session(.named("session:\(UUID().uuidString)"), name: "Claude Code")
        let agent: [String: Any] = ["session": "abc"]

        let all = await shell("tabs", "list", ["all": true], agent: agent, link: link)
        let shown = await shell("tabs", "show", ["tab": theirs], agent: agent, link: link)

        #expect(listed(all).contains(theirs))
        #expect((shown["data"] as? [String: Any])?["title"] as? String == "Private Plans")
    }

    @Test func overAnMCPConnectionThatDeclaresAnIdTheAllListIsRefused() async throws {
        let (connection, fd) = try pair()
        socket.handle(["op": "mcp", "agent": ["id": "Courier"]], on: connection)
        let greeting = try #require(await next(fd))
        let link = try #require((greeting["link"] as? String).flatMap(UUID.init(uuidString:)))
        made.append(link)
        defer { connection.close() }

        connection.onLine?(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "tabs", "arguments": ["all": true]]])
        let all = try #require(await next(fd) { ($0["id"] as? Int) == 1 })
        connection.onLine?(["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "tabs", "arguments": [String: Any]()]])
        let own = try #require(await next(fd) { ($0["id"] as? Int) == 2 })
        let allText = String(describing: all["result"] ?? "")
        let ownText = String(describing: own["result"] ?? "")

        #expect(AgentLinks.shared.link(link)?.identity == "courier")
        #expect((all["result"] as? [String: Any])?["isError"] as? Bool == true)
        #expect(allText.contains("only your own tabs"))
        #expect(!allText.contains("Private Plans"))
        #expect((own["result"] as? [String: Any])?["isError"] as? Bool != true)
        #expect(!ownText.contains("Private Plans"))
        #expect(!ownText.contains(theirs))
    }

    @Test func aWatchFromANamedBotStreamsOnlyItsOwnTabs() async throws {
        Browsers.register(browser)
        let link = session(.named("courier"))
        let box = AgentSessionBox(socket: socket, browser: browser)
        let walled = try await watch(["id": "courier"])
        let local = try await watch([:])

        let mine = await open("/shop", box, link)
        let later = AgentWorkTabs.short(browser.open(URL(string: "http://127.0.0.1:\(server.port)/help")!, foreground: false).id)
        let walledSaw = await added(walled)
        let localSaw = await added(local)

        #expect(walledSaw == [mine])
        #expect(localSaw.contains(later))
        #expect(localSaw.contains(mine))
    }

    private func called(_ request: [String: Any]) async throws -> [String: Any] {
        let (connection, fd) = try pair()
        socket.handle(request, on: connection)
        return try #require(await next(fd))
    }

    private func quitWorld(hidden: Bool, asks: Bool, ended: @escaping @MainActor (Bool) -> Void) -> AgentQuit.World {
        AgentQuit.World(hidden: { hidden }, asks: { asks }, flush: {}, end: ended)
    }

    @Test func aQuitIsRefusedFromAnotherMachineAsksWhenAPageWouldAndOnlyForceOrAHiddenBroadwaySkipsTheQuestion() {
        #expect(AgentQuit.verdict(force: false, remote: false, hidden: false, asks: true) == .asks)
        #expect(AgentQuit.verdict(force: false, remote: false, hidden: false, asks: false) == .quits(settled: false))
        #expect(AgentQuit.verdict(force: true, remote: false, hidden: false, asks: true) == .quits(settled: true))
        #expect(AgentQuit.verdict(force: false, remote: false, hidden: true, asks: true) == .quits(settled: true))
        #expect(AgentQuit.verdict(force: true, remote: true, hidden: false, asks: false) == .refused)
        #expect(AgentQuit.verdict(force: false, remote: true, hidden: true, asks: false) == .quits(settled: true))
    }

    @Test func aQuitFromAnotherMachineIsAnsweredPersonOnlyAndBroadwayStaysOpen() async throws {
        var ended: [Bool] = []
        socket.quitWorld = quitWorld(hidden: false, asks: false) { ended.append($0) }

        let said = try await called(["op": "quit", "force": true, "agent": ["remote": true]])
        try await Task.sleep(for: .milliseconds(60))

        #expect(code(said) == "person_only")
        #expect(((said["error"] as? [String: Any])?["hint"] as? String)?.isEmpty == false)
        #expect(ended.isEmpty)
    }

    @Test func aPlainQuitLeavesAPageWithChangesToThePersonAndForceSkipsTheQuestion() async throws {
        var ended: [Bool] = []
        socket.quitWorld = quitWorld(hidden: false, asks: true) { ended.append($0) }

        let plain = try await called(["op": "quit"])
        let forced = try await called(["op": "quit", "force": true])
        for _ in 0..<200 where ended.count < 2 { try await Task.sleep(for: .milliseconds(5)) }

        #expect((plain["data"] as? [String: Any])?["quit"] as? Bool == false)
        #expect((plain["data"] as? [String: Any])?["asking"] as? Bool == true)
        #expect((forced["data"] as? [String: Any])?["quit"] as? Bool == true)
        #expect(ended == [false, true])
    }

    @Test func aQuitAnAgentSessionAskedForWritesOneLineInTheActionLog() async throws {
        socket.quitWorld = quitWorld(hidden: true, asks: false) { _ in }
        let local = session(.named("quitter-\(UUID().uuidString.prefix(8).lowercased())"), name: "Quitter")
        let key = try #require(AgentLinks.shared.link(local)?.identity)

        _ = try await called(["op": "quit", "agent": ["id": key]])

        let lines = AgentActionLog.lines().filter { $0.action == "quit" && $0.session == PersonCommands.short(local) }
        #expect(lines.count == 1)
        #expect(lines.first?.result == "ok")
    }

    @Test func aTabbedCommandFromANamedBotWithNoSessionNeverReachesThePersonsTab() async {
        let agent: [String: Any] = ["id": "Courier"]

        let bare = await shell("page", "info", agent: agent, link: nil)
        let named = await shell("page", "info", ["tab": theirs], agent: agent, link: nil)
        let front = await shell("page", "info", ["tab": "front"], agent: agent, link: nil)

        #expect(code(bare) == "no_tab")
        #expect(code(named) == "not_yours")
        #expect(code(front) == "refused")
        #expect(![bare, named, front].contains { String(describing: $0).contains("Private Plans") })
    }

    @Test func aToolCallOverTheSocketWithOnlyADeclaredIdIsWalled() async throws {
        let all = try await called(["op": "call", "tool": "tabs", "arguments": ["all": true], "agent": ["id": "courier"]])
        let read = try await called(["op": "call", "tool": "snapshot", "arguments": [String: Any](), "agent": ["id": "courier"]])
        let named = try await called(["op": "call", "tool": "snapshot", "arguments": ["tab": theirs], "agent": ["id": "courier"]])
        if let made = AgentLinks.shared.liveLink(for: .named("courier")) { self.made.append(made.id) }

        #expect(code(all) == "refused")
        #expect(code(read) == "no_tab")
        #expect(code(named) == "not_yours")
        #expect(![all, read, named].contains { String(describing: $0).contains("Private Plans") })
    }

    @Test func aShortDeclaredIdThatStartsALiveSessionsIdGetsASessionOfItsOwnAndItsOwnRule() {
        let local = session(.named("session:\(UUID().uuidString)"), name: "Claude Code")
        let short = String(local.uuidString.prefix(1)).lowercased()
        AgentRules.shared.set(AgentRule(name: short, mode: .ask), for: short)
        defer { AgentRules.shared.reset() }
        let request: [String: Any] = ["agent": ["id": short]]

        let own = socket.link(for: request, create: true)
        if let own { made.append(own.id) }

        #expect(own != nil && own?.id != local)
        #expect(own?.key == .named(short))
        #expect(AgentLimits.limit(for: own, request: request)?.rule.mode == .ask)
        #expect(AgentLinks.shared.link(local)?.remote == false)
    }

    @Test func aDeclaredIdThatNamesALocalSessionIsStillWalled() async throws {
        let local = session(.named("session:\(UUID().uuidString)"), name: "Claude Code")
        let borrowed = local.uuidString.lowercased()

        let all = try await called(["op": "call", "tool": "tabs", "arguments": ["all": true], "agent": ["id": borrowed]])
        let listed = await shell("tabs", "list", ["all": true], agent: ["id": borrowed], link: local)

        #expect(!AgentWall.walled(local))
        #expect(code(all) == "refused")
        #expect(code(listed) == "refused")
    }
}
