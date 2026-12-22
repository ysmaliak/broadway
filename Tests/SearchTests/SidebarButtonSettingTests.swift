import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .serialized, .timeLimit(.minutes(5)))
@MainActor
struct SidebarButtonSettingTests {
    private func door(in helm: HelmView) throws -> DoorView {
        try #require(helm.kitSubviews(of: DoorView.self).first { $0.icon.hasPrefix("sidebar.") })
    }

    private func settle(_ helm: HelmView) async {
        for _ in 0..<5 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
        helm.layoutSubtreeIfNeeded()
    }

    @Test func theButtonIsOnUnlessTurnedOffAndRemembered() {
        let prefs = Shared.prefs
        keepSetting(prefs, \.sideButton, "sidebar.button")
        Store.settings.removeObject(forKey: "sidebar.button")

        let fresh = Preferences().sideButton
        prefs.sideButton = false

        #expect(fresh)
        #expect(Store.settings.object(forKey: "sidebar.button") as? Bool == false)
        #expect(!Preferences().sideButton)
    }

    @Test func settingsFindsAndSetsIt() throws {
        let prefs = Shared.prefs
        keepSetting(prefs, \.sideButton, "sidebar.button")
        prefs.sideButton = true
        let item = try #require(SettingsIndex.item("sidebar.button"))

        let applied = BenchSettings.set("sidebar.button", false, on: prefs)

        #expect(applied)
        #expect(!prefs.sideButton)
        #expect(BenchSettings.values(prefs)["sidebar.button"] as? Bool == false)
        #expect(!item.findOnly && item.kind == .control && item.page == .appearance)
        #expect(item.title == "Sidebar button")
        for words in ["sidebar button", "hide sidebar", "toggle sidebar", "collapse"] {
            #expect(SettingsIndex.find(words).contains { $0.id == "sidebar.button" }, "\(words)")
        }
        #expect(!BenchSettings.set("sidebar.button", "nope", on: prefs))
        #expect(PersonSettings.refusal("sidebar.button", value: "false") == nil)
    }

    @Test func theHelmHidesTheButtonWhenTurnedOffAndShowsItAgain() async throws {
        _ = NSApplication.shared
        let prefs = Shared.prefs
        keepSetting(prefs, \.sideButton, "sidebar.button")
        prefs.sideButton = true
        let browser = Browser(record: WindowRecord())
        let helm = HelmView(browser: browser)
        helm.frame = NSRect(x: 0, y: 0, width: 240, height: 40)
        helm.layoutSubtreeIfNeeded()
        let side = try door(in: helm)
        #expect(!side.isHidden)

        prefs.sideButton = false
        await settle(helm)

        #expect(side.isHidden)

        prefs.sideButton = true
        await settle(helm)

        #expect(!side.isHidden)
    }

    @Test func aNarrowHelmStillHidesTheButtonWhenItIsOn() throws {
        _ = NSApplication.shared
        let prefs = Shared.prefs
        keepSetting(prefs, \.sideButton, "sidebar.button")
        prefs.sideButton = true
        let browser = Browser(record: WindowRecord())
        let helm = HelmView(browser: browser)

        helm.frame = NSRect(x: 0, y: 0, width: 100, height: 40)
        helm.layoutSubtreeIfNeeded()

        #expect(try door(in: helm).isHidden)
    }

    @Test func theDoorsTeachTheKeysAsTheyAreNow() async throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let helm = HelmView(browser: browser)
        helm.frame = NSRect(x: 0, y: 0, width: 240, height: 40)
        helm.layoutSubtreeIfNeeded()
        let side = try door(in: helm)
        let back = try #require(helm.kitSubviews(of: DoorView.self).first { $0.icon == "arrow.left" })
        let before = (side.help, back.help)
        defer {
            ShortcutStore.shared.reset("view.fold")
            ShortcutStore.shared.reset("tabs.back")
        }

        ShortcutStore.shared.assign(KeyCombo("9", option: true, control: true), to: "view.fold")
        ShortcutStore.shared.clear("tabs.back")
        await settle(helm)

        #expect(before.0 == "Hide Sidebar   ⌘S")
        #expect(before.1 == "Back   ⌘[")
        #expect(side.help == "Hide Sidebar   ⌃⌥⌘9")
        #expect(side.toolTip == side.help)
        #expect(back.help == "Back")
        #expect(side.accessibilityLabel() == "Hide Sidebar")
    }

    @Test func aFoldedSidebarsDoorAndColumnMenuSayShowSidebar() async throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let helm = HelmView(browser: browser)
        helm.frame = NSRect(x: 0, y: 0, width: 240, height: 40)
        helm.layoutSubtreeIfNeeded()
        let side = try door(in: helm)
        let docked = PlusMenu.column(for: browser).items.map(\.title)

        browser.folded = true
        await settle(helm)

        #expect(docked.contains("Hide Sidebar"))
        #expect(side.help.hasPrefix("Show Sidebar"))
        #expect(side.accessibilityLabel() == "Show Sidebar")
        #expect(PlusMenu.column(for: browser).items.map(\.title).contains("Show Sidebar"))
        #expect(!PlusMenu.column(for: browser).items.map(\.title).contains("Hide Sidebar"))
    }
}
