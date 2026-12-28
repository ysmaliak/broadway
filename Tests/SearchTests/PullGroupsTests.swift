import AppKit
import Testing
@testable import Search

@MainActor
struct PullGroupsTests {
    private func row(_ number: Int, _ list: PullList?, label: String? = nil, draft: Bool = false, stack: Int? = nil) -> LiveItem {
        var item = LiveItem(key: "https://github.com/garden/shed/pull/\(number)", title: "Pull \(number)", label: label ?? list?.label, author: "sam", list: list)
        item.on = list.map { [$0] }
        item.draft = draft ? true : nil
        if let stack {
            item.stack = LiveStack(position: stack, count: 3)
            item.branch = LiveBranch(repository: "garden/shed", base: "b", head: "h")
        }
        return item
    }

    private func numbers(_ items: [LiveItem]) -> [Int] {
        items.compactMap { Int($0.key.split(separator: "/").last ?? "") }
    }

    @Test func rowsGoToReviewOpenAndDraftInThatOrderKeepingTheirOrderInside() {
        let items = [row(1, .created), row(2, .reviewRequests), row(3, .drafts, draft: true), row(4, .teamReviews),
                     row(5, .assigned), row(6, .changed), row(7, .created, label: PullState.draft)]

        let arranged = PullGroups.arranged(items)

        #expect(numbers(arranged) == [2, 4, 6, 1, 5, 3, 7])
        #expect(arranged.map { PullGroup.of($0) } == [.review, .review, .review, .open, .open, .draft, .draft])
    }

    @Test func aGroupWithNoRowsIsLeftOut() {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        browser.leaveFiles()
        defer { browser.closeAll() }
        for number in 0..<2 {
            if number > 0 { browser.newTab() }
            browser.tabs.last?.restore(url: URL(string: "https://github.com/garden/shed/pull/\(number)")!, title: "Pull \(number)")
            browser.tabs.last?.liveItem = row(number, .created)
        }
        let tabs = browser.tabs

        let sections = PullGroups.sections(tabs)

        #expect(sections.map(\.group) == [.open])
        #expect(sections.first?.tabs.count == 2)
    }

    @Test func whatARowCameFromDecidesItsGroup() {
        #expect(PullGroup.of(row(1, .reviewRequests, label: PullState.merged)) == .review)
        #expect(PullGroup.of(row(2, .created, label: PullState.merged)) == .open)
        #expect(PullGroup.of(row(3, .reviewRequests, draft: true)) == .review)
        #expect(PullGroup.of(row(4, .involved, draft: true)) == .draft)
        #expect(PullGroup.of(row(5, nil, label: "Review again")) == .review)
        #expect(PullGroup.of(row(6, .needsAction)) == .open)
    }

    @Test func eachMemberOfAStackGoesUnderItsOwnHeading() {
        let items = [row(1, .created), row(2, .reviewRequests, stack: 3), row(3, .created, stack: 2), row(4, .drafts, draft: true, stack: 1),
                     row(5, .reviewRequests)]

        let arranged = PullGroups.arranged(items)

        #expect(numbers(arranged) == [2, 5, 1, 3, 4])
        #expect(arranged.compactMap { $0.stack?.said } == ["3/3", "2/3", "1/3"])
    }

    @Test func aBylineDropsOnlyItsGroupsOwnWord() {
        let review = PullGroup.review.ownWord
        let draft = PullGroup.draft.ownWord

        #expect(PullGroups.quieted(row(1, .reviewRequests), dropping: review).label == nil)
        #expect(PullGroups.quieted(row(1, .reviewRequests), dropping: review).byline == "sam")
        #expect(PullGroups.quieted(row(2, .teamReviews), dropping: review).label == "Team review")
        #expect(PullGroups.quieted(row(3, .changed), dropping: review).label == "Review again")
        #expect(PullGroups.quieted(row(4, .drafts, draft: true), dropping: draft).label == nil)
        #expect(PullGroups.quieted(row(5, .created, label: PullState.approved), dropping: PullGroup.open.ownWord).label == PullState.approved)
        #expect(PullGroups.quieted(row(6, .created, label: PullState.merged), dropping: review).label == PullState.merged)
        #expect(PullGroups.quieted(row(7, .reviewRequests), dropping: nil).label == "To review")
    }

    @Test func anAuthorlessRowWhoseWordGoesHasNoByline() {
        var item = row(1, .reviewRequests)
        item.author = nil

        #expect(PullGroups.quieted(item, dropping: PullGroup.review.ownWord).byline == nil)
        #expect(PullGroups.quieted(item, dropping: PullGroup.review.ownWord).spokenByline == nil)
    }

    @Test func aSubheadingSaysItsNameAndCount() {
        #expect(PullGroup.review.spoken(3) == "To review, 3 pull requests")
        #expect(PullGroup.draft.spoken(1) == "Draft, 1 pull request")
    }

    @Test func foldingTogglesOneGroupAndKeepsTheOrder() {
        let once = PullGroups.toggled([], .draft)
        let twice = PullGroups.toggled(once, .review)
        let back = PullGroups.toggled(twice, .draft)

        #expect(once == ["draft"])
        #expect(twice == ["review", "draft"])
        #expect(back == ["review"])
    }

    @Test func foldedGroupsAreSavedAndReadBack() throws {
        var group = TabGroup(id: UUID(), name: "PRs", collapsed: false, live: true)
        group.foldedStates = ["open", "draft"]

        let read = try JSONDecoder().decode(TabGroup.self, from: JSONEncoder().encode(group))
        let old = try JSONDecoder().decode(TabGroup.self, from: Data(#"{"id":"\#(UUID().uuidString)","name":"PRs","collapsed":false}"#.utf8))

        #expect(read.foldedStates == ["open", "draft"])
        #expect(PullGroups.folded(read) == [.open, .draft])
        #expect(old.foldedStates.isEmpty)
    }

    @Test func groupingIsOnForPullRequestFoldersUnlessTurnedOff() throws {
        let pulls = LiveFolder(space: UUID(), name: "PRs", source: .pullRequests)
        var off = pulls
        off.byStatus = false
        let feed = LiveFolder(space: UUID(), name: "News", source: LiveSource(kind: .feed, address: "https://example.com/feed.xml"))
        var saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(pulls)) as? [String: Any] ?? [:]
        saved["byStatus"] = nil
        let old = try JSONDecoder().decode(LiveFolder.self, from: JSONSerialization.data(withJSONObject: saved))

        #expect(pulls.groupsByStatus)
        #expect(old.groupsByStatus)
        #expect(!off.groupsByStatus)
        #expect(!feed.groupsByStatus)
    }
}

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
final class PullGroupsFolderTests {
    private var browser: Browser!

    init() async throws {
        keepSetting(Shared.prefs, \.liveFolders, "live.on")
        addTeardownBlock { await self.tearDown() }
        setenv("SEARCH_PROBE", "1", 1)
        browser = Browser(record: WindowRecord())
        browser.leaveFiles()
        browser.prefs.liveFolders = true
        for folder in LiveFolders.shared.folders { LiveFolders.shared.remove(folder.id) }
    }

    private func tearDown() async {
        for folder in LiveFolders.shared.folders { LiveFolders.shared.remove(folder.id) }
        browser.prefs.liveFolders = false
        browser.closeAll()
        browser = nil
    }

    private func row(_ number: Int, _ list: PullList, draft: Bool = false) -> LiveItem {
        var item = LiveItem(key: "https://github.com/garden/shed/pull/\(number)", title: "Pull \(number)", label: list.label, author: "sam", list: list)
        item.on = [list]
        item.draft = draft ? true : nil
        return item
    }

    private func filled() -> LiveFolder {
        let made = LiveFolders.shared.add(name: "PRs", source: .pullRequests, space: browser.spaceID)
        let items = [row(1, .created), row(2, .reviewRequests), row(3, .drafts, draft: true), row(4, .assigned), row(5, .changed)]
        LiveFolders.shared.apply(.items(items, nil), to: made.id)
        browser.syncLive()
        return made
    }

    private func keys(_ id: UUID) -> [String] {
        browser.tabs(in: id).compactMap(\.liveKey).map { String($0.split(separator: "/").last ?? "") }
    }

    @Test func aGroupedFolderListsToReviewThenOpenThenDraft() {
        let made = filled()

        #expect(keys(made.id) == ["2", "5", "1", "4", "3"])
    }

    @Test func foldingDraftsNeverHidesTheOpenBaseOfAStack() throws {
        let live = LiveFolders.shared
        let made = live.add(name: "PRs", source: .pullRequests, space: browser.spaceID)
        var items = (1...4).map { number in
            var item = row(number, .created, draft: number > 1)
            item.branch = LiveBranch(repository: "garden/shed", base: "b", head: "h", stack: 42, position: number)
            return item
        }
        items[0].label = PullState.approved
        live.apply(.items(LiveStacks.arranged(items), nil), to: made.id)
        browser.syncLive()
        let index = try #require(browser.tabGroups.firstIndex { $0.id == made.id })
        browser.tabGroups[index].collapsed = false
        let tabs = browser.tabs(in: made.id)
        #expect(keys(made.id) == ["1", "4", "3", "2"])
        #expect(PullGroups.sections(tabs).map { $0.tabs.count } == [1, 3])
        #expect(tabs.first?.liveItem?.stack?.said == "1/4")
        #expect(tabs.first?.liveItem?.label == PullState.approved)
        browser.toggleStack(tabs[1].id, in: made.id)
        #expect(browser.visibleTabs(in: browser.tabGroups[index]).map(\.id) == [tabs[0].id, tabs[1].id])
        browser.toggleState(.draft, in: made.id)
        #expect(browser.visibleTabs(in: browser.tabGroups[index]).map(\.id) == [tabs[0].id])

        live.pageSays(.open, at: try #require(URL(string: items[1].key)), space: browser.spaceID)
        browser.syncLive()
        #expect(keys(made.id) == ["2", "1", "4", "3"])
        #expect(browser.visibleTabs(in: browser.tabGroups[index]).map(\.id) == [tabs[3].id, tabs[0].id])
        #expect(PullGroups.groups(browser.tabs(in: made.id))[tabs[3].id] == .open)
    }

    @Test func turnedOffTheFolderListsItsRowsAsBefore() throws {
        let made = filled()
        let before = try #require(LiveFolders.shared.folder(made.id))
        let today = LiveOrder.shown(before.items, by: before.order).map { String($0.key.split(separator: "/").last ?? "") }

        LiveFolders.shared.setGroupsByStatus(made.id, false)
        browser.syncLive()

        #expect(LiveFolders.shared.folder(made.id)?.byStatus == false)
        #expect(keys(made.id) == today)
        let group = try #require(browser.tabGroups.first { $0.id == made.id })
        #expect(!Browser.groupsByStatus(group))
        #expect(Browser.statusSections(browser.drawnTabs(in: group), in: group, grouped: false) == nil)
    }

    @Test func aFeedFolderCannotGroupByStatus() {
        let feed = LiveFolders.shared.add(name: "News", source: LiveSource(kind: .feed, address: "https://example.com/feed.xml"), space: browser.spaceID)

        LiveFolders.shared.setGroupsByStatus(feed.id, false)

        #expect(LiveFolders.shared.folder(feed.id)?.byStatus == nil)
        #expect(LiveFolders.shared.folder(feed.id)?.groupsByStatus == false)
    }

    @Test func rowsOfAFoldedGroupAreSkippedByTabSwitchingAndNumbers() throws {
        let made = filled()
        let index = try #require(browser.tabGroups.firstIndex { $0.id == made.id })
        browser.tabGroups[index].collapsed = false
        let inside = browser.tabs(in: made.id)
        let outside = try #require(browser.tabs.first { $0.groupID == nil })
        browser.select(outside)

        browser.toggleState(.open, in: made.id)

        let folded = Set(inside.filter { ["1", "4"].contains($0.liveKey?.split(separator: "/").last.map(String.init)) }.map(\.id))
        #expect(browser.tabGroups[index].foldedStates == ["open"])
        #expect(folded.count == 2)
        #expect(browser.visibleTabs(in: browser.tabGroups[index]).allSatisfy { !folded.contains($0.id) })
        #expect(browser.shownTabs.allSatisfy { !folded.contains($0.id) })
        #expect(browser.tabShortcutTargets.allSatisfy { !folded.contains($0.tab.id) })
        #expect(browser.shownTabs.filter { $0.groupID == made.id }.count == 3)

        browser.toggleState(.open, in: made.id)

        #expect(browser.tabGroups[index].foldedStates.isEmpty)
        #expect(browser.shownTabs.filter { $0.groupID == made.id }.count == 5)
    }

    @Test func theTabInFrontStaysInAFoldedGroup() throws {
        let made = filled()
        let index = try #require(browser.tabGroups.firstIndex { $0.id == made.id })
        browser.tabGroups[index].collapsed = false
        let draft = try #require(browser.tabs(in: made.id).last)
        browser.select(draft)

        browser.toggleState(.draft, in: made.id)

        #expect(browser.visibleTabs(in: browser.tabGroups[index]).contains { $0.id == draft.id })
    }

    private func column(_ made: LiveFolder) throws -> (SideColumnView, NSWindow, [Tab]) {
        _ = NSApplication.shared
        let index = try #require(browser.tabGroups.firstIndex { $0.id == made.id })
        browser.tabGroups[index].collapsed = false
        browser.select(try #require(browser.tabs.first { $0.groupID == nil }))
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 258, height: 700), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        browser.window = window
        let column = SideColumnView(browser: browser)
        window.contentView = column
        column.layoutSubtreeIfNeeded()
        let open = browser.tabs(in: made.id).filter { ["1", "4"].contains($0.liveKey?.split(separator: "/").last.map(String.init)) }
        return (column, window, open)
    }

    private func shown(_ tabs: [Tab], in column: NSView) -> [TabRowView] {
        tabs.flatMap { tab in column.kitSubviews(of: TabRowView.self).filter { $0.tab?.id == tab.id && $0.window != nil && !$0.pooled } }
    }

    private func toggle(_ state: PullGroup, _ made: LiveFolder, _ column: NSView) {
        browser.toggleState(state, in: made.id)
        column.layoutSubtreeIfNeeded()
        CATransaction.flush()
    }

    @Test func aGroupsRowsStandStillWhileOneEdgeClosesOverThemAndOpensTheSameWay() async throws {
        let made = filled()
        let (column, window, open) = try column(made)
        defer {
            window.contentView = nil
            window.close()
        }
        let before = shown(open, in: column)
        let pitch = before.count == 2 ? abs(before[1].frame.minY - before[0].frame.minY) : 0

        toggle(.open, made, column)
        let moved = before.map { $0.layer?.animation(forKey: "retire.transform") != nil }
        let masked = before.map { $0.layer?.mask != nil }
        let edges = before.map { $0.layer?.mask?.animation(forKey: "bounds.size") as? CABasicAnimation }
        let from = edges.map { ($0?.fromValue as? NSValue)?.sizeValue.height ?? 0 }
        let to = edges.map { ($0?.toValue as? NSValue)?.sizeValue.height ?? -1 }
        let end = CACurrentMediaTime() + 3
        while CACurrentMediaTime() < end, before.contains(where: { $0.superview != nil }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let gone = before.allSatisfy { $0.superview == nil }

        toggle(.open, made, column)
        let after = shown(open, in: column)
        let opening = after.map { (($0.layer?.mask?.animation(forKey: "bounds.size") as? CABasicAnimation)?.fromValue as? NSValue)?.sizeValue.height ?? -1 }

        #expect(pitch > 0)
        #expect(masked == [true, true])
        #expect(moved == [false, false])
        #expect(from.allSatisfy { abs($0 - 2 * pitch) < 0.5 })
        #expect(to == [0, 0])
        #expect(gone)
        #expect(after.count == 2)
        #expect(after.allSatisfy { $0.layer?.mask != nil && $0.layer?.animation(forKey: "enter.opacity") != nil })
        #expect(after.allSatisfy { $0.layer?.animation(forKey: "enter.transform") == nil })
        #expect(opening == [0, 0])
    }

    @Test func aFoldTurnedBackHalfwayOpensTheSameRowsAgain() throws {
        let made = filled()
        let (column, window, open) = try column(made)
        defer {
            window.contentView = nil
            window.close()
        }
        let before = shown(open, in: column)

        toggle(.open, made, column)
        toggle(.open, made, column)
        let after = shown(open, in: column)

        #expect(before.count == 2)
        #expect(after.count == 2)
        #expect(zip(before, after).allSatisfy { $0 === $1 })
        #expect(after.allSatisfy { $0.layer?.animation(forKey: "retire.opacity") == nil && $0.layer?.animation(forKey: "enter.opacity") != nil })
        #expect(after.allSatisfy { $0.isAccessibilityElement() })

        toggle(.open, made, column)

        #expect(before.allSatisfy { $0.layer?.animation(forKey: "retire.opacity") != nil && $0.layer?.animation(forKey: "enter.opacity") == nil })
    }

    @Test func theFrontRowStaysWhileTheRestOfItsGroupFoldsShut() throws {
        let made = filled()
        let (column, window, open) = try column(made)
        defer {
            window.contentView = nil
            window.close()
        }
        browser.select(open[1])
        column.layoutSubtreeIfNeeded()
        let before = shown(open, in: column)
        let pitch = before.count == 2 ? abs(before[1].frame.minY - before[0].frame.minY) : 0

        toggle(.open, made, column)
        let rise = ((before.first?.layer?.animation(forKey: "retire.transform") as? CABasicAnimation)?.toValue as? NSValue)?.caTransform3DValue.m42 ?? 0

        #expect(before.count == 2)
        #expect(pitch > 0)
        #expect(abs(abs(rise) - pitch) < 0.5)
        #expect(before.first?.layer?.mask != nil)
        #expect(before.first?.layer?.animation(forKey: "retire.opacity") != nil)
        #expect(before.last?.layer?.mask == nil)
        #expect(before.last?.layer?.animation(forKey: "retire.opacity") == nil)
        #expect(before.last?.isAccessibilityElement() == true)
        #expect(browser.visibleTabs(in: try #require(browser.tabGroups.first { $0.id == made.id })).contains { $0.id == open[1].id })
    }

    private func redraw(_ column: NSView) {
        for page in column.kitSubviews(of: SidePageView.self) { page.needsLayout = true }
        column.layoutSubtreeIfNeeded()
        CATransaction.flush()
    }

    @Test func aRowThatChangesGroupFoldsShutThereAndOpensInItsNewPlace() throws {
        let made = filled()
        let (column, window, _) = try column(made)
        defer {
            window.contentView = nil
            window.close()
        }
        let draft = try #require(browser.tabs(in: made.id).first { $0.liveKey?.hasSuffix("/3") == true })
        let old = try #require(shown([draft], in: column).first)

        LiveFolders.shared.apply(.items([row(1, .created), row(2, .reviewRequests), row(3, .created), row(4, .assigned), row(5, .changed)], nil),
                                 to: made.id)
        browser.syncLive()
        redraw(column)
        let new = shown([draft], in: column).first { $0 !== old }

        #expect(keys(made.id) == ["2", "5", "1", "3", "4"])
        #expect(old.superview != nil)
        #expect(old.layer?.mask != nil)
        #expect(old.layer?.animation(forKey: "retire.opacity") != nil)
        #expect(new != nil)
        #expect(new?.layer?.mask != nil)
        #expect(new?.layer?.animation(forKey: "enter.opacity") != nil)
        #expect(new?.layer?.animation(forKey: "position") == nil)
        #expect(column.kitSubviews(of: StateHeadingView.self).filter { $0.window != nil && $0.isAccessibilityElement() }.count == 2)
    }

    @Test func groupingTurnedOnDrawsTheRowsInTheirGroupsAtOnce() throws {
        let made = filled()
        LiveFolders.shared.setGroupsByStatus(made.id, false)
        browser.syncLive()
        let (column, window, _) = try column(made)
        defer {
            window.contentView = nil
            window.close()
        }
        let tabs = browser.tabs(in: made.id)
        let flat = keys(made.id)

        LiveFolders.shared.setGroupsByStatus(made.id, true)
        redraw(column)
        let drawn = tabs.compactMap { tab -> (String, CGFloat)? in
            guard let view = shown([tab], in: column).first(where: { $0.layer?.animation(forKey: "retire.opacity") == nil }) else { return nil }
            return (String(tab.liveKey?.split(separator: "/").last ?? ""), view.frame.minY)
        }.sorted { $0.1 < $1.1 }.map(\.0)
        let heads = column.kitSubviews(of: StateHeadingView.self).filter { $0.window != nil }

        #expect(flat != ["2", "5", "1", "4", "3"])
        #expect(keys(made.id) == flat)
        #expect(drawn == ["2", "5", "1", "4", "3"])
        #expect(heads.count == 3)
        #expect(heads.allSatisfy { $0.layer?.mask != nil })
    }

    @Test func aSubheadingOpensItsFoldersMenu() throws {
        _ = NSApplication.shared
        let made = filled()
        let index = try #require(browser.tabGroups.firstIndex { $0.id == made.id })
        browser.tabGroups[index].collapsed = false
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 258, height: 700), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        browser.window = window
        let column = SideColumnView(browser: browser)
        window.contentView = column
        defer {
            window.contentView = nil
            window.close()
        }
        column.layoutSubtreeIfNeeded()
        let heading = try #require(column.kitSubviews(of: StateHeadingView.self).first { $0.window != nil })
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))

        let titles = heading.menu(for: event)?.items.map(\.title) ?? []

        #expect(titles.contains("Group by Status"))
    }

    @Test func aRowCannotBeDraggedIntoAnotherGroup() throws {
        let made = filled()
        let tabs = browser.tabs(in: made.id)
        let review = tabs[0], otherReview = tabs[1], open = tabs[2]

        #expect(browser.liveDrop(GroupDropTarget(group: made.id, member: open.id), carrying: review) == nil)
        #expect(browser.liveDrop(GroupDropTarget(group: made.id, member: otherReview.id), carrying: review) != nil)
    }
}
