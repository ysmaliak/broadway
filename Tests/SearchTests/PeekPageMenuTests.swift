import AppKit
import WebKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
final class PeekPageMenuTests {
    private var browser: Browser!
    private var servers: [LocalPageServer] = []

    init() {
        addTeardownBlock { self.tearDown() }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        browser = Browser(record: WindowRecord())
        Browsers.register(browser)
    }

    private func tearDown() {
        servers.forEach { $0.stop() }
        browser?.closePeek()
        if let browser { Browsers.forget(browser) }
        browser?.closeAll()
        browser = nil
    }

    @Test func aPeeksPageAnswersWithItsBrowserAndItsOwnTab() throws {
        let server = try LocalPageServer(["/peeked": .init(type: "text/html", body: "<!doctype html><title>Peeked</title><p>Here</p>")])
        servers.append(server)
        let from = browser.open(URL(string: "about:blank")!, foreground: true)

        browser.peek(server.url("/peeked"), from: from)
        let peek = try #require(browser.peekTab)
        let owner = try #require(peek.built).owner()

        #expect(owner?.0 === browser)
        #expect(owner?.1 === peek)
    }

    @Test func aPageInARowStillAnswersWithItsTab() throws {
        let tab = browser.open(URL(string: "about:blank")!, foreground: true)

        let owner = try #require(tab.built).owner()

        #expect(owner?.0 === browser)
        #expect(owner?.1 === tab)
    }
}
