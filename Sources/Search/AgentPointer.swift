import AppKit
import Observation

struct AgentPointer: Equatable {
    enum Kind: String { case click, type, press, scroll, hover }

    var target: CGRect
    var kind: Kind
    var at: Date
    var name: String
    var accent: Int

    var spot: CGPoint {
        switch kind {
        case .type: return CGPoint(x: target.minX + min(18, target.width / 2), y: target.midY)
        default: return CGPoint(x: target.midX, y: target.midY)
        }
    }

    static let lingers: TimeInterval = 2

    static func rect(_ said: Any?) -> CGRect? {
        guard let box = said as? [String: Any] else { return nil }
        let number = { (key: String) -> CGFloat? in (box[key] as? NSNumber).map { CGFloat(truncating: $0) } }
        guard let x = number("x"), let y = number("y"), let width = number("width"), let height = number("height"),
              width.isFinite, height.isFinite, x.isFinite, y.isFinite, width >= 0, height >= 0 else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

@MainActor
@Observable
final class AgentPointers {
    static let shared = AgentPointers()

    private(set) var shown: [Tab.ID: AgentPointer] = [:]
    private(set) var last: [Tab.ID: AgentPointer] = [:]

    func point(_ tab: Tab.ID, _ pointer: AgentPointer) {
        shown[tab] = pointer
        last[tab] = pointer
        let at = pointer.at
        DispatchQueue.main.asyncAfter(deadline: .now() + AgentPointer.lingers + 0.05) { [weak self] in
            guard let self, self.shown[tab]?.at == at else { return }
            self.shown[tab] = nil
        }
    }

    func rest(_ tab: Tab.ID) {
        shown[tab] = nil
    }

    func clear(_ tab: Tab.ID) {
        shown[tab] = nil
        last[tab] = nil
    }
}

struct AgentCursor: Equatable {
    enum Activity: String {
        case thinking, reading, typing, clicking, hovering, scrolling, waving

        var mood: AgentCharacter.Mood {
            switch self {
            case .thinking: return .idle
            case .reading, .scrolling: return .reading
            case .typing: return .typing
            case .clicking, .hovering: return .hello
            case .waving: return .waving
            }
        }
    }

    var tab: Tab.ID
    var name: String
    var accent: Int
    var seed: UInt64
    var activity: Activity
    var pointer: AgentPointer?

    @MainActor static func current(_ tab: Tab) -> Self? {
        guard !tab.driving, tab.agentFinished == nil else { return nil }
        let doing = tab.agentActing
        let owned = tab.agent && tab.agentTask != nil
        guard owned || doing != nil else { return nil }
        let link = tab.agentTask.flatMap { AgentLinks.shared.link($0) }
        guard link?.live != false else { return nil }
        var pointer = AgentPointers.shared.shown[tab.id]
        let activity: Activity
        if tab.agentMood == .waving {
            activity = .waving
            pointer = nil
        } else if doing == "Scrolling" {
            activity = .scrolling
            pointer = nil
        } else if let doing, doing.hasPrefix("Pressing") || doing.hasPrefix("Filling") || doing == "Typing" {
            activity = .typing
            if pointer?.kind != .type { pointer = nil }
        } else if let doing, !["Clicking", "Hovering", "Dragging"].contains(doing) {
            activity = .reading
            pointer = nil
        } else {
            switch pointer?.kind {
            case .type, .press: activity = .typing
            case .click: activity = .clicking
            case .hover: activity = .hovering
            case .scroll: activity = .scrolling
            case nil: activity = .thinking
            }
        }
        return Self(tab: tab.id, name: link?.tag() ?? pointer?.name ?? "Agent", accent: link?.accent ?? pointer?.accent ?? 0,
                    seed: link?.seed ?? 0, activity: activity, pointer: pointer)
    }

    static let side: CGFloat = 32

    func frame(in bounds: CGRect) -> CGRect {
        let side = min(Self.side, bounds.width, bounds.height)
        let margin = min(12, (min(bounds.width, bounds.height) - side) / 2)
        let room = bounds.insetBy(dx: margin + side / 2, dy: margin + side / 2)
        var centre = CGPoint(x: room.maxX, y: room.maxY)
        if let pointer, pointer.target.intersects(bounds) {
            let spot = pointer.spot
            // Leave the actual hit point and the text being entered uncovered.
            if activity == .typing {
                let left = pointer.target.minX - side / 2 - 7
                let below = pointer.target.maxY + side / 2 + 7
                if left >= room.minX {
                    centre = CGPoint(x: left, y: spot.y)
                } else {
                    centre.x = spot.x
                    centre.y = below <= room.maxY ? below : pointer.target.minY - side / 2 - 7
                }
            } else {
                centre.x = spot.x + (spot.x + 23 <= room.maxX ? 23 : -23)
                let offset = min(40, max(23, pointer.target.height / 2 + side / 2 + 4))
                centre.y = spot.y + (spot.y + offset <= room.maxY ? offset : -offset)
            }
        } else if activity == .reading {
            centre.y = bounds.minY + bounds.height * 0.36
        } else if activity == .scrolling {
            centre.y = bounds.minY + bounds.height * 0.58
        }
        let x = min(room.maxX, max(room.minX, centre.x))
        let y = min(room.maxY, max(room.minY, centre.y))
        return CGRect(x: x - side / 2, y: y - side / 2, width: side, height: side)
    }
}

final class AgentPointerView: KitFlippedView {
    private let marker = CAShapeLayer()
    private let ripple = CAShapeLayer()
    private let carrier = KitFlippedView()
    let face = AgentCharacterFace()
    private let dots = [CALayer(), CALayer(), CALayer()]
    private(set) var cursor: AgentCursor?
    private var placed: AgentCursor?
    private var reduced = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        for part in [marker, ripple] {
            part.fillColor = nil
            part.lineWidth = 2
            layer?.addSublayer(part)
        }
        ripple.path = CGPath(ellipseIn: CGRect(x: -16, y: -16, width: 32, height: 32), transform: nil)
        ripple.opacity = 0
        carrier.wantsLayer = true
        carrier.clipsToBounds = false
        addSubview(carrier)
        face.onPage = true
        carrier.addSubview(face)
        for (index, dot) in dots.enumerated() {
            dot.frame = CGRect(x: 7 + 7 * index, y: -6, width: 4, height: 4)
            dot.cornerRadius = 2
            dot.borderWidth = 0.65
            dot.borderColor = NSColor.white.cgColor
            carrier.layer?.addSublayer(dot)
        }
        face.loopingChanged = { [weak self] in self?.animateActivity() }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ next: AgentCursor) {
        guard next != cursor || reduced != Motion.reduced else { return }
        cursor = next
        face.seed = next.seed
        face.colour = AgentCharacter.accentColor(next.accent)
        face.mood = next.activity.mood
        setAccessibilityLabel("\(next.name), \(next.activity == .waving ? "needs you" : next.activity.rawValue)")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let cursor, !bounds.isEmpty, let body = carrier.layer else { return }
        let old = placed
        let fresh = old?.tab != cursor.tab
        let changed = fresh || old?.activity != cursor.activity || reduced != Motion.reduced
        reduced = Motion.reduced
        let next = kitSnap(cursor.frame(in: bounds))
        let before = carrier.frame
        let moving = !fresh && !reduced && before != next
        let rendered = body.presentation()?.transform ?? CATransform3DIdentity
        let dx = before.midX + rendered.m41 - next.midX
        let dy = before.midY + rendered.m42 - next.midY
        carrier.frame = next
        face.frame = carrier.bounds
        if let pointer = cursor.pointer, pointer.target.intersects(bounds) {
            let x = pointer.spot.x - next.midX, y = pointer.spot.y - next.midY
            let length = max(1, hypot(x, y))
            face.focus = CGPoint(x: 0.08 * x / length, y: 0.11 * y / length)
        } else {
            face.focus = cursor.activity == .thinking ? CGPoint(x: -0.035, y: -0.075) : nil
        }
        placed = cursor
        if fresh || reduced {
            body.removeAnimation(forKey: "travel")
        } else if moving {
            // Retarget from the visible position, even halfway through the previous spring.
            let from = CATransform3DMakeTranslation(dx, dy, 0)
            let spring = KitSpring(response: cursor.activity == .thinking ? 0.52 : 0.34, damping: 0.91)
            body.add(spring.animation("transform", from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: CATransform3DIdentity)), forKey: "travel")
        }
        if changed { animateActivity() }
        let colour = face.colour.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for dot in dots { dot.backgroundColor = colour }
        marker.isHidden = true
        if fresh || reduced || old?.pointer != cursor.pointer {
            ripple.removeAnimation(forKey: "click")
            marker.removeAnimation(forKey: "mark")
            face.layer?.removeAnimation(forKey: "press")
        }
        guard let pointer = cursor.pointer, pointer.target.intersects(bounds) else { return }
        marker.isHidden = false
        marker.opacity = 1
        if cursor.activity == .typing {
            marker.path = KitPath.continuous(pointer.target.insetBy(dx: -3, dy: -3), radius: 5)
            marker.strokeColor = colour
            marker.fillColor = nil
        } else {
            let spot = pointer.spot
            marker.path = CGPath(ellipseIn: CGRect(x: spot.x - 3, y: spot.y - 3, width: 6, height: 6), transform: nil)
            marker.opacity = reduced ? 0.7 : 0
            if !reduced, old?.pointer != pointer {
                marker.add(frames("opacity", [0, 1, 1, 0], duration: 0.78), forKey: "mark")
            }
            marker.strokeColor = NSColor.white.cgColor
            marker.fillColor = colour
            if cursor.activity == .clicking, old?.pointer != pointer, !reduced {
                ripple.position = spot
                ripple.strokeColor = colour
                click(delay: moving ? 0.16 : 0)
            }
        }
    }

    private func animateActivity() {
        guard let activity = placed?.activity else { return }
        let live = face.looping && !reduced
        let thinking = activity == .thinking
        let curve: KitCurve = live ? .easeOut(0.18) : .none
        for (index, dot) in dots.enumerated() {
            dot.kitAnimate("opacity", to: thinking ? 1 : 0, curve: curve)
            dot.removeAnimation(forKey: "think")
            if live && thinking {
                let bounce = frames("transform.translation.y", [0, -3, 0, 0, 0, 0, 0], duration: 1.5)
                bounce.beginTime = dot.convertTime(CACurrentMediaTime(), from: nil) + Double(index) * 0.13
                bounce.repeatCount = .infinity
                dot.add(bounce, forKey: "think")
            }
        }
        guard let head = face.layer else { return }
        head.removeAnimation(forKey: "float")
        head.kitAnimate("transform.rotation.z", to: activity == .hovering ? -0.16 : 0, curve: curve)
        guard live else { return }
        let drift: CAKeyframeAnimation
        switch activity {
        case .thinking: drift = frames("transform.translation.y", [0, -2, 0], duration: 3.2)
        case .scrolling: drift = frames("transform.translation.y", [0, -5, 4, -3, 3, 0], duration: 1.5)
        default: return
        }
        drift.repeatCount = .infinity
        head.add(drift, forKey: "float")
    }

    private func click(delay: TimeInterval) {
        let start = CACurrentMediaTime() + delay
        let press = frames("transform.scale", [1, 0.79, 1.08, 1], duration: 0.32)
        press.beginTime = face.layer?.convertTime(start, from: nil) ?? 0
        face.layer?.add(press, forKey: "press")
        let pulse = CAAnimationGroup()
        pulse.animations = [frames("transform.scale", [0.25, 1], duration: 0.44),
                            frames("opacity", [0.95, 0], duration: 0.44)]
        pulse.beginTime = ripple.convertTime(start + 0.08, from: nil)
        pulse.duration = 0.44
        ripple.add(pulse, forKey: "click")
    }

    private func frames(_ key: String, _ values: [Double], duration: Double) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values
        animation.duration = duration
        animation.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: values.count - 1)
        return animation
    }
}

extension AgentPointers {
    static func surface(kind: AgentPointer.Kind) -> NSView {
        let view = AgentPointerView()
        let pointer = AgentPointer(target: CGRect(x: 60, y: 50, width: 160, height: 28), kind: kind,
                                   at: Date.distantFuture, name: "Claude", accent: 2)
        let activity: AgentCursor.Activity = kind == .type ? .typing : .clicking
        view.show(AgentCursor(tab: UUID(), name: pointer.name, accent: pointer.accent, seed: 0, activity: activity, pointer: pointer))
        return BenchFloating.sized(view, NSSize(width: 320, height: 140))
    }
}
