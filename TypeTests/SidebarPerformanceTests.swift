import XCTest
@testable import TypeApp

@MainActor
final class SidebarPerformanceTests: XCTestCase {
    func testOnlyTypingRollsTheWordCount() async throws {
        let controller = EditorController()
        func check(_ text: String, words: Int, rolls: Bool) async throws {
            controller.scheduleAnalysis(text)
            for _ in 0..<100 where controller.stats.words != words {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(controller.stats.words, words)
            XCTAssertEqual(controller.rollsWordCount, rolls)
        }
        try await check("one", words: 1, rolls: false)
        try await check("one two", words: 2, rolls: true)
        controller.documentWillLoad()
        controller.scheduleAnalysis("cancelled")
        try await check("another page here", words: 3, rolls: false)
        try await check("another page here now", words: 4, rolls: true)
    }
}
