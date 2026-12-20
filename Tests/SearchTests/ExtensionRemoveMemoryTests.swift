import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
struct ExtensionRemoveMemoryTests {
    @Test func removingAnExtensionForgetsWhatWasHeldForItInMemory() {
        let id = "removememory\(UUID().uuidString.prefix(8).lowercased())"
        let other = "removememory\(UUID().uuidString.prefix(8).lowercased())"
        let now = Date()
        Extensions.clicked[id] = now
        Extensions.pressed[id] = now
        Extensions.touched[id] = now
        ExtensionShims.popups[id] = ["*": "popup.html"]
        ExtensionShims.ownDownloads[id] = ["/tmp/example.pdf"]
        ExtensionShims.panelPath[id] = "panel.html"
        ExtensionShims.panelOnClick.insert(id)
        let url = URL(string: "https://example.com/report.pdf")!
        let asked = NSObject(), kept = NSObject()
        ExtensionShims.bind(asked, extensionID: id, number: 1, name: "one.pdf", url: url)
        ExtensionShims.bind(kept, extensionID: other, number: 2, name: "two.pdf", url: url)
        #expect(ExtensionShims.intent(for: asked)?.name == "one.pdf")
        #expect(ExtensionShims.intent(for: kept)?.name == "two.pdf")
        defer {
            _ = ExtensionShims.takeIntent(for: kept)
            Extensions.clicked[other] = nil
        }
        Extensions.clicked[other] = now
        Extensions.shared.remove(id)
        #expect(Extensions.clicked[id] == nil)
        #expect(Extensions.pressed[id] == nil)
        #expect(Extensions.touched[id] == nil)
        #expect(ExtensionShims.popups[id] == nil)
        #expect(ExtensionShims.ownDownloads[id] == nil)
        #expect(ExtensionShims.panelPath[id] == nil)
        #expect(!ExtensionShims.panelOnClick.contains(id))
        #expect(ExtensionShims.intent(for: asked) == nil)
        #expect(ExtensionShims.intent(for: kept)?.extensionID == other)
        #expect(ExtensionShims.takeIntent(for: kept)?.number == 2)
        #expect(ExtensionShims.intent(for: kept) == nil)
        #expect(Extensions.clicked[other] == now)
    }
}
