import AppKit

enum AgentPreviews {
    struct Listed: Equatable {
        var session: UUID
        var tabs: [UUID]
        var lead: UUID?
    }

    struct Stamp: Equatable {
        var address: String?
        var title: String
        var loading: Bool
        var progress: Int
        var acting: String?
        var pointed: Date?
        var driving: Bool
    }

    static let most = 9
    static let quick: TimeInterval = 1
    static let slow: TimeInterval = 10
    static let beat: TimeInterval = 0.25
    static let stuck: TimeInterval = 4
    static let cursorStays: TimeInterval = 20
    static let aspect: CGFloat = 0.625
    static let inset: CGFloat = 12
    static let gap: CGFloat = 12
    static let caption: CGFloat = 38
    static let corner: CGFloat = 8
    static let cursorScale: CGFloat = 0.8

    static func tabs(_ sessions: [Listed], focus: UUID?, most: Int = most) -> [UUID] {
        let picked = focus.map { id in sessions.filter { $0.session == id } } ?? sessions
        let ordered = picked.map { session -> [UUID] in
            guard let lead = session.lead, session.tabs.contains(lead) else { return session.tabs }
            return [lead] + session.tabs.filter { $0 != lead }
        }
        var kept = Set<UUID>()
        var round = 0
        while kept.count < most, ordered.contains(where: { $0.count > round }) {
            for tabs in ordered where tabs.count > round && kept.count < most { kept.insert(tabs[round]) }
            round += 1
        }
        return ordered.flatMap { $0.filter(kept.contains) }
    }

    static func columns(_ count: Int) -> Int {
        count <= 1 ? 1 : count <= 4 ? 2 : 3
    }

    static func width(_ count: Int) -> CGFloat {
        count <= 1 ? 320 : count <= 4 ? 240 : 200
    }

    static func picture(_ count: Int) -> NSSize {
        let width = width(count)
        return NSSize(width: width, height: (width * aspect).rounded())
    }

    static func size(_ count: Int) -> NSSize {
        let across = columns(count)
        let rows = CGFloat(max(1, (count + across - 1) / across))
        let columns = CGFloat(across)
        let tile = picture(count)
        return NSSize(width: inset * 2 + columns * tile.width + (columns - 1) * gap,
                      height: inset * 2 + rows * (tile.height + caption) + (rows - 1) * gap)
    }

    static func frame(_ index: Int, count: Int) -> NSRect {
        let columns = columns(count)
        let tile = picture(count)
        let column = CGFloat(index % columns), row = CGFloat(index / columns)
        return NSRect(x: inset + column * (tile.width + gap), y: inset + row * (tile.height + caption + gap),
                      width: tile.width, height: tile.height + caption)
    }

    static func runs(open: Bool, seen: Bool, hidden: Bool) -> Bool {
        open && seen && !hidden
    }

    static func due(now: Date, last: Date?, changed: Bool, working: Bool) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= (changed || working ? quick : slow)
    }

    static func next(_ order: [UUID], due: Set<UUID>, after: UUID?) -> UUID? {
        guard !order.isEmpty else { return nil }
        let start = after.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        for step in 0..<order.count where due.contains(order[(start + step) % order.count]) {
            return order[(start + step) % order.count]
        }
        return nil
    }

    static func spot(_ point: CGPoint, page: CGSize, picture: CGSize) -> CGPoint? {
        guard page.width > 0, page.height > 0, picture.width > 0, picture.height > 0 else { return nil }
        let scale = picture.width / page.width
        let spot = CGPoint(x: point.x * scale, y: point.y * scale)
        let height = min(picture.height, page.height * scale)
        return spot.x >= 0 && spot.y >= 0 && spot.x <= picture.width && spot.y <= height ? spot : nil
    }

    static func cursor(_ at: Date, now: Date) -> Double {
        let age = now.timeIntervalSince(at)
        if age < AgentPointer.lingers { return 1 }
        return age < cursorStays ? 0.5 : 0
    }

    static func line(agent: String, acting: String?) -> String {
        guard let acting, !acting.isEmpty else { return agent }
        return "\(agent) · \(acting)"
    }
}

extension Browser {
    var watchedAgents: [AgentPreviews.Listed] {
        let pending = AgentDesk.shared.pending
        return agentSessions(links: AgentLinks.shared.links, front: agentsInFront).filter { !$0.tabs.isEmpty }.map { session in
            AgentPreviews.Listed(session: session.id, tabs: session.tabs.map(\.id), lead: agentLead(session, pending: pending)?.id)
        }
    }

    var canWatchAgents: Bool { !watchedAgents.isEmpty }

    func watchAgents(focus: UUID? = nil) {
        AgentPreviewer.shared.open(self, focus: focus)
    }

    func watchMenu() -> NSMenu? {
        guard canWatchAgents else { return nil }
        let menu = NSMenu()
        menu.addItem(PlusMenu.item("Watch Agents") { [weak self] in self?.watchAgents() })
        return menu
    }
}

@MainActor
final class AgentPreviewer: NSObject, NSPopoverDelegate {
    static let shared = AgentPreviewer()

    private weak var browser: Browser?
    private var popover: NSPopover?
    private var focus: UUID?
    private let grid = AgentPreviewGrid()
    private var timer: Timer?
    private var order: [Tab.ID] = []
    private var found: [Tab.ID: Tab] = [:]
    private var shots: [Tab.ID: (at: Date, stamp: AgentPreviews.Stamp)] = [:]
    private var busy: (id: Tab.ID, since: Date)?
    private var last: Tab.ID?
    private(set) var captures = 0
    private var watch: [NSObjectProtocol] = []
    private var reads: KitReads?
    private weak var anchored: NSView?

    var isOpen: Bool { popover != nil }

    func open(_ browser: Browser, focus: UUID?) {
        close()
        guard let window = browser.window, let content = window.contentView else { return }
        self.browser = browser
        self.focus = focus
        let reads = KitReads { [weak self] in self?.relist() }
        self.reads = reads
        relist()
        guard !order.isEmpty else { return close() }
        KitPopup.closeAll(in: window)
        let area = content.kitSubviews(of: AgentsAreaView.self).first { $0.fixed == nil && $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }
        let right = browser.prefs.sidePosition == .right
        let anchor: NSView
        let spot: NSRect
        let edge: NSRectEdge
        if let head = area?.watchAnchor(focus) {
            anchor = head
            spot = head.bounds
            edge = right ? .minX : .maxX
        } else {
            anchor = content
            let corner = NSPoint(x: right ? content.bounds.width - 24 : 24, y: content.isFlipped ? content.bounds.height - 24 : 24)
            spot = NSRect(x: corner.x - 1, y: corner.y - 1, width: 2, height: 2)
            edge = content.isFlipped ? .minY : .maxY
        }
        let holder = NSViewController()
        let ground = KitBox(fill: Palette.NS.glassGround)
        grid.removeFromSuperview()
        grid.frame = ground.bounds
        grid.autoresizingMask = [.width, .height]
        ground.addSubview(grid)
        holder.view = ground
        let made = NSPopover()
        made.contentViewController = holder
        made.behavior = .transient
        made.animates = !Motion.reduced
        made.delegate = self
        made.contentSize = AgentPreviews.size(order.count)
        popover = made
        anchored = anchor
        made.show(relativeTo: spot, of: anchor, preferredEdge: edge)
        if Store.testing, !Store.shownOnScreen, window.level < .normal { grid.window?.level = window.level }
        let center = NotificationCenter.default
        watch = [
            center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rerun() }
            },
            center.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rerun() }
            },
            center.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rerun() }
            },
            center.addObserver(forName: KitPopup.willShow, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            },
        ]
        rerun()
    }

    func close() {
        let going = popover
        popover = nil
        going?.close()
        reset()
    }

    private func reset() {
        timer?.invalidate()
        timer = nil
        for token in watch { NotificationCenter.default.removeObserver(token) }
        watch = []
        reads = nil
        order = []
        found = [:]
        shots = [:]
        busy = nil
        last = nil
        grid.show([], press: { _ in })
        grid.removeFromSuperview()
        browser = nil
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        popover = nil
        reset()
    }

    func popoverDidShow(_ notification: Notification) {
        rerun()
    }

    private func relist() {
        guard let browser, let reads else { return }
        let listed = reads.track { browser.watchedAgents }
        let tabs = browser.agentSessions(links: AgentLinks.shared.links, front: browser.agentsInFront).flatMap(\.tabs)
        let picked = AgentPreviews.tabs(listed, focus: focus)
        found = Dictionary(tabs.filter { picked.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { one, _ in one })
        let next = picked.filter { found[$0] != nil }
        guard !next.isEmpty || popover == nil else { return close() }
        guard next != order else { return }
        order = next
        shots = shots.filter { next.contains($0.key) }
        grid.show(next.compactMap { found[$0] }) { [weak self] tab in self?.press(tab) }
        if let popover, popover.contentSize != AgentPreviews.size(next.count) { popover.contentSize = AgentPreviews.size(next.count) }
    }

    private func press(_ tab: Tab) {
        let browser = browser
        close()
        browser?.bring(tab)
    }

    private var seen: Bool {
        guard let popover, popover.isShown, let shown = grid.window, let window = browser?.window else { return false }
        if ContentView.seenWhenCovered { return true }
        return shown.isVisible && shown.occlusionState.contains(.visible) && window.isVisible && !window.isMiniaturized
            && window.occlusionState.contains(.visible)
    }

    private func rerun() {
        let runs = AgentPreviews.runs(open: popover != nil, seen: seen, hidden: NSApp.isHidden)
        if runs, timer == nil {
            let made = Timer(timeInterval: AgentPreviews.beat, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(made, forMode: .common)
            timer = made
            tick()
        } else if !runs {
            timer?.invalidate()
            timer = nil
        }
    }

    private func stamp(_ tab: Tab) -> AgentPreviews.Stamp {
        AgentPreviews.Stamp(address: tab.pageAddress?.absoluteString, title: tab.title, loading: tab.loading, progress: Int(tab.progress * 10),
                         acting: tab.agentActing, pointed: AgentPointers.shared.last[tab.id]?.at, driving: tab.driving)
    }

    private func tick() {
        let now = Date()
        if let busy, now.timeIntervalSince(busy.since) > AgentPreviews.stuck { self.busy = nil }
        grid.tiles.forEach { $0.placeCursor(now: now) }
        guard busy == nil else { return }
        var due = Set<Tab.ID>()
        for id in order {
            guard let tab = found[id] else { continue }
            let shot = shots[id]
            if AgentPreviews.due(now: now, last: shot?.at, changed: shot?.stamp != stamp(tab), working: tab.agentActing != nil || tab.loading) {
                due.insert(id)
            }
        }
        guard let id = AgentPreviews.next(order, due: due, after: last), let tab = found[id] else { return }
        last = id
        busy = (id, now)
        let taken = stamp(tab)
        let page = tab.built?.bounds.size ?? .zero
        tab.preview(width: AgentPreviews.width(order.count)) { [weak self] image in
            guard let self, self.busy?.id == id else { return }
            self.busy = nil
            self.shots[id] = (Date(), taken)
            self.captures += 1
            if let image { self.grid.tile(id)?.show(image, page: page) }
        }
    }

    var benchState: [String: Any] {
        ["open": popover != nil, "shown": popover?.isShown ?? false, "runs": timer != nil, "captures": captures,
         "anchor": anchored.map { String(describing: type(of: $0)) } ?? "", "anchorWindow": anchored?.window?.windowNumber ?? 0,
         "anchorBox": anchored.map { view in let box = view.convert(view.bounds, to: nil); return [box.minX, box.minY, box.width, box.height].map(Double.init) } ?? [],
         "appActive": NSApp.isActive, "appHidden": NSApp.isHidden,
         "window": grid.window?.windowNumber ?? 0,
         "size": popover.map { [Double($0.contentSize.width), Double($0.contentSize.height)] } ?? [],
         "tiles": grid.tiles.map(\.benchState)]
    }

    func benchPress(_ index: Int) -> Bool {
        guard grid.tiles.indices.contains(index) else { return false }
        press(grid.tiles[index].tab)
        return true
    }
}

final class AgentPreviewGrid: KitFlippedView {
    private(set) var tiles: [AgentPreviewTile] = []

    func show(_ tabs: [Tab], press: @escaping (Tab) -> Void) {
        let kept = tabs.map { tab in tiles.first { $0.tab === tab } ?? AgentPreviewTile(tab: tab) }
        for tile in tiles where !kept.contains(where: { $0 === tile }) { tile.removeFromSuperview() }
        for tile in kept where tile.superview !== self { addSubview(tile) }
        for tile in kept { tile.press = { [weak tile] in if let tab = tile?.tab { press(tab) } } }
        tiles = kept
        needsLayout = true
    }

    func tile(_ id: Tab.ID) -> AgentPreviewTile? {
        tiles.first { $0.tab.id == id }
    }

    override func layout() {
        super.layout()
        for (index, tile) in tiles.enumerated() { tile.frame = AgentPreviews.frame(index, count: tiles.count) }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Agent Tabs" }
    override func isAccessibilityElement() -> Bool { true }
}

final class AgentPreviewTile: KitHoverView {
    let tab: Tab
    var press: (() -> Void)?
    private let well = KitFlippedView()
    private let picture = CALayer()
    private let rim = CAShapeLayer()
    private let arrow = AgentArrowView()
    private let dot = KitBox(fill: nil, corners: .capsule)
    private let title = KitLabel("", font: .systemFont(ofSize: 12, weight: .medium))
    private let line = KitLabel("", font: .systemFont(ofSize: 11), color: KitColor.muted)
    private var page: CGSize = .zero
    private var drawn: CGSize = .zero
    private var spot: CGPoint?
    private var shade: Double = 0
    private lazy var reads = KitReads { [weak self] in self?.refresh() }

    init(tab: Tab) {
        self.tab = tab
        super.init(frame: .zero)
        wantsLayer = true
        followsPointer = true
        well.wantsLayer = true
        well.layer?.cornerRadius = AgentPreviews.corner
        well.layer?.cornerCurve = .continuous
        well.layer?.masksToBounds = true
        well.layer?.backgroundColor = KitColor.hairline.cgColor
        picture.contentsGravity = .resizeAspectFill
        picture.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        well.layer?.addSublayer(picture)
        rim.fillColor = nil
        rim.lineWidth = 1
        arrow.isHidden = true
        well.addSubview(arrow)
        for view in [well, dot, title, line] as [NSView] { addSubview(view) }
        layer?.addSublayer(rim)
        title.setAccessibilityElement(false)
        line.setAccessibilityElement(false)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }

    func show(_ image: NSImage, page: CGSize) {
        self.page = page
        picture.contents = image
        drawn = image.size
        needsLayout = true
    }

    func refresh() {
        reads.track { paint() }
    }

    private func paint() {
        let link = tab.agentTask.flatMap { AgentLinks.shared.link($0) }
        title.text = Browser.agentTabName(tab)
        line.text = AgentPreviews.line(agent: link?.title ?? "Agent", acting: tab.agentActing)
        dot.fill = AgentCharacter.accentColor(link?.accent ?? 0)
        setAccessibilityLabel(title.text)
        setAccessibilityValue(line.text)
        placeCursor(now: Date())
        needsLayout = true
    }

    func placeCursor(now: Date) {
        let pointer = tab.driving ? nil : AgentPointers.shared.last[tab.id]
        let found = pointer.flatMap { AgentPreviews.spot($0.spot, page: page, picture: well.bounds.size) }
        let opacity = pointer.map { AgentPreviews.cursor($0.at, now: now) } ?? 0
        spot = opacity > 0 ? found : nil
        shade = spot == nil ? 0 : opacity
        guard let pointer, let spot else {
            arrow.isHidden = true
            return
        }
        arrow.isHidden = false
        arrow.colour = AgentCharacter.accentColor(pointer.accent)
        arrow.name = pointer.name
        arrow.typing = pointer.kind == .type
        let size = AgentArrowView.size
        arrow.frame = NSRect(origin: spot, size: NSSize(width: size.width * AgentPreviews.cursorScale, height: size.height * AgentPreviews.cursorScale))
        arrow.bounds = NSRect(origin: .zero, size: size)
        arrow.alphaValue = shade
    }

    override func layout() {
        super.layout()
        let box = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - AgentPreviews.caption))
        well.frame = box
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let height = drawn.width > 0 ? box.width * drawn.height / drawn.width : box.height
        picture.frame = CGRect(x: 0, y: 0, width: box.width, height: height)
        rim.path = KitPath.continuous(box.insetBy(dx: 0.5, dy: 0.5), radius: AgentPreviews.corner)
        rim.strokeColor = (hovering ? KitColor.ink.withAlphaComponent(0.35) : KitColor.hairline).cgColor
        CATransaction.commit()
        placeCursor(now: Date())
        let top = box.maxY + 7
        let side: CGFloat = 7
        let titleHeight = ceil(title.measure(width: bounds.width).height)
        title.frame = kitSnap(NSRect(x: 0, y: top, width: bounds.width, height: titleHeight))
        let lineHeight = ceil(line.measure(width: bounds.width).height)
        let lineTop = top + titleHeight + 1
        dot.frame = kitSnap(NSRect(x: 0, y: lineTop + (lineHeight - side) / 2, width: side, height: side))
        line.frame = kitSnap(NSRect(x: side + 5, y: lineTop, width: max(0, bounds.width - side - 5), height: lineHeight))
    }

    override var isFlipped: Bool { true }

    override func hoverChanged() { needsLayout = true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        !isHidden && frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        press?()
    }

    override func accessibilityPerformPress() -> Bool {
        press?()
        return true
    }

    var benchState: [String: Any] {
        ["tab": String(tab.id.uuidString.prefix(8)).lowercased(), "title": title.text, "line": line.text, "picture": picture.contents != nil,
         "page": [Double(page.width), Double(page.height)],
         "cursor": spot.map { [Double($0.x), Double($0.y)] as Any } ?? NSNull(), "shade": shade,
         "box": [Double(well.bounds.width), Double(well.bounds.height)]]
    }
}
