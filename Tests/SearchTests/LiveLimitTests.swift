import Foundation
import Testing
@testable import Search

@MainActor
struct LiveLimitTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func pulls(_ range: ClosedRange<Int>, list: PullList) -> [LiveItem] {
        range.map { LiveItem(key: "https://github.com/acme/rocket/pull/\($0)", title: "Pull \($0)", list: list) }
    }

    private func linear(_ issues: [[String: Any]], field: String = "assignedIssues", more: Bool = false, cursor: String? = nil) throws -> Data {
        let info: [String: Any] = ["hasNextPage": more, "endCursor": cursor as Any]
        return try JSONSerialization.data(withJSONObject: ["data": ["viewer": ["id": "me", field: ["nodes": issues, "pageInfo": info]]]])
    }

    private func issue(_ id: String) -> [String: Any] {
        ["identifier": id, "title": id, "url": "https://linear.app/acme/issue/\(id)/x", "updatedAt": "2027-01-15T08:00:00.000Z",
         "state": ["name": "Todo", "type": "unstarted", "position": 1]]
    }

    private func page(_ numbers: ClosedRange<Int>, next: String?) -> LiveReader.Answer {
        var read = LiveRead(items: pulls(numbers, list: .created), marked: true)
        read.next = next
        return .read(read)
    }

    private func followed(_ pages: [String: LiveReader.Answer], from first: String = "https://github.com/pulls?page=1") async -> (LiveReader.Answer, [String]) {
        var asked: [String] = []
        let answer = await LiveReader.followed(URL(string: first)!) { url in
            asked.append(url.absoluteString)
            return pages[url.absoluteString] ?? .failed
        }
        return (answer, asked)
    }

    @Test func aLongListKeepsEveryRow() {
        let feed = LiveFolder(space: UUID(), name: "Feed", source: LiveSource(kind: .feed, address: "https://example.com/feed"))
        let pullRequests = LiveFolder(space: UUID(), name: "PRs", source: .pullRequests)

        let read = LiveTrust.after(feed, .items((1...40).map { LiveItem(key: "https://example.com/\($0)", title: "\($0)") }, nil), now: now)
        let listed = LiveTrust.after(pullRequests, .read(LiveRead(items: pulls(1...300, list: .created), marked: true)), now: now)

        #expect(read.items.count == 40)
        #expect(listed.items.count == 300)
    }

    @Test func nextPagesAreReadToTheEndOfTheList() async {
        let (answer, asked) = await followed([
            "https://github.com/pulls?page=1": page(1...25, next: "https://github.com/pulls?page=2"),
            "https://github.com/pulls?page=2": page(26...50, next: "https://github.com/pulls?page=3"),
            "https://github.com/pulls?page=3": page(51...60, next: nil),
        ])

        guard case .read(let read) = answer else { Issue.record("\(answer)"); return }
        #expect(read.items.count == 60)
        #expect(read.whole && read.marked && read.next == nil)
        #expect(asked.count == 3)
    }

    @Test func aRepeatedPageStopsTheReadWithoutDroppingLaterRows() async {
        let (looped, loopAsked) = await followed([
            "https://github.com/pulls?page=1": page(1...25, next: "https://github.com/pulls?page=2"),
            "https://github.com/pulls?page=2": page(26...50, next: "https://github.com/pulls?page=1"),
        ])
        let (same, sameAsked) = await followed([
            "https://github.com/pulls?page=1": page(1...25, next: "https://github.com/pulls?page=2"),
            "https://github.com/pulls?page=2": page(1...25, next: "https://github.com/pulls?page=3"),
            "https://github.com/pulls?page=3": page(26...50, next: nil),
        ])

        #expect(looped.found?.count == 50 && loopAsked.count == 2)
        #expect(same.found?.count == 25 && sameAsked.count == 2)
        #expect(!looped.whole && !same.whole)
        var folder = LiveFolder(space: UUID(), name: "PRs", source: .pullRequests)
        folder.items = pulls(1...43, list: .created)
        #expect(LiveTrust.after(folder, same, now: now).items.map(\.key) == folder.items.map(\.key))
    }

    @Test func aNextPageOnAnotherSiteIsNotRead() async {
        let (answer, asked) = await followed([
            "https://github.com/pulls?page=1": page(1...25, next: "https://example.com/pulls?page=2"),
        ])

        #expect(answer.found?.count == 25 && asked.count == 1)
    }

    @Test func aLaterPageThatIsLimitedLimitsTheWholeList() async {
        let (answer, _) = await followed([
            "https://github.com/pulls?page=1": page(1...25, next: "https://github.com/pulls?page=2"),
            "https://github.com/pulls?page=2": .missed(LiveMiss(cause: .limited, wait: 60)),
        ])

        #expect(answer == .missed(LiveMiss(cause: .limited, wait: 60)))
    }

    @Test func todayStartsAtMidnightWhereThePersonIs() {
        let kazakh = TimeZone(identifier: "Asia/Almaty")!
        let pacific = TimeZone(identifier: "America/Los_Angeles")!
        let moment = ISO8601DateFormatter().date(from: "2027-01-15T02:30:00Z")!

        #expect(LiveSource.since(1, now: moment, zone: kazakh) == "2027-01-15T00:00:00+05:00")
        #expect(LiveSource.since(1, now: moment, zone: pacific) == "2027-01-14T00:00:00-08:00")
        #expect(LiveSource.since(7, now: moment, zone: kazakh) == "2027-01-09T00:00:00+05:00")
        let source = LiveSource(kind: .repository, address: "https://github.com/a/b/pulls", range: .today)
        #expect(source.reading(at: moment, zone: pacific)?.absoluteString
            == "https://github.com/a/b/pulls?q=is%3Apr+is%3Aopen+updated%3A%3E%3D2027-01-14T00%3A00%3A00-08%3A00")
    }

    @Test func aLinearListSaysWhenThereIsMore() throws {
        let page = try #require(LinearAPI.page(from: try linear([issue("A-1")], more: true, cursor: "c1"), list: .assigned))

        #expect(page.more)
        #expect(page.cursor == "c1")
        #expect(String(decoding: LinearAPI.body(for: .assigned), as: UTF8.self).contains("pageInfo { hasNextPage endCursor }"))
        #expect(String(decoding: LinearAPI.body(for: .inbox, after: "c1"), as: UTF8.self).contains(#""after":"c1""#))
        #expect(String(decoding: LinearAPI.body(for: .assigned, after: "c1"), as: UTF8.self).contains(#""after":"c1""#))
        #expect(String(decoding: LinearAPI.body(for: .cycle("ENG"), after: "c1"), as: UTF8.self).contains(#""after":"c1""#))
    }

    @Test func aTeamNotFoundIsAFailedReadAndACycleNotRunningIsSaid() throws {
        let none = try JSONSerialization.data(withJSONObject: ["data": ["viewer": ["id": "me"], "teams": ["nodes": []]]])
        let idle = try JSONSerialization.data(withJSONObject: ["data": ["viewer": ["id": "me"], "teams": ["nodes": [["id": "t", "activeCycle": NSNull()]]]]])

        #expect(LinearAPI.page(from: none, list: .cycle("ENG")) == nil)
        let page = try #require(LinearAPI.page(from: idle, list: .cycle("ENG")))
        #expect(page.noCycle && page.items.isEmpty)
        var folder = LiveFolder(space: UUID(), name: "Cycle", source: LiveSource(kind: .linear, address: "https://linear.app/acme/team/ENG/cycle/current"))
        folder = LiveTrust.after(folder, .read(LiveRead(items: [], marked: true, noCycle: true)), now: now)
        #expect(folder.state == .fine)
        #expect(folder.emptyWording == "No active cycle")
    }
}
