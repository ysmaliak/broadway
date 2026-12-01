import CoreGraphics
import Testing
@testable import Search

@Suite
struct CallNotesTests {
    @Test func thePageListOfToastsReadsAsBoxes() {
        let boxes = CallNotes.boxes(#"[{"x":10,"y":20,"w":300,"h":60,"chat":true},{"x":10,"y":90,"w":300,"h":0},{"x":10,"y":100,"w":300,"h":40,"chat":false}]"#)

        #expect(boxes == [
            CallNotes.Box(rect: CGRect(x: 10, y: 20, width: 300, height: 60), chat: true),
            CallNotes.Box(rect: CGRect(x: 10, y: 100, width: 300, height: 40), chat: false),
        ])
    }

    @Test func nothingReadsAsNoToasts() {
        #expect(CallNotes.boxes(nil).isEmpty)
        #expect(CallNotes.boxes("not json").isEmpty)
    }

    @Test func aClickFindsTheToastUnderIt() {
        let boxes = [
            CallNotes.Box(rect: CGRect(x: 10, y: 20, width: 300, height: 60), chat: true),
            CallNotes.Box(rect: CGRect(x: 10, y: 90, width: 300, height: 40), chat: false),
        ]

        #expect(CallNotes.hit(boxes, at: CGPoint(x: 50, y: 40))?.chat == true)
        #expect(CallNotes.hit(boxes, at: CGPoint(x: 50, y: 100))?.chat == false)
        #expect(CallNotes.hit(boxes, at: CGPoint(x: 50, y: 85)) == nil)
    }
}
