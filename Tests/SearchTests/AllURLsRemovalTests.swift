import AppKit
import WebKit
import Testing
@testable import Search

/// <all_urls>, once given, is held as *://*/* as well (Extensions.fence),
/// so giving it back must take both: permissions.remove reaches
/// "permissions.removeWebsites" for that (#675).
@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
struct AllURLsRemovalTests {
    private func fixture() async throws -> (URL, WKWebExtension) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("all-urls-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "All URLs", "version": "1",
            "host_permissions": ["https://www.figma.com/*"],
            "optional_permissions": ["scripting", "clipboardWrite", "pageCapture"],
            "optional_host_permissions": ["<all_urls>"],
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"))
        return (folder, try await WKWebExtension(resourceBaseURL: folder))
    }

    @Test func givingBackEveryWebsiteTakesBothPatternsAndKeepsNamedHosts() async throws {
        let (folder, ext) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = WKWebExtensionContext(for: ext)
        Extensions.grantSites(context)
        context.setPermissionStatus(.grantedExplicitly, for: try WKWebExtension.MatchPattern(string: "<all_urls>"))
        Extensions.fence(context)
        let site = URL(string: "https://example.com/")!
        #expect(context.hasAccess(to: site), "given: every website")
        #expect(context.grantedPermissionMatchPatterns.keys.contains { $0.string == "*://*/*" })

        // The shim answers only with a browser window to answer for.
        let browser = Browser(record: WindowRecord())
        Browsers.register(browser)
        defer { browser.closeAll() }
        let reply = try await ExtensionShims.answer(["api": "permissions.removeWebsites", "args": []],
                                                    from: context, owner: Extensions.shared) as? [String: Any]
        #expect((reply?["value"] as? Bool) == true, "\(String(describing: reply))")
        // fence() runs again after any grant: it must not bring it back.
        Extensions.fence(context)
        let left = Set(context.grantedPermissionMatchPatterns.keys.map(\.string))
        #expect(!left.contains("*://*/*"), "\(left)")
        #expect(!left.contains("<all_urls>"), "\(left)")
        #expect(!context.hasAccess(to: site), "given back: no website but those named")
        #expect(context.hasAccess(to: URL(string: "https://www.figma.com/file/x")!), "a named host stays: \(left)")
    }

    @Test func everyWebsiteAskedForOnceFencedIsHeld() async throws {
        let (folder, ext) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = WKWebExtensionContext(for: ext)
        Extensions.grantSites(context)
        Extensions.fence(context)
        let browser = Browser(record: WindowRecord())
        Browsers.register(browser)
        defer { browser.closeAll() }
        let previousAnswer = Extensions.shared.answerForTests
        Extensions.shared.answerForTests = true
        defer { Extensions.shared.answerForTests = previousAnswer }
        let reply = try await ExtensionShims.answer([
            "api": "permissions.ask", "args": [[], ["scripting", "clipboardWrite"], ["<all_urls>"], true],
        ], from: context, owner: Extensions.shared) as? [String: Any]
        #expect((reply?["value"] as? Bool) == true, "\(String(describing: reply))")
        let held = Set(context.grantedPermissionMatchPatterns.keys.map(\.string))
        #expect(held.contains("*://*/*"), "\(held)")
        #expect(context.hasAccess(to: URL(string: "https://example.com/")!), "\(held)")
        #expect(context.permissionStatus(for: .scripting) == .grantedExplicitly)
        #expect(context.permissionStatus(for: .clipboardWrite) == .grantedExplicitly)
        #expect(!context.hasAccess(to: URL(string: "\(Extensions.scheme)://abcdefghijklmnopabcdefghijklmnop/page.html")!))
    }

    @Test func oneSiteAskedForUnderEveryWebsiteIsAlreadyHeld() async throws {
        let (folder, ext) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = WKWebExtensionContext(for: ext)
        Extensions.grantSites(context)
        context.setPermissionStatus(.grantedExplicitly, for: try WKWebExtension.MatchPattern(string: "<all_urls>"))
        Extensions.fence(context)
        let browser = Browser(record: WindowRecord())
        Browsers.register(browser)
        defer { browser.closeAll() }
        let previousAnswer = Extensions.shared.answerForTests
        Extensions.shared.answerForTests = false
        defer { Extensions.shared.answerForTests = previousAnswer }
        let before = Extensions.shared.asked.count
        for site in ["https://example.com/*", "*://*.example.com/*", "https://example.com/docs/*", "<all_urls>"] {
            let reply = try await ExtensionShims.answer([
                "api": "permissions.ask", "args": [[], [], [site], false],
            ], from: context, owner: Extensions.shared) as? [String: Any]
            #expect((reply?["value"] as? Bool) == true, "\(site): \(String(describing: reply))")
        }
        #expect(Extensions.shared.asked.count == before)
    }

    @Test func sitesAskedForWithThePermissionsAlreadyHeldAskOnce() async throws {
        let (folder, ext) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = WKWebExtensionContext(for: ext)
        Extensions.grantSites(context)
        Extensions.fence(context)
        context.setPermissionStatus(.grantedExplicitly, for: .scripting)
        context.setPermissionStatus(.grantedExplicitly, for: .clipboardWrite)
        let browser = Browser(record: WindowRecord())
        Browsers.register(browser)
        defer { browser.closeAll() }
        let previousAnswer = Extensions.shared.answerForTests
        Extensions.shared.answerForTests = true
        defer { Extensions.shared.answerForTests = previousAnswer }
        let before = Extensions.shared.asked.count
        let reply = try await ExtensionShims.answer([
            "api": "permissions.ask", "args": [[], ["scripting", "clipboardWrite"], ["<all_urls>"], true],
        ], from: context, owner: Extensions.shared) as? [String: Any]
        #expect((reply?["value"] as? Bool) == true, "\(String(describing: reply))")
        #expect(Extensions.shared.asked.count == before + 1)
        #expect(context.grantedPermissionMatchPatterns.keys.contains { $0.string == "*://*/*" })
        #expect(context.hasAccess(to: URL(string: "https://example.com/")!))
    }
}
