import XCTest
@testable import Splex

final class GitLabErrorTests: XCTestCase {
    private let gitLabCases: [GitLabError] = [
        .notConfigured, .cancelled, .tokenNotFound, .keychainUnavailable,
        .unreachable(host: "gitlab.example"), .insecureHTTPBlocked, .unauthorized,
        .forbidden, .redirectedToOtherHost, .http(status: 500, path: "x"),
        .network(code: -1), .badFormat,
    ]

    func testGitLabMessagesUnchanged() {
        for error in gitLabCases {
            XCTAssertEqual(error.presentation(for: .gitLab).message, error.message)
        }
        XCTAssertTrue(GitLabError.unreachable(host: "x").presentation(for: .gitLab).offersPrivacySettings)
        XCTAssertEqual(GitLabError.tokenNotFound.presentation(for: .gitLab).hint, GitLabError.tokenNotFound.tokenHint)
    }

    func testPostFailureMessages() {
        XCTAssertEqual(GitLabError.unauthorized.postFailureMessage(for: .gitLab), "token 無效或已過期，留言沒有送出。")
        XCTAssertEqual(
            GitLabError.forbidden.postFailureMessage(for: .gitLab),
            "這個 token 沒有寫入權限（需要 api scope），或你不能在這張單留言。")
        XCTAssertEqual(
            GitLabError.forbidden.postFailureMessage(for: .gitHub),
            "gh 的登入沒有寫入權限（需要 repo scope），或你不能在這張單留言。")
        XCTAssertEqual(
            GitLabError.http(status: 404, path: "x").postFailureMessage(for: .gitLab),
            "找不到這張單或這個討論串，可能已被刪除或移動。")
        XCTAssertEqual(
            GitLabError.postOutcomeUnknown.postFailureMessage(for: .gitHub),
            "不確定有沒有送出，請先確認上面的留言再決定要不要重試。")
        let other = GitLabError.unreachable(host: "h")
        XCTAssertEqual(
            other.postFailureMessage(for: .gitHub), "留言沒有送出：" + other.presentation(for: .gitHub).message)
    }

    func testGitHubPresentation() {
        XCTAssertEqual(GitLabError.ghNotFound.presentation(for: .gitHub).hint?.command, "brew install gh")
        XCTAssertEqual(GitLabError.ghNotLoggedIn.presentation(for: .gitHub).hint?.command, "gh auth login")
        XCTAssertEqual(GitLabError.unauthorized.presentation(for: .gitHub).hint?.command, "gh auth refresh")
        XCTAssertEqual(GitLabError.ssoRequired.presentation(for: .gitHub).hint?.command, "gh auth refresh")

        let unreachable = GitLabError.unreachable(host: "api.github.com").presentation(for: .gitHub)
        XCTAssertEqual(unreachable.message, "連不上 GitHub（api.github.com）。")
        XCTAssertFalse(unreachable.offersPrivacySettings)

        XCTAssertTrue(GitLabError.http(status: 500, path: "x").presentation(for: .gitHub).message.contains("GitHub 回應 HTTP 500"))
        XCTAssertEqual(GitLabError.notConfigured.presentation(for: .gitHub).message, "GitHub 尚未開啟。")
        XCTAssertNil(GitLabError.keychainUnavailable.presentation(for: .gitHub).hint)
    }

    func testRateLimitedTime() throws {
        let resetAt = try XCTUnwrap(Calendar.current.date(bySettingHour: 14, minute: 5, second: 0, of: Date()))
        XCTAssertEqual(GitLabError.rateLimited(resetAt: resetAt).presentation(for: .gitHub).message,
                       "GitHub API 次數用完，14:05 後再試。")
        XCTAssertEqual(GitLabError.rateLimited(resetAt: nil).presentation(for: .gitHub).message,
                       "GitHub API 次數用完，稍後再試。")
    }
}
