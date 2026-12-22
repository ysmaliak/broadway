import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
final class HiddenSideHoverTests {
    private var window: NSWindow?
    private var browser: Browser?
    private var restore: (() -> Void)?

    init() {
        addTeardownBlock { await self.tearDown() }
    }

    private func tearDown() async {
        KitHoverView.pointerStandIn = nil
        if let browser { ContentView.forget(browser); browser.closeAll() }
        window?.contentView = nil
        window?.close()
        restore?()
    }

    @Test func aFoldedSidebarAnswersNothingWhereItsRowsWere() async throws {
        let (browser, window) = try await scene()
        let root = try #require(window.contentView)
        let spots = rowSpots(in: root)
        #expect(spots.count >= 8)

        browser.folded = true
        try await settle(window)

        for spot in spots { try await expectQuiet(at: spot, in: window, browser: browser) }
    }

    @Test func aSidebarFoldedFromTheStartAnswersNothingThere() async throws {
        let (browser, window) = try await scene()
        let root = try #require(window.contentView)
        let spots = rowSpots(in: root)
        if let browser = self.browser { ContentView.forget(browser) }
        window.contentView = nil
        browser.folded = true
        window.contentView = ContentView(browser: browser)
        try await settle(window)

        for spot in spots { try await expectQuiet(at: spot, in: window, browser: browser) }
    }

    @Test func aPeekHoversWhileOutAndFallsQuietTheMomentItLeaves() async throws {
        let (browser, window) = try await scene()
        let root = try #require(window.contentView)
        let spots = rowSpots(in: root)
        browser.folded = true
        try await settle(window)

        browser.peek(true)
        try await settle(window)
        let row = try #require(rows(in: root, card: true).first)
        let spot = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: root)
        point(at: spot, in: window)
        #expect(row.hovering, "a row of the peek answers the pointer while the peek is out")
        #expect(hitsSidebar(at: spot, in: window), "a press there lands on the peek")

        browser.peek(false)
        try await Task.sleep(for: .milliseconds(30))
        #expect(!row.hovering, "the row lets go of the pointer as the peek starts to leave")
        #expect(browser.hoverCards.kind == nil)
        let dwell = HoverCards.dwell
        HoverCards.dwell = 0.05
        defer { HoverCards.dwell = dwell }
        point(at: spot, in: window)
        enter(at: spot, in: window)
        let hovering = hoverViews(in: root).filter(\.hovering)
        #expect(hovering.isEmpty, "the pointer over a leaving peek brings no hover back: \(hovering.map { type(of: $0) })")
        try await Task.sleep(for: .milliseconds(120))
        #expect(browser.hoverCards.kind == nil, "no hover card opens over a leaving peek")

        try await settle(window)
        for spot in spots + [spot] { try await expectQuiet(at: spot, in: window, browser: browser) }

        browser.peek(true)
        try await settle(window)
        point(at: spot, in: window)
        #expect(row.hovering, "hover comes back when the peek is out again")
    }

    @Test func foldingTheDockedSidebarStopsItsHoverAtOnce() async throws {
        let (browser, window) = try await scene()
        let root = try #require(window.contentView)
        let row = try #require(rows(in: root, card: false).first)
        let spot = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: root)
        point(at: spot, in: window)
        #expect(row.hovering)

        browser.folded = true
        try await Task.sleep(for: .milliseconds(30))
        root.layoutSubtreeIfNeeded()
        #expect(!row.hovering, "the row lets go of the pointer as the sidebar starts to fold")
        #expect(browser.hoverCards.kind == nil)
        point(at: spot, in: window)
        #expect(!row.hovering)
    }

    @Test func afterAScrollOnlyTheRowUnderThePointerHovers() async throws {
        let (window, spot, list) = try await longList()
        let root = try #require(window.contentView)
        let stride = try step(in: root)

        scroll(list, by: stride)

        let lit = rows(in: root, card: false).filter(\.hovering)
        #expect(lit.count == 1)
        #expect(lit.allSatisfy { $0.convert($0.bounds, to: root).contains(spot) }, "the lit row is the one now under the pointer")
    }

    @Test func aScrollTickReadsThePointerOnce() async throws {
        let (window, _, list) = try await longList()
        let root = try #require(window.contentView)
        #expect(rows(in: root, card: false).count >= 8)

        KitHoverView.pointerReads = 0
        scroll(list, by: 2)

        #expect(KitHoverView.pointerReads == 1)
    }

    private func longList() async throws -> (NSWindow, NSPoint, NSScrollView) {
        let (browser, window) = try await scene()
        for index in 4..<40 {
            browser.newTab()
            browser.tabs.last?.restore(url: URL(string: "https://example.com/garden-\(index)")!, title: "garden \(index)")
        }
        browser.select(browser.tabs[1])
        try await settle(window)
        let root = try #require(window.contentView)
        let row = try #require(sorted(rows(in: root, card: false), in: root).dropFirst(5).first)
        let list = try #require(row.enclosingScrollView)
        let spot = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: root)
        point(at: spot, in: window)
        #expect(row.hovering)
        return (window, spot, list)
    }

    private func sorted(_ rows: [TabRowView], in root: NSView) -> [TabRowView] {
        rows.sorted { $0.convert($0.bounds, to: root).midY > $1.convert($1.bounds, to: root).midY }
    }

    private func step(in root: NSView) throws -> CGFloat {
        let ordered = sorted(rows(in: root, card: false), in: root)
        let first = try #require(ordered.dropFirst(5).first)
        let second = try #require(ordered.dropFirst(6).first)
        return abs(first.convert(first.bounds, to: root).midY - second.convert(second.bounds, to: root).midY)
    }

    private func scroll(_ list: NSScrollView, by distance: CGFloat) {
        let clip = list.contentView
        let target = NSRect(origin: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + distance), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        list.reflectScrolledClipView(clip)
    }

    private func expectQuiet(at spot: NSPoint, in window: NSWindow, browser: Browser) async throws {
        let root = try #require(window.contentView)
        #expect(!hitsSidebar(at: spot, in: window), "a press at \(spot) goes to the page, not the hidden sidebar")
        let live = sidebarViews(in: root).filter { view in
            !view.isHiddenOrHasHiddenAncestor && view.convert(view.bounds, to: root).contains(spot)
                && (!view.trackingAreas.isEmpty || view.toolTip != nil)
        }
        #expect(live.isEmpty, "nothing of the hidden sidebar at \(spot) tracks the pointer or keeps a tooltip: \(live.map { type(of: $0) })")
        let dwell = HoverCards.dwell
        HoverCards.dwell = 0.05
        defer { HoverCards.dwell = dwell }
        point(at: spot, in: window)
        let hovering = hoverViews(in: root).filter(\.hovering)
        #expect(hovering.isEmpty, "nothing of the hidden sidebar at \(spot) hovers: \(hovering.map { type(of: $0) })")
        try await Task.sleep(for: .milliseconds(200))
        #expect(browser.hoverCards.kind == nil, "no hover card opens at \(spot)")
    }

    private func point(at spot: NSPoint, in window: NSWindow) {
        guard let root = window.contentView else { return }
        KitHoverView.pointerStandIn = (window, root.convert(spot, to: nil))
        for view in hoverViews(in: root) { view.updateTrackingAreas() }
    }

    private func enter(at spot: NSPoint, in window: NSWindow) {
        guard let root = window.contentView else { return }
        let at = root.convert(spot, to: nil)
        for view in sidebarViews(in: root) where view.convert(view.bounds, to: root).contains(spot) {
            for area in view.trackingAreas where area.owner === view && area.options.contains(.mouseEnteredAndExited) {
                guard let event = NSEvent.enterExitEvent(with: .mouseEntered, location: at, modifierFlags: [], timestamp: 0,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                         trackingNumber: 0, userData: nil) else { continue }
                view.mouseEntered(with: event)
            }
        }
    }

    private func hitsSidebar(at spot: NSPoint, in window: NSWindow) -> Bool {
        guard let root = window.contentView, let frame = root.superview,
              let hit = frame.hitTest(frame.convert(spot, from: root)) else { return false }
        return sequence(first: hit, next: \.superview).contains { $0 is SideColumnView }
    }

    private func sidebarViews(in root: NSView) -> [NSView] {
        all(SideColumnView.self, in: root).flatMap { [$0] + all(NSView.self, in: $0) }
    }

    private func hoverViews(in root: NSView) -> [KitHoverView] {
        all(SideColumnView.self, in: root).flatMap { all(KitHoverView.self, in: $0) }
    }

    private func rows(in root: NSView, card: Bool) -> [TabRowView] {
        all(SideColumnView.self, in: root).filter { column in
            sequence(first: column as NSView, next: \.superview).contains { $0 is FoldColumnCardView } == card
        }.flatMap { all(TabRowView.self, in: $0) }.filter { !$0.isHiddenOrHasHiddenAncestor && $0.tab != nil }
    }

    private func rowSpots(in root: NSView) -> [NSPoint] {
        rows(in: root, card: false).flatMap { row -> [NSPoint] in
            let box = row.convert(row.bounds, to: root)
            return [NSPoint(x: box.midX, y: box.midY), NSPoint(x: box.maxX - 14, y: box.midY)]
        }
    }

    private func scene() async throws -> (Browser, NSWindow) {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        browser.closeAll()
        let prefs = browser.prefs
        let saved = (prefs.splitView, prefs.sideWidth, prefs.sidePosition, prefs.hoverCards)
        restore = { (prefs.splitView, prefs.sideWidth, prefs.sidePosition, prefs.hoverCards) = saved }
        prefs.splitView = false
        prefs.sideWidth = 258
        prefs.sidePosition = .left
        prefs.hoverCards = true
        for index in 0..<4 {
            browser.newTab()
            browser.tabs.last?.restore(url: URL(string: "https://example.com/garden-\(index)")!, title: "garden \(index)")
        }
        browser.select(browser.tabs[1])
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1000, height: 700),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = ContentView(browser: browser)
        window.orderFrontRegardless()
        self.browser = browser
        self.window = window
        try await settle(window)
        return (browser, window)
    }

    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { sub -> [T] in ((sub as? T).map { [$0] } ?? []) + all(type, in: sub) }
    }

    private func settle(_ window: NSWindow) async throws {
        for _ in 0..<6 {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(150))
        }
    }
}
