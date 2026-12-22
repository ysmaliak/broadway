import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .serialized, .timeLimit(.minutes(5)))
@MainActor
final class FloatSpaceTests {
    private var browser: Browser!
    private var saved: (spaces: Bool, stacked: Bool, floats: Bool) = (false, false, false)

    init() {
        addTeardownBlock { await self.tearDown() }
        _ = NSApplication.shared
        browser = Browser(record: WindowRecord())
        saved = (browser.prefs.usesSpaces, browser.prefs.stackedSpaces, browser.prefs.floatsOnLeave)
        browser.prefs.usesSpaces = true
        browser.prefs.stackedSpaces = false
        browser.prefs.floatsOnLeave = false
        Float.benchAway = NSPoint(x: -20_000, y: -20_000)
    }

    private func tearDown() async {
        if browser.floater.showing { browser.floater.drop() }
        Float.benchAway = nil
        for space in browser.spaces where space.id != Space.firstID && space.name == "Garden" { browser.deleteSpace(space.id) }
        browser.prefs.usesSpaces = saved.spaces
        browser.prefs.stackedSpaces = saved.stacked
        browser.prefs.floatsOnLeave = saved.floats
        browser.closeAll()
        browser = nil
    }

    private func floatingInItsOwnSpace() throws -> (space: UUID, tab: Tab) {
        browser.addSpace(named: "Garden")
        let space = browser.spaceID
        try #require(space != Space.firstID)
        let tab = browser.benchOpen(URL(string: "https://example.com/film")!)
        browser.benchFloat(tab)
        browser.floater.lift(NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 247)))
        return (space, tab)
    }

    @Test func deletingASpaceLandsItsFloatingVideo() throws {
        let made = try floatingInItsOwnSpace()
        browser.switchSpace(to: Space.firstID)
        let parkedWhileOut = browser.floating == made.tab.id && browser.floater.showing

        browser.deleteSpace(made.space)

        #expect(parkedWhileOut)
        #expect(browser.floating == nil)
        #expect(!browser.floater.showing)
        #expect(!made.tab.floating)
    }

    @Test func deletingTheSpaceOnScreenLandsItsFloatingVideo() throws {
        let made = try floatingInItsOwnSpace()

        browser.deleteSpace(made.space)

        #expect(browser.spaceID == Space.firstID)
        #expect(browser.floating == nil)
        #expect(!browser.floater.showing)
    }

    @Test func turningSpacesOffLandsAFloatingVideoOfAParkedSpace() throws {
        let made = try floatingInItsOwnSpace()
        browser.switchSpace(to: Space.firstID)

        browser.leaveSpaces()

        #expect(browser.floating == nil)
        #expect(!browser.floater.showing)
        #expect(!made.tab.floating)
    }

    @Test func aSpaceDeletedInAnotherWindowLandsItsFloatingVideoHere() throws {
        let made = try floatingInItsOwnSpace()
        browser.switchSpace(to: Space.firstID)

        browser.forget(space: made.space)

        #expect(browser.floating == nil)
        #expect(!browser.floater.showing)
    }

    @Test func landingAVideoWhoseTabIsGoneClearsTheBookkeeping() throws {
        let made = try floatingInItsOwnSpace()
        browser.switchSpace(to: Space.firstID)
        browser.parked[made.space] = nil
        made.tab.close()

        browser.land()

        #expect(browser.floating == nil)
    }
}
