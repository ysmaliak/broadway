import AppKit
import Testing
@testable import Search

@MainActor
private final class FakeReader: ReplyReader {
    var pages: [URL: String] = [:]
    var reads = 0
    var spaces: [UUID?] = []

    func text(of url: URL, space: UUID?) async -> String? {
        reads += 1
        spaces.append(space)
        return pages[url]
    }
}

@MainActor
private final class Asked {
    var count = 0
}

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
final class EyeOnThingsTests {
    private var folder: URL!
    private var browser: Browser!

    init() async throws {
        addTeardownBlock { await self.tearDown() }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("eye-\(UUID().uuidString)")
        browser = Browser(record: WindowRecord())
        browser.prefs.agentsOn = true
    }

    private func tearDown() async {
        browser.prefs.agentsOn = false
        browser.closeAll()
        browser = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func date(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text + ":00Z")!
    }

    @Test func anAddedLineIsAReply() {
        let old = ReplyCheck.lines(in: "Inbox\nAnna: can you look?\nReply\nSend")

        #expect(ReplyCheck.change(old: old, new: ReplyCheck.lines(in: "Inbox\nAnna: can you look?\nReply\nSend")) == .same)
        #expect(ReplyCheck.change(old: old, new: ReplyCheck.lines(in: "Inbox\nAnna: can you look?\nBen: done\nReply\nSend")) == .replied(1))
    }

    @Test func passingTimeAndCountersAreNotReplies() {
        let old = ReplyCheck.lines(in: "Anna: can you look?\n2 minutes ago\n3 views\nSend")

        #expect(ReplyCheck.change(old: old, new: ReplyCheck.lines(in: "Anna: can you look?\n1 hour ago\n14 views\nSend")) == .same)
    }

    @Test func aSignInPageIsNotAReply() {
        let old = ReplyCheck.lines(in: "Anna: can you look?\nBen: sure\nSend\nArchive")

        #expect(ReplyCheck.change(old: old, new: ReplyCheck.lines(in: "Sign in\nEmail\nPassword")) == .notTheSamePage)
    }

    @Test func noPageTextIsKeptOnDisk() async throws {
        let file = folder.appendingPathComponent("replies.json")
        let watches = ReplyWatches(file: file)

        watches.add(url: URL(string: "https://mail.example/t")!, title: "Thread", text: "Anna: the secret plan")
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: file.path) { try? await Task.sleep(for: .milliseconds(5)) }

        #expect(try !String(contentsOf: file, encoding: .utf8).contains("secret plan"))
    }

    @Test func aReplyBecomesARowAndEndsTheWatch() async throws {
        let url = URL(string: "https://mail.example/t")!
        let watches = ReplyWatches(file: folder.appendingPathComponent("replies.json"))
        let reader = FakeReader()
        reader.pages[url] = "Anna: can you look?\nBen: sure\nSend"
        watches.reader = reader
        watches.add(url: url, title: "Thread", text: "Anna: can you look?\nSend")
        let now = date("2026-11-02T08:00")

        await watches.check(now: now)
        await watches.check(now: now)

        #expect(reader.reads == 1)
        #expect(watches.rows(at: now).first?.title == "Reply in Thread")
        #expect(watches.rows(at: now).first?.url == url)
    }

    @Test func aWatchIsReadInTheSpaceItWasStartedIn() async {
        let url = URL(string: "https://mail.example/t")!
        let space = UUID()
        let watches = ReplyWatches(file: folder.appendingPathComponent("replies.json"))
        let reader = FakeReader()
        watches.reader = reader
        watches.add(url: url, title: "Thread", text: "Anna\nBen", space: space)

        await watches.check()

        #expect(reader.spaces == [space])
    }

    @Test func aWatchSavedBeforeSpacesWereKeptStillLoads() throws {
        let file = folder.appendingPathComponent("replies.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let saved = """
        [{"id":"7E6C1B0A-58F0-4A53-9D0A-2B0E5C6C1F11","url":"https://mail.example/t","title":"Thread","lines":["aa"],"started":"2026-11-02T08:00:00Z","unreadable":false}]
        """
        try Data(saved.utf8).write(to: file)

        let watches = ReplyWatches(file: file)

        #expect(watches.watches.map(\.title) == ["Thread"])
        #expect(watches.watches.first?.space == nil)
    }

    @Test func aPageThatWontReadSaysSoAndKeepsWatching() async {
        let watches = ReplyWatches(file: folder.appendingPathComponent("replies.json"))
        watches.reader = FakeReader()
        watches.add(url: URL(string: "https://mail.example/t")!, title: "Thread", text: "Anna\nBen")

        await watches.check()

        #expect(watches.watches.first?.unreadable == true)
        #expect(watches.watches.first?.replied == nil)
    }

    @Test func watchesEndAfterAWeekAndCanBeStopped() async throws {
        let start = date("2026-11-02T08:00")
        let watches = ReplyWatches(file: folder.appendingPathComponent("replies.json"))
        watches.reader = FakeReader()
        watches.add(url: URL(string: "https://mail.example/a")!, title: "A", text: "Anna\nBen", now: start)
        watches.add(url: URL(string: "https://mail.example/b")!, title: "B", text: "Anna\nBen", now: start.addingTimeInterval(6 * 86_400))
        let second = try #require(watches.watches.last)

        await watches.check(now: start.addingTimeInterval(8 * 86_400))

        #expect(watches.watches.map(\.title) == ["B"])

        watches.stop(second.id)

        #expect(watches.watches.isEmpty)
    }

    private func modified(_ file: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    @Test func theClockStopsWhenTheLastWatchIsStopped() throws {
        let watches = ReplyWatches(file: folder.appendingPathComponent("replies.json"))
        watches.begin(for: browser)
        watches.reader = FakeReader()
        watches.add(url: URL(string: "https://mail.example/a")!, title: "A", text: "Anna\nBen")
        watches.add(url: URL(string: "https://mail.example/b")!, title: "B", text: "Anna\nBen")
        let started = watches.clockRuns

        watches.stop(try #require(watches.watches.first).id)
        let withOneLeft = watches.clockRuns
        watches.stop(try #require(watches.watches.first).id)

        #expect(started)
        #expect(withOneLeft)
        #expect(!watches.clockRuns)
    }

    @Test func theClockStopsWhenTheLastWatchRunsOutAndStartsAgainWithANewOne() async {
        let start = date("2026-11-02T08:00")
        let watches = ReplyWatches(file: folder.appendingPathComponent("replies.json"))
        watches.begin(for: browser)
        watches.reader = FakeReader()
        watches.add(url: URL(string: "https://mail.example/a")!, title: "A", text: "Anna\nBen", now: start)

        await watches.check(now: start.addingTimeInterval(8 * 86_400))
        let afterTheLast = watches.clockRuns
        watches.add(url: URL(string: "https://mail.example/b")!, title: "B", text: "Anna\nBen")

        #expect(watches.watches.map(\.title) == ["B"])
        #expect(!afterTheLast)
        #expect(watches.clockRuns)
    }

    @Test func aCheckThatFindsNothingNewLeavesTheFileAlone() async throws {
        let url = URL(string: "https://mail.example/t")!
        let file = folder.appendingPathComponent("replies.json")
        let watches = ReplyWatches(file: file)
        let reader = FakeReader()
        reader.pages[url] = "Anna: can you look?\nSend"
        watches.reader = reader
        watches.add(url: url, title: "Thread", text: "Anna: can you look?\nSend")
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: file.path) { try? await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(50))
        let before = try #require(modified(file))

        await watches.check()
        try await Task.sleep(for: .milliseconds(300))

        #expect(reader.reads == 1)
        #expect(modified(file) == before)
    }

    @Test func aCheckThatFindsAReplyWritesTheFile() async throws {
        let url = URL(string: "https://mail.example/t")!
        let file = folder.appendingPathComponent("replies.json")
        let watches = ReplyWatches(file: file)
        let reader = FakeReader()
        reader.pages[url] = "Anna: can you look?\nBen: sure\nSend"
        watches.reader = reader
        watches.add(url: url, title: "Thread", text: "Anna: can you look?\nSend")
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: file.path) { try? await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(50))

        await watches.check()
        var saved = ""
        for _ in 0..<200 where !saved.contains("replied") {
            try? await Task.sleep(for: .milliseconds(5))
            saved = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        }

        #expect(saved.contains("replied"))
    }

    @Test func aPrivateTabCantBeWatched() async throws {
        let quiet = Browser(record: WindowRecord(), privateStore: .nonPersistent())
        defer { quiet.closeAll() }
        let tab = quiet.benchOpen(URL(string: "https://mail.example/t")!)

        #expect(!tab.canBeRead)
    }

    @Test func theReaderLooksForALiveWindowEachTimeItReads() async {
        let url = URL(string: "https://mail.example/t")!
        let asked = Asked()
        let reader = TabReplyReader { asked.count += 1; return nil }

        let first = await reader.text(of: url, space: nil)
        let second = await reader.text(of: url, space: nil)

        #expect(first == nil)
        #expect(second == nil)
        #expect(asked.count == 2)
    }

    @Test func agentsOffStopsTheChecks() async {
        let url = URL(string: "https://mail.example/t")!
        let watches = ReplyWatches(file: folder.appendingPathComponent("replies.json"))
        watches.begin(for: browser)
        let reader = FakeReader()
        watches.reader = reader
        watches.add(url: url, title: "Thread", text: "Anna\nBen")
        browser.prefs.agentsOn = false

        await watches.check()

        #expect(reader.reads == 0)
    }
}
