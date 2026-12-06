import Foundation
import Testing

@Suite(.timeLimit(.minutes(5)))
struct NoCommentsTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func check(_ arguments: [String] = []) throws -> (code: Int32, said: String) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", root.appendingPathComponent("Tests/no_comments.py").path] + arguments
        process.currentDirectoryURL = root
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private static func planted(_ files: [String: String]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("no-comments-\(UUID().uuidString)")
        for (name, text) in files {
            let file = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        return folder
    }

    @Test func noFileHoldsMoreCommentsThanTheBaselineAllows() throws {
        let found = try Self.check()

        #expect(found.code == 0, "Tests/no_comments.py flags these. Delete the comment and say it with a name, and put the why in the commit message.\n\(found.said)")
        #expect(found.said.isEmpty)
    }

    @Test func theCheckReadsTheWholeTree() throws {
        let found = try Self.check(["--count"])

        let count = Int(found.said.split(separator: " ").first ?? "") ?? 0

        #expect(count > 1000, "\(found.said)")
    }

    @Test func eachKindOfCommentIsCaughtAndCodeIsNot() throws {
        let quotes = String(repeating: "\"", count: 3)
        let files = [
            "Sources/Lone.swift": "let a = 1 // why\n/* first\n   second */\nlet b = 2\n",
            "Sources/Clean.swift": "let site = \"https://example.com//path\"\nlet raw = #\"a // b\"#\nlet block = \(quotes)\n    x /* y */\n    \(quotes)\n",
            "Tests/probe.py": "#!/usr/bin/env python3\n\(quotes)What it does.\(quotes)\nimport sys  # noqa: E402\n\n\ndef f():\n    \(quotes)Why.\(quotes)\n    return \"# not a comment\"\n",
            "Tests/clean.py": "#!/usr/bin/env python3\nURL = \"https://example.com/#top\"\nTEXT = \(quotes)\nkept\n\(quotes)\n",
        ]
        let folder = try Self.planted(files)
        let empty = folder.appendingPathComponent("baseline.txt")
        try "".write(to: empty, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: folder) }

        let found = try Self.check(["--root", folder.path, "--baseline", empty.path])

        #expect(found.code == 1)
        #expect(found.said.contains("Sources/Lone.swift: 3 comment lines, 0 allowed"), "\(found.said)")
        #expect(found.said.contains("Tests/probe.py: 3 comment lines, 0 allowed"), "\(found.said)")
        #expect(found.said.contains("Tests/probe.py:3: import sys  # noqa: E402"), "\(found.said)")
        #expect(!found.said.contains("Clean.swift"), "\(found.said)")
        #expect(!found.said.contains("clean.py"), "\(found.said)")
        #expect(found.said.contains("Delete them"))
    }

    @Test func aFileMayKeepWhatTheBaselineAllowsAndTheListOnlyShrinks() throws {
        let folder = try Self.planted(["Sources/Old.swift": "// one\n// two\nlet a = 1\n"])
        let baseline = folder.appendingPathComponent("baseline.txt")
        try "3 Sources/Old.swift\n4 Sources/Gone.swift\n".write(to: baseline, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: folder) }

        let stale = try Self.check(["--root", folder.path, "--baseline", baseline.path])
        _ = try Self.check(["--root", folder.path, "--baseline", baseline.path, "--shrink"])
        let shrunk = try Self.check(["--root", folder.path, "--baseline", baseline.path])

        #expect(stale.code == 1)
        #expect(stale.said.contains("--shrink"), "\(stale.said)")
        #expect(shrunk.code == 0, "\(shrunk.said)")
        #expect(try String(contentsOf: baseline, encoding: .utf8) == "2 Sources/Old.swift\n")
    }
}
