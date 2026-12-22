import Darwin
import Foundation

struct HTTPRequest {
    var method: String
    var target: String
    var version: String
    var headers: [String: String]
    var body: Data

    enum Problem: Error {
        case malformed
        case tooLarge
    }

    static let headLimit = 32 * 1024
    static let bodyLimit = 8 * 1024 * 1024

    var path: String { String(target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "") }

    func header(_ name: String) -> String? { headers[name.lowercased()] }

    var keepAlive: Bool {
        let said = header("connection")?.lowercased() ?? ""
        if version == "HTTP/1.0" { return said.contains("keep-alive") }
        return !said.contains("close")
    }

    func accepts(_ type: String) -> Bool {
        (header("accept") ?? "").lowercased().contains(type)
    }

    struct Head {
        var request: HTTPRequest
        var start: Data.Index
        var length: Int?
    }

    static func head(_ buffer: Data) throws -> Head? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            if buffer.count > headLimit { throw Problem.tooLarge }
            return nil
        }
        guard end.lowerBound - buffer.startIndex <= headLimit else { throw Problem.tooLarge }
        let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { throw Problem.malformed }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { throw Problem.malformed }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw Problem.malformed }
            headers[name] = headers[name].map { $0 + ", " + value } ?? value
        }
        let request = HTTPRequest(method: first[0].uppercased(), target: first[1], version: first[2], headers: headers, body: Data())
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            return Head(request: request, start: end.upperBound, length: nil)
        }
        let length = try headers["content-length"].map { text -> Int in
            guard let number = Int(text), number >= 0 else { throw Problem.malformed }
            return number
        } ?? 0
        guard length <= bodyLimit else { throw Problem.tooLarge }
        return Head(request: request, start: end.upperBound, length: length)
    }

    static func parse(_ buffer: inout Data) throws -> HTTPRequest? {
        guard let found = try head(buffer) else { return nil }
        let start = found.start
        var request = found.request
        let used: Int
        if let length = found.length {
            guard buffer.endIndex - start >= length else { return nil }
            request.body = Data(buffer[start..<(start + length)])
            used = length
        } else {
            guard let whole = try chunked(buffer[start...]) else { return nil }
            (request.body, used) = whole
        }
        buffer = Data(buffer[(start + used)...])
        return request
    }

    static func chunked(_ data: Data) throws -> (Data, Int)? {
        var body = Data()
        var at = data.startIndex
        let crlf = Data("\r\n".utf8)
        while true {
            guard let line = data[at...].range(of: crlf) else {
                if data.endIndex - at > 1024 { throw Problem.malformed }
                return nil
            }
            let sizeText = String(decoding: data[at..<line.lowerBound], as: UTF8.self).split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard let size = Int(sizeText, radix: 16), size >= 0 else { throw Problem.malformed }
            at = line.upperBound
            if size == 0 {
                guard let trailer = data[at...].range(of: Data("\r\n".utf8)) else { return nil }
                var close = trailer
                while close.lowerBound != at {
                    at = close.upperBound
                    guard let next = data[at...].range(of: crlf) else { return nil }
                    close = next
                }
                return (body, close.upperBound - data.startIndex)
            }
            guard size <= bodyLimit - body.count else { throw Problem.tooLarge }
            guard data.endIndex - at >= size + 2 else { return nil }
            body.append(data[at..<(at + size)])
            at += size
            guard data[at..<(at + 2)] == crlf else { throw Problem.malformed }
            at += 2
        }
    }
}

enum HTTPStatus {
    static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 202: "Accepted"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 406: "Not Acceptable"
        case 408: "Request Timeout"
        case 413: "Content Too Large"
        case 415: "Unsupported Media Type"
        case 429: "Too Many Requests"
        case 503: "Service Unavailable"
        default: "Error"
        }
    }

    static func head(_ status: Int, _ headers: [(String, String)]) -> Data {
        var text = "HTTP/1.1 \(status) \(reason(status))\r\n"
        for (name, value) in headers { text += "\(name): \(value)\r\n" }
        return Data((text + "\r\n").utf8)
    }
}

final class HTTPConnection {
    enum Next {
        case request(HTTPRequest)
        case refused(keep: Bool)
        case closed
        case bad(Int)
    }

    static let skipLimit = 64 * 1024

    let fd: Int32
    let peer: String
    var trusted = false
    private var buffer = Data()
    private var pendingHead: Data?

    init(fd: Int32, peer: String) {
        self.fd = fd
        self.peer = peer
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
        var patience = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
    }

    func next(idle: TimeInterval = 300, whole: TimeInterval = 30, admit: ((HTTPRequest) -> Bool)? = nil) -> Next {
        let opened = Date()
        var started: Date? = buffer.isEmpty ? nil : opened
        var admitted = admit == nil
        var skipping: (left: Int, keep: Bool)?
        while true {
            if let skip = skipping {
                let dropped = min(skip.left, buffer.count)
                buffer = Data(buffer.dropFirst(dropped))
                if skip.left == dropped { return .refused(keep: skip.keep) }
                skipping = (skip.left - dropped, skip.keep)
            } else {
                do {
                    if !admitted, let admit, let head = try HTTPRequest.head(buffer) {
                        if admit(head.request) {
                            admitted = true
                        } else {
                            guard let length = head.length, length <= Self.skipLimit else { return .refused(keep: false) }
                            buffer = Data(buffer[head.start...])
                            skipping = (length, head.request.keepAlive)
                            continue
                        }
                    }
                    if admitted, let found = try HTTPRequest.parse(&buffer) { return .request(found) }
                } catch HTTPRequest.Problem.tooLarge {
                    return .bad(413)
                } catch {
                    return .bad(400)
                }
            }
            let now = Date()
            let left = started.map { whole - now.timeIntervalSince($0) } ?? idle - now.timeIntervalSince(opened)
            if left <= 0 { return started == nil || skipping != nil ? .closed : .bad(408) }
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&poller, 1, Int32(min(left, 1) * 1000))
            if ready < 0 {
                if errno == EINTR { continue }
                return .closed
            }
            if ready == 0 { continue }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let count = read(fd, &chunk, chunk.count)
            if count <= 0 { return .closed }
            if started == nil { started = Date() }
            buffer.append(contentsOf: chunk[0..<count])
        }
    }

    @discardableResult
    func write(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var sent = 0
            while sent < raw.count {
                let wrote = Darwin.write(fd, base.advanced(by: sent), raw.count - sent)
                if wrote < 0, errno == EINTR { continue }
                if wrote <= 0 { return false }
                sent += wrote
            }
            return true
        }
    }

    @discardableResult
    func respond(_ status: Int, _ headers: [(String, String)] = [], body: Data = Data(), type: String? = nil, close: Bool = false) -> Bool {
        var all = headers
        if let type { all.append(("Content-Type", type)) }
        if status != 204 { all.append(("Content-Length", String(body.count))) }
        if close { all.append(("Connection", "close")) }
        return write(HTTPStatus.head(status, all) + body)
    }

    func stream(_ headers: [(String, String)] = []) {
        pendingHead = HTTPStatus.head(200, [("Content-Type", "text/event-stream"), ("Cache-Control", "no-cache"), ("Transfer-Encoding", "chunked")] + headers)
    }

    static func chunk(_ data: Data) -> Data {
        Data((String(data.count, radix: 16) + "\r\n").utf8) + data + Data("\r\n".utf8)
    }

    static func event(_ message: Data) -> Data {
        var line = message
        while line.last == 0x0A || line.last == 0x0D { line.removeLast() }
        return Data("event: message\ndata: ".utf8) + line + Data("\n\n".utf8)
    }

    static let end = Data("0\r\n\r\n".utf8)

    @discardableResult
    func send(event message: Data?, last: Bool = false) -> Bool {
        var out = pendingHead ?? Data()
        pendingHead = nil
        if let message { out += Self.chunk(Self.event(message)) }
        if last { out += Self.end }
        return write(out)
    }

    @discardableResult
    func ping() -> Bool {
        var out = pendingHead ?? Data()
        pendingHead = nil
        out += Self.chunk(Data(": ping\n\n".utf8))
        return write(out)
    }

    var hungUp: Bool {
        var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&poller, 1, 0) > 0 else { return false }
        if poller.revents & Int16(POLLHUP | POLLERR) != 0 { return true }
        var byte: UInt8 = 0
        return recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT) == 0
    }

    func close() {
        Darwin.close(fd)
    }
}
