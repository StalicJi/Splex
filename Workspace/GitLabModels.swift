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
    let iid: Int
    let projectID: Int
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

    /// `webURL` 在 `/-/` 之前的部分，就是專案網址。
    var projectURL: URL? {
        guard let separator = webURL.range(of: "/-/") else { return nil }
        return URL(string: String(webURL[..<separator.lowerBound]))
    }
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

struct GitLabNotes: Equatable, Sendable {
    let notes: [GitLabNote]
    let hasMore: Bool
}

/// 逐欄位寬鬆解析 GitLab 回應：選填欄位型別怪異時當作沒有，
/// 必填欄位缺漏的單筆資料直接略過，不讓一筆壞資料拖垮整份清單。
enum GitLabDecoding {
    static func items(from data: Data) throws(GitLabError) -> [GitLabItem] {
        try objects(from: data).compactMap(item(from:))
    }

    static func notes(from data: Data) throws(GitLabError) -> [GitLabNote] {
        try objects(from: data).compactMap(note(from:))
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

    private static func item(from object: [String: Any]) -> GitLabItem? {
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

        return GitLabItem(
            id: id,
            iid: iid,
            projectID: projectID,
            ref: ref,
            kind: GitLabItemKind(issueType: object["issue_type"] as? String),
            title: object["title"] as? String ?? "",
            description: object["description"] as? String,
            webURL: object["web_url"] as? String ?? "",
            author: author,
            assignees: (object["assignees"] as? [Any])?
                .compactMap { ($0 as? [String: Any]).flatMap(user(from:)) } ?? [],
            labels: (object["labels"] as? [Any])?.compactMap { $0 as? String } ?? [],
            milestone: (object["milestone"] as? [String: Any])?["title"] as? String,
            dueDate: object["due_date"] as? String,
            updatedAt: updatedAt
        )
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
