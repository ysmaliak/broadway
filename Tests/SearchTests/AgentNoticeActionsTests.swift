import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .serialized, .timeLimit(.minutes(5)))
@MainActor
final class AgentNoticeActionsTests {
    private let seen = AgentLooking.looking

    init() {
        addTeardownBlock { self.tearDown() }
        AgentLooking.looking = { false }
    }

    private func tearDown() {
        for question in AgentDesk.shared.pending { AgentDesk.shared.take(question.id, .dropped) }
        AgentLooking.looking = seen
    }

    private func asking(_ kind: AgentQuestion.Kind) async -> (AgentQuestion, Task<AgentAnswer, Never>) {
        var question = AgentQuestion(kind: kind, title: "Send on shop.example?")
        question.task = UUID()
        let made = question
        let waiting = Task { await AgentDesk.shared.ask(made) }
        for _ in 0..<200 where !AgentDesk.shared.pending.contains(where: { $0.id == made.id }) { try? await Task.sleep(for: .milliseconds(5)) }
        return (question, waiting)
    }

    private func info(_ question: AgentQuestion) -> [AnyHashable: Any] {
        ["search.kind": "agent", "search.question": question.id.uuidString]
    }

    @Test func onlyLightApprovalsOfferApproveOnTheBanner() {
        let offered = AgentAct.allCases.filter { AgentNotice.category(AgentQuestion(kind: .approval($0), title: "")) == AgentNotice.approvable }
        let captcha = AgentNotice.category(AgentQuestion(kind: .stop(.captcha), title: ""))
        let passkey = AgentNotice.category(AgentQuestion(kind: .stop(.passkey), title: ""))
        let choice = AgentNotice.category(AgentQuestion(kind: .choice(["Work", "Personal"]), title: ""))
        let done = AgentNotice.category(AgentQuestion(kind: .choice(["Done"]), title: ""))

        #expect(offered == [.tab, .signIn, .address, .upload, .send, .delete])
        #expect([captcha, passkey, choice, done].allSatisfy { $0 == AgentNotice.deniable })
    }

    @Test func theCategoriesCarryApproveAfterUnlockAndDenyWithoutBringingBroadwayForward() throws {
        let categories = SiteNotifications.categories
        let approvable = try #require(categories.first { $0.identifier == AgentNotice.approvable })
        let deniable = try #require(categories.first { $0.identifier == AgentNotice.deniable })
        let approve = try #require(approvable.actions.first { $0.identifier == AgentNotice.approve })

        #expect(approvable.actions.map(\.identifier) == [AgentNotice.approve, AgentNotice.deny])
        #expect(deniable.actions.map(\.identifier) == [AgentNotice.deny])
        #expect(approve.options.contains(.authenticationRequired))
        #expect(approvable.actions.allSatisfy { !$0.options.contains(.foreground) })
        #expect(categories.contains { $0.identifier == "site" })
    }

    @Test func theNoticeIsPostedWithItsQuestionsCategory() throws {
        var send = AgentQuestion(kind: .approval(.send), title: "Send on shop.example?")
        send.site = "shop.example"
        var pay = AgentQuestion(kind: .approval(.pay), title: "Pay on shop.example?")
        pay.site = "shop.example"

        AgentNotice.tell(send)
        let first = try #require(SiteNotifications.shared.recorded.last)
        AgentNotice.tell(pay)
        let second = try #require(SiteNotifications.shared.recorded.last)

        #expect(first["category"] == AgentNotice.approvable)
        #expect(second["category"] == AgentNotice.deniable)
    }

    @Test func theBannerQuotesWhatTheQuestionIsAbout() throws {
        var send = AgentQuestion(kind: .approval(.send), title: "Send on shop.example?")
        send.quote = "Place order"
        var command = AgentQuestion(kind: .approval(.delete), title: "Run this broadway command?")
        command.quote = "broadway history clear"
        command.quoteLabel = "From Courier"

        AgentNotice.tell(send)
        let first = try #require(SiteNotifications.shared.recorded.last)
        AgentNotice.tell(command)
        let second = try #require(SiteNotifications.shared.recorded.last)

        #expect(first["body"] == "Send on shop.example?\nThe page says: Place order")
        #expect(second["body"] == "Run this broadway command?\nFrom Courier: broadway history clear")
    }

    @Test func approveAnswersYesOnceFromTheNotification() async {
        let (question, waiting) = await asking(.approval(.send))

        let took = AgentNotice.acted(AgentNotice.approve, info(question))
        let answer = await waiting.value

        #expect(took)
        #expect(answer == .yes)
        #expect(AgentDesk.shared.approver(of: question.id) == .notification)
        #expect(!AgentDesk.shared.pending.contains { $0.id == question.id })
    }

    @Test func denyAnswersNoFromTheNotification() async {
        let (question, waiting) = await asking(.approval(.delete))

        let took = AgentNotice.acted(AgentNotice.deny, info(question))
        let answer = await waiting.value

        #expect(took)
        #expect(answer == .no)
        #expect(AgentDesk.shared.approver(of: question.id) == .notification)
    }

    @Test func approveNeverAnswersAPaymentOrAChoiceButDenyDoes() async {
        let (pay, paying) = await asking(.approval(.pay))
        let (choice, choosing) = await asking(.choice(["Work", "Personal"]))

        let paid = AgentNotice.acted(AgentNotice.approve, info(pay))
        let chose = AgentNotice.acted(AgentNotice.approve, info(choice))
        let stillUp = AgentDesk.shared.pending.filter { [pay.id, choice.id].contains($0.id) }.count
        let denied = AgentNotice.acted(AgentNotice.deny, info(pay))
        let declined = AgentNotice.acted(AgentNotice.deny, info(choice))

        #expect(!paid)
        #expect(!chose)
        #expect(stillUp == 2)
        #expect(denied)
        #expect(declined)
        #expect(await paying.value == .no)
        #expect(await choosing.value == .no)
    }

    @Test func anActionOnAQuestionAlreadyAnsweredOrGoneDoesNothing() async {
        let (question, waiting) = await asking(.approval(.send))
        AgentDesk.shared.take(question.id, .no)
        let answer = await waiting.value
        let (other, later) = await asking(.approval(.send))

        let late = AgentNotice.acted(AgentNotice.approve, info(question))
        let unknown = AgentNotice.acted(AgentNotice.approve, ["search.kind": "agent", "search.question": UUID().uuidString])
        let site = AgentNotice.acted(AgentNotice.approve, ["search.kind": "page", "search.question": other.id.uuidString])
        let strange = AgentNotice.acted("agent.always", info(other))
        let stillUp = AgentDesk.shared.pending.contains { $0.id == other.id }
        AgentDesk.shared.take(other.id, .dropped)
        _ = await later.value

        #expect(answer == .no)
        #expect(AgentDesk.shared.approver(of: question.id) == .broadway)
        #expect(!late)
        #expect(!unknown)
        #expect(!site)
        #expect(!strange)
        #expect(stillUp)
    }
}
