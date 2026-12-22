import AppKit
import Testing
@testable import Search

@MainActor
private final class SideAccessibilityElement: NSAccessibilityElement {
    let identifier: String
    let screenFrame: NSRect
    private(set) var frameReads = 0

    init(_ identifier: String, frame: NSRect) {
        self.identifier = identifier
        self.screenFrame = frame
        super.init()
        setAccessibilityLabel(identifier)
        setAccessibilityRole(.button)
    }

    override func accessibilityFrame() -> NSRect {
        frameReads += 1
        return screenFrame
    }
}

@MainActor
@Suite(.sharedWorld)
struct SideAccessibilityTests {
    init() {
        _ = NSApplication.shared
    }

    @Test func sideRowsUseOneFrameSnapshotAndStableRowBands() {
        let document = SideDocumentView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        let first = SideAccessibilityElement("first", frame: NSRect(x: 200, y: 0, width: 30, height: 30))
        let second = SideAccessibilityElement("second", frame: NSRect(x: 100, y: 0.4, width: 30, height: 30))
        let third = SideAccessibilityElement("third", frame: NSRect(x: 0, y: 0.8, width: 30, height: 30))
        document.standIns = { [first, second, third] }

        let children = document.accessibilityChildren()?.compactMap { $0 as? SideAccessibilityElement } ?? []

        #expect(children.map(\.identifier) == ["third", "second", "first"])
        #expect(first.frameReads == 1)
        #expect(second.frameReads == 1)
        #expect(third.frameReads == 1)
    }

    @Test func sidebarIdentifiersStayStableAcrossRepresentations() {
        let id = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!

        #expect(SideAccessibilityID.tab(id) == "sidebar.tab.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
        #expect(SideAccessibilityID.tab(id) == SideAccessibilityID.tab(id))
        #expect(SideAccessibilityID.tab(id) != SideAccessibilityID.group(id))
        #expect(SideAccessibilityID.group(id) != SideAccessibilityID.task(id))
    }

    @Test func aFoldedTaskFolderSaysShutAndAnOpenOneSaysOpen() {
        let heading = TaskFolderHeadingView()
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }

        heading.show(TaskFolder(id: UUID(), name: "Book a table", tabs: [], folded: true, needsYou: false), in: browser)
        let shut = (heading.accessibilityValue() as? String, heading.isAccessibilityExpanded())
        heading.show(TaskFolder(id: UUID(), name: "Book a table", tabs: [], folded: false, needsYou: false), in: browser)

        #expect(shut.0 == "Shut")
        #expect(!shut.1)
        #expect(heading.accessibilityValue() as? String == "Open")
        #expect(heading.isAccessibilityExpanded())
    }

    @Test func aTaskFolderThatNeedsThePersonSaysSoFirst() {
        let heading = TaskFolderHeadingView()
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }

        heading.show(TaskFolder(id: UUID(), name: "Book a table", tabs: [], folded: true, needsYou: true), in: browser)

        #expect(heading.accessibilityValue() as? String == "Needs you, Shut")
    }

    @Test func aStateHeadingUsesTheFoldersWords() {
        let heading = StateHeadingView()

        heading.show(.review, count: 2, folded: true)
        let shut = (heading.accessibilityValue() as? String, heading.isAccessibilityExpanded())
        heading.show(.review, count: 2, folded: false)

        #expect(shut.0 == "Shut")
        #expect(!shut.1)
        #expect(heading.accessibilityValue() as? String == "Open")
        #expect(heading.isAccessibilityExpanded())
    }

    @Test func aFolderHeadingSaysWhetherItIsExpanded() {
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        let heading = GroupHeadingView()

        heading.show(TabGroup(id: UUID(), name: "Trips", collapsed: true), in: browser)
        let shut = (heading.accessibilityValue() as? String, heading.isAccessibilityExpanded())
        heading.show(TabGroup(id: UUID(), name: "Trips", collapsed: false), in: browser)

        #expect(shut.0 == "Shut")
        #expect(!shut.1)
        #expect(heading.accessibilityValue() as? String == "Open")
        #expect(heading.isAccessibilityExpanded())
    }
}
