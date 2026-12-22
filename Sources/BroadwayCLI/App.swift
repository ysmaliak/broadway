import Darwin
import Foundation

extension Builtins {
    static let appCommands: [Builtin] = [
        Builtin(name: "status", usage: "broadway status", summary: "Whether Broadway is running, and what it is doing", group: "Broadway",
                examples: ["broadway status", "broadway status --json"]) { context, _ in
            guard let link = context.place.connect() else {
                throw context.place.whyNot() ?? Failure("not_running", "Broadway isn't running", hint: "Any browser command starts it hidden")
            }
            guard link.send(["op": "status"]), let found = link.object() else { throw Failure("not_running", "Broadway went away") }
            if let failure = Context.failure(found) { throw failure }
            var rows = ["Broadway \(found["version"] as? String ?? "") is running\(found["hidden"] as? Bool == true ? " hidden" : "")"]
            rows.append("Agents: \(found["agents"] as? Bool == true ? "on" : "off")")
            if let listening = ListenState(folder: AgentTokens(place: context.place).folder).read(), let url = listening["url"] as? String {
                rows.append("Listening for agents on \(url)")
            }
            if !context.console.json { rows.forEach(context.console.line) }
            context.console.success("status", found)
            return .done
        },
        Builtin(name: "quit", usage: "broadway quit [--force]", summary: "Quit Broadway", group: "Broadway",
                details: """
                A page with changes not saved asks the person first, as when they quit Broadway themselves. A hidden Broadway quits at once.
                --force  quit without that question
                """,
                examples: ["broadway quit", "broadway quit --force"],
                options: [("--force", "quit without asking about a page with changes not saved")]) { context, words in
            let unknown = words.filter { $0 != "--force" }
            if let first = unknown.first { throw Failure.usage("quit doesn't take \(first)") }
            guard context.place.connect() != nil else {
                context.console.success("quit", ["quit": false, "running": false])
                return .done
            }
            let data = try context.ask(["op": "quit", "force": words.contains("--force")])
            if !context.console.json, let message = data["message"] as? String { context.console.line(message) }
            context.console.success("quit", data)
            return .done
        },
        Builtin(name: "serve", usage: "broadway serve [--no-person] [--allow-sleep] | broadway serve --stop", summary: "Keep a hidden Broadway open for agents", group: "Broadway",
                details: """
                Stays in the foreground, so it suits a LaunchAgent. While it runs, Broadway doesn't quit after half an hour idle, and this Mac doesn't go to sleep on its own.
                --no-person    nobody is there: what needs a person fails at once
                --allow-sleep  let this Mac sleep as usual
                --stop         quit a served Broadway, and leave one that nobody serves open
                """,
                examples: ["broadway serve", "broadway serve --no-person", "broadway serve --stop"],
                options: [("--no-person", "nobody is there: what needs a person fails at once"), ("--allow-sleep", "let this Mac sleep as usual"), ("--stop", "quit a served Broadway")]) { context, words in
            if let first = words.first(where: { $0 != "--stop" && $0 != "--no-person" && $0 != KeepAwake.flag }) { throw Failure.usage("serve doesn't take \(first)") }
            if words.contains("--stop") {
                guard let asked = context.place.connect() else {
                    context.console.success("serve", ["quit": false, "running": false])
                    return .done
                }
                guard asked.send(["op": "status"]), let found = asked.object() else { throw Failure("not_running", "Broadway went away") }
                Darwin.close(asked.fd)
                if let failure = Context.failure(found) { throw failure }
                guard found["serving"] as? Bool == true else {
                    if !context.console.json { context.console.line("Broadway isn't being served") }
                    context.console.success("serve", ["quit": false, "running": true, "serving": false])
                    return .done
                }
                let data = try context.ask(["op": "quit", "force": true])
                context.console.success("serve", data)
                return .done
            }
            context.place.starting = true
            let link = try context.connection()
            guard link.send(["op": "serve", "person": words.contains("--no-person") ? "none" : "any"]), let reply = link.object() else {
                throw Failure("not_running", "Broadway went away")
            }
            if let failure = Context.failure(reply) { throw failure }
            let awake = KeepAwake()
            if !words.contains(KeepAwake.flag) { awake.hold() }
            context.console.progress(context.console.err.dim("Serving. Stop with Control-C or broadway serve --stop."))
            while link.line() != nil {}
            awake.release()
            return .done
        },
        Builtin(name: "mcp", usage: "broadway mcp [--listen [HOST:PORT]] [--any-address] [--allow-sleep]", summary: "The browser as an MCP server on stdio, or over HTTP for other machines", group: "Broadway",
                details: """
                For MCP clients that can't run a command line. --listen serves MCP over HTTP at http://ADDRESS:2929/mcp for bots on other machines, each with a token from broadway agents token create. broadway agents listen on runs it from login.
                --listen HOST:PORT  this Mac's Tailscale address and port 2929 unless given. Only a Tailscale or loopback address.
                --any-address       allow any other address
                --allow-sleep       let this Mac sleep as usual while it listens
                """,
                examples: ["broadway mcp", "broadway mcp --listen", "broadway mcp --listen 127.0.0.1:2929"],
                options: [("--listen", "serve MCP over HTTP at HOST:PORT"), ("--any-address", "allow any other address"), ("--allow-sleep", "let this Mac sleep as usual while it listens")]) { context, words in
            if words.contains(where: { $0 == "--listen" || $0.hasPrefix("--listen=") }) { return try Listener.run(words, context: context) }
            return try MCPRelay.run(words, context: context)
        },
    ]
}
