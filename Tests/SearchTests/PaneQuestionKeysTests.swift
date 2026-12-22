import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .serialized, .timeLimit(.minutes(5)))
@MainActor
final class PaneQuestionKeysTests {
    private var browser: Browser!
    private var window: NSWindow!
    private var server: LocalPageServer!
    private var saved = true
    private var replies: [(Bool, String?)] = []

    init() async throws {
        addTeardownBlock { await self.tearDown() }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        server = try LocalPageServer(["/page": .init(type: "text/html", body: "<!doctype html><title>Page</title><p>page</p>")])
        browser = Browser(record: WindowRecord())
        browser.closeAll()
        saved = browser.prefs.splitView
        browser.prefs.splitView = true
        window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1100, height: 700),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = ContentView(browser: browser)
        window.orderFrontRegardless()
    }

    private func tearDown() async {
        browser.dropQuestions()
        browser.prefs.splitView = saved
        ContentView.forget(browser)
        window.contentView = nil
        window.close()
        browser.closeAll()
        browser = nil
        server.stop()
        server = nil
    }

    private func until(_ seconds: Double = 10, _ condition: () -> Bool) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func askedInTheFocusedPane(_ kind: PaneQuestion.Kind) async throws -> Tab {
        let tab = browser.open(server.url("/page"), foreground: true)
        #expect(await until { tab.web.window === self.window && tab.committed != nil })
        browser.startSplit()
        browser.focusPane(tab)
        try #require(browser.activeSplit?.contains(tab.id) == true)
        try #require(browser.activeID == tab.id)
        window.makeFirstResponder(tab.web)
        let question = PaneQuestion(tab: tab.id, host: "example.com", message: "Go on?", kind: kind) { [weak self] ok, text in
            self?.replies.append((ok, text))
        }
        browser.paneQuestions.append(question)
        #expect(await until { question.keys != nil })
        try await Task.sleep(for: .milliseconds(700))
        return tab
    }

    private func press(_ keyCode: UInt16, _ characters: String) throws -> Bool {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        return ContentView.keyHooks[ObjectIdentifier(browser)]?(event) == nil
    }

    @Test func returnAnswersAConfirmInTheFocusedPaneWithOK() async throws {
        _ = try await askedInTheFocusedPane(.confirm)

        let taken = try press(36, "\r")

        #expect(taken)
        #expect(replies.count == 1)
        #expect(replies.first?.0 == true)
        #expect(browser.paneQuestions.isEmpty)
    }

    @Test func escapeAnswersAConfirmInTheFocusedPaneWithCancel() async throws {
        _ = try await askedInTheFocusedPane(.confirm)

        let taken = try press(53, "\u{1B}")

        #expect(taken)
        #expect(replies.count == 1)
        #expect(replies.first?.0 == false)
        #expect(browser.paneQuestions.isEmpty)
    }

    @Test func returnInThePromptsFieldAnswersWithItsText() async throws {
        let tab = try await askedInTheFocusedPane(.prompt("given"))
        #expect(await until { self.window.firstResponder !== tab.web && self.window.firstResponder is NSTextView })

        let taken = try press(36, "\r")

        #expect(taken)
        #expect(replies.first?.0 == true)
        #expect(replies.first?.1 == "given")
        #expect(window.firstResponder === tab.web)
    }

    @Test func returnInTheAddressFieldDoesNotAnswerTheQuestion() async throws {
        _ = try await askedInTheFocusedPane(.confirm)
        browser.edit()
        #expect(await until { self.window.firstResponder is NSTextView })

        _ = try press(36, "\r")

        #expect(replies.isEmpty)
        #expect(browser.paneQuestions.count == 1)
    }
}
