import Foundation
import IOKit.pwr_mgt

final class KeepAwake {
    static let reason = "Broadway is serving agents"
    static let flag = "--allow-sleep"

    private let take: (String) -> UInt32?
    private let give: (UInt32) -> Void
    private let lock = NSLock()
    private var held: UInt32?

    init(take: @escaping (String) -> UInt32? = KeepAwake.assertion, give: @escaping (UInt32) -> Void = { _ = IOPMAssertionRelease($0) }) {
        self.take = take
        self.give = give
    }

    var holding: Bool {
        lock.lock()
        defer { lock.unlock() }
        return held != nil
    }

    func hold() {
        lock.lock()
        defer { lock.unlock() }
        guard held == nil else { return }
        held = take(Self.reason)
    }

    func release() {
        lock.lock()
        defer { lock.unlock() }
        guard let made = held else { return }
        give(made)
        held = nil
    }

    static func assertion(_ reason: String) -> UInt32? {
        var id = IOPMAssertionID(0)
        let made = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
        return made == kIOReturnSuccess ? id : nil
    }
}
