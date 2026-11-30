import Foundation
import Testing
@testable import Search

@Suite(.sharedWorld)
@MainActor
struct ExtensionInstalledTests {
    private func id() -> String { "installed-\(UUID().uuidString)" }

    @Test func aFreshInstallSaysInstallOnce() {
        let id = id()
        defer { ExtensionInstalled.forget(id) }
        ExtensionInstalled.fresh.insert(id)
        #expect(ExtensionInstalled.decide(id, version: "1.0", browser: "0.8") == ["reason": "install"])
        #expect(ExtensionInstalled.decide(id, version: "1.0", browser: "0.8") == nil)
    }

    @Test func oneInstalledBeforeIsRecordedWithoutAWord() {
        let id = id()
        defer { ExtensionInstalled.forget(id) }
        #expect(ExtensionInstalled.decide(id, version: "1.0", browser: "0.8") == nil)
        #expect(ExtensionInstalled.decide(id, version: "1.0", browser: "0.8") == nil)
    }

    @Test func aNewVersionSaysUpdateWithTheOldOne() {
        let id = id()
        defer { ExtensionInstalled.forget(id) }
        ExtensionInstalled.fresh.insert(id)
        _ = ExtensionInstalled.decide(id, version: "1.0", browser: "0.8")
        #expect(ExtensionInstalled.decide(id, version: "1.1", browser: "0.8") == ["reason": "update", "previousVersion": "1.0"])
        #expect(ExtensionInstalled.decide(id, version: "1.1", browser: "0.8") == nil)
    }

    @Test func aReloadSaysUpdateEvenAtTheSameVersion() {
        let id = id()
        defer { ExtensionInstalled.forget(id) }
        _ = ExtensionInstalled.decide(id, version: "1.0", browser: "0.8")
        ExtensionInstalled.reloaded.insert(id)
        #expect(ExtensionInstalled.decide(id, version: "1.0", browser: "0.8") == ["reason": "update", "previousVersion": "1.0"])
        #expect(ExtensionInstalled.decide(id, version: "1.0", browser: "0.8") == nil)
    }

    @Test func aNewBroadwaySaysChromeUpdateOnce() {
        let id = id()
        defer { ExtensionInstalled.forget(id) }
        _ = ExtensionInstalled.decide(id, version: "1.0", browser: "0.8")
        #expect(ExtensionInstalled.decide(id, version: "1.0", browser: "0.9") == ["reason": "chrome_update"])
        #expect(ExtensionInstalled.decide(id, version: "1.0", browser: "0.9") == nil)
    }

    @Test func removedAndAddedAgainIsAnInstall() {
        let id = id()
        defer { ExtensionInstalled.forget(id) }
        _ = ExtensionInstalled.decide(id, version: "1.0", browser: "0.8")
        ExtensionInstalled.forget(id)
        ExtensionInstalled.fresh.insert(id)
        #expect(ExtensionInstalled.decide(id, version: "1.0", browser: "0.8") == ["reason": "install"])
    }

    @Test func whatIsHeldIsTakenOnce() {
        let id = id()
        defer { ExtensionInstalled.forget(id) }
        ExtensionInstalled.hold(["reason": "install"], for: id)
        #expect(ExtensionInstalled.take(id) as? [String: String] == ["reason": "install"])
        #expect(ExtensionInstalled.take(id) is NSNull)
    }
}
