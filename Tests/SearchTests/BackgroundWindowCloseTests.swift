import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
struct BackgroundWindowCloseTests {
    private final class CountingWindow: NSWindow {
        var closes = 0
        override func performClose(_ sender: Any?) { closes += 1 }
    }

    @Test func closingTheLastEmptyTabOfAWindowClosesThatWindowNotTheKeyOne() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let browser = Browser(record: WindowRecord())
        let window = CountingWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 400, height: 300),
                                    styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer {
            browser.window = nil
            browser.closeAll()
        }
        browser.window = window
        let blank = try! #require(browser.tabs.first)
        #expect(browser.tabs.count == 1)
        #expect(blank.isBlank)

        browser.close(blank)

        #expect(window.closes == 1)
    }

    @Test func closingTheSceneWindowBesideAnotherLeavesOneOwnerOfTheSessionFiles() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        SceneSlot.shared.refresh()
        let scene = SceneSlot.shared.browser
        try #require(scene.usesFiles)
        scene.open(URL(string: "https://one.example/")!, foreground: true)
        scene.open(URL(string: "https://two.example/")!, foreground: true)
        let other = Browser(record: WindowRecord())
        let windows = [scene, other].map { browser in
            let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 400, height: 300),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            browser.window = window
            Browsers.register(browser)
            return window
        }
        addTeardownBlock {
            Browsers.forget(scene)
            Browsers.forget(other)
            other.closeAll()
            SceneSlot.shared.browser.closeAll()
            for window in windows { window.close() }
        }

        Browsers.closing(windows[0])

        let spare = SceneSlot.shared.browser
        #expect(spare !== scene)
        #expect(!spare.usesFiles)
        #expect(spare.tabs.count == 1)
        #expect(spare.tabs.first?.isBlank == true)
        #expect(other.usesFiles)
        #expect((Browsers.all + [spare]).filter { $0.usesFiles && !$0.keepsNothing }.count == 1)
    }
}
