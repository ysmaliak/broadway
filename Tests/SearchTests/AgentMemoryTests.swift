import AppKit
import BroadwayCLI
import Foundation
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
final class AgentMemoryTests {
    private var folder: URL!
    private var store: AgentMemoryStore!
    private var browser: Browser!
    private var socket: AgentSocket!
    private var made: [UUID] = []
    private let at = Date(timeIntervalSince1970: 1_796_000_000)

    init() throws {
        keepSetting(Shared.prefs, \.agentMode, "agents.mode")
        keepSetting(Shared.prefs, \.agentsOn, "agents.on")
        addTeardownBlock { self.tearDown() }
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID().uuidString)")
        store = AgentMemoryStore(folder: folder)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        browser = Browser(record: WindowRecord())
        socket = AgentSocket()
        socket.box.browser = browser
        browser.prefs.agentMode = .ask
        browser.prefs.agentsOn = true
    }

    private func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        for id in made { AgentLinks.shared.forget(id) }
    }

    private func stamp(_ date: Date) -> String { AgentMemory.stamp(date) }

    private func perform(_ verb: String, _ arguments: [String: Any] = [:], agent: [String: Any] = [:], link: UUID? = nil) async -> [String: Any] {
        await PersonCommands.perform(["noun": "memory", "verb": verb, "arguments": arguments, "agent": agent], browser: browser, socket: socket,
                                     channel: PersonChannel { _ in }) { link.flatMap { AgentLinks.shared.link($0) } }
    }

    private func data(_ reply: [String: Any]) -> [String: Any] { reply["data"] as? [String: Any] ?? [:] }
    private func code(_ reply: [String: Any]) -> String? { (reply["error"] as? [String: Any])?["code"] as? String }

    @Test func aNoteIsOneTimedLineUnderTheAgentsName() throws {
        let who = AgentMemoryWho(name: "Courier", folder: nil)

        let kept = try store.add("Staging signs in with the Work space", to: .agent, who: who, at: at)

        #expect(kept.file.url == folder.appendingPathComponent("Agents/courier.md"))
        #expect(kept.file.text == "# Courier\n\n- \(stamp(at)) · Staging signs in with the Work space\n")
        #expect(kept.file.entries == 1)
        #expect(kept.file.name == "Courier")
    }

    @Test func sharedAndFolderNotesSayWhoKeptThem() throws {
        let who = AgentMemoryWho(name: "Courier", folder: "/tmp/made-up/Trip")

        try store.add("The person reads in the Reading space", to: .shared, who: who, at: at)
        try store.add("Run the probes after a build", to: .folder, who: who, at: at)

        #expect(store.file(.shared, key: "").text == "# Shared\n\n- \(stamp(at)) · Courier: The person reads in the Reading space\n")
        let place = store.file(.folder, key: "/tmp/made-up/Trip")
        #expect(place.text == "# Trip\nfolder: /tmp/made-up/Trip\n\n- \(stamp(at)) · Courier: Run the probes after a build\n")
        #expect(place.folder == "/tmp/made-up/Trip")
    }

    @Test func twoFoldersWithOneNameKeepTwoFiles() throws {
        let one = AgentMemoryWho(name: "Courier", folder: "/tmp/one/Trip")
        let two = AgentMemoryWho(name: "Courier", folder: "/tmp/two/Trip")

        try store.add("First", to: .folder, who: one, at: at)
        try store.add("Second", to: .folder, who: two, at: at)

        #expect(store.url(.folder, key: "/tmp/one/Trip") != store.url(.folder, key: "/tmp/two/Trip"))
        let listed = store.all.filter { $0.scope == .folder }
        #expect(Set(listed.compactMap(\.folder)) == ["/tmp/one/Trip", "/tmp/two/Trip"])
        #expect(listed.allSatisfy { $0.name == "Trip" })
    }

    @Test func linesCollapseAndLongNotesAreRefused() throws {
        let who = AgentMemoryWho(name: "Courier")

        let kept = try store.add("one\n  two\tthree", to: .agent, who: who, at: at)

        #expect(kept.entry.hasSuffix("· one two three"))
        #expect(throws: AgentMemoryRefusal.tooLong(1001)) { try self.store.add(String(repeating: "a", count: 1001), to: .agent, who: who) }
        #expect(throws: AgentMemoryRefusal.empty) { try self.store.add("  \n ", to: .agent, who: who) }
    }

    @Test func aFullFileTakesNoMoreAndStaysAsItWas() throws {
        let who = AgentMemoryWho(name: "Courier")
        let note = String(repeating: "b", count: 900)
        var refused: AgentMemoryRefusal?

        for _ in 0..<100 {
            do {
                try store.add(note, to: .agent, who: who, at: at)
            } catch let error as AgentMemoryRefusal {
                refused = error
                break
            }
        }

        #expect(refused == .full(AgentMemory.fileMost))
        let text = store.file(.agent, key: "Courier").text
        #expect(text.utf8.count <= AgentMemory.fileMost)
        #expect(text.utf8.count > AgentMemory.fileMost - 1000)
    }

    @Test func aFileThatIsNotTextTakesNoNoteAndKeepsItsBytes() throws {
        let who = AgentMemoryWho(name: "Courier")
        let target = store.url(.agent, key: "Courier")
        let bytes = Data([0x23, 0x20, 0xC3, 0x28, 0xFF, 0xFE, 0x0A])
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: target)

        #expect(throws: AgentMemoryRefusal.unreadable(target.path)) { try self.store.add("One more fact", to: .agent, who: who, at: self.at) }

        #expect(try Data(contentsOf: target) == bytes)
    }

    @Test func aSessionFromAnotherMachineKeepsOnlyItsOwn() throws {
        let who = AgentMemoryWho(name: "SSH from 10.0.0.9", folder: "/tmp/made-up/Trip", remote: true)

        try store.add("Mine", to: .agent, who: who, at: at)

        #expect(throws: AgentMemoryRefusal.remote) { try self.store.add("Ours", to: .shared, who: who) }
        #expect(throws: AgentMemoryRefusal.remote) { try self.store.add("Theirs", to: .folder, who: who) }
        #expect(store.visible(for: who).map(\.scope) == [.shared, .agent])
    }

    @Test func noNameMeansSharedOnly() {
        let who = AgentMemoryWho(name: nil, folder: nil)

        #expect(store.visible(for: who).map(\.scope) == [.shared])
        #expect(throws: AgentMemoryRefusal.noAgent) { try self.store.key(.agent, for: who) }
        #expect(throws: AgentMemoryRefusal.noFolder) { try self.store.key(.folder, for: who) }
    }

    @Test func searchGivesWholeMatchesAndElseTheClosest() throws {
        let who = AgentMemoryWho(name: "Courier", folder: "/tmp/made-up/Trip")
        try store.add("Staging signs in with the Work space", to: .agent, who: who, at: at)
        try store.add("Production signs in with a passkey", to: .shared, who: who, at: at)
        try store.add("The staging build is slow", to: .folder, who: who, at: at)
        let files = store.visible(for: who)

        let whole = store.search("staging SIGNS", in: files)
        let close = store.search("staging passkey", in: files)
        let none = store.search("calendar", in: files)

        #expect(whole.hits.map(\.file.scope) == [.agent])
        #expect(whole.hits.first?.line == 3)
        #expect(!whole.close)
        #expect(close.close)
        #expect(close.hits.count == 3)
        #expect(none.hits.isEmpty)
        #expect(!none.close)
    }

    @Test func searchMatchesWholeWordsOnly() throws {
        let who = AgentMemoryWho(name: "Courier", folder: "/tmp/made-up/Trip")
        try store.add("The application form takes a week", to: .agent, who: who, at: at)
        try store.add("The cat sits on the mat", to: .agent, who: who, at: at)
        let files = store.visible(for: who)

        let cat = store.search("cat", in: files)
        let form = store.search("form week", in: files)
        let part = store.search("app", in: files)

        #expect(cat.hits.map(\.text).allSatisfy { $0.contains("cat sits") })
        #expect(cat.hits.count == 1)
        #expect(!cat.close)
        #expect(form.hits.count == 1)
        #expect(form.hits.first?.text.contains("application form") == true)
        #expect(part.hits.isEmpty)
    }

    @Test func anEditKeepsWhatAnAgentAddedMeanwhile() {
        let opened = "# Courier\n\n- one\n"
        let now = opened + "- two\n"

        #expect(store.merge("# Courier\n\n- one, fixed\n", opened: opened, now: now) == .appended("# Courier\n\n- one, fixed\n- two\n", current: now))
        #expect(store.merge("edited", opened: opened, now: opened) == .unchanged("edited"))
        #expect(store.merge("edited", opened: opened, now: "rewritten") == .conflict(current: "rewritten"))
    }

    @Test func anEditDetectsAConcurrentReplacementBeforeSaving() {
        let opened = "# Courier\n\n- one\n"
        let replaced = "# Courier\n\n- changed elsewhere\n"

        #expect(store.merge("# Courier\n\n- one, fixed\n", opened: opened, now: replaced) == .conflict(current: replaced))
        #expect(store.merge(opened, opened: opened, now: opened + "- two\n") == .appended(opened + "- two\n", current: opened + "- two\n"))
    }

    @Test func aMemorySaveFailsIfTheFileChangesAfterItWasRead() throws {
        let who = AgentMemoryWho(name: "Courier")
        let kept = try store.add("Original", to: .agent, who: who, at: at)
        let expected = kept.file.text
        try "# Courier\n\n- Changed elsewhere\n".write(to: kept.file.url, atomically: true, encoding: .utf8)

        #expect(store.saveIfCurrent("# Courier\n\n- My draft\n", to: kept.file.url, expected: expected) == .changed)
        #expect(store.file(.agent, key: "Courier").text.contains("Changed elsewhere"))
    }

    @Test func savingEmptyRemovesAnAgentsFileButNotTheShared() throws {
        let who = AgentMemoryWho(name: "Courier")
        let kept = try store.add("Gone soon", to: .agent, who: who, at: at)

        #expect(store.save("  \n", to: kept.file.url))
        #expect(store.save("", to: store.sharedURL))

        #expect(!FileManager.default.fileExists(atPath: kept.file.url.path))
        #expect(FileManager.default.fileExists(atPath: store.sharedURL.path))
    }

    @Test func aFirstCommandWithNoSessionFindsTheAgentAndItsFolder() async throws {
        let place = "/tmp/made-up/Trip-\(UUID().uuidString)"
        let agent: [String: Any] = ["executable": "claude", "pid": 999_999, "started": 1, "folder": place, "cwd": place + "/Sources"]

        let added = await perform("add", ["text": "Build before the probes", "folder": true], agent: agent)
        let shown = await perform("show", ["folder": true], agent: agent)
        let found = await perform("search", ["query": "probes", "folder": true], agent: agent)
        let mine = await perform("add", ["text": "Prefers short answers"], agent: agent)

        #expect(added["ok"] as? Bool == true, "\(added)")
        #expect(data(added)["scope"] as? String == "folder")
        #expect((data(shown)["text"] as? String)?.contains("Claude Code: Build before the probes") == true)
        #expect((data(found)["hits"] as? [[String: Any]])?.count == 1)
        #expect(data(mine)["scope"] as? String == "agent")
        #expect(data(mine)["name"] as? String == "Claude Code")
        #expect(AgentLinks.shared.live.allSatisfy { $0.process?.pid != 999_999 })
        let url = AgentMemoryStore.shared.url(.folder, key: place)
        try? FileManager.default.removeItem(at: url)
    }

    @Test func aSessionsNameKeysItsMemory() async {
        let link = AgentLinks.shared.join(.named(UUID().uuidString), name: "Ledger \(UUID().uuidString.prefix(6))")
        made.append(link.id)

        let added = await perform("add", ["text": "Invoices live under Billing"], link: link.id)
        let listed = await perform("list", link: link.id)

        #expect(data(added)["name"] as? String == link.name)
        let rows = data(listed)["files"] as? [[String: Any]] ?? []
        #expect(rows.map { $0["scope"] as? String } == ["shared", "agent"])
        #expect(rows.last?["notes"] as? Int == 1)
        try? FileManager.default.removeItem(at: AgentMemoryStore.shared.url(.agent, key: link.name))
    }

    @Test func memoryRunsInAskModeButNotWithAgentsOff() async {
        let agent: [String: Any] = ["name": "Courier", "named": true]

        let asked = await perform("list", agent: agent)
        browser.prefs.agentsOn = false
        let off = await perform("list", agent: agent)

        #expect(asked["ok"] as? Bool == true, "\(asked)")
        #expect(code(off) == "agents_off")
    }

    @Test func pickingTwoPlacesForANoteIsAMistake() async {
        let reply = await perform("add", ["text": "Both", "shared": true, "folder": true], agent: ["name": "Courier"])

        #expect(code(reply) == "usage")
    }

    @Test func theReadingToolsSayTheyOnlyRead() {
        for name in ["memory_show", "memory_search", "memory_list"] {
            let tool = PersonTools.tool(name)
            #expect(tool.map { PersonTools.annotations($0)["readOnlyHint"] as? Bool } == true, "\(name)")
        }
        let add = PersonTools.tool("memory_add")
        #expect(add.map { PersonTools.annotations($0)["destructiveHint"] as? Bool } == false)
        #expect(add?.required == ["text"])
    }
    @Test func theEditSheetSavesAndKeepsWhatAnAgentAddedMeanwhile() async throws {
        let policy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.close()
            NSApp.setActivationPolicy(policy)
        }
        let who = AgentMemoryWho(name: "Courier")
        let kept = try store.add("Staging is slow", to: .agent, who: who, at: at)

        AgentMemorySheet.show(kept.file, store: store, over: window)
        for _ in 0..<100 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(10)) }
        let sheet = try #require(window.attachedSheet)
        let content = try #require(sheet.contentView)
        let editor = try #require(content.kitSubviews(of: NSTextView.self).first)
        #expect(editor.string == kept.file.text)
        editor.string = "# Courier\n\n- Staging is fast now\n"
        editor.didChangeText()
        try store.add("Added while the sheet was open", to: .agent, who: who, at: at)
        let save = try #require(content.kitSubviews(of: NSButton.self).first { $0.title == "Save" })
        save.performClick(nil)
        for _ in 0..<100 where window.attachedSheet != nil { try await Task.sleep(for: .milliseconds(10)) }

        #expect(window.attachedSheet == nil)
        #expect(store.file(.agent, key: "Courier").text == "# Courier\n\n- Staging is fast now\n- \(stamp(at)) · Added while the sheet was open\n")
    }

    @Test func folderMemoryFollowsWhereTheCommandRunsNotWhereTheSessionBegan() async {
        let first = "/tmp/made-up/One-\(UUID().uuidString)"
        let second = "/tmp/made-up/Two-\(UUID().uuidString)"
        let link = AgentLinks.shared.join(.named(UUID().uuidString), name: "Courier", wish: AgentWish(folder: first))
        made.append(link.id)

        let added = await perform("add", ["text": "Lives in the second", "folder": true], agent: ["folder": second], link: link.id)

        #expect(AgentLinks.shared.link(link.id)?.folder == first)
        #expect(data(added)["path"] as? String == AgentMemoryStore.shared.url(.folder, key: second).path)
        try? FileManager.default.removeItem(at: AgentMemoryStore.shared.url(.folder, key: second))
    }
}
