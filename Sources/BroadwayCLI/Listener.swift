import Darwin
import Foundation

final class Listener {
    struct Options {
        var asked: String?
        var anyAddress = false
        var allowSleep = false

        static func parse(_ words: [String], for command: String = "mcp --listen") throws -> Options {
            var found = Options()
            var index = 0
            while index < words.count {
                let word = words[index]
                index += 1
                if word == "--listen" {
                    if index < words.count, !words[index].hasPrefix("-") {
                        found.asked = words[index]
                        index += 1
                    }
                } else if word.hasPrefix("--listen=") {
                    found.asked = String(word.dropFirst("--listen=".count))
                } else if word == "--any-address" {
                    found.anyAddress = true
                } else if word == KeepAwake.flag {
                    found.allowSleep = true
                } else {
                    throw Failure.usage("\(command) doesn't take \(word)", hint: command == "mcp --listen" ? nil : "Usage: broadway \(command) [--listen HOST:PORT] [--any-address] [--allow-sleep]")
                }
            }
            if let asked = found.asked {
                let (host, _) = try ListenPlace.parse(asked)
                if let host {
                    guard let numeric = ListenPlace.numeric(host) else { throw Failure.usage("Couldn't find the address \(host)") }
                    if let refused = ListenPlace.refusal(numeric, anyAddress: found.anyAddress) { throw refused }
                }
            }
            return found
        }

        var words: [String] {
            var found = ["--listen"]
            if let asked { found.append(asked) }
            if anyAddress { found.append("--any-address") }
            if allowSleep { found.append(KeepAwake.flag) }
            return found
        }
    }

    static let httpVersions: Set<String> = ["2025-03-26", "2025-06-18", "2025-11-25"]
    static let idleLimit: TimeInterval = 30 * 60
    static let mostConnections = 64
    static let mostSessions = 64
    static let mostPerBot = 8

    let place: Place
    let binary: String
    let book: TokenBook
    let throttle = Throttle()
    let spot: ListenSpot
    var firstWait: TimeInterval = 10
    var greetingWait: TimeInterval = 10
    var log: (String) -> Void = { _ in }
    private let fd: Int32
    private let lock = NSLock()
    private var sessions: [String: ListenSession] = [:]
    private var connections = 0
    private var stopped = false

    init(fd: Int32, spot: ListenSpot, place: Place, binary: String, book: TokenBook) {
        self.fd = fd
        self.spot = spot
        self.place = place
        self.binary = binary
        self.book = book
    }

    static func bind(_ spot: ListenSpot) -> (fd: Int32, spot: ListenSpot)? {
        let family = spot.v6 ? AF_INET6 : AF_INET
        let fd = socket(family, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let joined: Int32
        if spot.v6 {
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = spot.port.bigEndian
            inet_pton(AF_INET6, spot.host, &address.sin6_addr)
            joined = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        } else {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = spot.port.bigEndian
            inet_pton(AF_INET, spot.host, &address.sin_addr)
            joined = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }
        guard joined == 0, listen(fd, 64) == 0 else {
            let failed = errno
            Darwin.close(fd)
            errno = failed
            return nil
        }
        var bound = sockaddr_storage()
        var size = socklen_t(MemoryLayout<sockaddr_storage>.size)
        var port = spot.port
        if withUnsafeMutablePointer(to: &bound, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) } }) == 0 {
            port = withUnsafePointer(to: &bound) { pointer in
                pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
            }
        }
        return (fd, ListenSpot(host: spot.host, port: port))
    }

    func start() {
        Thread { [weak self] in self?.accepting() }.start()
        Thread { [weak self] in
            while let self, !self.isStopped {
                Thread.sleep(forTimeInterval: 5)
                self.sweep()
            }
        }.start()
    }

    var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    func stop() {
        lock.lock()
        stopped = true
        let all = Array(sessions.values)
        sessions = [:]
        lock.unlock()
        shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
        all.forEach { $0.end() }
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return sessions.count
    }

    private func accepting() {
        while !isStopped {
            var address = sockaddr_storage()
            var size = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let client = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(fd, $0, &size) } }
            if client < 0 {
                if errno == EINTR || errno == ECONNABORTED { continue }
                if isStopped { return }
                Thread.sleep(forTimeInterval: 0.1)
                continue
            }
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            let peer = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { ListenPlace.text($0) } } ?? "unknown"
            lock.lock()
            let full = connections >= Self.mostConnections
            if !full { connections += 1 }
            lock.unlock()
            let connection = HTTPConnection(fd: client, peer: peer)
            if full {
                connection.respond(503, body: Self.error("Too many connections"), type: "application/json", close: true)
                connection.close()
                continue
            }
            Thread { [weak self] in
                self?.serve(connection)
                connection.close()
                self?.lock.lock()
                self?.connections -= 1
                self?.lock.unlock()
            }.start()
        }
    }

    func serve(_ connection: HTTPConnection) {
        while !isStopped {
            var bot: AgentToken?
            let next = connection.next(idle: connection.trusted ? 300 : firstWait) { [self] head in
                bot = admit(head, on: connection)
                return bot != nil
            }
            switch next {
            case .closed:
                return
            case .refused(let keep):
                guard keep else { return }
            case .bad(let status):
                connection.respond(status, body: Self.error(HTTPStatus.reason(status)), type: "application/json", close: true)
                return
            case .request(let request):
                guard let bot, handle(request, bot: bot, on: connection), request.keepAlive else { return }
            }
        }
    }

    static func error(_ message: String, code: Int = -32000, id: Any = NSNull()) -> Data {
        let object: [String: Any] = ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message] as [String: Any]]
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    private func refuse(_ connection: HTTPConnection, _ status: Int, _ message: String, _ headers: [(String, String)] = [], code: Int = -32000) -> Bool {
        connection.respond(status, headers, body: Self.error(message, code: code), type: "application/json")
    }

    func allowed(origin: String) -> Bool {
        guard let url = URL(string: origin), url.scheme?.lowercased() == "http", let host = url.host?.lowercased() else { return false }
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var hosts: Set<String> = [spot.host.lowercased()]
        if ListenPlace.loopback(spot.host) { hosts.formUnion(["localhost", "127.0.0.1", "::1"]) }
        return hosts.contains(bare) && (url.port ?? 80) == Int(spot.port)
    }

    static func bearer(_ header: String?) -> String? {
        guard let header else { return nil }
        let parts = header.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        let token = parts[1].trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }

    func admit(_ request: HTTPRequest, on connection: HTTPConnection) -> AgentToken? {
        guard request.path == "/mcp" else {
            _ = refuse(connection, 404, "Broadway answers at /mcp")
            return nil
        }
        if let origin = request.header("origin"), !allowed(origin: origin) {
            _ = refuse(connection, 403, "That origin may not call Broadway")
            return nil
        }
        if let token = Self.bearer(request.header("authorization")), let bot = book.bot(for: token) { return bot }
        if throttle.blocked(connection.peer) {
            _ = refuse(connection, 429, "Too many tries without a good token", [("Retry-After", String(Int(throttle.window)))])
            return nil
        }
        throttle.failed(connection.peer)
        _ = refuse(connection, 401, "Broadway needs a bot's token", [("WWW-Authenticate", "Bearer realm=\"broadway\"")])
        return nil
    }

    func handle(_ request: HTTPRequest, bot: AgentToken, on connection: HTTPConnection) -> Bool {
        connection.trusted = true
        book.note(bot.name)
        if let version = request.header("mcp-protocol-version"), !Self.httpVersions.contains(version) {
            return refuse(connection, 400, "Broadway doesn't speak MCP \(version)")
        }
        switch request.method {
        case "POST": return post(request, bot: bot, on: connection)
        case "GET": return get(request, bot: bot, on: connection)
        case "DELETE": return delete(request, bot: bot, on: connection)
        default: return refuse(connection, 405, "Use POST, GET or DELETE", [("Allow", "GET, POST, DELETE")])
        }
    }

    private func find(_ request: HTTPRequest, bot: AgentToken, on connection: HTTPConnection) -> (ListenSession?, Bool) {
        guard let id = request.header("mcp-session-id") else { return (nil, refuse(connection, 400, "Mcp-Session-Id is missing")) }
        lock.lock()
        let found = sessions[id]
        lock.unlock()
        guard let found, !found.ended, AgentTokens.same(found.hash, bot.hash) else { return (nil, refuse(connection, 404, "No such session", code: -32001)) }
        return (found, true)
    }

    private func post(_ request: HTTPRequest, bot: AgentToken, on connection: HTTPConnection) -> Bool {
        guard let parsed = try? JSONSerialization.jsonObject(with: request.body) else { return refuse(connection, 400, "That isn't JSON", code: -32700) }
        guard let message = parsed as? [String: Any] else { return refuse(connection, 400, "Send one JSON-RPC message at a time", code: -32600) }
        var line = request.body
        while line.last == 0x0A || line.last == 0x0D { line.removeLast() }
        line.append(0x0A)
        let method = message["method"] as? String
        let asks = method != nil && message["id"] != nil
        if method == "initialize" {
            guard let id = message["id"] else { return refuse(connection, 400, "initialize needs an id", code: -32600) }
            guard room(for: bot) else { return refuse(connection, 503, "Too many sessions are open", [("Retry-After", "60")]) }
            let session = makeSession(bot)
            let waiter = session.ask(line, id: id, streaming: false, token: nil)
            return answer(waiter, in: session, on: connection, streaming: false, headers: [("Mcp-Session-Id", session.id)])
        }
        let (found, ok) = find(request, bot: bot, on: connection)
        guard let session = found else { return ok }
        guard asks, let id = message["id"] else {
            session.tell(line)
            return connection.respond(202)
        }
        let streaming = method == "tools/call" && request.accepts("text/event-stream")
        let token = ((message["params"] as? [String: Any])?["_meta"] as? [String: Any])?["progressToken"]
        let waiter = session.ask(line, id: id, streaming: streaming, token: token)
        return answer(waiter, in: session, on: connection, streaming: streaming, headers: [])
    }

    func room(for bot: AgentToken) -> Bool {
        lock.lock()
        let all = Array(sessions.values)
        lock.unlock()
        let mine = all.filter { AgentTokens.same($0.hash, bot.hash) }
        if mine.count >= Self.mostPerBot {
            guard let oldest = mine.filter(\.resting).min(by: { $0.lastSeen < $1.lastSeen }) else { return false }
            end(oldest)
            return all.count - 1 < Self.mostSessions
        }
        return all.count < Self.mostSessions
    }

    func makeSession(_ bot: AgentToken) -> ListenSession {
        let id = AgentTokens.base64url(AgentTokens.secureBytes(24))
        let place = self.place
        let binary = self.binary
        let greeting = greetingWait
        let session = ListenSession(id: id, bot: bot.name, hash: bot.hash) { output in
            MCPRelay.make(hello: ListenSession.hello(bot: bot.name), place: place, binary: binary, overHTTP: true, patience: greeting, output: output)
        }
        lock.lock()
        sessions[id] = session
        lock.unlock()
        log("\(bot.name) opened a session")
        return session
    }

    private func answer(_ waiter: ListenSession.Waiter, in session: ListenSession, on connection: HTTPConnection, streaming: Bool, headers: [(String, String)]) -> Bool {
        defer { session.done(waiter) }
        if streaming { connection.stream(headers) }
        while true {
            let (data, closed) = waiter.outbox.take(within: 15)
            guard let data else {
                if closed {
                    if streaming { return connection.send(event: nil, last: true) }
                    return refuse(connection, 404, "The session ended", code: -32001)
                }
                if streaming, !connection.ping() { return false }
                if !streaming, connection.hungUp { return false }
                continue
            }
            let found = MCPRelay.method(data)
            let final = found.method == nil && found.id == waiter.key
            if streaming {
                guard connection.send(event: data, last: final) else { return false }
                if final { return true }
            } else if final {
                var body = data
                while body.last == 0x0A { body.removeLast() }
                return connection.respond(200, headers, body: body, type: "application/json")
            }
        }
    }

    private func get(_ request: HTTPRequest, bot: AgentToken, on connection: HTTPConnection) -> Bool {
        guard request.accepts("text/event-stream") else { return refuse(connection, 406, "A GET here is an event stream, so accept text/event-stream") }
        let (found, ok) = find(request, bot: bot, on: connection)
        guard let session = found else { return ok }
        let outbox = session.open()
        defer { session.drop(outbox) }
        connection.stream([("Mcp-Session-Id", session.id)])
        guard connection.ping() else { return false }
        while true {
            let (data, closed) = outbox.take(within: 15)
            if closed || !book.holds(session.hash) { return connection.send(event: nil, last: true) }
            if let data {
                guard connection.send(event: data) else { return false }
            } else if !connection.ping() {
                return false
            }
        }
    }

    private func delete(_ request: HTTPRequest, bot: AgentToken, on connection: HTTPConnection) -> Bool {
        let (found, ok) = find(request, bot: bot, on: connection)
        guard let session = found else { return ok }
        end(session)
        return connection.respond(204)
    }

    func end(_ session: ListenSession) {
        lock.lock()
        let was = sessions.removeValue(forKey: session.id) != nil
        lock.unlock()
        session.end()
        if was { log("\(session.bot)'s session ended") }
    }

    var replaced: () -> Bool = { false }
    var restart: () -> Void = {}

    func sweep(at now: Date = Date()) {
        lock.lock()
        let all = Array(sessions.values)
        lock.unlock()
        for session in all {
            if !book.holds(session.hash) || session.idle(at: now, limit: Self.idleLimit) {
                end(session)
            } else {
                session.revive()
            }
        }
        if replaced(), !all.contains(where: \.busy) { restart() }
    }

    static func settle(host: String?, port: UInt16, interfaces: () -> [(name: String, host: String)] = ListenPlace.interfaces,
                       bind: (ListenSpot) -> (fd: Int32, spot: ListenSpot)? = Listener.bind, pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                       waiting: (String) -> Void) throws -> (fd: Int32, spot: ListenSpot) {
        var told = false
        while true {
            guard let found = host.flatMap(ListenPlace.numeric) ?? ListenPlace.tailscale(interfaces()) else {
                if !told { waiting("Waiting for a Tailscale address on this Mac") }
                told = true
                pause(5)
                continue
            }
            let spot = ListenSpot(host: found, port: port)
            if let bound = bind(spot) { return bound }
            if errno == EADDRINUSE {
                throw Failure("in_use", "Something else already listens on \(spot.shown):\(spot.port)", hint: "Pick another port with --listen HOST:PORT")
            }
            if !told { waiting("Waiting until \(spot.shown) is up on this Mac") }
            told = true
            pause(5)
        }
    }

    static func run(_ words: [String], context: Context) throws -> Exit {
        let options = try Options.parse(words)
        signal(SIGPIPE, SIG_IGN)
        let console = context.console
        let tokens = AgentTokens(place: context.place)
        try tokens.ensureFolder()
        let state = ListenState(folder: tokens.folder)
        let (host, port) = try ListenPlace.parse(options.asked)
        let waiting = { (said: String) in
            console.note(said)
            state.write(["state": "waiting", "pid": Int(getpid())])
        }
        let bound: (fd: Int32, spot: ListenSpot)
        do {
            bound = try settle(host: host, port: port, waiting: waiting)
        } catch {
            state.clear()
            throw error
        }
        let listener = Listener(fd: bound.fd, spot: bound.spot, place: context.place, binary: context.binary, book: TokenBook(tokens))
        listener.log = { console.note($0) }
        let started = FileIdentity(path: context.binary)
        listener.replaced = {
            guard getppid() == 1, let started, let now = FileIdentity(path: context.binary) else { return false }
            return now != started
        }
        listener.restart = {
            console.note("broadway was updated, so the listener stops for launchd to start the new one")
            exit(0)
        }
        let awake = KeepAwake()
        if !options.allowSleep { awake.hold() }
        state.write(["state": "listening", "pid": Int(getpid()), "url": bound.spot.url, "host": bound.spot.host, "port": Int(bound.spot.port), "awake": awake.holding])
        console.note("Listening on \(bound.spot.url)")
        if tokens.load().isEmpty { console.note("No bot has a token yet. Make one with broadway agents token create NAME.") }
        listener.start()
        while true { Thread.sleep(forTimeInterval: 3600) }
    }
}

struct ListenState {
    let folder: String
    var path: String { folder + "/listen.json" }

    func write(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        try? AgentTokens.writeSecret(data, to: path)
    }

    func clear() {
        unlink(path)
    }

    func read(alive: (Int32) -> Bool = ListenState.alive) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let pid = (object["pid"] as? NSNumber)?.int32Value, alive(pid) else { return nil }
        return object
    }

    static func alive(_ pid: Int32) -> Bool {
        pid > 1 && (kill(pid, 0) == 0 || errno == EPERM)
    }
}
