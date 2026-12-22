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

    @Test func anUpdateThatWantsMoreAccessAsksToUpdateNotToAdd() {
        let words = Extensions.words(for: .updating, name: "Notes", wants: ["Read and change your history"])

        #expect(words.title == "Update “Notes”?")
        #expect(words.yes == "Update")
        #expect(words.no == "Keep Old Version")
        #expect(words.detail.hasPrefix("The new version asks for more access than the one you have.\n\nScope:\nIt will be able to:\n• Read and change your history"))
    }

    @Test func aReloadThatWantsMoreAccessAsksToReload() {
        let words = Extensions.words(for: .reloading, name: "Notes", wants: [])

        #expect(words.title == "Reload “Notes”?")
        #expect(words.yes == "Reload")
        #expect(words.no == "Cancel")
        #expect(words.detail.hasPrefix("The new version asks for more access than the one you have.\n\nScope:\nIt doesn't ask for anything special"))
    }

    @Test func aNewExtensionIsStillAskedAboutAsAnAddition() {
        let words = Extensions.words(for: .adding, name: "Notes", wants: [])

        #expect(words.title == "Add “Notes” to Broadway?")
        #expect(words.yes == "Add Extension")
        #expect(words.no == "Cancel")
        #expect(words.detail.hasPrefix("Scope:\n"))
    }
}
