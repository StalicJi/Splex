import XCTest
@testable import Splex

/// 連線實測：只有手動帶 `SPLEX_LIVE_GITHUB=1` 時才會連 GitHub，平常（含 CI）一律略過。
final class GitHubLiveCheckTests: XCTestCase {
    func testLiveIssues() async throws {
        guard ProcessInfo.processInfo.environment["SPLEX_LIVE_GITHUB"] == "1" else {
            throw XCTSkip("未設定 SPLEX_LIVE_GITHUB，略過 GitHub 連線實測")
        }
        let token = try await GitHubTokenReader().read()
        let transport = URLSessionGitLabTransport()
        defer { transport.invalidate() }
        let client = GitHubClient(token: token, transport: transport)

        _ = try await client.currentUser()
        _ = try await client.openItems()
    }
}
