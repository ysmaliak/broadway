import Foundation

final class Outbox {
    private let condition = NSCondition()
    private var items: [Data] = []
    private(set) var closed = false

    func put(_ data: Data) {
        condition.lock()
        if !closed {
            items.append(data)
            condition.signal()
        }
        condition.unlock()
    }

    func close() {
        condition.lock()
        closed = true
        condition.broadcast()
        condition.unlock()
    }

    func take(within seconds: TimeInterval) -> (data: Data?, closed: Bool) {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(seconds)
        while items.isEmpty, !closed {
            if !condition.wait(until: deadline) { break }
        }
        if !items.isEmpty { return (items.removeFirst(), false) }
        return (nil, closed)
    }
}

final class ListenSession {
    final class Waiter {
        let key: String
        let line: Data
        let streaming: Bool
        let token: String?
        let outbox = Outbox()

        init(key: String, line: Data, streaming: Bool, token: String?) {
            self.key = key
            self.line = line
            self.streaming = streaming
            self.token = token
        }
    }

    let id: String
    let bot: String
    let hash: String
    private(set) var relay: MCPRelay!
    private let lock = NSLock()
    private let taking = NSLock()
    private var waiters: [String: Waiter] = [:]
    private var order: [String] = []
    private var streams: [Outbox] = []
    private var lastUsed: Date
    private(set) var ended = false

    init(id: String, bot: String, hash: String, now: Date = Date(), make: (_ output: @escaping (Data) -> Void) -> MCPRelay) {
        self.id = id
        self.bot = bot
        self.hash = hash
        lastUsed = now
        relay = make { [weak self] data in self?.route(data) }
        relay.lost = { [weak self] app in self?.lost(app) }
    }

    static func hello(bot: String) -> [String: Any] {
        ["op": "mcp", "agent": ["id": bot, "name": bot, "remote": true] as [String: Any], "bot": bot]
    }

    static func key(_ value: Any?) -> String? {
        value.map { "\($0)" }
    }

    func touch(at now: Date = Date()) {
        lock.lock()
        lastUsed = now
        lock.unlock()
    }

    var lastSeen: Date {
        lock.lock()
        defer { lock.unlock() }
        return lastUsed
    }

    var resting: Bool {
        lock.lock()
        defer { lock.unlock() }
        return waiters.isEmpty && streams.isEmpty
    }

    var busy: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !waiters.isEmpty
    }

    func idle(at now: Date, limit: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return waiters.isEmpty && streams.isEmpty && now.timeIntervalSince(lastUsed) >= limit
    }

    func ask(_ line: Data, id: Any, streaming: Bool, token: Any?) -> Waiter {
        let waiter = Waiter(key: Self.key(id) ?? "", line: line, streaming: streaming, token: Self.key(token))
        lock.lock()
        let closed = ended
        if !closed {
            waiters[waiter.key] = waiter
            order.append(waiter.key)
            lastUsed = Date()
        }
        lock.unlock()
        if closed {
            waiter.outbox.close()
            return waiter
        }
        taking.lock()
        _ = relay.take(line) { self.relay.toApp($0) }
        taking.unlock()
        return waiter
    }

    func tell(_ line: Data) {
        touch()
        taking.lock()
        _ = relay.take(line) { self.relay.toApp($0) }
        taking.unlock()
    }

    func done(_ waiter: Waiter) {
        lock.lock()
        if waiters[waiter.key] === waiter {
            waiters[waiter.key] = nil
            order.removeAll { $0 == waiter.key }
        }
        lastUsed = Date()
        lock.unlock()
    }

    func route(_ line: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        lock.lock()
        var target: Outbox?
        if object["method"] == nil, let key = Self.key(object["id"]) {
            target = waiters[key]?.outbox
        } else {
            let params = object["params"] as? [String: Any]
            let token = Self.key(params?["progressToken"])
            let streaming = order.compactMap { waiters[$0] }.filter(\.streaming)
            if let token, let owner = streaming.last(where: { $0.token == token }) {
                target = owner.outbox
            } else if object["method"] as? String != "notifications/progress", let newest = streaming.last {
                target = newest.outbox
            } else {
                target = streams.last
            }
        }
        lock.unlock()
        target?.put(line)
    }

    func open() -> Outbox {
        let outbox = Outbox()
        lock.lock()
        if ended {
            outbox.close()
        } else {
            streams.append(outbox)
            lastUsed = Date()
        }
        lock.unlock()
        return outbox
    }

    func drop(_ outbox: Outbox) {
        lock.lock()
        streams.removeAll { $0 === outbox }
        lastUsed = Date()
        lock.unlock()
        outbox.close()
    }

    func revive() {
        guard !relay.linked else { return }
        taking.lock()
        relay.revive()
        taking.unlock()
    }

    func lost(_ app: AppLink) {
        guard !relay.linked else { return }
        lock.lock()
        let left = order.compactMap { waiters[$0] }
        lock.unlock()
        for waiter in left { relay.unavailable(waiter.line) }
    }

    func end() {
        lock.lock()
        ended = true
        let open = streams + waiters.values.map(\.outbox)
        streams = []
        lock.unlock()
        open.forEach { $0.close() }
        relay.close()
    }
}
