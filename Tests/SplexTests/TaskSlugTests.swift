import XCTest
@testable import Splex

final class TaskSlugTests: XCTestCase {
    func testSlugLowercasesAndJoinsWithHyphens() {
        XCTAssertEqual(TaskSlug.slug(from: "Fix Login  Bug!"), "fix-login-bug")
    }

    func testSlugTrimsHyphensAndLimitsLength() {
        XCTAssertEqual(TaskSlug.slug(from: "--a/b--"), "a-b")
        XCTAssertEqual(TaskSlug.slug(from: String(repeating: "x", count: 60))?.count, 40)
        XCTAssertNil(TaskSlug.slug(from: "!!!"))
    }

    /// 名稱全是中文時 slug 為空，改用日期加當天流水號，跳過已經用掉的號碼。
    func testChineseOnlyNameFallsBackToDateSequence() throws {
        var components = DateComponents()
        (components.year, components.month, components.day, components.hour) = (2026, 10, 18, 12)
        let date = try XCTUnwrap(Calendar.current.date(from: components))

        XCTAssertEqual(TaskSlug.resolve(name: "修登入", date: date, existing: []), "20261018-1")
        XCTAssertEqual(TaskSlug.resolve(name: "修登入", date: date, existing: ["20261018-1"]), "20261018-2")
        XCTAssertEqual(TaskSlug.resolve(name: "Fix login", date: date, existing: []), "fix-login")
    }

    /// 日期編號也跳過 `isTaken` 回報已被占用的（例如資料夾已存在）；英數字名稱不受影響，衝突由預覽回報。
    func testDateNumberSkipsTakenSlugs() throws {
        var components = DateComponents()
        (components.year, components.month, components.day, components.hour) = (2026, 10, 18, 12)
        let date = try XCTUnwrap(Calendar.current.date(from: components))

        XCTAssertEqual(
            TaskSlug.resolve(name: "修登入", date: date, existing: ["20261018-1"], isTaken: { $0 == "20261018-2" }),
            "20261018-3")
        XCTAssertEqual(TaskSlug.resolve(name: "Fix login", date: date, existing: [], isTaken: { _ in true }), "fix-login")
    }

    func testBranchAndWorktreePath() {
        XCTAssertEqual(TaskSlug.branch(for: "a"), "task/a")
        XCTAssertEqual(TaskSlug.worktreePath(for: "a", repositoryRoot: "/w/splex"), "/w/splex.worktrees/a")
        XCTAssertEqual(TaskSlug.worktreePath(for: "a", repositoryRoot: "/w/splex/"), "/w/splex.worktrees/a",
                       "結尾的斜線不影響")
    }
}
