import AppKit
import Foundation
import WebKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
final class SignInWaitTests {
    private var holding: [NSObject] = []

    init() {
        addTeardownBlock { self.tearDown() }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
    }

    private func tearDown() {
        holding = []
    }

    private let login = URL(string: "https://id.example.test/login")!

    private let withBox = """
    <form onsubmit="return false">
      <input type="text" name="username" id="user">
      <input type="password" name="password" id="pass">
      <button type="submit">Sign in</button>
    </form>
    """

    private let withoutBox = "<p>Welcome back</p>"

    private func tab() -> (Tab, Offers) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let tab = Tab(shy: false, configuration: configuration)
        let offers = Offers()
        tab.web.frame = NSRect(x: 0, y: 0, width: 1000, height: 800)
        tab.onCredentials = { _, host, user, _, _, _ in offers.heard.append("\(user) at \(host)") }
        holding += [tab.web, offers]
        return (tab, offers)
    }

    private func show(_ body: String, at address: URL, in tab: Tab) async throws {
        let loaded = Loaded()
        holding.append(loaded)
        tab.web.navigationDelegate = loaded
        tab.web.loadHTMLString("<!doctype html><html><body>\(body)</body></html>", baseURL: address)
        try await loaded.wait()
        tab.setAddressOptimistically(address)
        tab.didCommit()
    }

    private func settled(_ tab: Tab) async {
        tab.settleSignIn()
        await withCheckedContinuation { continuation in
            tab.web.evaluateInSearch("1") { _ in continuation.resume() }
        }
        await Task.yield()
    }

    @Test func aSignInThatTookIsOfferedOnThePageAfterIt() async throws {
        let (tab, offers) = tab()
        try await show(withBox, at: login, in: tab)
        tab.sentSignIn(user: "pat", password: "sa-made-up-1")

        try await show(withoutBox, at: URL(string: "https://id.example.test/home")!, in: tab)
        await settled(tab)

        #expect(offers.heard == ["pat at id.example.test"])
        #expect(!tab.awaitsSignIn)
    }

    @Test func aSignInFormShownAgainAtItsOwnAddressEndsTheWait() async throws {
        let (tab, offers) = tab()
        try await show(withBox, at: login, in: tab)
        tab.sentSignIn(user: "pat", password: "sa-made-up-1")

        try await show(withBox, at: URL(string: "https://id.example.test/login?error=1")!, in: tab)
        await settled(tab)

        #expect(!tab.awaitsSignIn)
        #expect(offers.heard.isEmpty)
    }

    @Test func aRefusedPasswordIsNotOfferedOnThePageGoneToNext() async throws {
        let (tab, offers) = tab()
        try await show(withBox, at: login, in: tab)
        tab.sentSignIn(user: "pat", password: "sa-made-up-1")
        try await show(withBox, at: login, in: tab)
        await settled(tab)

        try await show(withoutBox, at: URL(string: "https://id.example.test/forgot")!, in: tab)
        await settled(tab)

        #expect(offers.heard.isEmpty)
    }

    @Test func aFormStillOnItsFirstDocumentKeepsWaiting() async throws {
        let (tab, offers) = tab()
        try await show(withBox, at: login, in: tab)
        tab.sentSignIn(user: "pat", password: "sa-made-up-1")

        await settled(tab)

        #expect(tab.awaitsSignIn)
        #expect(offers.heard.isEmpty)
    }

    @Test func aFormShownAgainAtAnotherAddressKeepsWaiting() async throws {
        let (tab, offers) = tab()
        try await show(withBox, at: login, in: tab)
        tab.sentSignIn(user: "pat", password: "sa-made-up-1")

        try await show(withBox, at: URL(string: "https://id.example.test/second-step")!, in: tab)
        await settled(tab)

        #expect(tab.awaitsSignIn)
        #expect(offers.heard.isEmpty)
    }

    @Test func aLinkThePersonClickedEndsTheWaitSoNothingIsOfferedAfterIt() async throws {
        let (tab, offers) = tab()
        try await show(withBox, at: login, in: tab)
        tab.sentSignIn(user: "pat", password: "sa-made-up-1")
        let forgot = URL(string: "https://id.example.test/forgot")!

        tab.leaving(.linkActivated, to: forgot)
        try await show(withoutBox, at: forgot, in: tab)
        await settled(tab)

        #expect(offers.heard.isEmpty)
    }

    @Test func aFormSentByThePageDoesNotEndTheWait() async throws {
        let (tab, _) = tab()
        try await show(withBox, at: login, in: tab)
        tab.sentSignIn(user: "pat", password: "sa-made-up-1")

        tab.leaving(.formSubmitted, to: URL(string: "https://id.example.test/session")!)
        tab.leaving(.other, to: URL(string: "https://id.example.test/home")!)

        #expect(tab.awaitsSignIn)
    }

    @Test func leavingByALinkAReloadOrBackEndsTheWaitAndAFormOrThePageItselfDoesNot() {
        let home = URL(string: "https://id.example.test/home")!

        #expect(SignInWait.ends(.linkActivated, from: login, to: home))
        #expect(SignInWait.ends(.reload, from: login, to: login))
        #expect(SignInWait.ends(.backForward, from: login, to: home))
        #expect(!SignInWait.ends(.formSubmitted, from: login, to: home))
        #expect(!SignInWait.ends(.formResubmitted, from: login, to: home))
        #expect(!SignInWait.ends(.other, from: login, to: home))
    }

    @Test func aLinkToAPlaceOnTheSamePageDoesNotEndTheWait() {
        #expect(!SignInWait.ends(.linkActivated, from: login, to: URL(string: "https://id.example.test/login#")!))
        #expect(!SignInWait.ends(.linkActivated, from: login, to: URL(string: "javascript:void(0)")!))
    }

    @Test func theSameAddressWithAnotherQueryIsTheSamePlace() {
        #expect(SignInWait.samePlace(login, URL(string: "https://ID.example.test/login?error=1#top")!))
        #expect(!SignInWait.samePlace(login, URL(string: "https://id.example.test/login/second")!))
        #expect(!SignInWait.samePlace(login, URL(string: "https://other.example.test/login")!))
        #expect(!SignInWait.samePlace(login, nil))
    }

    private final class Offers: NSObject {
        var heard: [String] = []
    }

    private final class Loaded: NSObject, WKNavigationDelegate {
        private var continuation: CheckedContinuation<Void, Error>?
        private var done = false

        func wait() async throws {
            if done { return }
            try await withCheckedThrowingContinuation { self.continuation = $0 }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            done = true
            continuation?.resume()
            continuation = nil
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            done = true
            continuation?.resume(throwing: error)
            continuation = nil
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            done = true
            continuation?.resume(throwing: error)
            continuation = nil
        }
    }
}
