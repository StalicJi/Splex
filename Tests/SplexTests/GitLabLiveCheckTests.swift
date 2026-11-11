import XCTest

/// 連線實測：確認純 HTTP 連到區域網路的 GitLab 不會被 ATS 擋下。
/// 只有手動帶環境變數時才會執行，平常（含 CI）一律略過。
final class GitLabLiveCheckTests: XCTestCase {
    func testPlainHTTPRequestIsNotBlockedByATS() async throws {
        guard let baseURL = ProcessInfo.processInfo.environment["SPLEX_LIVE_GITLAB_URL"],
              let url = URL(string: baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/api/v4/version")
        else {
            throw XCTSkip("未設定 SPLEX_LIVE_GITLAB_URL，略過連線實測")
        }

        do {
            let (_, response) = try await URLSession.shared.data(from: url)
            // 不帶 token，任何 HTTP 狀態碼（預期 401）都代表請求有送出去。
            XCTAssertNotNil(response as? HTTPURLResponse)
        } catch let error as URLError {
            XCTAssertNotEqual(
                error.code, .appTransportSecurityRequiresSecureConnection,
                "被 ATS 擋下，URLError.code = \(error.code.rawValue)")
            XCTFail("連線失敗，URLError.code = \(error.code.rawValue)")
        }
    }
}
