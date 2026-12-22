import CryptoKit
import Darwin
import Foundation
import Security

struct AgentToken: Equatable {
    var name: String
    var hash: String
    var created: Date
}

final class AgentTokens {
    static let prefix = "broadway_"
    static let fileName = "agent-tokens.json"
    static let usedName = "agent-tokens-used.json"
    static let lockName = "agent-tokens.lock"
    static let longest = 40

    let folder: String

    init(folder: String) {
        self.folder = folder
    }

    convenience init(place: Place) {
        self.init(folder: (place.socket as NSString).deletingLastPathComponent)
    }

    var path: String { folder + "/" + Self.fileName }
    var usedPath: String { folder + "/" + Self.usedName }

    static let badName = Failure.usage("A bot's name is 1 to \(longest) letters, digits, spaces or dashes, such as Courier")

    static func check(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard (1...longest).contains(trimmed.count),
              trimmed.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == " " || $0 == "-") }),
              let first = trimmed.first, let last = trimmed.last,
              first.isLetter || first.isNumber, last.isLetter || last.isNumber,
              !trimmed.contains("  ") else { throw badName }
        return trimmed
    }

    static func secureBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            return Data((0..<count).map { _ in UInt8.random(in: 0...255) })
        }
        return Data(bytes)
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func make(random: (Int) -> Data = secureBytes) -> String {
        prefix + base64url(random(32))
    }

    static func digest(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func same(_ one: String, _ other: String) -> Bool {
        let left = Array(one.utf8)
        let right = Array(other.utf8)
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in left.indices { difference |= left[index] ^ right[index] }
        return difference == 0
    }

    static func match(_ token: String, in tokens: [AgentToken]) -> AgentToken? {
        let hash = digest(token)
        var found: AgentToken?
        for each in tokens where same(each.hash, hash) { found = each }
        return found
    }

    private static let stamp: ISO8601DateFormatter = {
        let made = ISO8601DateFormatter()
        made.formatOptions = [.withInternetDateTime]
        return made
    }()

    static func date(_ text: Any?) -> Date? { (text as? String).flatMap { stamp.date(from: $0) } }
    static func text(_ date: Date) -> String { stamp.string(from: date) }

    func load() -> [AgentToken] {
        guard let data = FileManager.default.contents(atPath: path),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = object["tokens"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let name = row["name"] as? String, let hash = row["sha256"] as? String else { return nil }
            return AgentToken(name: name, hash: hash, created: Self.date(row["created"]) ?? Date(timeIntervalSince1970: 0))
        }
    }

    func used() -> [String: Date] {
        guard let data = FileManager.default.contents(atPath: usedPath),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        return object.compactMapValues { Self.date($0) }
    }

    func ensureFolder() throws {
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue { return }
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw Failure("failed", "Couldn't make \(folder)", hint: error.localizedDescription)
        }
    }

    static func writeSecret(_ data: Data, to path: String) throws {
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure("failed", "Couldn't write \(path)", hint: reason(errno, at: path)) }
        defer { close(fd) }
        guard fchmod(fd, 0o600) == 0 else { throw Failure("failed", "Couldn't make \(path) private", hint: reason(errno, at: path)) }
        let wrote = data.withUnsafeBytes { raw -> Bool in
            var sent = 0
            while sent < raw.count {
                let count = Darwin.write(fd, raw.baseAddress!.advanced(by: sent), raw.count - sent)
                if count <= 0 { return false }
                sent += count
            }
            return true
        }
        guard wrote else { throw Failure("failed", "Couldn't write \(path)", hint: reason(errno, at: path)) }
    }

    static func reason(_ code: Int32, at path: String) -> String {
        if code == ELOOP { return "\(path) is a link, and a token is never written through one. Remove it or name another file." }
        return String(cString: strerror(code))
    }

    private func replace(_ path: String, with object: Any) throws {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        let temporary = path + ".\(getpid()).new"
        try Self.writeSecret(data + Data([0x0A]), to: temporary)
        guard rename(temporary, path) == 0 else {
            let code = errno
            unlink(temporary)
            throw Failure("failed", "Couldn't write \(path)", hint: Self.reason(code, at: path))
        }
    }

    private func save(_ tokens: [AgentToken]) throws {
        let rows: [[String: Any]] = tokens.map { ["name": $0.name, "sha256": $0.hash, "created": Self.text($0.created)] }
        try replace(path, with: ["tokens": rows])
    }

    private func locked<T>(_ work: () throws -> T) throws -> T {
        try ensureFolder()
        let fd = open(folder + "/" + Self.lockName, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure("failed", "Couldn't open the token list in \(folder)", hint: String(cString: strerror(errno))) }
        defer { close(fd) }
        flock(fd, LOCK_EX)
        defer { flock(fd, LOCK_UN) }
        return try work()
    }

    func create(_ name: String, now: Date = Date(), random: (Int) -> Data = AgentTokens.secureBytes) throws -> String {
        let name = try Self.check(name)
        return try locked {
            var tokens = load()
            if tokens.contains(where: { $0.name.lowercased() == name.lowercased() }) {
                throw Failure("exists", "\(name) already has a token", hint: "Revoke it first with broadway agents token revoke \"\(name)\", then make a new one")
            }
            let token = Self.make(random: random)
            tokens.append(AgentToken(name: name, hash: Self.digest(token), created: now))
            try save(tokens)
            return token
        }
    }

    @discardableResult
    func revoke(_ name: String) throws -> AgentToken {
        try locked {
            var tokens = load()
            guard let at = tokens.firstIndex(where: { $0.name.lowercased() == name.trimmingCharacters(in: .whitespaces).lowercased() }) else {
                throw Failure("not_found", "No bot named \(name) has a token", hint: "broadway agents token list shows them")
            }
            let gone = tokens.remove(at: at)
            try save(tokens)
            var seen = used()
            if seen.removeValue(forKey: gone.name) != nil { try? replace(usedPath, with: seen.mapValues(Self.text)) }
            return gone
        }
    }

    func noteUsed(_ name: String, at now: Date = Date()) {
        _ = try? locked {
            guard load().contains(where: { $0.name == name }) else { return }
            var seen = used()
            seen[name] = now
            try replace(usedPath, with: seen.mapValues(Self.text))
        }
    }

    func rows() -> [[String: Any]] {
        let seen = used()
        return load().map { token in
            var row: [String: Any] = ["name": token.name, "created": Self.text(token.created)]
            if let last = seen[token.name] { row["used"] = Self.text(last) }
            return row
        }
    }
}

final class TokenBook {
    let tokens: AgentTokens
    private let lock = NSLock()
    private var seen: [Int] = []
    private var cached: [AgentToken] = []
    private var noted: [String: Date] = [:]

    init(_ tokens: AgentTokens) {
        self.tokens = tokens
    }

    private func mark() -> [Int] {
        var info = stat()
        guard stat(tokens.path, &info) == 0 else { return [] }
        return [Int(info.st_dev), Int(info.st_ino), Int(info.st_size), Int(info.st_mtimespec.tv_sec), Int(info.st_mtimespec.tv_nsec)]
    }

    var current: [AgentToken] {
        lock.lock()
        defer { lock.unlock() }
        let now = mark()
        if now != seen {
            seen = now
            cached = now.isEmpty ? [] : tokens.load()
        }
        return cached
    }

    func bot(for token: String) -> AgentToken? {
        AgentTokens.match(token, in: current)
    }

    func holds(_ hash: String) -> Bool {
        current.contains { AgentTokens.same($0.hash, hash) }
    }

    func note(_ name: String, at now: Date = Date()) {
        lock.lock()
        let due = noted[name].map { now.timeIntervalSince($0) >= 60 } ?? true
        if due { noted[name] = now }
        lock.unlock()
        if due { tokens.noteUsed(name, at: now) }
    }
}

final class Throttle {
    let limit: Int
    let window: TimeInterval
    private let lock = NSLock()
    private var failures: [String: [Date]] = [:]

    init(limit: Int = 10, window: TimeInterval = 60) {
        self.limit = limit
        self.window = window
    }

    func blocked(_ address: String, at now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let recent = (failures[address] ?? []).filter { now.timeIntervalSince($0) < window }
        failures[address] = recent.isEmpty ? nil : recent
        return recent.count >= limit
    }

    func failed(_ address: String, at now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        if failures.count > 4096 { failures = failures.filter { $0.value.contains { now.timeIntervalSince($0) < window } } }
        failures[address, default: []].append(now)
    }
}
