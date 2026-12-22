import Darwin
import Foundation
import Testing
@testable import BroadwayCLI

private final class StatusPeer {
    let path: String
    private let serving: Bool
    private var fd: Int32 = -1
    private let lock = NSLock()
    private var heard: [String] = []

    init(path: String, serving: Bool) {
        self.path = path
        self.serving = serving
    }

    var ops: [String] {
        lock.lock()
        defer { lock.unlock() }
        return heard
    }

    func start() {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        _ = UnixAddress.call(fd, path) { Darwin.bind($0, $1, $2) }
        listen(fd, 8)
        let server = fd
        Thread { [self] in
            while true {
                let client = accept(server, nil, nil)
                if client < 0 { return }
                Thread { self.serve(client) }.start()
            }
        }.start()
    }

    func stop() {
        shutdown(fd, SHUT_RDWR)
        close(fd)
        unlink(path)
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while !buffer.contains(0x0A) {
            let count = read(client, &chunk, chunk.count)
            if count <= 0 { return }
            buffer.append(contentsOf: chunk[0..<count])
        }
        guard let object = (try? JSONSerialization.jsonObject(with: buffer)) as? [String: Any], let op = object["op"] as? String else { return }
        lock.lock()
        heard.append(op)
        lock.unlock()
        let reply: [String: Any] = op == "quit" ? ["ok": true, "data": ["quit": true]] : ["ok": true, "version": "1", "serving": serving]
        guard var data = try? JSONSerialization.data(withJSONObject: reply) else { return }
        data.append(0x0A)
        data.withUnsafeBytes { _ = write(client, $0.baseAddress, $0.count) }
    }
}

@Suite(.timeLimit(.minutes(5)))
struct EdgeCommandTests {
    private func context(_ words: [String], socket: String = "/nonexistent/broadway.sock") throws -> Context {
        let (globals, _) = try Globals.extract(words, environment: [:])
        let place = Place(socket: socket, wakes: false, world: nil, bundle: nil, named: false)
        return Context(globals: globals, console: Console(json: true, quiet: true, noColor: true, environment: [:]), place: place, environment: [:], binary: "/nonexistent/broadway")
    }

    private func failure(_ words: [String]) throws -> Failure? {
        do { _ = try BroadwayCommand.route(words, context: try context(words)) } catch let failure as Failure { return failure }
        return nil
    }

    @Test func anUnknownCommandWithWordsAfterItAnswersLikeAnyUnknownCommand() throws {
        let alone = try #require(try failure(["zzzz"]))
        let browse = try #require(try failure(["browse", "https://example.com"]))
        let typo = try #require(try failure(["clikc", "@e3"]))

        #expect(browse.code == alone.code)
        #expect(browse.exit == alone.exit)
        #expect(browse.message.hasPrefix("Unknown command browse"))
        #expect(browse.message.contains("open"))
        #expect(typo.code == alone.code)
        #expect(typo.message.hasPrefix("Unknown command clikc"))
        #expect(try failure(["book a flight to Lisbon"])?.code == "no_tasks")
        #expect(try failure(["tasks", "list"])?.code == "no_tasks")
    }

    @Test func doctorCallsReadsTheCountAndFailuresStaysAHiddenAlias() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("edge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let socket = folder.appendingPathComponent("broadway.sock").path
        var tally = CallTally()
        tally.add("click", failed: "not_found")
        try tally.data.write(to: CallTally.file(socket: socket))
        let doctor = try #require(Builtins.find("doctor"))

        let calls = try doctor.run(try context(["doctor", "--calls"], socket: socket), ["--calls"])
        let alias = try doctor.run(try context(["doctor", "--failures"], socket: socket), ["--failures"])
        var extra: Failure?
        do { _ = try doctor.run(try context(["doctor"], socket: socket), ["--calls", "now"]) } catch let failure as Failure { extra = failure }

        #expect(calls == .done)
        #expect(alias == .done)
        #expect(extra?.code == "usage")
        #expect(extra?.message.contains("--calls") == true)
        #expect(doctor.usage.contains("--calls"))
        #expect(!doctor.usage.contains("--failures"))
        #expect(doctor.details.contains("--calls"))
        #expect(!doctor.details.contains("--failures"))
        #expect(doctor.examples.contains("broadway doctor --calls"))
        #expect(!doctor.examples.contains("broadway doctor --failures"))
    }

    private func stopping(serving: Bool) throws -> [String] {
        let folder = "/tmp/bw-" + UUID().uuidString.prefix(8).lowercased()
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let peer = StatusPeer(path: folder + "/broadway.sock", serving: serving)
        peer.start()
        defer { peer.stop() }
        let serve = try #require(Builtins.find("serve"))

        let ended = try serve.run(try context(["serve", "--stop"], socket: peer.path), ["--stop"])

        #expect(ended == .done)
        return peer.ops
    }

    @Test func serveStopLeavesABroadwayThatNobodyServesRunning() throws {
        #expect(try stopping(serving: false) == ["status"])
    }

    @Test func serveStopQuitsABroadwayThatIsBeingServed() throws {
        #expect(try stopping(serving: true) == ["status", "quit"])
    }

    @Test func serveStopWithNoBroadwayRunningIsDone() throws {
        let serve = try #require(Builtins.find("serve"))

        #expect(try serve.run(try context(["serve", "--stop"]), ["--stop"]) == .done)
    }
}
