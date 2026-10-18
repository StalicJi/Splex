import Foundation

/// commit graph 的一列：圓點所在的 lane，以及上半段、下半段要畫的線。
///
/// 上半段的線從列頂端的 `from` lane 連到列中央的 `to` lane；下半段從列中央的 `from` 連到列底端的 `to`。
/// 穿過這一列、和本列 commit 無關的分支，上下半段都是 `from == to` 的直線。
struct GitGraphRow: Equatable, Sendable {
    struct Line: Hashable, Sendable {
        let from: Int
        let to: Int
        /// 顏色編號，由 UI 對應到實際顏色。
        let color: Int
    }

    let lane: Int
    let color: Int
    let upper: [Line]
    let lower: [Line]

    /// 這一列用到的 lane 數，決定 graph 欄的寬度。
    var laneCount: Int {
        ([lane] + (upper + lower).flatMap { [$0.from, $0.to] }).max().map { $0 + 1 } ?? 1
    }
}

/// 依 parent 關係把 commit 排到不同的 lane，算出類似 `git log --graph` 的分支圖。
///
/// commit 必須是 child 在 parent 之前的順序（`git log --date-order`）。
/// 每條 lane 記住「接下來在等哪個 commit」：等到了就把圓點放在那條 lane；同時有好幾條在等同一個 commit，
/// 表示分支在這裡匯合。第一個 parent 沿用同一條 lane，其他 parent（merge 進來的分支）另開 lane。
/// 狀態會保留，分頁載入下一批時接著算，線不會在分頁處斷掉。
struct GitGraphLayout: Sendable {
    private struct Lane: Sendable {
        let sha: String
        let color: Int
    }

    private var lanes: [Lane?] = []
    private var nextColor = 0

    mutating func rows(for commits: [GitCommit]) -> [GitGraphRow] {
        commits.map { row(for: $0) }
    }

    private mutating func row(for commit: GitCommit) -> GitGraphRow {
        let matching = lanes.indices.filter { lanes[$0]?.sha == commit.sha }
        let nodeLane = matching.first ?? freeLane()
        let inheritedColor: Int? = matching.first.flatMap { lanes[$0]?.color }
        let color = inheritedColor ?? takeColor()
        let passing = lanes.indices.filter { lanes[$0] != nil && !matching.contains($0) }

        var upper = matching.map { GitGraphRow.Line(from: $0, to: nodeLane, color: lanes[$0]!.color) }
        upper += passing.map { GitGraphRow.Line(from: $0, to: $0, color: lanes[$0]!.color) }
        for index in matching { lanes[index] = nil }

        var lower = passing.map { GitGraphRow.Line(from: $0, to: $0, color: lanes[$0]!.color) }
        for (position, parent) in commit.parents.enumerated() {
            if let existing = lanes.firstIndex(where: { $0?.sha == parent }) {
                if position == 0 && existing > nodeLane {
                    // 主線留在左邊：右邊等同一個 parent 的分支在這列併過來，parent 沿用目前的 lane。
                    let merged = lanes[existing]!
                    lanes[existing] = nil
                    lower.removeAll { $0.from == existing && $0.to == existing }
                    lower.append(GitGraphRow.Line(from: existing, to: nodeLane, color: merged.color))
                    place(Lane(sha: parent, color: color), at: nodeLane)
                    lower.append(GitGraphRow.Line(from: nodeLane, to: nodeLane, color: color))
                } else {
                    // 這個 parent 已經有分支在等：線接過去，兩條分支在 parent 那列匯合。
                    lower.append(GitGraphRow.Line(from: nodeLane, to: existing, color: lanes[existing]!.color))
                }
            } else if position == 0 {
                place(Lane(sha: parent, color: color), at: nodeLane)
                lower.append(GitGraphRow.Line(from: nodeLane, to: nodeLane, color: color))
            } else {
                let lane = freeLane()
                let branchColor = takeColor()
                place(Lane(sha: parent, color: branchColor), at: lane)
                lower.append(GitGraphRow.Line(from: nodeLane, to: lane, color: branchColor))
            }
        }
        while case .some(.none) = lanes.last { lanes.removeLast() }
        return GitGraphRow(lane: nodeLane, color: color, upper: upper, lower: lower)
    }

    private func freeLane() -> Int {
        lanes.firstIndex { $0 == nil } ?? lanes.count
    }

    private mutating func place(_ lane: Lane, at index: Int) {
        while lanes.count <= index { lanes.append(nil) }
        lanes[index] = lane
    }

    private mutating func takeColor() -> Int {
        defer { nextColor += 1 }
        return nextColor
    }
}
