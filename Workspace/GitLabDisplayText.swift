import Foundation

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

    /// 「5 分前更新」；剛剛與日期不接「前」。
    private static func updateText(_ date: Date, now: Date) -> String {
        let relative = relativeTime(date, now: now)
        if relative == "剛剛" { return "剛剛更新" }
        let isElapsedAmount = relative.hasSuffix("分") || relative.hasSuffix("時") || relative.hasSuffix("天")
        return isElapsedAmount ? "\(relative)前更新" : "\(relative) 更新"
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

    static func summary(of sections: [GitLabSection], fetchedAt: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        let counts = sections.map { "\($0.kind.title) \($0.items.count)" }
        return (counts + ["\(formatter.string(from: fetchedAt)) 更新"]).joined(separator: " · ")
    }
}
