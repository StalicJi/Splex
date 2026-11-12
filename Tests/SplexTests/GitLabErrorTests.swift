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
