import AppKit
import Security
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
final class SignInListTests {
    private var browser: Browser!
    private let spot = CGRect(x: 40, y: 120, width: 280, height: 30)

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

    private func page(_ address: String) throws -> Tab {
        browser.frontBlank()
        let tab = try #require(browser.active)
        tab.setAddressOptimistically(URL(string: address)!)
        return tab
    }

    private func keychain(holding user: String, for host: String) -> KeychainLog {
        KeychainLog([:], found: [[kSecAttrServer as String: host, kSecAttrAccount as String: user]] as CFArray)
    }

    @Test func passkeysArrivingKeepAThisHostOnlyListToThisHost() throws {
        let tab = try page("https://id.shop.example/login")
        let log = keychain(holding: "ada", for: "id.shop.example")

        Keychain.$calls.withValue(log.keychain) {
            tab.onField?(tab, spot, true, true, false)
            NotificationCenter.default.post(name: Passkeys.offeredChanged, object: tab.web)
        }

        #expect(log.kinds == ["copy", "copy"])
        #expect(log.call(1).query[kSecAttrServer as String] as? String == "id.shop.example")
        #expect(browser.suggesting?.wide == false)
    }

    @Test func anAccountKeptWithNoNameIsListedAsNoUsername() throws {
        let tab = try page("https://shop.example/login")
        let card = AccountCardView(browser: browser)

        card.asked = Browser.Suggesting(tab: tab.id, spot: spot, logins: [Kept(host: "shop.example", user: "")], host: "shop.example", clear: false)

        func rows(in view: NSView) -> [AccountRowView] { view.subviews.flatMap { ($0 as? AccountRowView).map { [$0] } ?? rows(in: $0) } }
        #expect(rows(in: card).map { $0.accessibilityLabel() } == ["No username"])
    }

    private func payPage() throws -> Tab {
        let tab = try page("https://shop.example/pay")
        let book = AutofillBook(keeper: MemoryKeeper())
        _ = book.save(card: CardSecret(number: "4242424242424242", expiry: CardExpiry(month: 12, year: 2029)!, holder: "Ada", securityCode: "737"))
        browser.forms = FormFill(book: book)
        browser.forms.browser = browser
        tab.focusedField = FormField(index: 1, autocomplete: "cc-number", count: 3)
        tab.onField?(tab, spot, false, false, true)
        return tab
    }

    @Test func aScrollFrameMovesTheListWithoutLookingTheBoxUpAgain() throws {
        let tab = try payPage()
        let hint = try #require(browser.suggesting?.formHint)
        let lower = spot.offsetBy(dx: 0, dy: 40)

        tab.focusedField = FormField(index: 9, name: "q", count: 1)
        tab.fieldMoved = true
        tab.onField?(tab, lower, false, false, true)

        #expect(browser.suggesting?.formHint == hint)
        #expect(browser.suggesting?.spot == lower)
    }

    @Test func aBoxThatChangedIsLookedUpAgain() throws {
        let tab = try payPage()
        try #require(browser.suggesting?.formHint != nil)

        tab.focusedField = FormField(index: 9, name: "q", count: 1)
        tab.fieldMoved = false
        tab.onField?(tab, spot.offsetBy(dx: 0, dy: 40), false, false, true)

        #expect(browser.suggesting == nil)
    }
}
