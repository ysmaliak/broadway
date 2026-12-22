import AppKit
import Foundation
import WebKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
final class SignInFillTests {
    private var holding: [NSObject] = []

    init() {
        addTeardownBlock { self.tearDown() }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
    }

    private func tearDown() {
        holding = []
    }

    private func page(_ form: String) async throws -> (web: WKWebView, heard: Heard) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let heard = Heard()
        configuration.userContentController.add(heard, contentWorld: Web.world, name: FormRelay.name)
        configuration.userContentController.addUserScript(
            WKUserScript(source: FormRelay.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Web.world))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 900), configuration: configuration)
        let loaded = Loaded()
        holding += [loaded, heard, web]
        web.navigationDelegate = loaded
        web.loadHTMLString("<!doctype html><html><body>\(form)</body></html>", baseURL: URL(string: "https://shop.example/login"))
        try await loaded.wait()
        return (web, heard)
    }

    private func call(_ web: WKWebView, _ body: String) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            web.callAsyncJavaScript(body, arguments: [:], in: nil, in: Web.world) { (result: Result<Any, Error>) in
                continuation.resume(with: result.map { $0 is NSNull ? nil : $0 })
            }
        }
    }

    private let plain = """
    <form onsubmit="return false">
      <input type="text" name="username" id="user">
      <input type="password" name="password" id="pass">
      <button type="submit">Sign in</button>
    </form>
    """

    private let trapped = """
    <form onsubmit="return false">
      <input type="text" name="username" id="user">
      <input type="text" name="website" id="trap" style="display:none">
      <input type="password" name="password" id="pass">
      <button type="submit">Sign in</button>
    </form>
    """

    private let carried = """
    <form onsubmit="return false">
      <input type="text" name="username" id="user" value="ada@example.com" style="display:none">
      <input type="password" name="password" id="pass">
      <button type="submit">Sign in</button>
    </form>
    """

    @Test func aPickReplacesAHalfTypedNameInTheBoxWithTheCaret() async throws {
        let (web, _) = try await page(plain)

        let name = try await call(web, """
        var user = document.getElementById('user');
        user.value = 'ad';
        user.focus();
        window.__officeForms.fill('ada@example.com', 'pw-made-up-3');
        return user.value;
        """) as? String

        #expect(name == "ada@example.com")
    }

    @Test func aNameAlreadyInItsBoxStaysWhenTheCaretIsElsewhere() async throws {
        let (web, _) = try await page(plain)

        let name = try await call(web, """
        var user = document.getElementById('user');
        user.value = 'grace@example.com';
        document.getElementById('pass').focus();
        window.__officeForms.fill('ada@example.com', 'pw-made-up-3');
        return user.value;
        """) as? String

        #expect(name == "grace@example.com")
    }

    @Test func theNameGoesIntoTheShownBoxAndNeverIntoAHiddenOne() async throws {
        let (web, _) = try await page(trapped)

        let values = try await call(web, """
        window.__officeForms.fill('ada@example.com', 'pw-made-up-3');
        return [document.getElementById('user').value, document.getElementById('trap').value, document.getElementById('pass').value];
        """) as? [String]

        #expect(values == ["ada@example.com", "", "pw-made-up-3"])
    }

    @Test func theRealNameBoxIsOfferedAccountsDespiteAHiddenBoxAfterIt() async throws {
        let (web, _) = try await page(trapped)

        let verdict = try await call(web, """
        var user = document.getElementById('user');
        user.focus();
        return window.__officeForms.verdict(user);
        """) as? [String: Any]

        #expect(verdict?["wide"] as? Bool == true)
        #expect(verdict?["name"] as? Bool == false)
    }

    @Test func aSentSignInCarriesTheNameFromTheShownBox() async throws {
        let (web, heard) = try await page(trapped)

        _ = try await call(web, """
        document.getElementById('user').value = 'ada@example.com';
        document.getElementById('pass').value = 'pw-made-up-3';
        document.querySelector('form').dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
        return true;
        """)
        for _ in 0..<100 where heard.sent == nil { try await Task.sleep(for: .milliseconds(10)) }

        #expect(heard.sent?["user"] as? String == "ada@example.com")
    }

    @Test func aHiddenBoxThatHoldsTheNameIsStillReadAsTheName() async throws {
        let (web, heard) = try await page(carried)

        _ = try await call(web, """
        document.getElementById('pass').value = 'pw-made-up-3';
        document.querySelector('form').dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
        return true;
        """)
        for _ in 0..<100 where heard.sent == nil { try await Task.sleep(for: .milliseconds(10)) }

        #expect(heard.sent?["user"] as? String == "ada@example.com")
    }

    private final class Heard: NSObject, WKScriptMessageHandler {
        private(set) var sent: [String: Any]?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], body["kind"] as? String == "submit" else { return }
            sent = body
        }
    }

    private final class Loaded: NSObject, WKNavigationDelegate {
        private var continuation: CheckedContinuation<Void, Error>?
        private var done = false

        func wait() async throws {
            if done { return }
            try await withCheckedThrowingContinuation { self.continuation = $0 }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url?.scheme == "about" || !done ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            done = true
            continuation?.resume()
            continuation = nil
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            done = true
            continuation?.resume(throwing: error)
            continuation = nil
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            done = true
            continuation?.resume(throwing: error)
            continuation = nil
        }
    }
}
