import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
struct VideoSpotSessionTests {
    private let page = URL(string: "https://example.com/film")!

    private func spot(_ time: Double) -> VideoSpot {
        VideoSpot(url: VideoSpot.page(page) ?? "", time: time, duration: 600, src: "", score: 1,
                  seen: Date(timeIntervalSince1970: 1_000_000 + time))
    }

    private func browserOnTheFilm() async throws -> (Browser, Tab) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let browser = Browser(record: WindowRecord())
        let tab = try #require(browser.tabs.first)
        tab.restore(url: page, title: "Film")
        try await Task.sleep(for: .milliseconds(1500))
        try #require(!browser.remembering)
        return (browser, tab)
    }

    @Test func aPlayingVideosPlaceAsksForOneSlowWriteAndNoQuickOne() async throws {
        let (browser, tab) = try await browserOnTheFilm()
        defer { browser.closeAll() }

        for report in 1...10 { tab.videoSpot = spot(Double(report) * 2) }

        #expect(browser.rememberingSpot)
        #expect(!browser.remembering)
    }

    @Test func leavingStillWritesTheLastPlaceOfAVideo() async throws {
        let (browser, tab) = try await browserOnTheFilm()
        defer { browser.closeAll() }
        for report in 1...10 { tab.videoSpot = spot(Double(report) * 2) }

        browser.flushSession()

        let saved = browser.readRow(browser.spaceID).tabs.first { $0.url == page.absoluteString }
        #expect(saved?.video?.time == 20)
    }
}
