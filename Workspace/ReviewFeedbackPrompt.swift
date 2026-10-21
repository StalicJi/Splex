import Foundation

/// 把審閱意見組成要貼進 claude 輸入框的文字（純函式，無副作用）。
enum ReviewFeedbackPrompt {
    static let maximumQuotedLines = 8
    static let maximumLineLength = 200

    private static let indent = "   "

    /// spec 第 4 節的格式；沒有結尾換行。
    static func make(_ comments: [ReviewComment]) -> String {
        let sorted = comments.enumerated().sorted { lhs, rhs in
            if lhs.element.path != rhs.element.path { return lhs.element.path < rhs.element.path }
            if lhs.element.anchor.lines.lowerBound != rhs.element.anchor.lines.lowerBound {
                return lhs.element.anchor.lines.lowerBound < rhs.element.anchor.lines.lowerBound
            }
            return lhs.offset < rhs.offset
        }.map(\.element)

        let header = [
            "請依照以下 code review 意見修改這個 worktree 的程式碼。",
            "行號是審閱當時的位置；如果已經變動，以引用的程式碼為準。",
        ].joined(separator: "\n")
        let sections = sorted.enumerated().map { index, comment in
            section(number: index + 1, comment: comment)
        }
        return ([header] + sections).joined(separator: "\n\n")
    }

    private static func section(number: Int, comment: ReviewComment) -> String {
        var lines = ["\(number). \(singleLine(comment.path)) \(location(of: comment))"]
        lines += quotedLines(comment.anchor.quotedCode)
        lines += sanitized(comment.body).components(separatedBy: "\n").map { indent + $0 }
        return lines.joined(separator: "\n")
    }

    private static func location(of comment: ReviewComment) -> String {
        let range = comment.anchor.lines
        let numbers = range.lowerBound == range.upperBound
            ? "\(range.lowerBound)"
            : "\(range.lowerBound)–\(range.upperBound)"
        switch comment.anchor.side {
        case .new:
            return "第 \(numbers) 行"
        case .old:
            let renameNote = comment.oldPath.map { "；rename 前是 \(singleLine($0))" } ?? ""
            return "原本第 \(numbers) 行（已刪除\(renameNote)）"
        }
    }

    private static func quotedLines(_ code: [String]) -> [String] {
        var quoted = code.prefix(maximumQuotedLines).map { line -> String in
            let cleaned = sanitized(line)
            let text = cleaned.count > maximumLineLength ? String(cleaned.prefix(maximumLineLength)) + "…" : cleaned
            return "\(indent)> \(text)"
        }
        if code.count > maximumQuotedLines {
            quoted.append("\(indent)> …（共 \(code.count) 行）")
        }
        return quoted
    }

    /// 移除控制字元（保留 \n、\t）。ESC 會讓內文裡的 `ESC [ 201 ~` 提早結束 bracketed paste，
    /// 後面的內容就變成按鍵輸入，其中的換行等於按了 Return。
    private static func sanitized(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            if scalar == "\n" || scalar == "\t" { return true }
            return isPrintable(scalar)
        }))
    }

    /// 路徑（檔名可含任意字元，來源是 repo 內容）必須是單行：連 \n、\t 一併移除。
    private static func singleLine(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter(isPrintable)))
    }

    private static func isPrintable(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value > 0x1F && scalar.value != 0x7F
    }
}
