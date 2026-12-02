import AppKit
import Foundation

@MainActor
enum TabsBench {
    static func run(_ verb: String, _ request: [String: Any], browser: Browser, _ answer: @escaping ([String: Any]) -> Void) {
        guard Store.testing else { answer(["error": "\(verb) only works on a --test run"]); return }
        let args = request["args"] as? [String] ?? []
        switch verb {
        case "folders": folders(args, browser: browser, answer)
        case "searchfolder": searchFolder(args, browser: browser, answer)
        case "live": live(args, browser: browser, answer)
        case "route": route(args, browser: browser, answer)
        case "card": card(args, browser: browser, answer)
        case "icon": icon(args, browser: browser, answer)
        default: answer(["error": "unknown command “\(verb)”"])
        }
    }

    static func tab(_ id: String, in browser: Browser) -> Tab? {
        browser.tabs.first { Bench.short($0) == id }
    }

    private static func folder(_ name: String, in browser: Browser) -> TabGroup? {
        browser.tabGroups.first { $0.name == name }
    }

    private static func icon(_ args: [String], browser: Browser, _ answer: @escaping ([String: Any]) -> Void) {
        func word(_ icon: TabIcon?) -> String { icon?.emoji ?? icon?.symbol ?? "" }
        func target(_ kind: String, _ name: String) -> IconPicker.Target? {
            if kind == "tab" { return tab(name, in: browser).map { .tab($0.id) } }
            if kind == "space" {
                return Int(name).flatMap { browser.spaces.indices.contains($0 - 1) ? .space(browser.spaces[$0 - 1].id) : nil }
            }
            return browser.tabGroups.first { $0.name == name }.map { .folder($0.id) }
        }
        switch args.first {
        case "set":
            guard args.count == 5, let aim = target(args[1], args[2]) else { answer(["error": "icon set tab ID|folder NAME|space N emoji|symbol VALUE"]); return }
            browser.setIcon(args[3] == "emoji" ? TabIcon(emoji: args[4]) : TabIcon(symbol: args[4]), of: aim)
        case "clear":
            guard args.count == 3, let aim = target(args[1], args[2]) else { answer(["error": "icon clear tab ID|folder NAME"]); return }
            browser.setIcon(nil, of: aim)
        case "pick":
            guard args.count == 3, let aim = target(args[1], args[2]) else { answer(["error": "icon pick tab ID|folder NAME"]); return }
            browser.iconPicker.pick(aim)
        case "find":
            browser.iconPicker.query = args.dropFirst().joined(separator: " ")
        case "close":
            browser.iconPicker.close()
        default:
            break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            answer(["tabs": browser.tabs.filter { $0.customIcon != nil }.map { [Bench.short($0), word($0.customIcon), $0.pin == nil ? "tab" : "pin"] },
                    "folders": browser.tabGroups.filter { $0.icon != nil }.map { [$0.name, word($0.icon)] },
                    "spaces": browser.spaces.map { [$0.name, word($0.shownIcon)] },
                    "picking": browser.iconPicker.target != nil, "query": browser.iconPicker.query])
        }
    }

    private static func card(_ args: [String], browser: Browser, _ answer: @escaping ([String: Any]) -> Void) {
        let cards = browser.hoverCards
        let frame = CGRect(x: 10, y: 120, width: 220, height: 34)
        func state() -> [String: Any] {
            var kind = ""
            if case .tab? = cards.kind { kind = "tab" }
            if case .folder? = cards.kind { kind = "folder" }
            return ["kind": kind, "popup": KitPopup.current(in: browser.window) != nil, "picture": cards.picture != nil, "title": cards.title,
                    "frame": [cards.frame.minX, cards.frame.minY, cards.frame.maxX, cards.frame.maxY], "query": cards.query, "selection": cards.selection,
                    "entries": cards.entries.map(\.words), "active": browser.active?.label ?? ""]
        }
        switch args.first {
        case "tab":
            guard args.count == 2, let page = tab(args[1], in: browser) else { answer(["error": "card tab ID"]); return }
            cards.enter(.tab(page.id), frame: frame)
            cards.show(.tab(page.id))
        case "folder":
            guard args.count == 2, let group = browser.tabGroups.first(where: { $0.name == args[1] }) else { answer(["error": "card folder NAME"]); return }
            cards.enter(.folder(group.id), frame: frame)
            cards.show(.folder(group.id))
        case "type":
            guard args.count == 2 else { answer(["error": "card type TEXT"]); return }
            cards.press(.text(args[1]))
        case "key":
            let keys: [String: HoverCards.Key] = ["up": .up, "down": .down, "left": .left, "right": .right, "enter": .enter, "escape": .escape, "delete": .delete]
            guard args.count == 2, let key = keys[args[1]] else { answer(["error": "card key up|down|left|right|enter|escape|delete"]); return }
            cards.press(key)
        case "hover":
            guard args.count == 2, let page = tab(args[1], in: browser), let row = Bench.hoverRows[page.id] else { answer(["error": "card hover ID, on a row in the column"]); return }
            Bench.bodies = [:]
            let dwell = HoverCards.dwell
            HoverCards.dwell = 0.3
            row(true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                var seen = state()
                seen["bodies"] = Bench.bodies
                row(false)
                HoverCards.dwell = dwell
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    seen["after"] = state()["kind"]
                    answer(seen)
                }
            }
            return
        case "plain":
            guard Store.testing else { answer(["error": "card plain is for test runs"]); return }
            cards.plainGround = args.dropFirst().first != "off"
        case "off":
            cards.dismiss()
        default:
            break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { answer(state()) }
    }

    private static func route(_ args: [String], browser: Browser, _ answer: @escaping ([String: Any]) -> Void) {
        let store = LinkRules.shared
        let usage = "route add SITE space NAME|window [N]|peek|ask | pattern TEXT space NAME | rule KIND TEXT anywhere|apps|broadway|app:BUNDLE:NAME TARGET | remove SITE | clear | default front|ask|space NAME | decide URL [alt] | arrive URL [BUNDLE NAME] [alt]"
        func target(_ rest: ArraySlice<String>) -> LinkRule.Target? {
            switch rest.first {
            case "space":
                guard rest.count == 2, let space = browser.spaces.first(where: { $0.name == rest.last }) else { return nil }
                return .space(space.id, folder: nil)
            case "window":
                let chosen = rest.count == 2 ? Int(rest.last ?? "").flatMap { Browsers.all.indices.contains($0 - 1) ? Browsers.all[$0 - 1].record.id : nil } : nil
                return .window(chosen)
            case "app":
                let said = Array(rest)
                guard said.count == 3 else { return nil }
                return .app(bundleID: said[1], name: said[2])
            case "peek": return .peek
            case "ask": return .ask
            case "front": return .frontSpace
            case "open": return .whereOpen
            default: return nil
            }
        }
        var extra: [String: Any] = [:]
        switch args.first {
        case "add":
            guard args.count >= 3, let site = LinkRouter.site(typed: args[1]), let to = target(args.dropFirst(2)) else { answer(["error": usage]); return }
            store.always(site, to: to)
        case "pattern":
            guard args.count >= 3, let to = target(args.dropFirst(2)) else { answer(["error": usage]); return }
            store.add(LinkRule(match: .pattern(args[1]), target: to))
        case "rule":
            guard args.count >= 5, let kind = LinkRule.Match.Kind(rawValue: args[1]), let to = target(args.dropFirst(4)) else { answer(["error": usage]); return }
            let said = args[3].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            let from: LinkRule.From = switch said.first {
            case "apps": .otherApps
            case "broadway": .insideBroadway
            case "app" where said.count == 3: .app(bundleID: said[1], name: said[2])
            default: .anywhere
            }
            store.add(LinkRule(match: .make(kind, args[2]), from: from, target: to))
        case "remove":
            guard args.count == 2 else { answer(["error": usage]); return }
            store.forget(args[1])
        case "clear":
            store.replaceAll([])
        case "default":
            switch args.dropFirst().first {
            case "ask": store.set { $0.outsideDefault = .ask }
            case "space":
                guard let space = browser.spaces.first(where: { $0.name == args.last }) else { answer(["error": "no space"]); return }
                store.set { $0.outsideDefault = .space(space.id) }
            default: store.set { $0.outsideDefault = .front }
            }
        case "decide":
            guard args.count >= 2, let url = URL(string: args[1]) else { answer(["error": usage]); return }
            let (decision, _) = Browsers.decide(IncomingLink(url: url, source: .unknownApp, chooses: args.dropFirst(2).contains("alt")), from: browser)
            extra = ["steps": decision.steps, "url": decision.url.absoluteString]
        case "arrive":
            guard args.count >= 2, let url = URL(string: args[1]) else { answer(["error": usage]); return }
            let source: IncomingLink.Source = args.count >= 4 ? .app(bundleID: args[2], name: args[3]) : .unknownApp
            Links.arrived(url, from: source, chooses: args.last == "alt")
        default:
            break
        }
        answer(["routes": store.rules.map { ["site": LinkRouter.words($0.match), "to": LinkRouter.words($0.target, world: Browsers.linkWorld(from: browser))] },
                "suggested": store.suggestions(for: browser).map(\.site),
                "recent": store.recent.map { ["site": $0.site, "from": $0.from, "went": $0.went] },
                "notice": browser.linkNotice?.text ?? "",
                "chooser": LinkChooser.shown?.rows.map(\.title) ?? [],
                "chooserLit": LinkChooser.shown?.choosing.lit ?? -1,
                "chooserLitShown": LinkChooser.shown?.litShown ?? true,
                "chooserFaint": LinkChooser.shown?.faint ?? false,
                "chooserAlways": LinkChooser.shown?.always ?? false,
                "chooserWindow": LinkChooser.shown?.windowNumber ?? 0,
                "chooserFrames": BenchLinkChooser.frames(in: browser),
                "chooserMotion": BenchLinkChooser.motion,
                "peek": browser.peekTab?.address?.absoluteString ?? ""].merging(extra) { $1 })
    }

    private static func groupedRow(_ number: Int, _ title: String, _ author: String, _ list: PullList, label: String? = nil,
                                   checks: LiveChecks? = nil, draft: Bool = false, stack: Int? = nil) -> LiveItem {
        var item = LiveItem(key: "https://github.com/garden/shed/pull/\(number)", title: title, label: label ?? list.label, author: author,
                            checks: checks, list: list)
        item.on = [list]
        item.draft = draft ? true : nil
        if let stack {
            item.stack = LiveStack(position: stack, count: 3)
            item.branch = LiveBranch(repository: "garden/shed", base: "b\(stack - 1)", head: "b\(stack)")
        }
        return item
    }

    static func groupedRows(changed change: String?) -> [LiveItem]? {
        var rows: [LiveItem] = groupedRows
        switch change {
        case nil: break
        case "ready":
            guard let index = rows.firstIndex(where: { $0.key.hasSuffix("/33") }) else { return nil }
            rows[index] = groupedRow(33, "Try a lighter history index", "sam", .created, label: "Waiting", checks: .pending)
        case "fewer": rows.removeAll { $0.key.hasSuffix("/34") }
        case "more": rows.insert(groupedRow(41, "Open links beside the page", "lee", .reviewRequests, checks: .passing), at: 0)
        case "undrafted": rows.removeAll { $0.draft == true }
        default: return nil
        }
        return rows
    }

    static let groupedRows: [LiveItem] = [
        groupedRow(31, "Speed up tab restore", "dana", .reviewRequests, checks: .pending),
        groupedRow(32, "Cache icons per space", "sam", .created, label: PullState.approved, checks: .passing),
        groupedRow(33, "Try a lighter history index", "sam", .drafts, checks: .pending, draft: true),
        groupedRow(34, "Remember zoom per site", "lee", .changed, checks: .passing),
        groupedRow(35, "Trim history on quit", "sam", .needsAction, checks: .failing),
        groupedRow(36, "Shed - Show the shelf beside the list", "sam", .created, label: "Waiting", checks: .pending, stack: 3),
        groupedRow(37, "Shed - Keep shelves in the store", "sam", .created, label: "Waiting", checks: .passing, stack: 2),
        groupedRow(38, "Shed - Add the model", "sam", .created, label: PullState.approved, checks: .passing, stack: 1),
        groupedRow(39, "Keep focus after a split closes", "dana", .teamReviews, checks: .failing),
        groupedRow(40, "Sketch reader settings", "sam", .created, label: PullState.draft, draft: true),
    ]

    private static func live(_ args: [String], browser: Browser, _ answer: @escaping ([String: Any]) -> Void) {
        let live = LiveFolders.shared
        func stacks(_ id: UUID) -> [[String: Any]] {
            guard let group = browser.tabGroups.first(where: { $0.id == id }) else { return [] }
            return browser.stackTops(in: group).map { ["id": String($0.key.uuidString.prefix(8)).lowercased(), "folded": $0.value] }
        }
        func heads(_ id: UUID) -> [[String: Any]] {
            let views = browser.window?.contentView?.kitSubviews(of: StateHeadingView.self) ?? []
            return views.filter { $0.folder == id && $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }
                .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }.map(\.benchFrame)
        }
        func groups(_ id: UUID) -> [String: Any] {
            guard let group = browser.tabGroups.first(where: { $0.id == id }) else { return [:] }
            let of = PullGroups.groups(browser.drawnTabs(in: group))
            return ["on": Browser.groupsByStatus(group), "folded": group.foldedStates, "heads": heads(id),
                    "visible": browser.visibleTabs(in: group).map(Bench.short),
                    "shown": browser.shownTabs.filter { $0.groupID == id }.map(Bench.short),
                    "numbered": browser.tabShortcutTargets.filter { $0.tab.groupID == id }.map { Bench.short($0.tab) },
                    "states": browser.tabs(in: id).map { of[$0.id]?.rawValue ?? "" }]
        }
        func state() -> [String: Any] {
            LiveQuietClock.shared.sync()
            return ["on": browser.prefs.liveFolders, "folders": live.folders.map { folder in
                ["name": folder.name, "kind": folder.source.kind.rawValue, "address": folder.source.address,
                 "space": browser.spaces.first { $0.id == folder.space }?.name ?? "",
                 "state": folder.state.rawValue, "paused": folder.paused, "hidden": folder.hidden.count,
                 "status": folder.status ?? "", "sso": folder.sso?.url ?? "", "ssoOrg": folder.sso?.org ?? "",
                 "note": folder.note.map { "\($0)" } ?? "", "lists": folder.source.pullLists?.map(\.rawValue) ?? [],
                 "statuses": folder.source.linearStatuses?.map(\.rawValue) ?? [], "hidesDrafts": folder.source.leavesOutDraftReviews, "empty": folder.source.emptyWording,
                 "items": folder.items.map { ["title": $0.title, "label": $0.label ?? "", "byline": $0.byline ?? "",
                                              "checks": $0.checks?.rawValue ?? "", "list": $0.list?.rawValue ?? "", "url": $0.key,
                                              "fresh": $0.fresh, "merging": live.turning($0.key), "claimed": live.claimedRow($0.key), "draft": $0.draft == true,
                                              "unanswered": $0.unanswered ?? 0, "signsRead": $0.signsRead == true] as [String: Any] },
                 "fresh": folder.freshCount, "reading": live.reading.contains(folder.id), "asked": live.requested.contains(folder.id),
                 "said": LiveQuiet.status(folder) ?? "", "line": LiveQuiet.note(folder).map { "\($0)" } ?? "",
                 "stale": LiveQuiet.stale(folder.id), "long": LiveQuiet.long(folder, every: live.every()),
                 "grace": LiveQuiet.grace(folder, every: live.every(), online: live.online),
                 "stuck": LiveQuietClock.shared.since[folder.id].map { Date().timeIntervalSince($0) } ?? -1,
                 "detail": LiveQuiet.detail(folder, reading: live.reading.contains(folder.id), now: Date(), online: live.online),
                 "help": LiveQuiet.help(folder, now: Date(), online: live.online), "every": live.every(), "online": live.online,
                 "cause": folder.cause ?? "", "more": folder.more ?? "",
                 "failure": folder.state == .failed ? LiveWords.failure(folder, now: Date()) : "",
                 "good": folder.good.map { $0.timeIntervalSince1970 } ?? 0, "lost": live.lost,
                 "order": folder.order ?? [],
                 "stacks": stacks(folder.id),
                 "groups": groups(folder.id),
                 "tabs": browser.tabs(in: folder.id).map { ["id": Bench.short($0), "label": $0.label, "key": $0.liveKey ?? "", "badge": $0.liveItem?.label ?? "", "asleep": $0.asleep, "fresh": $0.liveItem?.fresh == true,
                                                          "unanswered": $0.liveItem?.unanswered ?? 0] as [String: Any] }] as [String: Any]
            }, "now": IntegrationNow.rows(from: live.folders).map { [$0.title, $0.detail, $0.id] },
             "suggested": Dictionary(browser.spaces.map { space in
                 (space.name, LiveSuggestions.now(for: browser, space: space.id).map { [$0.title, $0.line] })
             }) { first, _ in first },
             "space": browser.spaces.first { $0.id == browser.spaceID }?.name ?? ""]
        }
        switch args.first {
        case "offer":
            LiveOffers.shared.bench(Array(args.dropFirst()), browser: browser, answer)
            return
        case "on": browser.prefs.liveFolders = true
        case "off": browser.prefs.liveFolders = false
        case "add":
            guard args.count == 3, let source = LiveSource.from(args[2]) else { answer(["error": "live add NAME SOURCE"]); return }
            live.add(name: args[1], source: source, space: browser.spaceID)
        case "add-page":
            guard args.count == 4, let kind = LiveSource.Kind(rawValue: args[2]) else { answer(["error": "live add-page NAME KIND URL"]); return }
            live.add(name: args[1], source: LiveSource(kind: kind, address: args[3]), space: browser.spaceID)
        case "linear-cookie", "github-cookie":
            guard Store.testing, args.count == 2 else { answer(["error": "live linear-cookie|github-cookie VALUE|-, test runs only"]); return }
            let store = Spaces.store(for: browser.spaceID).httpCookieStore
            let site = args[0] == "linear-cookie" ? "linear.app" : "github.com"
            let name = args[0] == "linear-cookie" ? "session" : "user_session"
            Task { @MainActor in
                for cookie in await store.allCookies() where cookie.domain.lowercased().hasSuffix(site) {
                    await store.deleteCookie(cookie)
                }
                if args[1] != "-", let cookie = HTTPCookie(properties: [.domain: "." + site, .path: "/", .name: name,
                                                                        .value: args[1], .secure: "TRUE"]) {
                    await store.setCookie(cookie)
                }
                answer(state())
            }
            return
        case "lists":
            guard args.count == 3, let folder = live.folders.first(where: { $0.name == args[1] }) else {
                answer(["error": "live lists NAME LIST,LIST"]); return
            }
            let lists = args[2].split(separator: ",").compactMap { PullList.named(String($0)) }
            live.setLists(folder.id, lists)
        case "groups":
            guard args.count == 3, let folder = live.folders.first(where: { $0.name == args[1] }), args[2] == "on" || args[2] == "off" else {
                answer(["error": "live groups NAME on|off"]); return
            }
            live.setGroupsByStatus(folder.id, args[2] == "on")
        case "statefold":
            guard args.count == 3, let folder = live.folders.first(where: { $0.name == args[1] }), let state = PullGroup(rawValue: args[2]) else {
                answer(["error": "live statefold NAME review|open|draft"]); return
            }
            browser.toggleState(state, in: folder.id)
        case "statehover":
            let views = browser.window?.contentView?.kitSubviews(of: StateHeadingView.self) ?? []
            guard Store.testing, args.count == 4, let folder = live.folders.first(where: { $0.name == args[1] }),
                  let view = views.first(where: { $0.folder == folder.id && $0.state.rawValue == args[2] && $0.window != nil }),
                  let window = view.window else {
                answer(["error": "live statehover NAME review|open|draft on|off, test runs only"]); return
            }
            let frame = view.convert(view.bounds, to: nil)
            KitHoverView.pointerStandIn = (window, args[3] == "on" ? NSPoint(x: frame.midX, y: frame.midY) : NSPoint(x: -100, y: -100))
            view.settleHover()
            KitHoverView.pointerStandIn = nil
        case "stateclick":
            let views = browser.window?.contentView?.kitSubviews(of: StateHeadingView.self) ?? []
            guard Store.testing, args.count == 3, let folder = live.folders.first(where: { $0.name == args[1] }),
                  let view = views.first(where: { $0.folder == folder.id && $0.state.rawValue == args[2] && $0.window != nil }),
                  let window = view.window, let content = window.contentView else {
                answer(["error": "live stateclick NAME review|open|draft, test runs only"]); return
            }
            let frame = view.convert(view.bounds, to: nil)
            let point = NSPoint(x: frame.midX, y: frame.midY)
            guard let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point) else {
                answer(["error": "nothing under the subheading"]); return
            }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                                     pressure: type == .leftMouseUp ? 0 : 1) else { continue }
                if type == .leftMouseDown { hit.mouseDown(with: event) } else { hit.mouseUp(with: event) }
            }
        case "drafts":
            guard args.count == 3, let folder = live.folders.first(where: { $0.name == args[1] }), args[2] == "hide" || args[2] == "show" else {
                answer(["error": "live drafts NAME hide|show"]); return
            }
            live.setHidesDraftReviews(folder.id, args[2] == "hide")
        case "statuses":
            guard args.count == 3, let folder = live.folders.first(where: { $0.name == args[1] }) else {
                answer(["error": "live statuses NAME STATUS,STATUS"]); return
            }
            live.setStatuses(folder.id, args[2].split(separator: ",").compactMap { LinearStatus.named(String($0)) })
        case "force":
            guard Store.testing, args.count == 3 || args.count == 4, let folder = live.folders.first(where: { $0.name == args[1] }) else {
                answer(["error": "live force NAME waiting|fine|signIn|sso [ORG]|failed|offline|limited|unread|old|more|rows|paused, test runs only"]); return
            }
            switch args[2] {
            case "fine": live.apply(.items([], nil), to: folder.id)
            case "signIn": live.apply(.signIn, to: folder.id)
            case "sso": live.apply(.sso(LiveSSO(org: args.count == 4 ? args[3] : "Acme", url: "https://github.com/orgs/acme/sso?return_to=%2Fpulls"), []), to: folder.id)
            case "paused": live.pause(folder.id, true)
            case "running": live.pause(folder.id, false)
            case "failed": live.apply(.failed, to: folder.id)
            case "waiting": live.forget(folder.id)
            case "offline": live.apply(.missed(LiveMiss(cause: .offline)), to: folder.id)
            case "limited": live.apply(.missed(LiveMiss(cause: .limited, wait: 600)), to: folder.id)
            case "unread": live.apply(.missed(LiveMiss(cause: .unread)), to: folder.id)
            case "old": live.apply(.items(folder.items, nil), to: folder.id, now: Date().addingTimeInterval(-3 * 3600))
            case "more":
                live.apply(.read(LiveRead(items: folder.items, marked: true, more: folder.source.address)), to: folder.id)
            case "rows":
                let rows = [(41, "Cache the build graph", "dana"), (52, "Retry uploads on 502", "lee"), (57, "Teach the rocket to count", "sam")]
                live.apply(.items(rows.map { number, title, author in
                    LiveItem(key: "https://github.com/acme/rocket/pull/\(number)", title: title, author: author, list: .created)
                }, nil), to: folder.id)
            case "grouped":
                guard let rows = Self.groupedRows(changed: args.count == 4 ? args[3] : nil) else {
                    answer(["error": "live force NAME grouped [ready|fewer|more|undrafted]"]); return
                }
                live.apply(.items(rows, nil), to: folder.id)
            default: answer(["error": "live force NAME waiting|fine|signIn|failed|offline|limited|unread|old|more|rows|grouped"]); return
            }
            browser.syncLive()
        case "unfold":
            guard let name = args.dropFirst().first, let folder = live.folders.first(where: { $0.name == name }) else {
                answer(["error": "no live folder"]); return
            }
            browser.unfoldFolder(folder.id)
        case "fold":
            guard let name = args.dropFirst().first, let folder = live.folders.first(where: { $0.name == name }),
                  let index = browser.tabGroups.firstIndex(where: { $0.id == folder.id }) else {
                answer(["error": "no live folder"]); return
            }
            browser.tabGroups[index].collapsed = true
        case "heading":
            guard let name = args.dropFirst().first, let folder = live.folders.first(where: { $0.name == name }) else {
                answer(["error": "no live folder"]); return
            }
            let headings = browser.window?.contentView?.kitSubviews(of: GroupHeadingView.self) ?? []
            guard let heading = headings.first(where: { $0.group?.id == folder.id && $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }) else {
                answer(["error": "no heading on screen"]); return
            }
            if Store.testing, args.count == 3 { heading.benchPillHover(args[2] == "hover") }
            heading.layoutSubtreeIfNeeded()
            let pill = (heading.status as? LiveStatusView)?.pill
            let frame = pill.map { heading.convert($0.bounds, from: $0) } ?? .zero
            let status = heading.status as? LiveStatusView
            let ring = heading.liveRing
            let ringFrame = ring.map { heading.convert($0.bounds, from: $0) } ?? .zero
            let shownRing = ring?.isHiddenOrHasHiddenAncestor == false
            let inWindow = heading.convert(heading.bounds, to: nil)
            let top = (heading.window?.frame.height ?? 0) - inWindow.maxY
            answer(["width": heading.bounds.width, "frame": [inWindow.minX, top, inWindow.width, inWindow.height],
                    "pill": pill != nil && !pill!.isHiddenOrHasHiddenAncestor,
                    "title": pill?.title ?? "", "label": pill?.accessibilityLabel() ?? "", "tip": pill?.toolTip ?? "",
                    "pillFrame": [frame.minX, frame.minY, frame.width, frame.height],
                    "loading": status?.loads == true, "ring": shownRing, "turning": shownRing && ring?.turning == true,
                    "ringFrame": [ringFrame.minX, ringFrame.minY, ringFrame.width, ringFrame.height],
                    "wait": LiveLoadingClock.shared.wait, "stay": LiveLoadingClock.shared.stay,
                    "spoken": heading.liveSpoken ?? "", "said": status?.said ?? "", "marked": status?.marked == true,
                    "statusTip": status?.toolTip ?? "", "statusShown": status.map { !$0.isHidden } ?? false,
                    "statusFrame": status.map { let at = heading.convert($0.bounds, from: $0); return [at.minX, at.minY, at.width, at.height] } ?? [0, 0, 0, 0],
                    "chipFrame": { let chip = heading.benchParts["chip"]?.frame ?? .zero; return [chip.minX, chip.minY, chip.width, chip.height] }(),
                    "nameEnd": heading.nameHost.frame.maxX, "nameCut": heading.benchNameWidth > heading.nameHost.frame.width + 0.5,
                    "chevron": heading.benchParts["chevron"]?.frame.minX ?? 0,
                    "chip": heading.showsCount, "count": heading.count])
            return
        case "sign-in":
            guard let name = args.dropFirst().first, let folder = live.folders.first(where: { $0.name == name }) else {
                answer(["error": "no live folder"]); return
            }
            browser.signInToLive(folder.id)
        case "stack":
            func chevrons(_ view: NSView) -> [StackFoldButton] {
                view.subviews.flatMap { ($0 as? StackFoldButton).map { [$0] } ?? chevrons($0) }
            }
            let shown = browser.window?.contentView.map(chevrons)?.filter { !$0.isHiddenOrHasHiddenAncestor } ?? []
            guard let chevron = shown.first else { answer(["error": "no stack chevron on screen"]); return }
            let pressed = chevron.accessibilityPerformPress()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                var out = state()
                out["pressed"] = pressed
                out["label"] = chevron.accessibilityLabel() ?? ""
                out["chevrons"] = shown.count
                answer(out)
            }
            return
        case "now":
            answer(["rows": browser.nowRows().map { [$0.key, $0.title, $0.url.absoluteString] }])
            return
        case "notes":
            let notes = browser.window?.contentView?.kitSubviews(of: LiveNoteView.self) ?? []
            answer(["notes": notes.filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }.map(\.said)])
            return
        case "bylines":
            let lines = browser.window?.contentView?.kitSubviews(of: BylineView.self) ?? []
            answer(["bylines": lines.filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }.map(\.drawn)])
            return
        case "menu":
            answer(["items": LiveMenu.menu(for: browser).items.map(\.title)])
            return
        case "foldermenu":
            guard let name = args.dropFirst().first, let folder = live.folders.first(where: { $0.name == name }),
                  let group = browser.tabGroups.first(where: { $0.id == folder.id }) else {
                answer(["error": "no live folder"]); return
            }
            let menu = FolderMenus.menu(browser: browser, group: group)
            if args.count == 3 {
                guard let at = menu.items.firstIndex(where: { $0.title == args[2] && $0.isEnabled }) else {
                    answer(["error": "no item \(args[2])"]); return
                }
                menu.performActionForItem(at: at)
                answer(["picked": args[2]])
                return
            }
            answer(["items": menu.items.map { item in
                ["title": item.title, "header": item.isSectionHeader, "separator": item.isSeparatorItem, "enabled": item.isEnabled,
                 "on": item.state == .on] as [String: Any]
            }])
            return
        case "net":
            guard Store.testing, args.count == 2, ["up", "down"].contains(args[1]) else { answer(["error": "live net up|down, test runs only"]); return }
            live.network(args[1] == "up")
        case "here":
            guard Store.testing, args.count == 2, let minutes = args[1] == "away" ? -1 : Double(args[1]) else {
                answer(["error": "live here away|MINUTES, the person away from the Mac or back at it for that long, test runs only"]); return
            }
            live.benchHere(minutes < 0 ? nil : Date().addingTimeInterval(-minutes * 60))
            LiveQuietClock.shared.sync()
        case "aged":
            guard Store.testing, args.count == 3, let folder = live.folders.first(where: { $0.name == args[1] }), let minutes = Double(args[2]) else {
                answer(["error": "live aged NAME MINUTES, the last good read moved back, test runs only"]); return
            }
            live.benchHere(.distantPast)
            live.benchAged(folder.id, by: minutes * 60)
            LiveQuietClock.shared.benchStuck(folder.id, for: minutes * 60)
        case "strip":
            let headings = browser.window?.contentView?.kitSubviews(of: GroupHeadingView.self) ?? []
            guard Store.testing, args.count >= 3, let folder = live.folders.first(where: { $0.name == args[1] }),
                  let heading = headings.first(where: { $0.group?.id == folder.id && $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }) else {
                answer(["error": "live strip NAME FOLDER [SECONDS] [FPS] [SCALE] [ask|look|SECONDS OF A STAND-IN READ], a heading on screen, test runs only"]); return
            }
            let numbers = args.dropFirst(3).prefix(3).map { Double($0) ?? 0 }
            let how = args.count > 6 ? args[6] : "ask"
            LiveLoadingStrip.take(heading, to: args[2], seconds: numbers.first ?? 2, fps: numbers.dropFirst().first ?? 20,
                                  scale: CGFloat(numbers.dropFirst(2).first ?? 3),
                                  begin: {
                                      if how == "ask" { live.update(folder.id, asked: true) } else if let lasts = Double(how) { live.benchAsked(folder.id, for: lasts) }
                                  }, answer)
            return
        case "ask":
            guard let name = args.dropFirst().first, let folder = live.folders.first(where: { $0.name == name }) else {
                answer(["error": "no live folder"]); return
            }
            live.update(folder.id, asked: true)
        case "update":
            guard let name = args.dropFirst().first, let folder = live.folders.first(where: { $0.name == name }) else {
                answer(["error": "no live folder"]); return
            }
            live.update(folder.id)
            Task { @MainActor in
                while live.reading.contains(folder.id) { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .milliseconds(200))
                answer(state())
            }
            return
        case "merged":
            guard args.count == 2, let url = tab(args[1], in: browser)?.liveKey.flatMap(URL.init(string:)) ?? URL(string: args[1]),
                  PullPageRelay.pull(url) else {
                answer(["error": "live merged ID|URL, a pull request row"]); return
            }
            live.pageMerged(url, space: browser.spaceID)
            browser.syncLive()
        case "page":
            guard args.count == 3, let said = PullPageState(rawValue: args[1]),
                  let url = tab(args[2], in: browser)?.liveKey.flatMap(URL.init(string:)) ?? URL(string: args[2]), PullPageRelay.pull(url) else {
                answer(["error": "live page draft|open|merged|closed ID|URL, a pull request row"]); return
            }
            live.pageSays(said, at: url, space: browser.spaceID)
            browser.syncLive()
        case "reload":
            guard Store.testing, args.count == 2, let url = URL(string: args[1]), PullPageRelay.pull(url) else {
                answer(["error": "live reload URL, a pull request's page loaded again by the person, test runs only"]); return
            }
            live.pageShown(url, space: browser.spaceID, person: true)
            live.touch(url, space: browser.spaceID, cause: .landed)
        case "seen":
            guard args.count == 2, let url = URL(string: args[1]) else { answer(["error": "live seen URL"]); return }
            live.landed(url, space: browser.spaceID)
        case "hide":
            guard args.count == 2, let page = tab(args[1], in: browser) else { answer(["error": "live hide ID"]); return }
            browser.close(page)
        case "remove":
            guard let name = args.dropFirst().first, let folder = live.folders.first(where: { $0.name == name }) else {
                answer(["error": "no live folder"]); return
            }
            live.remove(folder.id)
        default:
            break
        }
        DispatchQueue.main.async { answer(state()) }
    }

    private static func searchFolder(_ args: [String], browser: Browser, _ answer: @escaping ([String: Any]) -> Void) {
        func state() -> [String: Any] {
            ["folders": browser.tabGroups.map { group in
                ["name": group.name, "query": group.query ?? "", "tabs": browser.tabs(in: group.id).map(\.label)] as [String: Any]
            }]
        }
        switch args.first {
        case "click":
            guard args.count == 3, let source = tab(args[1], in: browser), let url = URL(string: args[2]) else {
                answer(["error": "searchfolder click SOURCE URL"]); return
            }
            let opened = browser.open(url, foreground: false, from: source, mayWait: true, link: true)
            browser.fileSearchResult(opened, from: source)
        case "filter":
            browser.folderFromSearch(args.dropFirst().joined(separator: " "))
        case "ungroup":
            guard let found = args.dropFirst().first.flatMap({ folder($0, in: browser) }) else { answer(["error": "no folder"]); return }
            browser.removeTabGroup(found.id)
        default:
            break
        }
        answer(state())
    }

    private static func folders(_ args: [String], browser: Browser, _ answer: @escaping ([String: Any]) -> Void) {
        func state() -> [String: Any] {
            ["rows": browser.folderRows.map { row in
                ["name": row.group.name, "depth": row.depth, "kind": row.kind == .heading ? "heading" : "tabs",
                 "collapsed": row.group.collapsed,
                 "tabs": row.kind == .tabs ? browser.visibleTabs(in: row.group).map(Bench.short) : []] as [String: Any]
            }, "order": browser.tabs.map(Bench.short)]
        }
        guard let action = args.first else { answer(state()); return }
        let rest = Array(args.dropFirst())
        switch action {
        case "new":
            guard let name = rest.first else { answer(["error": "folders new NAME [PARENT]"]); return }
            browser.newFolder(inside: rest.dropFirst().first.flatMap { folder($0, in: browser)?.id }, named: name, editing: false)
        case "with":
            guard let name = rest.first else { answer(["error": "folders with NAME ID…"]); return }
            browser.newFolder(with: rest.dropFirst().compactMap { tab($0, in: browser) }, named: name, editing: false)
        case "nest":
            guard rest.count == 2, let child = folder(rest[0], in: browser) else { answer(["error": "folders nest NAME PARENT|top"]); return }
            browser.nest(child.id, in: rest[1] == "top" ? nil : folder(rest[1], in: browser)?.id)
        case "whole":
            guard let found = rest.first.flatMap({ folder($0, in: browser) }) else { answer(["error": "no folder"]); return }
            browser.toggleFolderWhole(found.id)
        case "sleep":
            guard let found = rest.first.flatMap({ folder($0, in: browser) }) else { answer(["error": "no folder"]); return }
            browser.sleepFolder(found.id)
        case "remove":
            guard let found = rest.first.flatMap({ folder($0, in: browser) }) else { answer(["error": "no folder"]); return }
            browser.removeTabGroup(found.id)
        case "level":
            guard rest.count == 2, let page = tab(rest[0], in: browser), let steps = Int(rest[1]) else {
                answer(["error": "folders level ID STEPS"]); return
            }
            browser.shiftLevel(page, by: steps)
        default:
            answer(["error": "folders [new|with|nest|whole|sleep|remove|level]"]); return
        }
        answer(state())
    }
}
