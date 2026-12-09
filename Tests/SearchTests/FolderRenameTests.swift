import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
final class FolderRenameTests {
    private var browsers: [Browser] = []
    private var windows: [NSWindow] = []
    private var restorePreferences: (() -> Void)?
    private var activationPolicy: NSApplication.ActivationPolicy?

    init() {
        addTeardownBlock { await self.tearDown() }
    }

    private func tearDown() async {
        for question in AgentDesk.shared.pending { AgentDesk.shared.take(question.id, .dropped) }
        for browser in browsers { ContentView.forget(browser) }
        for window in windows { window.contentView = nil; window.close() }
        for browser in browsers { browser.closeAll() }
        restorePreferences?()
        if let activationPolicy { NSApp.setActivationPolicy(activationPolicy) }
        windows.removeAll()
        browsers.removeAll()
    }

    @Test func aNameTypedIntoAFolderInTheOpenColumnIsKept() async throws {
        let (browser, folder, window) = try await scene()

        browser.editingGroupID = folder
        await settle(window)
        try type("Trip", in: window, browser: browser)

        #expect(browser.tabGroups.first { $0.id == folder }?.name == "Trip")
        #expect(browser.editingGroupID == nil)
    }

    @Test func aNameTypedIntoAFolderInThePeekingColumnIsKept() async throws {
        let (browser, folder, window) = try await scene()
        browser.folded = true
        await settle(window)
        browser.peek(true)
        await settle(window)

        browser.editingGroupID = folder
        await settle(window)
        let fields = all(FolderEditField.self, in: window)
        try type("Trip", in: window, browser: browser)

        #expect(fields.count == 1)
        #expect(browser.tabGroups.first { $0.id == folder }?.name == "Trip")
        #expect(browser.editingGroupID == nil)
    }

    @Test func aRenameStartedWhileTheColumnIsFoldedAwayBringsItOut() async throws {
        let (browser, folder, window) = try await scene()
        browser.folded = true
        await settle(window)
        #expect(!browser.peeking)

        browser.editingGroupID = folder
        await settle(window)
        let peeked = browser.peeking
        let fields = all(FolderEditField.self, in: window)
        try type("Trip", in: window, browser: browser)

        #expect(peeked)
        #expect(fields.count == 1)
        #expect(browser.tabGroups.first { $0.id == folder }?.name == "Trip")
        #expect(browser.editingGroupID == nil)
    }

    @Test func aDoubleClickOnTheNameStartsTheRenameWithoutTheSecondRelease() async throws {
        let (browser, folder, window) = try await scene()
        let heading = try #require(all(GroupHeadingView.self, in: window).first { $0.group?.id == folder })
        let name = try #require(heading.benchParts["nameHost"])
        let point = name.convert(NSPoint(x: name.bounds.minX + 4, y: name.bounds.midY), to: nil)
        func press(_ type: NSEvent.EventType, _ clicks: Int) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: clicks, clickCount: clicks,
                pressure: type == .leftMouseDown ? 1 : 0
            ))
        }

        heading.mouseDown(with: try press(.leftMouseDown, 1))
        heading.mouseUp(with: try press(.leftMouseUp, 1))
        heading.mouseDown(with: try press(.leftMouseDown, 2))
        await settle(window)
        let editing = browser.editingGroupID
        let open = browser.tabGroups.first { $0.id == folder }?.collapsed == false
        try type("Trip", in: window, browser: browser)

        #expect(editing == folder)
        #expect(open)
        #expect(browser.tabGroups.first { $0.id == folder }?.name == "Trip")
    }

    @Test func returnNamesTheFolderWhileAnAgentQuestionWaits() async throws {
        let (browser, folder, window) = try await scene()
        let question = try await ask(.approval(.tab))

        browser.editingGroupID = folder
        await settle(window)
        try type("Trip", in: window, browser: browser)

        #expect(browser.tabGroups.first { $0.id == folder }?.name == "Trip")
        #expect(browser.editingGroupID == nil)
        #expect(AgentDesk.shared.front?.id == question.id)
    }

    @Test func aDigitGoesIntoTheNameWhileAnAgentChoiceWaits() async throws {
        let (browser, folder, window) = try await scene()
        let question = try await ask(.choice(["Left", "Right"]))

        browser.editingGroupID = folder
        await settle(window)
        try type("Trip2", in: window, browser: browser)

        #expect(browser.tabGroups.first { $0.id == folder }?.name == "Trip2")
        #expect(AgentDesk.shared.front?.id == question.id)
    }

    @Test func escapeLeavesTheRenameAndNotTheAgentQuestion() async throws {
        let (browser, folder, window) = try await scene()
        let named = browser.tabGroups.first { $0.id == folder }?.name
        let question = try await ask(.approval(.tab))

        browser.editingGroupID = folder
        await settle(window)
        try press("\u{1b}", code: 53, in: window, browser: browser)
        await settle(window)

        #expect(browser.editingGroupID == nil)
        #expect(browser.tabGroups.first { $0.id == folder }?.name == named)
        #expect(AgentDesk.shared.front?.id == question.id)
    }

    @Test func escapeLeavesTheRenameAndKeepsTheNewTabInFront() async throws {
        let (browser, folder, window) = try await scene()
        browser.newTab()
        await settle(window)
        let blank = try #require(browser.active)
        let count = browser.tabs.count

        browser.editingGroupID = folder
        await settle(window)
        let fields = all(FolderEditField.self, in: window).count
        try press("\u{1b}", code: 53, in: window, browser: browser)
        await settle(window)

        #expect(blank.isBlank)
        #expect(fields == 1)
        #expect(browser.editingGroupID == nil)
        #expect(browser.tabs.count == count)
        #expect(browser.active?.id == blank.id)
    }

    @Test func inAFullScreenWindowEscapeLeavesTheRenameInTheSlidOutSidebar() async throws {
        let (browser, folder, window) = try await scene()
        browser.folded = true
        browser.fullScreen = true
        await settle(window)

        browser.editingGroupID = folder
        await settle(window)
        let fields = all(FolderEditField.self, in: window).count
        let escape = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53
        ))
        let kept = browser.escapesSide(escape)

        #expect(fields == 1)
        #expect(!kept)
        #expect(browser.peeking)
    }

    @Test func aFolderRenameAsksItsWindowForTheKeys() async throws {
        let (browser, folder, window) = try await scene(counting: true)
        let counter = try #require(window as? KeyCountWindow)
        let before = counter.asked

        browser.editingGroupID = folder
        await settle(window)

        #expect(all(FolderEditField.self, in: window).count == 1)
        #expect(counter.asked == before + 1)
    }

    @Test func aTabRenameAsksItsWindowForTheKeys() async throws {
        let (browser, _, window) = try await scene(counting: true)
        let counter = try #require(window as? KeyCountWindow)
        let before = counter.asked

        browser.beginTabRename(browser.tabs[4])
        await settle(window)

        #expect(browser.editingTab == browser.tabs[4].id)
        #expect(counter.asked == before + 1)
    }

    @Test func aPinLetterEditAsksItsWindowForTheKeys() async throws {
        let (browser, _, window) = try await scene(counting: true)
        let counter = try #require(window as? KeyCountWindow)
        let tab = browser.tabs[4]
        browser.pin(tab)
        await settle(window)
        let before = counter.asked

        browser.editLetter(tab)
        await settle(window)

        #expect(browser.editingPin == tab.id)
        #expect(counter.asked == before + 1)
    }

    private func ask(_ kind: AgentQuestion.Kind) async throws -> AgentQuestion {
        let question = AgentQuestion(kind: kind, title: "Rename fixture", shown: Date(timeIntervalSinceNow: -5))
        Task { _ = await AgentDesk.shared.ask(question) }
        for _ in 0..<200 where AgentDesk.shared.front?.id != question.id {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(AgentDesk.shared.front?.id == question.id)
        return question
    }

    private func press(_ chars: String, code: UInt16, in window: NSWindow, browser: Browser) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: code
        ))
        if let hook = ContentView.keyHooks[ObjectIdentifier(browser)], hook(event) == nil { return }
        window.sendEvent(event)
    }

    private func scene(counting: Bool = false) async throws -> (Browser, UUID, NSWindow) {
        let browser = makeBrowser(count: 6)
        let tabs = browser.tabs
        let folder = browser.addTabGroup(containing: tabs[1])
        for tab in tabs[2...3] { browser.move(tab, toGroup: folder) }
        browser.editingGroupID = nil
        browser.select(tabs[5])
        let window = makeWindow(browser, counting: counting)
        await settle(window)
        return (browser, folder, window)
    }

    private func type(_ text: String, in window: NSWindow, browser: Browser) throws {
        for character in text + "\r" {
            let chars = String(character)
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                isARepeat: false, keyCode: chars == "\r" ? 36 : 0
            ))
            if let hook = ContentView.keyHooks[ObjectIdentifier(browser)], hook(event) == nil { continue }
            window.sendEvent(event)
        }
    }

    private func all<T: NSView>(_ type: T.Type, in window: NSWindow) -> [T] {
        guard let root = window.contentView else { return [] }
        return all(type, in: root)
    }

    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { sub -> [T] in ((sub as? T).map { [$0] } ?? []) + all(type, in: sub) }
    }

    private func settle(_ window: NSWindow) async {
        for _ in 0..<6 {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    private func makeBrowser(count: Int) -> Browser {
        _ = NSApplication.shared
        activationPolicy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.prohibited)
        let prefs = Shared.prefs
        if restorePreferences == nil {
            let previous = (prefs.splitView, prefs.usesSpaces, prefs.sharesPins, prefs.sideWidth)
            restorePreferences = { (prefs.splitView, prefs.usesSpaces, prefs.sharesPins, prefs.sideWidth) = previous }
        }
        prefs.splitView = false
        prefs.usesSpaces = false
        prefs.sharesPins = false
        prefs.sideWidth = 258
        let browser = Browser(record: WindowRecord())
        browser.closeAll()
        let space = Space(id: UUID(), name: "Rename fixture", colour: 0, sharesSignIns: true)
        browser.spaces = [space]
        browser.spaceID = space.id
        browsers.append(browser)
        for index in 0..<count {
            browser.newTab()
            browser.tabs.last?.restore(url: URL(string: "about:blank#row-\(index)")!, title: "row \(index)")
        }
        return browser
    }

    private func makeWindow(_ browser: Browser, counting: Bool = false) -> NSWindow {
        let made: NSWindow.Type = counting ? KeyCountWindow.self : NSWindow.self
        let window = made.init(contentRect: NSRect(x: -20_000, y: -20_000, width: 1100, height: 700),
                               styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = ContentView(browser: browser)
        window.orderFrontRegardless()
        windows.append(window)
        return window
    }
}

private final class KeyCountWindow: NSWindow {
    var asked = 0

    override func makeKey() {
        asked += 1
        super.makeKey()
    }
}
