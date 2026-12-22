import AppKit
import Security
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
final class PasswordPickTests {
    private var browser: Browser!

    init() {
        addTeardownBlock { self.tearDown() }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        browser = Browser(record: WindowRecord())
    }

    private func tearDown() {
        browser?.closeAll()
        browser = nil
    }

    private func kinds(afterPickingIn tab: Tab) async throws -> [String] {
        let log = KeychainLog([:], found: Data("pw-made-up-7".utf8) as CFData)
        tab.setAddressOptimistically(URL(string: "https://shop.example/login")!)
        browser.showRow([tab], active: tab.id)
        browser.testOffer(on: tab.id, site: "shop.example", age: 1)

        Keychain.$calls.withValue(log.keychain) {
            browser.choose(Kept(host: "shop.example", user: "ada"))
        }
        for _ in 0..<200 where !log.kinds.contains("copy") { try await Task.sleep(for: .milliseconds(20)) }
        for _ in 0..<25 where !log.kinds.contains("update") { try await Task.sleep(for: .milliseconds(20)) }

        return log.kinds
    }

    @Test func aPickInAnOrdinaryTabStampsTheKeptPasswordAsUsed() async throws {
        let kinds = try await kinds(afterPickingIn: Tab(shy: false, configuration: Web.configuration()))

        #expect(kinds == ["copy", "update"])
    }

    @Test func aPickInAPrivateTabWritesNothingToTheKeychain() async throws {
        let kinds = try await kinds(afterPickingIn: Tab(shy: true, configuration: Web.configuration(shy: true)))

        #expect(kinds == ["copy"])
    }
}
