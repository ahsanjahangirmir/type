import XCTest
import SwiftUI
@testable import TypeApp

/// The block map: sections, list items and the blocks a page is made of.
final class BlockMapTests: XCTestCase {
    private func text(_ map: BlockMap, _ r: NSRange) -> String { map.text.substring(with: r) }

    func testSectionsRunToTheNextHeadingOfTheSameOrHigherLevel() {
        let md = "# One\n\nintro\n\n## Two\n\nbody\n\n### Three\n\ndeep\n\n## Four\n\nlast\n"
        let map = BlockMap(md)
        XCTAssertEqual(map.sections.map(\.level), [1, 2, 3, 2])
        XCTAssertEqual(text(map, map.sections[1].range), "## Two\n\nbody\n\n### Three\n\ndeep\n\n")
        XCTAssertEqual(text(map, map.sections[1].body), "\nbody\n\n### Three\n\ndeep\n", "the body leaves the blank lines at its end")
        XCTAssertEqual(text(map, map.sections[0].range), md, "a level-1 section runs to the end")
        XCTAssertEqual(text(map, map.sections[3].body), "\nlast\n")
        let three = map.sections[2]
        XCTAssertEqual(map.ancestors(of: three).map(\.level), [1, 2])
        XCTAssertEqual(map.section(containing: (md as NSString).range(of: "deep").location)?.level, 3)
    }

    func testHashLinesInsideCodeFencesAreNotHeadings() {
        let md = "# Real\n\n```sh\n# not a heading\n## nor this\n```\n\n## Also real\n"
        let map = BlockMap(md)
        XCTAssertEqual(map.sections.count, 2)
        XCTAssertEqual(map.blocks.map(\.kind), [.heading(1), .code, .heading(2)])
        XCTAssertEqual(text(map, map.blocks[1].range), "```sh\n# not a heading\n## nor this\n```\n")
    }

    func testNestedListItemsOwnTheirChildren() {
        let md = "- a\n    - a1\n    - a2\n        - a2x\n- b\n\ntext\n"
        let map = BlockMap(md)
        XCTAssertEqual(map.items.count, 5)
        XCTAssertEqual(text(map, map.items[0].range), "- a\n    - a1\n    - a2\n        - a2x\n")
        XCTAssertEqual(text(map, map.items[0].children), "    - a1\n    - a2\n        - a2x\n")
        XCTAssertEqual(text(map, map.items[2].range), "    - a2\n        - a2x\n")
        XCTAssertEqual(map.items[3].parent, 2)
        XCTAssertEqual(map.items[1].parent, 0)
        XCTAssertNil(map.items[4].parent)
        XCTAssertEqual(map.siblings(of: 1), [1, 2])
        XCTAssertEqual(map.siblings(of: 0), [0, 4])
        XCTAssertEqual(map.items[1].children.length, 0)
        XCTAssertEqual(map.blocks.map(\.kind), [.listItem, .listItem, .paragraph])
    }

    func testEveryKindOfBlock() {
        let md = """
        Para one
        still para

        | a | b |
        | --- | --- |
        | 1 | 2 |

        ![pic](x.png)

        ---

        > quote
        > more

        <!-- note
        two lines -->

        ```mermaid
        graph TD
        A --> B
        ```

        <!-- board -->
        - Todo
            - card
        - Done

        last
        """
        let map = BlockMap(md)
        XCTAssertEqual(map.blocks.map(\.kind), [.paragraph, .table, .image, .divider, .quote, .comment, .code, .board, .paragraph])
        XCTAssertEqual(text(map, map.blocks[7].range), "<!-- board -->\n- Todo\n    - card\n- Done\n")
        XCTAssertEqual(text(map, map.blocks[6].range), "```mermaid\ngraph TD\nA --> B\n```\n")
        XCTAssertEqual(text(map, map.blocks[5].range), "<!-- note\ntwo lines -->\n")
        XCTAssertEqual(text(map, map.blocks[8].range), "last")
    }

    func testAFoldedSectionIsOneBlock() {
        let md = "# A\n\none\n\ntwo\n\n# B\n\nthree\n"
        let map = BlockMap(md)
        let blocks = map.blocks(folded: [0])
        XCTAssertEqual(blocks.map(\.kind), [.section, .heading(1), .paragraph])
        XCTAssertEqual(text(map, blocks[0].range), "# A\n\none\n\ntwo\n")
        XCTAssertEqual(map.foldRange(at: 0).map { text(map, $0) }, "\none\n\ntwo\n")
        XCTAssertNil(map.foldRange(at: (md as NSString).range(of: "one").location), "a paragraph doesn't fold")
    }
}

/// Moving blocks past their neighbours, as pure edits of the text.
final class BlockMoverTests: XCTestCase {
    /// Applies a move to `md` with the caret (or selection) on `at`.
    private func moved(_ md: String, _ at: String, length: Int? = nil, _ direction: BlockMover.Direction, folded: Set<Int> = []) -> (String, BlockMover.Move)? {
        let r = (md as NSString).range(of: at)
        precondition(r.location != NSNotFound)
        let sel = NSRange(location: r.location, length: length ?? 0)
        guard let move = BlockMover.move(in: md, selection: sel, direction: direction, folded: folded) else { return nil }
        let out = (md as NSString).replacingCharacters(in: move.range, with: move.text)
        return (out, move)
    }

    func testParagraphsSwapAndKeepTheirSpacing() {
        let md = "one\n\ntwo\n\n\nthree\n"
        XCTAssertEqual(moved(md, "two", .up)?.0, "two\n\none\n\n\nthree\n")
        XCTAssertEqual(moved(md, "two", .down)?.0, "one\n\nthree\n\n\ntwo\n")
        // The caret stays on the moved text.
        let (out, move) = moved(md, "wo", .down)!
        XCTAssertEqual((out as NSString).substring(with: NSRange(location: move.selection.location, length: 2)), "wo")
    }

    func testTheLastLineWithoutANewlineMoves() {
        XCTAssertEqual(moved("one\n\ntwo", "two", .up)?.0, "two\n\none")
        XCTAssertEqual(moved("one\n\ntwo", "one", .down)?.0, "two\n\none")
    }

    func testNothingMovesAtTheEdges() {
        XCTAssertNil(moved("one\n\ntwo\n", "one", .up))
        XCTAssertNil(moved("one\n\ntwo\n", "two", .down))
        XCTAssertNil(moved("\n\none\n", "\n", .up), "nothing on a blank line")
    }

    func testTablesAndCodeMoveWhole() {
        let md = "intro\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\n```\n# code\n```\n"
        XCTAssertEqual(moved(md, "| 1", .up)?.0, "| a | b |\n| --- | --- |\n| 1 | 2 |\n\nintro\n\n```\n# code\n```\n")
        XCTAssertEqual(moved(md, "# code", .up)?.0, "intro\n\n```\n# code\n```\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n")
    }

    func testAFoldedSectionMovesWhole() {
        let md = "# A\n\nalpha\n\n# B\n\nbeta\n"
        let b = (md as NSString).range(of: "# B").location
        // Folded, it passes the block above it like any other block.
        XCTAssertEqual(moved(md, "# B", .up, folded: [b])?.0, "# A\n\n# B\n\nbeta\n\nalpha\n")
        // Two folded sections trade places whole.
        let (out, move) = moved(md, "# B", .up, folded: [0, b])!
        XCTAssertEqual(out, "# B\n\nbeta\n\n# A\n\nalpha\n")
        XCTAssertEqual(move.map(b), 0, "the fold's anchor follows the section")
        // Unfolded, the heading is a line of its own.
        XCTAssertEqual(moved(md, "# B", .up)?.0, "# A\n\n# B\n\nalpha\n\nbeta\n")
    }

    func testListItemsMoveWithTheirChildrenWithinTheirLevel() {
        let md = "- a\n    - a1\n    - a2\n- b\n    - b1\n\nafter\n"
        XCTAssertEqual(moved(md, "- b", .up)?.0, "- b\n    - b1\n- a\n    - a1\n    - a2\n\nafter\n")
        XCTAssertEqual(moved(md, "a2", .up)?.0, "- a\n    - a2\n    - a1\n- b\n    - b1\n\nafter\n")
        XCTAssertNil(moved(md, "a2", .down), "a nested item stays under its parent")
        XCTAssertNil(moved(md, "- b", .down), "an item stays inside its list")
        XCTAssertNil(moved(md, "- a", .up))
    }

    func testNumberedListsKeepCounting() {
        let md = "1. one\n2. two\n    1. inner\n    2. second\n3. three\n"
        XCTAssertEqual(moved(md, "three", .up)?.0, "1. one\n2. three\n3. two\n    1. inner\n    2. second\n")
        XCTAssertEqual(moved(md, "second", .up)?.0, "1. one\n2. two\n    1. second\n    2. inner\n3. three\n")
        let ten = (1...10).map { "\($0). item\($0)" }.joined(separator: "\n") + "\n"
        let (out, move) = moved(ten, "item10", .up)!
        XCTAssertTrue(out.hasSuffix("9. item10\n10. item9\n"), out)
        XCTAssertEqual((out as NSString).substring(with: NSRange(location: move.selection.location, length: 6)), "item10")
    }

    func testASelectionOfSeveralBlocksMovesTogether() {
        let md = "zero\n\none\n\ntwo\n\nthree\n"
        let start = (md as NSString).range(of: "one").location
        let end = NSMaxRange((md as NSString).range(of: "two"))
        let move = BlockMover.move(in: md, selection: NSRange(location: start, length: end - start), direction: .up)!
        let out = (md as NSString).replacingCharacters(in: move.range, with: move.text)
        XCTAssertEqual(out, "one\n\ntwo\n\nzero\n\nthree\n")
        XCTAssertEqual((out as NSString).substring(with: move.selection), "one\n\ntwo")
        // Several list items too.
        let list = "- a\n- b\n- c\n"
        let sel = NSRange(location: 4, length: 6) // "- b\n- c" touched
        let lm = BlockMover.move(in: list, selection: sel, direction: .up)!
        XCTAssertEqual((list as NSString).replacingCharacters(in: lm.range, with: lm.text), "- b\n- c\n- a\n")
    }

    func testMovesStayInsideALimit() {
        let md = "# A\n\nfirst\n\nsecond\n\n# B\n\nthird\n"
        let ns = md as NSString
        let limit = NSRange(location: NSMaxRange(ns.lineRange(for: NSRange(location: 0, length: 0))), length: ns.range(of: "# B").location - 4)
        XCTAssertNil(BlockMover.move(in: md, selection: NSRange(location: ns.range(of: "first").location, length: 0), direction: .up, limit: limit))
        XCTAssertNil(BlockMover.move(in: md, selection: NSRange(location: ns.range(of: "second").location, length: 0), direction: .down, limit: limit))
        XCTAssertNotNil(BlockMover.move(in: md, selection: NSRange(location: ns.range(of: "second").location, length: 0), direction: .up, limit: limit))
    }
}
