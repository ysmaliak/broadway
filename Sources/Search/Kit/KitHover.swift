import AppKit

@MainActor
protocol KitHoverHush: NSView {
    var hushesHover: Bool { get }
}

class KitHoverView: NSView {
    var onHover: ((Bool) -> Void)?
    private(set) var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            hoverChanged()
            onHover?(hovering)
        }
    }
    private var area: NSTrackingArea?
    var inert = false { didSet { if inert != oldValue { updateTrackingAreas() } } }
    var followsPointer = false
    var clipsHover = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = nil
        guard !inert else {
            hovering = false
            return
        }
        let made = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(made)
        area = made
        settleHover()
    }

    static var pointerStandIn: (window: NSWindow, point: NSPoint)?
    static var pointerReads = 0

    static func pointer(in window: NSWindow) -> NSPoint {
        if Store.testing {
            pointerReads += 1
            if let standIn = pointerStandIn, standIn.window === window { return standIn.point }
        }
        return window.mouseLocationOutsideOfEventStream
    }

    static func settle(in root: NSView) {
        for view in root.subviews {
            (view as? KitHoverView)?.settleHover()
            settle(in: view)
        }
    }

    var hushedAbove: Bool {
        sequence(first: superview, next: { $0?.superview }).contains { ($0 as? KitHoverHush)?.hushesHover == true }
    }

    private var hushed: Bool {
        isHiddenOrHasHiddenAncestor || hushedAbove
    }

    func settleHover() {
        guard let window, !inert else { return }
        guard !hushed else { return hovering = false }
        let inside = pointerInside(window)
        if inside != hovering { hovering = inside }
    }

    func settleHover(at pointer: NSPoint, hushed above: Bool) {
        guard window != nil, !inert else { return }
        guard !above, !isHiddenOrHasHiddenAncestor else { return hovering = false }
        let inside = pointerInside(pointer)
        if inside != hovering { hovering = inside }
    }

    private func pointerInside(_ window: NSWindow) -> Bool {
        pointerInside(Self.pointer(in: window))
    }

    private func pointerInside(_ pointer: NSPoint) -> Bool {
        let point = convert(pointer, from: nil)
        return bounds.contains(point) && (!clipsHover || visibleRect.contains(point)) && !isHiddenOrHasHiddenAncestor
    }

    func endHover() {
        hovering = false
    }

    override func mouseEntered(with event: NSEvent) {
        guard followsPointer, let window else { return hovering = !inert && !hushed }
        hovering = !inert && !hushed && pointerInside(window)
    }

    override func mouseExited(with event: NSEvent) {
        guard followsPointer, let window else { return hovering = false }
        hovering = !inert && !hushed && pointerInside(window)
    }

    override func viewDidHide() {
        super.viewDidHide()
        hovering = false
    }

    func hoverChanged() {}

    func benchPillHover(_ on: Bool) {
        guard Store.testing else { return }
        hovering = on
    }
}
