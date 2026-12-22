import Foundation
import Testing
@testable import BroadwayCLI

@Suite(.timeLimit(.minutes(5)))
struct NounTests {
    private func routed(_ words: [String]) throws -> (noun: String, verb: String, rest: [String]) {
        let found = try #require(try Nouns.route(words))
        return (found.noun.name, found.verb.name, found.rest)
    }

    private func command(_ noun: String, _ verb: String) throws -> Command {
        try #require(Nouns.noun(noun)?.verb(verb)).command
    }

    @Test func backForwardAndReloadAreCommandsOfTheirOwn() throws {
        for word in ["back", "forward", "reload"] {
            let found = try routed([word, "--tab", "1a2b"])
            #expect(found.noun == "page" && found.verb == word)
        }
        let overview = Help.overview(catalog: Catalog([["name": "click", "tool": "click"]]), style: Style(color: false))
        #expect(overview.contains("back") && overview.contains("reload"))
        #expect(Help.guideText.contains("broadway back"))
    }

    @Test func theGuideTeachesDropdowns() {
        #expect(Help.guideText.contains("broadway choose TARGET VALUE"))
        #expect(Help.guideText.contains("broadway read --find"))
        #expect(Help.guideText.utf8.count < 5824)
    }

    @Test func aVerbIsFoundAfterItsNoun() throws {
        let found = try routed(["tabs", "move", "1a2b", "--space", "Work"])

        #expect(found.noun == "tabs")
        #expect(found.verb == "move")
        #expect(found.rest == ["1a2b", "--space", "Work"])
    }

    @Test func aNounAloneRunsItsFirstVerb() throws {
        #expect(try routed(["tabs"]).verb == "list")
        #expect(try routed(["page"]).verb == "info")
        #expect(try routed(["agents"]).verb == "status")
    }

    @Test func aFlagAfterANounStaysWithItsFirstVerb() throws {
        let found = try routed(["tabs", "--all"])

        #expect(found.verb == "list")
        #expect(found.rest == ["--all"])
    }

    @Test func historyTakesLooseWords() throws {
        let found = try routed(["history", "github"])

        #expect(found.verb == "list")
        #expect(found.rest == ["github"])
    }

    @Test func spaceTakesAName() throws {
        let found = try routed(["space", "Work"])

        #expect(found.noun == "space")
        #expect(found.verb == "show")
        #expect(found.rest == ["Work"])
    }

    @Test func aliasesGoToPage() throws {
        for word in ["zoom", "pdf", "translate"] {
            let found = try routed([word, "x"])

            #expect(found.noun == "page")
            #expect(found.verb == word)
            #expect(found.rest == ["x"])
        }
    }

    @Test func findIsTheElementFinderNotTheWordCount() throws {
        #expect(try Nouns.route(["find", "price"]) == nil)
        #expect(try routed(["page", "find", "price"]).verb == "find")
    }

    @Test func onlyABareTabsIsTheSessionView() {
        #expect(Person.bare(["tabs"]))
        #expect(Person.bare(["tabs", "--json"]))
        #expect(!Person.bare(["tabs", "list"]))
        #expect(!Person.bare(["tabs", "list", "--json"]))
        #expect(!Person.bare(["spaces"]))
    }

    @Test func openWithASpaceIsOpenItself() throws {
        #expect(try Nouns.route(["open", "--space", "Work", "https://example.com"]) == nil)
        #expect(try Nouns.route(["open", "https://example.com"]) == nil)
    }

    @Test func aVerbTypoSuggestsTheVerb() {
        let error = #expect(throws: (any Error).self) { try Nouns.route(["tabs", "clsoe"]) }

        let failure = error as? Failure
        #expect(failure?.code == "usage")
        #expect(failure?.hint == "Did you mean tabs close?")
    }

    @Test func fillNeedsAVerb() {
        let error = #expect(throws: (any Error).self) { try Nouns.route(["fill"]) }
        #expect((error as? Failure)?.code == "usage")
    }

    @Test func anUnknownWordIsNotANoun() throws {
        #expect(try Nouns.route(["click", "@e1"]) == nil)
    }

    @Test func aRetiredNounIsUnknown() throws {
        #expect(try Nouns.route(["brief"]) == nil)
        #expect(try Nouns.route(["brief", "read"]) == nil)
        #expect(Nouns.noun("brief") == nil)
    }

    @Test func noVerbIsListedTwice() {
        let names = Nouns.all.flatMap { $0.verbs.map(\.fullName) }
        #expect(names.count == Set(names).count)
    }

    @Test func everyNounIsSoundAndGrouped() {
        for noun in Nouns.all {
            #expect(Nouns.groups.contains(noun.group), "\(noun.name)")
            #expect(!noun.verbs.isEmpty, "\(noun.name)")
            if let first = noun.first { #expect(noun.verb(first) != nil, "\(noun.name)") }
            for verb in noun.verbs {
                #expect(verb.noun == noun.name)
                #expect(!verb.summary.isEmpty, "\(verb.fullName)")
            }
        }
    }

    @Test func variadicWordsAreGatheredInOrder() throws {
        let found = try CommandLineInput.parse(command("tabs", "close"), ["aaa", "bbb", "ccc"])

        #expect((found["tab"] as? [String]) == ["aaa", "bbb", "ccc"])
    }

    @Test func aVariadicNeedsOneAtLeast() throws {
        let error = #expect(throws: (any Error).self) { try CommandLineInput.parse(command("tabs", "close"), []) }
        #expect((error as? Failure)?.code == "usage")
    }

    @Test func flagsAndWordsMix() throws {
        let found = try CommandLineInput.parse(command("tabs", "move"), ["1a2b", "--to", "3", "--no-folder"])

        #expect((found["tab"] as? String) == "1a2b")
        #expect((found["to"] as? Double) == 3)
        #expect((found["no-folder"] as? Bool) == true)
    }

    @Test func tabFlagMakesAVerbTabbed() throws {
        #expect(try command("page", "info").tabbed)
        #expect(try !command("tabs", "move").tabbed)
    }

    @Test func aMistypedFlagIsAMistake() throws {
        let error = #expect(throws: (any Error).self) { try CommandLineInput.parse(command("tabs", "move"), ["1a2b", "--spaec", "Work"]) }
        #expect((error as? Failure)?.code == "usage")
    }

    @Test func limit1TheHooksNounCanOnlyList() throws {
        let noun = try #require(Nouns.noun("hooks"))

        #expect(noun.verb("list") != nil)
        for verb in ["add", "on", "off", "approve", "remove", "set"] {
            #expect(noun.verb(verb) == nil, "\(verb)")
        }
    }

    @Test func aHelpPageNamesEveryShownVerb() throws {
        let noun = try #require(Nouns.noun("shields"))

        let page = Help.page(noun, style: Style(color: false))

        #expect(page.contains("shields list"))
        #expect(page.contains("shields on"))
        #expect(!page.contains("shields off"))
    }

    @Test func aVerbsHelpUsesItsWholeLine() throws {
        let page = Help.page(try command("tabs", "move"), style: Style(color: false))

        #expect(page.contains("broadway tabs move <tab> [--space NAME]"), "\(page)")
    }

    @Test func completionsOfferVerbsAndFlags() {
        let verbs = Completions.candidates(["tabs"], current: "mo", catalog: Catalog(nil)).map(\.0)
        let flags = Completions.candidates(["tabs", "move"], current: "--s", catalog: Catalog(nil)).map(\.0)

        #expect(verbs == ["move"])
        #expect(flags == ["--space"])
    }

    @Test func aValueFlagBeforeTheSeparatorKeepsItsPlaceSoItsValuesAreAskedFor() {
        let (globals, words) = Completions.split(["__complete", "snapshot", "--tab", "--", ""], environment: [:])
        let typed = Array(words.dropFirst().prefix { $0 != "--" })

        #expect(words == ["__complete", "snapshot", "--tab", "--", ""])
        #expect(globals.tab == nil)
        #expect(Completions.wants(typed) == "tab")
    }

    @Test func globalOptionsEarlierInTheLineStillComeOutOfACompletion() {
        let (globals, words) = Completions.split(["__complete", "--world", "probe", "tabs", "--help", "--", "mo"], environment: [:])

        #expect(globals.world == "probe")
        #expect(!globals.help)
        #expect(words == ["__complete", "tabs", "--", "mo"])
    }

    @Test func theSeparatorIsTheLastOneAndTheWordAfterItMayBeTwoDashes() {
        #expect(Completions.separator(["serve", "--", "--"]) == 1)
        #expect(Completions.separator(["type", "@e1", "--", "--json", "--", ""]) == 4)
        #expect(Completions.separator(["tabs", "--"]) == 1)
        #expect(Completions.separator(["tabs"]) == nil)
    }

    @Test func builtInCommandsOfferTheirOptions() {
        func offered(_ name: String) -> [String] { Completions.candidates([name], current: "--", catalog: Catalog(nil)).map(\.0) }

        #expect(offered("serve").contains("--stop"))
        #expect(offered("serve").contains("--no-person"))
        #expect(offered("quit").contains("--force"))
        #expect(offered("mcp").contains("--listen"))
        #expect(offered("doctor").contains("--calls"))
        #expect(offered("setup").contains("--refresh"))
        #expect(!offered("remove").contains("--refresh"))
    }

    @Test func theLocalAgentsVerbsOfferTheirActionsUntilOneIsGiven() {
        let token = Completions.candidates(["agents", "token"], current: "", catalog: Catalog(nil)).map(\.0)
        let listen = Completions.candidates(["agents", "listen"], current: "o", catalog: Catalog(nil)).map(\.0)
        let after = Completions.candidates(["agents", "token", "create"], current: "", catalog: Catalog(nil)).map(\.0)

        #expect(Array(token.prefix(3)) == ["create", "list", "revoke"])
        #expect(listen == ["on", "off"])
        #expect(!after.contains("create"))
        #expect(after.contains("--out"))
    }

    @Test func aFileIsWantedAfterAnOutputFlagAScriptAnUploadsTargetAndANewSkill() {
        #expect(Completions.wantsFile(["shot", "-o"], current: ""))
        #expect(Completions.wantsFile(["type", "Password", "--secret-file"], current: "~/"))
        #expect(Completions.wantsFile(["run"], current: "steps"))
        #expect(Completions.wantsFile(["upload", "@e3"], current: ""))
        #expect(Completions.wantsFile(["skills", "new"], current: ""))
        #expect(!Completions.wantsFile(["upload"], current: ""))
        #expect(!Completions.wantsFile(["run"], current: "--t"))
        #expect(!Completions.wantsFile(["tabs", "move"], current: ""))
    }

    @Test func aWantedFileIsSaidOnlyToAScriptThatAsksAndTheOthersGetNothing() throws {
        let (globals, _) = try Globals.extract([], environment: [:])
        let place = Place(socket: "/nonexistent/broadway.sock", wakes: false, world: nil, bundle: nil, named: false)
        let context = Context(globals: globals, console: Console(json: true, quiet: true, noColor: true, environment: [:]), place: place, environment: [:], binary: "/nonexistent/broadway")

        #expect(Completions.found(["+files", "shot", "-o", "--", ""], context: context).map(\.0) == ["+files"])
        #expect(Completions.found(["shot", "-o", "--", ""], context: context).isEmpty)
        #expect(Completions.found(["+files", "tabs", "--", "mo"], context: context).map(\.0) == ["move"])
        #expect(Completions.fish.contains("__complete +files"))
        #expect(Completions.zsh.contains("__complete +files"))
        #expect(!Completions.bash.contains("+files"))
    }

    @Test func aBuiltInCommandsSummaryEndsWithAFullStopOnlyWhenMoreTextFollows() {
        for builtin in Builtins.all where !builtin.hidden {
            let lines = Help.page(builtin, style: Style(color: false)).components(separatedBy: "\n")

            #expect(lines.count > 2 && lines[2] == (builtin.details.isEmpty ? builtin.summary : builtin.summary + "."), "\(builtin.name)")
        }
    }

    @Test func aNounsHelpStartsWithItsSummaryAndNoFullStop() {
        for noun in Nouns.all {
            let first = Help.page(noun, style: Style(color: false)).components(separatedBy: "\n")[0]

            #expect(first == "\(noun.name): \(noun.summary)", "\(noun.name)")
            #expect(!first.hasSuffix("."), "\(noun.name)")
        }
    }

    @Test func aVerbsSummaryEndsWithAFullStopOnlyWhenMoreTextFollows() {
        for verb in Nouns.all.flatMap(\.shown) {
            let lines = Help.page(verb.command, style: Style(color: false)).components(separatedBy: "\n")

            #expect(lines.count > 2 && lines[2] == (verb.about.isEmpty ? verb.summary : verb.summary + "."), "\(verb.fullName)")
        }
    }

    @Test func theHintForAVerbANounDoesNotHaveListsTheVerbsWithNoFullStop() {
        var failure: Failure?
        do { _ = try Nouns.route(["tabs", "zzzzqqqq"]) } catch let caught as Failure { failure = caught } catch {}

        #expect(failure?.hint?.hasPrefix("tabs: ") == true)
        #expect(failure?.hint?.hasSuffix(".") == false)
    }

    @Test func completionsHideWhatOnlyThePersonCanDo() {
        #expect(!Completions.candidates(["shields"], current: "", catalog: Catalog(nil)).map(\.0).contains("off"))
    }

    @Test func personOptionsPullTheirFlagsOut() throws {
        let found = try PersonOptions.parse(["1a2b", "--wait-person", "2", "--space", "Work"])

        #expect(found.wait == 120)
        #expect(found.words == ["1a2b", "--space", "Work"])
    }

    @Test func personOptionsTakeTheWaitWithAnEqualsSignToo() throws {
        let found = try PersonOptions.parse(["1a2b", "--wait-person=2"])

        #expect(found.wait == 120)
        #expect(found.words == ["1a2b"])
        #expect(throws: Failure.self) { try PersonOptions.parse(["1a2b", "--wait-person=soon"]) }
    }

    @Test func aPipeNeverWaitsForAPersonUnlessAsked() throws {
        #expect(try PersonOptions.parse([]).seconds(interactive: false) == 0)
        #expect(try PersonOptions.parse([]).seconds(interactive: true) == 120)
        #expect(try PersonOptions.parse(["--no-person"]).seconds(interactive: true) == 0)
    }

    @Test func noPersonAndWaitPersonConflict() {
        #expect(throws: (any Error).self) { try PersonOptions.parse(["--no-person", "--wait-person", "1"]) }
    }

    @Test func watchTakesItsFlags() throws {
        let found = try Watch.parse(["--only", "tabs,spaces", "--count", "2", "--seconds", "1.5"])

        #expect(found.only == ["tabs", "spaces"])
        #expect(found.count == 2)
        #expect(found.seconds == 1.5)
    }

    @Test func watchRefusesAKindItDoesNotKnow() {
        #expect(throws: (any Error).self) { try Watch.parse(["--only", "cats"]) }
    }

    @Test func watchOnlyTasksIsAPlainUsageRefusalThatNamesTheKinds() {
        var said: Failure?

        do { _ = try Watch.parse(["--only", "tasks"]) } catch let failure as Failure { said = failure } catch {}

        #expect(said?.code == "usage")
        #expect(said?.exit == .mistake)
        #expect(said?.message == "--only takes tabs,spaces,downloads,approvals, not tasks")
    }

    @Test func aWatchLineIsOneLine() {
        let event: [String: Any] = ["at": "2026-11-02T18:31:06Z", "event": "tab.added", "id": "e878df55", "title": "Two\nlines", "url": ""]

        let line = Watch.line(event)

        #expect(line.hasPrefix("18:31:06  tab.added  e878df55"), "\(line)")
        #expect(!line.contains("\n"))
    }
}
