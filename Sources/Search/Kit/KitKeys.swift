import AppKit

extension NSWindow {
    @discardableResult
    func kitGiveKeys(to responder: NSResponder) -> Bool {
        if !isKeyWindow, canBecomeKey { makeKey() }
        return makeFirstResponder(responder)
    }
}
