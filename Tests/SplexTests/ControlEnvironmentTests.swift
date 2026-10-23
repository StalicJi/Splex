import XCTest
@testable import Splex

/// 計算每個終端機最終環境變數的純函式。
final class ControlEnvironmentTests: XCTestCase {
    private let helpersPath = "/Users/me/Splex.app/Contents/Helpers"

    private func apply(
        to environment: [String: String] = [:],
        token: String? = "token",
        socketPath: String? = "/tmp/splex.sock"
    ) -> [String: String] {
        ControlEnvironment.apply(
            to: environment,
            token: token,
            socketPath: socketPath,
            helpersPath: helpersPath,
            processPath: "/usr/bin:/bin"
        )
    }

    func testInjectsTokenSocketAndCLI() {
        let result = apply(to: ["HOME": "/Users/me"])

        XCTAssertEqual(result["SPLEX_SESSION_TOKEN"], "token")
        XCTAssertEqual(result["SPLEX_SOCKET"], "/tmp/splex.sock")
        XCTAssertEqual(result["SPLEX_CLI"], helpersPath + "/splex")
        XCTAssertEqual(result["PATH"], helpersPath + ":/usr/bin:/bin")
        XCTAssertEqual(result["HOME"], "/Users/me")
    }

    func testUnavailableInjectsOnlyCLIAndPath() {
        let result = apply(token: nil)

        XCTAssertNil(result["SPLEX_SESSION_TOKEN"])
        XCTAssertNil(result["SPLEX_SOCKET"])
        XCTAssertEqual(result["SPLEX_CLI"], helpersPath + "/splex")
        XCTAssertEqual(result["PATH"], helpersPath + ":/usr/bin:/bin")
    }

    func testKeepsConfiguredPath() {
        let result = apply(to: ["PATH": "/custom/bin"])

        XCTAssertEqual(result["PATH"], helpersPath + ":/custom/bin")
    }

    func testDropsOtherSplexHelpers() {
        let path = "/Applications/Splex.app/Contents/Helpers:/custom/bin:" + helpersPath + "::/usr/bin"

        let result = apply(to: ["PATH": path])

        XCTAssertEqual(result["PATH"], helpersPath + ":/custom/bin:/usr/bin")
    }

    func testOverridesForgedToken() {
        let forged = ["SPLEX_SESSION_TOKEN": "forged", "SPLEX_SOCKET": "/tmp/forged.sock"]

        let injected = apply(to: forged)
        XCTAssertEqual(injected["SPLEX_SESSION_TOKEN"], "token")
        XCTAssertEqual(injected["SPLEX_SOCKET"], "/tmp/splex.sock")

        let unavailable = apply(to: forged, socketPath: nil)
        XCTAssertNil(unavailable["SPLEX_SESSION_TOKEN"])
        XCTAssertNil(unavailable["SPLEX_SOCKET"])
    }
}
