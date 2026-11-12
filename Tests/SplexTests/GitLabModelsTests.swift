import XCTest
@testable import Splex

final class GitLabModelsTests: XCTestCase {
    private let baseURL = URL(string: "http://h")!
    private func data(_ json: String) -> Data { Data(json.utf8) }

    private let fullItem = """
    {
      "id": 1001, "iid": 65, "project_id": 42,
      "issue_type": "task",
      "title": "修正登入",
      "description": "內容",
      "web_url": "http://gitlab.internal/group/sub/web/-/work_items/65",
      "references": {"short": "#65", "relative": "web#65", "full": "group/sub/web#65"},
      "author": {"id": 1, "username": "alice", "name": "Alice"},
      "assignees": [
        {"id": 2, "username": "bob", "name": "Bob"},
        {"id": 3, "username": "carol", "name": ""}
      ],
      "labels": ["bug", "ui"],
      "milestone": {"title": "v1.0"},
      "due_date": "2026-12-01",
      "updated_at": "2026-11-10T08:30:00.123Z"
    }
    """

    func testDecodesItemFields() throws {
        let items = try GitLabDecoding.items(from: data("[\(fullItem)]"), baseURL: baseURL)
        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.id, 1001)
        XCTAssertEqual(item.iid, 65)
        XCTAssertEqual(item.projectID, 42)
        XCTAssertEqual(item.ref, "web#65")
        XCTAssertEqual(item.kind, .task)
        XCTAssertEqual(item.title, "修正登入")
        XCTAssertEqual(item.description, "內容")
        XCTAssertEqual(item.author.username, "alice")
        XCTAssertEqual(item.assignees.map(\.username), ["bob", "carol"])
        XCTAssertEqual(item.labels, ["bug", "ui"])
        XCTAssertEqual(item.milestone, "v1.0")
        XCTAssertEqual(item.dueDate, "2026-12-01")
        XCTAssertEqual(item.projectURL, URL(string: "http://gitlab.internal/group/sub/web"))
    }

    func testProjectPathAndURL() throws {
        let json = """
        [{"id":1,"iid":68,"project_id":5,"web_url":"http://h/microgrid/PJ1/l1-ems/-/work_items/68",
        "references":{"full":"microgrid/PJ1/l1-ems#68"},"updated_at":"2026-01-01T00:00:00Z",
        "author":{"id":1,"username":"alice"}}]
        """
        let item = try XCTUnwrap(GitLabDecoding.items(from: data(json), baseURL: baseURL).first)
        XCTAssertEqual(item.projectPath, "microgrid/PJ1/l1-ems")
        XCTAssertEqual(item.projectURL, URL(string: "http://h/microgrid/PJ1/l1-ems"))
        XCTAssertEqual(item.source, .gitLab)
    }

    func testProjectPathFallbackStripsBasePrefix() throws {
        let json = """
        [{"id":1,"iid":3,"project_id":5,"web_url":"http://h/gitlab/g/p/-/issues/3",
        "updated_at":"2026-01-01T00:00:00Z","author":{"id":1,"username":"alice"}}]
        """
        let prefixed = URL(string: "http://h/gitlab")!
        let item = try XCTUnwrap(GitLabDecoding.items(from: data(json), baseURL: prefixed).first)
        XCTAssertEqual(item.projectPath, "g/p")
    }

    func testSkipsItemsMissingRequiredFields() throws {
        func item(removing key: String) -> String {
            var object = try! JSONSerialization.jsonObject(with: Data(fullItem.utf8)) as! [String: Any]
            object.removeValue(forKey: key)
            return String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
        }
        let keys = ["id", "iid", "project_id", "author", "updated_at"]
        let json = "[" + (keys.map(item(removing:)) + [fullItem]).joined(separator: ",") + "]"
        XCTAssertEqual(try GitLabDecoding.items(from: data(json), baseURL: baseURL).count, 1)
    }

    func testMissingTitleAndWebURLBecomeEmpty() throws {
        let json = """
        [{"id":1,"iid":2,"project_id":3,"author":{"id":1,"username":"a"},"updated_at":"2026-11-10T08:30:00Z"}]
        """
        let item = try XCTUnwrap(GitLabDecoding.items(from: data(json), baseURL: baseURL).first)
        XCTAssertEqual(item.title, "")
        XCTAssertEqual(item.webURL, "")
    }

    func testFallsBackToProjectIDRef() throws {
        let json = """
        [{"id":1,"iid":7,"project_id":42,"author":{"id":1,"username":"a"},"updated_at":"2026-11-10T08:30:00Z"}]
        """
        let item = try XCTUnwrap(GitLabDecoding.items(from: data(json), baseURL: baseURL).first)
        XCTAssertEqual(item.ref, "42#7")
    }

    func testOddOptionalFieldsDoNotDropItem() throws {
        let json = """
        [{"id":1,"iid":7,"project_id":42,"author":{"id":1,"username":"a"},
          "updated_at":"2026-11-10T08:30:00Z",
          "milestone":"v1","labels":[{"name":"x"}],"issue_type":3}]
        """
        let item = try XCTUnwrap(GitLabDecoding.items(from: data(json), baseURL: baseURL).first)
        XCTAssertNil(item.milestone)
        XCTAssertEqual(item.labels, [])
        XCTAssertEqual(item.assignees, [])
        XCTAssertEqual(item.kind, .issue)
    }

    func testTopLevelObjectIsBadFormat() {
        XCTAssertThrowsError(try GitLabDecoding.items(from: data(#"{"message":"x"}"#), baseURL: baseURL)) { error in
            XCTAssertEqual(error as? GitLabError, .badFormat)
        }
    }

    func testKindMapping() {
        XCTAssertEqual(GitLabItemKind(issueType: "issue"), .issue)
        XCTAssertEqual(GitLabItemKind(issueType: "task"), .task)
        XCTAssertEqual(GitLabItemKind(issueType: "incident"), .incident)
        XCTAssertEqual(GitLabItemKind(issueType: "test_case"), .testCase)
        XCTAssertEqual(GitLabItemKind(issueType: nil), .issue)
        XCTAssertEqual(GitLabItemKind(issueType: "epic"), .other("epic"))
        XCTAssertEqual(GitLabItemKind.issue.title, "Issue")
        XCTAssertEqual(GitLabItemKind.task.title, "Task")
        XCTAssertEqual(GitLabItemKind.incident.title, "Incident")
        XCTAssertEqual(GitLabItemKind.testCase.title, "Test case")
        XCTAssertEqual(GitLabItemKind.other("epic").title, "epic")
        XCTAssertEqual(GitLabItemKind.task.sortRank, 0)
        XCTAssertEqual(GitLabItemKind.issue.sortRank, 1)
        XCTAssertEqual(GitLabItemKind.incident.sortRank, 2)
        XCTAssertEqual(GitLabItemKind.other("epic").sortRank, 2)
    }

    func testDecodesNotesWithSystemFlag() throws {
        let json = """
        [{"id":5,"body":"你好","system":false,"created_at":"2026-11-10T08:30:00Z","author":{"id":1,"username":"a"}},
         {"id":6,"body":"changed label","system":true,"created_at":"2026-11-10T08:31:00.500Z","author":{"id":1,"username":"a"}}]
        """
        let notes = try GitLabDecoding.notes(from: data(json))
        XCTAssertEqual(notes.map(\.id), [5, 6])
        XCTAssertEqual(notes.map(\.isSystem), [false, true])
        XCTAssertEqual(notes[0].body, "你好")
    }

    func testDecodesUserDisplayName() throws {
        let named = try GitLabDecoding.user(from: data(#"{"id":1,"username":"alice","name":"Alice"}"#))
        XCTAssertEqual(named.displayName, "Alice")
        let blank = try GitLabDecoding.user(from: data(#"{"id":1,"username":"alice","name":""}"#))
        XCTAssertEqual(blank.displayName, "alice")
        let missing = try GitLabDecoding.user(from: data(#"{"id":1,"username":"alice"}"#))
        XCTAssertEqual(missing.displayName, "alice")
    }

    func testErrorMessagesNeverContainToken() {
        let token = "test-token-not-real"
        let errors: [GitLabError] = [
            .notConfigured, .cancelled, .tokenNotFound, .keychainUnavailable,
            .unreachable(host: "gitlab.internal"), .insecureHTTPBlocked, .unauthorized,
            .forbidden, .redirectedToOtherHost, .http(status: 503, path: "/api/v4/issues"),
            .network(code: -1001), .badFormat,
        ]
        for error in errors {
            XCTAssertFalse(error.message.contains(token))
            XCTAssertFalse(error.description.contains(token))
            XCTAssertEqual(error.description, error.message)
        }
        XCTAssertEqual(GitLabError.tokenNotFound.tokenHint?.command,
                       #"security add-generic-password -a "$USER" -s gitlab-token -w"#)
        XCTAssertNil(GitLabError.badFormat.tokenHint)
        XCTAssertTrue(GitLabError.unreachable(host: "x").offersPrivacySettings)
        XCTAssertFalse(GitLabError.forbidden.offersPrivacySettings)
        XCTAssertTrue(GitLabError.unreachable(host: "gitlab.internal").message.contains("gitlab.internal"))
        XCTAssertEqual(GitLabError.http(status: 503, path: "/x").message, "GitLab 回應 HTTP 503。")
        XCTAssertEqual(GitLabError.network(code: -1001).message, "連線 GitLab 時發生錯誤（錯誤碼 -1001）。")
    }
}
