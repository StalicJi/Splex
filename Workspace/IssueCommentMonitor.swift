import Foundation

/// 系統通知點開後要顯示的單。識別碼帶完整位置，App 重開後仍能處理。
struct IssueCommentTarget: Codable, Equatable, Sendable {
    let source: IssueSource
    let projectPath: String
    let itemID: Int
    let webURL: URL?

    init(item: GitLabItem) {
        source = item.source
        projectPath = item.projectPath
        itemID = item.id
        let url = URL(string: item.webURL)
        webURL = url?.host != nil && ["https", "http"].contains(url?.scheme?.lowercased() ?? "") ? url : nil
    }

    static let notificationPrefix = "issue-comment:"
    static let assignmentNotificationPrefix = "issue-assignment:"

    var notificationKey: String? {
        (try? JSONEncoder().encode(self))?.base64EncodedString()
    }

    static func fromNotificationIdentifier(_ identifier: String) -> Self? {
        guard let prefix = [notificationPrefix, assignmentNotificationPrefix].first(where: identifier.hasPrefix),
              let encoded = identifier.dropFirst(prefix.count).split(separator: ":").first,
              let data = Data(base64Encoded: String(encoded)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

struct IssueAssignmentNotice: Equatable, Sendable {
    let target: IssueCommentTarget
    let reference: String
    let title: String

    init(item: GitLabItem) {
        target = IssueCommentTarget(item: item)
        reference = "\(item.projectPath)#\(item.iid)"
        title = item.title
    }
}

struct IssueCommentNotice: Equatable, Sendable {
    let target: IssueCommentTarget
    let reference: String
    let note: GitLabNote

    var body: String {
        let excerpt = note.body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let summary = excerpt.count > 150 ? String(excerpt.prefix(150)) + "…" : excerpt
        return summary.isEmpty ? note.author.displayName : "\(note.author.displayName) · \(summary)"
    }
}

/// 留言數增加或單據剛指派給使用者時讀取討論，共用同一份上下文判斷通知與草稿。
/// 留言的首次抓取用來建立基準。讀取失敗的單會留到下次更新時重試。
@MainActor
final class IssueCommentMonitor {
    private struct Baseline {
        let baseURL: URL
        let accountID: Int
        let requestedAt: Date
        let counts: [Int: Int]
    }

    private struct Candidate {
        let item: GitLabItem
        let commentsSince: Date?
        let assignedAt: Date?
    }

    private var baseline: Baseline?
    private var pending: [Int: Candidate] = [:]
    private var handledNotes: [Int: [Int: Date]] = [:]
    private var lookup: Task<Void, Never>?

    @discardableResult
    func observe(
        _ items: [GitLabItem], baseURL: URL, account: GitLabUser, requestedAt: Date, provider: any IssueProvider,
        newAssignments: Set<Int> = [],
        draft: (@MainActor (IssueDraftRequest) -> Void)? = nil,
        deliver: @escaping @MainActor (IssueCommentNotice) -> Void
    ) -> Task<Void, Never>? {
        let accountID = account.id
        if baseline?.baseURL != baseURL || baseline?.accountID != accountID { reset() }
        let previous = baseline
        let counts = Dictionary(items.map { ($0.id, $0.commentCount) }, uniquingKeysWith: max)
        baseline = Baseline(
            baseURL: baseURL, accountID: accountID, requestedAt: requestedAt,
            counts: (previous?.counts ?? [:]).merging(counts) { _, current in current })

        lookup?.cancel()
        let since = previous.map { Date(timeIntervalSince1970: $0.requestedAt.timeIntervalSince1970.rounded(.down)) }
        if let since {
            handledNotes = handledNotes.compactMapValues { notes in
                let recent = notes.filter { $0.value >= since }
                return recent.isEmpty ? nil : recent
            }
        }
        for item in items {
            let current = pending[item.id]
            let oldCount = previous?.counts[item.id] ?? 0
            let commentsSince = current?.commentsSince ?? (item.commentCount > oldCount ? since : nil)
            let stillAssigned = !item.isClosed && item.assignees.contains { $0.id == accountID }
            let assignedAt = stillAssigned && draft != nil
                ? (newAssignments.contains(item.id) ? requestedAt : current?.assignedAt) : nil
            if commentsSince != nil || assignedAt != nil {
                pending[item.id] = Candidate(item: item, commentsSince: commentsSince, assignedAt: assignedAt)
            } else {
                pending[item.id] = nil
            }
        }
        // 本次清單沒列出的單保留待重試，但暫停查詢，直到它重新出現在範圍內。
        let candidates = items.compactMap { pending[$0.id] }
        guard !candidates.isEmpty else { return nil }
        let task = Task { [weak self] in
            for candidate in candidates where !Task.isCancelled {
                guard let notes = try? await provider.recentNotes(for: candidate.item), !Task.isCancelled else { continue }
                self?.finish(candidate, notes: notes, account: account, draft: draft, deliver: deliver)
            }
        }
        lookup = task
        return task
    }

    func reset() {
        lookup?.cancel()
        lookup = nil
        baseline = nil
        pending.removeAll()
        handledNotes.removeAll()
    }

    private func finish(
        _ candidate: Candidate, notes: GitLabNotes, account: GitLabUser,
        draft: ((IssueDraftRequest) -> Void)?, deliver: (IssueCommentNotice) -> Void
    ) {
        let issue = candidate.item
        pending[issue.id] = nil
        var newNotes: [GitLabNote] = []
        if let since = candidate.commentsSince {
            for note in notes.notes.sorted(by: { $0.createdAt < $1.createdAt })
            where !note.isSystem && note.author.id != account.id && note.createdAt >= since {
                if handledNotes[issue.id, default: [:]].updateValue(note.createdAt, forKey: note.id) == nil {
                    newNotes.append(note)
                    deliver(IssueCommentNotice(target: IssueCommentTarget(item: issue),
                                               reference: "\(issue.projectPath)#\(issue.iid)", note: note))
                }
            }
        }
        guard let draft else { return }
        if let request = IssueDraftRequest.make(item: issue, account: account, newNotes: newNotes, notes: notes) {
            draft(request)
        } else if let assignedAt = candidate.assignedAt {
            draft(.assignment(item: issue, account: account, notes: notes, at: assignedAt))
        }
    }
}
