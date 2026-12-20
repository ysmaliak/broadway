import WebKit
import Testing
@testable import Search

@Suite(.sharedWorld)
@MainActor
struct ExtensionQuestionWordsTests {
    @Test func aQuestionAskedWhileRunningUsesTheSentencesOfTheInstallQuestion() {
        let detail = Extensions.abilities(named: ["tabs", "cookies"])

        #expect(detail == "It will be able to:\n• Read and change cookies\n• See your open tabs and their addresses")
    }

    @Test func permissionsBroadwayAnswersItselfReadAsSentencesToo() {
        let detail = Extensions.abilities(named: ["history", "downloads.open"])

        #expect(detail == "It will be able to:\n• Open files it downloads\n• Read and change your history")
    }

    @Test func twoPermissionsWithOneMeaningAreSaidOnce() {
        let detail = Extensions.abilities(named: ["declarativeNetRequest", "declarativeNetRequestWithHostAccess"])

        #expect(detail == "It will be able to:\n• Block or change requests pages make")
    }

    @Test func aPermissionWithNoSentenceKeepsItsNameWithoutDots() {
        #expect(Extensions.sentence(for: "system.storage") == "system storage")
    }

    @Test func aPermissionQuestionStatesItsScopeAndHowLongItLasts() throws {
        let site = try #require(try? WKWebExtension.MatchPattern(string: "https://example.com/*"))
        let detail = ExtensionRequest.detail(names: ["tabs"], sites: [site])

        #expect(detail.contains("Scope:"))
        #expect(detail.contains("Read and change what's on example.com"))
        #expect(detail.contains("See your open tabs and their addresses"))
        #expect(detail.contains("It applies across all browser spaces."))
        #expect(detail.contains("Duration: until you revoke it in Settings › Extensions or remove the extension."))
        #expect(detail.contains("Private windows stay off unless you allow them separately."))
    }
}
