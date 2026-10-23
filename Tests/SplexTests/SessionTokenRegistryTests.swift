import XCTest
@testable import Splex

/// 每個終端機的控制 token 發放與反查。
@MainActor
final class SessionTokenRegistryTests: XCTestCase {
    private var liveSessions: Set<SessionID> = []

    private func makeRegistry(
        randomBytes: @escaping (Int) -> [UInt8]? = SessionTokenRegistry.secureRandomBytes
    ) -> SessionTokenRegistry {
        SessionTokenRegistry(isLive: { [unowned self] in self.liveSessions.contains($0) }, randomBytes: randomBytes)
    }

    func testIssuesDistinctHexTokens() throws {
        let registry = makeRegistry()
        let first = SessionID()
        let second = SessionID()
        liveSessions = [first, second]

        let firstToken = try XCTUnwrap(registry.issue(for: first))
        let secondToken = try XCTUnwrap(registry.issue(for: second))

        XCTAssertEqual(firstToken.count, 64)
        XCTAssertNotNil(firstToken.range(of: "^[0-9a-f]{64}$", options: .regularExpression))
        XCTAssertNotEqual(firstToken, secondToken)
        XCTAssertEqual(registry.sessionID(for: firstToken), first)
        XCTAssertEqual(registry.sessionID(for: secondToken), second)
        XCTAssertNil(registry.sessionID(for: String(repeating: "0", count: 64)))
    }

    func testRejectsTokenOfDeadSession() throws {
        let registry = makeRegistry()
        let session = SessionID()
        liveSessions = [session]
        let token = try XCTUnwrap(registry.issue(for: session))

        liveSessions = []

        XCTAssertNil(registry.sessionID(for: token))
    }

    func testRestartedSessionGetsNewTokenAndOldOneFails() throws {
        let registry = makeRegistry()
        let oldSession = SessionID()
        let newSession = SessionID()
        liveSessions = [oldSession]
        let oldToken = try XCTUnwrap(registry.issue(for: oldSession))

        liveSessions = [newSession]
        let newToken = try XCTUnwrap(registry.issue(for: newSession))

        XCTAssertNil(registry.sessionID(for: oldToken))
        XCTAssertEqual(registry.sessionID(for: newToken), newSession)
    }

    func testPrunesDeadEntriesOnIssue() throws {
        let registry = makeRegistry()
        let dead = SessionID()
        let alive = SessionID()
        liveSessions = [dead]
        _ = registry.issue(for: dead)
        XCTAssertEqual(registry.count, 1)

        liveSessions = [alive]
        _ = registry.issue(for: alive)

        XCTAssertEqual(registry.count, 1)
    }

    func testRandomFailureIssuesNothing() {
        let registry = makeRegistry(randomBytes: { _ in nil })
        let session = SessionID()
        liveSessions = [session]

        XCTAssertNil(registry.issue(for: session))
        XCTAssertEqual(registry.count, 0)
    }
}
