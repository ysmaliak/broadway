import Foundation

enum Completions {
    static let fish = """
    # broadway completions, written by broadway setup
    function __broadway_complete
        set -l current (commandline -ct)
        set -l found (broadway __complete +files (commandline -opc)[2..-1] -- $current 2>/dev/null)
        if test "$found[1]" = +files
            __fish_complete_path $current
            return
        end
        for line in $found
            echo $line
        end
    end
    complete -c broadway -f -a '(__broadway_complete)'

    """

    static let zsh = """
    # broadway completions, written by broadway setup
    _broadway() {
      local line
      local -a items
      for line in ${(f)"$(broadway __complete +files ${words[2,CURRENT-1]} -- ${words[CURRENT]} 2>/dev/null)"}; do
        if [[ $line == "+files" ]]; then
          _files
          return
        fi
        items+=("${${line%%$'\\t'*}//:/\\\\:}:${line#*$'\\t'}")
      done
      _describe 'broadway' items
    }
    compdef _broadway broadway

    """

    static let bash = """
    # broadway completions, written by broadway setup
    _broadway() {
      local IFS=$'\\n'
      local current="${COMP_WORDS[COMP_CWORD]}"
      COMPREPLY=($(compgen -W "$(broadway __complete "${COMP_WORDS[@]:1:COMP_CWORD-1}" -- "$current" 2>/dev/null | cut -f1)" -- "$current"))
    }
    complete -o default -F _broadway broadway

    """

    static func candidates(_ typed: [String], current: String, catalog: Catalog) -> [(String, String)] {
        var found: [(String, String)] = []
        if let first = typed.first, let noun = Nouns.noun(first) ?? Nouns.aliases[first].flatMap({ Nouns.noun($0.noun) }) {
            found = nounWords(noun, typed: typed)
        } else if let first = typed.first {
            if first == "help" {
                found = typed.count == 2 ? (Nouns.noun(typed[1]).map { noun in noun.shown.map { ($0.name, $0.summary) } } ?? []) : commands(catalog)
            }
            if let command = catalog.find(first), Builtins.find(first) == nil {
                found = command.listed.map { ("--\($0.name)", $0.description) }
                if CommandLineInput.takesTarget(command) {
                    let named = Set(command.listed.map(\.name))
                    found += Help.targetOptions.filter { option in !named.contains(Help.flagName(option.0)) }.map { option in ("--" + Help.flagName(option.0), option.1) }
                    if !command.reads { found += Help.expectOptions.map { option in ("--" + Help.flagName(option.0), option.1) } }
                }
                if command.tabbed { found.append(("--tab", "the tab to work in")) }
            }
            if first == "batch" { found = [("--from", "run step N and on"), ("--keep-going", "go on after a failure"), ("--tab", "the tab to start in")] }
            if first == "run" { found = [("--timeout", "seconds the script may run"), ("--output-limit", "printed characters"), ("--tab", "the tab to start in")] }
            if first == "guide" { found = Help.guideTopics.map { ($0.name, $0.summary) } + [("mcp", "how MCP clients connect")] }
            if first == "completions" { found = [("fish", ""), ("zsh", ""), ("bash", "")] }
            if first == "watch" { found = [("--only", "any of \(Watch.kinds.joined(separator: ","))"), ("--count", "stop after this many"), ("--seconds", "stop after this long")] }
            if ["setup", "remove"].contains(first) { found = Setup.parts.map { ($0, "") } }
            if let builtin = Builtins.find(first) { found += builtin.options }
        } else {
            found = commands(catalog)
        }
        found += [("--json", "one JSON envelope"), ("--help", "how to use this")]
        return found.filter { $0.0.hasPrefix(current) }
    }

    private static func commands(_ catalog: Catalog) -> [(String, String)] {
        Nouns.all.map { ($0.name, $0.summary) }
            + catalog.commands.filter { Nouns.noun($0.name) == nil && Builtins.find($0.name) == nil }.map { ($0.name, $0.summary) }
            + Builtins.all.filter { !$0.hidden }.map { ($0.name, $0.summary) }
    }

    private static func verb(_ noun: Noun, _ typed: [String]) -> Verb? {
        if let alias = Nouns.aliases[typed[0]] { return noun.verb(alias.verb) }
        if typed.count > 1, let named = noun.verb(typed[1]) { return named }
        return nil
    }

    private static func nounWords(_ noun: Noun, typed: [String]) -> [(String, String)] {
        guard let verb = verb(noun, typed) else {
            guard typed.count == 1 else { return [] }
            return noun.shown.map { ($0.name, $0.summary) }
        }
        let command = verb.command
        let named = Set(command.positional.map(\.name))
        var found = command.listed.filter { !named.contains($0.name) }.map { ("--\($0.name)", $0.description) }
        if command.tabbed { found.append(("--tab", "the tab to work in")) }
        if let offered = actions[verb.fullName], typed.dropFirst(2).allSatisfy({ $0.hasPrefix("-") }) { found = offered + found }
        return found
    }

    static let actions: [String: [(String, String)]] = [
        "agents token": [("create", "make a bot's token"), ("list", "the bots that have a token"), ("revoke", "stop a bot's token")],
        "agents listen": [("on", "listen from login"), ("off", "stop listening from login"), ("status", "where it listens and how a client connects")],
    ]

    static let valued: Set<String> = ["--tab", "-o", "--output", "--out", "--timeout", "--world", "--socket"]
    static let fileFlags: Set<String> = ["-o", "--output", "--out", "--secret-file", "--socket"]
    static let filesMark = "+files"

    static func separator(_ words: [String]) -> Int? {
        if words.count >= 2, words[words.count - 2] == "--" { return words.count - 2 }
        return words.last == "--" ? words.count - 1 : nil
    }

    static func split(_ arguments: [String], environment: [String: String]) -> (Globals, [String]) {
        let cut = separator(arguments) ?? arguments.count
        var head = Array(arguments[..<cut])
        let open = head.last.flatMap { valued.contains($0) ? $0 : nil }
        if open != nil { head.removeLast() }
        var read = (try? Globals.extract(head, environment: environment)) ?? (Globals(), head)
        read.0.help = false
        read.0.version = false
        return (read.0, read.1 + (open.map { [$0] } ?? []) + Array(arguments[cut...]))
    }

    static func wantsFile(_ typed: [String], current: String) -> Bool {
        if let last = typed.last, fileFlags.contains(last) { return true }
        guard let first = typed.first, !current.hasPrefix("-"), typed.last?.hasPrefix("-") != true else { return false }
        switch first {
        case "run": return true
        case "upload": return typed.count > 1
        case "skills": return typed.count == 2 && typed[1] == "new"
        default: return false
        }
    }

    static let dynamic: [String: String] = ["space": "space", "tab": "tab", "setting": "setting", "shortcut": "shortcut", "folder": "folder"]

    static func wants(_ typed: [String]) -> String? {
        guard let first = typed.first else { return nil }
        if typed.last == "--tab" { return "tab" }
        if first == "tab", typed.count == 1 { return "tab" }
        guard let noun = Nouns.noun(first) ?? Nouns.aliases[first].flatMap({ Nouns.noun($0.noun) }), let verb = verb(noun, typed) else { return nil }
        let command = verb.command
        if let last = typed.last, last.hasPrefix("--") {
            let flag = String(last.dropFirst(2))
            return command.flags.contains { $0.name == flag && $0.type != "boolean" } ? dynamic[flag] : nil
        }
        let given = typed.dropFirst(Nouns.aliases[first] == nil ? 2 : 1).filter { !$0.hasPrefix("-") }.count
        let index = min(given, max(command.positional.count - 1, 0))
        guard index < command.positional.count, given < command.positional.count || command.positional[index].many else { return nil }
        return dynamic[command.positional[index].name]
    }

    private static func values(_ kind: String, context: Context) -> [(String, String)] {
        guard let link = context.place.connect() else { return [] }
        link.patience(0.2)
        guard link.send(["op": "do", "noun": "complete", "verb": "values", "arguments": ["of": kind], "wait": 0]), let reply = link.object(),
              let rows = (reply["data"] as? [String: Any])?["values"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in (row["value"] as? String).map { ($0, row["about"] as? String ?? "") } }
    }

    static func needsCatalog(_ typed: [String]) -> Bool {
        guard let first = typed.first else { return true }
        if Nouns.noun(first) != nil || Nouns.aliases[first] != nil { return false }
        if first == "help" { return typed.count != 2 }
        return Builtins.find(first) == nil
    }

    static func found(_ words: [String], context: Context) -> [(String, String)] {
        let marks = words.first == filesMark
        let words = Array(words.dropFirst(marks ? 1 : 0))
        let split = separator(words) ?? words.count
        let current = split + 1 < words.count ? words[split + 1] : ""
        let typed = Array(words[..<split])
        if wantsFile(typed, current: current) { return marks ? [(filesMark, "")] : [] }
        var found = candidates(typed, current: current, catalog: needsCatalog(typed) ? context.catalog(within: 0.25) : Catalog(nil))
        if let kind = wants(typed) { found = values(kind, context: context).filter { $0.0.hasPrefix(current) } + found }
        return found
    }

    static func answer(_ words: [String], context: Context) -> Exit {
        for (name, what) in found(words, context: context) {
            context.console.line(what.isEmpty ? name : "\(name)\t\(Plain.cell(what))")
        }
        return .done
    }
}
