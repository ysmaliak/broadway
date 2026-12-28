import Foundation
import AppKit
import CryptoKit

struct LiveMoment: Equatable {
    var active: Bool
    var away: TimeInterval
    var asleep = false
    var online = true
    var idle: TimeInterval? = nil
}

enum LiveEvery: Int, CaseIterable {
    case minute = 1, five = 5, quarter = 15, half = 30, hour = 60

    static let key = "live.every"
    static let usual = LiveEvery.five

    static func stored(_ minutes: Int) -> LiveEvery { LiveEvery(rawValue: minutes) ?? usual }

    var interval: TimeInterval { TimeInterval(rawValue) * 60 }

    var title: String {
        switch self {
        case .minute: return "Every minute"
        case .five: return "Every 5 minutes"
        case .quarter: return "Every 15 minutes"
        case .half: return "Every 30 minutes"
        case .hour: return "Every hour"
        }
    }
}

enum LivePace {
    static let seen: TimeInterval = LiveEvery.usual.interval
    static let unseen: TimeInterval = 20 * 60
    static let idle: TimeInterval = 5 * 60
    static let gone: TimeInterval = 2 * 60 * 60
    static let catchUp: TimeInterval = 60
    static let tick: TimeInterval = 60

    static func engaged(_ moment: LiveMoment) -> Bool {
        moment.active && moment.away < idle && !moment.asleep && moment.online
    }

    static func attended(_ moment: LiveMoment) -> Bool {
        (moment.idle ?? moment.away) < idle && !moment.asleep
    }

    static func present(_ moment: LiveMoment) -> Bool {
        attended(moment) && moment.online
    }

    static func interval(_ moment: LiveMoment, every: TimeInterval = seen) -> TimeInterval? {
        guard !moment.asleep, moment.online else { return nil }
        if present(moment) { return every }
        return moment.away < gone ? max(every, unseen) : nil
    }

    static func pace(_ folder: LiveFolder, every: TimeInterval) -> TimeInterval {
        folder.source.heavy ? max(every, LiveDrive.every) : every
    }

    static func due(_ read: Date?, now: Date, every: TimeInterval?, before next: TimeInterval = 0) -> Bool {
        guard let every else { return false }
        guard let read else { return true }
        return read > now || now.timeIntervalSince(read) >= every - next
    }

    static func returned(from old: LiveMoment?, to new: LiveMoment) -> Bool {
        engaged(new) && !(old.map(engaged) ?? false)
    }

    static func woke(since: Date, idle: TimeInterval, now: Date) -> Bool {
        now.addingTimeInterval(-idle) > since.addingTimeInterval(2)
    }

    static func stale(_ read: Date?, now: Date) -> Bool {
        guard let read else { return true }
        return read > now || now.timeIntervalSince(read) >= catchUp
    }

    static func away(active: Bool, idle: TimeInterval, resigned: Date?, now: Date) -> TimeInterval {
        guard !active, let resigned else { return max(0, idle) }
        return max(idle, now.timeIntervalSince(resigned), 0)
    }

    static func wanted(_ folders: [LiveFolder], moment: LiveMoment, looked: Set<UUID>?, returned: Bool, now: Date,
                       every: TimeInterval = seen) -> [UUID] {
        let pace = interval(moment, every: every)
        return folders.filter { folder in
            guard !folder.paused, !LiveLimit.holds(folder, at: now) else { return false }
            if folder.source.heavy, let read = folder.read, read <= now, now.timeIntervalSince(read) < LiveDrive.every { return false }
            let seen = looked?.contains(folder.space) ?? true
            if LivePace.due(folder.read, now: now, every: pace, before: tick) { return true }
            return returned && seen && (stale(folder.read, now: now) || folder.state == .failed)
        }.map(\.id)
    }
}

enum LiveTouch {
    enum Cause: Equatable { case landed, moved, shown, acted }

    struct Ask: Equatable {
        var key: String
        var space: UUID
        var pauses: [UUID: Int] = [:]
        var sources: [UUID: LiveSource] = [:]
    }

    static func gap(_ cause: Cause) -> TimeInterval {
        switch cause {
        case .shown: return 60
        case .acted: return 2
        case .landed, .moved: return 5
        }
    }

    static let handsOn: TimeInterval = 5
    static let reread: TimeInterval = 60

    static func rereads(last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        return last > now || now.timeIntervalSince(last) >= reread
    }

    static func settle(_ cause: Cause) -> TimeInterval {
        cause == .acted ? 1.5 : 0.8
    }

    static func wanted(_ cause: Cause, last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        return last > now || now.timeIntervalSince(last) >= gap(cause)
    }

    static func follows(_ source: LiveSource) -> Bool {
        switch source.kind {
        case .pullRequests, .repository, .issues, .linear: return true
        default: return false
        }
    }

    static func keepsLabel(_ source: LiveSource) -> Bool {
        guard source.kind == .linear, let list = LinearAPI.List(address: source.address) else { return false }
        return list == .inbox || list == .mentions
    }

    static func patched(_ row: LiveItem, with fresh: LiveItem, in source: LiveSource) -> LiveItem {
        var item = row
        item.title = fresh.title
        item.updated = fresh.updated ?? row.updated
        item.activity = fresh.activity
        item.noticed = fresh.activity ?? row.noticed
        guard source.kind != .linear else {
            item.status = fresh.status ?? row.status
            if !keepsLabel(source) { item.label = fresh.label }
            return item
        }
        var label = fresh.label
        if let named = row.list?.label, named != PullState.draft, PullState.rank(named) < PullState.rank(label) { label = named }
        item.label = label
        item.checks = fresh.checks
        item.draft = fresh.draft
        if let branch = fresh.branch { item.branch = branch }
        return item
    }
}

final class LiveSession: Sendable {
    let session: URLSession

    init() {
        session = URLSession(configuration: LiveSessions.configuration())
    }

    deinit {
        session.finishTasksAndInvalidate()
    }
}

@MainActor
enum LiveSessions {
    private struct Kept {
        let session: URLSession
        var used: Date
    }

    static let room = 16
    static let idle: TimeInterval = 90
    private static var kept: [String: Kept] = [:]

    nonisolated static func configuration() -> URLSessionConfiguration {
        let made = URLSessionConfiguration.ephemeral
        made.httpCookieStorage = nil
        made.urlCache = nil
        return made
    }

    nonisolated static func key(for request: URLRequest) -> String? {
        guard (request.httpMethod ?? "GET").uppercased() == "GET", !request.httpShouldHandleCookies,
              let url = request.url, let host = url.host()?.lowercased() else { return nil }
        let signed = [request.value(forHTTPHeaderField: "Cookie") ?? "", request.value(forHTTPHeaderField: "Authorization") ?? ""]
            .joined(separator: "\n")
        let mark = SHA256.hash(data: Data(signed.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\(url.scheme?.lowercased() ?? "")://\(host):\(url.port ?? 0)|\(mark)"
    }

    static func session(for request: URLRequest, now: Date = Date()) -> URLSession? {
        guard let key = key(for: request) else { return nil }
        for (old, entry) in kept where now.timeIntervalSince(entry.used) > idle {
            entry.session.finishTasksAndInvalidate()
            kept[old] = nil
        }
        if let found = kept[key] {
            kept[key]?.used = now
            return found.session
        }
        if kept.count >= room, let oldest = kept.min(by: { $0.value.used < $1.value.used }) {
            oldest.value.session.finishTasksAndInvalidate()
            kept[oldest.key] = nil
        }
        let made = URLSession(configuration: configuration())
        kept[key] = Kept(session: made, used: now)
        return made
    }

    static var count: Int { kept.count }

    static func forgetAll() {
        for entry in kept.values { entry.session.finishTasksAndInvalidate() }
        kept = [:]
    }
}

struct LiveConditional {
    struct Kept: Equatable {
        var tag: String?
        var modified: String?
        var data: Data
    }

    static let room = 64
    private(set) var kept: [String: Kept] = [:]
    private var order: [String] = []

    static func key(_ request: URLRequest) -> String? {
        guard (request.httpMethod ?? "GET").uppercased() == "GET", let url = request.url?.absoluteString else { return nil }
        let secret = request.value(forHTTPHeaderField: "Cookie") ?? ""
        let digest = SHA256.hash(data: Data(secret.utf8)).map { String(format: "%02x", $0) }.joined()
        return url + "\u{0}" + digest
    }

    func asking(_ request: URLRequest) -> URLRequest {
        guard let key = Self.key(request), let kept = kept[key] else { return request }
        var asked = request
        if let tag = kept.tag { asked.setValue(tag, forHTTPHeaderField: "If-None-Match") }
        if let modified = kept.modified { asked.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
        return asked
    }

    mutating func answered(_ request: URLRequest, data: Data, status: Int, tag: String?, modified: String?) -> (Data, Int) {
        guard let key = Self.key(request) else { return (data, status) }
        if status == 304, let kept = kept[key] { return (kept.data, 200) }
        guard (200..<300).contains(status), tag != nil || modified != nil else {
            if status != 304 { forget(key) }
            return (data, status)
        }
        kept[key] = Kept(tag: tag, modified: modified, data: data)
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > Self.room { kept[order.removeFirst()] = nil }
        return (data, status)
    }

    private mutating func forget(_ key: String) {
        kept[key] = nil
        order.removeAll { $0 == key }
    }

    @MainActor static var shared = LiveConditional()

    @MainActor
    static func send(_ request: URLRequest, delegate: URLSessionTaskDelegate) async -> (Data, Int)? {
        await exchange(request, delegate: delegate).map { ($0.0, $0.1) }
    }

    @MainActor
    static func exchange(_ request: URLRequest, delegate: URLSessionTaskDelegate) async -> (Data, Int, [String: String])? {
        let asked = shared.asking(request)
        let kept = LiveSessions.session(for: asked)
        let session = kept ?? URLSession(configuration: .ephemeral)
        defer { if kept == nil { session.finishTasksAndInvalidate() } }
        guard let (data, response) = try? await session.data(for: asked, delegate: delegate) else { return nil }
        let http = response as? HTTPURLResponse
        let headers = Dictionary((http?.allHeaderFields ?? [:]).compactMap { key, value in (key as? String).map { ($0, "\(value)") } },
                                 uniquingKeysWith: { a, _ in a })
        let (body, status) = shared.answered(request, data: data, status: http?.statusCode ?? 200,
                                             tag: http?.value(forHTTPHeaderField: "ETag"), modified: http?.value(forHTTPHeaderField: "Last-Modified"))
        return (body, status, headers)
    }
}

@MainActor
final class LiveLockWatch: NSObject {
    private let heard: @MainActor (Bool) -> Void

    init(_ heard: @escaping @MainActor (Bool) -> Void) {
        self.heard = heard
        super.init()
        let wide = DistributedNotificationCenter.default()
        wide.addObserver(self, selector: #selector(locked), name: Notification.Name("com.apple.screenIsLocked"), object: nil,
                         suspensionBehavior: .deliverImmediately)
        wide.addObserver(self, selector: #selector(unlocked), name: Notification.Name("com.apple.screenIsUnlocked"), object: nil,
                         suspensionBehavior: .deliverImmediately)
    }

    func stop() {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    @objc private func locked() {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.heard(true) } }
    }

    @objc private func unlocked() {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.heard(false) } }
    }
}
