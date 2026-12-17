import XCTest
import SwiftUI
@testable import TypeApp

@MainActor
final class EditorPerformanceTests: XCTestCase {
    func testIncrementalBlocksMatchFullScan() {
        var seed: UInt64 = 42
        func random(_ count: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % count
        }
        let tokens = ["", "", "a", "word", " ", "\n", "## Heading\n", "- item\n", "  - nested\n",
                      "~~~\n", "```\n", "> quote\n", "| h |\n| --- |\n| x |\n",
                      "<!-- board -->\n- Todo\n  - Card\n", "<!--", "-->", "|", "#", "é"]
        var text: NSString = ""
        var map = BlockMap(text)
        var ranges = MarkdownStyler.scanBlocks(text)
        var hits = 0
        for step in 0..<1200 {
            let start = random(text.length + 1)
            let removed = min(random(10), text.length - start)
            let token = tokens[random(tokens.count)]
            let next = text.replacingCharacters(in: NSRange(location: start, length: removed), with: token) as NSString
            let range = NSRange(location: start, length: token.utf16.count)
            let delta = range.length - removed
            let full = BlockMap(next)
            let scanned = MarkdownStyler.scanBlocks(next)
            if let edit = BlockRanges.LocalEdit(from: text, to: next, range: range, delta: delta) {
                ranges = ranges.updating(edit)
            } else {
                ranges = MarkdownStyler.scanBlocks(next)
            }
            if let updated = map.updating(to: next, range: range, delta: delta) {
                hits += 1
                map = updated
            } else {
                map = BlockMap(next)
            }
            XCTAssertEqual(ranges, scanned, "Edit \(step)")
            XCTAssertEqual(map.lines, full.lines)
            XCTAssertEqual(map.sections, full.sections)
            XCTAssertEqual(map.items, full.items)
            XCTAssertEqual(map.blocks, full.blocks)
            text = next
        }
        XCTAssertGreaterThan(hits, 0)
    }
}
