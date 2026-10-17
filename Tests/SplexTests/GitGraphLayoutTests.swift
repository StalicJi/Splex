import XCTest
@testable import Splex

/// commit graph 的 lane 配置：線性歷史、分支與 merge、平行分支、多個 child、跨分頁接續。
final class GitGraphLayoutTests: XCTestCase {
    private typealias Line = GitGraphRow.Line

    private func commit(_ sha: String, _ parents: String...) -> GitCommit {
        GitCommit(sha: sha, parents: parents, authorName: "", authorEmail: "", authorDate: Date(),
                  decorations: [], subject: sha)
    }

    func testLinearHistoryStaysInOneLane() {
        var layout = GitGraphLayout()
        let rows = layout.rows(for: [commit("c", "b"), commit("b", "a"), commit("a")])

        XCTAssertEqual(rows.map(\.lane), [0, 0, 0])
        XCTAssertEqual(rows[0].upper, [], "最上面的 commit 沒有從上方進來的線")
        XCTAssertEqual(rows[1].upper, [Line(from: 0, to: 0, color: 0)])
        XCTAssertEqual(rows[2].lower, [], "root commit 下方沒有線")
        XCTAssertEqual(Set(rows.map(\.color)), [0])
    }

    /// M 合併 B 與 F，兩者都從 A 分出：F 開第二條 lane，最後併回主線，主線維持在左邊。
    func testBranchAndMergeKeepMainLineOnTheLeft() {
        var layout = GitGraphLayout()
        let rows = layout.rows(for: [commit("M", "B", "F"), commit("F", "A"), commit("B", "A"), commit("A")])

        XCTAssertEqual(rows.map(\.lane), [0, 1, 0, 0])
        XCTAssertEqual(rows[0].lower, [Line(from: 0, to: 0, color: 0), Line(from: 0, to: 1, color: 1)],
                       "merge commit 往下分成兩條")
        XCTAssertEqual(rows[1].color, 1, "feature 分支用另一個顏色")
        XCTAssertEqual(rows[1].upper, [Line(from: 1, to: 1, color: 1), Line(from: 0, to: 0, color: 0)])
        XCTAssertEqual(Set(rows[2].lower), [Line(from: 1, to: 0, color: 1), Line(from: 0, to: 0, color: 0)],
                       "feature 分支在 B 這列併回主線")
        XCTAssertEqual(rows[3].upper, [Line(from: 0, to: 0, color: 0)])
        XCTAssertEqual(rows.map(\.laneCount).max(), 2)
    }

    /// 兩個分支頂端（沒有 child 的 commit）各自開 lane，共同的 parent 匯合。
    func testParallelBranchTipsConvergeOnCommonParent() {
        var layout = GitGraphLayout()
        let rows = layout.rows(for: [commit("X", "A"), commit("Y", "A"), commit("A")])

        XCTAssertEqual(rows.map(\.lane), [0, 1, 0])
        XCTAssertNotEqual(rows[0].color, rows[1].color)
        XCTAssertEqual(rows[1].upper, [Line(from: 0, to: 0, color: rows[0].color)], "X 的線穿過 Y 那列")
        XCTAssertEqual(Set(rows[1].lower),
                       [Line(from: 0, to: 0, color: rows[0].color), Line(from: 1, to: 0, color: rows[0].color)],
                       "X 的線繼續往下；Y 的 parent 已經有 lane 在等，線接過去")
    }

    func testCommitWithSeveralChildrenCollectsAllIncomingLines() {
        var layout = GitGraphLayout()
        let rows = layout.rows(for: [
            commit("M2", "M1", "C"), commit("M1", "B", "D"), commit("D", "A"), commit("C", "A"), commit("B", "A"),
            commit("A"),
        ])

        let root = rows[5]
        XCTAssertEqual(root.lane, 0)
        XCTAssertEqual(root.upper.filter { $0.to == 0 }.count, root.upper.count, "所有分支都匯合到 A")
        XCTAssertEqual(rows.map(\.laneCount).max(), 3)
    }

    func testLanesContinueAcrossPages() {
        var paged = GitGraphLayout()
        let commits = [commit("M", "B", "F"), commit("F", "A"), commit("B", "A"), commit("A")]
        let pagedRows = paged.rows(for: Array(commits.prefix(2))) + paged.rows(for: Array(commits.suffix(2)))

        var whole = GitGraphLayout()
        XCTAssertEqual(pagedRows, whole.rows(for: commits), "分頁載入與一次載入的結果相同")
    }
}
