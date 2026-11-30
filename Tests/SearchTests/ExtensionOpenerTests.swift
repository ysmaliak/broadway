import WebKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
struct ExtensionOpenerTests {
    private let base = URL(string: "chrome-extension://abcdefghijklmnopabcdefghijklmnop/")!

    private func pinned() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.perform(NSSelectorFromString("_setRequiredWebExtensionBaseURL:"), with: base)
        let mode = NSSelectorFromString("_setContentSecurityPolicyModeForExtension:")
        typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
        unsafeBitCast(configuration.method(for: mode), to: Setter.self)(configuration, mode, 2)
        return configuration
    }

    private func policy(_ configuration: WKWebViewConfiguration) -> UInt {
        let read = NSSelectorFromString("_contentSecurityPolicyModeForExtension")
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt
        return unsafeBitCast(configuration.method(for: read), to: Getter.self)(configuration, read)
    }

    private func required(_ configuration: WKWebViewConfiguration) -> URL? {
        configuration.perform(NSSelectorFromString("_requiredWebExtensionBaseURL"))?.takeUnretainedValue() as? URL
    }

    @Test func aWebsiteFromAnExtensionPageIsLetGo() {
        let configuration = pinned()
        #expect(required(configuration) == base)
        #expect(policy(configuration) == 2)
        ExtensionOpener.release(configuration, toward: URL(string: "https://example.com/signin"))
        #expect(required(configuration) == nil)
        #expect(policy(configuration) == 0)
        #expect(policy(WKWebViewConfiguration()) == 0)
    }

    @Test func aBlankWindowIsLetGo() {
        let configuration = pinned()
        ExtensionOpener.release(configuration, toward: nil)
        #expect(required(configuration) == nil)
    }

    @Test func theExtensionsOwnPageKeepsItsBase() {
        let configuration = pinned()
        ExtensionOpener.release(configuration, toward: base.appendingPathComponent("signin.html"))
        #expect(required(configuration) == base)
        #expect(policy(configuration) == 2)
    }

    @Test func anotherExtensionsPageIsNotItsOwn() {
        let other = URL(string: "chrome-extension://ponmlkjihgfedcbaponmlkjihgfedcba/page.html")!
        #expect(!ExtensionOpener.own(other, base: base))
        #expect(ExtensionOpener.own(base.appendingPathComponent("a.html"), base: base))
    }

    @Test func aPageWithNoExtensionBaseIsLeftAlone() {
        let configuration = WKWebViewConfiguration()
        ExtensionOpener.release(configuration, toward: URL(string: "https://example.com/"))
        #expect(required(configuration) == nil)
    }
}
