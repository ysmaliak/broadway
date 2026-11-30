import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .serialized, .timeLimit(.minutes(5)))
@MainActor
struct SpaceTitleSettingTests {
    @Test func theSpaceNameIsOnUnlessTurnedOffAndRemembered() {
        let prefs = Shared.prefs
        keepSetting(prefs, \.spaceTitle, "sidebar.spaceTitle")
        Store.settings.removeObject(forKey: "sidebar.spaceTitle")

        let fresh = Preferences().spaceTitle
        prefs.spaceTitle = false

        #expect(fresh)
        #expect(Store.settings.object(forKey: "sidebar.spaceTitle") as? Bool == false)
        #expect(!Preferences().spaceTitle)
    }

    @Test func settingsFindsAndSetsIt() throws {
        let prefs = Shared.prefs
        keepSetting(prefs, \.spaceTitle, "sidebar.spaceTitle")
        prefs.spaceTitle = true
        let item = try #require(SettingsIndex.item("sidebar.spaceTitle"))

        let applied = BenchSettings.set("sidebar.spaceTitle", false, on: prefs)

        #expect(applied)
        #expect(!prefs.spaceTitle)
        #expect(BenchSettings.values(prefs)["sidebar.spaceTitle"] as? Bool == false)
        #expect(!item.findOnly && item.kind == .control && item.page == .appearance)
        #expect(item.title == "Space name")
        #expect(item.detail == "The space's icon and name at the top of the sidebar")
        #expect(SettingsIndex.items(in: "sidebar").map(\.id) == ["sidebar.button", "sidebar.spaceTitle", "sidebar.selected"])
        for words in ["space name", "space title", "profile", "space icon", "hide space", "top of sidebar"] {
            #expect(SettingsIndex.find(words).contains { $0.id == "sidebar.spaceTitle" }, "\(words)")
        }
        #expect(!BenchSettings.set("sidebar.spaceTitle", "nope", on: prefs))
        #expect(PersonSettings.refusal("sidebar.spaceTitle", value: "false") == nil)
        #expect(SettingsStageMap.claim("sidebar.spaceTitle") == .spot(.top))
    }

    @Test func theColumnDropsTheTitleAndMovesUpWhenTurnedOff() async throws {
        _ = NSApplication.shared
        let prefs = Shared.prefs
        keepSetting(prefs, \.spaceTitle, "sidebar.spaceTitle")
        keepSetting(prefs, \.stackedSpaces, Preferences.stackedKey)
        prefs.spaceTitle = true
        prefs.stackedSpaces = false
        let browser = Browser(record: WindowRecord())
        browser.leaveFiles()
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: prefs.columnWidth, height: 700), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        browser.window = window
        let column = SideColumnView(browser: browser)
        window.contentView = column
        window.orderFrontRegardless()
        defer {
            window.contentView = nil
            window.close()
            browser.closeAll()
        }
        func settle() async {
            for _ in 0..<5 { await Task.yield() }
            try? await Task.sleep(for: .milliseconds(30))
            column.layoutSubtreeIfNeeded()
        }
        func top() throws -> (shown: Bool, address: CGFloat) {
            let titles = try #require(column.kitSubviews(of: SpaceTitlesView.self).first)
            let address = try #require(column.kitSubviews(of: SideAddressView.self).first)
            return (!titles.isHiddenOrHasHiddenAncestor, address.frame.minY)
        }
        await settle()
        let before = try top()

        prefs.spaceTitle = false
        await settle()
        let off = try top()

        prefs.spaceTitle = true
        await settle()
        let back = try top()

        #expect(before.shown)
        #expect(!off.shown)
        #expect(abs(before.address - off.address - SpaceTitleSize.room) < 0.5)
        #expect(back.shown && back.address == before.address)
    }
}
