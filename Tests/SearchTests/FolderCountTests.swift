import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
struct FolderCountTests {
    @Test func aFoldedFolderShowsItsCountAndAnOpenOneDoesNot() {
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let folded = TabGroup(id: UUID(), name: "Reading", collapsed: true)
        let open = TabGroup(id: UUID(), name: "Design", collapsed: false)
        let shut = GroupHeadingView(frame: NSRect(x: 0, y: 0, width: 240, height: GroupHeadingView.height))
        let wide = GroupHeadingView(frame: NSRect(x: 0, y: 0, width: 240, height: GroupHeadingView.height))

        shut.show(folded, in: browser)
        shut.count = 4
        wide.show(open, in: browser)
        wide.count = 3

        #expect(shut.showsCount)
        #expect(!wide.showsCount)
    }

    @Test func anEmptyFoldedFolderShowsNoCount() {
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let folded = TabGroup(id: UUID(), name: "Empty", collapsed: true)
        let heading = GroupHeadingView(frame: NSRect(x: 0, y: 0, width: 240, height: GroupHeadingView.height))

        heading.show(folded, in: browser)
        heading.count = 0

        #expect(!heading.showsCount)
    }

    private func nested() throws -> (Browser, NSWindow, SideColumnView, folders: [UUID]) {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        for word in ["one", "two", "three", "four", "five", "six", "seven", "eight"] {
            if browser.tabs.last?.isBlank == false { browser.newTab() }
            browser.tabs.last?.restore(url: URL(string: "about:blank#\(word)")!, title: word)
        }
        let tabs = browser.tabs
        let outer = try #require(browser.newFolder(with: [tabs[0], tabs[1]], named: "Trips", editing: false))
        let inner = try #require(browser.newFolder(with: [tabs[2], tabs[3], tabs[4]], inside: outer, named: "Lisbon", editing: false))
        let kept = try #require(browser.newFolder(with: [tabs[5]], named: "Reading", editing: false))
        browser.setFolderPinned(kept, true)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 258, height: 700), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let column = SideColumnView(browser: browser)
        window.contentView = column
        column.layoutSubtreeIfNeeded()
        return (browser, window, column, [outer, inner, kept])
    }

    private func drawn(_ column: SideColumnView) -> [String: NSRect] {
        var frames: [String: NSRect] = [:]
        for row in column.kitSubviews(of: TabRowView.self) where row.window != nil && !row.isHiddenOrHasHiddenAncestor {
            guard let tab = row.tab else { continue }
            frames["row " + tab.title] = row.convert(row.bounds, to: column)
        }
        for heading in column.kitSubviews(of: GroupHeadingView.self) where heading.window != nil && !heading.isHiddenOrHasHiddenAncestor {
            guard let group = heading.group else { continue }
            frames["folder \(group.name) \(heading.count)"] = heading.convert(heading.bounds, to: column)
        }
        return frames
    }

    private func pass(_ column: SideColumnView) throws -> SidePageView {
        let page = try #require(column.kitSubviews(of: SidePageView.self).first { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor })
        page.needsLayout = true
        column.layoutSubtreeIfNeeded()
        return page
    }

    @Test func aLayoutPassWorksOutEachFoldersTabsOnce() throws {
        let (browser, window, column, folders) = try nested()
        defer {
            window.contentView = nil
            window.close()
            browser.closeAll()
        }

        let page = try pass(column)

        #expect(Set(page.visibleAsks.keys) == Set(folders))
        #expect(page.visibleAsks.values.allSatisfy { $0 == 1 }, "\(page.visibleAsks.values.sorted())")
    }

    @Test func aPassThatRemembersItsFoldersDrawsWhatAPassThatAsksEachTimeDraws() throws {
        let (browser, window, column, _) = try nested()
        defer {
            SidePageView.keepsPass = true
            window.contentView = nil
            window.close()
            browser.closeAll()
        }
        _ = try pass(column)
        let remembered = drawn(column)

        SidePageView.keepsPass = false
        let page = try pass(column)
        let asked = drawn(column)

        #expect(remembered.count == 11)
        #expect(remembered == asked)
        #expect(page.visibleAsks.values.contains { $0 > 1 })
    }

    @Test func nestedFoldersCountEveryTabInsideThem() throws {
        let (browser, window, column, _) = try nested()
        defer {
            window.contentView = nil
            window.close()
            browser.closeAll()
        }

        _ = try pass(column)

        let names = Set(drawn(column).keys.filter { $0.hasPrefix("folder") })
        #expect(names == ["folder Trips 5", "folder Lisbon 3", "folder Reading 1"])
    }
}
