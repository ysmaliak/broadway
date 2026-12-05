import AppKit
import BroadwayCLI
import WebKit
import Testing
@testable import Search

@Suite(.sharedWorld, .serialized, .timeLimit(.minutes(5)))
@MainActor
final class AgentRulesTests {
    private var browser: Browser!
    private var socket: AgentSocket!
    private var server: LocalPageServer!
    private var other: LocalPageServer!
    private var made: [UUID] = []

    init() throws {
        keepSetting(Shared.prefs, \.agentMode, "agents.mode")
        keepSetting(Shared.prefs, \.agentsOn, "agents.on")
        addTeardownBlock { self.tearDown() }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        browser = Browser(record: WindowRecord())
        let mine = Tab(configuration: Web.configuration(space: browser.spaceID))
        mine.restore(url: URL(string: "https://example.com/mine")!, title: "Mine")
        browser.showRow([mine], active: mine.id)
        socket = AgentSocket()
        socket.box.browser = browser
        browser.prefs.agentMode = .auto
        browser.prefs.agentsOn = true
        AgentSites.shared.reset()
        AgentRules.shared.reset()
        other = try LocalPageServer(["/basket": .init(type: "text/html", body: "<!doctype html><title>Basket</title><p>Basket</p>")])
        let away = "http://localhost:\(other.port)/basket"
        let shop = "<!doctype html><title>Shop</title><h1>Shop</h1>"
            + "<a href='\(away)'>Basket elsewhere</a>"
            + "<button onclick=\"window.open('\(away)')\">Pop up elsewhere</button>"
            + "<button onclick='window.sentIt=true'>Send message</button>"
        server = try LocalPageServer([
            "/shop": .init(type: "text/html", body: shop),
            "/away": .init(status: "302 Found", type: "text/html", body: "", headers: ["Location": away]),
        ])
    }

    private func tearDown() {
        for question in AgentDesk.shared.pending { AgentDesk.shared.take(question.id, .dropped) }
        for id in made {
            TaskLedger.shared.close(id)
            AgentLinks.shared.forget(id)
        }
        AgentSites.shared.reset()
        AgentRules.shared.reset()
        AgentWorkTabs.forget()
        server?.stop()
        other?.stop()
        browser?.closeAll()
        browser = nil
    }

    private func session(_ id: String, name: String) -> UUID {
        let link = AgentLinks.shared.join(.named(id), name: name)
        TaskLedger.shared.open(link.id, title: name)
        made.append(link.id)
        return link.id
    }

    private func address(_ path: String) -> String { "http://127.0.0.1:\(server.port)\(path)" }

    private func perform(_ name: String, _ arguments: [String: Any], _ link: UUID) async -> [String: Any] {
        let spec = socket.box.tools.first { $0.name == name }!
        return await socket.perform(name, spec: spec, arguments: arguments, browser: browser, link: link)
    }

    private func code(_ reply: [String: Any]) -> String? {
        (reply["error"] as? [String: Any])?["code"] as? String
    }

    private func call(_ name: String, _ arguments: [String: Any], _ link: UUID) async -> ToolOutcome {
        await socket.session(name, arguments, task: link, browser: browser).outcome
    }

    private func question() async -> AgentQuestion? {
        for _ in 0..<400 {
            if let front = AgentDesk.shared.front { return front }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }

    private func ref(_ tab: String, _ label: String, _ link: UUID) async throws -> String {
        let shot = await call("snapshot", ["tab": tab], link)
        let line = try #require(shot.text?.split(separator: "\n").first { $0.contains("\"\(label)\"") })
        return String(line.split(separator: " ")[0])
    }

    private func mine(_ link: UUID) -> [Tab] {
        AgentWorkTabs.tabs(of: link, in: socket.box).map(\.tab)
    }

    private func lines(_ link: UUID) -> [ActionLogLine] {
        AgentActionLog.lines().filter { $0.session == PersonCommands.short(link) }
    }

    private func person(_ arguments: [String: Any], link: UUID?, agent: [String: Any] = [:], noun: String = "agents", verb: String = "rules") async -> [String: Any] {
        await PersonCommands.perform(["noun": noun, "verb": verb, "arguments": arguments, "wait": 5.0, "agent": agent], browser: browser, socket: socket,
                                     channel: PersonChannel { _ in }) { link.flatMap { AgentLinks.shared.link($0) } }
    }

    @Test func aCeilingLowersTheModeAndNeverRaisesIt() {
        #expect(AgentMode.bypass.capped(by: .ask) == .ask)
        #expect(AgentMode.bypass.capped(by: .auto) == .auto)
        #expect(AgentMode.ask.capped(by: .bypass) == .ask)
        #expect(AgentMode.auto.capped(by: .bypass) == .auto)
        #expect(AgentMode.auto.capped(by: nil) == .auto)
    }

    @Test func aHostCoversItsSubdomainsAndADenialAlwaysWins() {
        let rule = AgentRule(name: "Ledger", allow: ["apple.com"], deny: ["appstoreconnect.apple.com"])

        #expect(AgentLimits.reach("developer.apple.com", rule: rule) == .open)
        #expect(AgentLimits.reach("apple.com", rule: rule) == .open)
        #expect(AgentLimits.reach("appstoreconnect.apple.com", rule: rule) == .denied("appstoreconnect.apple.com"))
        #expect(AgentLimits.reach("eu.appstoreconnect.apple.com", rule: rule) == .denied("appstoreconnect.apple.com"))
        #expect(AgentLimits.reach("example.com", rule: rule) == .notAllowed)
        #expect(AgentLimits.reach("notapple.com", rule: rule) == .notAllowed)
        #expect(AgentLimits.reach("example.com", rule: AgentRule(name: "Courier")) == .open)
    }

    @Test func hostsAreWrittenTheSameWayHoweverTheyAreGiven() {
        #expect(PersonAgentRules.host("https://AppStoreConnect.apple.com/apps?x=1") == "appstoreconnect.apple.com")
        #expect(PersonAgentRules.host("*.example.com") == "example.com")
        #expect(PersonAgentRules.host("example.com:8443") == "example.com")
        #expect(PersonAgentRules.host("[::1]:8080") == "::1")
        #expect(PersonAgentRules.host("") == nil)
        #expect(PersonAgentRules.host("exa mple") == nil)
    }

    @Test func theRuleFollowsTheDeclaredNameAndRemoteSessionsFallBack() {
        AgentRules.shared.set(AgentRule(name: "Courier", mode: .ask), for: "Courier")
        AgentRules.shared.set(AgentRule(name: AgentRules.remoteTarget, deny: ["example.com"]), for: nil)
        let courier = session("courier", name: "Courier")
        let remoteCourier = session("ledger-\(UUID().uuidString)", name: "Ledger")
        AgentLinks.shared.setRemote(remoteCourier)
        let shell = session("ssh:192.0.2.9", name: "SSH from 192.0.2.9")
        AgentLinks.shared.setRemote(shell)
        let personal = AgentLinks.shared.join(.process(pid: 4242, started: 1), name: "Terminal")
        made.append(personal.id)
        AgentLinks.shared.setPerson(personal.id, true)

        let named = AgentLimits.limit(task: courier)
        let fallback = AgentLimits.limit(task: remoteCourier)
        let machine = AgentLimits.limit(task: shell)
        let theirs = AgentLimits.limit(task: personal.id)

        #expect(named?.rule.name == "Courier" && named?.remote == false)
        #expect(fallback?.remote == true)
        #expect(machine?.remote == true)
        #expect(AgentLimits.identity(of: AgentLinks.shared.link(shell)) == nil)
        #expect(theirs == nil)
        #expect(AgentLimits.mode(.bypass, task: courier) == .ask)
        #expect(AgentLimits.mode(.bypass, task: personal.id) == .bypass)
    }

    @Test func aDeniedSiteIsRefusedOnTheCommandPathWithoutAskingAndLogged() async throws {
        AgentRules.shared.set(AgentRule(name: "Courier", deny: ["127.0.0.1"]), for: "Courier")
        let link = session("courier", name: "Courier")

        let reply = await perform("open", ["url": address("/shop?token=abc#part")], link)

        #expect(code(reply) == "site_refused")
        #expect(((reply["error"] as? [String: Any])?["message"] as? String)?.contains("Courier") == true)
        #expect(AgentDesk.shared.front == nil)
        #expect(mine(link).isEmpty)
        let line = try #require(lines(link).last)
        #expect(line.action == "open")
        #expect(line.agent == "Courier")
        #expect(line.identity == "courier")
        #expect(line.result == "site_refused")
        #expect(line.approval == "refused_by_rule")
        #expect(line.url == "http://127.0.0.1:\(server.port)/shop")
    }

    @Test func theTabsOwnHostIsCheckedAtEveryActButItCanStillClose() async throws {
        let link = session("courier", name: "Courier")
        let opened = await perform("open", ["url": address("/shop?token=abc")], link)
        let id = try #require((opened["data"] as? [String: Any])?["id"] as? String)
        AgentRules.shared.set(AgentRule(name: "Courier", allow: ["example.com"]), for: "Courier")

        let read = await perform("text", ["tab": id], link)
        let closed = await perform("close", ["tab": id], link)

        #expect(opened["ok"] as? Bool == true)
        #expect(code(read) == "site_refused")
        #expect(((read["error"] as? [String: Any])?["message"] as? String)?.contains("example.com") == true)
        #expect(closed["ok"] as? Bool == true)
        let first = try #require(lines(link).first)
        #expect(first.result == "ok")
        #expect(first.url == "http://127.0.0.1:\(server.port)/shop")
        #expect(first.approval == "auto")
        #expect(first.act == "tab")
    }

    @Test func theSameRulesHoldOverMCPAndInItsBatches() async throws {
        AgentRules.shared.set(AgentRule(name: "Courier", allow: ["127.0.0.1"]), for: "Courier")
        let link = session("courier", name: "Courier")
        var sent: [[String: Any]] = []
        let server = MCPServer(box: AgentSessionBox(socket: socket, browser: browser), task: link) { sent.append($0) }
        socket.aim(server, browser: browser, link: link)

        server.handle(["id": 1, "method": "tools/call", "params": ["name": "open", "arguments": ["url": "http://localhost:\(other.port)/basket"]]])
        for _ in 0..<500 where sent.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        let refused = (sent.last?["result"] as? [String: Any])?["_meta"] as? [String: Any]
        let batch = await server.batch(["steps": [
            ["tool": "open", "arguments": ["url": address("/shop")], "line": "open"],
            ["tool": "navigate", "arguments": ["url": "http://localhost:\(other.port)/basket"], "line": "go"],
        ]])

        #expect((refused?[MCPServer.errorKey] as? [String: Any])?["code"] as? String == "site_refused")
        #expect(batch.failed)
        #expect(batch.code == "site_refused")
        #expect(mine(link).count == 1)
        #expect(mine(link).first?.pageAddress?.host() == "127.0.0.1")
        let logged = lines(link).map { "\($0.action) \($0.result)" }
        #expect(logged == ["open site_refused", "open ok", "navigate site_refused"])
    }

    @Test func aCarryIntoATabOnADeniedHostIsRefused() async throws {
        let link = session("courier", name: "Courier")
        let from = await perform("open", ["url": address("/shop")], link)
        let into = await perform("open", ["url": "http://localhost:\(other.port)/basket"], link)
        let fromID = try #require((from["data"] as? [String: Any])?["id"] as? String)
        let intoID = try #require((into["data"] as? [String: Any])?["id"] as? String)
        AgentRules.shared.set(AgentRule(name: "Courier", deny: ["localhost"]), for: "Courier")

        let carried = await perform("carry", ["tab": fromID, "ref": "Shop", "to": "Basket", "to_tab": intoID], link)

        #expect(code(carried) == "site_refused")
        #expect(AgentDesk.shared.front == nil)
    }

    @Test func aLinkARedirectAndAPopUpToADeniedHostAreStopped() async throws {
        AgentRules.shared.set(AgentRule(name: "Courier", deny: ["localhost"]), for: "Courier")
        let link = session("courier", name: "Courier")
        let opened = await call("open", ["url": address("/shop")], link)
        let id = try #require(ToolReply.data(opened)["id"] as? String)
        _ = await call("wait", ["tab": id], link)
        let tab = try #require(mine(link).first)

        let followed = await call("click", ["tab": id, "ref": try await ref(id, "Basket elsewhere", link)], link)
        let popped = await call("click", ["tab": id, "ref": try await ref(id, "Pop up elsewhere", link)], link)
        let redirected = await call("navigate", ["tab": id, "url": address("/away")], link)
        try? await Task.sleep(for: .milliseconds(300))
        let after = await call("text", ["tab": id], link)

        let said = [followed, popped, redirected, after].map { ToolReply.data($0)["notice"] as? String ?? "" }.joined(separator: "\n")
        #expect(said.contains("Broadway stopped this tab going to localhost"))
        #expect(tab.pageAddress?.host() == "127.0.0.1")
        #expect(mine(link).count == 1)
        #expect(!after.failed)
    }

    @Test func aCeilingOfAskMakesAnAgentAskEvenWhenThePersonChoseBypass() async throws {
        browser.prefs.agentMode = .bypass
        AgentRules.shared.set(AgentRule(name: "Courier", mode: .ask), for: "Courier")
        let link = session("courier", name: "Courier")
        let opening = Task { await self.perform("open", ["url": self.address("/shop")], link) }
        let asked = try #require(await question())
        AgentDesk.shared.take(asked.id, .yes, by: .notification)
        let opened = await opening.value
        let id = try #require((opened["data"] as? [String: Any])?["id"] as? String)
        _ = await call("wait", ["tab": id], link)
        let send = try await ref(id, "Send message", link)

        let clicking = Task { await self.perform("click", ["tab": id, "ref": send], link) }
        let second = try #require(await question())
        AgentDesk.shared.take(second.id, .yes)
        let clicked = await clicking.value

        #expect(asked.kind == .approval(.tab))
        #expect(second.kind == .approval(.send))
        #expect(clicked["ok"] as? Bool == true)
        let logged = lines(link)
        #expect(logged.first { $0.action == "open" }?.approval == "notification")
        #expect(logged.last?.action == "click")
        #expect(logged.last?.act == "send")
        #expect(logged.last?.approval == "person")
    }

    @Test func noRuleLeavesThePersonsBypassAlone() async throws {
        browser.prefs.agentMode = .bypass
        let link = session("ledger", name: "Ledger")

        let opened = await perform("open", ["url": address("/shop")], link)

        #expect(opened["ok"] as? Bool == true)
        #expect(AgentDesk.shared.front == nil)
    }

    @Test func thePersonsOwnTerminalChangesRulesAtOnce() async throws {
        let personal = AgentLinks.shared.join(.process(pid: 4343, started: 1), name: "Terminal")
        made.append(personal.id)
        AgentLinks.shared.setPerson(personal.id, true)

        let set = await person(["action": "set", "name": "Courier", "mode": "ask", "deny": "appstoreconnect.apple.com,https://example.com/x"], link: personal.id)
        let listed = await person([:], link: personal.id)

        #expect(set["ok"] as? Bool == true)
        #expect(AgentDesk.shared.front == nil)
        #expect(AgentRules.shared.rule(for: "courier") == AgentRule(name: "Courier", mode: .ask, deny: ["appstoreconnect.apple.com", "example.com"]))
        let rows = (listed["data"] as? [String: Any])?["rules"] as? [[String: Any]]
        #expect(rows?.first?["agent"] as? String == "Courier")
        #expect(rows?.first?["deny"] as? String == "appstoreconnect.apple.com,example.com")
    }

    @Test func anAgentAsksThePersonBeforeItChangesARule() async throws {
        let link = session("courier", name: "Courier")

        let asking = Task { await self.person(["action": "set", "name": "Courier", "mode": "bypass"], link: link) }
        let asked = try #require(await question())
        let before = AgentRules.shared.rule(for: "courier")
        AgentDesk.shared.take(asked.id, .yes)
        let said = await asking.value

        #expect(asked.title == "Change what an agent may do?")
        #expect(asked.kind == .approval(.mac))
        #expect(before == nil)
        #expect(said["ok"] as? Bool == true)
        #expect(AgentRules.shared.rule(for: "courier")?.mode == .bypass)
    }

    @Test func aRemoteSessionCannotChangeRules() async throws {
        let link = session("ssh:192.0.2.10", name: "SSH from 192.0.2.10")
        AgentLinks.shared.setRemote(link)

        let said = await person(["action": "set", "name": "Courier", "mode": "bypass"], link: link, agent: ["id": "ssh:192.0.2.10", "remote": true])
        let cleared = await person(["action": "clear", "remote": true], link: link, agent: ["id": "ssh:192.0.2.10", "remote": true])

        #expect(code(said) == "person_only")
        #expect(code(cleared) == "person_only")
        #expect(AgentDesk.shared.front == nil)
        #expect(AgentRules.shared.rule(for: "courier") == nil)
    }

    @Test func clearRemovesARuleAndSetNeedsSomethingToSet() async throws {
        let personal = AgentLinks.shared.join(.process(pid: 4444, started: 1), name: "Terminal")
        made.append(personal.id)
        AgentLinks.shared.setPerson(personal.id, true)
        AgentRules.shared.set(AgentRule(name: AgentRules.remoteTarget, mode: .ask), for: nil)

        let empty = await person(["action": "set", "name": "Courier"], link: personal.id)
        let both = await person(["action": "set", "name": "Courier", "remote": true, "mode": "ask"], link: personal.id)
        let cleared = await person(["action": "clear", "remote": true], link: personal.id)
        let again = await person(["action": "clear", "remote": true], link: personal.id)

        #expect(code(empty) == "usage")
        #expect(code(both) == "usage")
        #expect(cleared["ok"] as? Bool == true)
        #expect(AgentRules.shared.remote == nil)
        #expect(code(again) == "not_found")
    }

    @Test func statusShowsTheCallingSessionsOwnRule() async throws {
        browser.prefs.agentMode = .bypass
        AgentRules.shared.set(AgentRule(name: "Courier", mode: .auto, allow: ["example.com"]), for: "Courier")
        let link = session("courier", name: "Courier")

        let said = await person([:], link: link, verb: "status")

        let rule = (said["data"] as? [String: Any])?["rule"] as? [String: Any]
        #expect(rule?["applies"] as? String == "Courier")
        #expect(rule?["mode"] as? String == "auto")
        #expect(rule?["ceiling"] as? String == "auto")
        #expect(rule?["allow"] as? [String] == ["example.com"])
    }

    @Test func thePersonsCommandsThatTakeAnAddressAreCheckedToo() async throws {
        AgentRules.shared.set(AgentRule(name: "Courier", deny: ["example.com"]), for: "Courier")
        let link = session("courier", name: "Courier")
        let before = browser.tabs.count

        let said = await person(["url": "https://www.example.com/x"], link: link, noun: "tabs", verb: "new")

        #expect(code(said) == "site_refused")
        #expect(browser.tabs.count == before)
    }

    @Test func anAgentReadsOnlyItsOwnLinesOfTheLog() async throws {
        let courier = session("courier", name: "Courier")
        let ledger = session("ledger", name: "Ledger")
        _ = await perform("open", ["url": address("/shop")], courier)
        _ = await perform("open", ["url": address("/shop")], ledger)

        let said = await person([:], link: courier, verb: "log")

        let rows = (said["data"] as? [String: Any])?["actions"] as? [[String: Any]] ?? []
        #expect(!rows.isEmpty)
        #expect(rows.allSatisfy { $0["agent"] as? String == "Courier" })
    }

    @Test func theLogFileIsThePersonsAlone() throws {
        AgentActionLog.write("open", result: "ok", task: nil, note: nil)
        AgentActionLog.settle()

        let mode = try FileManager.default.attributesOfItem(atPath: AgentActionLog.file.path)[.posixPermissions] as? Int

        #expect(mode == 0o600)
    }
}
