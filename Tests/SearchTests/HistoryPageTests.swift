import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
final class HistoryPageTests {
    private var browser: Browser!
    private var windows: [NSWindow] = []

    init() async throws {
        addTeardownBlock { await self.tearDown() }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        browser = Browser(record: WindowRecord())
        browser.history.forget()
    }

    private func tearDown() async {
        for window in windows { window.close() }
        browser.history.forget()
        browser.closeAll()
    }

    private func shown() -> HistoryPage {
        let page = HistoryPage(browser: browser)
        page.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        let window = NSWindow(contentRect: page.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = page
        windows.append(window)
        page.show(hunt: "", clearing: false)
        window.layoutIfNeeded()
        return page
    }

    @Test func onlyTheRowsInViewAreBuilt() {
        let day = Date(timeIntervalSince1970: 1_790_000_000)
        for index in 0..<1000 {
            _ = browser.history.take(URL(string: "https://example.com/articles/\(index)")!, title: "Article \(index)", count: 1,
                                     last: day.addingTimeInterval(TimeInterval(-index)))
        }

        let page = shown()

        let table = page.content.subviews.compactMap { $0 as? RecallTable }.first
        let built = page.kitSubviews(of: HistoryLineView.self).count
        #expect(table?.table.numberOfRows ?? 0 > 1000)
        #expect(built > 0 && built < 100)
    }

    @Test func aTitleThatArrivesWhileThePageIsOpenReplacesTheAddress() async throws {
        let url = try #require(URL(string: "https://example.com/articles/orchids"))
        browser.history.record(url, title: "")
        let page = shown()
        let before = page.kitSubviews(of: HistoryLineView.self).first?.accessibilityLabel()

        browser.history.retitle(url, "Growing orchids indoors")
        try? await Task.sleep(for: .milliseconds(50))
        page.window?.layoutIfNeeded()

        let rows = page.kitSubviews(of: HistoryLineView.self)
        #expect(before?.contains("example.com/articles/orchids") == true)
        #expect(rows.map { $0.accessibilityLabel() } == ["Growing orchids indoors"])
    }

    @Test func aRowThatDidNotChangeKeepsItsViewWhenHistoryMoves() async throws {
        let url = try #require(URL(string: "https://example.com/articles/orchids"))
        let other = try #require(URL(string: "https://example.com/articles/ferns"))
        browser.history.record(url, title: "Orchids")
        browser.history.record(other, title: "")
        let page = shown()
        let kept = page.kitSubviews(of: HistoryLineView.self).first { $0.accessibilityLabel() == "Orchids" }

        browser.history.retitle(other, "Ferns")
        try? await Task.sleep(for: .milliseconds(50))
        page.window?.layoutIfNeeded()

        let rows = page.kitSubviews(of: HistoryLineView.self)
        #expect(kept != nil)
        #expect(rows.contains { $0 === kept })
        #expect(Set(rows.map { $0.accessibilityLabel() ?? "" }) == ["Orchids", "Ferns"])
    }
}
