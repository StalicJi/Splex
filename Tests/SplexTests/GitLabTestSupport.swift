import Foundation
@testable import Splex

enum GitLabTestFixtures {
    static let alice = GitLabUser(id: 1, username: "alice", name: "小明")
    static let bob = GitLabUser(id: 2, username: "bob", name: "小華")

    static func item(
        id: Int = 1,
        iid: Int = 65,
        ref: String = "web#65",
        kind: GitLabItemKind = .task,
        title: String = "標題",
        description: String? = nil,
        author: GitLabUser = alice,
        assignees: [GitLabUser] = [],
        updatedAt: Date = Date(timeIntervalSince1970: 1_000)
    ) -> GitLabItem {
        GitLabItem(
            id: id, iid: iid, projectID: 42, ref: ref, kind: kind, title: title,
            description: description,
            webURL: "http://gitlab.internal/group/web/-/work_items/\(iid)",
            author: author, assignees: assignees, labels: [], milestone: nil,
            dueDate: nil, updatedAt: updatedAt
        )
    }
}
