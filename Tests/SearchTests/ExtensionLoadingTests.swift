import AppKit
import WebKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
struct ExtensionLoadingTests {
    private func fixture(_ name: String) throws -> (folder: URL, id: String) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("loading-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest: [String: Any] = ["manifest_version": 3, "name": name, "version": "1"]
        try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"))
        return (folder, Crx.unpackedID(for: URL(fileURLWithPath: Crx.realPath(of: folder), isDirectory: true)))
    }

    private func settled(_ id: String, in extensions: Extensions) async throws {
        for _ in 0..<50 where !extensions.loading.contains(id) { await Task.yield() }
        for _ in 0..<1000 where extensions.loading.contains(id) { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func installed(_ name: String, in extensions: Extensions) async throws -> (folder: URL, id: String) {
        _ = NSApplication.shared
        let made = try fixture(name)
        extensions.installFolder(at: made.folder, confirm: false)
        for _ in 0..<1000 where extensions.contexts[made.id] == nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(extensions.contexts[made.id] != nil)
        return made
    }

    @Test func anExtensionTurnedOffWhileItLoadsStaysOff() async throws {
        let extensions = Extensions.shared
        let made = try await installed("Load race", in: extensions)
        defer {
            extensions.remove(made.id)
            try? FileManager.default.removeItem(at: made.folder)
        }
        extensions.setEnabled(made.id, false)

        extensions.setEnabled(made.id, true)
        extensions.setEnabled(made.id, false)
        try await settled(made.id, in: extensions)

        #expect(extensions.contexts[made.id] == nil)
        #expect(extensions.installed.first { $0.id == made.id }?.enabled == false)
    }

    @Test func anExtensionTurnedOnLoads() async throws {
        let extensions = Extensions.shared
        let made = try await installed("Load plain", in: extensions)
        defer {
            extensions.remove(made.id)
            try? FileManager.default.removeItem(at: made.folder)
        }
        extensions.setEnabled(made.id, false)

        extensions.setEnabled(made.id, true)
        try await settled(made.id, in: extensions)

        #expect(extensions.contexts[made.id] != nil)
    }

    @Test func aPackageStagedForARunningExtensionIsNotPreparedAgainWhenItLoads() async throws {
        let extensions = Extensions.shared
        let made = try await installed("Stage once", in: extensions)
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent("staged-\(UUID())", isDirectory: true)
        defer {
            extensions.remove(made.id)
            try? FileManager.default.removeItem(at: made.folder)
            try? FileManager.default.removeItem(at: staged)
        }

        try await Extensions.stage(copying: made.folder, at: staged, generation: extensions.stagingGeneration(for: made.id))
        extensions.setEnabled(made.id, false)

        #expect(ExtensionShims.prepared(staged, workerGeneration: ExtensionWorkerRecovery.shared.generation(for: made.id)))
    }

    @Test func aPackageStagedForAnExtensionThatIsNotRunningIsNotPreparedAgainWhenItLoads() async throws {
        let extensions = Extensions.shared
        let made = try fixture("Stage first")
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent("staged-\(UUID())", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: made.folder)
            try? FileManager.default.removeItem(at: staged)
        }

        try await Extensions.stage(copying: made.folder, at: staged, generation: extensions.stagingGeneration(for: made.id))

        #expect(ExtensionShims.prepared(staged, workerGeneration: ExtensionWorkerRecovery.shared.generation(for: made.id)))
        #expect(FileManager.default.fileExists(atPath: staged.appendingPathComponent("manifest.json").path))
    }

    @Test func eachRevivalInARowWaitsTwiceAsLongAndTheFourthIsNotMade() {
        #expect((0..<5).map { Extensions.reviveWait(after: $0) } == [60, 120, 240, nil, nil])
    }

    @Test func aWorkerThatNeverAnswersIsRevivedThreeTimesAndThenLeftUntilItIsHeard() async throws {
        let extensions = Extensions.shared
        let made = try await installed("Revive bound", in: extensions)
        defer {
            extensions.remove(made.id)
            try? FileManager.default.removeItem(at: made.folder)
        }
        let start = Date()

        let tried = [61, 122, 250, 600, 5000, 90000].map {
            extensions.revive(made.id, because: "a test", now: start.addingTimeInterval($0))
        }
        extensions.workerHeard(made.id)
        let afterHeard = extensions.revive(made.id, because: "a test", now: start.addingTimeInterval(90100))

        #expect(tried == [true, false, true, true, false, false])
        #expect(afterHeard)
    }
}
