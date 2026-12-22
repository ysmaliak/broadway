import Foundation
import Testing
@testable import BroadwayCLI

@Suite(.timeLimit(.minutes(5)))
final class SetupTests {
    private var home: URL!
    private var paths: Setup.Paths!
    private let binary = "/Applications/Broadway.app/Contents/Helpers/broadway"

    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("broadway-setup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        paths = Setup.Paths(home: home.path)
    }

    deinit {
        try? FileManager.default.removeItem(at: home)
    }

    private func step(_ steps: [Step], _ part: String) -> Step? {
        steps.first { $0.part == part }
    }

    @Test func setupLinksWritesAndSkipsWhatIsNotHere() throws {
        let steps = Setup.install(Setup.parts, paths: paths, binary: binary)

        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: paths.link) == binary)
        #expect(step(steps, "fish")?.done == true)
        #expect(step(steps, "bash")?.done == true)
        #expect(step(steps, "zsh")?.done == false)
        #expect(step(steps, "claude")?.done == true)
        #expect(step(steps, "codex")?.done == false)
        let written = try String(contentsOfFile: paths.claudeSkill, encoding: .utf8)
        #expect(written.contains("broadway-guide: \(Setup.guideVersion)"))
        #expect(written.contains("Run `broadway guide`"))
    }

    @Test func aCopyOutsideTheAppIsNotLinked() {
        let steps = Setup.install(["command"], paths: paths, binary: "/x/.build/debug/broadway")

        #expect(step(steps, "command")?.done == false)
    }

    @Test func aStrangersFilesStay() throws {
        try FileManager.default.createDirectory(atPath: (paths.link as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: URL(fileURLWithPath: paths.link))
        try FileManager.default.createDirectory(atPath: (paths.fish as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: URL(fileURLWithPath: paths.fish))

        let steps = Setup.install(["command", "completions"], paths: paths, binary: binary)
        let removed = Setup.uninstall(["command", "completions"], paths: paths)

        #expect(step(steps, "command")?.done == false)
        #expect(step(steps, "fish")?.done == false)
        #expect(step(removed, "command")?.done == false)
        #expect(try Data(contentsOf: URL(fileURLWithPath: paths.link)) == Data("mine".utf8))
        #expect(try Data(contentsOf: URL(fileURLWithPath: paths.fish)) == Data("mine".utf8))
    }

    @Test func aLinkToSomethingElseIsLeft() throws {
        try FileManager.default.createDirectory(atPath: (paths.link as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: paths.link, withDestinationPath: "/usr/local/bin/other")

        let removed = Setup.uninstall(["command"], paths: paths)

        #expect(step(removed, "command")?.done == false)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: paths.link) == "/usr/local/bin/other")
    }

    @Test func setupLeavesALinkThatPointsAtAnotherProgram() throws {
        let other = home.appendingPathComponent("other").path
        try Data("mine".utf8).write(to: URL(fileURLWithPath: other))
        try FileManager.default.createDirectory(atPath: (paths.link as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: paths.link, withDestinationPath: other)

        let steps = Setup.install(["command"], paths: paths, binary: binary)

        #expect(step(steps, "command")?.done == false)
        #expect(step(steps, "command")?.note == "left alone: it points somewhere else")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: paths.link) == other)
    }

    @Test func setupRepointsALinkWhoseTargetIsGone() throws {
        try FileManager.default.createDirectory(atPath: (paths.link as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: paths.link, withDestinationPath: home.appendingPathComponent("gone").path)

        let steps = Setup.install(["command"], paths: paths, binary: binary)

        #expect(step(steps, "command")?.done == true)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: paths.link) == binary)
    }

    @Test func removeUndoesSetupAndLeavesASkillFolderWithMoreInIt() throws {
        _ = Setup.install(Setup.parts, paths: paths, binary: binary)
        let beside = (paths.claudeSkill as NSString).deletingLastPathComponent + "/notes.md"
        try Data("mine".utf8).write(to: URL(fileURLWithPath: beside))

        _ = Setup.uninstall(Setup.parts, paths: paths)

        #expect(!FileManager.default.fileExists(atPath: paths.claudeSkill))
        #expect(!FileManager.default.fileExists(atPath: paths.fish))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: paths.link)) == nil)
        #expect(FileManager.default.fileExists(atPath: beside))
    }

    @Test func theZshBlockGoesInOnceAndComesOutClean() {
        let start = "export A=1"

        let added = Setup.adding(block: Setup.zshBlock(paths: paths), to: start)
        let twice = Setup.adding(block: Setup.zshBlock(paths: paths), to: added)
        let out = Setup.removing(from: "\(added)export B=2\n")

        #expect(added.hasPrefix("export A=1\n# >>> broadway >>>"))
        #expect(twice == added)
        #expect(out == "export A=1\nexport B=2\n")
    }

    @Test func doctorSaysEachWayItBreaks() throws {
        let empty = Setup.checks(paths: paths, binary: binary, environment: ["PATH": "/usr/bin"], status: nil, running: false)

        let found = Dictionary(uniqueKeysWithValues: empty.map { ($0.name, $0) })
        #expect(found["command"]?.ok == false)
        #expect(found["command"]?.fix == "Run broadway setup command")
        #expect(found["path"]?.ok == false)
        #expect(found["path"]?.fix?.contains("fish_add_path") == true)
        #expect(found["running"]?.required == false)
        #expect(found["zsh"]?.detail == "not used here")
        #expect(found["claude"]?.ok == false)
        #expect(found["agents"] == nil)
    }

    @Test func doctorReadsTheAppsStatus() {
        let status: [String: Any] = ["agents": false, "version": "1.0.8"]

        let checks = Setup.checks(paths: paths, binary: binary, environment: [:], status: status, running: true)

        let found = Dictionary(uniqueKeysWithValues: checks.map { ($0.name, $0) })
        #expect(found["agents"]?.ok == false)
        #expect(found["agents"]?.required == false)
        #expect(found["plan"] == nil)
    }

    @Test func aFolderOnThePathIsFoundWithOrWithoutASlash() {
        #expect(Setup.onPath("/a/b", environment: ["PATH": "/x:/a/b/:/y"]))
        #expect(!Setup.onPath("/a/b", environment: ["PATH": "/a/bc"]))
    }

    private func put(_ text: String, _ path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    }

    private func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    private let oldSkill = """
    ---
    name: broadway
    description: an old one
    managed-by: written by broadway setup
    ---

    # Broadway for agents
        tab=$(broadway open https://example.com)
    """

    @Test func theStubIsShortAndCarriesItsGuideVersion() {
        #expect(Setup.skill.utf8.count < 1200)
        #expect(Setup.guide(in: Setup.skill) == Setup.guideVersion)
        #expect(Setup.skill.contains("managed-by: written by broadway setup"))
        #expect(!Setup.skill.contains("one working tab"))
    }

    @Test func refreshRewritesAnOldSkillBroadwayWrote() throws {
        try put(oldSkill, paths.claudeSkill)

        let steps = Setup.refresh(["claude", "codex"], paths: paths)

        #expect(step(steps, "claude")?.done == true)
        #expect(read(paths.claudeSkill) == Setup.skill)
        #expect(step(steps, "codex")?.done == false)
        #expect(!FileManager.default.fileExists(atPath: paths.codexSkill))
    }

    @Test func refreshLeavesAStrangersSkillAndACurrentOne() throws {
        let foreign = "---\nname: broadway\n---\nmine\n"
        try put(foreign, paths.claudeSkill)
        try put(Setup.skill, paths.codexSkill)

        let steps = Setup.refresh(["claude", "codex"], paths: paths)

        #expect(step(steps, "claude")?.note == "left alone: this file isn't broadway's")
        #expect(read(paths.claudeSkill) == foreign)
        #expect(step(steps, "codex")?.note == "up to date")
    }

    @Test func refreshRewritesAnOldCompletionScriptBroadwayWrote() throws {
        try put("# \(Setup.mark)\nold\n", paths.fish)

        let steps = Setup.refresh([], paths: paths)

        #expect(step(steps, "fish")?.done == true)
        #expect(read(paths.fish) == Completions.fish)
    }

    @Test func refreshLeavesAStrangersCompletionsAndCreatesNone() throws {
        let foreign = "complete -c broadway -f\n"
        try put(foreign, paths.fish)

        let steps = Setup.refresh([], paths: paths)

        #expect(steps.isEmpty)
        #expect(read(paths.fish) == foreign)
        #expect(!FileManager.default.fileExists(atPath: paths.bash))
    }

    @Test func refreshSaysNothingAboutCurrentCompletions() throws {
        try put(Completions.fish, paths.fish)

        #expect(Setup.refresh([], paths: paths).isEmpty)
    }

    @Test func refreshNeverCreatesASkill() {
        let steps = Setup.refresh(["claude"], paths: paths)

        #expect(step(steps, "claude")?.note == "not there")
        #expect(!FileManager.default.fileExists(atPath: paths.claudeSkill))
    }

    @Test func guideVersionsCompareAsNumbers() {
        #expect(Setup.older(nil))
        #expect(Setup.older("0.3", than: "0.4"))
        #expect(!Setup.older("0.10", than: "0.4"))
        #expect(!Setup.older("0.4", than: "0.4"))
        #expect(Setup.older("0.4", than: "0.4.1"))
        #expect(!Setup.older("1.0", than: "0.4"))
    }

    @Test func doctorWarnsOnAStaleSkillAndPassesACurrentOne() throws {
        try put(oldSkill, paths.claudeSkill)
        let stale = Setup.checks(paths: paths, binary: binary, environment: [:], status: nil, running: false).first { $0.name == "claude" }
        try put(Setup.skill, paths.claudeSkill)
        let fresh = Setup.checks(paths: paths, binary: binary, environment: [:], status: nil, running: false).first { $0.name == "claude" }

        #expect(stale?.ok == false)
        #expect(stale?.required == false)
        #expect(stale?.detail == "\(paths.claudeSkill) is out of date")
        #expect(stale?.fix == "Run broadway setup claude")
        #expect(fresh?.ok == true)
    }

    @Test func codexGetsALongToolTimeoutOnlyInBroadwaysOwnEntry() {
        let missing = "[mcp_servers.broadway]\ncommand = \"broadway\"\nargs = [\"mcp\"]\n\n[mcp_servers.other]\ntool_timeout_sec = 10\n"
        let short = "model = \"o3\"\n[mcp_servers.broadway]\ncommand = \"broadway\"\ntool_timeout_sec = 60\n"
        let long = "[mcp_servers.broadway]\ntool_timeout_sec = 1200\n"

        #expect(Setup.codexTimeout(missing) == "[mcp_servers.broadway]\ntool_timeout_sec = 900  # written by broadway setup\ncommand = \"broadway\"\nargs = [\"mcp\"]\n\n[mcp_servers.other]\ntool_timeout_sec = 10\n")
        #expect(Setup.codexTimeout(short) == "model = \"o3\"\n[mcp_servers.broadway]\ncommand = \"broadway\"\ntool_timeout_sec = 900  # written by broadway setup, was 60\n")
        #expect(Setup.codexTimeout(long) == nil)
        #expect(Setup.codexTimeout("[mcp_servers.other]\ncommand = \"x\"\n") == nil)
        #expect(Setup.codexTimeout(Setup.codexTimeout(short) ?? "") == nil)
    }

    @Test func removeTakesBackOnlyTheCodexTimeoutSetupWrote() {
        let missing = "[mcp_servers.broadway]\ncommand = \"broadway\"\n\n[mcp_servers.other]\ntool_timeout_sec = 10\n"
        let short = "[mcp_servers.broadway]\ncommand = \"broadway\"\ntool_timeout_sec = 60\n"
        let edited = "[mcp_servers.broadway]\ntool_timeout_sec = 1200  # written by broadway setup, was 60\n"
        let older = "[mcp_servers.broadway]\ntool_timeout_sec = 900\n"

        #expect(Setup.codexTimeoutTaken(Setup.codexTimeout(missing) ?? "") == missing)
        #expect(Setup.codexTimeoutTaken(Setup.codexTimeout(short) ?? "") == short)
        #expect(Setup.codexTimeoutTaken(edited) == nil)
        #expect(Setup.codexTimeoutTaken(older) == "[mcp_servers.broadway]\n")
        #expect(Setup.codexTimeoutTaken("[mcp_servers.other]\ntool_timeout_sec = 900\n") == nil)
    }

    @Test func setupAndRemoveWriteThroughALinkedZshrcAndCodexConfig() throws {
        let files = FileManager.default
        let dotfiles = home.appendingPathComponent("dotfiles")
        try files.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        try files.createDirectory(atPath: paths.codex, withIntermediateDirectories: true)
        let zshrc = dotfiles.appendingPathComponent("zshrc").path
        let config = dotfiles.appendingPathComponent("config.toml").path
        let shell = "export EDITOR=vi\n"
        let codex = "[mcp_servers.broadway]\ncommand = \"broadway\"\ntool_timeout_sec = 60\n"
        try Data(shell.utf8).write(to: URL(fileURLWithPath: zshrc))
        try Data(codex.utf8).write(to: URL(fileURLWithPath: config))
        try files.createSymbolicLink(atPath: paths.zshrc, withDestinationPath: zshrc)
        try files.createSymbolicLink(atPath: paths.codexConfig, withDestinationPath: config)

        _ = Setup.install(["completions", "codex"], paths: paths, binary: binary)
        let linkedShell = try String(contentsOfFile: zshrc, encoding: .utf8)
        let linkedCodex = try String(contentsOfFile: config, encoding: .utf8)
        _ = Setup.uninstall(["completions", "codex"], paths: paths)

        #expect(linkedShell.contains(Setup.opening))
        #expect(linkedCodex.contains("tool_timeout_sec = 900"))
        #expect(try files.destinationOfSymbolicLink(atPath: paths.zshrc) == zshrc)
        #expect(try files.destinationOfSymbolicLink(atPath: paths.codexConfig) == config)
        #expect(try String(contentsOfFile: zshrc, encoding: .utf8) == shell)
        #expect(try String(contentsOfFile: config, encoding: .utf8) == codex)
    }
}
