import AppKit
import Testing
import WebKit
@testable import Search

@MainActor
@Suite("Private windows", .sharedWorld, .timeLimit(.minutes(5)))
struct PrivateWindowTests {
    init() {
        setenv("SEARCH_PROBE", "private-window-\(getpid())", 1)
        _ = NSApplication.shared
    }

    private func quiet() -> Browser {
        Browser(record: WindowRecord(), privateStore: .nonPersistent())
    }

    @Test func twoFingersAcrossThePrivateColumnDoNotSwitchSpaces() {
        let browser = quiet()
        defer { browser.closeAll() }
        let swipe = SpaceSwipe.shared
        swipe.start(for: browser)

        let taken = swipe.take(SpaceSwipe.Scroll(phase: .began, dx: 40), over: true)
        let followed = swipe.take(SpaceSwipe.Scroll(phase: .changed, dx: 80), over: true)
        swipe.began()
        let driven = swipe.moved(dx: 120, dy: 0)
        swipe.ended(cancelled: true)

        #expect(!taken && !followed && !driven)
        #expect(browser.spaceNext == nil)
        #expect(!browser.spaceMotion.moving)
    }

    @Test func everyTabSharesTheWindowsOwnStore() throws {
        let browser = quiet()
        defer { browser.closeAll() }

        browser.open(URL(string: "https://a.example/")!, foreground: true)
        browser.open(URL(string: "https://b.example/")!, foreground: false)
        browser.newTab()

        let store = try #require(browser.privateStore)
        #expect(browser.tabs.count == 3)
        let allShy = browser.tabs.allSatisfy(\.shy)
        #expect(allShy)
        let shared = browser.tabs.allSatisfy { $0.store === store }
        #expect(shared)
        #expect(!store.isPersistent)
    }

    @Test func twoPrivateWindowsKeepApart() {
        let first = quiet(), second = quiet()
        defer { first.closeAll(); second.closeAll() }

        #expect(first.privateStore !== second.privateStore)
        #expect(first.active?.store !== second.active?.store)
    }

    @Test func aNormalWindowMakesNoPrivateTabs() {
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }

        browser.newTab()
        browser.open(URL(string: "https://a.example/")!, foreground: true)

        #expect(!browser.isPrivate)
        let kept = browser.tabs.allSatisfy { !$0.shy }
        #expect(kept)
    }

    @Test func nothingOfItIsWrittenDown() {
        let browser = quiet()
        defer { browser.closeAll() }
        browser.open(URL(string: "https://private.example/page")!, foreground: true)

        browser.writeSession(now: true)
        browser.takeFiles()

        #expect(!browser.usesFiles)
        #expect(browser.record.rows.isEmpty)
        #expect(browser.tabsInSession.isEmpty)
    }

    private func quiet(count: Int) -> (Browser, [Tab]) {
        let browser = quiet()
        for n in 0..<count {
            if n > 0 { browser.newTab() }
            browser.tabs.last?.restore(url: URL(string: "about:blank#quiet-\(n)")!, title: "Quiet \(n)")
        }
        #expect(browser.tabs.count == count)
        return (browser, browser.tabs)
    }

    @Test func itMakesNoFolderAndOffersNone() {
        let browser = quiet()
        defer { browser.closeAll() }

        #expect(browser.newFolder() == nil)
        #expect(browser.tabGroups.isEmpty)
        let offered = (PlusMenu.menu(for: browser).items + PlusMenu.column(for: browser).items).map(\.title)
        #expect(!offered.contains { $0.hasPrefix("New Folder") })
        #expect(offered.contains("New Tab"))
    }

    @Test func itsTabsMoveUpAndDownInTheColumn() {
        let (browser, t) = quiet(count: 4)
        defer { browser.closeAll() }

        browser.moveLoose(t[3], before: .tab(t[0].id))
        #expect(browser.tabs.map(\.id) == [t[3], t[0], t[1], t[2]].map(\.id))

        browser.moveLoose(t[0], before: nil)
        #expect(browser.tabs.map(\.id) == [t[3], t[1], t[2], t[0]].map(\.id))
    }

    @Test func itsPickedTabsMoveAsOneBlock() {
        let (browser, t) = quiet(count: 5)
        defer { browser.closeAll() }

        browser.moveBlock([t[2], t[4]], to: .loose(LoosePlace(before: .tab(t[0].id))))

        #expect(browser.tabs.map(\.id) == [t[2], t[4], t[0], t[1], t[3]].map(\.id))
    }

    @Test func itsSplitPairMovesWhole() throws {
        let (browser, t) = quiet(count: 4)
        defer { browser.closeAll() }
        let split = browser.prefs.splitView
        browser.prefs.splitView = true
        defer { browser.prefs.splitView = split }
        browser.pair(t[2], with: t[3], onLeft: true)
        let pair = try #require(browser.split(for: t[2]))

        browser.moveLoose(t[2], before: .tab(t[0].id))

        #expect(browser.tabs.map(\.id) == pair.tabs + [t[0].id, t[1].id])
        #expect(browser.split(for: t[2]) != nil)
    }

    @Test func itsTabsStayOutOfFolders() {
        let (browser, t) = quiet(count: 3)
        defer { browser.closeAll() }
        let folder = UUID()
        browser.tabGroups.append(TabGroup(id: folder, name: "Garden", collapsed: false))
        let before = browser.tabs.map(\.id)

        browser.moveBlock([t[1], t[2]], to: .folder(GroupDropTarget(group: folder)))
        browser.move(t[1], toGroup: GroupDropTarget(group: folder))

        #expect(browser.newFolder(with: [t[0], t[1]], editing: false) == nil)
        #expect(browser.tabs.allSatisfy { $0.groupID == nil })
        #expect(browser.tabs.map(\.id) == before)
    }

    @Test func itShowsOnePlainSpaceWithoutPins() {
        let browser = quiet()
        defer { browser.closeAll() }

        #expect(browser.space.name == "Private")
        #expect(browser.space.look == SpaceLook.onyx)
        #expect(!browser.showsSpaces)
        #expect(!browser.stacked)
        let unpinned = browser.tabs.allSatisfy { $0.pin == nil }
        #expect(unpinned)
        #expect(browser.tabGroups.isEmpty)
    }

    @Test func itIsOnyxBlackInLightAndDark() {
        let look = SpaceLook.onyx

        let grounds = [true, false].map { look.ground(dark: $0) }

        #expect(Space.privateWindow.look == look)
        #expect(look == SpaceLook.themes.first { $0.id == "onyx" }?.look)
        #expect(grounds.allSatisfy { $0.stops.map(\.hex) == ["000000"] })
        #expect(look.inkLight(dark: true))
        #expect(look.inkLight(dark: false))
        let readable = grounds.allSatisfy { ground in
            Paint.contrast(ink: ground.lightInk ? Paint.lightInk : Paint.darkInk, alpha: Paint.title, on: ground.average) >= Paint.titleContrast
        }
        #expect(readable)
    }

    @Test func aTabStaysOnItsSideOfThePrivacyLine() {
        let normal = Browser(record: WindowRecord())
        let browser = quiet()
        defer { normal.closeAll(); browser.closeAll() }
        let tab = browser.open(URL(string: "https://private.example/")!, foreground: true)
        let count = normal.tabs.count

        browser.moveToWindow(tab, normal)

        #expect(normal.tabs.count == count)
        let stayed = browser.tabs.contains { $0.id == tab.id }
        #expect(stayed)
    }

    @Test func itsSidePanelTakesNoWebsite() {
        let browser = quiet()
        defer { browser.closeAll() }

        let shown = browser.showSiteInPanel(PanelSites.offered[0].url)

        #expect(!shown)
        #expect(!browser.sidePanelShown)
    }

    @Test func aVideoFloatsOnItsOwnOnlyOutsidePrivateWindows() {
        let quiet = quiet()
        let open = Browser(record: WindowRecord())
        let prefs = quiet.prefs
        let saved = prefs.floatsOnLeave
        prefs.floatsOnLeave = true
        defer {
            quiet.closeAll()
            open.closeAll()
            prefs.floatsOnLeave = saved
        }
        quiet.sightForBench = false

        quiet.leaving()
        quiet.judgeSight()

        #expect(!quiet.floatsOnItsOwn)
        #expect(open.floatsOnItsOwn)
        #expect(quiet.floating == nil)
        #expect(quiet.pictured == nil)
        #expect(!quiet.floater.showing)
    }

    @Test func theCommandIsNewPrivateWindowOnShiftCommandN() throws {
        let command = try #require(Command.named("file.newPrivateWindow"))

        #expect(command.title == "New Private Window")
        #expect(command.defaultKey == KeyCombo("n", shift: true))
        #expect(Command.named("file.newPrivateTab") == nil)
    }
}
