import Foundation
import Testing
@testable import BroadwayCLI

@Suite(.timeLimit(.minutes(5)))
struct ActionLogTests {
    private func folder() throws -> URL {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("action-log-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        return made
    }

    private func line(_ action: String, agent: String = "Courier", at time: Date = Date(), session: String = "1a2b3c4d") -> ActionLogLine {
        ActionLogLine(time: time, agent: agent, identity: agent.lowercased(), session: session, action: action, act: nil,
                      url: "https://example.com/inbox", result: "ok", approval: "auto")
    }

    @Test func anAddressKeepsItsSchemeHostAndPathOnly() {
        #expect(ActionLog.address(URL(string: "https://sam:hunter2@mail.example.com:8443/inbox/42?token=abc#top")) == "https://mail.example.com:8443/inbox/42")
        #expect(ActionLog.address(URL(string: "http://127.0.0.1:8080/?q=secret")) == "http://127.0.0.1:8080/")
        #expect(ActionLog.address(URL(string: "about:blank")) == "about:")
        #expect(ActionLog.address(nil) == nil)
    }

    @Test func linesAreWrittenForThePersonAloneAndRotateKeepingOneOlderFile() throws {
        let file = try folder().appendingPathComponent(ActionLog.name)
        let size = try #require(line("open 0").data).count

        for n in 0..<5 { ActionLog.append(line("open \(n)"), to: file, limit: size * 2 + 1) }

        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        let olderMode = try FileManager.default.attributesOfItem(atPath: ActionLog.older(file).path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(olderMode == 0o600)
        #expect(ActionLog.read(file).map(\.action) == ["open 2", "open 3", "open 4"])
        ActionLog.clear(file)
        #expect(ActionLog.read(file).isEmpty)
    }

    @Test func aLineReadsBackAsItWasWritten() throws {
        let file = try folder().appendingPathComponent(ActionLog.name)
        let written = ActionLogLine(time: Date(timeIntervalSince1970: 1_800_000_000), agent: "Ledger", identity: "ledger", session: "9f8e7d6c",
                                    action: "click", act: "send", url: "https://example.com/compose", result: "said_no", approval: "denied")

        ActionLog.append(written, to: file)

        #expect(ActionLog.read(file) == [written])
        let raw = try String(contentsOf: file, encoding: .utf8)
        #expect(raw.hasSuffix("\n"))
        #expect(raw.contains("\"approval\":\"denied\""))
    }

    @Test func sinceTakesAnAmountOrADate() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        #expect(ActionLog.since("30m", now: now) == now.addingTimeInterval(-1800))
        #expect(ActionLog.since("2h", now: now) == now.addingTimeInterval(-7200))
        #expect(ActionLog.since("1d", now: now) == now.addingTimeInterval(-86400))
        #expect(ActionLog.since("2027-01-15T08:00:00Z", now: now) == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(ActionLog.since("2026-12-01", now: now) != nil)
        #expect(ActionLog.since("soon", now: now) == nil)
    }

    @Test func pickFiltersByAgentSessionAndTimeAndKeepsTheNewestLast() {
        let now = Date()
        let lines = [
            line("open", at: now.addingTimeInterval(-7200)),
            line("click", agent: "Ledger", at: now.addingTimeInterval(-60), session: "aaaa1111"),
            line("type", at: now.addingTimeInterval(-30)),
            line("read", at: now.addingTimeInterval(-10)),
        ]

        let courier = ActionLog.pick(lines, agent: "courier")
        let lately = ActionLog.pick(lines, since: now.addingTimeInterval(-3600))
        let last = ActionLog.pick(lines, limit: 2)
        let session = ActionLog.pick(lines, session: "aaaa1111")

        #expect(courier.map(\.action) == ["open", "type", "read"])
        #expect(lately.map(\.action) == ["click", "type", "read"])
        #expect(last.map(\.action) == ["type", "read"])
        #expect(session.map(\.action) == ["click"])
    }

    @Test func theTableHasAHeaderAndOneRowForEachAction() {
        let shown = ActionLog.table([line("click")], zone: TimeZone(identifier: "UTC")!)

        #expect(shown.count == 2)
        #expect(shown[0].hasPrefix("time"))
        #expect(shown[1].contains("Courier") && shown[1].contains("https://example.com/inbox") && shown[1].hasSuffix("auto"))
        #expect(ActionLog.table([]) == ["No agent actions are kept yet"])
    }

    @Test func theRulesVerbTakesAnActionANameAndHosts() throws {
        let found = try #require(try Nouns.route(["agents", "rules", "set", "Courier", "--mode", "ask", "--deny", "example.com,example.org"]))

        let parsed = try CommandLineInput.parse(found.verb.command, found.rest)

        #expect(found.verb.name == "rules")
        #expect(parsed["action"] as? String == "set")
        #expect(parsed["name"] as? String == "Courier")
        #expect(parsed["mode"] as? String == "ask")
        #expect(parsed["deny"] as? String == "example.com,example.org")
        #expect(Nouns.noun("agents")?.names.contains("log") == true)
    }

    @Test func aWrongModeIsAMistakeInTheCommand() throws {
        let found = try #require(try Nouns.route(["agents", "rules", "set", "Courier", "--mode", "always"]))

        #expect(throws: (any Error).self) { try CommandLineInput.parse(found.verb.command, found.rest) }
    }

    @Test func aLimitTooLargeForAWholeNumberIsRefusedLikeAnyOtherBadLimit() throws {
        #expect(throws: Failure.self) { try ActionLogCommand.limitOf(1e30) }
        #expect(throws: Failure.self) { try ActionLogCommand.limitOf(-1e30) }
        #expect(try ActionLogCommand.limitOf(3.0) == 3)
    }
}
