import Foundation

/// diff 檢視器的一列。並排模式同時有舊側與新側；單欄模式每行一列，只有一側（未修改的行兩側都有）。
struct GitDiffRow: Equatable, Sendable {
    struct Side: Equatable, Sendable {
        let number: Int
        let text: String
    }

    enum Kind: Equatable, Sendable {
        /// `@@ -a,b +c,d @@ 函式名稱`
        case hunkHeader(String)
        /// 兩側相同的行。
        case context
        /// 修改：有舊側表示刪除，有新側表示新增，另一側為空時畫成補齊塊。
        case change
    }

    let kind: Kind
    let old: Side?
    let new: Side?

    var isHunkHeader: Bool {
        if case .hunkHeader = kind { return true }
        return false
    }
}

/// 把 `GitDiff` 轉成檢視器要畫的列：並排模式把刪除與新增一對一配對，單欄模式逐行加上舊、新行號。
enum GitDiffLayout {
    static func sideBySide(_ diff: GitDiff) -> [GitDiffRow] {
        var rows: [GitDiffRow] = []
        var deletions: [GitDiffRow.Side] = []
        var additions: [GitDiffRow.Side] = []

        // 連續的刪除與新增是同一段修改：左右各自往下排，較短的一側補空。
        func flushChanges() {
            for index in 0..<max(deletions.count, additions.count) {
                rows.append(GitDiffRow(
                    kind: .change,
                    old: deletions.indices.contains(index) ? deletions[index] : nil,
                    new: additions.indices.contains(index) ? additions[index] : nil))
            }
            deletions = []
            additions = []
        }

        walk(diff) { line in
            switch line {
            case .hunk(let header):
                flushChanges()
                rows.append(GitDiffRow(kind: .hunkHeader(header), old: nil, new: nil))
            case .context(let old, let new):
                flushChanges()
                rows.append(GitDiffRow(kind: .context, old: old, new: new))
            case .deletion(let side):
                // 刪除接在新增之後，表示是新的一段修改。
                if !additions.isEmpty { flushChanges() }
                deletions.append(side)
            case .addition(let side):
                additions.append(side)
            }
        }
        flushChanges()
        return rows
    }

    static func unified(_ diff: GitDiff) -> [GitDiffRow] {
        var rows: [GitDiffRow] = []
        walk(diff) { line in
            switch line {
            case .hunk(let header): rows.append(GitDiffRow(kind: .hunkHeader(header), old: nil, new: nil))
            case .context(let old, let new): rows.append(GitDiffRow(kind: .context, old: old, new: new))
            case .deletion(let side): rows.append(GitDiffRow(kind: .change, old: side, new: nil))
            case .addition(let side): rows.append(GitDiffRow(kind: .change, old: nil, new: side))
            }
        }
        return rows
    }

    // MARK: - 逐行計算行號

    private enum NumberedLine {
        case hunk(String)
        case context(GitDiffRow.Side, GitDiffRow.Side)
        case deletion(GitDiffRow.Side)
        case addition(GitDiffRow.Side)
    }

    /// 依 hunk 標頭的起始行號往下數；檔案標頭（diff --git、index、---、+++）不顯示，路徑由檢視器另外標示。
    private static func walk(_ diff: GitDiff, _ visit: (NumberedLine) -> Void) {
        var oldNumber = 0
        var newNumber = 0
        for line in diff.lines {
            switch line.kind {
            case .fileHeader:
                continue
            case .hunkHeader:
                (oldNumber, newNumber) = startNumbers(of: line.text)
                visit(.hunk(line.text))
            case .context:
                // `\ No newline at end of file` 是說明，不是檔案內容。
                if line.text.hasPrefix("\\") { continue }
                visit(.context(GitDiffRow.Side(number: oldNumber, text: content(line.text)),
                               GitDiffRow.Side(number: newNumber, text: content(line.text))))
                oldNumber += 1
                newNumber += 1
            case .deletion:
                visit(.deletion(GitDiffRow.Side(number: oldNumber, text: content(line.text))))
                oldNumber += 1
            case .addition:
                visit(.addition(GitDiffRow.Side(number: newNumber, text: content(line.text))))
                newNumber += 1
            }
        }
    }

    /// 去掉行首的 ` `、`+`、`-` 標記。
    private static func content(_ text: String) -> String {
        text.isEmpty ? text : String(text.dropFirst())
    }

    /// 解析 `@@ -12,3 +12,4 @@`；只有一行時省略逗號後的長度（`@@ -1 +1 @@`）。
    static func startNumbers(of header: String) -> (old: Int, new: Int) {
        func number(after marker: Character) -> Int {
            guard let start = header.firstIndex(of: marker) else { return 1 }
            let digits = header[header.index(after: start)...].prefix { $0.isNumber }
            return Int(digits) ?? 1
        }
        return (number(after: "-"), number(after: "+"))
    }
}
