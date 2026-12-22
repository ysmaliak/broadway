import Darwin
import Foundation
import Testing
@testable import BroadwayCLI

final class ListenPartsTests {
    private let folder = "/tmp/bw-" + UUID().uuidString.prefix(8).lowercased()

    deinit {
        try? FileManager.default.removeItem(atPath: folder)
    }

    private func mode(_ path: String) -> Int {
        var info = stat()
        stat(path, &info)
        return Int(info.st_mode & 0o777)
    }

    @Test func anAddressAndPortAreRead() throws {
        #expect(try ListenPlace.parse(nil) == (nil, 2929))
        #expect(try ListenPlace.parse("100.64.0.10:8080") == ("100.64.0.10", 8080))
        #expect(try ListenPlace.parse("100.64.0.10") == ("100.64.0.10", 2929))
        #expect(try ListenPlace.parse(":9000") == (nil, 9000))
        #expect(try ListenPlace.parse("[::1]:9000") == ("::1", 9000))
        #expect(try ListenPlace.parse("fd7a:115c:a1e0::5") == ("fd7a:115c:a1e0::5", 2929))
        #expect(throws: (any Error).self) { try ListenPlace.parse("100.64.0.10:port") }
        #expect(throws: (any Error).self) { try ListenPlace.parse("100.64.0.10:70000") }
    }

    @Test func onlyTailnetAndLoopbackAddressesAreTakenUnlessAskedForAny() {
        #expect(ListenPlace.tailnet("100.64.0.10"))
        #expect(ListenPlace.tailnet("100.127.255.1"))
        #expect(!ListenPlace.tailnet("100.128.0.1"))
        #expect(!ListenPlace.tailnet("192.168.1.4"))
        #expect(ListenPlace.tailnet("fd7a:115c:a1e0::5"))
        #expect(ListenPlace.loopback("127.0.0.1"))
        #expect(ListenPlace.loopback("::1"))

        #expect(ListenPlace.refusal("100.64.0.10", anyAddress: false) == nil)
        #expect(ListenPlace.refusal("127.0.0.1", anyAddress: false) == nil)
        #expect(ListenPlace.refusal("0.0.0.0", anyAddress: false)?.code == "usage")
        #expect(ListenPlace.refusal("::", anyAddress: false)?.code == "usage")
        #expect(ListenPlace.refusal("192.168.1.4", anyAddress: false)?.code == "usage")
        #expect(ListenPlace.refusal("0.0.0.0", anyAddress: true) == nil)
    }

    @Test func theTailscaleAddressIsTheTunnelsTailnetOne() {
        let found = [("lo0", "127.0.0.1"), ("en0", "192.168.1.4"), ("utun3", "fe80::1"), ("utun4", "100.64.0.10"), ("en5", "100.64.0.99")]

        #expect(ListenPlace.tailscale(found.map { (name: $0.0, host: $0.1) }) == "100.64.0.10")
        #expect(ListenPlace.tailscale([(name: "en0", host: "100.64.0.10")]) == nil)
    }

    @Test func theListenOptionsRefuseAWideAddress() throws {
        #expect(try Listener.Options.parse(["--listen"]).asked == nil)
        #expect(try Listener.Options.parse(["--listen", "127.0.0.1:9000"]).asked == "127.0.0.1:9000")
        #expect(try Listener.Options.parse(["--listen=127.0.0.1:9000", "--allow-sleep"]).allowSleep)
        #expect(throws: (any Error).self) { try Listener.Options.parse(["--listen", "0.0.0.0:2929"]) }
        #expect(throws: (any Error).self) { try Listener.Options.parse(["--listen", "192.168.1.4:2929"]) }
        #expect(try Listener.Options.parse(["--listen", "0.0.0.0:2929", "--any-address"]).anyAddress)
        #expect(throws: (any Error).self) { try Listener.Options.parse(["--listen", "--loud"]) }
        #expect(try Listener.Options.parse(["--listen", "127.0.0.1:9", "--any-address", "--allow-sleep"]).words == ["--listen", "127.0.0.1:9", "--any-address", "--allow-sleep"])
    }

    @Test func theListenerWaitsForTailscaleAndNeverTakesAnotherAddress() throws {
        var rounds = 0
        var told: [String] = []
        var tried: [ListenSpot] = []

        let bound = try Listener.settle(host: nil, port: 2929, interfaces: {
            rounds += 1
            return rounds < 3 ? [(name: "en0", host: "192.168.1.4"), (name: "en1", host: "100.64.0.11")] : [(name: "utun2", host: "100.64.0.10")]
        }, bind: { spot in
            tried.append(spot)
            return (fd: -1, spot: spot)
        }, pause: { _ in }, waiting: { told.append($0) })

        #expect(bound.spot == ListenSpot(host: "100.64.0.10", port: 2929))
        #expect(tried == [ListenSpot(host: "100.64.0.10", port: 2929)])
        #expect(told == ["Waiting for a Tailscale address on this Mac"])
    }

    @Test func theListenerWaitsForItsAddressToComeUpButNotForABusyPort() throws {
        var tries = 0

        let bound = try Listener.settle(host: "100.64.0.10", port: 2929, bind: { spot in
            tries += 1
            errno = EADDRNOTAVAIL
            return tries < 3 ? nil : (fd: -1, spot: spot)
        }, pause: { _ in }, waiting: { _ in })
        let busy = #expect(throws: Failure.self) {
            try Listener.settle(host: "127.0.0.1", port: 2929, bind: { _ in
                errno = EADDRINUSE
                return nil
            }, pause: { _ in }, waiting: { _ in })
        }

        #expect(tries == 3)
        #expect(bound.spot.host == "100.64.0.10")
        #expect(busy?.code == "in_use")
    }

    @Test func aBotOverSSHSaysItsNameAsItsAgentID() {
        let said = AgentAncestor.request(environment: ["BROADWAY_AGENT": "Courier", "SSH_CONNECTION": "192.0.2.5 50000 192.0.2.9 22"], name: nil, agent: nil, walk: { nil })

        #expect(said["id"] as? String == "Courier")
        #expect(ListenSession.hello(bot: "Courier")["bot"] as? String == "Courier")
    }

    @Test func aHeldSocketWaitsForItsWriterBeforeClosingAndRefusesAfter() throws {
        var pair: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        var quiet: Int32 = 1
        setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &quiet, socklen_t(MemoryLayout<Int32>.size))
        let held = HeldSocket(pair[0])
        let writing = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        var wrote = true
        Thread {
            wrote = held.use { fd in
                writing.signal()
                var buffer = [UInt8](repeating: 1, count: 1 << 20)
                return Darwin.write(fd, &buffer, buffer.count) == buffer.count
            }
            finished.signal()
        }.start()
        writing.wait()
        Thread.sleep(forTimeInterval: 0.2)

        held.close()
        let ended = finished.wait(timeout: .now() + 2)
        let after = held.use { _ in true }
        close(pair[1])

        #expect(ended == .success)
        #expect(!wrote)
        #expect(!after)
        #expect(!held.open)
    }

    @Test func aRequestIsReadWholeOrWaitedFor() throws {
        var buffer = Data("POST /mcp?x=1 HTTP/1.1\r\nContent-Length: 4\r\nAuthorization: Bearer abc\r\n\r\nab".utf8)

        let early = try HTTPRequest.parse(&buffer)
        buffer.append(Data("cdGET".utf8))
        let found = try #require(try HTTPRequest.parse(&buffer))

        #expect(early == nil)
        #expect(found.method == "POST")
        #expect(found.path == "/mcp")
        #expect(found.header("AUTHORIZATION") == "Bearer abc")
        #expect(found.body == Data("abcd".utf8))
        #expect(found.keepAlive)
        #expect(buffer == Data("GET".utf8))
    }

    @Test func aChunkedBodyIsJoined() throws {
        var buffer = Data("POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2;x=y\r\nde\r\n0\r\n\r\nNEXT".utf8)

        let found = try #require(try HTTPRequest.parse(&buffer))

        #expect(found.body == Data("abcde".utf8))
        #expect(buffer == Data("NEXT".utf8))
    }

    @Test func aChunkSizeThatWouldOverflowIsRefusedAsTooLarge() {
        var hostile = Data("POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n1\r\na\r\n7fffffffffffffff\r\n".utf8)

        #expect(throws: HTTPRequest.Problem.tooLarge) { try HTTPRequest.parse(&hostile) }
    }

    @Test func theHeadIsReadBeforeAnyOfTheBodyHasArrived() throws {
        let waiting = Data("POST /mcp HTTP/1.1\r\nContent-Length: 4096\r\nAuthorization: Bearer abc\r\n\r\n".utf8)

        let head = try #require(try HTTPRequest.head(waiting))

        #expect(head.request.header("authorization") == "Bearer abc")
        #expect(head.length == 4096)
        #expect(head.request.body.isEmpty)
    }

    @Test func aBadOrHugeRequestIsRefused() {
        var bad = Data("NONSENSE\r\n\r\n".utf8)
        var huge = Data("POST /mcp HTTP/1.1\r\nContent-Length: 99999999999\r\n\r\n".utf8)
        var endless = Data(repeating: 0x41, count: HTTPRequest.headLimit + 1)
        var closing = Data("GET /mcp HTTP/1.1\r\nConnection: close\r\n\r\n".utf8)

        #expect(throws: HTTPRequest.Problem.self) { try HTTPRequest.parse(&bad) }
        #expect(throws: HTTPRequest.Problem.self) { try HTTPRequest.parse(&huge) }
        #expect(throws: HTTPRequest.Problem.self) { try HTTPRequest.parse(&endless) }
        #expect((try? HTTPRequest.parse(&closing))?.keepAlive == false)
    }

    @Test func anEventIsOneChunk() {
        let event = HTTPConnection.chunk(HTTPConnection.event(Data(#"{"id":1}"#.utf8) + Data([0x0A])))

        #expect(String(decoding: event, as: UTF8.self) == "1f\r\nevent: message\ndata: {\"id\":1}\n\n\r\n")
    }

    @Test func aBearerTokenIsTakenFromItsHeader() {
        #expect(Listener.bearer("Bearer abc") == "abc")
        #expect(Listener.bearer("bearer  abc ") == "abc")
        #expect(Listener.bearer("Basic abc") == nil)
        #expect(Listener.bearer("Bearer") == nil)
        #expect(Listener.bearer(nil) == nil)
    }

    @Test func onlyTheListenersOwnOriginPasses() {
        let place = Place(socket: "/tmp/none.sock", wakes: false, world: nil, bundle: nil, named: true)
        let tailnet = Listener(fd: -1, spot: ListenSpot(host: "100.64.0.10", port: 2929), place: place, binary: "/usr/bin/true", book: TokenBook(AgentTokens(folder: folder)))
        let loopback = Listener(fd: -1, spot: ListenSpot(host: "127.0.0.1", port: 9000), place: place, binary: "/usr/bin/true", book: TokenBook(AgentTokens(folder: folder)))

        #expect(tailnet.allowed(origin: "http://100.64.0.10:2929"))
        #expect(!tailnet.allowed(origin: "http://100.64.0.10:2930"))
        #expect(!tailnet.allowed(origin: "https://100.64.0.10:2929"))
        #expect(!tailnet.allowed(origin: "http://evil.example"))
        #expect(!tailnet.allowed(origin: "null"))
        #expect(loopback.allowed(origin: "http://localhost:9000"))
        #expect(!tailnet.allowed(origin: "http://localhost:2929"))
    }

    @Test func aBotsNameIsShortAndPlain() throws {
        #expect(try AgentTokens.check(" Courier ") == "Courier")
        #expect(try AgentTokens.check("Ledger 2-b") == "Ledger 2-b")
        for bad in ["", "-x", "x-", "a/b", "a:b", "ssh:x", "a  b", "é", String(repeating: "a", count: 41)] {
            #expect(throws: (any Error).self, "\(bad)") { try AgentTokens.check(bad) }
        }
    }

    @Test func aTokenIsLongURLSafeAndRecognisable() {
        let token = AgentTokens.make()
        let other = AgentTokens.make()

        #expect(token.hasPrefix(AgentTokens.prefix))
        #expect(token.count >= AgentTokens.prefix.count + 43)
        #expect(token.dropFirst(AgentTokens.prefix.count).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        #expect(token != other)
    }

    @Test func onlyAHashIsKeptAndATokenMatchesItsBot() throws {
        let tokens = AgentTokens(folder: folder)

        let courier = try tokens.create("Courier")
        let ledger = try tokens.create("Ledger")
        let kept = try String(contentsOfFile: tokens.path, encoding: .utf8)

        #expect(!kept.contains(courier) && !kept.contains(ledger))
        #expect(kept.contains(AgentTokens.digest(courier)))
        #expect(mode(tokens.path) == 0o600)
        #expect(AgentTokens.match(courier, in: tokens.load())?.name == "Courier")
        #expect(AgentTokens.match(ledger, in: tokens.load())?.name == "Ledger")
        #expect(AgentTokens.match(AgentTokens.make(), in: tokens.load()) == nil)
        #expect(throws: (any Error).self) { try tokens.create("courier") }
    }

    @Test func aRevokedTokenIsGoneAndUseIsNoted() throws {
        let tokens = AgentTokens(folder: folder)
        let courier = try tokens.create("Courier")
        tokens.noteUsed("Courier", at: Date(timeIntervalSince1970: 1_800_000_000))

        let listed = tokens.rows()
        try tokens.revoke("courier")

        #expect(listed.first?["used"] as? String == AgentTokens.text(Date(timeIntervalSince1970: 1_800_000_000)))
        #expect(listed.first?["token"] == nil)
        #expect(AgentTokens.match(courier, in: tokens.load()) == nil)
        #expect(tokens.used().isEmpty)
        #expect(throws: (any Error).self) { try tokens.revoke("Courier") }
    }

    @Test func theBookSeesARevokeFromAnotherProcess() throws {
        let tokens = AgentTokens(folder: folder)
        let courier = try tokens.create("Courier")
        let book = TokenBook(tokens)
        let before = book.bot(for: courier)

        try AgentTokens(folder: folder).revoke("Courier")

        #expect(before?.name == "Courier")
        #expect(book.bot(for: courier) == nil)
        #expect(!book.holds(AgentTokens.digest(courier)))
    }

    @Test func aTokenWrittenToAFileIsPrivate() throws {
        let path = folder + "/deep/er/token"

        try AgentLocal.write("broadway_example", to: path)

        #expect(try String(contentsOfFile: path, encoding: .utf8) == "broadway_example\n")
        #expect(mode(path) == 0o600)
        #expect(mode(folder + "/deep/er") == 0o700)
    }

    @Test func manyFailuresFromOneAddressAreThrottled() {
        let throttle = Throttle(limit: 3, window: 60)
        let now = Date()

        for _ in 0..<3 { throttle.failed("100.64.0.20", at: now) }

        #expect(throttle.blocked("100.64.0.20", at: now))
        #expect(!throttle.blocked("100.64.0.21", at: now))
        #expect(!throttle.blocked("100.64.0.20", at: now.addingTimeInterval(61)))
    }

    @Test func servingHoldsOneAssertionAndLetsItGo() {
        var taken: [String] = []
        var given: [UInt32] = []
        let awake = KeepAwake(take: { taken.append($0); return 42 }, give: { given.append($0) })

        awake.hold()
        awake.hold()
        let held = awake.holding
        awake.release()
        awake.release()

        #expect(taken == ["Broadway is serving agents"])
        #expect(held)
        #expect(given == [42])
        #expect(!awake.holding)
    }

    @Test func theRealAssertionIsTakenAndReleased() {
        let awake = KeepAwake()

        awake.hold()
        let held = awake.holding
        awake.release()

        #expect(held)
        #expect(!awake.holding)
    }

    @Test func theLaunchAgentRunsTheAppsOwnHelper() throws {
        let options = try Listener.Options.parse(["--listen", "127.0.0.1:9000"])

        let program = ListenAgent.program(binary: "/Applications/Broadway.app/Contents/Helpers/broadway", options: options, world: "probe", socket: nil)
        let plist = ListenAgent.plist(label: ListenAgent.label(world: "probe"), program: program, log: "/tmp/listen.log")

        #expect(program == ["/Applications/Broadway.app/Contents/Helpers/broadway", "mcp", "--listen", "127.0.0.1:9000", "--world", "probe"])
        #expect(plist["Label"] as? String == "com.ysmaliak.broadway.listen.probe")
        #expect(plist["KeepAlive"] as? Bool == true)
        #expect(plist["RunAtLoad"] as? Bool == true)
        #expect(plist["StandardErrorPath"] as? String == "/tmp/listen.log")
        #expect(ListenAgent.label(world: nil) == "com.ysmaliak.broadway.listen")
        #expect(ListenAgent.helper("/usr/local/bin/broadway") == "/usr/local/bin/broadway")
    }

    @Test func aWordListenOnDoesNotTakeIsRefusedInTheWordsThePersonTyped() {
        var typed: Failure?
        var served: Failure?
        do { _ = try Listener.Options.parse(["127.0.0.1:2929"], for: "agents listen on") } catch { typed = error as? Failure }
        do { _ = try Listener.Options.parse(["127.0.0.1:2929"]) } catch { served = error as? Failure }

        #expect(typed?.message == "agents listen on doesn't take 127.0.0.1:2929")
        #expect(served?.message == "mcp --listen doesn't take 127.0.0.1:2929")
    }

    @Test func aTokenFileThatCannotBeWrittenSaysWhy() throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: folder + "/link", withDestinationPath: folder + "/real")
        var link: Failure?
        var missing: Failure?
        do { try AgentTokens.writeSecret(Data("secret".utf8), to: folder + "/link") } catch { link = error as? Failure }
        do { try AgentTokens.writeSecret(Data("secret".utf8), to: folder + "/none/token") } catch { missing = error as? Failure }

        #expect(link?.hint?.contains("is a link") == true)
        #expect(missing?.hint == String(cString: strerror(ENOENT)))
        #expect(!FileManager.default.fileExists(atPath: folder + "/real"))
    }

    @Test func aRefusedWordAfterListenOnNamesItsOwnUsage() {
        var typed: Failure?
        do { _ = try Listener.Options.parse(["127.0.0.1:2929"], for: "agents listen on") } catch { typed = error as? Failure }

        #expect(typed?.hint == "Usage: broadway agents listen on [--listen HOST:PORT] [--any-address] [--allow-sleep]")
    }

    @Test func listenOnCarriesTheSocketNamedByTheEnvironment() throws {
        let environment = ["BROADWAY_SOCKET": folder + "/named.sock"]
        let binary = "/Applications/Broadway.app/Contents/Helpers/broadway"
        let (globals, _) = try Globals.extract(["agents", "listen", "on"], environment: environment)
        let place = Place.resolve(socket: globals.socket, world: globals.world, environment: environment, binary: binary)
        let context = Context(globals: globals, console: Console(json: true, quiet: true, noColor: true, environment: [:]), place: place, environment: environment, binary: binary)

        let found = ListenAgent.Where(context: context)
        let program = ListenAgent.program(binary: found.binary, options: try Listener.Options.parse([]), world: found.world, socket: found.socket)

        #expect(found.socket == folder + "/named.sock")
        #expect(Array(program.suffix(2)) == ["--socket", folder + "/named.sock"])
    }

    @Test func listenOnWritesTheAgentAndOffTakesItAway() throws {
        let place = ListenAgent.Where(home: folder, world: "probe", socket: nil, binary: "/Applications/Broadway.app/Contents/Helpers/broadway", folder: folder + "/data")
        try FileManager.default.createDirectory(atPath: folder + "/data", withIntermediateDirectories: true)
        var asked: [[String]] = []

        let on = try ListenAgent.on(try Listener.Options.parse([]), at: place) { asked.append($0); return 0 }
        let written = NSDictionary(contentsOfFile: place.plist)
        ListenState(folder: folder + "/data").write(["state": "listening", "pid": Int(getpid()), "url": "http://100.64.0.10:2929/mcp", "awake": true])
        let status = ListenAgent.status(at: place)
        let off = ListenAgent.off(at: place) { asked.append($0); return 0 }

        #expect(on["on"] as? Bool == true)
        #expect(written?["ProgramArguments"] as? [String] == ["/Applications/Broadway.app/Contents/Helpers/broadway", "mcp", "--listen", "--world", "probe"])
        #expect(asked.map { $0.first ?? "" } == ["bootout", "bootstrap", "bootout"])
        #expect(asked[1].last == place.plist)
        #expect(status["url"] as? String == "http://100.64.0.10:2929/mcp")
        #expect(ListenAgent.lines(status).first == "Listening for agents on http://100.64.0.10:2929/mcp, from login")
        #expect(off["was"] as? Bool == true)
        #expect(!FileManager.default.fileExists(atPath: place.plist))
        #expect(ListenAgent.status(at: place)["state"] as? String == "stopped")
    }

    @Test func aStateOfAGoneListenerIsNotBelieved() {
        let state = ListenState(folder: folder)
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

        state.write(["state": "listening", "pid": 99999, "url": "http://100.64.0.10:2929/mcp"])

        #expect(state.read(alive: { _ in false }) == nil)
        #expect(state.read(alive: { _ in true })?["url"] as? String == "http://100.64.0.10:2929/mcp")
    }

    @Test func overHTTPASecretFromTheEnvironmentIsRefused() throws {
        let line = Data(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"type","arguments":{"target":"e3","secret_env":"HOME"}}}"#.utf8)

        guard case .answer(let said) = SecretInput.relay(line, environment: nil) else {
            Issue.record("not refused")
            return
        }

        #expect(String(decoding: said, as: UTF8.self).contains("over HTTP it is refused"))
        #expect(!String(decoding: said, as: UTF8.self).contains(NSHomeDirectory()))
    }

    @Test func overHTTPTheRelayAnswersAloneWhileBroadwayIsClosed() throws {
        var out: [[String: Any]] = []
        let relay = MCPRelay(path: "/usr/bin/true", arguments: []) { data in
            if let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { out.append(object) }
        }
        relay.overHTTP = true

        _ = relay.take(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#.utf8)) { relay.toApp($0) }
        _ = relay.take(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)) { relay.toApp($0) }
        _ = relay.take(Data(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"tabs"}}"#.utf8)) { relay.toApp($0) }

        #expect((out[0]["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-03-26")
        #expect(((out[1]["result"] as? [String: Any])?["tools"] as? [Any])?.isEmpty == true)
        #expect((out[2]["result"] as? [String: Any])?["isError"] as? Bool == true)
    }

    @Test func overHTTPARunScriptCannotUpload() {
        let place = Place(socket: "/tmp/none.sock", wakes: false, world: nil, bundle: nil, named: true)

        let found = MCPRelay.script(["code": "upload('e7', '/etc/hosts')"], session: "abc", place: place, binary: "/usr/bin/true", http: true)

        let error = (found["_meta"] as? [String: Any])?["com.broadway/error"] as? [String: Any]
        #expect(error?["code"] as? String == "refused")
    }
}
