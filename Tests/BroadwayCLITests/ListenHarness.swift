import Darwin
import Foundation
@testable import BroadwayCLI

final class FakeApp {
    let path: String
    private var fd: Int32 = -1
    private let lock = NSLock()
    private var said: [[String: Any]] = []
    private var heard: [[String: Any]] = []
    private var clients: [Int32] = []
    var silent = false

    init(path: String) {
        self.path = path
    }

    var hellos: [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return said
    }

    var lines: [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return heard
    }

    func start() {
        unlink(path)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        _ = UnixAddress.call(fd, path) { Darwin.bind($0, $1, $2) }
        listen(fd, 16)
        let server = fd
        Thread { [weak self] in
            while true {
                let client = accept(server, nil, nil)
                if client < 0 { return }
                self?.lock.lock()
                self?.clients.append(client)
                self?.lock.unlock()
                Thread { self?.serve(client) }.start()
            }
        }.start()
    }

    func stop() {
        lock.lock()
        let all = clients
        clients = []
        lock.unlock()
        shutdown(fd, SHUT_RDWR)
        close(fd)
        for client in all { shutdown(client, SHUT_RDWR) }
        unlink(path)
    }

    private func send(_ client: Int32, _ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(0x0A)
        data.withUnsafeBytes { _ = write(client, $0.baseAddress, $0.count) }
    }

    private func serve(_ client: Int32) {
        var buffer = Data()
        var greeted = false
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = read(client, &chunk, chunk.count)
            if count <= 0 { break }
            buffer.append(contentsOf: chunk[0..<count])
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                if !greeted {
                    greeted = true
                    lock.lock()
                    said.append(object)
                    let quiet = silent
                    lock.unlock()
                    if quiet { continue }
                    send(client, ["mcp": true, "link": UUID().uuidString.lowercased()])
                    continue
                }
                lock.lock()
                heard.append(object)
                lock.unlock()
                answer(object, on: client)
            }
        }
        close(client)
    }

    private func answer(_ object: [String: Any], on client: Int32) {
        guard let id = object["id"], let method = object["method"] as? String else { return }
        let params = object["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            send(client, ["jsonrpc": "2.0", "id": id, "result": ["protocolVersion": "2025-06-18", "capabilities": ["tools": ["listChanged": true]], "serverInfo": ["name": "fake", "version": "1"]] as [String: Any]])
        case "tools/list":
            send(client, ["jsonrpc": "2.0", "id": id, "result": ["tools": [["name": "tabs", "inputSchema": ["type": "object"]]]]])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            if name == "slow" {
                let token = (params["_meta"] as? [String: Any])?["progressToken"] ?? NSNull()
                send(client, ["jsonrpc": "2.0", "method": "notifications/progress", "params": ["progressToken": token, "progress": 1, "message": "Waiting"] as [String: Any]])
                send(client, ["jsonrpc": "2.0", "method": "notifications/tools/list_changed"])
                Thread.sleep(forTimeInterval: 0.05)
            }
            if name == "nudge" { send(client, ["jsonrpc": "2.0", "method": "notifications/tools/list_changed"]) }
            if name == "hang" { return }
            let text = (try? JSONSerialization.data(withJSONObject: params, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
            send(client, ["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": text]], "isError": false] as [String: Any]])
        default:
            send(client, ["jsonrpc": "2.0", "id": id, "result": [String: Any]()])
        }
    }
}

struct Reply {
    var status: Int
    var headers: [String: String]
    var body: Data

    var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }

    var events: [[String: Any]] {
        String(decoding: body, as: UTF8.self).components(separatedBy: "\n").compactMap { line in
            guard line.hasPrefix("data: ") else { return nil }
            return (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(6).utf8))) as? [String: Any]
        }
    }
}

final class Caller {
    let fd: Int32
    private var buffer = Data()

    init?(port: UInt16) {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
        let joined = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard joined == 0 else {
            close(fd)
            return nil
        }
        var patience = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
    }

    deinit {
        close(fd)
    }

    func send(_ method: String, token: String?, session: String? = nil, body: [String: Any]? = nil, headers: [String: String] = [:], accept: String = "application/json, text/event-stream") {
        let data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        var text = "\(method) /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nAccept: \(accept)\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\n"
        if let token { text += "Authorization: Bearer \(token)\r\n" }
        if let session { text += "Mcp-Session-Id: \(session)\r\n" }
        for (name, value) in headers { text += "\(name): \(value)\r\n" }
        let all = Data((text + "\r\n").utf8) + data
        all.withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
    }

    func raw(_ text: String) {
        let all = Data(text.utf8)
        all.withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
    }

    private func fill() -> Bool {
        var chunk = [UInt8](repeating: 0, count: 65536)
        let count = read(fd, &chunk, chunk.count)
        guard count > 0 else { return false }
        buffer.append(contentsOf: chunk[0..<count])
        return true
    }

    private func line() -> String? {
        while true {
            if let range = buffer.range(of: Data("\r\n".utf8)) {
                let found = String(decoding: buffer[buffer.startIndex..<range.lowerBound], as: UTF8.self)
                buffer = Data(buffer[range.upperBound...])
                return found
            }
            guard fill() else { return nil }
        }
    }

    private func bytes(_ count: Int) -> Data? {
        while buffer.count < count { guard fill() else { return nil } }
        let found = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return found
    }

    func head() -> (Int, [String: String])? {
        guard let first = line(), let status = first.split(separator: " ").dropFirst().first.flatMap({ Int($0) }) else { return nil }
        var headers: [String: String] = [:]
        while let next = line(), !next.isEmpty {
            guard let colon = next.firstIndex(of: ":") else { continue }
            headers[next[..<colon].lowercased()] = next[next.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return (status, headers)
    }

    func chunk() -> Data? {
        guard let size = line().flatMap({ Int($0, radix: 16) }) else { return nil }
        if size == 0 {
            _ = line()
            return nil
        }
        let found = bytes(size)
        _ = line()
        return found
    }

    func reply() -> Reply? {
        guard let (status, headers) = head() else { return nil }
        if headers["transfer-encoding"]?.contains("chunked") == true {
            var body = Data()
            while let next = chunk() { body.append(next) }
            return Reply(status: status, headers: headers, body: body)
        }
        let length = headers["content-length"].flatMap { Int($0) } ?? 0
        return Reply(status: status, headers: headers, body: length > 0 ? bytes(length) ?? Data() : Data())
    }

    func event() -> [String: Any]? {
        while let next = chunk() {
            if let found = Reply(status: 200, headers: [:], body: next).events.first { return found }
        }
        return nil
    }
}

final class ListenWorld {
    let folder: String
    let app: FakeApp
    let tokens: AgentTokens
    let listener: Listener
    let port: UInt16

    init() throws {
        folder = "/tmp/bw-" + UUID().uuidString.prefix(8).lowercased()
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        app = FakeApp(path: folder + "/broadway.sock")
        app.start()
        tokens = AgentTokens(folder: folder)
        guard let bound = Listener.bind(ListenSpot(host: "127.0.0.1", port: 0)) else { throw Failure("failed", "no port") }
        port = bound.spot.port
        let place = Place(socket: folder + "/broadway.sock", wakes: false, world: nil, bundle: nil, named: true)
        listener = Listener(fd: bound.fd, spot: bound.spot, place: place, binary: "/usr/bin/true", book: TokenBook(tokens))
        listener.start()
    }

    func close() {
        listener.stop()
        app.stop()
        try? FileManager.default.removeItem(atPath: folder)
    }

    func caller() throws -> Caller {
        guard let made = Caller(port: port) else { throw Failure("failed", "no connection") }
        return made
    }

    static let initialize: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                            "params": ["protocolVersion": "2025-06-18", "capabilities": [String: Any](), "clientInfo": ["name": "claude-code", "version": "9"]] as [String: Any]]

    func open(_ caller: Caller, token: String) -> String? {
        caller.send("POST", token: token, body: Self.initialize)
        guard let reply = caller.reply(), reply.status == 200 else { return nil }
        return reply.headers["mcp-session-id"]
    }
}
