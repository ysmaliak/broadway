import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
final class ParkedSessionTests {
    private var browsers: [Browser] = []

    init() {
        keepSettings("tabs.close.after")
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        addTeardownBlock { await self.tearDown() }
    }

    private func tearDown() async {
        browsers.forEach { $0.closeAll() }
        browsers = []
    }

    private func browser() -> Browser {
        let browser = Browser(record: WindowRecord())
        browser.leaveFiles()
        browser.closeAll()
        browser.record.rows = [:]
        browsers.append(browser)
        return browser
    }

    private func parkedTab(_ browser: Browser, in space: UUID, _ index: Int) -> Tab {
        let tab = browser.makeTab(space: space)
        browser.prepare(tab)
        let host = "parked-\(index).example"
        tab.restore(url: URL(string: "https://\(host)/")!, title: "Parked \(index)")
        tab.touch(at: .distantPast)
        return tab
    }

    @Test func parkedChangesAreWrittenWhenTheBrowserFlushes() throws {
        let browser = browser()
        let space = UUID()
        let tab = parkedTab(browser, in: space, 1)
        browser.parked[space] = Parked(tabs: [tab], active: tab.id)

        tab.toggleMute()
        let spot = VideoSpot(url: "https://parked-1.example/", time: 30, duration: 180, src: "movie", score: 1, seen: Date())
        tab.videoSpot = spot
        browser.flushSession()

        let entry = try #require(browser.record.rows[space.uuidString]?.tabs.first)
        #expect(entry.muted)
        #expect(entry.video == spot)
    }

    @Test func idleParkedTabsCloseTogetherAndRepairTheirSplit() {
        let browser = browser()
        let space = UUID()
        let tabs = (0..<4).map { parkedTab(browser, in: space, $0) }
        tabs[3].pin = "P"
        let split = TabSplit(tabs: [tabs[0].id, tabs[1].id])
        browser.parked[space] = Parked(tabs: tabs, active: tabs[0].id, splits: [split])

        browser.prefs.tabLife = .halfDay
        browser.closeLeftAlone()

        #expect(browser.parked[space]?.tabs.map(\.id) == [tabs[3].id])
        #expect(browser.parked[space]?.splits.isEmpty == true)
        #expect(browser.parked[space]?.active == tabs[3].id)
    }
}
