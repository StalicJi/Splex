import Foundation

/// 意見錨定在 diff 的哪個位置：哪一側、哪幾行，以及當時那幾行的程式碼。
/// 三者總是一起出現，所以包成一個型別。
struct ReviewCommentAnchor: Equatable, Sendable {
    enum Side: Equatable, Sendable { case old, new }

    let side: Side
    let lines: ClosedRange<Int>
    let quotedCode: [String]

    /// rows：整份 diff 的列（GitDiffView 目前顯示的版面）；selection：選取的列；
    /// clickedSide：並排時滑鼠所在欄，單欄時為 nil。選取範圍只有 hunk 標頭時回傳 nil。
    init?(rows: [GitDiffRow], selection: IndexSet, clickedSide: Side?) {
        let selectedRows = selection.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
            .filter { !$0.isHunkHeader }
        guard !selectedRows.isEmpty else { return nil }

        let side = Self.chooseSide(for: selectedRows, clickedSide: clickedSide)
        let selectedNumbers = selectedRows.compactMap { $0.number(on: side) }
        guard let first = selectedNumbers.min(), let last = selectedNumbers.max() else { return nil }

        // 不連續的選取（⌘ 點選）取最小到最大的區段，中間的列一併引用。
        let lines = first...last
        self.side = side
        self.lines = lines
        self.quotedCode = Self.quotedCode(in: rows, side: side, lines: lines)
    }

    /// 單欄與並排右欄優先新側（新側行號是 worktree 目前的位置）；只有刪除的行才用舊側。
    /// 並排左欄只有在選取範圍含刪除的行時才用舊側，其餘（未修改的行、補齊塊）兩側內容相同或沒有舊側，改用新側。
    private static func chooseSide(for rows: [GitDiffRow], clickedSide: Side?) -> Side {
        let hasNew = rows.contains { $0.new != nil }
        if clickedSide == .old {
            let hasDeletion = rows.contains { $0.kind == .change && $0.old != nil }
            return hasDeletion || !hasNew ? .old : .new
        }
        return hasNew ? .new : .old
    }

    /// 整份 rows 中該側行號落在 lines 內的文字，依出現順序，同一行號只取一次。
    private static func quotedCode(in rows: [GitDiffRow], side: Side, lines: ClosedRange<Int>) -> [String] {
        var seenNumbers = Set<Int>()
        var quoted: [String] = []
        for row in rows {
            guard let entry = row.entry(on: side), lines.contains(entry.number),
                  seenNumbers.insert(entry.number).inserted else { continue }
            quoted.append(entry.text)
        }
        return quoted
    }

    /// rows 裡同一側、同樣行號的文字和 quotedCode 完全相同。
    func matches(_ rows: [GitDiffRow]) -> Bool {
        Self.quotedCode(in: rows, side: side, lines: lines) == quotedCode
    }

    /// 這一列在錨點這一側的行號落在 lines 內（畫標記用）。
    func contains(_ row: GitDiffRow) -> Bool {
        guard let number = row.number(on: side) else { return false }
        return lines.contains(number)
    }
}

private extension GitDiffRow {
    func entry(on side: ReviewCommentAnchor.Side) -> Side? {
        side == .old ? old : new
    }

    func number(on side: ReviewCommentAnchor.Side) -> Int? {
        entry(on: side)?.number
    }
}

struct ReviewComment: Equatable, Identifiable, Sendable {
    let id: UUID
    let path: String
    /// rename 時的舊路徑，舊側意見會附上。
    let oldPath: String?
    let anchor: ReviewCommentAnchor
    var body: String

    init(id: UUID = UUID(), change: GitFileChange, anchor: ReviewCommentAnchor, body: String) {
        self.id = id
        self.path = change.path
        self.oldPath = change.oldPath
        self.anchor = anchor
        self.body = body
    }
}

/// 依任務保存審閱中的意見（只在記憶體）。放在畫面外面，切到別的 Workspace 再回來意見才不會不見。
@MainActor
final class ReviewCommentBook {
    var onChange: ((TaskID) -> Void)?

    private var commentsByTask: [TaskID: [ReviewComment]] = [:]

    /// 依加入順序。
    func comments(for task: TaskID) -> [ReviewComment] {
        commentsByTask[task] ?? []
    }

    func comment(for task: TaskID, path: String, covering row: GitDiffRow) -> ReviewComment? {
        comments(for: task).first { $0.path == path && $0.anchor.contains(row) }
    }

    /// 同 id 取代，否則加在最後。
    func save(_ comment: ReviewComment, for task: TaskID) {
        var comments = comments(for: task)
        if let index = comments.firstIndex(where: { $0.id == comment.id }) {
            comments[index] = comment
        } else {
            comments.append(comment)
        }
        commentsByTask[task] = comments
        onChange?(task)
    }

    func remove(_ id: UUID, for task: TaskID) {
        guard var comments = commentsByTask[task] else { return }
        comments.removeAll { $0.id == id }
        commentsByTask[task] = comments.isEmpty ? nil : comments
        onChange?(task)
    }

    func clear(_ task: TaskID) {
        commentsByTask[task] = nil
        onChange?(task)
    }

    /// 其他任務的意見全部丟掉。
    func keepOnly(_ tasks: Set<TaskID>) {
        for task in commentsByTask.keys where !tasks.contains(task) {
            clear(task)
        }
    }
}
