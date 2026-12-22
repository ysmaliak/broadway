import AppKit
import Testing
import WebKit
@testable import Search

@Suite(.sharedWorld, .serialized, .timeLimit(.minutes(5)))
@MainActor
final class ReplyWatchSpaceTests {
    private var browser: Browser!
    private var first = UUID()
    private var second = UUID()
    private let url = URL(string: "http://127.0.0.1:9/thread")!

    init() async throws {
        keepSetting(Shared.prefs, \.usesSpaces, "spaces")
        addTeardownBlock { await self.tearDown() }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        browser = Browser(record: WindowRecord())
        browser.leaveFiles()
        browser.prefs.usesSpaces = true
        first = browser.spaceID
        browser.addSpace(named: "Work")
        second = browser.spaceID
        browser.switchSpace(to: first)
    }

    private func tearDown() async {
        if let space = browser.spaces.first(where: { $0.id == second }) {
            browser.spaces.removeAll { $0.id == space.id }
            Spaces.write(browser.spaces)
        }
        browser.closeAll()
        browser = nil
    }

    private var checkTabs: [Search.Tab] {
        (browser.tabs + browser.parkedTabs).filter(\.bench)
    }

    private func opened() async {
        for _ in 0..<200 where checkTabs.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func aWatchFromAnotherSpaceIsReadThereAndLeavesNoTabBehind() async {
        let reader = TabReplyReader { [browser] in browser }

        let read = Task { await reader.text(of: url, space: second) }
        await opened()
        let inFront = browser.tabs.filter(\.bench).count
        let inWork = browser.parked[second]?.tabs.filter(\.bench).count
        _ = await read.value

        #expect(browser.spaceID == first)
        #expect(inFront == 0)
        #expect(inWork == 1)
        #expect(checkTabs.isEmpty)
    }

    @Test func aWatchFromTheSpaceInFrontIsReadInFront() async {
        let reader = TabReplyReader { [browser] in browser }

        let read = Task { await reader.text(of: url, space: first) }
        await opened()
        let inFront = browser.tabs.filter(\.bench).count
        _ = await read.value

        #expect(inFront == 1)
        #expect(checkTabs.isEmpty)
    }

    @Test func aWatchWhoseSpaceIsGoneIsReadInFront() async {
        let reader = TabReplyReader { [browser] in browser }

        let read = Task { await reader.text(of: url, space: UUID()) }
        await opened()
        let inFront = browser.tabs.filter(\.bench).count
        _ = await read.value

        #expect(inFront == 1)
        #expect(checkTabs.isEmpty)
    }

    @Test func changingSpaceDuringAReadLeavesNoCheckTabBehind() async {
        let reader = TabReplyReader { [browser] in browser }

        let read = Task { await reader.text(of: url, space: nil) }
        await opened()
        browser.switchSpace(to: second)
        let parkedMeanwhile = browser.parked[first]?.tabs.filter(\.bench).count
        _ = await read.value

        #expect(browser.spaceID == second)
        #expect(parkedMeanwhile == 1)
        #expect(checkTabs.isEmpty)
    }
}
