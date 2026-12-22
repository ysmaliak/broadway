import Foundation
import Testing
@testable import BroadwayCLI

@Suite(.serialized)
final class ListenServerTests {
    private let world: ListenWorld

    init() throws {
        world = try ListenWorld()
    }

    deinit {
        world.close()
    }

    private func call(_ id: Int, _ name: String, _ arguments: [String: Any] = [:], meta: [String: Any]? = nil) -> [String: Any] {
        var params: [String: Any] = ["name": name, "arguments": arguments]
        if let meta { params["_meta"] = meta }
        return ["jsonrpc": "2.0", "id": id, "method": "tools/call", "params": params]
    }

    @Test func aRequestWithoutATokenIsTurnedAway() throws {
        let caller = try world.caller()

        caller.send("POST", token: nil, body: ListenWorld.initialize)
        let reply = try #require(caller.reply())

        #expect(reply.status == 401)
        #expect(reply.headers["www-authenticate"]?.hasPrefix("Bearer") == true)
        #expect(world.app.hellos.isEmpty)
    }

    @Test func aRequestWithoutATokenIsTurnedAwayBeforeItsBodyArrives() throws {
        let caller = try world.caller()

        caller.raw("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 1000000\r\n\r\n")
        let reply = try #require(caller.reply())

        #expect(reply.status == 401)
    }

    @Test func aHostileChunkSizeWithoutATokenIsTurnedAwayAndTheListenerGoesOnAnswering() throws {
        let token = try world.tokens.create("Courier")
        let stranger = try world.caller()

        stranger.raw("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\n\r\n1\r\na\r\n7fffffffffffffff\r\n")
        let reply = try #require(stranger.reply())
        let after = world.open(try world.caller(), token: token)

        #expect(reply.status == 401)
        #expect(after != nil)
    }

    @Test func aHostileChunkSizeFromAKnownBotIsTooLargeAndTheListenerGoesOnAnswering() throws {
        let token = try world.tokens.create("Courier")
        let caller = try world.caller()

        caller.raw("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(token)\r\nTransfer-Encoding: chunked\r\n\r\n1\r\na\r\n7fffffffffffffff\r\n")
        let reply = try #require(caller.reply())
        let after = world.open(try world.caller(), token: token)

        #expect(reply.status == 413)
        #expect(after != nil)
    }

    @Test func aHugeContentLengthIsRefusedWithNoBodyRead() throws {
        let caller = try world.caller()

        caller.raw("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 9223372036854775807\r\n\r\n")
        let reply = try #require(caller.reply())

        #expect(reply.status == 413)
    }

    @Test func aWrongTokenIsTurnedAwayAndManyAreThrottled() throws {
        _ = try world.tokens.create("Courier")
        let caller = try world.caller()

        var statuses: [Int] = []
        for _ in 0..<11 {
            caller.send("POST", token: AgentTokens.make(), body: ListenWorld.initialize)
            statuses.append(caller.reply()?.status ?? 0)
        }

        #expect(statuses.prefix(10).allSatisfy { $0 == 401 })
        #expect(statuses.last == 429)
    }

    @Test func aBotWithAGoodTokenIsServedWhileItsAddressIsThrottled() throws {
        let token = try world.tokens.create("Courier")
        let stranger = try world.caller()
        var statuses: [Int] = []
        for _ in 0..<11 {
            stranger.send("POST", token: AgentTokens.make(), body: ListenWorld.initialize)
            statuses.append(stranger.reply()?.status ?? 0)
        }

        let session = world.open(try world.caller(), token: token)

        #expect(statuses.last == 429)
        #expect(session != nil)
    }

    @Test func initializeOpensASessionThatDeclaresTheBot() throws {
        let token = try world.tokens.create("Courier")
        let caller = try world.caller()

        caller.send("POST", token: token, body: ListenWorld.initialize)
        let reply = try #require(caller.reply())

        #expect(reply.status == 200)
        #expect(reply.headers["content-type"] == "application/json")
        #expect(reply.headers["mcp-session-id"]?.count ?? 0 >= 32)
        #expect((reply.json?["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-06-18")
        let hello = try #require(world.app.hellos.first)
        #expect(hello["op"] as? String == "mcp")
        #expect(hello["bot"] as? String == "Courier")
        let agent = try #require(hello["agent"] as? [String: Any])
        #expect(agent["id"] as? String == "Courier")
        #expect(agent["remote"] as? Bool == true)
        #expect(agent["pid"] == nil && agent["cwd"] == nil)
    }

    @Test func aSessionIsNeededAndBelongsToItsToken() throws {
        let token = try world.tokens.create("Courier")
        let other = try world.tokens.create("Ledger")
        let caller = try world.caller()
        let session = try #require(world.open(caller, token: token))

        caller.send("POST", token: token, body: ["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        let missing = try #require(caller.reply())
        caller.send("POST", token: token, session: "nothing", body: ["jsonrpc": "2.0", "id": 3, "method": "tools/list"])
        let unknown = try #require(caller.reply())
        caller.send("POST", token: other, session: session, body: ["jsonrpc": "2.0", "id": 4, "method": "tools/list"])
        let stolen = try #require(caller.reply())

        #expect(missing.status == 400)
        #expect(unknown.status == 404)
        #expect(stolen.status == 404)
    }

    @Test func oneConnectionCarriesTheWholeSessionAndACallStreamsItsProgress() throws {
        let token = try world.tokens.create("Courier")
        let caller = try world.caller()
        let session = try #require(world.open(caller, token: token))

        caller.send("POST", token: token, session: session, body: ["jsonrpc": "2.0", "method": "notifications/initialized"])
        let told = try #require(caller.reply())
        caller.send("POST", token: token, session: session, body: ["jsonrpc": "2.0", "id": 2, "method": "tools/list"], headers: ["MCP-Protocol-Version": "2025-06-18"])
        let listed = try #require(caller.reply())
        caller.send("POST", token: token, session: session, body: call(3, "slow", meta: ["progressToken": "p3"]))
        let streamed = try #require(caller.reply())
        caller.send("POST", token: token, session: session, body: call(4, "tabs"))
        let again = try #require(caller.reply())

        #expect(told.status == 202)
        #expect(listed.status == 200)
        let tools = ((listed.json?["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        #expect(tools.contains("tabs"))
        #expect(tools.contains("run"))
        #expect(streamed.status == 200)
        #expect(streamed.headers["content-type"] == "text/event-stream")
        let events = streamed.events
        #expect(events.map { $0["method"] as? String ?? "answer" } == ["notifications/progress", "notifications/tools/list_changed", "answer"])
        #expect((events.first?["params"] as? [String: Any])?["progressToken"] as? String == "p3")
        #expect(events.last?["id"] as? Int == 3)
        #expect(again.status == 200)
        #expect(world.app.hellos.count == 1)
    }

    @Test func aMessageOutsideACallGoesToTheOpenStream() throws {
        let token = try world.tokens.create("Courier")
        let caller = try world.caller()
        let session = try #require(world.open(caller, token: token))
        let watcher = try world.caller()
        watcher.send("GET", token: token, session: session, accept: "text/event-stream")
        let opened = try #require(watcher.head())

        caller.send("POST", token: token, session: session, body: call(2, "nudge"), accept: "application/json")
        let answered = try #require(caller.reply())
        let pushed = watcher.event()

        #expect(opened.0 == 200)
        #expect(answered.status == 200)
        #expect(answered.json?["id"] as? Int == 2)
        #expect(pushed?["method"] as? String == "notifications/tools/list_changed")
    }

    @Test func aRevokedTokenStopsAtItsNextRequest() throws {
        let token = try world.tokens.create("Courier")
        let caller = try world.caller()
        let session = try #require(world.open(caller, token: token))

        try world.tokens.revoke("Courier")
        caller.send("POST", token: token, session: session, body: call(2, "tabs"))
        let reply = try #require(caller.reply())

        #expect(reply.status == 401)
    }

    @Test func deleteEndsTheSession() throws {
        let token = try world.tokens.create("Courier")
        let caller = try world.caller()
        let session = try #require(world.open(caller, token: token))

        caller.send("DELETE", token: token, session: session)
        let ended = try #require(caller.reply())
        caller.send("POST", token: token, session: session, body: call(2, "tabs"))
        let after = try #require(caller.reply())

        #expect(ended.status == 204)
        #expect(after.status == 404)
        #expect(world.listener.count == 0)
    }

    @Test func aForeignOriginIsRefused() throws {
        let token = try world.tokens.create("Courier")
        let caller = try world.caller()

        caller.send("POST", token: token, body: ListenWorld.initialize, headers: ["Origin": "http://evil.example"])
        let foreign = try #require(caller.reply())
        caller.send("POST", token: token, body: ListenWorld.initialize, headers: ["Origin": "http://127.0.0.1:\(world.port)"])
        let own = try #require(caller.reply())

        #expect(foreign.status == 403)
        #expect(own.status == 200)
    }

    @Test func anUnknownProtocolVersionIsRefused() throws {
        let token = try world.tokens.create("Courier")
        let caller = try world.caller()
        let session = try #require(world.open(caller, token: token))

        caller.send("POST", token: token, session: session, body: call(2, "tabs"), headers: ["MCP-Protocol-Version": "1999-01-01"])
        let reply = try #require(caller.reply())

        #expect(reply.status == 400)
    }

    @Test func aSecretFromTheEnvironmentAndAnUploadAreRefusedOverHTTP() throws {
        let token = try world.tokens.create("Courier")
        let caller = try world.caller()
        let session = try #require(world.open(caller, token: token))

        caller.send("POST", token: token, session: session, body: call(2, "type", ["target": "e3", "secret_env": "HOME"]), accept: "application/json")
        let secret = try #require(caller.reply())
        caller.send("POST", token: token, session: session, body: call(3, "upload", ["ref": "e7", "paths": ["/etc/hosts"]]), accept: "application/json")
        let upload = try #require(caller.reply())
        caller.send("POST", token: token, session: session, body: call(4, "batch", ["steps": [["tool": "upload", "arguments": ["paths": ["/etc/hosts"]]]]]), accept: "application/json")
        let batched = try #require(caller.reply())

        let said = { (reply: Reply) in ((reply.json?["result"] as? [String: Any])?["_meta"] as? [String: Any])?["com.broadway/error"] as? [String: Any] }
        #expect(said(secret)?["message"] as? String == SecretInput.overHTTP)
        #expect(said(upload)?["code"] as? String == "refused")
        #expect(said(batched)?["code"] as? String == "refused")
        let reached = world.app.lines.compactMap { ($0["params"] as? [String: Any])?["name"] as? String }
        #expect(reached.isEmpty)
    }

    @Test func theClientsInitializeReachesBroadwayOnce() throws {
        let token = try world.tokens.create("Courier")
        let caller = try world.caller()

        _ = try #require(world.open(caller, token: token))

        let methods = world.app.lines.compactMap { $0["method"] as? String }
        #expect(methods == ["initialize"])
    }

    @Test func aQuietSessionEndsAfterHalfAnHourUnlessAStreamIsOpen() throws {
        let token = try world.tokens.create("Courier")
        let caller = try world.caller()
        let quiet = try #require(world.open(caller, token: token))
        let watched = try #require(world.open(caller, token: token))
        let watcher = try world.caller()
        watcher.send("GET", token: token, session: watched, accept: "text/event-stream")
        _ = watcher.head()

        world.listener.sweep(at: Date().addingTimeInterval(Listener.idleLimit + 60))
        caller.send("POST", token: token, session: quiet, body: call(2, "tabs"))
        let ended = try #require(caller.reply())
        caller.send("POST", token: token, session: watched, body: call(3, "tabs"))
        let kept = try #require(caller.reply())

        #expect(ended.status == 404)
        #expect(kept.status == 200)
    }

    @Test func aConnectionThatSaysNothingIsClosedSoon() throws {
        world.listener.firstWait = 0.3
        let silent = try world.caller()
        let began = Date()

        let reply = silent.reply()

        #expect(reply == nil)
        #expect(Date().timeIntervalSince(began) < 3)
    }

    @Test func aBroadwayThatNeverGreetsIsGivenUpOnAndTheCallSaysNotRunning() throws {
        world.app.silent = true
        world.listener.greetingWait = 0.3
        let token = try world.tokens.create("Courier")
        let caller = try world.caller()
        let session = try #require(world.open(caller, token: token))
        let began = Date()

        caller.send("POST", token: token, session: session, body: call(2, "tabs"), accept: "application/json")
        let reply = try #require(caller.reply())

        let error = ((reply.json?["result"] as? [String: Any])?["_meta"] as? [String: Any])?["com.broadway/error"] as? [String: Any]
        #expect(error?["code"] as? String == "not_running")
        #expect(Date().timeIntervalSince(began) < 3)
        #expect(world.app.hellos.count >= 1)
    }

    @Test func aCallInFlightWhenBroadwayQuitsAnswersNotRunning() throws {
        let token = try world.tokens.create("Courier")
        let caller = try world.caller()
        let session = try #require(world.open(caller, token: token))

        caller.send("POST", token: token, session: session, body: call(2, "hang"), accept: "application/json")
        Thread.sleep(forTimeInterval: 0.3)
        world.app.stop()
        let reply = try #require(caller.reply())

        let error = ((reply.json?["result"] as? [String: Any])?["_meta"] as? [String: Any])?["com.broadway/error"] as? [String: Any]
        #expect(reply.status == 200)
        #expect(reply.json?["id"] as? Int == 2)
        #expect(error?["code"] as? String == "not_running")
    }

    @Test func revokingATokenEndsItsOpenStream() throws {
        let token = try world.tokens.create("Courier")
        let caller = try world.caller()
        let session = try #require(world.open(caller, token: token))
        let watcher = try world.caller()
        watcher.send("GET", token: token, session: session, accept: "text/event-stream")
        _ = watcher.head()

        try world.tokens.revoke("Courier")
        world.listener.sweep()
        let after = watcher.event()

        #expect(after == nil)
        #expect(world.listener.count == 0)
    }

    @Test func aBotWithTooManySessionsLosesItsOldestQuietOne() throws {
        let token = try world.tokens.create("Courier")
        let other = try world.tokens.create("Ledger")
        let caller = try world.caller()
        var opened: [String] = []
        for _ in 0..<Listener.mostPerBot { opened.append(try #require(world.open(caller, token: token))) }
        _ = try #require(world.open(caller, token: other))

        let newest = world.open(caller, token: token)
        caller.send("POST", token: token, session: opened[0], body: call(2, "tabs"))
        let oldest = try #require(caller.reply())

        #expect(newest != nil)
        #expect(oldest.status == 404)
        #expect(world.listener.count == Listener.mostPerBot + 1)
    }

    @Test func withBroadwayClosedItStillGreetsAndSaysNotRunningThenComesBack() throws {
        let token = try world.tokens.create("Courier")
        world.app.stop()
        let caller = try world.caller()
        let session = try #require(world.open(caller, token: token))

        caller.send("POST", token: token, session: session, body: ["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        let listed = try #require(caller.reply())
        caller.send("POST", token: token, session: session, body: call(3, "tabs"), accept: "application/json")
        let called = try #require(caller.reply())
        let watcher = try world.caller()
        watcher.send("GET", token: token, session: session, accept: "text/event-stream")
        _ = watcher.head()
        world.app.start()
        world.listener.sweep()
        let pushed = watcher.event()

        #expect(((listed.json?["result"] as? [String: Any])?["tools"] as? [Any])?.isEmpty == true)
        let error = ((called.json?["result"] as? [String: Any])?["_meta"] as? [String: Any])?["com.broadway/error"] as? [String: Any]
        #expect(error?["code"] as? String == "not_running")
        #expect(pushed?["method"] as? String == "notifications/tools/list_changed")
        #expect(world.app.hellos.count == 1)
    }
}
