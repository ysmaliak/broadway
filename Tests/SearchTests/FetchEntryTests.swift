import AppKit
import Foundation
import WebKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
struct FetchEntryTests {
    init() async throws {        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
    }

    @Test func failedResumeDataAllowsResumeWithoutOriginalRequest() async throws {
        let webView = makeWebView()
        let entry = FetchEntry(name: "archive.zip", request: nil, webView: webView)
        entry.failed(NSError(domain: "DownloadFixture", code: 1), resumeData: Data([1, 2, 3]))

        #expect(entry.state == .failed)
        #expect(entry.canResume)
        #expect(!entry.canRetry)
        #expect(try #require(Fetches().beginResume(entry)?.resumeData) == Data([1, 2, 3]))
    }

    @Test func pauseWithoutResumeDataBecomesRetryableWithVisibleReason() async throws {
        let webView = makeWebView()
        let request = URLRequest(url: URL(string: "https://example.test/archive.zip")!)
        let entry = FetchEntry(name: "archive.zip", request: request, webView: webView)

        entry.stopped(.pause, data: nil)

        #expect(entry.state == .failed)
        #expect(!entry.canResume)
        #expect(entry.canRetry)
        #expect(try #require(entry.errorDescription).contains("doesn't support pausing this download"))
    }

    @Test func beginResumeRejectsDuplicateActionWhileWebKitStarts() async throws {
        let webView = makeWebView()
        let entry = FetchEntry(name: "archive.zip", request: nil, webView: webView)
        entry.failed(NSError(domain: "DownloadFixture", code: 1), resumeData: Data([1]))
        let fetches = Fetches()

        let first = try #require(fetches.beginResume(entry))

        #expect(fetches.accepts(first))
        #expect(fetches.beginResume(entry) == nil)
    }

    @Test func removingPendingStartInvalidatesItsCallback() async throws {
        let webView = makeWebView()
        let request = URLRequest(url: URL(string: "https://example.test/archive.zip")!)
        let entry = FetchEntry(name: "archive.zip", request: request, webView: webView)
        entry.failed(NSError(domain: "DownloadFixture", code: 1), resumeData: nil)
        let fetches = Fetches()
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("retry.zip")
        let start = try #require(fetches.beginRetry(entry, destination: { target }))

        #expect(fetches.accepts(start))
        fetches.removeStarting(entry)

        #expect(!fetches.accepts(start))
        #expect(entry.request == nil)
        #expect(entry.webView == nil)
    }

    @Test func aFailureOfOneSentenceIsShownWithoutItsFullStop() {
        let entry = FetchEntry(name: "archive.zip", request: nil, webView: nil)
        entry.failed(said("The network connection was lost."), resumeData: nil)

        #expect(entry.errorDescription == "The network connection was lost")
    }

    @Test func aFailureOfSeveralSentencesKeepsItsLastFullStop() {
        let entry = FetchEntry(name: "archive.zip", request: nil, webView: nil)
        entry.failed(said("The disk is full. Free some space and try again."), resumeData: nil)

        #expect(entry.errorDescription == "The disk is full. Free some space and try again.")
    }

    @Test func aHundredProgressChangesInOnePaceWindowMeasureOnceMore() {
        var pace = FetchPace()
        pace.measured(at: 10)

        let steps = (1...100).map { pace.tick(at: 10 + Double($0) * 0.0005) }

        #expect(steps.filter { $0 != .nothing }.count == 1)
        #expect(abs(wait(steps[0]) - (FetchPace.gap - 0.0005)) < 0.000_001)
    }

    @Test func aProgressChangeAfterThePaceWindowMeasuresAtOnce() {
        var pace = FetchPace()
        let first = pace.tick(at: 10)
        pace.measured(at: 10)

        let late = pace.tick(at: 10 + FetchPace.gap)

        #expect(first == .now)
        #expect(late == .now)
    }

    @Test func theLastProgressChangeIsMeasuredAfterTheWait() {
        var pace = FetchPace()
        pace.measured(at: 10)
        _ = pace.tick(at: 10.01)
        pace.fired()
        pace.measured(at: 10.1)

        #expect(abs(wait(pace.tick(at: 10.12)) - (FetchPace.gap - 0.02)) < 0.000_001)
    }

    @Test func aDownloadThatHasNotClaimedItsFileIsMeasuredAtOnce() {
        var pace = FetchPace()
        pace.measured(at: 10)

        #expect(pace.tick(at: 10.01, urgent: true) == .now)
    }

    @Test func recordingTheSameProgressTellsNoObserver() {
        let entry = FetchEntry(name: "archive.zip", request: nil, webView: nil)
        let progress = Progress(totalUnitCount: 100)
        progress.completedUnitCount = 40
        entry.record(progress, trackFile: false)
        let told = Told()
        withObservationTracking {
            _ = (entry.completedBytes, entry.totalBytes, entry.fraction)
        } onChange: {
            told.yes = true
        }

        entry.record(progress, trackFile: false)

        #expect(!told.yes)
        #expect(entry.fraction == 0.4)
    }

    private final class Told: @unchecked Sendable {
        var yes = false
    }

    private func wait(_ step: FetchPace.Step) -> TimeInterval {
        if case .later(let wait) = step { return wait }
        return -1
    }

    private func said(_ words: String) -> NSError {
        NSError(domain: "DownloadFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: words])
    }

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: configuration)
    }
}
