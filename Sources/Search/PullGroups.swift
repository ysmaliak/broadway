import Foundation

enum PullGroup: String, CaseIterable {
    case review, open, draft

    var name: String {
        switch self {
        case .review: return "To review"
        case .open: return "Open"
        case .draft: return "Draft"
        }
    }

    var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    var ownWord: String? {
        switch self {
        case .review: return PullList.reviewRequests.label
        case .open: return nil
        case .draft: return PullState.draft
        }
    }

    static let reviewLists: Set<PullList> = [.reviewRequests, .teamReviews, .changed]
    static let reviewLabels: Set<String> = Set(reviewLists.compactMap(\.label))

    static func of(_ item: LiveItem) -> PullGroup {
        let lists = item.on ?? item.list.map { [$0] } ?? []
        if lists.contains(where: reviewLists.contains) || item.label.map(reviewLabels.contains) == true { return .review }
        if item.draft == true || item.label == PullState.draft { return .draft }
        return .open
    }

    func spoken(_ count: Int) -> String {
        "\(name), \(count) pull request" + (count == 1 ? "" : "s")
    }
}

struct LiveStay: Equatable {
    var group: PullGroup?
}

@MainActor
enum PullGroups {
    static func arranged(_ items: [LiveItem]) -> [LiveItem] {
        let blocks = LiveOrder.blocks(items)
        return PullGroup.allCases.flatMap { group in
            blocks.filter { $0.first.map(PullGroup.of) == group }.flatMap { $0 }
        }
    }

    static func groups(_ tabs: [Tab]) -> [Tab.ID: PullGroup] {
        let runs = LiveStackRuns.tops(tabs.map(\.liveItem))
        var out: [Tab.ID: PullGroup] = [:]
        var last = PullGroup.open
        for (index, tab) in tabs.enumerated() {
            let lead = runs[index].map { tabs[$0] } ?? tab
            let group = held(tab) ?? held(lead) ?? (lead.liveItem ?? tab.liveItem).map(PullGroup.of) ?? last
            out[tab.id] = group
            last = group
        }
        return out
    }

    static func held(_ tab: Tab) -> PullGroup? {
        guard let group = tab.stay?.group, let key = tab.liveKey, LiveFolders.shared.turning(key) else { return nil }
        return group
    }

    static func sections(_ tabs: [Tab]) -> [(group: PullGroup, tabs: [Tab])] {
        let of = groups(tabs)
        return PullGroup.allCases.compactMap { group in
            let inside = tabs.filter { of[$0.id] == group }
            return inside.isEmpty ? nil : (group, inside)
        }
    }

    static func quieted(_ item: LiveItem, dropping word: String?) -> LiveItem {
        guard let word, item.label == word else { return item }
        var quiet = item
        quiet.label = nil
        return quiet
    }

    static func folded(_ group: TabGroup) -> Set<PullGroup> {
        Set(group.foldedStates.compactMap(PullGroup.init(rawValue:)))
    }

    static func toggled(_ folded: [String], _ group: PullGroup) -> [String] {
        let now = Set(folded.compactMap(PullGroup.init(rawValue:)))
        let next = now.contains(group) ? now.subtracting([group]) : now.union([group])
        return PullGroup.allCases.filter(next.contains).map(\.rawValue)
    }
}

extension LiveFolder {
    var groupsByStatus: Bool { source.pullLists != nil && byStatus != false }
}

extension Browser {
    static func groupsByStatus(_ group: TabGroup) -> Bool {
        group.live && LiveFolders.shared.folder(group.id)?.groupsByStatus == true
    }

    static func unfoldedStates(_ tabs: [Tab], in group: TabGroup, grouped: Bool, front: Tab.ID?) -> [Tab] {
        guard grouped, group.live, !group.foldedStates.isEmpty else { return tabs }
        let folded = PullGroups.folded(group)
        guard !folded.isEmpty else { return tabs }
        let of = PullGroups.groups(tabs)
        return tabs.filter { tab in
            guard let state = of[tab.id], folded.contains(state) else { return true }
            return tab.id == front
        }
    }

    static func statusSections(_ drawn: [Tab], in group: TabGroup, grouped: Bool) -> [(group: PullGroup, tabs: [Tab])]? {
        guard grouped, group.live, !group.collapsed else { return nil }
        let sections = PullGroups.sections(drawn)
        return sections.isEmpty ? nil : sections
    }

    func toggleState(_ state: PullGroup, in id: UUID) {
        guard let index = tabGroups.firstIndex(where: { $0.id == id }) else { return }
        let kept = PullGroups.toggled(tabGroups[index].foldedStates, state)
        KitChange.eased { tabGroups[index].foldedStates = kept }
        writeSession(now: true)
    }

    func stateFolded(_ tab: Tab) -> Bool {
        guard let id = tab.groupID, let group = tabGroups.first(where: { $0.id == id }), Self.groupsByStatus(group),
              !group.foldedStates.isEmpty else { return false }
        let of = PullGroups.groups(drawnTabs(in: group))
        return of[tab.id].map(PullGroups.folded(group).contains) == true
    }
}
