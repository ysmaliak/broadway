import AppKit
import Security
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

    private func form(_ log: KeychainLog, press command: Selector, in box: (PasswordsAddForm) -> KitField) -> (form: PasswordsAddForm, closed: Bool) {
        var closed = false
        let form = PasswordsAddForm(browser: browser) { closed = true }
        form.site.text = "shop.example"
        form.user.text = "ada"
        form.password.text = "pw-made-up-10"
        let field = box(form)
        Keychain.$calls.withValue(log.keychain) {
            _ = field.control(field.field, textView: NSTextView(), doCommandBy: command)
        }
        return (form, closed)
    }

    @Test func returnInTheSiteBoxOfTheAddFormSaves() {
        let log = KeychainLog([:])

        let pressed = form(log, press: #selector(NSResponder.insertNewline(_:))) { $0.site }

        #expect(log.kinds.first == "update")
        #expect(log.call(0).query[kSecAttrServer as String] as? String == "shop.example")
        #expect(pressed.closed)
    }

    @Test func returnInTheUsernameBoxOfTheAddFormSaves() {
        let log = KeychainLog([:])

        let pressed = form(log, press: #selector(NSResponder.insertNewline(_:))) { $0.user }

        #expect(log.kinds.first == "update")
        #expect(pressed.closed)
    }

    @Test func theAddFormStaysWithWhatWasTypedWhenTheKeychainRefuses() {
        let log = KeychainLog(["update": [errSecAuthFailed]])

        let pressed = form(log, press: #selector(NSResponder.insertNewline(_:))) { $0.password }

        #expect(!pressed.closed)
        #expect(pressed.form.site.text == "shop.example")
        #expect(pressed.form.password.text == "pw-made-up-10")
        #expect(browser.announcement == "The keychain refused it")
    }

    @Test func escapeInABoxPutsTheAddFormAway() {
        let log = KeychainLog([:])

        let pressed = form(log, press: #selector(NSResponder.cancelOperation(_:))) { $0.user }

        #expect(log.kinds.isEmpty)
        #expect(pressed.closed)
    }

    private func shown(_ logins: [Kept]) -> PasswordsList {
        let list = PasswordsList(browser: browser)
        list.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        list.show([Browser.SiteRow(host: "shop.example", logins: logins)])
        return list
    }

    @Test func anAccountRowsMenuShowsCopiesAndRemovesWithoutThePointer() {
        let list = shown([Kept(host: "shop.example", user: "ada")])

        let menu = KitMenu.make(list.menuItems(for: list.sites[0].logins[0]))

        #expect(menu.items.map(\.title) == ["Show Password", "Copy Password", "Change Password on Site", "", "Remove Password…"])
    }

    @Test func anAccountRowsButtonsStayInTheTreeWithThePointerAway() {
        let cell = PasswordsAccountCell(account: PasswordsAccountItem(login: Kept(host: "shop.example", user: "ada")), copy: {}, forget: {})
        cell.frame = NSRect(x: 0, y: 0, width: 600, height: 30)

        cell.layout()

        let quick = cell.subviews.compactMap { $0 as? PasswordsQuick }
        #expect(quick.map(\.title).sorted() == ["Copy", "Remove…", "Show"])
        #expect(quick.allSatisfy { !$0.isHidden })
    }

    @Test func pressingASiteRowOpensIt() {
        let list = shown([Kept(host: "shop.example", user: "ada"), Kept(host: "shop.example", user: "grace")])
        let cell = PasswordsSiteCell(site: list.sites[0], open: false)
        list.addSubview(cell)

        let pressed = cell.accessibilityPerformPress()

        #expect(pressed)
        #expect(list.isItemExpanded(list.sites[0]))
    }
}
