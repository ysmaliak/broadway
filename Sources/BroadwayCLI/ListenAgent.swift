import Darwin
import Foundation

enum ListenAgent {
    static let label = "com.ysmaliak.broadway.listen"

    static func label(world: String?) -> String {
        world.map { "\(label).\($0)" } ?? label
    }

    static func helper(_ binary: String) -> String {
        Place.bundle(of: binary).map { $0 + "/Contents/Helpers/broadway" } ?? binary
    }

    static func plistPath(home: String, world: String?) -> String {
        "\(home)/Library/LaunchAgents/\(label(world: world)).plist"
    }

    static func logPath(home: String, world: String?) -> String {
        "\(home)/Library/Logs/Broadway/" + (world.map { "listen-\($0).log" } ?? "listen.log")
    }

    static func program(binary: String, options: Listener.Options, world: String?, socket: String?) -> [String] {
        var found = [helper(binary), "mcp"] + options.words
        if let world { found += ["--world", world] }
        if let socket { found += ["--socket", socket] }
        return found
    }

    static func plist(label: String, program: [String], log: String) -> [String: Any] {
        ["Label": label, "ProgramArguments": program, "RunAtLoad": true, "KeepAlive": true,
         "StandardOutPath": log, "StandardErrorPath": log, "ThrottleInterval": 10]
    }

    typealias Launch = (_ arguments: [String]) -> Int32

    static func launchctl(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    static func domain() -> String { "gui/\(getuid())" }

    struct Where {
        var home: String
        var world: String?
        var socket: String?
        var binary: String
        var folder: String

        init(context: Context) {
            home = context.home
            world = context.place.world
            socket = context.place.named ? context.place.socket : context.globals.socket
            binary = context.binary
            folder = AgentTokens(place: context.place).folder
        }

        init(home: String, world: String?, socket: String?, binary: String, folder: String) {
            self.home = home
            self.world = world
            self.socket = socket
            self.binary = binary
            self.folder = folder
        }

        var label: String { ListenAgent.label(world: world) }
        var plist: String { ListenAgent.plistPath(home: home, world: world) }
        var log: String { ListenAgent.logPath(home: home, world: world) }
        var state: ListenState { ListenState(folder: folder) }
    }

    static func on(_ options: Listener.Options, at place: Where, launch: Launch = launchctl) throws -> [String: Any] {
        let files = FileManager.default
        try? files.createDirectory(atPath: (place.plist as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? files.createDirectory(atPath: (place.log as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let object = plist(label: place.label, program: program(binary: place.binary, options: options, world: place.world, socket: place.socket), log: place.log)
        guard let data = try? PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0),
              (try? data.write(to: URL(fileURLWithPath: place.plist), options: .atomic)) != nil else {
            throw Failure("failed", "Couldn't write \(place.plist)")
        }
        _ = launch(["bootout", "\(domain())/\(place.label)"])
        place.state.clear()
        guard launch(["bootstrap", domain(), place.plist]) == 0 else {
            throw Failure("failed", "launchd wouldn't start the listener", hint: "Look in \(place.log), or try broadway agents listen on again")
        }
        return ["on": true, "label": place.label, "plist": place.plist, "log": place.log]
    }

    static func off(at place: Where, launch: Launch = launchctl) -> [String: Any] {
        let was = FileManager.default.fileExists(atPath: place.plist)
        _ = launch(["bootout", "\(domain())/\(place.label)"])
        unlink(place.plist)
        place.state.clear()
        return ["on": false, "was": was]
    }

    static func status(at place: Where, alive: (Int32) -> Bool = ListenState.alive) -> [String: Any] {
        var found: [String: Any] = ["on": FileManager.default.fileExists(atPath: place.plist), "label": place.label, "log": place.log]
        if let state = place.state.read(alive: alive) {
            found["state"] = state["state"] ?? "listening"
            if let url = state["url"] { found["url"] = url }
            if let awake = state["awake"] { found["awake"] = awake }
            found["pid"] = state["pid"]
        } else {
            found["state"] = "stopped"
        }
        found["tokens"] = AgentTokens(folder: place.folder).load().map(\.name)
        return found
    }

    static func lines(_ status: [String: Any]) -> [String] {
        let on = status["on"] as? Bool == true
        let state = status["state"] as? String ?? "stopped"
        var rows: [String] = []
        if let url = status["url"] as? String, state == "listening" {
            rows.append("Listening for agents on \(url)" + (on ? ", from login" : ""))
            if status["awake"] as? Bool == true { rows.append("Keeping this Mac awake while it listens") }
            rows.append("Connect: claude mcp add --transport http broadway \(url) --header \"Authorization: Bearer $TOKEN\"")
        } else if state == "waiting" {
            rows.append("On, and waiting for a Tailscale address on this Mac")
        } else if on {
            rows.append("On, but not listening yet. Its log is \(status["log"] as? String ?? "in ~/Library/Logs/Broadway").")
        } else {
            rows.append("Off. broadway agents listen on starts it, and it runs from login.")
        }
        let tokens = status["tokens"] as? [String] ?? []
        rows.append(tokens.isEmpty ? "No bot has a token. broadway agents token create NAME makes one." : "Bots with a token: \(tokens.joined(separator: ", "))")
        return rows
    }
}

enum AgentLocal {
    static let verbs: Set<String> = ["token", "listen"]

    static func run(_ verb: String, _ words: [String], context: Context) throws -> Exit? {
        switch verb {
        case "token": return try token(words, context: context)
        case "listen": return try listen(words, context: context)
        default: return nil
        }
    }

    static func token(_ words: [String], context: Context) throws -> Exit {
        let tokens = AgentTokens(place: context.place)
        let console = context.console
        guard let action = words.first else { throw Failure.usage("agents token needs create, list or revoke", hint: "broadway agents token create Courier") }
        let name = words.dropFirst().joined(separator: " ")
        switch action {
        case "create":
            guard !name.isEmpty else { throw Failure.usage("agents token create needs the bot's name", hint: "broadway agents token create Courier") }
            let token = try tokens.create(name)
            let shown = try AgentTokens.check(name)
            if let out = context.globals.output, out != "-" {
                let path = (out as NSString).expandingTildeInPath
                do {
                    try write(token, to: path)
                } catch {
                    _ = try? tokens.revoke(shown)
                    throw error
                }
                console.success("agents token", ["name": shown, "file": path])
                if !console.json { console.line("Wrote \(shown)'s token to \(path)") }
                return .done
            }
            console.success("agents token", ["name": shown, "token": token])
            if !console.json {
                console.line(token)
                console.progress(console.err.dim("\(shown)'s token. It shows only this once. The bot sends it as Authorization: Bearer TOKEN."))
            }
            return .done
        case "list":
            guard name.isEmpty else { throw Failure.usage("agents token list takes no name") }
            let rows = tokens.rows()
            console.success("agents token", ["tokens": rows])
            if !console.json {
                if rows.isEmpty { console.line("No bot has a token. broadway agents token create NAME makes one.") }
                for row in rows {
                    let made = (row["created"] as? String).flatMap(AgentTokens.date).map(day) ?? ""
                    let used = (row["used"] as? String).flatMap(AgentTokens.date).map { "last used \(day($0))" } ?? "never used"
                    console.line("\(row["name"] as? String ?? "")  made \(made), \(used)")
                }
            }
            return .done
        case "revoke":
            guard !name.isEmpty else { throw Failure.usage("agents token revoke needs the bot's name") }
            let gone = try tokens.revoke(name)
            console.success("agents token", ["revoked": gone.name])
            if !console.json { console.line("Revoked \(gone.name)'s token. It stops working at its next request.") }
            return .done
        default:
            throw Failure.usage("agents token takes create, list or revoke", hint: "broadway help agents")
        }
    }

    static func day(_ date: Date) -> String {
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd HH:mm"
        return format.string(from: date)
    }

    static func write(_ token: String, to path: String) throws {
        let folder = (path as NSString).deletingLastPathComponent
        if !folder.isEmpty, !FileManager.default.fileExists(atPath: folder) {
            do {
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } catch {
                throw Failure("failed", "Couldn't make \(folder)")
            }
        }
        try AgentTokens.writeSecret(Data((token + "\n").utf8), to: path)
    }

    static func listen(_ words: [String], context: Context, launch: ListenAgent.Launch = ListenAgent.launchctl, patience: TimeInterval = 5) throws -> Exit {
        let action = words.first.flatMap { $0.hasPrefix("-") ? nil : $0 } ?? "status"
        let rest = words.first == action ? Array(words.dropFirst()) : words
        let place = ListenAgent.Where(context: context)
        let console = context.console
        switch action {
        case "on":
            let options = try Listener.Options.parse(rest, for: "agents listen on")
            var data = try ListenAgent.on(options, at: place, launch: launch)
            let until = Date().addingTimeInterval(patience)
            var status = ListenAgent.status(at: place)
            while Date() < until, status["state"] as? String == "stopped" {
                usleep(100_000)
                status = ListenAgent.status(at: place)
            }
            data.merge(status) { _, new in new }
            console.success("agents listen", data)
            if !console.json { ListenAgent.lines(status).forEach(console.line) }
        case "off":
            guard rest.isEmpty else { throw Failure.usage("agents listen off takes nothing more") }
            let data = ListenAgent.off(at: place, launch: launch)
            console.success("agents listen", data)
            if !console.json { console.line(data["was"] as? Bool == true ? "Off. Nothing listens for agents now." : "It was already off") }
        case "status":
            guard rest.isEmpty else { throw Failure.usage("agents listen status takes nothing more") }
            let status = ListenAgent.status(at: place)
            console.success("agents listen", status)
            if !console.json { ListenAgent.lines(status).forEach(console.line) }
        default:
            throw Failure.usage("agents listen takes on, off or status", hint: "broadway help agents")
        }
        return .done
    }
}
