import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
final class PasswordsListTests {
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

    @Test func twoItemsWithOneSiteNameAndPortAreListedWithoutATrap() {
        let list = PasswordsList(browser: browser)
        let twin = Kept(host: "shop.example", user: "ada")

        list.show([Browser.SiteRow(host: "shop.example", logins: [twin, twin])])
        list.show([Browser.SiteRow(host: "shop.example", logins: [twin, twin, Kept(host: "shop.example", user: "grace")])])

        #expect(list.sites.map(\.host) == ["shop.example"])
        #expect(list.sites[0].logins.count == 3)
        #expect(Set(list.sites[0].logins.map(ObjectIdentifier.init)).count == 3)
    }
}
