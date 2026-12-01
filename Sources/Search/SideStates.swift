import AppKit

final class StateHeadingView: KitHoverView {
    static let height: CGFloat = 24
    static let gap: CGFloat = 4
    static let size: CGFloat = 11
    static let chevronSize: CGFloat = 8

    var act: (() -> Void)?
    var folder: UUID?
    var curve: KitCurve = .none
    var ink: KitInk = .flat { didSet { if ink != oldValue { words.ink = ink; chevron.ink = ink } } }
    private(set) var state = PullGroup.open
    private(set) var count = 0
    private(set) var folded = false
    private var down = false

    private let words = KitLabel()
    private let chevron = KitSymbol("chevron.right", style: KitSymbol.Style(size: StateHeadingView.chevronSize, weight: .semibold),
                                    tint: Palette.NS.muted)
    private lazy var turn = KitTurnView(chevron)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        words.color = Palette.NS.muted
        words.opacity = SideLook.chevronTone
        words.lines = 1
        words.overflow = .tail
        words.setAccessibilityElement(false)
        chevron.opacity = SideLook.chevronTone
        chevron.setAccessibilityElement(false)
        addSubview(words)
        addSubview(turn)
        turn.isHidden = true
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
        words.runs = [
            KitLabel.Run(text: state.name, font: .systemFont(ofSize: Self.size, weight: .semibold)),
            KitLabel.Run(text: " \(count)", font: .monospacedDigitSystemFont(ofSize: Self.size, weight: .regular)),
        ]
        setAccessibilityLabel(state.spoken(count))
        setAccessibilityExpanded(!folded)
        setAccessibilityValue(folded ? "Collapsed" : "Expanded")
        if turned { turn.turn(to: folded ? 0 : CGFloat.pi / 2, curve: curve) }
        reveal()
        needsLayout = true
    }

    var shows: Bool { hovering || folded }

    private func reveal() {
        let shows = shows
        guard turn.isHidden == shows else { return }
        if window != nil, Motion.kitQuick.animates { turn.layer?.kitTransition(Motion.kitQuick) }
        turn.isHidden = !shows
    }

    override func hoverChanged() {
        reveal()
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let side = chevron.intrinsicContentSize
        let right = bounds.width - SideLook.rowLead
        turn.kitSetFrame(NSRect(x: right - side.width, y: (height - side.height) / 2, width: side.width, height: side.height))
        let line = ceil(words.intrinsicContentSize.height)
        let lead = SideLook.rowLead
        words.kitSetFrame(NSRect(x: lead, y: (height - line) / 2, width: max(0, right - side.width - 6 - lead), height: line))
    }

    override func mouseDown(with event: NSEvent) {
        down = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { down = false }
        guard down, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        act?()
    }

    override func accessibilityPerformPress() -> Bool {
        act?()
        return true
    }

    var benchFrame: [String: Any] {
        let frame = convert(bounds, to: nil)
        let tall = window?.frame.height ?? 0
        return ["state": state.rawValue, "count": count, "folded": folded, "chevron": !turn.isHidden, "words": words.text,
                "lead": words.frame.minX, "spoken": accessibilityLabel() ?? "", "expanded": isAccessibilityExpanded(),
                "center": [Double(frame.midX), Double(tall - frame.midY)]]
    }
}
