import Darwin
import Foundation

public struct ActionLogLine: Equatable {
    public var time: Date
    public var agent: String
    public var identity: String?
    public var session: String
    public var action: String
    public var act: String?
    public var url: String?
    public var result: String
    public var approval: String

    public init(time: Date, agent: String, identity: String?, session: String, action: String, act: String?, url: String?, result: String, approval: String) {
        self.time = time
        self.agent = agent
        self.identity = identity
        self.session = session
        self.action = action
        self.act = act
        self.url = url
        self.result = result
        self.approval = approval
    }

    public var object: [String: Any] {
        var found: [String: Any] = ["time": ActionLog.stamp(time), "agent": agent, "session": session, "action": action, "result": result, "approval": approval]
        if let identity { found["identity"] = identity }
        if let act { found["act"] = act }
        if let url { found["url"] = url }
        return found
    }

    public init?(_ object: [String: Any]) {
        guard let stamp = object["time"] as? String, let time = ActionLog.date(stamp), let action = object["action"] as? String else { return nil }
        self.time = time
        agent = object["agent"] as? String ?? ""
        identity = object["identity"] as? String
        session = object["session"] as? String ?? ""
        self.action = action
        act = object["act"] as? String
        url = object["url"] as? String
        result = object["result"] as? String ?? ""
        approval = object["approval"] as? String ?? ""
    }

    public var data: Data? {
        guard var line = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        line.append(0x0A)
        return line
    }
}

public enum ActionLog {
    public static let name = "agent-actions.jsonl"
    public static let olderName = "agent-actions.1.jsonl"
    public static let limit = 5_000_000
    public static let shown = 50

    public static func file(socket: String) -> URL {
        URL(fileURLWithPath: socket).deletingLastPathComponent().appendingPathComponent(name)
    }

    public static func older(_ file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent(olderName)
    }

    public static func stamp(_ date: Date) -> String {
        date.formatted(.iso8601)
    }

    public static func date(_ text: String) -> Date? {
        let whole = ISO8601DateFormatter()
        if let found = whole.date(from: text) { return found }
        whole.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let found = whole.date(from: text) { return found }
        whole.formatOptions = [.withFullDate]
        whole.timeZone = .current
        return whole.date(from: text)
    }

    public static func address(_ url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return nil }
        guard let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else {
            return ["about", "data", "blob", "javascript"].contains(scheme) ? scheme + ":" : nil
        }
        let shownHost = host.contains(":") ? "[\(host)]" : host
        let port = url.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(shownHost)\(port)\(url.path(percentEncoded: true))"
    }

    public static func append(_ line: ActionLogLine, to file: URL, limit: Int = limit) {
        guard let data = line.data else { return }
        let manager = FileManager.default
        try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? manager.attributesOfItem(atPath: file.path))?[.size] as? Int, size + data.count > limit {
            let older = older(file)
            try? manager.removeItem(at: older)
            try? manager.moveItem(at: file, to: older)
            chmod(older.path, 0o600)
        }
        let handle = open(file.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard handle >= 0 else { return }
        defer { close(handle) }
        fchmod(handle, 0o600)
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            _ = write(handle, base, bytes.count)
        }
    }

    public static func read(_ file: URL) -> [ActionLogLine] {
        [older(file), file].flatMap { place -> [ActionLogLine] in
            guard let data = try? Data(contentsOf: place) else { return [] }
            return data.split(separator: 0x0A).compactMap { piece in
                (try? JSONSerialization.jsonObject(with: Data(piece)) as? [String: Any]).flatMap(ActionLogLine.init)
            }
        }
    }

    public static func clear(_ file: URL) {
        try? FileManager.default.removeItem(at: older(file))
        try? FileManager.default.removeItem(at: file)
    }

    public static func since(_ text: String, now: Date = Date()) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        let units: [Character: Double] = ["s": 1, "m": 60, "h": 3600, "d": 86400, "w": 604_800]
        if let unit = trimmed.last.flatMap({ units[$0] }), let amount = Double(trimmed.dropLast()), amount >= 0 {
            return now.addingTimeInterval(-amount * unit)
        }
        return date(text.trimmingCharacters(in: .whitespaces))
    }

    public static func pick(_ lines: [ActionLogLine], agent: String? = nil, session: String? = nil, since: Date? = nil, limit: Int = shown) -> [ActionLogLine] {
        let wanted = agent?.lowercased()
        let kept = lines.filter { line in
            if let since, line.time < since { return false }
            if let session, line.session != session { return false }
            guard let wanted else { return true }
            return line.identity == wanted || line.agent.lowercased() == wanted || line.agent.lowercased().hasPrefix(wanted + " ")
        }.sorted { $0.time < $1.time }
        return Array(kept.suffix(max(0, limit)))
    }

    public static func table(_ lines: [ActionLogLine], zone: TimeZone = .current) -> [String] {
        guard !lines.isEmpty else { return ["No agent actions are kept yet"] }
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = zone
        clock.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let rows = lines.map { line in
            [clock.string(from: line.time), line.agent, line.act.map { "\(line.action) (\($0))" } ?? line.action, line.url ?? "", line.result, line.approval]
        }
        let heads = ["time", "agent", "action", "url", "result", "approval"]
        let widths = heads.indices.map { column in min(48, ([heads[column]] + rows.map { $0[column] }).map(\.count).max() ?? 0) }
        func cut(_ text: String, _ width: Int) -> String {
            text.count > width ? String(text.prefix(width - 1)) + "…" : text
        }
        func line(_ cells: [String]) -> String {
            cells.enumerated().map { index, cell in
                let shown = cut(cell, widths[index])
                return index == cells.count - 1 ? shown : shown.padding(toLength: widths[index], withPad: " ", startingAt: 0)
            }.joined(separator: "  ")
        }
        return [line(heads)] + rows.map(line)
    }
}

enum ActionLogCommand {
    static func run(_ arguments: [String: Any], context: Context) throws -> Exit {
        let since = try (arguments["since"] as? String).map { text -> Date in
            guard let found = ActionLog.since(text) else { throw Failure.usage("--since takes 30m, 2h, 1d or a date like 2026-12-01T09:00:00Z") }
            return found
        }
        let limit = try limitOf(arguments["limit"])
        let file = ActionLog.file(socket: context.place.socket)
        let lines = ActionLog.pick(ActionLog.read(file), agent: (arguments["agent"] as? String).flatMap { $0.isEmpty ? nil : $0 }, since: since, limit: limit)
        let console = context.console
        if !console.json { ActionLog.table(lines).forEach(console.line) }
        console.success("agents log", ["actions": lines.map(\.object)])
        return .done
    }

    static func limitOf(_ given: Any?) throws -> Int {
        guard let given else { return ActionLog.shown }
        let number = (given as? Double).flatMap { Int(exactly: $0.rounded(.towardZero)) } ?? (given as? Int) ?? (given as? String).flatMap(Int.init)
        guard let number, number > 0 else { throw Failure.usage("--limit is a number above 0") }
        return number
    }
}
