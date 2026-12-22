import XCTest
@testable import InhoBotCore

final class BubbleSegmentTests: XCTestCase {
    func testChatKeepsLineBreaksAndSplitsOutTables() {
        let message = """
        **Sample question: still open**
        I need one more detail.

        ### The two apps

        | Role | Projects |
        |---|---|
        | Coaching product | Pitch Planner |
        | Player-training product | Touches |

        - Covers one city
        - Includes a calendar
        ---
        Thanks,
        Collab
        """
        XCTAssertEqual(BubbleSegment.of(message), [
            .text([.paragraph("**Sample question: still open**\nI need one more detail."),
                   .heading(level: 3, text: "The two apps")]),
            .table([["Role", "Projects"], ["Coaching product", "Pitch Planner"], ["Player-training product", "Touches"]]),
            .text([.listItem(marker: "•", indent: 0, text: "Covers one city"),
                   .listItem(marker: "•", indent: 0, text: "Includes a calendar")]),
            .rule,
            .text([.paragraph("Thanks,\nCollab")]),
        ])
    }

    func testPlainMessageIsOneParagraphAndDocumentsStillJoinLines() {
        XCTAssertEqual(BubbleSegment.of("Yes\nAnd one more line."), [.text([.paragraph("Yes\nAnd one more line.")])])
        XCTAssertEqual(BubbleSegment.of("---\nHi\n***"), [.text([.paragraph("Hi")])])   // no line at the very top or end
        XCTAssertEqual(MarkdownBlock.parse("one\ntwo"), [.paragraph("one two")])
    }
}
