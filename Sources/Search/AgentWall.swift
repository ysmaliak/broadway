import Foundation

@MainActor
enum AgentWall {
    @TaskLocal static var asked = false

    static func walled(_ link: AgentLink?) -> Bool {
        guard let link else { return false }
        return link.identity != nil || link.remote
    }

    static func walled(_ task: UUID?) -> Bool {
        asked || walled(task.flatMap { AgentLinks.shared.link($0) })
    }

    static func walled(_ request: [String: Any]) -> Bool {
        if PersonGive.remote(request) { return true }
        let said = request["agent"] as? [String: Any] ?? [:]
        guard let id = (said["id"] as? String)?.trimmingCharacters(in: .whitespaces), !id.isEmpty else { return false }
        return !id.lowercased().hasPrefix("session:")
    }

    static func walled(_ call: PersonCall) -> Bool {
        asked || walled(call.link) || walled(call.request)
    }

    static func owns(_ tab: Tab, _ link: UUID?) -> Bool {
        guard let link else { return false }
        return tab.agent && tab.agentTask == link
    }

    static let ownOnly = "You see only your own tabs, never the person's"
    static let ownHint = "broadway tabs lists yours, and broadway open URL opens one"
    static let noTab = "You have no tab. Open one with broadway open URL."
    static let closedOnly = "Recently closed tabs are the person's, so you can't see them"

    static func notYours(_ named: String) -> String { "Tab \(named) isn't one of yours" }

    static var listRefused: ToolOutcome { .failure(ownOnly, code: .refused, hint: ownHint) }

    static var listRefusal: PersonRefusal { PersonRefusal("refused", ownOnly, hint: ownHint) }

    static func tabRefusal(_ named: String) -> PersonRefusal {
        PersonRefusal("not_yours", notYours(named), hint: ownHint)
    }
}
