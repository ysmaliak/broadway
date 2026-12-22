import Foundation
import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
final class TabIconTests {
    private var browser: Browser!
    private let site = URL(string: "https://example.com/a")!

    init() async throws {
        addTeardownBlock { await self.tearDown() }
        setenv("SEARCH_PROBE", "1", 1)
        browser = Browser(record: WindowRecord())
        browser.leaveFiles()
    }

    private func tearDown() async {
        browser.closeAll()
        browser = nil
    }

    private func page() -> Tab {
        browser.newTab()
        let tab = browser.active!
        tab.restore(url: site, title: "Page")
        return tab
    }

    @Test func aCustomIconWinsAndAFaviconArrivingDoesNotReplaceIt() {
        let tab = page()
        let favicon = NSImage(size: NSSize(width: 8, height: 8))

        tab.customIcon = TabIcon(emoji: "🎉")
        let custom = tab.icon
        tab.icon = favicon

        #expect(custom != nil)
        #expect(tab.icon === custom)
        #expect(!(tab.icon === favicon))
    }

    @Test func restoringBringsTheFaviconBack() {
        let tab = page()
        let favicon = NSImage(size: NSSize(width: 8, height: 8))
        tab.customIcon = TabIcon(symbol: "star")
        tab.icon = favicon

        tab.customIcon = nil

        #expect(tab.icon === favicon)
    }

    @Test func aSymbolIsATemplateAndAnEmojiIsNot() {
        let symbol = TabIcon(symbol: "star").image
        let emoji = TabIcon(emoji: "🎉").image

        #expect(symbol?.isTemplate == true)
        #expect(emoji?.isTemplate == false)
    }

    @Test func aSymbolThatDoesNotExistFallsBackToTheSite() {
        let tab = page()
        let favicon = NSImage(size: NSSize(width: 8, height: 8))
        tab.icon = favicon

        tab.customIcon = TabIcon(symbol: "no.such.symbol.at.all")

        #expect(tab.icon === favicon)
    }

    @Test func aSessionEntryKeepsItsIcon() throws {
        var entry = Session.Entry(url: "https://example.com", title: "Page")
        entry.icon = TabIcon(emoji: "🎉")

        let back = try JSONDecoder().decode(Session.Entry.self, from: JSONEncoder().encode(entry))

        #expect(back.icon == TabIcon(emoji: "🎉"))
    }

    @Test func anOldSessionEntryDecodes() throws {
        let old = #"{"url":"https://example.com","title":"Old","muted":false}"#

        let entry = try JSONDecoder().decode(Session.Entry.self, from: Data(old.utf8))

        #expect(entry.icon == nil)
    }

    @Test func aFolderKeepsItsIconWhenDecoded() throws {
        var group = TabGroup(id: UUID(), name: "Work", collapsed: false)
        group.icon = TabIcon(symbol: "star")

        let back = try JSONDecoder().decode(TabGroup.self, from: JSONEncoder().encode(group))

        #expect(back.icon == TabIcon(symbol: "star"))
    }

    @Test func anOldPinDefDecodes() throws {
        let id = UUID().uuidString
        let old = #"{"id":"\#(id)","letter":"E","home":"https://example.com","title":"Example"}"#

        let def = try JSONDecoder().decode(PinDef.self, from: Data(old.utf8))

        #expect(def.icon == nil)
    }

    @Test func aPinsIconReachesItsDefAndComesBackFromIt() throws {
        let tab = page()
        browser.pin(tab)
        tab.customIcon = TabIcon(emoji: "🎉")

        browser.writeSession(now: true)
        let def = try #require(Pins.defs(browser.spaceID).first { $0.id == tab.pinID })
        tab.customIcon = nil
        let row = browser.reconcilePins(browser.tabs, space: browser.spaceID)

        #expect(def.icon == TabIcon(emoji: "🎉"))
        #expect(row.first { $0.id == tab.id }?.customIcon == TabIcon(emoji: "🎉"))
    }

    @Test func settingAnIconThroughTheBrowserCoversTabsAndFolders() throws {
        let tab = page()
        let id = try #require(browser.newFolder(with: [tab], named: "Work", editing: false))

        browser.setIcon(TabIcon(symbol: "star"), of: .tab(tab.id))
        browser.setIcon(TabIcon(emoji: "🎉"), of: .folder(id))

        #expect(browser.icon(of: .tab(tab.id)) == TabIcon(symbol: "star"))
        #expect(browser.icon(of: .folder(id)) == TabIcon(emoji: "🎉"))
    }

    @Test func choicesAreSearchable() {
        let party = IconChoices.found(IconChoices.emoji, "party popper")
        let travel = IconChoices.found(IconChoices.symbols, "travel")

        #expect(party.first?.icon.emoji == "🎉")
        #expect(travel.first?.icon.symbol == "airplane")
        #expect(IconChoices.emoji.count > 900)
    }

    @Test func aSymbolIsFoundByItsOwnName() {
        let house = IconChoices.found(IconChoices.symbols, "house")
        let home = IconChoices.found(IconChoices.symbols, "home")

        #expect(house.first?.icon.symbol == "house")
        #expect(home.first?.icon.symbol == "house")
    }

    @Test func theSpaceMenuKeepsThePlainNameAndShowsTheIcon() throws {
        browser.spaces[0].icon = TabIcon(emoji: "🌈")
        let space = try #require(browser.spaces.first)

        let entry = try #require(SpaceMenu.menu(for: browser).items.first)

        #expect(entry.title == space.name)
        #expect(entry.attributedTitle == nil)
        #expect(entry.accessibilityTitle() == space.name)
        #expect(entry.accessibilityLabel() == space.name)
        #expect(entry.preferredImageVisibility == .visible)
        #expect(entry.image?.size == NSSize(width: 20, height: 16))
    }

    @Test func anotherSpacesMenuActsOnThatSpaceWithoutLeavingTheOneOnScreen() throws {
        let work = Space(id: UUID(), name: "Work", colour: 0)
        browser.spaces.append(work)
        let first = browser.spaceID
        defer { Ask.typed = nil; Ask.testing = nil; Ask.asked = [] }
        let menu = SpaceMenu.menu(for: browser, space: work.id, icon: true)
        let rows = menu.items.filter { !$0.isSeparatorItem }.dropFirst(browser.spaces.count)
        func fire(_ title: String) throws {
            let item = try #require(rows.first { $0.title == title })
            NSApp.sendAction(try #require(item.action), to: item.target, from: item)
        }

        #expect(rows.map(\.title) == [
            "New Space…", "Rename “Work”…", "Change Icon…", "Move Left",
            "Downloads Folder…", "Languages: Same as Settings…", "Delete “Work”…",
        ])
        #expect(browser.spaceID == first)

        Ask.typed = "Studio"
        try fire("Rename “Work”…")
        #expect(browser.spaces.first { $0.id == work.id }?.name == "Studio")
        #expect(browser.spaceID == first)

        let at = try #require(browser.spaces.firstIndex { $0.id == work.id })
        try fire("Move Left")
        #expect(browser.spaces.firstIndex { $0.id == work.id } == at - 1)
        #expect(browser.spaceID == first)

        Ask.testing = true
        try fire("Delete “Work”…")
        #expect(!browser.spaces.contains { $0.id == work.id })
        #expect(browser.spaceID == first)
    }

    @Test func everyCommandInASpacesMenuCarriesALeadingSymbolSoTheWordsLineUp() throws {
        let work = Space(id: UUID(), name: "Work", colour: 0)
        browser.spaces.append(work)

        let menu = SpaceMenu.menu(for: browser, space: work.id, icon: true)

        let commands = menu.items.filter { !$0.isSeparatorItem }.dropFirst(browser.spaces.count)
        #expect(commands.contains { $0.title == "Change Icon…" })
        #expect(commands.filter { $0.offStateImage == nil }.map(\.title) == [])
    }

    @Test func theSpaceMenuShowsTheKeysInForceForEachSpace() throws {
        let store = ShortcutStore.shared
        defer { store.reset("spaces.1"); store.reset("spaces.2") }
        browser.spaces.append(Space(id: UUID(), name: "Work", colour: 0))
        store.assign(KeyCombo("1", option: true, control: true), to: "spaces.1")
        store.clear("spaces.2")

        let rows = SpaceMenu.menu(for: browser).items.prefix(2)

        #expect(rows.map(\.keyEquivalent) == ["1", ""])
        #expect(rows.first?.keyEquivalentModifierMask == [.command, .option, .control])
    }

    @Test func theSpaceMenuKeepsTheCheckForSpacesAndPutsEachActionsSymbolInItsPlace() throws {
        browser.spaces[0].downloads = "/tmp/Invoices"
        browser.spaces.append(Space(id: UUID(), name: "Work", colour: 0))

        let rows = SpaceMenu.menu(for: browser).items.filter { !$0.isSeparatorItem }
        let spaces = rows.prefix(browser.spaces.count)
        let actions = rows.dropFirst(browser.spaces.count)

        #expect(spaces.map(\.title) == browser.spaces.map(\.name))
        #expect(spaces.allSatisfy { $0.image != nil && $0.offStateImage == nil })
        #expect(spaces.filter { $0.state == .on }.map(\.title) == [browser.space.name])
        #expect(actions.map(\.title) == [
            "New Space…", "Rename “\(browser.space.name)”…", "Edit Look…", "Move Right",
            "Downloads to “Invoices”…", "Downloads to the Folder in Settings", "Languages: Same as Settings…",
        ])
        #expect(actions.allSatisfy { $0.image == nil && $0.offStateImage != nil && $0.state == .off })
    }

    @Test func everySymbolOnOfferExists() {
        let missing = IconChoices.symbols.filter { $0.icon.image == nil }

        #expect(missing.map(\.words) == [])
    }

    @Test(arguments: [true, false])
    func symbolsComeBeforeEmojiInEveryPicker(space: Bool) {
        let all = IconChoices.sections("", space: space)
        let moon = IconChoices.sections("moon", space: space)

        #expect(all.map(\.0) == [space ? "Icons" : "Symbols", "Emoji"])
        #expect(moon.map(\.0) == [space ? "Icons" : "Symbols", "Emoji"])
        #expect(IconChoices.first("moon", space: space)?.symbol == "moon")
        #expect(IconChoices.first("party popper", space: space)?.emoji == "🎉")
        #expect(IconChoices.sections("🎉", space: space).first?.0 == "Typed")
    }

    @Test func anEmojiTypedIntoTheFieldIsOffered() {
        #expect(IconChoices.typed("🇫🇷")?.emoji == "🇫🇷")
        #expect(IconChoices.typed("a") == nil)
        #expect(IconChoices.typed("hello") == nil)
    }

    @Test func aFoldersMoveToSpaceItemsCarryEachOtherSpacesIcon() throws {
        let spaces = browser.prefs.usesSpaces
        browser.prefs.usesSpaces = true
        defer { browser.prefs.usesSpaces = spaces }
        browser.spaces.append(Space(id: UUID(), name: "Work", colour: 0))
        browser.spaces[1].icon = TabIcon(emoji: "🌱")
        let folder = browser.addTabGroup(containing: page())
        browser.editingGroupID = nil

        let menu = FolderMenus.menu(browser: browser, group: try #require(browser.tabGroups.first { $0.id == folder }))
        let move = try #require(menu.items.first { $0.title == "Move" }?.submenu)
        let places = try #require(move.items.first { $0.title == "Space" }?.submenu).items.filter { !$0.isSeparatorItem }

        #expect(places.map(\.title) == ["Work", "New Space…"])
        #expect(places.first?.image?.size == NSSize(width: 16, height: 16))
        #expect(places.first?.keyEquivalentModifierMask == .command)
        #expect(places.first?.state == .off)
    }

    @Test func aSpaceMenuStillActsAfterOtherMenusAreMade() throws {
        browser.spaces.append(Space(id: UUID(), name: "Work", colour: 0))
        let first = SpaceMenu.menu(for: browser)
        let plus = PlusMenu.menu(for: browser)

        _ = SpaceMenu.menu(for: browser)
        _ = PlusMenu.column(for: browser)

        let work = try #require(first.items.first { $0.title == "Work" })
        let newSpace = try #require(first.items.first { $0.title == "New Space…" })
        let newTab = try #require(plus.items.first { $0.title == "New Tab" })
        #expect([work, newSpace, newTab].allSatisfy { item in item.action.map { item.target?.responds(to: $0) == true } == true })
        #expect(newSpace.keyEquivalentModifierMask == [])
    }

    @Test func pressingAnIconsAccessibilityElementTakesThatIcon() throws {
        let grid = IconGridView()
        let choices = Array(IconChoices.symbols.prefix(20))
        grid.choices = choices
        var taken: [TabIcon] = []
        grid.take = { taken.append($0) }
        let children = try #require(grid.accessibilityChildren() as? [NSAccessibilityElement])

        let pressed = children[2].accessibilityPerformPress()

        #expect(children.count == 20)
        #expect(pressed)
        #expect(taken == [choices[2].icon])
        #expect(children[2].accessibilityRole() == .button)
    }

    @Test func theGridKeepsItsAccessibilityElementsUntilItsChoicesChange() throws {
        let grid = IconGridView()
        grid.choices = Array(IconChoices.symbols.prefix(20))
        let first = try #require(grid.accessibilityChildren() as? [NSAccessibilityElement])

        let again = try #require(grid.accessibilityChildren() as? [NSAccessibilityElement])
        grid.choices = Array(IconChoices.symbols.prefix(10))
        let after = try #require(grid.accessibilityChildren() as? [NSAccessibilityElement])

        #expect(zip(first, again).allSatisfy { $0 === $1 })
        #expect(after.count == 10)
        #expect(after[0] !== first[0])
    }

    @Test func theChosenIconsAccessibilityElementIsSelected() throws {
        let grid = IconGridView()
        let choices = Array(IconChoices.symbols.prefix(20))
        grid.choices = choices
        _ = grid.accessibilityChildren()

        grid.chosen = choices[4].icon

        let children = try #require(grid.accessibilityChildren() as? [NSAccessibilityElement])
        #expect(children.enumerated().allSatisfy { $0.element.isAccessibilitySelected() == ($0.offset == 4) })
    }

    @Test func arrowsWalkTheIconsOnlyOnceDownHasEnteredTheGrid() throws {
        let shown = IconChoices.sections("", space: false)
        let symbols = shown[0].1
        let emoji = try #require(shown.last?.1)
        let sections = IconSectionsView()
        sections.show(shown)
        let columns = IconGridView.columns

        let before = (sections.move(across: 1, down: 0), sections.move(across: 0, down: -1), sections.litIcon)
        let entered = sections.move(across: 0, down: 1)
        let first = sections.litIcon
        _ = sections.move(across: 0, down: 1)
        let below = sections.litIcon
        _ = sections.move(across: 1, down: 0)
        let beside = sections.litIcon
        _ = sections.move(across: 0, down: -1)
        _ = sections.move(across: -1, down: 0)
        let back = sections.litIcon
        let left = sections.move(across: 0, down: -1)

        #expect(shown.count == 2)
        #expect(before.0 == false && before.1 == false && before.2 == nil)
        #expect(entered)
        #expect(first == symbols[0].icon)
        #expect(below == symbols[columns].icon)
        #expect(beside == symbols[columns + 1].icon)
        #expect(back == symbols[0].icon)
        #expect(left)
        #expect(sections.litIcon == nil)
        #expect(!emoji.isEmpty)
    }

    @Test func downPastTheLastRowOfOneGridLightsTheNextGrid() throws {
        let symbols = Array(IconChoices.symbols.prefix(11))
        let emoji = Array(IconChoices.emoji.prefix(5))
        let sections = IconSectionsView()
        sections.show([("Symbols", symbols), ("Emoji", emoji)])

        for _ in 0..<2 { _ = sections.move(across: 0, down: 1) }
        let lastRow = sections.litIcon
        _ = sections.move(across: 0, down: 1)
        let next = sections.litIcon
        _ = sections.move(across: -1, down: 0)
        let wrapped = sections.litIcon
        for _ in 0..<8 { _ = sections.move(across: 0, down: 1) }

        #expect(lastRow == symbols[9].icon)
        #expect(next == emoji[0].icon)
        #expect(wrapped == symbols[10].icon)
        #expect(sections.litIcon == emoji[1].icon)
    }

    @Test func typingAnotherSearchPutsOutTheLitIcon() {
        let sections = IconSectionsView()
        sections.show(IconChoices.sections("", space: false))
        _ = sections.move(across: 0, down: 1)

        sections.show(IconChoices.sections("star", space: false))

        #expect(sections.litIcon == nil)
    }

    @Test func downThenReturnInThePickerTakesTheLitIcon() async throws {
        let tab = page()
        let card = IconPickerCardView(browser: browser)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: IconPickerCardView.size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = card
        browser.iconPicker.pick(.tab(tab.id))
        try await Task.sleep(for: .milliseconds(150))
        card.layoutSubtreeIfNeeded()
        let field = NSTextField()
        let editor = NSTextView()

        let quiet = card.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        let untouched = browser.icon(of: .tab(tab.id))
        let down = card.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:)))
        _ = card.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:)))
        _ = card.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))

        #expect(quiet)
        #expect(untouched == nil)
        #expect(down)
        #expect(browser.icon(of: .tab(tab.id)) == IconChoices.symbols[IconGridView.columns].icon)
        #expect(browser.iconPicker.target == nil)
    }
}
