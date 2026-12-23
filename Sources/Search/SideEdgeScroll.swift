import AppKit

@MainActor
final class EdgeScroll {
    struct Room {
        let scroll: NSScrollView
        let seen: NSRect
    }

    static let zone: CGFloat = 44
    static let slowest: CGFloat = 60
    static let fastest: CGFloat = 960

    private var timer: Timer?
    private var last: TimeInterval = 0
    private weak var page: SidePageView?

    static func speed(_ y: CGFloat, top: CGFloat, bottom: CGFloat) -> CGFloat {
        let zone = min(Self.zone, (bottom - top) / 4)
        guard zone > 0 else { return 0 }
        let into = y < top + zone ? y - top - zone : y > bottom - zone ? y - bottom + zone : 0
        guard into != 0 else { return 0 }
        let share = min(1, abs(into) / zone)
        return (slowest + (fastest - slowest) * share * share) * (into < 0 ? -1 : 1)
    }

    func follow(_ page: SidePageView) {
        self.page = page
        guard page.edgeSpeed != 0 else { return stop() }
        guard timer == nil else { return }
        last = ProcessInfo.processInfo.systemUptime
        let made = Timer(timeInterval: 1 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        timer = made
        RunLoop.main.add(made, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func step() {
        let now = ProcessInfo.processInfo.systemUptime
        let past = min(0.05, now - last)
        last = now
        guard let page, page.window != nil, let room = page.dragRoom else { return stop() }
        let speed = page.edgeSpeed
        guard speed != 0 else { return stop() }
        let clip = room.scroll.contentView
        var wanted = clip.bounds
        wanted.origin.y += speed * past
        let target = clip.constrainBoundsRect(wanted).origin
        guard abs(target.y - clip.bounds.minY) > 0.01 else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: target.y))
        room.scroll.reflectScrolledClipView(clip)
    }
}

extension SidePageView {
    var dragRoom: EdgeScroll.Room? {
        if embedded { return onDragRoom?() }
        var seen = listScroll.frame
        seen.size.height = max(0, seen.height - heldRoomNow)
        return EdgeScroll.Room(scroll: listScroll, seen: convert(seen, to: nil))
    }

    var edgeSpeed: CGFloat {
        guard let carry, let handAt, !carry.away, !carry.onPage, let room = dragRoom else { return 0 }
        if lifted(carry.tab), !carry.leftHome { return 0 }
        switch carry.block {
        case .task: return 0
        case .pins: if crossing == nil { return 0 }
        case .loose, .folder: break
        }
        if case .squares? = crossing?.target { return 0 }
        guard handAt.x >= room.seen.minX - PinDrop.sideSlack, handAt.x <= room.seen.maxX + PinDrop.sideSlack else { return 0 }
        return EdgeScroll.speed(-handAt.y, top: -room.seen.maxY, bottom: -room.seen.minY)
    }

    func slidUnderHand() {
        guard preview == nil, let carry, let handAt, !carry.away, !carry.onPage else { return }
        if case .task = carry.block { return }
        let point = convert(handAt, from: nil)
        self.carry?.travel = CGSize(width: point.x - carry.down.x, height: point.y - carry.down.y)
        let tab = carry.tab
        if carry.many.count > 1 {
            dragMany(tab, point)
        } else {
            follow()
            if cross(tab, point, fromPin: carry.block == .pins) {
                clearListDrop()
            } else if carry.block != .pins {
                dragRow(point)
            }
        }
        showDrop()
    }

    func landing(_ place: LoosePlace) -> LoosePlace {
        let carried = (carry?.many ?? []) + (carry.map { [$0.tab] } ?? [])
        return LoosePlace(before: browser.landing(place.before, carrying: Set(carried.map(\.id))))
    }

    func watchEscape() {
        guard let carry, escapeWatch == nil, carry.many.count > 1 || carry.block == .pins || !browser.prefs.splitView else { return }
        escapeWatch = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, NSEvent.pressedMouseButtons & 1 != 0, let self, self.carry != nil else { return event }
            self.cancelCarry()
            return nil
        }
    }

    func dropEscape() {
        if let escapeWatch { NSEvent.removeMonitor(escapeWatch) }
        escapeWatch = nil
    }

    func cancelCarry() {
        guard let carry else { return }
        TearOff.shared.cancelled()
        setAway(false)
        clearListDrop()
        _ = land(carry.tab, nil)
        if carry.block == .pins, let now = browser.squarePins.firstIndex(where: { $0.id == carry.tab.id }), now != carry.from {
            move(carry.tab, .pins, to: carry.from)
        }
        finishCarry()
        letGoOfPress()
    }
}
