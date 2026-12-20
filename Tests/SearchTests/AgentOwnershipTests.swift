import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld)
@MainActor
struct AgentOwnershipTests {
    @Test func closingATabDropsItsRepeatedNoEffectState() {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = browser.makeTab()

        #expect(AgentNoEffect.note(who: "test-agent", tab: tab, did: "click", target: "e1", nothing: true) == 1)
        #expect(AgentNoEffect.note(who: "test-agent", tab: tab, did: "click", target: "e1", nothing: true) == 2)
        tab.close()
        #expect(AgentNoEffect.note(who: "test-agent", tab: tab, did: "click", target: "e1", nothing: true) == 1)
    }
}
