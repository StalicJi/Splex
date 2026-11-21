import AppKit

enum GitLabDisplayText {
    private static let monthDayDateFormat = "M/d"
    private static let fullDateFormat = "yyyy/M/d"

    static func relativeTime(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let elapsed = now.timeIntervalSince(date)
        if elapsed < 60 { return "剛剛" }
        if elapsed < 3_600 { return "\(Int(elapsed / 60)) 分" }
        if elapsed < 86_400 { return "\(Int(elapsed / 3_600)) 時" }
        let days = Int(elapsed / 86_400)
        if days <= 30 { return "\(days) 天" }

        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        let isSameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        formatter.dateFormat = isSameYear ? monthDayDateFormat : fullDateFormat
        return formatter.string(from: date)
    }

    static func person(_ user: GitLabUser, me: GitLabUser?) -> String {
        user.id == me?.id ? "你" : user.displayName
    }

    static func byline(for item: GitLabItem, me: GitLabUser?, now: Date) -> String {
        let assignment = item.assignees.isEmpty
            ? "未指派"
            : "指派給" + item.assignees.map { person($0, me: me) }.joined(separator: "、")
        let author = person(item.author, me: me)
        return "\(author) 開的 · \(assignment) · \(updateText(item.updatedAt, now: now))"
    }

    /// 「5 分鐘前更新」；剛剛與日期不接「前」。
    private static func updateText(_ date: Date, now: Date) -> String {
        let ago = timeAgo(date, now: now)
        if ago == "剛剛" { return "剛剛更新" }
        return ago.hasSuffix("前") ? "\(ago)更新" : "\(ago) 更新"
    }

    /// 句子裡用的完整寫法：「5 分鐘前」「7 小時前」「3 天前」，剛剛與日期照 `relativeTime`。
    /// 清單右側空間小才用「7 時」這種縮寫；放在句子裡（留言、更新時間）會被讀成「7 點」。
    static func timeAgo(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let relative = relativeTime(date, now: now, calendar: calendar)
        for (short, full) in [(" 分", " 分鐘前"), (" 時", " 小時前"), (" 天", " 天前")] where relative.hasSuffix(short) {
            return String(relative.dropLast(short.count)) + full
        }
        return relative
    }

    /// 只接受 `yyyy-MM-dd`，其他格式回傳 nil。
    static func dueDate(_ isoDate: String) -> String? {
        let parts = isoDate.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4,
              let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day)
        else { return nil }
        return "期限 \(month)/\(day)"
    }

    static func clockTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    /// 標題列摘要「api-v2 · Task 7 · 10:42 更新」：張數只算篩選後還開著的單，0 張開著的類型不寫。
    @MainActor
    static func summary(projectName: String, sections: [GitLabSection], fetchedAt: Date) -> NSAttributedString {
        let counts = sections.filter { $0.openCount > 0 }.map { "\($0.kind.title) \($0.openCount)" }
        let detail = (counts + ["\(clockTime(fetchedAt)) 更新"]).joined(separator: " · ")
        return summary(projectName: projectName, detail: detail)
    }

    /// 「專案名稱 · 說明」，整段次要色。專案名稱整段用 Text 字型（`api-v2` 的 1 不是資料）；
    /// 說明裡的張數與時間（數字、冒號、斜線）用 Data 字型，其餘用 Text。
    @MainActor
    static func summary(projectName: String?, detail: String) -> NSAttributedString {
        let textAttributes: [NSAttributedString.Key: Any] = [
            .font: Typography.text, .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let result = NSMutableAttributedString()
        if let projectName {
            result.append(NSAttributedString(string: projectName + " · ", attributes: textAttributes))
        }
        let styledDetail = NSMutableAttributedString(string: detail, attributes: textAttributes)
        let dataCharacters = CharacterSet(charactersIn: "0123456789:/")
        var runStart: String.Index?
        func closeRun(at end: String.Index) {
            guard let start = runStart else { return }
            styledDetail.addAttribute(.font, value: Typography.data, range: NSRange(start..<end, in: detail))
            runStart = nil
        }
        for index in detail.indices {
            let isData = detail[index].unicodeScalars.allSatisfy { dataCharacters.contains($0) }
            if isData, runStart == nil { runStart = index }
            if !isData { closeRun(at: index) }
        }
        closeRun(at: detail.endIndex)
        result.append(styledDetail)
        return result
    }
}
