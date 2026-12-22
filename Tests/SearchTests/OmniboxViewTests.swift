import AppKit
import Testing
@testable import Search

@Suite(.sharedWorld)
@MainActor
struct OmniboxViewTests {
    private func window(_ view: NSView) -> NSWindow {
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        return window
    }

    private func offer(_ name: String) -> Suggestion {
        Suggestion(key: "\(name).example", title: name, url: URL(string: "https://\(name).example/")!, kind: .visited)
    }

    @Test func theListPlacesHeadsAndRowsUnderEachOther() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let list = FieldListView(browser: browser, rowHeight: 38, headerHeight: 28, measure: "omniboxtest")
        list.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let window = window(list)
        defer { window.close() }

        browser.offers = [offer("a"), offer("b"), offer("c")]
        browser.fieldSections = [FieldSection(title: "First", range: 0..<2), FieldSection(title: "Second", range: 2..<3)]
        list.needsLayout = true
        window.layoutIfNeeded()

        let head = try #require(FieldLayout.frames["omniboxtest.head.First"])
        let first = try #require(FieldLayout.frames["omniboxtest.row.0"])
        let second = try #require(FieldLayout.frames["omniboxtest.row.1"])
        let later = try #require(FieldLayout.frames["omniboxtest.head.Second"])
        let last = try #require(FieldLayout.frames["omniboxtest.row.2"])
        #expect(head.height == 28)
        #expect(first.minY - head.minY == 28)
        #expect(first.minX == 7 && first.width == 586 && first.height == 38)
        #expect(second.minY - first.minY == 38)
        #expect(later.minY - second.minY == 38)
        #expect(last.minY - later.minY == 28)
    }

    @Test func theListFollowsTheOffersItIsShowing() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let list = FieldListView(browser: browser, rowHeight: 38, headerHeight: 28, measure: "omniboxfollow")
        list.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let window = window(list)
        defer { window.close() }
        browser.offers = [offer("a")]
        browser.fieldSections = []
        list.needsLayout = true
        window.layoutIfNeeded()

        browser.offers = [offer("a"), offer("b")]
        let invalidated = list.needsLayout
        window.layoutIfNeeded()

        #expect(invalidated)
        let row = try #require(FieldLayout.frames["omniboxfollow.row.1"])
        #expect(row.height == 38)
    }

    @Test func theChipSizesToTheSiteAndSaysWhatItSearches() throws {
        let site = try #require(SiteSearch.builtIn.first)

        let chip = SiteChipView(site: site)

        #expect(chip.intrinsicContentSize.height == 22)
        #expect(chip.intrinsicContentSize.width > 36)
        #expect(chip.accessibilityLabel() == "Searching \(site.name)")
    }

    @Test func theFieldShowsWhatTheBrowserCompletesAndAsksForActionsInTheMenu() {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let field = AddressTextField(keys: AddressFieldKeys(browser: browser))

        field.update(browser: browser, tab: nil, search: nil, prompt: AddressTextField.prompt, live: false)
        let typedText = field.stringValue
        field.update(browser: browser, tab: nil, search: "rel", prompt: AddressTextField.prompt, live: false)

        #expect(typedText == browser.completed)
        #expect(field.stringValue == "rel")
        #expect(field.placeholderAttributedString?.string == "Search actions")
        #expect(field.delegate === field.keys)
    }

    @Test func theFieldOverAPageLetsClicksThroughOnlyWhileShown() {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let layer = FieldHostLayer(browser: browser)
        layer.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        let window = window(layer)
        defer { window.close() }

        layer.set(false, animated: false)
        window.layoutIfNeeded()

        #expect(layer.hitTest(NSPoint(x: 450, y: 300)) == nil)
        #expect(layer.hitTest(NSPoint(x: 10, y: 590)) == nil)
    }

    private func edited(_ browser: Browser) throws -> (field: AddressTextField, editor: NSTextView, window: NSWindow) {
        let field = AddressTextField(keys: AddressFieldKeys(browser: browser))
        field.frame = NSRect(x: 0, y: 0, width: 400, height: 28)
        let window = window(field)
        window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        return (field, editor, window)
    }

    @Test func aPickedRowSelectsItsAddedTailInUTF16Units() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let (field, editor, window) = try edited(browser)
        defer { window.close() }
        browser.typed = "ที่พัก"
        browser.offers = [Suggestion(key: "ที่พักเชียงใหม่", title: "Stay", url: URL(string: "https://stay.example/")!, kind: .visited)]
        browser.fieldSections = []
        browser.picked = 0

        field.update(browser: browser, tab: nil, search: nil, prompt: AddressTextField.prompt, live: false)

        #expect(field.stringValue == "ที่พักเชียงใหม่")
        #expect(editor.selectedRange() == NSRange(location: 6, length: 9))
    }

    private func compose(_ text: String, in editor: NSTextView) {
        editor.setMarkedText(text, selectedRange: NSRange(location: (text as NSString).length, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    private func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                      context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
    }

    @Test func aCompletionLeavesAnOpenCompositionAlone() throws {
        _ = NSApplication.shared
        Shared.history.forget()
        defer { Shared.history.forget() }
        Shared.history.take(URL(string: "https://gizmo.example/")!, title: "Gizmo", count: 5, last: Date())
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        _ = try #require(browser.placeOffers(for: "gi").ending)
        let (field, editor, window) = try edited(browser)
        defer { window.close() }

        compose("gi", in: editor)
        field.keys.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))

        #expect(editor.hasMarkedText())
        #expect(field.stringValue == "gi")
        #expect(browser.typed == "gi")
    }

    @Test func aPickedRowWaitsForAnOpenCompositionBeforeItFillsTheField() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let (field, editor, window) = try edited(browser)
        defer { window.close() }
        compose("gi", in: editor)
        browser.offers = [offer("gizmo")]
        browser.fieldSections = []
        browser.picked = 0

        field.update(browser: browser, tab: nil, search: nil, prompt: AddressTextField.prompt, live: false)

        #expect(editor.hasMarkedText())
        #expect(editor.string == "gi")
    }

    @Test func escapeTabReturnAndTheArrowsBelongToAnOpenComposition() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let (_, editor, window) = try edited(browser)
        defer { window.close() }
        compose("gi", in: editor)

        let held = try ([53, 48, 36, 76, 123, 124, 125, 126] as [UInt16]).map { ContentView.inputMethodHolds(try key($0), in: window) }
        let shiftTab = ContentView.inputMethodHolds(try key(48, .shift), in: window)
        let commandReturn = ContentView.inputMethodHolds(try key(36, .command), in: window)
        let controlTab = ContentView.inputMethodHolds(try key(48, .control), in: window)
        let letter = ContentView.inputMethodHolds(try key(0), in: window)

        #expect(held == Array(repeating: true, count: 8))
        #expect(shiftTab)
        #expect(!commandReturn)
        #expect(!controlTab)
        #expect(!letter)
    }

    @Test func noKeyIsHeldBackOnceTheCompositionIsCommitted() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let (_, editor, window) = try edited(browser)
        defer { window.close() }
        compose("gi", in: editor)

        editor.unmarkText()
        let escape = try key(53)

        #expect(!ContentView.composing(window))
        #expect(!ContentView.inputMethodHolds(escape, in: window))
    }

    @Test func aKeyTheInputMethodPassesOnGoesBackToBroadwaysOwnKeys() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        var taken: [UInt16] = []
        ContentView.keyHooks[ObjectIdentifier(browser)] = { event in
            taken.append(event.keyCode)
            return nil
        }
        defer {
            ContentView.keyHooks[ObjectIdentifier(browser)] = nil
            ContentView.passedToInputMethod = nil
        }
        let tab = try key(48)
        ContentView.passedToInputMethod = (tab.timestamp, tab.keyCode)

        let first = ContentView.takesBackFromInputMethod(tab, for: browser)
        let again = ContentView.takesBackFromInputMethod(tab, for: browser)

        #expect(first)
        #expect(!again)
        #expect(taken == [48])
    }

    @Test func aKeyThatNeverWentToTheInputMethodIsLeftToTheField() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        var taken: [UInt16] = []
        ContentView.keyHooks[ObjectIdentifier(browser)] = { event in
            taken.append(event.keyCode)
            return nil
        }
        defer {
            ContentView.keyHooks[ObjectIdentifier(browser)] = nil
            ContentView.passedToInputMethod = nil
        }
        let escape = try key(53)
        ContentView.passedToInputMethod = (escape.timestamp + 1, escape.keyCode)

        #expect(!ContentView.takesBackFromInputMethod(escape, for: browser))
        #expect(!ContentView.takesBackFromInputMethod(nil, for: browser))
        #expect(taken.isEmpty)
    }

    private func pageBrowser() -> Browser {
        let browser = Browser(record: WindowRecord())
        browser.open(URL(string: "https://a.example/")!, foreground: true)
        browser.open(URL(string: "https://b.example/")!, foreground: true)
        return browser
    }

    private func drawn(_ view: OmniboxView) -> [String] {
        let seen = view.benchDrawn
        let rows = seen["rows"] as? [String] ?? []
        let heads = seen["heads"] as? [String] ?? []
        return [seen["text"] as? String ?? "", seen["placeholder"] as? String ?? "", seen["bar"] as? String ?? "",
                heads.joined(separator: "|"), rows.joined(separator: "|")]
    }

    @Test func thePanelKeepsWhatItDrewWhileItLeaves() throws {
        _ = NSApplication.shared
        let browser = pageBrowser()
        defer { browser.closeAll() }
        let view = OmniboxView(browser: browser)
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        let window = window(view)
        defer { window.close() }

        browser.edit()
        window.layoutIfNeeded()
        let open = drawn(view)
        browser.dismiss()
        window.layoutIfNeeded()
        let leaving = drawn(view)

        #expect(open[0] == "https://b.example/")
        #expect(open[3] == "This Page")
        #expect(open[4].contains("Copy Address"))
        #expect(browser.typed.isEmpty && !browser.fieldShowing)
        #expect(leaving == open)
        #expect(view.benchDrawn["still"] as? Bool == true)
    }

    @Test func thePanelKeepsWhatWasTypedAndItsRowsWhileItLeaves() throws {
        _ = NSApplication.shared
        let browser = pageBrowser()
        defer { browser.closeAll() }
        let view = OmniboxView(browser: browser)
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        let window = window(view)
        defer { window.close() }

        browser.edit()
        browser.typed = "a.exa"
        window.layoutIfNeeded()
        let open = drawn(view)
        let other = try #require(browser.tabs.first { $0.id != browser.activeID && !$0.isBlank })
        browser.select(other)
        window.layoutIfNeeded()
        let leaving = drawn(view)
        browser.fieldRested()
        window.layoutIfNeeded()
        let rested = drawn(view)

        #expect(open[0].hasPrefix("a.exa"))
        #expect(!browser.fieldShowing)
        #expect(leaving == open)
        #expect(rested == open)
    }

    @Test func openingAgainWhileItLeavesShowsTheFreshField() throws {
        _ = NSApplication.shared
        let browser = pageBrowser()
        defer { browser.closeAll() }
        let view = OmniboxView(browser: browser)
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        let window = window(view)
        defer { window.close() }

        browser.edit()
        browser.typed = "zzqx"
        window.layoutIfNeeded()
        let typed = drawn(view)
        browser.dismiss()
        window.layoutIfNeeded()
        browser.edit()
        window.layoutIfNeeded()
        let again = drawn(view)

        #expect(typed[0] == "zzqx")
        #expect(again[0] == "https://b.example/")
        #expect(again[3] == "This Page")
        #expect(again[4].contains("Copy Address"))
        #expect(view.benchDrawn["still"] as? Bool == false)
    }
}
