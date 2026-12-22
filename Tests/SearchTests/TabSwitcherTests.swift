import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
struct TabSwitcherTests {
    @Test func resetCancelsDelayedRevealAndDiscardsPictures() async throws {
        let switcher = TabSwitcher()
        let first = UUID(), second = UUID()
        let address = try #require(URL(string: "https://example.test"))
        switcher.step(row: [first, second], current: first, backwards: false)
        switcher.step(row: [first, second], current: first, backwards: false)
        switcher.cachePreview(NSImage(size: NSSize(width: 1, height: 1)), for: first, address: address)
        #expect(switcher.preview(for: first, address: address) != nil)

        switcher.reset()
        #expect(switcher.preview(for: first, address: address) == nil)
        // A result arriving after reset cannot repopulate the cache.
        switcher.cachePreview(NSImage(size: NSSize(width: 1, height: 1)), for: first, address: address)
        #expect(switcher.preview(for: first, address: address) == nil)

        switcher.step(row: [first, second], current: first, backwards: false)
        switcher.reset()
        try await Task.sleep(for: .milliseconds(250))
        #expect(!switcher.visible)
        #expect(!switcher.active)
        #expect(switcher.selectedID == nil)
    }

    private func pressW(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                      context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
    }

    @Test func aCardKeyIsTheSwitchersOwnModifierWithTheLetter() throws {
        let option = try pressW(.option), control = try pressW(.control), both = try pressW([.command, .option])

        #expect(TabSwitcher.Action(option, hold: .option) == .close)
        #expect(TabSwitcher.Action(control, hold: .control) == .close)
        #expect(TabSwitcher.Action(both, hold: [.command, .option]) == .close)
    }

    @Test func aLetterWithAnotherModifierThanTheSwitchersIsNoCardKey() throws {
        let control = try pressW(.control), shifted = try pressW([.control, .shift]), both = try pressW([.control, .option])

        #expect(TabSwitcher.Action(control, hold: .option) == nil)
        #expect(TabSwitcher.Action(shifted, hold: .control) == nil)
        #expect(TabSwitcher.Action(both, hold: .option) == nil)
    }

    @Test func theLegendsModifierFollowsTheSwitchersKey() {
        keepSettings("shortcuts")
        Store.settings.removeObject(forKey: "shortcuts")
        let store = ShortcutStore()
        #expect(store.recentHoldSymbols == "⌃")

        store.assign(KeyCombo("tab", command: false, option: true), to: Command.recentTabs)

        #expect(store.recentHoldSymbols == "⌥")
    }
}
