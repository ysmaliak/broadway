import AppKit
import WebKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
struct ExtensionDownloadNumberTests {
    private func keep(_ name: String) -> Keep {
        Keep(name: name, from: "example.com", path: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())-\(name)").path, date: Date())
    }

    @Test func aDownloadKeepsItsNumberWhenNewerOnesArrive() throws {
        keepSettings("downloads.lastNumber")
        let loot = Loot()
        let first = keep("first.pdf"), second = keep("second.pdf")
        loot.add(first)
        let number = try #require(loot.kept.first?.number)
        loot.add(second)
        defer { loot.forget(first); loot.forget(second) }
        #expect(loot.kept(number: number)?.path == first.path)
        #expect(loot.kept.first?.number != number)
    }

    @Test func aPromisedNumberIsTheOneTheLandedFileGets() {
        keepSettings("downloads.lastNumber")
        let loot = Loot()
        let file = keep("asked.pdf")
        let number = loot.nextNumber()
        loot.promise(number, for: file.path)
        loot.add(file)
        defer { loot.forget(file) }
        #expect(loot.kept(number: number)?.path == file.path)
    }

    @Test func aCompletedDownloadKeepsItsOperationIdentityThroughAPathMove() throws {
        keepSettings("downloads.lastNumber")
        let loot = Loot()
        let operation = UUID()
        let original = keep("moved.pdf")
        loot.promise(downloadID: operation, for: original.path)
        loot.add(original)
        let landed = try #require(loot.kept.first)
        #expect(landed.downloadID == operation)
        #expect(PersonWatch.downloadKey(landed) == operation.uuidString)

        let movedPath = original.path + ".elsewhere"
        loot.move(landed, to: URL(fileURLWithPath: movedPath))
        let moved = try #require(loot.kept.first)
        defer { loot.forget(moved) }
        #expect(loot.kept.first?.downloadID == operation)
        #expect(PersonWatch.downloadKey(try #require(loot.kept.first)) == operation.uuidString)
        #expect(loot.removalReason(for: operation.uuidString) == nil)
    }

    @Test func aWatchCanTellEvictionFromHistoryRemoval() throws {
        keepSettings("downloads.lastNumber")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("download-removals-" + UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        let loot = Loot(file: file)
        var firstKey = ""

        for index in 0...500 {
            let keep = Keep(name: "file-" + String(index) + ".pdf", from: "example.com",
                            path: "/Users/someone/file-" + String(index) + "-" + UUID().uuidString + ".pdf", date: Date())
            loot.add(keep)
            if index == 0 { firstKey = try #require(loot.kept.first?.stableDownloadKey) }
        }

        #expect(loot.removalReason(for: firstKey) == "evicted")
        let latest = try #require(loot.kept.first)
        let latestKey = latest.stableDownloadKey
        loot.forget(latest)
        #expect(loot.removalReason(for: latestKey) == "forgotten")
    }

    @Test func aWatchReportsMissingFilesAfterAnAsynchronousCheck() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("download-status-" + UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        let loot = Loot(file: file)
        let keep = Keep(name: "missing.pdf", from: "example.com", path: "/Users/someone/missing-" + UUID().uuidString + ".pdf", date: Date())
        loot.add(keep)
        let saved = try #require(loot.kept.first)

        #expect(loot.downloadStatus(saved) == "done")
        var missing = false
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(5))
            if loot.downloadStatus(saved) == "missing" {
                missing = true
                break
            }
        }
        #expect(missing)
        loot.forget(saved)
    }

    @Test func showRevealsTheDownloadTheNumberNamesAndSearchAnswersByIt() async throws {
        keepSettings("downloads.lastNumber")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("download-numbers-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let manifest: [String: Any] = ["manifest_version": 3, "name": "Downloads", "version": "1", "permissions": ["downloads"]]
        try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"))
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: folder))
        let browser = Browser(record: WindowRecord())
        Browsers.register(browser)
        defer { browser.closeAll() }
        let mine = keep("mine.pdf"), later = keep("later.pdf")
        browser.loot.add(mine)
        let number = try #require(browser.loot.kept.first?.number)
        browser.loot.add(later)
        defer { browser.loot.forget(mine); browser.loot.forget(later) }
        Loot.benchAsked = []
        _ = try await ExtensionShims.answer(["api": "downloads.show", "args": [number]], from: context, owner: Extensions.shared)
        #expect(Loot.benchAsked == ["reveal mine.pdf"])
        let reply = try await ExtensionShims.answer(["api": "downloads.search", "args": [["id": number]]], from: context, owner: Extensions.shared) as? [String: Any]
        let found = reply?["value"] as? [[String: Any]]
        #expect(found?.count == 1)
        #expect(found?.first?["filename"] as? String == mine.path)
    }
}
