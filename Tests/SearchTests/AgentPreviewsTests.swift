import Foundation
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
struct AgentPreviewsTests {
    private let one = UUID(), two = UUID(), three = UUID()
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()

    @Test func tilesKeepTheAgentsTabOrderWhicheverTabItLeads() {
        let onB = [AgentPreviews.Listed(session: one, tabs: [a, b, c], lead: b)]
        let onC = [AgentPreviews.Listed(session: one, tabs: [a, b, c], lead: c)]

        let first = AgentPreviews.tabs(onB, focus: nil)
        let then = AgentPreviews.tabs(onC, focus: nil)

        #expect(first == [a, b, c])
        #expect(then == first)
    }

    @Test func watchingOneAgentListsOnlyItsTabs() {
        let sessions = [AgentPreviews.Listed(session: one, tabs: [a, b], lead: nil),
                        AgentPreviews.Listed(session: two, tabs: [c, d], lead: d)]

        let listed = AgentPreviews.tabs(sessions, focus: two)

        #expect(listed == [c, d])
    }

    @Test func aFullGridStillShowsEveryAgentsLeadTab() {
        let busy = (0..<8).map { _ in UUID() }
        let sessions = [AgentPreviews.Listed(session: one, tabs: busy, lead: busy[3]),
                        AgentPreviews.Listed(session: two, tabs: [a], lead: a),
                        AgentPreviews.Listed(session: three, tabs: [b, c], lead: c)]

        let listed = AgentPreviews.tabs(sessions, focus: nil, most: 4)

        #expect(listed == [busy[0], busy[3], a, c])
    }

    @Test func noAgentsListNoTabs() {
        #expect(AgentPreviews.tabs([], focus: nil).isEmpty)
        #expect(AgentPreviews.tabs([AgentPreviews.Listed(session: one, tabs: [a], lead: a)], focus: two).isEmpty)
    }

    @Test func aTabWithNoPictureYetIsDueAtOnce() {
        let now = Date()

        #expect(AgentPreviews.due(now: now, last: nil, changed: false, working: false))
    }

    @Test func aChangedPageIsPicturedAtMostOnceASecond() {
        let now = Date()

        let soon = AgentPreviews.due(now: now, last: now.addingTimeInterval(-0.5), changed: true, working: false)
        let later = AgentPreviews.due(now: now, last: now.addingTimeInterval(-AgentPreviews.quick), changed: true, working: false)

        #expect(!soon)
        #expect(later)
    }

    @Test func aPageThatHasNotChangedWaitsForTheSlowRefresh() {
        let now = Date()

        let early = AgentPreviews.due(now: now, last: now.addingTimeInterval(-5), changed: false, working: false)
        let late = AgentPreviews.due(now: now, last: now.addingTimeInterval(-AgentPreviews.slow), changed: false, working: false)
        let acting = AgentPreviews.due(now: now, last: now.addingTimeInterval(-1.5), changed: false, working: true)

        #expect(!early)
        #expect(late)
        #expect(acting)
    }

    @Test func picturesTakeTurnsFromTheTabAfterTheLastOne() {
        let order = [a, b, c, d]

        let after = AgentPreviews.next(order, due: [a, c, d], after: b)
        let wraps = AgentPreviews.next(order, due: [a, b], after: d)
        let first = AgentPreviews.next(order, due: [c], after: nil)
        let none = AgentPreviews.next(order, due: [], after: a)

        #expect(after == c)
        #expect(wraps == a)
        #expect(first == c)
        #expect(none == nil)
    }

    @Test func picturesAreTakenOnlyWhileThePreviewsShow() {
        #expect(AgentPreviews.runs(open: true, seen: true, hidden: false))
        #expect(!AgentPreviews.runs(open: false, seen: true, hidden: false))
        #expect(!AgentPreviews.runs(open: true, seen: false, hidden: false))
        #expect(!AgentPreviews.runs(open: true, seen: true, hidden: true))
    }

    @Test func theCursorIsScaledFromThePageToThePicture() {
        let spot = AgentPreviews.spot(CGPoint(x: 640, y: 200), page: CGSize(width: 1280, height: 800), picture: CGSize(width: 320, height: 200))

        #expect(spot == CGPoint(x: 160, y: 50))
    }

    @Test func aCursorBelowWhatThePictureShowsIsLeftOut() {
        let tall = CGSize(width: 1000, height: 1200)

        let cropped = AgentPreviews.spot(CGPoint(x: 500, y: 1100), page: tall, picture: CGSize(width: 200, height: 125))
        let shown = AgentPreviews.spot(CGPoint(x: 500, y: 600), page: tall, picture: CGSize(width: 200, height: 125))
        let short = AgentPreviews.spot(CGPoint(x: 100, y: 450), page: CGSize(width: 1000, height: 400), picture: CGSize(width: 200, height: 125))
        let off = AgentPreviews.spot(CGPoint(x: -10, y: 20), page: tall, picture: CGSize(width: 200, height: 125))
        let unknown = AgentPreviews.spot(CGPoint(x: 10, y: 20), page: .zero, picture: CGSize(width: 200, height: 125))

        #expect(cropped == nil)
        #expect(shown == CGPoint(x: 100, y: 120))
        #expect(short == nil)
        #expect(off == nil)
        #expect(unknown == nil)
    }

    @Test func theCursorDimsAfterItsMomentAndThenGoes() {
        let now = Date()

        #expect(AgentPreviews.cursor(now.addingTimeInterval(-1), now: now) == 1)
        #expect(AgentPreviews.cursor(now.addingTimeInterval(-5), now: now) == 0.5)
        #expect(AgentPreviews.cursor(now.addingTimeInterval(-AgentPreviews.cursorStays), now: now) == 0)
    }

    @Test func theGridGrowsFromOneLargePictureToThreeAcross() {
        #expect(AgentPreviews.columns(1) == 1)
        #expect(AgentPreviews.columns(2) == 2)
        #expect(AgentPreviews.columns(4) == 2)
        #expect(AgentPreviews.columns(9) == 3)
        #expect(AgentPreviews.width(1) > AgentPreviews.width(4))
        #expect(AgentPreviews.width(4) > AgentPreviews.width(9))
    }

    @Test func tilesFillThePopoverWithoutOverlapping() {
        for count in 1...AgentPreviews.most {
            let size = AgentPreviews.size(count)
            let frames = (0..<count).map { AgentPreviews.frame($0, count: count) }

            let inside = frames.allSatisfy { $0.minX >= AgentPreviews.inset && $0.maxX <= size.width - AgentPreviews.inset + 0.5
                && $0.minY >= AgentPreviews.inset && $0.maxY <= size.height - AgentPreviews.inset + 0.5 }
            let apart = frames.indices.allSatisfy { i in frames.indices.allSatisfy { j in i == j || !frames[i].intersects(frames[j]) } }

            #expect(inside, "count \(count)")
            #expect(apart, "count \(count)")
        }
    }

    @Test func theLineNamesTheAgentAndWhatItIsDoing() {
        #expect(AgentPreviews.line(agent: "Claude Code", acting: "Clicking") == "Claude Code · Clicking")
        #expect(AgentPreviews.line(agent: "Claude Code", acting: nil) == "Claude Code")
        #expect(AgentPreviews.line(agent: "Codex", acting: "") == "Codex")
    }

    @Test func thePreviewKeepsTheLastPointerUntilTheTabIsCleared() {
        let tab = UUID()
        let pointer = AgentPointer(target: CGRect(x: 10, y: 20, width: 30, height: 10), kind: .click, at: Date(), name: "Claude", accent: 1)

        AgentPointers.shared.point(tab, pointer)
        let kept = AgentPointers.shared.last[tab]
        AgentPointers.shared.clear(tab)

        #expect(kept == pointer)
        #expect(AgentPointers.shared.last[tab] == nil)
        #expect(AgentPointers.shared.shown[tab] == nil)
    }

    @Test func aRestingAgentLeavesItsPointerInThePreview() {
        let tab = UUID()
        let pointer = AgentPointer(target: CGRect(x: 10, y: 20, width: 30, height: 10), kind: .click, at: Date(), name: "Claude", accent: 1)

        AgentPointers.shared.point(tab, pointer)
        AgentPointers.shared.rest(tab)

        #expect(AgentPointers.shared.shown[tab] == nil)
        #expect(AgentPointers.shared.last[tab] == pointer)
        AgentPointers.shared.clear(tab)
    }

    @Test func watchAgentsIsACommandPeopleCanGiveAKey() {
        let command = Command.named("agent.watch")

        #expect(command?.title == "Watch Agents")
        #expect(command?.section == .view)
    }
}
