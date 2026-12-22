import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .serialized, .timeLimit(.minutes(5)))
@MainActor
final class ShutWindowKeysTests {
    private var browser: Browser!
    private var window: NSWindow!

    init() {
        addTeardownBlock { self.tearDown() }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        browser = Browser(record: WindowRecord())
        window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1100, height: 700),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
    }

    private func tearDown() {
        ContentView.forget(browser)
        Browsers.forget(browser)
        window.contentView = nil
        window.close()
        browser.closeAll()
        browser = nil
    }

    private func pressCommandT() throws -> Bool {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "t", charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17))
        let hook = try #require(ContentView.keyHooks[ObjectIdentifier(browser)])
        return hook(event) == nil
    }

    private func until(_ seconds: Double = 10, _ condition: () -> Bool) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @Test func aBrowserWhoseWindowIsNotAttachedYetStillTakesKeys() throws {
        browser.tabs.first?.restore(url: URL(string: "about:blank#1")!, title: "One")
        window.contentView = ContentView(browser: browser)
        try #require(browser.window == nil)
        try #require(!browser.isOpen)
        let tabs = browser.tabs.count

        let taken = try pressCommandT()

        #expect(taken)
        #expect(browser.tabs.count == tabs + 1)
    }

    @Test func aWindowClosedAsTheLastOneLeavesItsKeysToTheMenu() async throws {
        browser.tabs.first?.restore(url: URL(string: "about:blank#1")!, title: "One")
        window.contentView = ContentView(browser: browser)
        window.orderFrontRegardless()
        #expect(await until { self.browser.window === self.window })
        Browsers.register(browser)
        Browsers.closing(window)
        try #require(browser.shut)
        let tabs = browser.tabs.count

        let taken = try pressCommandT()

        #expect(!taken)
        #expect(browser.tabs.count == tabs)
    }
}
