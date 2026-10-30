import XCTest
@testable import Splex

final class TaskBriefTests: XCTestCase {
    private let build = ProjectCheck(id: CheckID(), name: "建置", command: "make")

    func testDescriptionOnly() {
        XCTAssertEqual(TaskBrief.launchPrompt(description: "把登入修好", criteria: [], checks: []), "把登入修好")
    }

    func testCriteriaNumbered() {
        XCTAssertEqual(
            TaskBrief.launchPrompt(description: "D", criteria: ["A", "B"], checks: []),
            "D\n\n驗收條件：\n1. A\n2. B")
    }

    func testChecksListed() {
        XCTAssertEqual(
            TaskBrief.launchPrompt(description: "D", criteria: [], checks: [build]),
            "D\n\n完成後 Splex 會在 worktree 依序執行這些檢查，請先自己確認會通過：\n- 建置：make")
    }

    func testBoth() {
        XCTAssertEqual(
            TaskBrief.launchPrompt(description: "D", criteria: ["A"], checks: [build]),
            "D\n\n驗收條件：\n1. A\n\n完成後 Splex 會在 worktree 依序執行這些檢查，請先自己確認會通過：\n- 建置：make")
    }

    func testNormalizedCriteriaDropsBlankLines() {
        XCTAssertEqual(TaskBrief.normalizedCriteria(" A \n\n B\n"), ["A", "B"])
    }
}
