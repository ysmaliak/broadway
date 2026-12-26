import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld, .serialized, .timeLimit(.minutes(5)))
@MainActor
final class LabelRollTests {
    private var windows: [NSWindow] = []

    init() {
        addTeardownBlock { await self.tearDown() }
        Store.settings.set(true, forKey: "roll.testShown")
        Store.settings.set(false, forKey: "motion.testReduced")
    }

    private func tearDown() async {
        for key in ["roll.testShown", "motion.testReduced"] { Store.settings.removeObject(forKey: key) }
        for window in windows { window.contentView = nil }
        windows = []
    }

    private func tick(_ old: String, _ new: String, same: Bool = true, shown: Bool = true,
                      reduced: Bool = false) -> AddressMove {
        AddressMove.tick(old, new, same: same, shown: shown, reduced: reduced)
    }

    private func label(in window: Bool = true) -> KitLabel {
        let made = KitLabel("", font: .monospacedDigitSystemFont(ofSize: 11, weight: .medium), color: KitColor.muted)
        made.frame = NSRect(x: 10, y: 10, width: 120, height: 16)
        guard window else { return made }
        let shown = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: .borderless, backing: .buffered, defer: false)
        shown.isReleasedWhenClosed = false
        shown.contentView?.wantsLayer = true
        shown.contentView?.addSubview(made)
        windows.append(shown)
        return made
    }

    private func pieces(_ label: KitLabel) -> [NSView] { label.rolled?.pieces ?? [] }

    private func coming(_ label: KitLabel) -> [NSView] {
        pieces(label).filter { ($0.layer?.animation(forKey: "glide.opacity") as? CAKeyframeAnimation)?.values?.first as? Int == 0 }
    }

    private func leaving(_ label: KitLabel) -> [NSView] {
        pieces(label).filter { ($0.layer?.animation(forKey: "glide.opacity") as? CAKeyframeAnimation)?.values?.first as? Int == 1 }
    }

    private func rise(_ piece: NSView) -> CGFloat? {
        guard let move = piece.layer?.animation(forKey: "glide.position") as? CABasicAnimation,
              let from = (move.fromValue as? NSValue)?.pointValue, let to = (move.toValue as? NSValue)?.pointValue else { return nil }
        return from.y - to.y
    }

    @Test func floatingSpeedKeepsItsDigitsCentredAndRollsInRateOrder() throws {
        let chrome = FloatChrome()
        chrome.shown = true
        chrome.controllable = true
        let speed = FloatSpeedView(chrome: chrome, action: {})
        speed.frame = FloatLayout.speed(in: NSRect(x: 0, y: 0, width: 260, height: 150))
        let window = FloatKeyBench.host(speed)
        defer { window.contentView = nil }
        let word = try #require(speed.key.label)
        let frame = word.frame
        #expect(pieces(word).isEmpty)
        #expect(word.font == NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold))

        for rate in [1.25, 1.5, 1.75, 2, 0.5, 0.75, 1, 1.1, 3, 2.9] {
            let previous = chrome.rate
            chrome.rate = rate
            FloatKeyBench.settle(speed)

            #expect(word.text == FloatRate.label(rate))
            #expect(speed.key.accessibilityValue() as? String == word.text)
            #expect(word.frame == frame)
            #expect(word.pixelWidth <= word.bounds.width)
            #expect(abs(word.frame.midX - speed.bounds.midX) <= 0.5)
            let travel = try #require(coming(word).first.flatMap(rise))
            #expect(rate > previous ? travel > 0 : travel < 0)
        }

        Store.settings.set(true, forKey: "motion.testReduced")
        chrome.rate = 1.25
        FloatKeyBench.settle(speed)
        #expect(word.text == "1.25×")
        #expect(pieces(word).isEmpty)
    }

    @Test func aGrowingNumberBringsItsNewDigitsUpFromBelow() {
        #expect(tick("9m ago", "10m ago") == .roll(down: true))
        #expect(tick("10", "100") == .roll(down: true))
        #expect(tick("0:59", "1:00") == .roll(down: true))
    }

    @Test func aShrinkingNumberBringsItsNewDigitsDownFromAbove() {
        #expect(tick("10m left", "9m left") == .roll(down: false))
        #expect(tick("12m", "1m") == .roll(down: false))
        #expect(tick("In 3 min", "In 2 min") == .roll(down: false))
    }

    @Test func aChangeThatIsNotANumberComesUpFromBelow() {
        #expect(tick("1m", "Join") == .roll(down: true))
        #expect(tick("59m ago", "1h ago") == .roll(down: true))
        #expect(tick("In 1 min", "Now") == .roll(down: true))
    }

    @Test func onlyTheCharactersThatChangeMove() {
        typealias Part = AddressMove.Ticks.Part

        #expect(AddressMove.Ticks.parts("10m ago", "11m ago") == [Part(old: 0..<1, new: 0..<1, moves: false),
                                                                  Part(old: 1..<2, new: 1..<2, moves: true),
                                                                  Part(old: 2..<7, new: 2..<7, moves: false)])
        #expect(AddressMove.Ticks.parts("9m ago", "10m ago") == [Part(old: 0..<1, new: 0..<2, moves: true),
                                                                 Part(old: 1..<6, new: 2..<7, moves: false)])
        #expect(AddressMove.Ticks.parts("1:59", "2:00") == [Part(old: 0..<1, new: 0..<1, moves: true),
                                                            Part(old: 1..<2, new: 1..<2, moves: false),
                                                            Part(old: 2..<4, new: 2..<4, moves: true)])
    }

    @Test func underReduceMotionTheTextChangesAtOnce() {
        #expect(tick("5m left", "4m left", reduced: true) == .still)
    }

    @Test func aLabelDoesNotRollWhenItFirstAppearsOrIsNotSeen() {
        #expect(tick("", "5m left") == .still)
        #expect(tick("5m left", "4m left", same: false) == .still)
        #expect(tick("5m left", "4m left", shown: false) == .still)
        #expect(tick("4m left", "4m left") == .still)
    }

    @Test func aShownLabelRollsOnlyItsChangedDigitsUpFromBelowWhenTheNumberGrows() {
        let word = label()
        word.roll("9m left", for: "call")
        let first = pieces(word).count

        word.roll("10m left", for: "call")
        word.window?.contentView?.layoutSubtreeIfNeeded()
        let whole = word.measure(width: .greatestFiniteMagnitude).width

        #expect(first == 0)
        #expect(pieces(word).allSatisfy { $0.layer?.masksToBounds == true && $0.clipsToBounds })
        #expect((coming(word) + leaving(word)).allSatisfy { $0.frame.maxX < whole / 2 })
        #expect(word.text == "10m left")
        #expect(word.rolled?.busy == true)
        #expect(pieces(word).count == 3)
        #expect(coming(word).count == 1)
        #expect(leaving(word).count == 1)
        #expect((coming(word).first.flatMap(rise) ?? 0) > 0)
        #expect((leaving(word).first.flatMap(rise) ?? 0) > 0)
        #expect(word.intrinsicContentSize.width > 0)
    }

    @Test func thePiecesOfARollSitOnWholePixelsSoKeptCharactersStaySharp() {
        let word = label()
        word.roll("10m ago", for: "pin")

        word.roll("11m ago", for: "pin")
        let scale = word.window?.backingScaleFactor ?? 1
        func whole(_ x: CGFloat) -> Bool { abs(x * scale - (x * scale).rounded()) < 0.001 }

        #expect(KitLabel.offsets(word.runs).contains { !whole($0) })
        #expect(pieces(word).count == 4)
        #expect(pieces(word).allSatisfy { whole($0.frame.minX) && whole($0.frame.width) })
        #expect(pieces(word).allSatisfy { piece in piece.subviews.allSatisfy { whole($0.frame.minX) } })
    }

    @Test func aShownLabelRollsItsNewDigitsDownFromAboveWhenTheNumberShrinks() {
        let word = label()
        word.roll("10m left", for: "call")

        word.roll("9m left", for: "call")
        word.window?.contentView?.layoutSubtreeIfNeeded()

        #expect(word.text == "9m left")
        #expect((coming(word).first.flatMap(rise) ?? 0) < 0)
    }

    @Test func underReduceMotionALabelChangesAtOnce() {
        Store.settings.set(true, forKey: "motion.testReduced")
        let word = label()
        word.roll("5m left", for: "call")

        word.roll("4m left", for: "call")

        #expect(word.text == "4m left")
        #expect(word.rolled?.busy == false)
    }

    @Test func aLabelNeverRollsOnFirstShowForAnotherThingOrOutOfSight() {
        let word = label()
        word.roll("5m left", for: "call")
        let first = word.rolled?.busy
        word.roll("12m left", for: "another call")
        let other = word.rolled?.busy
        let loose = label(in: false)
        loose.roll("5m left", for: "call")
        loose.roll("4m left", for: "call")
        let hidden = label()
        hidden.roll("5m left", for: "call")
        hidden.isHidden = true
        hidden.roll("4m left", for: "call")
        Store.settings.set(false, forKey: "roll.testShown")
        let away = label()
        away.roll("5m left", for: "call")
        away.roll("4m left", for: "call")

        #expect(first == false)
        #expect(other == false)
        #expect(loose.rolled?.busy == false)
        #expect(hidden.rolled?.busy == false)
        #expect(away.rolled?.busy == false)
        #expect([word.text, loose.text, hidden.text, away.text] == ["12m left", "4m left", "4m left", "4m left"])
    }

    private func centred() -> (NSView, PinMeetingBadgeView) {
        let badge = PinMeetingBadgeView(browser: nil)
        let host = BadgeHost(badge)
        host.frame = NSRect(x: 20, y: 10, width: 120, height: 30)
        let shown = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: .borderless, backing: .buffered, defer: false)
        shown.isReleasedWhenClosed = false
        shown.contentView?.wantsLayer = true
        shown.contentView?.addSubview(host)
        windows.append(shown)
        return (host, badge)
    }

    private func show(_ text: String, on badge: PinMeetingBadgeView, in host: NSView) {
        badge.show(.countdown(text), title: "", for: "meeting")
        host.needsLayout = true
        host.window?.contentView?.layoutSubtreeIfNeeded()
    }

    private func place(of index: Int, in word: KitLabel) -> CGFloat {
        word.convert(NSPoint(x: KitLabel.offsets(word.runs)[index], y: 0), to: nil).x
    }

    private func capsule(_ badge: PinMeetingBadgeView) -> KitBox? {
        badge.subviews.compactMap { $0 as? KitBox }.first { $0.layer?.animation(forKey: "roll.bounds") != nil }
    }

    @Test(arguments: [("9m", "10m"), ("10m", "9m")])
    func aCentredBadgeStartsItsKeptCharactersWhereTheyWereAndGrowsItsCapsuleWithTheRoll(_ old: String, _ new: String) throws {
        let (host, badge) = centred()
        show(old, on: badge, in: host)
        let word = try #require(badge.content as? KitLabel)
        let before = place(of: old.count - 1, in: word)
        let first = place(of: 0, in: word)
        let oldRuns = word.runs
        let wide = badge.frame.width

        show(new, on: badge, in: host)
        let kept = pieces(word).filter { $0.layer?.animation(forKey: "glide.position") != nil && $0.layer?.animation(forKey: "glide.opacity") == nil }
        let slide = try #require(kept.first?.layer?.animation(forKey: "glide.position") as? CABasicAnimation)
        let from = try #require((slide.fromValue as? NSValue)?.pointValue)
        let to = try #require((slide.toValue as? NSValue)?.pointValue)
        let began = place(of: new.count - 1, in: word) + (from.x - to.x)
        let ground = try #require(capsule(badge))
        let grow = try #require(ground.layer?.animation(forKey: "roll.bounds") as? CABasicAnimation)
        let grewFrom = try #require((grow.fromValue as? NSValue)?.rectValue)

        #expect(kept.count == 1)
        #expect(abs(began - before) < 0.5)
        #expect(abs((leaving(word).first.map { start(of: 0, in: $0, runs: oldRuns) } ?? .infinity) - first) < 0.5)
        #expect(abs(grow.duration - slide.duration) < 0.0001)
        #expect(abs(grewFrom.width - wide) < 0.5)
        #expect(abs(ground.frame.width - badge.frame.width) < 0.5)
        #expect(ground.layer?.animation(forKey: "roll.position") != nil)
    }

    private func start(of index: Int, in piece: NSView, runs: [KitLabel.Run]) -> CGFloat {
        guard let copy = piece.subviews.first else { return .infinity }
        return copy.convert(NSPoint(x: KitLabel.offsets(runs)[index], y: 0), to: nil).x
    }

    @Test func theDigitsOfAChipAnchoredOnItsRightStayPutWhileTheChipGrowsAroundThem() throws {
        let chip = SideCountView()
        let host = ChipHost(chip)
        host.frame = NSRect(x: 20, y: 10, width: 120, height: 30)
        let shown = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: .borderless, backing: .buffered, defer: false)
        shown.isReleasedWhenClosed = false
        shown.contentView?.wantsLayer = true
        shown.contentView?.addSubview(host)
        windows.append(shown)
        chip.count = 9
        chip.fold(true, curve: .none)
        host.needsLayout = true
        shown.contentView?.layoutSubtreeIfNeeded()

        chip.count = 10
        host.needsLayout = true
        shown.contentView?.layoutSubtreeIfNeeded()
        let box = try #require(chip.subviews.compactMap { $0 as? KitBox }.first)
        let tally = try #require(box.subviews.compactMap { $0 as? KitLabel }.first)
        let layer = try #require(box.layer)
        let grow = try #require(layer.animation(forKey: "roll.bounds") as? CABasicAnimation)
        let move = try #require(layer.animation(forKey: "roll.position") as? CABasicAnimation)
        let grewFrom = try #require((grow.fromValue as? NSValue)?.rectValue)
        let movedFrom = try #require((move.fromValue as? NSValue)?.pointValue)
        let rides = (movedFrom.x - layer.anchorPoint.x * grewFrom.width) - (layer.position.x - layer.anchorPoint.x * layer.bounds.width)
        let holds = pieces(tally).compactMap { $0.layer?.animation(forKey: "roll.stay") as? CABasicAnimation }

        #expect(rides > 1)
        #expect(pieces(tally).count == 2)
        #expect(holds.count == 2)
        #expect(holds.allSatisfy { $0.isAdditive && $0.duration == move.duration })
        #expect(holds.allSatisfy { abs((($0.fromValue as? NSValue)?.pointValue.x ?? 0) + rides) < 0.01 })
        #expect(pieces(tally).allSatisfy { ($0.layer?.animationKeys() ?? []).last == "roll.stay" })
    }

    @Test func aChipAnchoredOnItsRightRollsItsLeavingDigitOutFromWhereItWasAndGrowsWithTheRoll() throws {
        let chip = SideCountView()
        let host = ChipHost(chip)
        host.frame = NSRect(x: 20, y: 10, width: 120, height: 30)
        let shown = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: .borderless, backing: .buffered, defer: false)
        shown.isReleasedWhenClosed = false
        shown.contentView?.wantsLayer = true
        shown.contentView?.addSubview(host)
        windows.append(shown)
        chip.count = 9
        chip.fold(true, curve: .none)
        host.needsLayout = true
        shown.contentView?.layoutSubtreeIfNeeded()
        let tally = try #require(chip.subviews.compactMap { $0 as? KitBox }.first?.subviews.compactMap { $0 as? KitLabel }.first)
        let was = place(of: 0, in: tally)
        let oldRuns = tally.runs
        let wide = chip.frame.width

        chip.count = 10
        host.needsLayout = true
        shown.contentView?.layoutSubtreeIfNeeded()
        let gone = try #require(leaving(tally).first)
        let box = try #require(chip.subviews.compactMap { $0 as? KitBox }.first)
        let grow = try #require(box.layer?.animation(forKey: "roll.bounds") as? CABasicAnimation)
        let grewFrom = try #require((grow.fromValue as? NSValue)?.rectValue)

        #expect(chip.frame.width > wide)
        #expect(abs(start(of: 0, in: gone, runs: oldRuns) - was) < 0.5)
        #expect(abs(grewFrom.width - wide) < 0.5)
        #expect(coming(tally).count == 1)
    }

    @Test func aLabelMovedWithItsRowRidesAlongInsteadOfStayingBehind() {
        let word = label()
        word.roll("4", for: "folder")
        word.window?.contentView?.layoutSubtreeIfNeeded()
        word.roll("5", for: "folder")
        let made = pieces(word).map(\.frame)

        word.setFrameOrigin(NSPoint(x: word.frame.minX + 30, y: word.frame.minY + 30))
        word.window?.contentView?.layoutSubtreeIfNeeded()

        #expect(!made.isEmpty)
        #expect(pieces(word).map(\.frame) == made)
        #expect(pieces(word).allSatisfy { piece in
            guard let move = piece.layer?.animation(forKey: "glide.position") as? CABasicAnimation,
                  let from = (move.fromValue as? NSValue)?.pointValue, let to = (move.toValue as? NSValue)?.pointValue else { return true }
            return abs(from.x - to.x) < 0.01
        })
    }

    @Test func underReduceMotionACentredBadgeChangesAtOnce() throws {
        Store.settings.set(true, forKey: "motion.testReduced")
        let (host, badge) = centred()
        show("9m", on: badge, in: host)

        show("10m", on: badge, in: host)
        let word = try #require(badge.content as? KitLabel)

        #expect(word.text == "10m")
        #expect(word.rolled?.busy == false)
        #expect(capsule(badge) == nil)
    }

    private func startX(_ view: NSView) -> CGFloat {
        var x = view.convert(view.bounds, to: nil).minX
        var at: NSView? = view
        while let here = at {
            for key in here.layer?.animationKeys() ?? [] {
                guard let move = here.layer?.animation(forKey: key) as? CABasicAnimation else { continue }
                if move.keyPath == "position", let from = (move.fromValue as? NSValue)?.pointValue {
                    let to = (move.toValue as? NSValue)?.pointValue ?? .zero
                    x += move.isAdditive ? from.x : from.x - to.x
                } else if move.keyPath == "transform.translation.x", let from = move.fromValue as? NSNumber {
                    x += CGFloat(from.doubleValue)
                }
            }
            at = here.superview
        }
        return x
    }

    private func shown(_ host: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 60), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.wantsLayer = true
        window.contentView?.addSubview(host)
        windows.append(window)
        return window
    }

    @Test(arguments: [(9, 10), (10, 9)])
    func theCommentBubbleGlidesFromWhereItWasWhileItsCountRolls(_ old: Int, _ new: Int) throws {
        let talk = TalkMarkView()
        talk.thing = "tab"
        let host = TalkHost(talk)
        host.frame = NSRect(x: 20, y: 10, width: 160, height: 30)
        let window = shown(host)
        talk.count = old
        host.needsLayout = true
        window.contentView?.layoutSubtreeIfNeeded()
        let glyph = try #require(talk.subviews.compactMap { $0 as? KitSymbol }.first)
        let number = try #require(talk.subviews.compactMap { $0 as? KitLabel }.first)
        let was = glyph.convert(glyph.bounds, to: nil).minX
        let digit = place(of: 0, in: number)
        let oldRuns = number.runs

        talk.count = new
        host.needsLayout = true
        window.contentView?.layoutSubtreeIfNeeded()
        let now = glyph.convert(glyph.bounds, to: nil).minX
        let move = try #require(glyph.layer?.animation(forKey: "roll.position") as? CABasicAnimation)
        let gone = try #require(leaving(number).first?.subviews.first)
        let goneStart = startX(gone) + KitLabel.offsets(oldRuns)[0]

        #expect(abs(now - was) > 3)
        #expect(abs(startX(glyph) - was) < 0.5)
        #expect(abs(goneStart - digit) < 0.5)
        #expect(move.duration > 0.1)
        #expect(coming(number).count == 1)
    }

    @Test(arguments: [(9, 10), (10, 9)])
    func theLiveFoldersDotHoldsItsPlaceWhileItsCountRolls(_ old: Int, _ new: Int) async throws {
        let browser = Browser(record: WindowRecord())
        browser.leaveFiles()
        browser.prefs.liveFolders = true
        for folder in LiveFolders.shared.folders { LiveFolders.shared.remove(folder.id) }
        defer {
            for folder in LiveFolders.shared.folders { LiveFolders.shared.remove(folder.id) }
            browser.prefs.liveFolders = false
            browser.closeAll()
        }
        let folder = LiveFolders.shared.add(name: "Pull Requests", source: .reviewRequests, space: browser.spaceID)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let keys = (0..<10).map { "https://github.com/acme/rocket/pull/\($0)" }
        func read(_ listed: Int, fresh: Int, minutes: Double) {
            let items = keys.prefix(listed).enumerated().map { index, key in
                LiveItem(key: key, title: key, activity: index < fresh ? start.addingTimeInterval(minutes * 60) : start)
            }
            LiveFolders.shared.apply(.items(Array(items), nil), to: folder.id, now: start.addingTimeInterval(minutes * 60 + 1))
        }
        read(10, fresh: 0, minutes: 0)
        read(10, fresh: old, minutes: 1)
        let status = LiveStatusView(browser: browser, id: folder.id, collapsed: true)
        let host = StatusHost(status)
        host.frame = NSRect(x: 20, y: 10, width: 200, height: 30)
        let window = shown(host)
        func count() -> KitLabel? { status.subviews.compactMap { $0 as? KitLabel }.first { Int($0.text) != nil && !$0.isHidden } }
        for _ in 0..<100 where count()?.text != "\(old)" { try await Task.sleep(for: .milliseconds(10)) }
        host.needsLayout = true
        window.contentView?.layoutSubtreeIfNeeded()
        let dot = try #require(status.subviews.first { $0 is UnseenDotView })
        let label = try #require(count())
        let was = dot.convert(dot.bounds, to: nil).minX
        let digit = place(of: 0, in: label)
        let oldRuns = label.runs

        if new > old { read(10, fresh: new, minutes: 2) } else { read(new, fresh: new, minutes: 2) }
        for _ in 0..<100 where count()?.text != "\(new)" { try await Task.sleep(for: .milliseconds(10)) }
        host.needsLayout = true
        window.contentView?.layoutSubtreeIfNeeded()
        let gone = try #require(leaving(label).first?.subviews.first)

        #expect(label.text == "\(new)")
        #expect(abs(startX(dot) - was) < 0.5)
        #expect(abs(dot.convert(dot.bounds, to: nil).minX - was) < 0.5)
        #expect(abs(startX(gone) + KitLabel.offsets(oldRuns)[0] - digit) < 0.5)
    }

    @Test func theSameTextAgainChangesNothing() {
        let word = label()
        word.roll("3", for: "folder")
        word.roll("4", for: "folder")
        let rolling = pieces(word).count

        word.roll("4", for: "folder")

        #expect(rolling > 0)
        #expect(pieces(word).count == rolling)
    }
}

private final class BadgeHost: NSView {
    let badge: PinMeetingBadgeView

    init(_ badge: PinMeetingBadgeView) {
        self.badge = badge
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(badge)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let size = badge.intrinsicContentSize
        badge.frame = NSRect(x: ((bounds.width - size.width) / 2 * 2).rounded() / 2, y: 4, width: size.width, height: size.height)
    }
}

private final class TalkHost: NSView {
    let talk: TalkMarkView

    init(_ talk: TalkMarkView) {
        self.talk = talk
        super.init(frame: .zero)
        wantsLayer = true
        talk.wantsLayer = true
        addSubview(talk)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let size = talk.intrinsicContentSize
        let wide = ceil(size.width)
        talk.frame = NSRect(x: bounds.width - 10 - wide, y: 6, width: wide, height: size.height)
    }
}

private final class StatusHost: NSView {
    let status: NSView

    init(_ status: NSView) {
        self.status = status
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(status)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let size = status.fittingSize
        status.kitSetFrame(NSRect(x: bounds.width - 10 - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height))
    }
}

private final class ChipHost: NSView {
    let chip: SideCountView

    init(_ chip: SideCountView) {
        self.chip = chip
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(chip)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let width = chip.width
        chip.kitSetFrame(NSRect(x: bounds.width - 10 - width, y: 6, width: width, height: SideCountView.height))
    }
}
