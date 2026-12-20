import Foundation
import Testing
@testable import Search

struct DownloadNameTests {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("search-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func aTakenNameGainsTheNextFreeNumberBeforeItsExtension() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(DownloadPlace.free("report.pdf", in: folder).lastPathComponent == "report.pdf")
        try Data().write(to: folder.appendingPathComponent("report.pdf"))
        try Data().write(to: folder.appendingPathComponent("report 2.pdf"))
        try Data().write(to: folder.appendingPathComponent("notes"))

        #expect(DownloadPlace.free("report.pdf", in: folder).lastPathComponent == "report 3.pdf")
        #expect(DownloadPlace.free("notes", in: folder).lastPathComponent == "notes 2")
    }

    @Test func aHookDownloadMovedOntoATakenNameIsNumbered() throws {
        let from = try folder(), to = try folder()
        defer {
            try? FileManager.default.removeItem(at: from)
            try? FileManager.default.removeItem(at: to)
        }
        let file = from.appendingPathComponent("photo.png")
        try Data([1]).write(to: file)
        try Data([2]).write(to: to.appendingPathComponent("photo.png"))

        let moved = try #require(HookDownloads.move(file, to: to))

        #expect(moved.lastPathComponent == "photo 2.png")
        #expect(try Data(contentsOf: moved) == Data([1]))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func simultaneousNumberedWritesCommitDifferentPayloads() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("report.pdf")
        async let first = DownloadPlace.commit(Data("first".utf8), to: file, numbered: true, seconds: 2)
        async let second = DownloadPlace.commit(Data("second".utf8), to: file, numbered: true, seconds: 2)
        let files = try [await first, await second].map { try #require($0) }

        #expect(Set(files).count == 2)
        let contents = try files.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }
        #expect(Set(contents) == Set(["first", "second"]))
    }
}
