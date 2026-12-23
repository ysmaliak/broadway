import AppKit

extension Browser {
    var pickableTabs: [Tab] {
        selectableTabs.filter { $0.pin == nil && !$0.bench }
    }

    var keyTabs: [Tab] {
        let picked = pickedTabs
        if !picked.isEmpty { return picked }
        return active.map { [$0] } ?? []
    }

    func menuTabs(for tab: Tab) -> [Tab] {
        guard selectedTabIDs.contains(tab.id) else { return [tab] }
        let picked = pickedTabs
        return picked.count > 1 ? picked : [tab]
    }

    func links(of chosen: [Tab]) -> [LinkCopy.Link] {
        chosen.compactMap { tab in tab.address.map { LinkCopy.Link(tab.label, $0) } }
    }

    func copyLinks(_ style: LinkCopy.Style, of chosen: [Tab]? = nil, quietly: Bool = false) {
        let found = links(of: chosen ?? keyTabs)
        guard LinkCopy.copy(found, as: style, to: LinkCopy.board) else { return }
        let said = LinkCopy.announcement(found.count, as: style)
        if quietly { speak(said) } else { announce(said) }
    }

    func copyPage(_ style: LinkCopy.Style) {
        copyLinks(style, of: active.map { [$0] } ?? [])
    }

    func copyFolderLinks(_ id: UUID, as style: LinkCopy.Style) {
        copyLinks(style, of: folderTabs(id))
    }

    func movable(toSpace tab: Tab) -> Bool {
        tabs.contains { $0.id == tab.id } && !tab.bench && !tab.everywhere
            && tab.address.flatMap({ Browser.extensionHost(of: $0) }) == nil
    }

    func sendToSpace(index: Int) {
        guard showsSpaces, spaces.indices.contains(index) else { return }
        let space = spaces[index]
        guard space.id != spaceID else { return announce("Already in \(space.name)") }
        move(keyTabs, toSpace: space.id)
    }

    func wholePairs(_ chosen: [Tab]) -> [Tab] {
        let ids = Set(chosen.flatMap { tab in split(for: tab)?.tabs ?? [tab.id] })
        return tabs.filter { ids.contains($0.id) }
    }

    func move(_ chosen: [Tab], toSpace target: UUID, then: (() -> Void)? = nil) {
        guard showsSpaces, target != spaceID,
              let destination = spaces.first(where: { $0.id == target }) else { return }
        let whole = wholePairs(chosen)
        let refused = Set(whole.filter { !movable(toSpace: $0) }.flatMap { tab in split(for: tab)?.tabs ?? [tab.id] })
        let movers = whole.filter { !refused.contains($0.id) }
        guard !movers.isEmpty else { return }
        if movers.count == 1 { return move(movers[0], toSpace: target, then: then) }
        if let pair = split(for: movers[0]), movers.count == pair.tabs.count, movers.allSatisfy({ pair.contains($0.id) }) {
            return move(pair: pair, toSpace: target, then: then)
        }
        let from = spaceID
        let complete: () -> Void = { [weak self] in
            guard let self, self.spaceID == from else { return }
            let still = movers.filter { tab in self.tabs.contains { $0.id == tab.id } }
            self.finishMoves(still, to: destination)
            then?()
        }
        let store = Spaces.store(for: target)
        let asking = movers.filter { !$0.shy && $0.store !== store }
        guard !asking.isEmpty else { return complete() }
        var unsaved = false
        let asked = DispatchGroup()
        for tab in asking {
            asked.enter()
            tab.unsaved { if $0 { unsaved = true }; asked.leave() }
        }
        asked.notify(queue: .main) {
            guard unsaved else { return complete() }
            Ask.sure(
                "Move \(movers.count) tabs?",
                detail: "A page among them has unsaved form entries. They will reopen in “\(destination.name)” with that space's accounts, so the entries may be lost.",
                confirm: "Move",
                then: {
                    for tab in movers { tab.leaveSettled = true }
                    complete()
                }
            )
        }
    }

    private func finishMoves(_ movers: [Tab], to destination: Space) {
        guard !movers.isEmpty else { return }
        let mark = beginStep("Move to Space", carrying: movers.map(\.id), to: destination.id)
        defer { endStep(mark) }
        var pairs: [TabSplit] = []
        for tab in movers {
            if let pair = split(for: tab), !pairs.contains(where: { $0.id == pair.id }) { pairs.append(pair) }
        }
        clearTabSelection()
        let ids = Set(movers.map(\.id))
        if let here = active, ids.contains(here.id), let next = successor(of: here, without: ids) {
            select(next, floatPrevious: false)
        }
        var moved = 0
        var arrived: Tab?
        holdingLoneFolders {
            for tab in movers where finishMove(tab, toSpace: destination.id, quietly: true) {
                moved += 1
                if arrived == nil, LinkArrivals.arrived[tab.id] != nil { arrived = tab }
            }
        }
        guard moved > 0 else { return }
        for pair in pairs where !tabs.contains(where: { pair.contains($0.id) }) { keepPair(pair, in: destination.id) }
        writeSession(now: true)
        if let row = parked[destination.id] { writeSession(now: true, space: destination.id, row: row) }
        announce(moved == 1 ? "Moved to \(destination.name)" : "Moved \(moved) tabs to \(destination.name)")
        if let arrived { LinkArrivals.moved(arrived, to: destination.id, in: self) }
    }

    func moveToNewWindow(_ tab: Tab, into target: Browser? = nil) {
        guard tab.pin == nil, !tab.bench, tabs.count > wholePairs([tab]).count else { return }
        moveToWindow(pairOf: tab, target)
    }

    func moveToWindow(_ chosen: [Tab], _ target: Browser?, at point: NSPoint? = nil) {
        let movers = wholePairs(chosen).filter { $0.pin == nil && !$0.bench }
        guard let first = movers.first else { return }
        if let pair = split(for: first), movers.allSatisfy({ pair.contains($0.id) }) { return moveToWindow(pairOf: first, target, at: point) }
        guard movers.count > 1 else { return moveToWindow(first, target, at: point) }
        guard target?.isPopup != true, (target?.isPrivate ?? isPrivate) == isPrivate, target !== self,
              target != nil || tabs.count > movers.count || movers.contains(where: { !$0.isBlank })
        else { return }
        let destination = target ?? Browser(record: WindowRecord(space: spaceID), privateStore: privateStore)
        let ids = Set(movers.map(\.id))
        if let here = active, ids.contains(here.id), let next = successor(of: here, without: ids) {
            select(next, floatPrevious: false)
        }
        var gone: Set<Tab.ID> = []
        var last: Tab?
        for tab in movers where !gone.contains(tab.id) {
            let halves = split(for: tab).map { pair in pair.tabs.compactMap { id in movers.first { $0.id == id } } } ?? []
            let pair = split(for: tab).flatMap { halves.count == $0.tabs.count ? $0 : nil }
            let unit = pair == nil ? [tab] : halves
            for each in unit {
                detach(each)
                gone.insert(each.id)
            }
            if let last {
                destination.take(unit, after: last, pair: pair)
            } else if let pair {
                destination.receive(pair: pair, unit)
            } else {
                destination.receive(tab)
            }
            last = unit.last
        }
        handQuestions(of: movers, to: destination)
        if target == nil {
            Browsers.open(destination, frame: point.map { TearOff.newWindow(at: $0, leaving: window) })
        } else {
            destination.window?.makeKeyAndOrderFront(nil)
        }
    }

    func togglePin(_ chosen: [Tab], like tab: Tab) {
        let mark = beginStep(chosen.count > 1 ? (tab.pin == nil ? "Pin \(chosen.count) Tabs" : "Unpin \(chosen.count) Tabs") : (tab.pin == nil ? "Pin Tab" : "Unpin Tab"))
        defer { endStep(mark) }
        if tab.pin == nil {
            for each in chosen where each.pin == nil && each.isWeb && !each.shy { pin(each) }
        } else {
            for each in chosen.reversed() where each.pin != nil { unpin(each) }
        }
    }

    func duplicate(_ chosen: [Tab]) {
        let pages = chosen.filter(\.isWeb)
        if pages.count == 1, let only = pages.first {
            if only.id != activeID { select(only) }
            return duplicate()
        }
        for tab in pages {
            if let url = tab.address { open(url, foreground: false, from: tab) }
        }
        if pages.count > 1 { announce("\(pages.count) tabs duplicated") }
    }

    func move(_ chosen: [Tab], toGroup id: UUID?) {
        let mark = beginStep(id == nil ? "Remove from Folder" : "Move to Folder")
        defer { endStep(mark) }
        for tab in chosen { move(tab, toGroup: id) }
    }

    func blockMovers(_ chosen: [Tab]) -> [Tab]? {
        let movers = wholePairs(chosen).filter { $0.pin == nil && !$0.bench }
        let live = Set(tabGroups.filter(\.live).map(\.id))
        guard !movers.isEmpty,
              !movers.contains(where: { $0.liveKey != nil || $0.groupID.map(live.contains) == true }) else { return nil }
        return movers
    }

    func moveBlock(_ chosen: [Tab], to place: ListDrop) {
        guard let movers = blockMovers(chosen) else { return }
        let mark = beginStep(movers.count == 1 ? "Move Tab" : "Move \(movers.count) Tabs")
        defer { endStep(mark) }
        let ids = Set(movers.map(\.id))
        var folder: UUID?
        var anchor: (index: Int, after: Bool)?
        switch place {
        case .folder(let target):
            guard !movers.contains(where: \.shy), tabGroups.contains(where: { $0.id == target.group && !$0.live }) else { return }
            guard let member = target.member else {
                for tab in movers { move(tab, toGroup: target.group) }
                return
            }
            guard let found = tabs.first(where: { $0.id == member }), found.groupID == target.group,
                  let index = tabs.firstIndex(where: { $0.id == split(for: found).map { target.after ? $0.right : $0.left } ?? member })
            else { return }
            folder = target.group
            anchor = (index, target.after)
        case .loose(let out):
            let index: Int? = switch out.before {
            case .tab(let id)?: tabs.firstIndex { $0.id == id }
            case .folder(let id)?: tabs.firstIndex { tab in
                tab.pin == nil && tab.groupID.map { FolderTree.root(of: $0, in: tabGroups) == id } == true
            } ?? listTop(tabs, groups: tabGroups)
            case nil: nil
            }
            anchor = index.map { ($0, false) }
        }
        var row = tabs.filter { !ids.contains($0.id) }
        let insertion = anchor.map { at in
            tabs[..<at.index].filter { !ids.contains($0.id) }.count + (at.after && !ids.contains(tabs[at.index].id) ? 1 : 0)
        } ?? row.count
        row.insert(contentsOf: movers, at: insertion)
        let regrouped = movers.contains { $0.groupID != folder }
        guard regrouped || row.map(\.id) != tabs.map(\.id) else { return }
        let previous = Dictionary(movers.map { ($0.id, $0.groupID) }, uniquingKeysWith: { first, _ in first })
        if let folder, regrouped { markFilled(folder) }
        for tab in movers {
            tab.groupID = folder
            letGoLive(tab, from: previous[tab.id] ?? nil)
        }
        if let folder, let index = tabGroups.firstIndex(where: { $0.id == folder }) {
            tabGroups[index].held = false
            unfoldFolder(folder)
        }
        setRow(row)
        for id in Set(previous.values.compactMap { $0 }) where id != folder { removeEmptyGroup(id) }
        writeSession(now: true)
    }

    func moveTab(by step: Int) {
        guard let tab = active, tabs.contains(where: { $0.id == tab.id }), !tab.bench else { return }
        let lead = split(for: tab).flatMap { pair in tabs.first { $0.id == pair.left } } ?? tab
        let shown = displayedTabs
        let peers: [Tab]
        if lead.pin != nil {
            peers = shown.filter { $0.pin != nil && $0.everywhere == lead.everywhere }
        } else {
            let folder = group(of: lead)
            peers = shown.filter { $0.pin == nil && group(of: $0) == folder }
        }
        guard let from = peers.firstIndex(where: { $0.id == lead.id }) else { return }
        let to = from + step
        guard peers.indices.contains(to),
              let index = shown.firstIndex(where: { $0.id == peers[to].id }) else { return }
        moveDisplayedTab(lead, to: index)
        if lead.pin != nil { writeSession(now: true) }
    }
}
