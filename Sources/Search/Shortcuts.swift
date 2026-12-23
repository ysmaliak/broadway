import AppKit
import Observation
import Combine
import WebKit

// Your own keys for the menu commands (Settings › Shortcuts). Only what you
// change is kept, on top of the keys the menus already have, so a browser
// nobody has customised behaves exactly as it always did — and a default
// that changes later still reaches everyone who never touched it.

/// A key and the modifiers held with it.
struct KeyCombo: Codable, Hashable {
    /// A lowercased character, or the name of a key that has none:
    /// left, right, up, down, return, delete, space, f1…f12.
    var key: String
    var command = false
    var shift = false
    var option = false
    var control = false

    init(_ key: String, command: Bool = true, shift: Bool = false, option: Bool = false, control: Bool = false) {
        // ⌘+ is ⇧⌘= on some keyboards and a key of its own on others; both
        // mean the same thing, so both are kept as "+" with nothing about ⇧.
        let plus = key == "=" || key == "+"
        self.key = plus ? "+" : key.lowercased()
        self.shift = plus ? false : shift
        self.command = command
        self.option = option
        self.control = control
    }

    /// The key an event pressed, read the way the keyboard's own layout
    /// names it with nothing held — so ⇧⌘] is "]" with shift, not "}" —
    /// and the top row by where it sits, as ⌘1–⌘9 are.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let named = KeyCombo.names[event.keyCode] ?? ContentView.digits[event.keyCode].map(String.init)
        let key = named ?? event.shortcutKey
        guard !key.isEmpty else { return nil }
        self.init(key, command: flags.contains(.command), shift: flags.contains(.shift),
                  option: flags.contains(.option), control: flags.contains(.control))
    }

    private static let names: [UInt16: String] = [
        123: "left", 124: "right", 125: "down", 126: "up", 36: "return", 76: "return",
        51: "delete", 117: "delete", 49: "space", 48: "tab", 53: "escape",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8",
        101: "f9", 109: "f10", 103: "f11", 111: "f12",
    ]

    private static let symbols: [String: String] = [
        "left": "←", "right": "→", "up": "↑", "down": "↓", "return": "↩", "delete": "⌫", "space": "Space",
        "tab": "⇥", "escape": "⎋",
    ]

    /// As a menu shows it: ⌃⌥⇧⌘ then the key.
    var display: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "")
            + (KeyCombo.symbols[key] ?? key.uppercased())
    }

    /// `combo` pressed against the switcher's `key`: nil when it isn't that
    /// key, true when it is with ⇧ added (back through the switcher).
    static func recentSwitch(_ combo: KeyCombo, key: KeyCombo?) -> Bool? {
        guard let key else { return nil }
        if combo == key { return false }
        var unshifted = combo
        unshifted.shift = false
        return combo.shift && !key.shift && unshifted == key ? true : nil
    }

    var isFunctionKey: Bool { key.count > 1 && key.hasPrefix("f") && Int(key.dropFirst()) != nil }

    /// A key alone, or with only ⇧, is typing — never a shortcut.
    var isUsable: Bool { command || option || control || isFunctionKey }

    /// macOS's own, the ones every text field relies on, and the ones Search
    /// keeps for itself: ⌘1–⌘9 for tabs, Tab alone, with ⇧ or with ⌘, and
    /// Escape with anything. Not ours to give, and so never taken from the
    /// Mac. Tab with ⌃ or ⌥ is a key like another: ⌃Tab is the recent-tabs
    /// switcher's until it is given to something else, as in Arc.
    static func isReserved(_ combo: KeyCombo) -> Bool {
        reserved(combo) != nil
    }

    static func reserved(_ combo: KeyCombo) -> String? {
        let system: Set<KeyCombo> = [
            KeyCombo("q"), KeyCombo("q", option: true), KeyCombo("q", control: true),
            KeyCombo("q", shift: true), KeyCombo("q", shift: true, option: true),
            KeyCombo("h"), KeyCombo("h", option: true), KeyCombo("m"), KeyCombo("m", option: true),
            KeyCombo("c"), KeyCombo("v"), KeyCombo("x"), KeyCombo("a"), KeyCombo("z"), KeyCombo("z", shift: true),
            KeyCombo("`"), KeyCombo("`", shift: true), KeyCombo("f", control: true),
            KeyCombo("space"), KeyCombo("space", command: false, control: true),
            KeyCombo("space", option: true), KeyCombo("space", command: false, option: true, control: true),
        ]
        if system.contains(combo) { return "macOS uses this key" }
        if [KeyCombo("[", shift: true), KeyCombo("]", shift: true)].contains(combo) { return "Switching tabs uses this key" }
        if [KeyCombo("left"), KeyCombo("right")].contains(combo) { return "Back and Forward use this key" }
        if combo == KeyCombo("v", shift: true, option: true) { return "Paste and Match Style uses this key" }
        if combo.key == "escape" { return "Escape and Tab can't be shortcuts" }
        if combo.key == "tab", combo.command || !(combo.control || combo.option) { return "Escape and Tab can't be shortcuts" }
        let digit = combo.key.count == 1 && ("1"..."9").contains(combo.key)
        return digit && !combo.option && !combo.shift && combo.command && !combo.control ? "Tabs 1 to 9 use this key" : nil
    }

    static func refused(_ combo: KeyCombo) -> String? {
        if let reason = reserved(combo) { return reason }
        let screenshots: Set<KeyCombo> = [
            KeyCombo("3", shift: true), KeyCombo("4", shift: true), KeyCombo("5", shift: true),
            KeyCombo("3", shift: true, control: true), KeyCombo("4", shift: true, control: true),
        ]
        if screenshots.contains(combo) { return "Screenshots use this key" }
        let missionControl: Set<KeyCombo> = [
            KeyCombo("up", command: false, control: true), KeyCombo("down", command: false, control: true),
            KeyCombo("left", command: false, control: true), KeyCombo("right", command: false, control: true),
        ]
        if missionControl.contains(combo) { return "Mission Control uses this key" }
        return combo == KeyCombo("d", option: true) ? "The Dock uses this key" : nil
    }

    /// Keys an extension never has, wherever Search's own commands are:
    /// closing, and opening a tab or a window, as Chrome keeps them. Yours
    /// to move among Search's commands, not to give to an extension.
    static func isBrowserOnly(_ combo: KeyCombo) -> Bool {
        [KeyCombo("w"), KeyCombo("w", shift: true), KeyCombo("w", option: true),
         KeyCombo("t"), KeyCombo("t", shift: true), KeyCombo("n"), KeyCombo("n", shift: true)].contains(combo)
    }
}

/// A menu command, and the key it has unless you give it another.
struct Command: Identifiable {
    enum Section: String, CaseIterable {
        case app = "Broadway", file = "File", edit = "Edit", view = "View", tabs = "Tabs", spaces = "Spaces", bookmarks = "Bookmarks", history = "History", window = "Window"
    }

    let id: String
    let title: String
    let section: Section
    let defaultKey: KeyCombo?
    let run: @MainActor (Browser) -> Void

    init(_ id: String, _ title: String, _ section: Section, _ key: KeyCombo?, _ run: @escaping @MainActor (Browser) -> Void) {
        self.id = id
        self.title = title
        self.section = section
        self.defaultKey = key
        self.run = run
    }

    static func named(_ id: String) -> Command? { byID[id] }
    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    /// The same commands, keys and order as the menus (see App.swift).
    static let all: [Command] = [
        Command("app.settings", "Settings…", .app, KeyCombo(",")) { $0.tuning = true },
        Command("app.passwords", "Passwords", .app, KeyCombo("l", option: true)) { $0.managing = true },
        Command("agent.takeOver", "Take Over from Agent", .view, KeyCombo(".")) { $0.takeOver() },
        Command("agent.handBack", "Hand Back to Agent", .view, nil) { $0.handBack() },
        Command("agent.watch", "Watch Agents", .view, nil) { $0.watchAgents() },

        Command("file.newWindow", "New Window", .file, KeyCombo("n")) { _ in Browsers.newWindow() },
        Command("file.newTab", "New Tab", .file, KeyCombo("t")) { $0.launch() },
        Command("file.newPrivateWindow", "New Private Window", .file, KeyCombo("n", shift: true)) { _ in Browsers.newPrivateWindow() },
        Command("file.reopen", "Reopen Closed Tab", .file, KeyCombo("t", shift: true)) { $0.reopen() },
        Command("file.openAddress", "Open Address…", .file, KeyCombo("l")) { $0.edit() },
        Command("file.closeTab", "Close Tab", .file, KeyCombo("w")) { $0.closeFront() },
        Command("file.closeWindow", "Close Window", .file, KeyCombo("w", shift: true)) { $0.closeWindow() },
        Command("file.import", "Bring Things Over", .file, nil) { $0.bringingIn = "" },
        Command("view.watchReply", "Watch for a Reply", .view, nil) { $0.watchForReply() },
        Command("file.share", "Share…", .file, nil) { $0.share() },
        Command("file.savePage", "Save Page As…", .file, nil) { $0.savePage() },
        Command("file.exportPDF", "Export as PDF…", .file, nil) { $0.exportPDF() },
        Command("file.print", "Print…", .file, KeyCombo("p")) { $0.printPage() },

        Command("field.favorite", "Add Row to Favorites", .edit, KeyCombo("f", shift: true)) { browser in
            if browser.fieldShowing { browser.toggleFavorite() }
        },
        Command("field.favoriteUp", "Move Favorite Up", .edit, KeyCombo("up", control: true)) { browser in
            if browser.fieldShowing { browser.moveFavorite(by: -1) }
        },
        Command("field.favoriteDown", "Move Favorite Down", .edit, KeyCombo("down", control: true)) { browser in
            if browser.fieldShowing { browser.moveFavorite(by: 1) }
        },
        Command("edit.find", "Find on Page…", .edit, KeyCombo("f")) { $0.openFind() },
        Command("edit.findNext", "Find Next", .edit, KeyCombo("g")) { $0.look(forward: true) },
        Command("edit.findPrevious", "Find Previous", .edit, KeyCombo("g", shift: true)) { $0.look(forward: false) },
        Command("edit.useSelectionForFind", "Use Selection for Find", .edit, nil) { $0.useSelectionForFind() },
        Command("edit.copyCleanLink", "Copy Clean Link", .edit, KeyCombo("c", shift: true, option: true)) { $0.copyCleanLink() },
        Command("edit.copyLinkToHighlight", "Copy Link to Highlight", .edit, nil) { $0.copyLinkToHighlight() },
        Command("edit.fillForm", "Fill Whole Form", .edit, KeyCombo("return", command: false, option: true)) { $0.forms.begin() },
        Command("edit.copyForAgent", "Copy for Agent", .edit, KeyCombo("c", control: true)) { $0.copyForAgent() },
        Command("edit.copyPageMarkdown", "Copy Page as Markdown", .edit, nil) { $0.copyPageAsMarkdown() },
        Command("edit.snippets", "Insert Snippet…", .edit, KeyCombo(";")) { $0.enterPlace(.snippets) },

        Command("view.fold", "Hide Sidebar", .view, KeyCombo("s")) { $0.toggleFold() },
        // Every tab group of the space at once, as Arc's folders (⌥⌘[ and ⌥⌘],
        // beside ⌘[ and ⌘], which go back and forward).
        Command("view.foldGroups", "Shut All Folders", .view, KeyCombo("[", option: true)) { $0.foldAllGroups(true) },
        Command("view.unfoldGroups", "Open All Folders", .view, KeyCombo("]", option: true)) { $0.foldAllGroups(false) },
        Command("view.reload", "Reload Page", .view, KeyCombo("r")) { $0.reloadPage() },
        Command("view.reloadOrigin", "Reload Page From Origin", .view, KeyCombo("r", option: true)) { $0.reload(fromOrigin: true) },
        Command("view.float", "Float Video", .view, KeyCombo("p", shift: true)) { $0.toggleFloat() },
        Command("view.sitePanel", "Show Side Panel", .view, nil) { $0.toggleSitePanel() },
        Command("view.siteControls", "Site Controls", .view, KeyCombo("e")) { SiteCardPanel.toggle($0) },
        Command("view.clearSite", "Clear Cookies and Reload", .view, nil) { $0.askToClearSite() },
        Command("view.muteCall", "Mute Call Microphone", .view, KeyCombo("m", control: true)) { $0.muteCall() },
        Command("view.developerMode", "Developer Mode", .view, nil) { $0.toggleDeveloperMode() },
        Command("view.device", "Device Mode", .view, KeyCombo("m", shift: true, option: true)) { $0.toggleDevice() },
        Command("view.developerPanel", "Errors and Network", .view, KeyCombo("k", option: true)) { $0.toggleDeveloperPanel() },
        Command("view.dusk", "Darken This Site", .view, KeyCombo("d", shift: true)) { $0.toggleDusk() },
        Command("view.duskPause", "Pause Darkening", .view, KeyCombo("d", shift: true, option: true)) { $0.pauseDusk() },
        Command("view.hide", "Hide Elements…", .view, KeyCombo("h", shift: true)) { $0.toggleHiding() },
        Command("view.hidden", "Hidden on This Site", .view, KeyCombo("u", shift: true)) { $0.reviewing.toggle() },
        Command("view.zoomIn", "Zoom In", .view, KeyCombo("+")) { $0.zoom(by: 1.1) },
        Command("view.zoomOut", "Zoom Out", .view, KeyCombo("-")) { $0.zoom(by: 1 / 1.1) },
        Command("view.actualSize", "Actual Size", .view, KeyCombo("0")) { $0.resetZoom() },
        Command("view.inspector", "Web Inspector", .view, KeyCombo("i", option: true)) { $0.toggleInspector() },
        Command("view.console", "JavaScript Console", .view, KeyCombo("j", option: true)) { $0.showConsole() },
        Command("view.inspect", "Inspect Element", .view, KeyCombo("c", option: true)) { $0.inspectElement() },
        Command("view.translate", "Translate Page", .view, nil) { browser in
            guard let tab = browser.active, tab.isWeb else { return }
            tab.toggleTranslation()
        },

        Command("tabs.back", "Back", .tabs, KeyCombo("[")) { $0.back() },
        Command("tabs.forward", "Forward", .tabs, KeyCombo("]")) { $0.forward() },
        Command("tabs.next", "Next Tab", .tabs, KeyCombo("down", option: true)) { $0.step(1) },
        // ⌃Tab's switcher, most recently used first, on a key of your own
        // (Arc lets you move it). Held, its ⌃, ⌥ or ⌘ keeps the switcher up;
        // with ⇧ too it walks back. No menu line: the key is read before the
        // menus (see ContentView.take and ShortcutStore.recentSwitch).
        Command(Command.recentTabs, "Switch to Recent Tab", .tabs, KeyCombo("tab", command: false, control: true)) {
            $0.switchTabs(backwards: false)
        },
        Command("tabs.previous", "Previous Tab", .tabs, KeyCombo("up", option: true)) { $0.step(-1) },
        Command("tabs.search", "Search Tabs…", .tabs, KeyCombo("k")) { browser in
            if browser.fieldShowing, !browser.summoning { browser.fieldActions() } else if browser.editing, !browser.offers.isEmpty { browser.stepSummon() } else { browser.summon() }
        },
        // ⌥⌘N, Chrome's on the Mac: ⌃⌘S is the Mac's own Show Sidebar, and
        // sits beside ⌘S, which folds the tabs away.
        Command("tabs.split", "Split Current Page", .tabs, KeyCombo("n", option: true)) { browser in
            guard browser.prefs.splitView else { return }
            browser.startSplit()
        },
        Command("tabs.focusLeftPane", "Focus Left Page", .tabs, KeyCombo("left", control: true)) { browser in
            guard browser.prefs.splitView else { return }
            browser.focusPane(onLeft: true)
        },
        Command("tabs.focusRightPane", "Focus Right Page", .tabs, KeyCombo("right", control: true)) { browser in
            guard browser.prefs.splitView else { return }
            browser.focusPane(onLeft: false)
        },
        Command("tabs.focusOtherPane", "Focus Other Page", .tabs, nil) { browser in
            guard browser.prefs.splitView else { return }
            browser.focusOtherPane()
        },
        Command("tabs.swapSplit", "Swap Pages", .tabs, nil) { browser in
            guard browser.prefs.splitView else { return }
            browser.swapSplit()
        },
        Command("tabs.separateSplit", "Separate Split Tabs", .tabs, nil) { browser in
            guard browser.prefs.splitView, let tab = browser.active else { return }
            browser.detachSplit(tab)
        },
        Command("tabs.rename", "Rename Tab", .tabs, nil) { browser in
            if let tab = browser.active { browser.beginTabRename(tab) }
        },
        Command("tabs.pin", "Pin Tab", .tabs, nil) { $0.togglePinFront() },
        Command("meeting.join", "Join Next Meeting", .tabs, KeyCombo("j", control: true)) { browser in
            if browser.prefs.nextMeeting { browser.joinNextMeeting() }
        },
        Command("meeting.people", "Open with Next Meeting's People", .tabs, KeyCombo("o", control: true)) { browser in
            if browser.prefs.nextMeeting { browser.openWithMeetingPeople() }
        },
        Command("tabs.duplicate", "Duplicate Tab", .tabs, KeyCombo("d")) { $0.duplicate($0.keyTabs) },
        Command("tabs.copyAddress", "Copy Address", .tabs, KeyCombo("c", shift: true)) { $0.copyAddress() },
        Command("tabs.copyMarkdown", "Copy as Markdown Link", .tabs, nil) { $0.copyMarkdownLink() },
        Command("tabs.copyRich", "Copy as Rich Link", .tabs, nil) { $0.copyLinks(.rich) },
        Command("tabs.pickAll", "Pick All Tabs", .tabs, KeyCombo("a", shift: true)) { $0.pickAllTabs() },
        Command("tabs.moveUp", "Move Tab Up", .tabs, KeyCombo("up", shift: true, option: true)) { $0.moveTab(by: -1) },
        Command("tabs.moveDown", "Move Tab Down", .tabs, KeyCombo("down", shift: true, option: true)) { $0.moveTab(by: 1) },
        Command("tabs.newInFolder", "New Tab in Folder", .tabs, nil) { $0.newTabInFolder() },
        Command("tabs.pasteAndGo", "Paste and Go", .tabs, KeyCombo("v", shift: true)) { $0.pasteAndGo() },
        Command("tabs.closeOthers", "Close Other Tabs", .tabs, KeyCombo("w", option: true)) { browser in
            if let tab = browser.active { browser.closeOthers(but: tab) }
        },
        Command("tabs.closeAbove", "Close Tabs Above", .tabs, nil) { browser in
            if let tab = browser.active { browser.closeTabsAbove(tab) }
        },
        Command("tabs.closeBelow", "Close Tabs Below", .tabs, nil) { browser in
            if let tab = browser.active { browser.closeTabsBelow(tab) }
        },
        Command("tabs.mute", "Stop Sound in Tab", .tabs, KeyCombo("m", shift: true)) { $0.pauseMedia() },
        Command("tabs.muteToggle", "Mute Tab", .tabs, nil) { $0.active?.toggleMute() },
        Command("tab.muteOthers", "Mute Other Tabs", .tabs, nil) { $0.muteOtherTabs() },
        Command("tabs.keep", "Keep Tab", .tabs, nil) { browser in
            if let tab = browser.active, tab.agent { browser.keepAgentTab(tab) }
        },
        Command("tabs.openInSidePanel", "Open in Side Panel", .tabs, nil) { browser in
            guard browser.prefs.sitesInPanel, let tab = browser.active, tab.isWeb, !tab.shy else { return }
            browser.openInSidePanel(tab)
        },
        Command("tabs.removeFromFolder", "Remove from Folder", .tabs, nil) { browser in
            guard let tab = browser.active, browser.frontFolder != nil else { return }
            browser.move([tab], toGroup: nil)
        },
        Command("tabs.changeIcon", "Change Icon…", .tabs, nil) { browser in
            guard let tab = browser.active, tab.liveKey == nil, !tab.isBlank, !tab.bench else { return }
            browser.iconPicker.pick(.tab(tab.id))
        },
        Command("tabs.toNewWindow", "Move Tab to New Window", .tabs, KeyCombo("n", shift: true, option: true)) { browser in
            guard let tab = browser.active else { return }
            browser.moveToNewWindow(tab)
        },
        Command("tabs.newFolder", "New Folder", .tabs, nil) { browser in
            browser.newFolder()
        },
        Command("tabs.renameFolder", "Rename Folder", .tabs, nil) { browser in
            if let folder = browser.frontFolder { browser.editingGroupID = folder.id }
        },
        Command("tabs.shutFolder", "Shut Folder", .tabs, nil) { browser in
            if let folder = browser.frontFolder, !folder.live { browser.toggleTabGroup(folder.id) }
        },
        Command("tabs.pinFolder", "Pin Folder", .tabs, nil) { browser in
            guard let folder = browser.frontFolder, !folder.live, folder.parent == nil else { return }
            browser.setFolderPinned(folder.id, !folder.pinned)
        },
        Command("tabs.closeFolder", "Close Folder and Tabs", .tabs, nil) { browser in
            if let folder = browser.frontFolder, !folder.live { browser.closeTabGroupAsking(folder.id) }
        },

        Command("bookmarks.add", "Add This Page", .bookmarks, KeyCombo("b", shift: true)) { $0.bookmarkCurrent() },
        Command("bookmarks.show", "Show Bookmarks", .bookmarks, nil) { $0.bookmarking = true },
        Command("bookmarks.bar", "Show Bookmarks Bar", .bookmarks, nil) { browser in
            browser.prefs.bookmarksBar.toggle()
        },

        Command("history.show", "Show History", .history, KeyCombo("y")) { $0.recalling = true },
        Command("history.downloads", "Downloads", .history, nil) { $0.hoarding = true },
        Command("history.files", "Files", .history, KeyCombo("j", shift: true)) { $0.filing = true },
        Command("history.clearData", "Clear Browsing Data…", .history, KeyCombo("delete", shift: true)) { $0.clearBrowsingData() },
        Command("history.clear", "Clear History…", .history, nil) { $0.askToClear(.history) },
        Command("window.keepOnTop", "Keep Window on Top", .window, nil) { KeepOnTop.toggle($0) },
        Command("window.mergeAll", "Merge All Windows", .window, nil) { WindowMerge.run(into: $0) },
        Command("spaces.next", "Next Space", .spaces, KeyCombo("right", option: true)) { $0.stepSpace(1) },
        Command("spaces.previous", "Previous Space", .spaces, KeyCombo("left", option: true)) { $0.stepSpace(-1) },
        Command("spaces.new", "New Space…", .spaces, nil) { browser in
            if browser.showsSpaces { browser.askForSpace() }
        },
        Command("spaces.rename", "Rename Space…", .spaces, nil) { browser in
            guard browser.showsSpaces else { return }
            let here = browser.space
            Ask.name("Rename Space", placeholder: here.name, initial: here.name, confirm: "Rename") { browser.renameSpace(here.id, to: $0) }
        },
        Command("spaces.editLook", "Edit Look…", .spaces, nil) { browser in
            if browser.showsSpaces { browser.editingLook = true }
        },
    ] + (1...9).map { number in
        Command("spaces.\(number)", "Space \(number)", .spaces,
                KeyCombo(String(number), command: false, control: true)) { browser in
            browser.goToSpace(index: number - 1)
        }
    } + (1...9).map { number in
        Command("spaces.send.\(number)", "Send to Space \(number)", .spaces,
                KeyCombo(String(number), command: false, shift: true, control: true)) { browser in
            browser.sendToSpace(index: number - 1)
        }
    }

    @MainActor static func available(_ id: String, in browser: Browser) -> Bool {
        guard let command = named(id) else { return false }
        return available(command, in: browser)
    }

    @MainActor static func available(_ command: Command, in browser: Browser) -> Bool {
        switch command.id {
        case "file.reopen":
            guard !(browser.ghosts.isEmpty && Browsers.lastClosedAt == nil) else { return false }
        case "file.share", "file.savePage", "file.exportPDF", "file.print",
             "edit.copyPageMarkdown", "edit.fillForm":
            guard browser.active?.isWeb == true else { return false }
        case "edit.find":
            guard browser.active?.isWeb == true || browser.active?.page?.kind == .settings else { return false }
        case "edit.findNext", "edit.findPrevious":
            guard browser.canFindAgain else { return false }
        case "edit.useSelectionForFind":
            guard browser.canUseSelectionForFind else { return false }
        case "edit.copyCleanLink":
            guard !(browser.active?.isBlank ?? true) else { return false }
        case "edit.copyLinkToHighlight":
            guard browser.canCopyLinkToHighlight else { return false }
        case "view.foldGroups":
            guard browser.canFoldAllGroups else { return false }
        case "view.unfoldGroups":
            guard browser.canUnfoldAllGroups else { return false }
        case "view.muteCall":
            guard browser.callToMute != nil else { return false }
        case "view.dusk":
            guard browser.canDusk else { return false }
        case "view.hide":
            guard browser.active?.isWeb == true else { return false }
        case "view.reload":
            guard browser.active?.isBlank == false || browser.pickedTabs.count > 1 else { return false }
        case "view.reloadOrigin":
            guard browser.active?.isBlank == false else { return false }
        case "view.float":
            guard browser.canFloat else { return false }
        case "tabs.next", "tabs.previous":
            guard browser.canStep else { return false }
        case "tabs.back":
            guard browser.backGoes(browser.active) else { return false }
        case "tabs.forward":
            guard browser.active?.canGoForward == true else { return false }
        case "tabs.split":
            guard browser.active != nil, browser.active?.bench != true else { return false }
        case "tabs.focusLeftPane", "tabs.focusRightPane", "tabs.swapSplit", "tabs.separateSplit":
            guard browser.activeSplit != nil else { return false }
        case "tabs.newFolder":
            guard !browser.isPrivate else { return false }
        case "tabs.pickAll":
            guard !browser.pickableTabs.isEmpty else { return false }
        case "tabs.moveUp", "tabs.moveDown":
            guard browser.active != nil else { return false }
        default:
            break
        }
        if command.section == .spaces {
            guard browser.showsSpaces else { return false }
            if let number = spaceNumber(command.id) {
                guard browser.spaces.indices.contains(number - 1) else { return false }
                if command.id.hasPrefix("spaces.send.") {
                    guard browser.spaces[number - 1].id != browser.spaceID else { return false }
                }
                return true
            }
            if spaceSteps.contains(command.id) { return browser.spaces.count > 1 }
        }
        if split.contains(command.id), !browser.prefs.splitView { return false }
        if dusk.contains(command.id), !browser.prefs.darkensPages { return false }
        if meeting.contains(command.id), !browser.prefs.nextMeeting { return false }
        return true
    }
}

/// What you've changed, on top of the defaults: a new key, or none. One for
/// the app, whichever window the key is pressed in. Only Settings › Shortcuts
/// changes it: no page and no extension can.
@MainActor
@Observable
final class ShortcutStore {
    static let shared = ShortcutStore()

    private struct Override: Codable, Equatable { var key: KeyCombo? }

    private var changed: [String: Override]
    /// A key is being typed into Settings; the app's own keys stand aside.
    var recording = false
    /// The key each extension command came with, as its extension loaded
    /// (see `adopt`), by its id here: "ext:" + extension + ":" + command.
    @ObservationIgnored private var manifest: [String: Override] = [:]

    init() {
        // Read with the same rules the Settings box keeps: a key that isn't
        // ours to give stays the Mac's, whatever the file says.
        var saved = Store.settings.data(forKey: "shortcuts")
            .flatMap { try? JSONDecoder().decode([String: Override].self, from: $0) } ?? [:]
        if let old = saved.removeValue(forKey: "file.newPrivateTab"), saved["file.newPrivateWindow"] == nil {
            saved["file.newPrivateWindow"] = old
        }
        let known = saved.filter { id, _ in id.hasPrefix("ext:") || Command.named(id) != nil }
        changed = known.filter { id, override in
            override.key.map { !KeyCombo.isReserved($0) && !(id.hasPrefix("ext:") && KeyCombo.isBrowserOnly($0)) } ?? true
        }
        if known.count != saved.count { save() }
    }

    func key(for id: String) -> KeyCombo? {
        if let override = changed[id] { return override.key }
        return defaultKey(for: id)
    }

    private func defaultKey(for id: String) -> KeyCombo? {
        guard id.hasPrefix("ext:") else { return Command.named(id)?.defaultKey }
        // What the manifest asked for, while no key of Search's is in the
        // way: checked each time, so moving or resetting one of Search's
        // commands frees or takes an extension's key at once.
        return manifest[id]?.key.flatMap { keepsFromExtensions($0) ? nil : $0 }
    }

    func isChanged(_ id: String) -> Bool { changed[id] != nil }

    /// A press of the recent-tabs switcher's key, and whether it walks back:
    /// its key as set, or the same with ⇧ added. Nil for any other key.
    func recentSwitch(_ event: NSEvent) -> Bool? {
        guard event.type == .keyDown, let combo = KeyCombo(event: event) else { return nil }
        return KeyCombo.recentSwitch(combo, key: key(for: Command.recentTabs))
    }

    /// The modifiers its key is held with — ⌃ for ⌃Tab — which keep the
    /// switcher up until one is let go of.
    var recentHold: NSEvent.ModifierFlags {
        key(for: Command.recentTabs)?.flags.intersection([.command, .option, .control]) ?? .control
    }

    var recentHoldSymbols: String {
        let hold = recentHold
        return (hold.contains(.control) ? "⌃" : "") + (hold.contains(.option) ? "⌥" : "") + (hold.contains(.command) ? "⌘" : "")
    }

    /// Whether the switcher's modifiers are all still down.
    func recentHeld(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection(.deviceIndependentFlagsMask).isSuperset(of: recentHold)
    }

    /// Exactly the switcher's modifiers held, ⇧ aside: the arrows and the
    /// card keys move through it then.
    func recentOnly(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.command, .option, .control]) == recentHold
    }
    var anyChanged: Bool { !changed.isEmpty }
    var changedCount: Int { changed.count }

    /// Changed commands, and Space keys which have no menu to handle their defaults.
    func customCommand(on combo: KeyCombo) -> Command? {
        Command.all.first { (changed[$0.id] != nil || $0.section == .spaces || Command.direct.contains($0.id)) && key(for: $0.id) == combo }
    }

    /// A key an extension may not have: one of the Mac's, or one of
    /// Search's commands has as things stand.
    func keepsFromExtensions(_ combo: KeyCombo) -> Bool {
        KeyCombo.isReserved(combo) || KeyCombo.isBrowserOnly(combo) || Command.all.contains { key(for: $0.id) == combo }
    }

    /// A key the menus had that no command has now: the page's again —
    /// unless you gave it to an extension's command.
    func isFreed(_ combo: KeyCombo) -> Bool {
        guard Command.all.contains(where: { $0.defaultKey == combo && changed[$0.id] != nil }),
              !Command.all.contains(where: { key(for: $0.id) == combo })
        else { return false }
        if extensionCommands().contains(where: { key(for: $0.id) == combo }) { return false }
        return true
    }

    /// The command already on `combo`, other than `id`: one of Search's,
    /// or an extension's.
    func owner(of combo: KeyCombo, except id: String) -> (id: String, title: String)? {
        if let command = Command.all.first(where: { $0.id != id && key(for: $0.id) == combo }) {
            return (command.id, command.title)
        }
        if let other = extensionCommands().first(where: { $0.id != id && key(for: $0.id) == combo }) {
            return (other.id, other.command.title)
        }
        return nil
    }

    /// `combo` for `id`, taken from whichever command had it.
    func assign(_ combo: KeyCombo, to id: String) {
        if let other = owner(of: combo, except: id) { set(nil, for: other.id) }
        set(combo, for: id)
    }

    func clear(_ id: String) { set(nil, for: id) }

    @discardableResult
    func reset(_ id: String) -> (id: String, title: String)? {
        guard let key = defaultKey(for: id) else {
            set(nil, for: id)
            return nil
        }
        let other = owner(of: key, except: id)
        assign(key, to: id)
        return other
    }

    func resetAll() {
        changed = [:]
        save()
        applyExtensions()
    }

    /// Only a difference from the default is kept.
    private func set(_ combo: KeyCombo?, for id: String) {
        changed[id] = combo == defaultKey(for: id) ? nil : Override(key: combo)
        save()
        applyExtensions()
    }

    /// Every extension command's key as it now stands, handed to WebKit: a
    /// change to one of Search's can free or take an extension's.
    private func applyExtensions() {
        for command in extensionCommands() { applied(command.id) }
    }

    /// An extension command's key, handed to WebKit, which matches it.
    private func applied(_ id: String) {
        guard id.hasPrefix("ext:"),
              let command = extensionCommands().first(where: { $0.id == id })?.command else { return }
        let combo = key(for: id)
        command.activationKey = combo?.key
        command.modifierFlags = combo?.flags ?? []
    }

    private func save() {
        if changed.isEmpty {
            Store.settings.removeObject(forKey: "shortcuts")
        } else {
            Store.settings.set(try? JSONEncoder().encode(changed), forKey: "shortcuts")
        }
    }
}

// Extension commands, #189: the keys an extension's manifest asks for, set
// otherwise here as WebKit means them to be — it matches the key it is
// given, and the app keeps it. Only single keys, as a manifest has them.

extension ShortcutStore {
    struct ExtensionCommand {
        let id: String
        let extensionName: String
        let command: WKWebExtension.Command
    }

    /// The commands of every extension loaded, with a name to show.
    func extensionCommands() -> [ExtensionCommand] {
        let names = Dictionary(Extensions.shared.installed.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return Extensions.shared.contexts.sorted { $0.key < $1.key }.flatMap { ext, context in
            context.commands.map {
                ExtensionCommand(id: "ext:\(ext):\($0.id)", extensionName: names[ext] ?? ext, command: $0)
            }
        }
    }

    /// An extension just loaded: the keys it came with noted, and yours
    /// put in their place. A key its manifest asks for that is the Mac's,
    /// or that one of Search's commands has, it doesn't get — as in Chrome,
    /// an extension never has a key the browser uses. Its command is left
    /// without one, for you to give it one in Settings if you like.
    func adopt(_ context: WKWebExtensionContext, id ext: String) {
        for command in context.commands {
            let id = "ext:\(ext):\(command.id)"
            // What WebKit holds is the manifest's on a fresh load, or an
            // update's; once applied here, it is ours, and not taken again.
            let current = KeyCombo(activation: command.activationKey, flags: command.modifierFlags)
            if manifest[id] == nil || current != key(for: id) { manifest[id] = Override(key: current) }
            applied(id)
        }
    }
}

extension KeyCombo {
    /// An extension command's key, as WebKit holds it.
    init?(activation key: String?, flags: NSEvent.ModifierFlags) {
        guard let key, !key.isEmpty else { return nil }
        self.init(key, command: flags.contains(.command), shift: flags.contains(.shift),
                  option: flags.contains(.option), control: flags.contains(.control))
    }

    var flags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if command { flags.insert(.command) }
        if shift { flags.insert(.shift) }
        if option { flags.insert(.option) }
        if control { flags.insert(.control) }
        return flags
    }
}

extension Command {
    /// The recent-tabs switcher's id (⌃Tab unless changed).
    static let recentTabs = "tabs.recent"

    /// Split View's commands: with it off, not listed, and their keys go on
    /// to the page.
    static let split: Set<String> = ["tabs.split", "tabs.focusLeftPane", "tabs.focusRightPane", "tabs.focusOtherPane",
                                     "tabs.swapSplit", "tabs.separateSplit"]
    /// Dark pages': with them off, not listed, and their keys go on to the page.
    static let dusk: Set<String> = ["view.dusk", "view.duskPause"]
    static let meeting: Set<String> = ["meeting.join", "meeting.people"]
    static let direct: Set<String> = ["tabs.pickAll", "tabs.moveUp", "tabs.moveDown", "tabs.toNewWindow"]
    static let folders: Set<String> = ["tabs.newFolder", "tabs.renameFolder", "tabs.shutFolder", "tabs.pinFolder",
                                       "tabs.closeFolder", "tabs.removeFromFolder", "tabs.newInFolder"]
    static let spaceSteps: Set<String> = ["spaces.next", "spaces.previous"]

    static func spaceNumber(_ id: String) -> Int? {
        guard id.hasPrefix("spaces.") else { return nil }
        return id.split(separator: ".").last.flatMap { Int($0) }
    }
}
