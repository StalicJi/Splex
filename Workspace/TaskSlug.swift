import Foundation

/// 由任務名稱產生 slug、branch 名稱與 worktree 路徑。
enum TaskSlug {
    static let maximumLength = 40

    /// 轉小寫，英數字以外的字元換成 `-`，連續的 `-` 合併、去掉頭尾，最長 40 字元；結果為空時回傳 nil。
    static func slug(from name: String) -> String? {
        var slug = ""
        for scalar in name.lowercased().unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                slug.unicodeScalars.append(scalar)
            } else if !slug.hasSuffix("-") {
                slug += "-"
            }
        }
        let trimmed = String(slug.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(maximumLength))
        let result = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return result.isEmpty ? nil : result
    }

    /// 名稱產生不出 slug（例如全是中文）時改用 `yyyyMMdd-N`，N 從 1 起跳、跳過 `existing` 裡已用過的
    /// 與 `isTaken` 回報已被占用的（例如資料夾已存在）。
    static func resolve(
        name: String, date: Date, existing: Set<String>, isTaken: (String) -> Bool = { _ in false }
    ) -> String {
        if let slug = slug(from: name) { return slug }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        let day = formatter.string(from: date)
        var number = 1
        while existing.contains("\(day)-\(number)") || isTaken("\(day)-\(number)") { number += 1 }
        return "\(day)-\(number)"
    }

    static func branch(for slug: String) -> String {
        "task/\(slug)"
    }

    /// `<repo 上一層>/<repo 資料夾名稱>.worktrees/<slug>`：放在 repo 外面，git status 與建置工具都不會掃到。
    static func worktreePath(for slug: String, repositoryRoot: String) -> String {
        let root = URL(fileURLWithPath: repositoryRoot).standardizedFileURL
        return root.deletingLastPathComponent()
            .appendingPathComponent("\(root.lastPathComponent).worktrees", isDirectory: true)
            .appendingPathComponent(slug).path
    }
}
