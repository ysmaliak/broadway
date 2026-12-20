import Testing
import WebKit
@testable import Search

@Suite(.sharedWorld, .serialized, .timeLimit(.minutes(5)))
@MainActor
struct BrowserResourceTests {
    @Test func aSplitCharacterAtTheSampleEdgeIsValid() {
        let start = String(repeating: "a", count: 4095)
        for end in ["é", "漢", "🍏"] {
            #expect(ShieldLists.usable(Data((start + end).utf8)))
        }
        #expect(!ShieldLists.usable(Data(start.utf8) + Data([0xc3])))
    }

    @Test func aPendingCompilationSurvivesRestart() throws {
        let old = try JSONDecoder().decode(ShieldLists.Saved.self, from: Data(#"{"fetched":{},"identifiers":["working"],"rules":3,"skipped":0,"version":1}"#.utf8))
        #expect(old.pending == nil)
        var waiting = old
        waiting.pending = true
        let restored = try JSONDecoder().decode(ShieldLists.Saved.self, from: JSONEncoder().encode(waiting))
        #expect(restored.pending == true)
        #expect(restored.identifiers == old.identifiers)
    }

    @Test func limitsIncludeTheLastAllowedByte() async throws {
        let server = try LocalPageServer(["/small": .init(type: "text/plain", body: "abc")])
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: server.url("/small"))
        let (body, _) = try await session.limitedData(for: request, maximum: 3)
        #expect(body == Data("abc".utf8))
        do {
            _ = try await session.limitedData(for: request, maximum: 2)
            Issue.record("Read past the limit")
        } catch let error as URLError {
            #expect(error.code == .dataLengthExceedsMaximum)
        }
    }

    @Test func iconRepliesCannotRecreateForgottenVisits() async throws {
        let icon = #"<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32"><rect width="32" height="32" fill="red"/></svg>"#
        let server = try LocalPageServer(["/favicon.ico": .init(type: "image/svg+xml", body: icon, hold: 0.4)])
        defer { server.stop() }
        let icons = Favicons.shared
        let url = server.url("/private-fixture")
        var privateTab: Tab? = Tab(shy: true, configuration: Web.configuration(shy: true, space: Space.firstID))
        privateTab!.restore(url: url, title: "Test")
        icons.fetch(for: privateTab!)
        privateTab?.close()
        privateTab = nil
        try await Task.sleep(for: .seconds(2))
        #expect(icons.cached(for: url) == nil)
        let tab = Tab(shy: false, configuration: Web.configuration(shy: false, space: Space.firstID))
        defer { tab.close() }
        let before = server.requests.count
        tab.restore(url: server.url("/pending-icon"), title: "Test")
        icons.fetch(for: tab)
        for _ in 0..<250 where server.requests.count == before { try await Task.sleep(for: .milliseconds(20)) }
        try #require(server.requests.count > before)
        icons.forgetAll()
        try await Task.sleep(for: .seconds(2))
        #expect(icons.cached(for: url) == nil)
        let index = (try? String(contentsOf: Store.file("icons/pages.json"), encoding: .utf8)) ?? ""
        #expect(!index.contains("pending-icon"))
        #expect(!index.contains("private-fixture"))
    }
}
