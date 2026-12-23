import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
final class DropLandingTests {
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private var browsers: [Browser] = []
    private var restorePreferences: (() -> Void)?

    init() {
        addTeardownBlock { await self.tearDown() }
    }

    private func tearDown() {
        for browser in browsers {
            for tab in browser.tabs where tab.pin != nil { browser.unpin(tab) }
            browser.closeAll()
            Pins.forget(browser.spaceID)
        }
        browsers = []
        restorePreferences?()
    }

    private func makeBrowser(count: Int) -> Browser {
        _ = NSApplication.shared
        let prefs = Shared.prefs
        if restorePreferences == nil {
            let held = (prefs.splitView, prefs.usesSpaces, prefs.sharesPins)
            restorePreferences = { (prefs.splitView, prefs.usesSpaces, prefs.sharesPins) = held }
        }
        (prefs.splitView, prefs.usesSpaces, prefs.sharesPins) = (true, false, false)
        let browser = Browser(record: WindowRecord())
        browser.closeAll()
        let space = Space(id: UUID(), name: "Landing", colour: 0, sharesSignIns: true)
        browser.spaces = [space]
        browser.spaceID = space.id
        browsers.append(browser)
        for n in 0..<count {
            if browser.tabs.count <= n { browser.newTab() }
            browser.tabs.last?.restore(url: URL(string: "about:blank#landing-\(n)")!, title: "\(n)")
        }
        #expect(browser.tabs.count == count)
        return browser
    }

    private func shuffled(_ dice: inout Dice) -> Browser {
        let browser = makeBrowser(count: 10)
        let t = browser.tabs
        browser.select(t[9])
        if Bool.random(using: &dice) { browser.newFolder(named: "empty", editing: false) }
        var folders: [UUID] = []
        for tab in t.prefix(9) where Int.random(in: 0..<3, using: &dice) == 0 {
            if let folder = folders.randomElement(using: &dice), Bool.random(using: &dice) {
                browser.move(tab, toGroup: folder)
            } else {
                let parent = Int.random(in: 0..<3, using: &dice) == 0 ? folders.randomElement(using: &dice) : nil
                let id = browser.addTabGroup(containing: tab, inside: parent, pinned: parent == nil && Int.random(in: 0..<4, using: &dice) == 0 ? true : nil)
                if browser.tabGroups.contains(where: { $0.id == id }) { folders.append(id) }
            }
        }
        browser.editingGroupID = nil
        for id in folders where Int.random(in: 0..<4, using: &dice) == 0 { browser.toggleTabGroup(id) }
        let loose = browser.tabs.filter { browser.group(of: $0) == nil }
        if loose.count > 4, Bool.random(using: &dice) { browser.pair(loose[1], with: loose[2], onLeft: Bool.random(using: &dice)) }
        return browser
    }

    private func told(_ items: [Browser.ListItem], _ browser: Browser) -> [String] {
        items.map { item in
            switch item {
            case .tab(let id): browser.tabs.first { $0.id == id }?.title ?? "?"
            case .folder(let id): "F-" + (browser.tabGroups.first { $0.id == id }.map { String($0.id.uuidString.prefix(4)) } ?? "gone")
            }
        }
    }

    private func landed(_ items: [Browser.ListItem], _ moving: [Browser.ListItem], before: Browser.ListItem?, in browser: Browser) -> [Browser.ListItem] {
        var out = items.filter { !moving.contains($0) }
        let at = before.flatMap { before in out.firstIndex(of: before) } ?? out.count
        out.insert(contentsOf: moving, at: at)
        let folders = Set(browser.tabGroups.map(\.id))
        return out.filter { item in if case .folder(let id) = item { folders.contains(id) } else { true } }
    }

    @Test(arguments: 1...60) func aTabLandsBeforeTheItemTheLineStoodOn(seed: Int) {
        var dice = Dice(state: UInt64(seed))
        let browser = shuffled(&dice)
        for _ in 0..<6 {
            let rows = browser.displayedTabs.filter { $0.pin == nil }
            guard let tab = rows.randomElement(using: &dice) else { continue }
            let items = browser.listItems(browser.displayedTabs)
            let before = ([nil] + items.map(Optional.some)).filter { $0 != .tab(tab.id) }.randomElement(using: &dice) ?? nil
            let start = told(items, browser)
            let from = browser.group(of: tab)
            let shown = browser.landing(before, carrying: [tab.id])
            if from == nil { browser.moveLoose(tab, before: before) } else { browser.moveOut(tab, before: before) }
            let now = browser.listItems(browser.displayedTabs)
            let wanted = landed(items, [.tab(tab.id)], before: shown, in: browser)
            #expect(now == wanted, "seed \(seed): \(tab.title) from \(from == nil ? "list" : "folder") before \(before.map { told([$0], browser)[0] } ?? "end"), \(start) became \(told(now, browser)), wanted \(told(wanted, browser))")
        }
    }

    @Test(arguments: 1...40) func pickedTabsLandTogetherBeforeTheItemTheLineStoodOn(seed: Int) {
        var dice = Dice(state: UInt64(1000 + seed))
        let browser = shuffled(&dice)
        for _ in 0..<5 {
            let rows = browser.displayedTabs.filter { $0.pin == nil }
            let chosen = rows.filter { _ in Int.random(in: 0..<3, using: &dice) == 0 }
            guard !chosen.isEmpty else { continue }
            let items = browser.listItems(browser.displayedTabs)
            let moving = chosen.map { Browser.ListItem.tab($0.id) }
            let before = ([nil] + items.map(Optional.some)).filter { item in !moving.contains { $0 == item } }.randomElement(using: &dice) ?? nil
            let start = told(items, browser)
            let shown = browser.landing(before, carrying: Set(chosen.map(\.id)))
            browser.moveBlock(chosen, to: .loose(LoosePlace(before: before)))
            let now = browser.listItems(browser.displayedTabs)
            let wanted = landed(items, moving, before: shown, in: browser)
            #expect(now == wanted, "seed \(seed): \(chosen.map(\.title)) before \(before.map { told([$0], browser)[0] } ?? "end"), \(start) became \(told(now, browser)), wanted \(told(wanted, browser))")
        }
    }

    @Test(arguments: 1...40) func aTabLandsBesideTheMemberTheLineStoodOn(seed: Int) {
        var dice = Dice(state: UInt64(2000 + seed))
        let browser = shuffled(&dice)
        for _ in 0..<6 {
            let rows = browser.displayedTabs.filter { $0.pin == nil }
            let members = rows.filter { browser.group(of: $0) != nil }
            guard let tab = rows.randomElement(using: &dice),
                  let member = members.filter({ $0.id != tab.id }).randomElement(using: &dice), let group = browser.group(of: member) else { continue }
            let after = Bool.random(using: &dice)
            var wanted = browser.tabs(in: group).filter(browser.standsInRow).map(\.id).filter { $0 != tab.id }
            wanted.insert(tab.id, at: wanted.firstIndex(of: member.id)! + (after ? 1 : 0))
            let others = browser.listItems(browser.displayedTabs).filter { $0 != .tab(tab.id) }
            browser.move(tab, toGroup: GroupDropTarget(group: group, member: member.id, after: after))
            #expect(browser.tabs(in: group).filter(browser.standsInRow).map(\.id) == wanted, "seed \(seed)")
            let folders = Set(browser.tabGroups.map(\.id))
            #expect(browser.listItems(browser.displayedTabs) == others.filter { !$0.isFolder || folders.contains($0.id) }, "seed \(seed): nothing else moved")
        }
    }
}
