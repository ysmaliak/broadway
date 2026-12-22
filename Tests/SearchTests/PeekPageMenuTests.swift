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
        let owner = peek.web.owner()

        #expect(owner?.0 === browser)
        #expect(owner?.1 === peek)
    }

    @Test func aPageInARowStillAnswersWithItsTab() {
        let tab = browser.open(URL(string: "about:blank")!, foreground: true)

        let owner = tab.web.owner()

        #expect(owner?.0 === browser)
        #expect(owner?.1 === tab)
    }

    @Test func copyLinkToHighlightWithNothingSelectedSaysSoAndCopiesNothing() async throws {
        let server = try LocalPageServer(["/plain": .init(type: "text/html", body: "<!doctype html><title>Plain</title><p>Some words here</p>")])
        servers.append(server)
        let tab = browser.open(server.url("/plain"), foreground: true)
        let end = Date().addingTimeInterval(20)
        while Date() < end, tab.committed?.path() != "/plain" || tab.loading { try? await Task.sleep(for: .milliseconds(20)) }
        try #require(tab.committed?.path() == "/plain")
        LinkCopy.board.clearContents()
        LinkCopy.board.setString("kept", forType: .string)

        browser.copyLinkToHighlight(tab)
        while Date() < end, browser.announcement == nil { try? await Task.sleep(for: .milliseconds(20)) }

        #expect(browser.announcement == "Select some text first")
        #expect(LinkCopy.board.string(forType: .string) == "kept")
    }
}
