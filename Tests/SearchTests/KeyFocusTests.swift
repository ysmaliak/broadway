import AppKit
import Testing
@testable import Search

@MainActor
@Suite("Tab reaches the kit's controls with Full Keyboard Access", .sharedWorld, .timeLimit(.minutes(5)), .serialized)
struct KeyFocusTests {
    init() {
        _ = NSApplication.shared
    }

    private func window(_ views: [NSView]) -> NSWindow {
        let stack = NSStackView.kit(.vertical, spacing: 8, views)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 320, height: 320),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        window.contentView = stack
        window.layoutIfNeeded()
        window.orderFront(nil)
        return window
    }

    private func walk(_ window: NSWindow, steps: Int) -> [NSResponder] {
        if let tab = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, characters: "\t",
                                      charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48) {
            NSApp.postEvent(tab, atStart: true)
            _ = NSApp.nextEvent(matching: .keyDown, until: .distantPast, inMode: .default, dequeue: true)
        }
        window.recalculateKeyViewLoop()
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        var cursor = window.contentView.flatMap { all($0).first { $0.canBecomeKeyView } }
        var seen: [NSResponder] = cursor.map { [$0] } ?? []
        for _ in 0..<steps {
            cursor = cursor?.nextValidKeyView
            if let cursor { seen.append(cursor) }
        }
        return seen
    }

    private func withKeyboardAccess<T>(_ on: Bool, _ body: () throws -> T) rethrows -> T {
        let before = KitFocus.keyboardAccess
        KitFocus.keyboardAccess = { on }
        defer { KitFocus.keyboardAccess = before }
        return try body()
    }

    @Test func withKeyboardAccessTabVisitsEveryKitControl() {
        let button = KitButton(.pill(.secondary), label: "Clear") {}
        let toggle = KitSwitch(isOn: false, label: "Block pop-ups")
        let choice = KitChoice("Look", options: [.init(title: "Light"), .init(title: "Dark")], picked: 0)
        let field = NSTextField(string: "")
        let window = window([field, button, toggle, choice])
        defer { window.close() }

        let seen = withKeyboardAccess(true) { walk(window, steps: 8) }

        #expect(seen.contains { $0 === button })
        #expect(seen.contains { $0 === toggle })
        #expect(seen.contains { $0 === choice })
    }

    @Test func withoutKeyboardAccessTabSkipsButtonsAndSwitches() {
        let button = KitButton(.pill(.secondary), label: "Clear") {}
        let toggle = KitSwitch(isOn: false, label: "Block pop-ups")
        let field = NSTextField(string: "")
        let window = window([field, button, toggle])
        defer { window.close() }

        let seen = withKeyboardAccess(false) { walk(window, steps: 6) }

        #expect(!seen.contains { $0 === button })
        #expect(!seen.contains { $0 === toggle })
    }

    @Test func aButtonWithNothingToDoIsSkipped() {
        let idle = KitButton(.pill(.secondary), label: "Nothing")
        let off = KitButton(.pill(.secondary), label: "Off") {}
        off.isEnabled = false

        let taken = withKeyboardAccess(true) { (idle.acceptsFirstResponder, off.acceptsFirstResponder) }

        #expect(taken == (false, false))
    }

    @Test func spaceAndReturnPressAFocusedButton() throws {
        var pressed = 0
        let button = KitButton(.pill(.secondary), label: "Clear") { pressed += 1 }
        let window = window([button])
        defer { window.close() }
        let space = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: window.windowNumber, context: nil, characters: " ",
                                                  charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: window.windowNumber, context: nil, characters: "\r",
                                                  charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))

        withKeyboardAccess(true) { _ = window.makeFirstResponder(button) }
        button.keyDown(with: space)
        button.keyDown(with: enter)

        #expect(window.firstResponder === button)
        #expect(pressed == 2)
    }

    @Test func aClickNeverTakesTheKeysFromAField() throws {
        let button = KitButton(.pill(.secondary), label: "Clear") {}
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                   windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        NSApp.postEvent(down, atStart: true)
        _ = NSApp.nextEvent(matching: .leftMouseDown, until: .distantPast, inMode: .default, dequeue: true)

        let taken = withKeyboardAccess(true) { button.acceptsFirstResponder }

        #expect(NSApp.currentEvent?.type == .leftMouseDown)
        #expect(!taken)
    }

    private func press(_ characters: String, _ code: UInt16, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, characters: characters,
                                      charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    private func lit(_ view: NSView) -> Bool {
        view.kitSubviews(of: KitBox.self).contains { $0.fill != nil }
    }

    @Test func withKeyboardAccessTabVisitsASettingsRowThatOpensSomething() {
        let row = SettingsDrillRow(id: "languages", symbol: "globe", title: "Languages") {}
        let field = NSTextField(string: "")
        let window = window([field, row])
        defer { window.close() }

        let seen = withKeyboardAccess(true) { walk(window, steps: 6) }

        #expect(seen.contains { $0 === row })
    }

    @Test func withoutKeyboardAccessTabSkipsASettingsRowThatOpensSomething() {
        let row = SettingsDrillRow(id: "languages", symbol: "globe", title: "Languages") {}
        let field = NSTextField(string: "")
        let window = window([field, row])
        defer { window.close() }

        let seen = withKeyboardAccess(false) { walk(window, steps: 6) }

        #expect(!seen.contains { $0 === row })
    }

    @Test func aSettingsRowThatOpensNothingIsSkipped() {
        let row = SettingsRowView(id: "plain", symbol: nil, title: "Plain")
        let window = window([row])
        defer { window.close() }

        let taken = withKeyboardAccess(true) { () -> Bool in
            _ = walk(window, steps: 0)
            return row.acceptsFirstResponder
        }

        #expect(!taken)
    }

    @Test func spaceAndReturnPressAFocusedSettingsRow() throws {
        var opened = 0
        let row = SettingsDrillRow(id: "languages", symbol: "globe", title: "Languages") { opened += 1 }
        let window = window([row])
        defer { window.close() }
        let space = try press(" ", 49, in: window)
        let enter = try press("\r", 36, in: window)

        withKeyboardAccess(true) {
            _ = walk(window, steps: 0)
            _ = window.makeFirstResponder(row)
        }
        row.keyDown(with: space)
        row.keyDown(with: enter)

        #expect(window.firstResponder === row)
        #expect(opened == 2)
    }

    @Test func aFocusedSettingsRowWearsItsLitFillUntilFocusLeaves() {
        let row = SettingsDangerRow(id: "history", symbol: "clock", title: "Clear History…", detail: "") {}
        let field = NSTextField(string: "")
        let window = window([field, row])
        defer { window.close() }
        let before = lit(row)

        withKeyboardAccess(true) {
            _ = walk(window, steps: 0)
            _ = window.makeFirstResponder(row)
        }
        let focused = lit(row)
        _ = window.makeFirstResponder(field)

        #expect(!before)
        #expect(focused)
        #expect(!lit(row))
    }

    @Test func returnPicksAFocusedBrowserInBringThingsOver() throws {
        var picked = 0
        let row = ImportSourceRow(name: "Example Browser") { picked += 1 }
        let window = window([row])
        defer { window.close() }
        let enter = try press("\r", 36, in: window)

        let taken = withKeyboardAccess(true) { () -> Bool in
            _ = walk(window, steps: 0)
            return window.makeFirstResponder(row)
        }
        let focused = lit(row)
        row.keyDown(with: enter)

        #expect(taken)
        #expect(window.firstResponder === row)
        #expect(focused)
        #expect(picked == 1)
    }

    @Test func returnOpensAFocusedGroupHeadingInSettingsSearch() throws {
        var opened = 0
        let heading = SettingsResultHeading("Privacy", name: "settings.result.privacy") { opened += 1 }
        let window = window([heading])
        defer { window.close() }
        let enter = try press("\r", 36, in: window)

        let taken = withKeyboardAccess(true) { () -> Bool in
            _ = walk(window, steps: 0)
            return window.makeFirstResponder(heading)
        }
        let focused = lit(heading)
        heading.keyDown(with: enter)

        #expect(taken)
        #expect(window.firstResponder === heading)
        #expect(focused)
        #expect(opened == 1)
    }

    @Test func tabReachesTheSettingsPageControls() async throws {
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let window = SettingsWindow.frame(browser, asked: "general")
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        defer {
            window.contentViewController = nil
            window.close()
        }
        window.orderFront(nil)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))

        let seen = withKeyboardAccess(true) { walk(window, steps: 80) }

        #expect(seen.contains { $0 is KitSwitch }, "\(seen.map { String(describing: type(of: $0)) })")
        #expect(seen.contains { $0 is KitChoice || $0 is NSPopUpButton || $0 is KitButton })
    }

    private func key(_ code: UInt16, _ characters: String, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                      context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                                      keyCode: code))
    }

    private func sized(_ view: NSView) -> NSView {
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([view.widthAnchor.constraint(equalToConstant: 300), view.heightAnchor.constraint(equalToConstant: 90)])
        return view
    }

    @Test func anAccountsTileTakesFocusAndSpaceChoosesIt() throws {
        var chosen: [SpaceAccounts] = []
        let accounts = NewSpaceAccountsView(picked: .shared)
        accounts.pick = { chosen.append($0) }
        let window = window([sized(accounts)])
        defer { window.close() }
        let tiles = accounts.kitSubviews(of: NewSpaceAccountsTile.self)
        let separate = try #require(tiles.first { $0.kind == .separate })

        let seen = withKeyboardAccess(true) { walk(window, steps: 4) }
        let unreached = withKeyboardAccess(false) { separate.acceptsFirstResponder }
        separate.keyDown(with: try key(49, " ", in: window))

        #expect(tiles.allSatisfy { tile in seen.contains { $0 === tile } })
        #expect(!unreached)
        #expect(chosen == [.separate])
        #expect(accounts.picked == .separate)
    }

    @Test func arrowsMoveTheAccountsChoiceAndItsFocus() throws {
        var chosen: [SpaceAccounts] = []
        let accounts = NewSpaceAccountsView(picked: .shared)
        accounts.pick = { chosen.append($0) }
        let window = window([sized(accounts)])
        defer { window.close() }
        let tiles = accounts.kitSubviews(of: NewSpaceAccountsTile.self)
        let shared = try #require(tiles.first { $0.kind == .shared })
        let separate = try #require(tiles.first { $0.kind == .separate })

        let focused: NSResponder? = try withKeyboardAccess(true) {
            _ = walk(window, steps: 0)
            window.makeFirstResponder(shared)
            shared.keyDown(with: try key(124, "", in: window))
            shared.keyDown(with: try key(123, "", in: window))
            return window.firstResponder
        }

        #expect(chosen == [.separate])
        #expect(focused === separate)
    }

    @Test func aLookTileTakesFocusAndSpaceChoosesIt() throws {
        var chosen: [String] = []
        let picker = SpaceLookPicker(picked: SpaceLook.offers[0].id) { chosen.append($0) }
        let window = window([picker])
        defer { window.close() }
        let second = picker.tiles[1]

        let seen = withKeyboardAccess(true) { walk(window, steps: picker.tiles.count + 2) }
        second.keyDown(with: try key(49, " ", in: window))

        #expect(picker.tiles.allSatisfy { tile in seen.contains { $0 === tile } })
        #expect(chosen == [SpaceLook.offers[1].id])
        #expect(picker.picked == SpaceLook.offers[1].id)
    }

    @Test func arrowsMoveTheLookAcrossAndDownItsGridAndStopAtARowsEnd() throws {
        var chosen: [String] = []
        let picker = SpaceLookPicker(picked: SpaceLook.offers[0].id, columns: 3) { chosen.append($0) }
        let window = window([picker])
        defer { window.close() }
        let offers = SpaceLook.offers.map(\.id)
        try #require(offers.count >= 6)

        try withKeyboardAccess(true) {
            picker.tiles[0].keyDown(with: try key(124, "", in: window))
            picker.tiles[1].keyDown(with: try key(125, "", in: window))
            picker.tiles[2].keyDown(with: try key(124, "", in: window))
            picker.tiles[0].keyDown(with: try key(123, "", in: window))
        }

        #expect(chosen == [offers[1], offers[4]])
    }

    @Test func returnOnAFocusedTileGoesOnToItsCard() throws {
        final class Card: NSView {
            var keys: [UInt16] = []
            override func keyDown(with event: NSEvent) { keys.append(event.keyCode) }
        }
        var chosen: [SpaceAccounts] = []
        let accounts = NewSpaceAccountsView(picked: .shared)
        accounts.pick = { chosen.append($0) }
        let card = Card(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
        card.addSubview(accounts)
        let window = window([card])
        defer { window.close() }
        let separate = try #require(accounts.kitSubviews(of: NewSpaceAccountsTile.self).first { $0.kind == .separate })

        separate.keyDown(with: try key(36, "\r", in: window))

        #expect(chosen.isEmpty)
        #expect(card.keys == [36])
    }

    @Test func tabReachesTheRowsThatOpenAPageInSettings() async throws {
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let window = SettingsWindow.frame(browser, asked: "general")
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        defer {
            window.contentViewController = nil
            window.close()
        }
        window.orderFront(nil)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))

        let seen = withKeyboardAccess(true) { walk(window, steps: 120) }

        #expect(seen.contains { $0 is SettingsDrillRow }, "\(seen.map { String(describing: type(of: $0)) })")
    }
}
