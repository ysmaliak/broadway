import Foundation
import Testing
import Synchronization
@testable import Search

struct DiskTests {
    @Test func anObsoleteWriteDoesNotEncode() {
        let file = Store.file("disk-coalesce-" + UUID().uuidString)
        let gate = DispatchSemaphore(value: 0)
        let ready = DispatchSemaphore(value: 0)
        let encodes = Mutex(0)
        defer { try? FileManager.default.removeItem(at: file) }

        Disk.write(file.deletingLastPathComponent().appendingPathComponent("disk-gate")) {
            ready.signal()
            gate.wait()
            return Data("gate".utf8)
        }
        ready.wait()
        for value in 0..<25 {
            Disk.write(file) {
                encodes.withLock { $0 += 1 }
                return Data(String(value).utf8)
            }
        }
        gate.signal()
        Disk.drain()

        #expect(encodes.withLock { $0 } == 1)
        #expect(String(data: (try? Data(contentsOf: file)) ?? Data(), encoding: .utf8) == "24")
    }

    @Test func aFailedWritePostsOneSanitizedNotification() throws {
        let parent = Store.file("disk-failure-" + UUID().uuidString)
        let file = parent.appendingPathComponent("payload.json")
        let notes = Mutex<[[String: String]]>([])
        let observer = NotificationCenter.default.addObserver(forName: Disk.writeFailed, object: nil, queue: nil) { note in
            guard let info = note.userInfo as? [String: String], info["file"] == file.lastPathComponent else { return }
            notes.withLock { $0.append(info) }
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            try? FileManager.default.removeItem(at: parent)
        }

        try FileManager.default.createDirectory(at: parent.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("file".utf8).write(to: parent)
        Disk.write(file) { Data("payload".utf8) }
        Disk.drain()

        let received = notes.withLock { $0 }
        #expect(received.count == 1)
        #expect(received.first?["file"] == "payload.json")
        #expect(received.first?["operation"] == "write")
        #expect(!(received.first?.values.contains { $0.contains("/") } ?? false))
    }
}
