import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
final class RecoveryTests {
    private var browser: Browser!

    init() {
        addTeardownBlock { self.tearDown() }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        browser = Browser(record: WindowRecord())
    }

    private func tearDown() {
        browser?.closeAll()
        browser = nil
    }

    private func tab() -> Tab {
        let made = browser.makeTab()
        browser.showRow([made], active: made.id)
        return made
    }

    private func until(_ done: @escaping () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(5)
        while Date() < end {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return done()
    }

    @Test func aDelayedWakeCannotReplaceANewDestination() async throws {
        let server = try LocalPageServer([
            "/one": .init(type: "text/html", body: "<!doctype html><title>One</title>"),
            "/two": .init(type: "text/html", body: "<!doctype html><title>Two</title>"),
        ])
        defer { server.stop() }
        let tab = tab()
        let one = server.url("/one")
        let two = server.url("/two")
        tab.restore(url: one, title: "One")
        #expect(tab.wake())

        tab.go(to: two)

        #expect(await until { tab.built?.url == two && !tab.loading })
        try await Task.sleep(for: .seconds(1.7))
        #expect(tab.address == two)
        #expect(tab.built?.url == two)
    }

    @Test func restingDuringWakeDoesNotRebuildThePage() async throws {
        let server = try LocalPageServer([
            "/rest": .init(type: "text/html", body: "<!doctype html><title>Rest</title>"),
        ])
        defer { server.stop() }
        let tab = tab()
        let rest = server.url("/rest")
        tab.restore(url: rest, title: "Rest")
        #expect(tab.wake())

        tab.rest()

        #expect(tab.asleep)
        #expect(tab.built == nil)
        try await Task.sleep(for: .seconds(1.7))
        #expect(tab.built == nil)
        #expect(!server.requests.contains("/rest"))
    }

    @Test func failedRetryKeepsTheDestinationAndStartsAGet() async throws {
        let server = try LocalPageServer([
            "/submit": .init(type: "text/html", body: "<!doctype html><title>Submit</title>"),
        ])
        defer { server.stop() }
        let tab = tab()
        let destination = server.url("/submit")
        tab.restore(url: destination, title: "Submit")
        #expect(tab.wake())
        tab.showFailure(TroubleKind.other.message, at: destination)

        #expect(tab.retryFailedLoad())
        #expect(tab.failure == nil)
        #expect(tab.address == destination)
        #expect(await until { server.methods.contains("GET /submit") })
        #expect(!server.methods.contains("POST /submit"))
    }

    @Test func deliberatelyRestingAfterAFailureIsNotStillFailed() {
        let tab = tab()
        let destination = URL(string: "https://failed.example/form")!
        tab.restore(url: destination, title: "Form")
        tab.failure = TroubleKind.offline.message

        tab.rest()

        #expect(tab.asleep)
        #expect(tab.failure == nil)
        #expect(tab.address == destination)
    }
}
