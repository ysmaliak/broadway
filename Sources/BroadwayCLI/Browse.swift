import Foundation

enum Browse {
    struct Asked {
        var arguments: [String: Any]
        var short = false
        var look = true
        var secret: String?
        var wait: Double?
        var nobody = false
    }

    static let answerFlags = ["--quiet-answer", "--no-look"]
    static let expectKinds = ["--expect": "text", "--expect-gone": "gone", "--expect-url": "url"]

    static func arguments(_ command: Command, _ words: [String], tab: String?, tabFlag: Bool, secrets: Bool = true,
                          environment: [String: String] = ProcessInfo.processInfo.environment,
                          file: (String) -> Data? = { FileManager.default.contents(atPath: $0) },
                          stdin: () -> Data? = SecretInput.piped) throws -> Asked {
        var asked = Asked(arguments: [:])
        var kept: [String] = []
        var literal = false
        var expect: [String: Any]?
        var secret: (flag: String, value: String)?
        var index = 0
        while index < words.count {
            let word = words[index]
            index += 1
            if !literal, word == "--" { literal = true }
            let parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if !literal, command.tool == "type", SecretInput.flags.contains(parts[0]) {
                guard secrets else {
                    throw Failure.usage("\(parts[0]) works on broadway type run as its own command, not in a batch or a script", hint: "Run broadway type TARGET \(parts[0]) on its own")
                }
                guard secret == nil else { throw Failure.usage("Give one of --secret-env, --secret-file or --secret-stdin") }
                if parts[0] == "--secret-stdin" {
                    guard parts.count == 1 else { throw Failure.usage("--secret-stdin takes no value: pipe the secret in") }
                    secret = (parts[0], "")
                    continue
                }
                var value = parts.count == 2 ? parts[1] : nil
                if value == nil, index < words.count {
                    value = words[index]
                    index += 1
                }
                guard let value, !value.isEmpty else { throw Failure.usage("\(parts[0]) needs a value") }
                secret = (parts[0], value)
                continue
            }
            if !literal, parts[0] == "--no-person" || parts[0] == "--wait-person" {
                guard secrets else { throw Failure.usage("\(parts[0]) works on a command of its own, not on one step of a batch or a script") }
                if parts[0] == "--no-person" {
                    asked.nobody = true
                    continue
                }
                var value = parts.count == 2 ? parts[1] : nil
                if value == nil, index < words.count {
                    value = words[index]
                    index += 1
                }
                guard let minutes = value.flatMap(Double.init), minutes >= 0 else { throw Failure.usage("--wait-person is a number of minutes", hint: "Such as --wait-person 5") }
                asked.wait = minutes * 60
                continue
            }
            if !literal, let kind = expectKinds[parts[0]] {
                guard expect == nil else { throw Failure.usage("Give one of --expect, --expect-gone or --expect-url, not two") }
                guard !command.reads else { throw Failure.usage("--expect goes on an action, and \(command.name) only reads") }
                var want = parts.count == 2 ? parts[1] : nil
                if want == nil {
                    guard index < words.count else { throw Failure.usage("\(parts[0]) needs the words to expect") }
                    want = words[index]
                    index += 1
                }
                guard let want, !want.isEmpty else { throw Failure.usage("\(parts[0]) needs the words to expect") }
                expect = ["kind": kind, "want": want]
                continue
            }
            if !literal, word == "--quiet-answer" { asked.short = true } else if !literal, word == "--no-look" { asked.look = false } else { kept.append(word) }
        }
        var many: [String] = []
        if command.tool == "open" {
            let addresses = kept.filter { Address.looksLike($0) || $0.hasPrefix("file:") }
            if addresses.count > 1 {
                guard (command.positional + command.flags).contains(where: { $0.name == "urls" }) else {
                    throw Failure.usage("This Broadway opens one address at a time", hint: "Run broadway open once for each address")
                }
                many = addresses
                kept = kept.filter { !addresses.contains($0) } + [addresses[0]]
            }
        }
        if asked.nobody, asked.wait != nil { throw Failure.usage("--no-person and --wait-person pull opposite ways, so pick one") }
        var arguments = try CommandLineInput.parse(command, kept)
        if let secret {
            if arguments["text"] != nil { throw Failure.usage("Give the text or a secret, not both. Nothing was typed.") }
            asked.secret = try SecretInput.read(secret.flag, secret.value, environment: environment, file: file, stdin: stdin)
        }
        if !many.isEmpty { arguments["urls"] = many }
        if let expect { arguments["expect"] = expect }
        if !command.reads, asked.short || !asked.look { arguments["look"] = false }
        if tabFlag, !command.tabbed { throw Failure.usage("\(command.name) doesn't work on a tab, so leave out --tab") }
        if command.tabbed, let tab { arguments["tab"] = tab }
        if let paths = arguments["paths"] as? [Any] {
            let here = FileManager.default.currentDirectoryPath
            arguments["paths"] = paths.compactMap { $0 as? String }.map { path -> String in
                let expanded = (path as NSString).expandingTildeInPath
                return expanded.hasPrefix("/") ? expanded : (here as NSString).appendingPathComponent(expanded)
            }
        }
        asked.arguments = arguments
        return asked
    }

    static func holding(_ text: String, _ wanted: String) -> String {
        let words = wanted.lowercased().split(whereSeparator: \.isWhitespace)
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in let low = line.lowercased(); return words.allSatisfy { low.contains($0) } }
            .joined(separator: "\n")
    }

    static func run(_ command: Command, _ words: [String], called: String, context: Context) throws -> Exit {
        Link.watch?.reads = command.reads
        let taken = command.tool == "upload" ? try Given.take(words, context: context) : (words: words, folder: nil)
        var handed = false
        defer { if let folder = taken.folder, !handed { try? FileManager.default.removeItem(at: folder) } }
        let asked = try arguments(command, taken.words, tab: context.globals.tab, tabFlag: context.globals.tabFlag)
        var arguments = asked.arguments
        if let folder = taken.folder { arguments["given"] = folder.path }
        if context.globals.quiet, !command.reads { arguments["look"] = false }
        let link = try context.connection()
        if link.forwarded, command.tool == "upload", let paths = arguments["paths"] as? [String], !paths.isEmpty {
            let shipped = try Carry.send(paths, ask: context.carry)
            arguments["paths"] = shipped.paths
            arguments["given"] = shipped.folder
            if let folder = taken.folder { try? FileManager.default.removeItem(at: folder) }
        }
        var request = context.call(command.tool, arguments)
        if let secret = asked.secret { request["secret"] = secret }
        if asked.nobody { request["person"] = "none" } else if let wait = asked.wait { request["wait"] = wait }
        guard link.send(request), let reply = link.object() else {
            throw Failure("not_running", "Broadway went away", hint: command.reads ? nil : "It may or may not have happened, so look before you repeat it", retrySafe: command.reads)
        }
        Clock.mark("reply")
        Clock.heard(reply)
        if let failure = Context.failure(reply, reads: command.reads) {
            if failure.code == "agents_off", command.tool == "open", let url = arguments["url"] as? String {
                context.console.progress(context.console.err.dim("Agents are off, so this opens as your own tab"))
                context.hangUp()
                return try person(url, context: context)
            }
            throw failure
        }
        handed = true
        var data = reply["data"] as? [String: Any] ?? [:]
        if command.findsHere, let wanted = arguments["find"] as? String, let text = data["text"] as? String {
            data["text"] = holding(text, wanted)
        }
        if context.forwarded {
            if command.tool == "pdf", let path = data["path"] as? String { data["path"] = try context.local(path) }
            if var rows = data["tiles"] as? [[String: Any]] {
                let room = try Carry.made()
                for index in rows.indices {
                    if let path = rows[index]["path"] as? String { rows[index]["path"] = try context.local(path, into: room) }
                }
                data["tiles"] = rows
            }
        }
        if command.tool == "screenshot" { return try Shots.answer(command, data, context: context) }
        if command.tool == "pdf", let path = data["path"] as? String {
            if context.globals.output == Shots.stream {
                if context.console.json { throw Failure.usage("--out - writes the PDF's bytes to standard output, so leave out --json") }
                do { context.console.raw(try Data(contentsOf: URL(fileURLWithPath: path))) }
                catch { throw Failure("failed", "Couldn't read the saved PDF") }
                return .done
            }
            if let output = context.globals.output {
                do { try Data(contentsOf: URL(fileURLWithPath: path)).write(to: URL(fileURLWithPath: output), options: .atomic) }
                catch { throw Failure("failed", "Couldn't write the PDF to \(output)") }
                data["path"] = output
            }
            Shots.say(context, &data, example: "broadway pdf --out - > page.pdf")
        }
        if command.tool == "download", let download = data["download"] as? [String: Any], download["path"] != nil, let id = download["id"] as? String {
            Shots.say(context, &data, example: "broadway downloads get \(id) --out - > \(download["name"] as? String ?? "file")", carried: "broadway downloads get \(id) -o \(download["name"] as? String ?? "file")")
        }
        if data["image"] != nil { try Render.picture(&data, context: context) }
        if context.globals.output != nil, data["path"] == nil { try Render.toFile(command, data, context: context) } else {
            Render.show(command, data, context: context, short: asked.short || context.globals.quiet, look: asked.look && !context.globals.quiet)
        }
        context.console.success(command.name, data)
        return .done
    }

    static func person(_ address: String, context: Context) throws -> Exit {
        let link = try context.connection()
        guard link.send(["op": "open", "url": address]), let reply = link.object() else { throw Failure("not_running", "Broadway went away", retrySafe: false) }
        if let text = reply["error"] as? String { throw Failure("refused", text, hint: "broadway opens http and https addresses", exit: .mistake) }
        let opened = reply["opened"] as? String ?? address
        context.console.success("open", ["opened": opened, "agent": false])
        if !context.console.json { context.console.progress(context.console.err.dim("Opened \(opened)")) }
        return .done
    }
}

enum Render {
    static func picture(_ data: inout [String: Any], context: Context) throws {
        guard let base64 = data.removeValue(forKey: "image") as? String, let png = Data(base64Encoded: base64) else {
            throw Failure("failed", "The picture didn't arrive")
        }
        if context.globals.output == Shots.stream { return context.console.raw(png) }
        let name = named(Date(), jpeg: data["format"] as? String == "jpeg")
        let path = try context.globals.output ?? (context.console.outTTY ? name : kept(name, in: Given.root))
        do {
            try png.write(to: URL(fileURLWithPath: path))
        } catch {
            throw Failure("failed", "Couldn't write \(path)", hint: error.localizedDescription)
        }
        data["path"] = path
    }

    static func named(_ date: Date, jpeg: Bool) -> String {
        let format = DateFormatter()
        format.dateFormat = "yyyyMMdd-HHmmss"
        return "broadway-shot-\(format.string(from: date)).\(jpeg ? "jpg" : "png")"
    }

    static func kept(_ name: String, in root: URL) throws -> String {
        let folder = root.appendingPathComponent("broadway-shot-" + UUID().uuidString)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
        catch { throw Failure("failed", "Couldn't make a folder for the picture", hint: error.localizedDescription) }
        return folder.appendingPathComponent(name).path
    }

    static func file(_ data: inout [String: Any], context: Context) throws {
        guard let base64 = data.removeValue(forKey: "file") as? String, let bytes = Data(base64Encoded: base64) else {
            throw Failure("failed", "The file didn't arrive")
        }
        data["bytes"] = bytes.count
        if context.globals.output == Shots.stream {
            data["streamed"] = true
            return context.console.raw(bytes)
        }
        let name = data.removeValue(forKey: "name") as? String ?? "broadway-file"
        let path = try context.globals.output ?? (context.console.outTTY ? name : kept(name, in: Given.root))
        do {
            try bytes.write(to: URL(fileURLWithPath: path))
        } catch {
            throw Failure("failed", "Couldn't write \(path)", hint: error.localizedDescription)
        }
        data["path"] = path
    }

    static func toFile(_ command: Command, _ data: [String: Any], context: Context) throws {
        guard let path = context.globals.output else { return }
        var kept = ""
        if let text = data["text"] as? String { kept = text.hasSuffix("\n") ? text : text + "\n" } else {
            kept = lines(command, data).joined(separator: "\n") + "\n"
        }
        do {
            try Data(kept.utf8).write(to: URL(fileURLWithPath: path))
        } catch {
            throw Failure("failed", "Couldn't write \(path)", hint: error.localizedDescription)
        }
        notices(data, context: context)
    }

    private static func notices(_ data: [String: Any], context: Context) {
        let console = context.console
        guard !console.json else { return }
        if data["website"] as? Bool == true { console.website() }
        if let warning = data["warning"] as? String { console.note(console.err.warn(warning)) }
        if data["cut"] as? Bool == true, data["lines"] == nil { console.note(console.err.warn("The list stopped at 500. There's more on the page.")) }
        if let notice = data["notice"] as? String, !notice.isEmpty { console.note(console.err.dim(notice)) }
    }

    static func show(_ command: Command, _ given: [String: Any], context: Context, short: Bool = false, look: Bool = true) {
        let console = context.console
        guard !console.json else { return }
        var data = given
        if context.globals.quiet { data["errors"] = nil }
        notices(data, context: context)
        if command.tool == "open", let opened = data["opened"] as? [[String: Any]], !opened.isEmpty {
            for row in openedLines(opened) { console.line(console.outTTY ? Plain.safe(row) : row) }
            if let line = Answer.placed(data["space"]) { console.note(line) }
            return
        }
        if Answer.shaped(data) {
            let split = answer(data, tty: console.outTTY, short: short, look: look)
            for row in split.out { console.line(console.outTTY ? Plain.safe(row) : row) }
            for row in split.err { console.note(console.errTTY ? Plain.safe(row) : row) }
            return
        }
        if let text = data["text"] as? String {
            let safe = console.outTTY ? Plain.safe(text) : text
            let whole = safe.hasSuffix("\n") ? safe : safe + "\n"
            console.put(console.outTTY ? whole : capped(whole, command, context: context))
            return
        }
        if let path = data["path"] as? String {
            console.line(path)
            return
        }
        if let rows = data["sessions"] as? [[String: Any]] {
            table(rows, columns: ["id", "state", "title", "updated"], context: context)
            return
        }
        if let elements = data["elements"] as? [[String: Any]] {
            snapshot(command, data, elements, context: context)
            return
        }
        if command.tool == "open", let id = data["id"] as? String {
            console.line(console.outTTY ? "\(id)  \(Plain.cell(data["url"] as? String ?? ""))" : id)
            return
        }
        if let list = rows(in: data) {
            var columns = command.columns
            if columns.first == "id", !columns.contains("name"), list.contains(where: { $0["agent"] != nil && $0["name"] is String }) { columns.insert("name", at: 1) }
            table(list, columns: columns, context: context, tool: command.tool)
            return
        }
        for row in lines(command, data) { console.line(console.outTTY ? Plain.safe(row) : row) }
    }

    static func openedLines(_ opened: [[String: Any]]) -> [String] {
        opened.map { row in
            var line = "\(row["id"] as? String ?? "")  \(Answer.cell(row["title"] as? String ?? ""))  \(Answer.short(row["url"] as? String ?? ""))"
            if row["loading"] as? Bool == true { line += "  still loading" }
            return line
        }
    }

    static func answer(_ data: [String: Any], tty: Bool, short: Bool, look: Bool) -> (out: [String], err: [String]) {
        let lines = Answer.lines(data, look: look)
        let shown = short ? Array(lines.prefix(1)) : lines
        guard Answer.opens(data), !tty else { return (shown, []) }
        return ([data["tab"] as? String ?? data["id"] as? String ?? ""], shown)
    }

    static func rows(in data: [String: Any]) -> [[String: Any]]? {
        if let visits = data["visits"] as? [[String: Any]] {
            let seen = Set(visits.compactMap { $0["url"] as? String })
            let pages = (data["pagesThatSayIt"] as? [[String: Any]] ?? [])
                .filter { !seen.contains($0["url"] as? String ?? "") }
                .map { $0.merging(["last": $0["visited"] ?? ""]) { old, _ in old } }
            return visits + pages
        }
        return data.keys.sorted().compactMap { data[$0] as? [[String: Any]] }.first
    }

    static func lines(_ command: Command, _ data: [String: Any]) -> [String] {
        if Answer.shaped(data) { return Answer.lines(data) }
        if let elements = data["elements"] as? [[String: Any]] { return elementLines(elements, regions: data["regions"] as? [[String: Any]] ?? []) }
        if let list = rows(in: data) {
            let columns = command.columns.isEmpty ? allColumns(list) : command.columns
            return list.map { row in columns.map { cell(row[$0]) }.joined(separator: "\t") }
        }
        if let message = data["message"] as? String { return [message] }
        let found = data.keys.sorted().filter { !["ok", "tab", "website", "warning", "cut", "bytes"].contains($0) }
            .map { "\($0): \(cell(data[$0]))" }
        guard found.isEmpty else { return found }
        return [done(command)]
    }

    static func done(_ command: Command) -> String {
        switch command.tool {
        case "choose": return "Chose the option"
        case "click": return "Clicked"
        case "hover": return "Hovered"
        case "press": return "Pressed"
        case "close": return "Closed"
        default: return "Done"
        }
    }

    static func cell(_ value: Any?) -> String {
        switch value {
        case let text as String: return Plain.cell(text)
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): return number.boolValue ? "yes" : "no"
        case let number as NSNumber: return number.stringValue
        case let flag as Bool: return flag ? "yes" : "no"
        case let object as [String: Any]: return object.keys.sorted().map { "\($0)=\(cell(object[$0]))" }.joined(separator: " ")
        case let list as [String]: return list.map(Plain.cell).joined(separator: ",")
        case nil: return ""
        default: return ""
        }
    }

    private static func allColumns(_ rows: [[String: Any]]) -> [String] {
        Array(Set(rows.flatMap(\.keys))).sorted().filter { key in rows.contains { $0[key] is String || $0[key] is NSNumber } }
    }

    static func region(_ region: [String: Any]) -> String {
        let name = region["name"] as? String ?? ""
        return "## \(region["role"] as? String ?? "region")" + (name.isEmpty ? "" : " \"\(Plain.cell(name))\"")
    }

    static func elementLines(_ elements: [[String: Any]], regions: [[String: Any]]) -> [String] {
        let named = Dictionary(regions.compactMap { region in (region["ref"] as? String).map { ($0, region) } }) { first, _ in first }
        var found: [String] = []
        var inside: String?
        for element in elements {
            let at = element["region"] as? String
            if at != inside, let at, let held = named[at] { found.append(region(held)) }
            inside = at
            found.append(elementLine(element))
        }
        return found
    }

    static func elementLine(_ element: [String: Any]) -> String {
        let ref = element["ref"] as? String ?? ""
        var line = (ref.isEmpty ? "" : "@\(ref) ") + "\(element["role"] as? String ?? "") \"\(Plain.cell(element["name"] as? String ?? ""))\""
        if element["hidden"] as? Bool == true { line += " value hidden" }
        if let value = element["value"] as? String { line += " value=\"\(Plain.cell(value))\"" }
        if element["hidden"] as? Bool != true, let options = element["options"] as? [[String: Any]],
           let data = try? JSONSerialization.data(withJSONObject: Array(options.prefix(100)), options: [.sortedKeys, .withoutEscapingSlashes]),
           let text = String(data: data, encoding: .utf8) { line += " options=" + text }
        let role = element["role"] as? String ?? ""
        if element["checked"] as? String == "mixed" {
            line += " mixed"
        } else if let checked = element["checked"] as? Bool {
            if role == "switch" { line += checked ? " on" : " off" } else if checked { line += " checked" } else if ["checkbox", "radio", "menuitemcheckbox", "menuitemradio"].contains(role) { line += " unchecked" }
        }
        for mark in ["pressed", "selected"] where element[mark] as? Bool == true { line += " \(mark)" }
        if let expanded = element["expanded"] as? Bool { line += expanded ? " expanded" : " collapsed" }
        if let upload = element["upload"] as? [String: Any] {
            line += upload["multiple"] as? Bool == true ? " takes files" : " takes a file"
            if let accept = upload["accept"] as? String, !accept.isEmpty { line += " accept=\"\(Plain.cell(accept))\"" }
            if let count = upload["files"] as? Int, count > 0 { line += " has \(count)" }
        }
        for mark in ["disabled", "required", "readonly", "focused"] where element[mark] as? Bool == true { line += " \(mark)" }
        if let path = element["path"] as? String { line += " -> \(Plain.cell(path))" }
        if let near = element["near"] as? String, !near.isEmpty {
            let flat = Plain.cell(near)
            line += flat.contains("\"") ? "   in \(flat)" : "   near \"\(flat)\""
        }
        if let inside = element["in"] as? [String: Any], let role = inside["role"] as? String {
            let name = Plain.cell(inside["name"] as? String ?? "")
            line += name.isEmpty ? "   in \(role)" : "   in \(role) \"\(name)\""
        }
        return line
    }

    static func snapshotLines(_ command: Command, _ data: [String: Any]) -> [String] {
        let elements = data["elements"] as? [[String: Any]] ?? []
        if var given = data["lines"] as? [String], data["count"] == nil || data["text"] is [[String: Any]] {
            let extra = needs(data)
            given.insert(contentsOf: extra, at: given.isEmpty ? 0 : 1)
            return given
        }
        var found: [String] = []
        let title = data["title"] as? String ?? ""
        let url = data["url"] as? String ?? ""
        if !title.isEmpty || !url.isEmpty, data["count"] == nil { found.append([Plain.cell(title), Answer.short(url)].filter { !$0.isEmpty }.joined(separator: "  ")) }
        found += needs(data)
        if data["scope"] as? String == "dialog" { found.append("A dialog is open, so only it is shown (the whole page: --all)") }
        if let hidden = data["hidden"] as? Int, hidden > 0 {
            found.append(hidden == 1 ? "(1 piece of text a person can't see left out)" : "(\(hidden) pieces of text a person can't see left out)")
        }
        found += elementLines(elements, regions: data["regions"] as? [[String: Any]] ?? [])
        if let count = data["count"] as? Int, count > elements.count {
            found.append("… \(count - elements.count) more: --limit, --in @ref")
        } else if let total = data["total"] as? Int, let shown = data["shown"] as? Int, total > shown {
            found.append("… \(total - shown) more: --all, --in @ref, --role, --find, --view")
        }
        return found
    }

    static func needs(_ data: [String: Any]) -> [String] {
        var found: [String] = []
        switch data["needs"] as? String {
        case "password": found.append("needs: a password, so run broadway fill login (Broadway fills it after the person's yes, you never see it)")
        case "captcha": found.append("needs: a captcha, so run broadway handoff \"Solve the captcha\" and wait, never solving it yourself")
        case "code": found.append("needs: a one-time code, so run broadway fill code (Broadway fills a code mailed to Gmail, you never see it). For one sent by text or an app, run broadway handoff \"Type the code you were sent\".")
        default: break
        }
        if let ways = data["ways"] as? [String], !ways.isEmpty { found.append("signs in with: " + ways.map(Plain.cell).joined(separator: ", ")) }
        let url = data["url"] as? String ?? ""
        let host = URL(string: url)?.host ?? Answer.short(url)
        for place in data["elsewhere"] as? [[String: Any]] ?? [] {
            guard let space = place["space"] as? String else { continue }
            found.append("signed in elsewhere: space \"\(Plain.cell(space))\" has a sign-in for \(host). broadway open \(url.isEmpty ? "URL" : url) --space \(Plain.quote(space))")
        }
        return found
    }

    private static func snapshot(_ command: Command, _ data: [String: Any], _ elements: [[String: Any]], context: Context) {
        let console = context.console
        var lines = snapshotLines(command, data)
        let titled = !(data["title"] as? String ?? "").isEmpty || !(data["url"] as? String ?? "").isEmpty
        if !console.outTTY, data["shown"] == nil, data["count"] == nil, titled, !lines.isEmpty { lines.removeFirst() }
        guard console.outTTY else {
            console.put(capped(lines.map { $0 + "\n" }.joined(), command, context: context))
            return
        }
        for line in lines {
            guard line.hasPrefix("@"), let space = line.firstIndex(of: " ") else {
                console.line(line.hasPrefix("## ") ? console.out.bold(line) : line)
                continue
            }
            let ref = String(line[..<space])
            let rest = line[line.index(after: space)...]
            let role = rest.prefix { $0 != " " }
            console.line(Plain.pad(ref, 7) + console.out.dim(Plain.pad(String(role), 12)) + rest.dropFirst(role.count).drop { $0 == " " })
        }
    }

    static func fitted(_ wanted: [Int], width: Int) -> [Int] {
        let gaps = 2 * wanted.count + 2
        guard wanted.reduce(0, +) + gaps > width, let last = wanted.indices.last else { return wanted }
        var widths = wanted
        guard last > 0 else {
            widths[0] = max(20, width - gaps)
            return widths
        }
        let room = max(36, width - gaps - wanted.dropLast(2).reduce(0, +))
        let half = room / 2
        if wanted[last] <= half {
            widths[last - 1] = room - wanted[last]
        } else if wanted[last - 1] <= half {
            widths[last] = room - wanted[last - 1]
        } else {
            widths[last - 1] = room - half
            widths[last] = half
        }
        return widths
    }

    static let cappedTools: Set<String> = ["text", "snapshot", "network"]
    static let most = 30_000

    static func cut(_ text: String, at most: Int = most) -> (shown: String, rest: Bool) {
        guard text.utf8.count > most else { return (text, false) }
        var shown = String(decoding: Array(text.utf8.prefix(most)), as: UTF8.self)
        if let newline = shown.lastIndex(of: "\n") { shown = String(shown[...newline]) }
        return (shown, true)
    }

    static func capped(_ text: String, _ command: Command?, context: Context) -> String {
        if let command, !cappedTools.contains(command.tool) { return text }
        let split = cut(text)
        guard split.rest else { return text }
        let format = DateFormatter()
        format.dateFormat = "yyyyMMdd-HHmmss"
        guard let path = try? long(text, named: "\(command?.name ?? "answer")-\(format.string(from: Date()))-\(getpid()).txt", in: Given.root) else { return text }
        let kilobytes = (text.utf8.count - split.shown.utf8.count + 1023) / 1024
        return split.shown + "… \(kilobytes) KB more, the whole answer is in \(path)\n"
    }

    static func long(_ text: String, named name: String, in root: URL) throws -> String {
        let folder = root.appendingPathComponent("broadway-long-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let path = folder.appendingPathComponent(name).path
        try Data(text.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
        return path
    }

    static func table(_ rows: [[String: Any]], columns given: [String], context: Context, tool: String? = nil) {
        let console = context.console
        let columns = given.isEmpty ? allColumns(rows) : given
        guard console.outTTY else {
            let text = rows.map { row in columns.map { cell(row[$0]) }.joined(separator: "\t") + "\n" }.joined()
            console.put(context.globals.output == nil && cappedTools.contains(tool ?? "") ? capped(text, nil, context: context) : text)
            return
        }
        guard !rows.isEmpty else { return console.line(console.out.dim("Nothing here")) }
        let widths = fitted(columns.map { column in rows.map { cell($0[column]).count }.max() ?? 0 }, width: console.width)
        for row in rows {
            var mark = " "
            if row["front"] as? Bool == true { mark = "●" } else if row["agent"] as? Bool == true { mark = "✦" }
            var cells = zip(columns, widths).map { Plain.pad(Plain.fit(cell(row[$0]), $1), $1) }
            if !cells.isEmpty { cells[0] = console.out.bold(cells[0]) }
            if cells.count > 1 { cells[cells.count - 1] = console.out.dim(cells[cells.count - 1]) }
            let loading = row["loading"] as? Bool == true ? console.out.dim(" …") : ""
            let start = rows.contains { $0["front"] != nil } ? mark + " " : ""
            console.line(start + cells.joined(separator: "  ").trimmingCharacters(in: .whitespaces) + loading)
        }
    }
}
