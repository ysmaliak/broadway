import AppKit
import Foundation
import Security
import Testing
import WebKit
@testable import Search

@Suite("Certificate check", .sharedWorld, .serialized, .timeLimit(.minutes(5)))
@MainActor
final class CertificateCheckTests {
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private let held = DispatchSemaphore(value: 0)
        private var main: Bool?

        var ranOnMain: Bool? {
            lock.lock()
            defer { lock.unlock() }
            return main
        }

        func wait() {
            lock.lock()
            main = Thread.isMainThread
            lock.unlock()
            held.wait()
        }

        func open() { held.signal() }
    }

    let folder: URL
    let kept: CertificateExceptions
    let host = "router.example.org"

    init() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        folder = Store.file("certificate-check-\(UUID().uuidString.prefix(8))")
        kept = CertificateTrust.book
        CertificateTrust.book = CertificateExceptions(folder: folder)
        let continues = Dialogs.continuesInTest
        addTeardownBlock { [kept, folder] in
            CertificateTrust.book = kept
            Dialogs.continuesInTest = continues
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func page(_ browser: Browser) -> Search.Tab {
        let tab = Search.Tab()
        browser.prepare(tab)
        browser.insert(tab, at: browser.tabs.count)
        browser.select(tab)
        _ = tab.web
        tab.hold(URL(string: "https://\(host)/")!)
        return tab
    }

    private func settled(_ outcomes: @MainActor () -> Int) async {
        let end = Date().addingTimeInterval(10)
        while outcomes() == 0, Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(100))
    }

    private func untrusted(_ gate: Gate) -> @Sendable () -> CertificateVerdict {
        {
            gate.wait()
            return CertificateVerdict(trusted: false, problem: Int(errSecCertificateExpired), chain: ["aa11", "bb22"])
        }
    }

    @Test func theCheckRunsOffTheMainThreadAndAnswersOnceItIsDone() async {
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = page(browser)
        let gate = Gate()
        var outcomes: [CertificateTrust.Outcome] = []

        browser.answerTrust(tab.web, host: host, port: 443, verdict: {
            gate.wait()
            return CertificateVerdict(trusted: true, problem: nil, chain: [])
        }) { outcomes.append($0) }
        try? await Task.sleep(for: .milliseconds(100))
        let early = outcomes
        gate.open()
        await settled { outcomes.count }

        #expect(early.isEmpty)
        #expect(gate.ranOnMain == false)
        #expect(outcomes == [.system])
    }

    @Test func anUntrustedPageIsStillAskedAboutAndGoBackRefuses() async {
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = page(browser)
        let gate = Gate()
        var outcomes: [CertificateTrust.Outcome] = []
        let before = Dialogs.askedInTest.count
        Dialogs.continuesInTest = false

        browser.answerTrust(tab.web, host: host, port: 443, verdict: untrusted(gate)) { outcomes.append($0) }
        gate.open()
        await settled { outcomes.count }

        #expect(outcomes == [.refuse])
        #expect(Dialogs.askedInTest.dropFirst(before) == ["This connection isn't private"])
    }

    @Test func continueAnywayStillLetsAnUntrustedPageThrough() async {
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = page(browser)
        let gate = Gate()
        var outcomes: [CertificateTrust.Outcome] = []
        Dialogs.continuesInTest = true

        browser.answerTrust(tab.web, host: host, port: 443, verdict: untrusted(gate)) { outcomes.append($0) }
        gate.open()
        await settled { outcomes.count }

        #expect(outcomes == [.pass])
    }

    @Test func somethingThePageLoadsFromAnotherHostIsNotAskedAbout() async {
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = page(browser)
        let gate = Gate()
        var outcomes: [CertificateTrust.Outcome] = []
        let before = Dialogs.askedInTest.count

        browser.answerTrust(tab.web, host: "cdn.example.net", port: 443, verdict: untrusted(gate)) { outcomes.append($0) }
        gate.open()
        await settled { outcomes.count }

        #expect(outcomes == [.system])
        #expect(Dialogs.askedInTest.count == before)
    }

    @Test func aTabClosedDuringTheCheckIsAnsweredOnceWithoutAQuestion() async {
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = page(browser)
        let view = tab.web
        let gate = Gate()
        var outcomes: [CertificateTrust.Outcome] = []
        let before = Dialogs.askedInTest.count
        Dialogs.continuesInTest = true

        browser.answerTrust(view, host: host, port: 443, verdict: untrusted(gate)) { outcomes.append($0) }
        browser.close(tab)
        gate.open()
        await settled { outcomes.count }

        #expect(outcomes == [.system])
        #expect(Dialogs.askedInTest.count == before)
    }

    @Test func aTabThatMovedToAnotherSiteDuringTheCheckIsAnsweredOnceWithoutAQuestion() async {
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = page(browser)
        let gate = Gate()
        var outcomes: [CertificateTrust.Outcome] = []
        let before = Dialogs.askedInTest.count
        Dialogs.continuesInTest = true

        browser.answerTrust(tab.web, host: host, port: 443, verdict: untrusted(gate)) { outcomes.append($0) }
        tab.hold(URL(string: "https://elsewhere.example.com/")!)
        gate.open()
        await settled { outcomes.count }

        #expect(outcomes == [.system])
        #expect(Dialogs.askedInTest.count == before)
    }

    @Test func aTabThatCameToTheHostDuringTheCheckIsNotTakenForItsPage() async {
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = page(browser)
        let gate = Gate()
        var outcomes: [CertificateTrust.Outcome] = []
        let before = Dialogs.askedInTest.count
        Dialogs.continuesInTest = true

        browser.answerTrust(tab.web, host: "cdn.example.net", port: 443, verdict: untrusted(gate)) { outcomes.append($0) }
        tab.hold(URL(string: "https://cdn.example.net/")!)
        gate.open()
        await settled { outcomes.count }

        #expect(outcomes == [.system])
        #expect(Dialogs.askedInTest.count == before)
    }
}
