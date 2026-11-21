import Foundation

struct GitLabUser: Equatable, Sendable {
    let id: Int
    let username: String
    let name: String?

    var displayName: String {
        guard let name, !name.isEmpty else { return username }
        return name
    }
}

enum GitLabItemKind: Hashable, Sendable {
    case issue
    case task
    case incident
    case testCase
    case other(String)

    init(issueType: String?) {
        switch issueType {
        case nil, "issue": self = .issue
        case "task": self = .task
        case "incident": self = .incident
        case "test_case": self = .testCase
        case .some(let raw): self = .other(raw)
        }
    }

    var title: String {
        switch self {
        case .issue: return "Issue"
        case .task: return "Task"
        case .incident: return "Incident"
        case .testCase: return "Test case"
        case .other(let raw): return raw
        }
    }

    /// 清單排序：task 在前、issue 其次、其餘最後。
    var sortRank: Int {
        switch self {
        case .task: return 0
        case .issue: return 1
        default: return 2
        }
    }
}

struct GitLabItem: Equatable, Sendable, Identifiable {
    let id: Int
    let source: IssueSource
    let iid: Int
    let projectID: Int
    let projectPath: String
    let projectURL: URL?
    let ref: String
    let kind: GitLabItemKind
    let title: String
    let description: String?
    let webURL: String
    let author: GitLabUser
    let assignees: [GitLabUser]
    let labels: [String]
    let milestone: String?
    let dueDate: String?
    let updatedAt: Date
    let isClosed: Bool
    let closedAt: Date?
    let commentCount: Int
}

struct GitLabItemList: Equatable, Sendable {
    let items: [GitLabItem]
    let isTruncated: Bool
}

struct GitLabNote: Equatable, Sendable {
    let id: Int
    let author: GitLabUser
    let body: String
    let createdAt: Date
    let isSystem: Bool
}

/// 一串討論：`notes[0]` 是開頭，其餘是顯示中的回覆（舊到新）。
/// `id` 是 GitLab 的討論串 id，nil 代表這串不能回覆。
struct IssueThread: Equatable, Sendable {
    let id: String?
    let notes: [GitLabNote]
    let hiddenReplyCount: Int
}

/// 留言要送去哪：整張單的新留言，或某個討論串的回覆。
enum IssueReplyTarget: Hashable, Sendable {
    case newComment
    case thread(String)
}

struct GitLabNotes: Equatable, Sendable {
    let threads: [IssueThread]
    let hasMore: Bool

    init(threads: [IssueThread], hasMore: Bool) {
        self.threads = threads
        self.hasMore = hasMore
    }

    /// 每則留言各成一個不能回覆、沒有隱藏回覆的討論串。
    init(notes: [GitLabNote], hasMore: Bool) {
        self.init(
            threads: notes.map { IssueThread(id: nil, notes: [$0], hiddenReplyCount: 0) },
            hasMore: hasMore)
    }

    var notes: [GitLabNote] { threads.flatMap(\.notes) }
}

/// 逐欄位寬鬆解析 GitLab 回應：選填欄位型別怪異時當作沒有，
/// 必填欄位缺漏的單筆資料直接略過，不讓一筆壞資料拖垮整份清單。
enum GitLabDecoding {
    static func items(from data: Data, baseURL: URL) throws(GitLabError) -> [GitLabItem] {
        try objects(from: data).compactMap { item(from: $0, baseURL: baseURL) }
    }

    static func notes(from data: Data) throws(GitLabError) -> [GitLabNote] {
        try objects(from: data).compactMap(note(from:))
    }

    /// 一個討論串的原始內容（含系統留言），由 client 決定怎麼挑選與顯示。
    struct Discussion: Equatable, Sendable {
        let id: String
        let notes: [GitLabNote]
    }

    static func discussions(from data: Data) throws(GitLabError) -> [Discussion] {
        try objects(from: data).compactMap { object in
            guard let id = object["id"] as? String, !id.isEmpty else { return nil }
            let notes = (object["notes"] as? [[String: Any]] ?? []).compactMap(note(from:))
            return Discussion(id: id, notes: notes)
        }
    }

    static func user(from data: Data) throws(GitLabError) -> GitLabUser {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let user = user(from: object)
        else { throw .badFormat }
        return user
    }

    private static func objects(from data: Data) throws(GitLabError) -> [[String: Any]] {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw .badFormat
        }
        return array.compactMap { $0 as? [String: Any] }
    }

    private static func item(from object: [String: Any], baseURL: URL) -> GitLabItem? {
        guard let id = object["id"] as? Int,
              let iid = object["iid"] as? Int,
              let projectID = object["project_id"] as? Int,
              let author = (object["author"] as? [String: Any]).flatMap(user(from:)),
              let updatedAt = (object["updated_at"] as? String).flatMap(date(from:))
        else { return nil }

        let references = object["references"] as? [String: Any]
        let fullReference = references?["full"] as? String
        let ref = fullReference.map { String($0.split(separator: "/").last ?? "") }
            .flatMap { $0.isEmpty ? nil : $0 } ?? "\(projectID)#\(iid)"

        let webURL = object["web_url"] as? String ?? ""
        let projectWebURL = webURL.range(of: "/-/").map { String(webURL[..<$0.lowerBound]) }

        return GitLabItem(
            id: id,
            source: .gitLab,
            iid: iid,
            projectID: projectID,
            projectPath: projectPath(fullReference: fullReference, projectWebURL: projectWebURL, baseURL: baseURL),
            projectURL: projectWebURL.flatMap { URL(string: $0) },
            ref: ref,
            kind: GitLabItemKind(issueType: object["issue_type"] as? String),
            title: object["title"] as? String ?? "",
            description: object["description"] as? String,
            webURL: webURL,
            author: author,
            assignees: (object["assignees"] as? [Any])?
                .compactMap { ($0 as? [String: Any]).flatMap(user(from:)) } ?? [],
            labels: (object["labels"] as? [Any])?.compactMap { $0 as? String } ?? [],
            milestone: (object["milestone"] as? [String: Any])?["title"] as? String,
            dueDate: object["due_date"] as? String,
            updatedAt: updatedAt,
            isClosed: object["state"] as? String == "closed",
            closedAt: (object["closed_at"] as? String).flatMap(date(from:)),
            commentCount: object["user_notes_count"] as? Int ?? 0
        )
    }

    /// 優先用 `references.full` 最後一個 `#` 前面的部分；沒有時從專案網址去掉 GitLab 網址（含路徑前綴）。
    private static func projectPath(fullReference: String?, projectWebURL: String?, baseURL: URL) -> String {
        if let fullReference, let hash = fullReference.lastIndex(of: "#"), hash != fullReference.startIndex {
            return String(fullReference[..<hash])
        }
        guard let projectWebURL else { return "" }
        let basePrefix = baseURL.absoluteString.hasSuffix("/") ? String(baseURL.absoluteString.dropLast()) : baseURL.absoluteString
        guard projectWebURL.hasPrefix(basePrefix) else { return "" }
        return String(projectWebURL.dropFirst(basePrefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private static func note(from object: [String: Any]) -> GitLabNote? {
        guard let id = object["id"] as? Int,
              let author = (object["author"] as? [String: Any]).flatMap(user(from:)),
              let createdAt = (object["created_at"] as? String).flatMap(date(from:))
        else { return nil }
        return GitLabNote(
            id: id,
            author: author,
            body: object["body"] as? String ?? "",
            createdAt: createdAt,
            isSystem: object["system"] as? Bool ?? false
        )
    }

    private static func user(from object: [String: Any]) -> GitLabUser? {
        guard let id = object["id"] as? Int, let username = object["username"] as? String else {
            return nil
        }
        return GitLabUser(id: id, username: username, name: object["name"] as? String)
    }

    /// GitLab 的時間有時帶小數秒、有時沒有，兩種都要接受。
    private static func date(from text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        return ISO8601DateFormatter().date(from: text)
    }
}
