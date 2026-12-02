import AppKit
import Foundation
import WebKit

@MainActor
enum BenchFileChoice {
    static func run(_ action: String, _ values: [String], _ browser: Browser, _ answer: @escaping ([String: Any]) -> Void) {
        guard Store.testing else { return answer(["error": "filebox only works on a --test run"]) }
        switch action {
        case "enable": Store.settings.set(true, forKey: "filebox.probe")
        case "cancel": browser.fileChoice?.cancel()
        case "submit":
            let accepted = browser.fileChoice?.submit(values.map { URL(fileURLWithPath: $0) }) ?? false
            return answer(["accepted": accepted, "pending": browser.fileChoice.map { !$0.reply.finished } ?? false])
        case "peek-eval":
            guard let web = browser.peekTab?.built, let js = values.first else { return answer(["error": "peek-eval needs a peek and script"]) }
            web.evaluateJavaScript(js) { value, error in
                if let error { answer(["error": error.localizedDescription]) }
                else { answer(["value": value ?? NSNull()]) }
            }
            return
        case "state": break
        default: return answer(["error": "unknown filebox action"])
        }
        guard let choice = browser.fileChoice else { return answer(["pending": false]) }
        answer(["pending": !choice.reply.finished, "tab": choice.tabID.uuidString.lowercased(), "ready": choice.ready,
                "accept": choice.rules.accept, "multiple": choice.rules.multiple, "directories": choice.rules.directories,
                "host": choice.host])
    }
}
