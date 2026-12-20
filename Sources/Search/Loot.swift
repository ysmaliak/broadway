import Foundation
import AppKit
import Observation

// What you have kept. Downloads work already; this is only the memory of them,
// so a file you fetched an hour ago is one click from the Finder rather than a
// hunt through a folder.

struct Keep: Codable, Identifiable, Equatable {
    var name: String
    var from: String
    var path: String
    var date: Date
    var number: Int? = nil
    var space: String? = nil
    var held: Bool? = nil
    var downloadID: UUID? = nil
    var spaceID: UUID? = nil

    var id: String { path }
    var stableDownloadKey: String { downloadID?.uuidString ?? number.map { "number:\($0)" } ?? path }

    var url: URL { URL(fileURLWithPath: path) }
    var stillThere: Bool { FileManager.default.fileExists(atPath: path) }
}

@MainActor
@Observable
final class Loot {
    private(set) var kept: [Keep] = []
    private(set) var clearedAt: Date

    static let recentRoom = 6

    private let file: URL

    private struct Removal {
        let key: String
        let reason: String
    }
    private var removals: [Removal] = []
    private struct FileCheck {
        let present: Bool
        let at: Date
    }
    private var fileChecks: [String: FileCheck] = [:]
    private var fileChecksInFlight: [String: UUID] = [:]

    init(file: URL = Store.file("downloads.json")) {
        self.file = file
        clearedAt = Store.settings.object(forKey: "downloads.cleared") as? Date ?? .distantPast
        load()
        if Store.settings.object(forKey: "downloads.cleared") == nil, let newest = kept.first {
            clearedAt = newest.date
        }
    }

    var recent: [Keep] {
        Array(kept.filter { $0.date > clearedAt }.prefix(Self.recentRoom))
    }

    func clearRecent(at date: Date = Date()) {
        clearedAt = date
        Store.settings.set(date, forKey: "downloads.cleared")
    }

    private var promised: [String: Int] = [:]
    private var promisedDownloads: [String: UUID] = [:]

    func nextNumber() -> Int {
        let number = Store.settings.integer(forKey: "downloads.lastNumber") + 1
        Store.settings.set(number, forKey: "downloads.lastNumber")
        return number
    }

    func promise(_ number: Int, for path: String) {
        promised[path] = number
    }

    func promise(downloadID: UUID, for path: String) {
        promisedDownloads[path] = downloadID
    }

    func kept(number: Int) -> Keep? {
        kept.first { $0.number == number }
    }

    func add(_ keep: Keep) {
        var keep = keep
        keep.number = promised.removeValue(forKey: keep.path) ?? keep.number ?? nextNumber()
        keep.downloadID = promisedDownloads.removeValue(forKey: keep.path) ?? keep.downloadID
        fileChecks[keep.stableDownloadKey] = nil
        fileChecksInFlight[keep.stableDownloadKey] = nil
        let replaced = kept.filter { $0.path == keep.path }
        replaced.forEach {
            rememberRemoval($0, reason: "replaced")
            clearFileStatus($0)
        }
        kept.removeAll { $0.path == keep.path }
        kept.insert(keep, at: 0)
        if kept.count > 500 {
            let evicted = kept.suffix(kept.count - 500)
            evicted.forEach {
                rememberRemoval($0, reason: "evicted")
                clearFileStatus($0)
            }
            kept.removeLast(kept.count - 500)
        }
        save()
    }

    func restore(_ keep: Keep) {
        var keep = keep
        if keep.number == nil { keep.number = nextNumber() }
        fileChecks[keep.stableDownloadKey] = nil
        fileChecksInFlight[keep.stableDownloadKey] = nil
        let replaced = kept.filter { $0.path == keep.path }
        replaced.forEach {
            rememberRemoval($0, reason: "replaced")
            clearFileStatus($0)
        }
        kept.removeAll { $0.path == keep.path }
        let at = kept.firstIndex { $0.date <= keep.date } ?? kept.endIndex
        kept.insert(keep, at: at)
        save()
    }

    func move(_ keep: Keep, to file: URL) {
        guard let index = kept.firstIndex(where: { $0.id == keep.id }) else { return }
        var moved = kept[index]
        moved.path = file.path
        moved.name = file.lastPathComponent
        if moved.held == true { moved.held = false }
        kept[index] = moved
        fileChecks[moved.stableDownloadKey] = nil
        fileChecksInFlight[moved.stableDownloadKey] = nil
        save()
    }

    func forget(_ keep: Keep) {
        kept.filter { $0.id == keep.id }.forEach { rememberRemoval($0, reason: "forgotten") }
        kept.filter { $0.id == keep.id }.forEach(clearFileStatus)
        kept.removeAll { $0.id == keep.id }
        save()
    }

    /// Only the list is emptied. Files you asked for are yours, and deleting
    /// them is the Finder's business, not a browser's.
    func forgetAll() {
        kept.forEach { rememberRemoval($0, reason: "forgotten") }
        kept = []
        fileChecks = [:]
        fileChecksInFlight = [:]
        save()
    }

    func downloadStatus(_ keep: Keep, now: Date = Date()) -> String {
        let key = keep.stableDownloadKey
        if let check = fileChecks[key], now.timeIntervalSince(check.at) < 30 {
            return check.present ? "done" : "missing"
        }
        if fileChecksInFlight[key] == nil {
            let token = UUID()
            fileChecksInFlight[key] = token
            let path = keep.path
            Task { @MainActor [weak self] in
                let present = await Task.detached(priority: .utility) {
                    FileManager.default.fileExists(atPath: path)
                }.value
                guard let self, self.fileChecksInFlight[key] == token else { return }
                self.fileChecks[key] = FileCheck(present: present, at: Date())
                self.fileChecksInFlight[key] = nil
            }
        }
        return fileChecks[key]?.present == false ? "missing" : "done"
    }

    func removalReason(for stableKey: String) -> String? {
        removals.last { $0.key == stableKey }?.reason
    }

    private func rememberRemoval(_ keep: Keep, reason: String) {
        removals.append(Removal(key: keep.stableDownloadKey, reason: reason))
        if removals.count > 512 { removals.removeFirst(removals.count - 512) }
    }

    private func clearFileStatus(_ keep: Keep) {
        fileChecks[keep.stableDownloadKey] = nil
        fileChecksInFlight[keep.stableDownloadKey] = nil
    }

    static var benchAsked: [String] = []

    func reveal(_ keep: Keep) {
        if Store.testing {
            Self.benchAsked.append("reveal " + keep.name)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([keep.url])
    }

    func open(_ keep: Keep) {
        if Store.testing {
            Self.benchAsked.append("open " + keep.name)
            return
        }
        NSWorkspace.shared.open(keep.url)
    }

    private func load() {
        guard let data = try? Data(contentsOf: file) else { return }
        guard let list = try? JSONDecoder().decode([Keep].self, from: data) else {
            Store.quarantine(file)
            return
        }
        kept = list
        guard kept.contains(where: { $0.number == nil }) else { return }
        for index in kept.indices.reversed() where kept[index].number == nil {
            kept[index].number = nextNumber()
        }
        save()
    }

    private func save() {
        let snapshot = kept
        // One after another, the newest last (see Disk).
        Disk.write(file) { try? JSONEncoder().encode(snapshot) }
    }
}
