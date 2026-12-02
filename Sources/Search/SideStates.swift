import AppKit

final class StateHeadingView: KitHoverView {
    static let height: CGFloat = SideLook.headingHeight
    static let gap: CGFloat = 4
    static let nameTone = 0.72
    static let edge: CGFloat = 10

    var act: (() -> Void)?
    var menuMaker: (() -> NSMenu?)?
    var folder: UUID?
    var curve: KitCurve = .none
    var greys = KitGreys.white { didSet { if greys != oldValue { paint() } } }
    var ink: KitInk = .flat { didSet { if ink != oldValue { applyInk() } } }
    private(set) var state = PullGroup.open
    private(set) var count = 0
    private(set) var folded = false
    private var down = false { didSet { if down != oldValue { paint() } } }

    private var pressing = false
    private let ground = KitPlate(radius: SideLook.cardRowRadius)
    private let words = KitLabel()
    private let chip = SideCountView()
    private let chevron = KitSymbol("chevron.right", style: KitSymbol.Style(size: SideLook.chevron, weight: .semibold), tint: Palette.NS.muted)
    private lazy var turn = KitTurnView(chevron)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(ground)
        words.color = Palette.NS.inkStrong
        words.opacity = Self.nameTone
        words.lines = 1
        words.overflow = .tail
        words.setAccessibilityElement(false)
        chevron.opacity = SideLook.chevronTone
        chevron.setAccessibilityElement(false)
        chip.setAccessibilityElement(false)
        addSubview(words)
        addSubview(turn)
        addSubview(chip)
        turn.turn(to: CGFloat.pi / 2, curve: .none)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func show(_ state: PullGroup, count: Int, folded: Bool) {
        self.state = state
        self.count = count
        let turned = folded != self.folded
        self.folded = folded
        words.runs = [KitLabel.Run(text: state.name, font: .systemFont(ofSize: 13, weight: SideLook.headingWeight))]
        chip.thing = state.rawValue
        chip.count = count
        chip.fold(folded, curve: curve)
        setAccessibilityLabel(state.spoken(count))
        setAccessibilityExpanded(!folded)
        setAccessibilityValue(folded ? "Collapsed" : "Expanded")
        if turned { turn.turn(to: folded ? 0 : CGFloat.pi / 2, curve: curve) }
        needsLayout = true
    }

    override func hoverChanged() {
        paint()
    }

    var lit: Bool { down || hovering }

    private func applyInk() {
        ground.ink = ink
        words.ink = ink
        chevron.ink = ink
        chip.dress(ink)
    }

    private func paint() {
        let fill = lit ? greys.hover : nil
        guard ground.fill != fill else { return }
        ground.fill = fill
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        ground.kitSetFrame(bounds)
        var right = bounds.width - Self.edge
        let wide = chip.width
        chip.kitSetFrame(NSRect(x: right - wide, y: (height - SideCountView.height) / 2, width: wide, height: SideCountView.height))
        if folded { right -= wide + SideCountView.gap }
        let side = chevron.intrinsicContentSize
        let line = ceil(words.intrinsicContentSize.height)
        let lead = SideLook.rowLead
        let width = min(ceil(words.intrinsicContentSize.width), max(0, right - lead - side.width - SideLook.chevronGap))
        words.kitSetFrame(NSRect(x: lead, y: (height - line) / 2, width: width, height: line))
        turn.kitSetFrame(NSRect(x: lead + width + SideLook.chevronGap, y: (height - side.height) / 2, width: side.width, height: side.height))
    }

    override func mouseDown(with event: NSEvent) {
        pressing = true
        down = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard pressing else { return }
        down = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            down = false
            pressing = false
        }
        guard down, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        act?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        menuMaker?()
    }

    override func accessibilityPerformPress() -> Bool {
        act?()
        return true
    }

    var benchFrame: [String: Any] {
        let frame = convert(bounds, to: nil)
        let tall = window?.frame.height ?? 0
        return ["state": state.rawValue, "count": count, "folded": folded, "words": words.text, "lead": words.frame.minX,
                "chevron": !turn.isHidden, "chevronLead": turn.frame.minX, "angle": Double(turn.angle),
                "chip": chip.shown > 0, "chipText": chip.text, "chipTrail": Double(bounds.width - chip.frame.maxX),
                "spoken": accessibilityLabel() ?? "", "expanded": isAccessibilityExpanded(), "lit": lit, "ground": ground.fill != nil,
                "height": Double(bounds.height), "center": [Double(frame.midX), Double(tall - frame.midY)]]
    }
}
