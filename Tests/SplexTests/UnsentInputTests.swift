import XCTest
@testable import Splex

/// 每個窗格是否有使用者還沒送出的輸入（主管 agent 「執行一輪」不能蓋掉草稿）。
@MainActor
final class UnsentInputTests: XCTestCase {
    private var engine = FakeTerminalEngine()

    private func makeManager() -> WorkspaceManager {
        WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { $0 == "/work/a" },
            isAppActive: { true })
    }

    private func makePane(_ manager: WorkspaceManager) throws -> (SessionID, FakeTerminalSession) {
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let tab = try XCTUnwrap(manager.workspace(id)?.selectedTab)
        return (try XCTUnwrap(tab.paneSessions[tab.activePaneID]), try XCTUnwrap(engine.createdSessions.last))
    }

    func testTextSetsUnsentInput() throws {
        let manager = makeManager()
        let (sessionID, session) = try makePane(manager)
        session.simulateUserInput(.text)
        XCTAssertTrue(manager.hasUnsentInput(sessionID))
    }

    func testSubmitClearsUnsentInput() throws {
        let manager = makeManager()
        let (sessionID, session) = try makePane(manager)
        session.simulateUserInput(.text)
        session.simulateUserInput(.submit)
        XCTAssertFalse(manager.hasUnsentInput(sessionID))
        session.simulateUserInput(.text)
        session.simulateUserInput(.interrupt)
        XCTAssertFalse(manager.hasUnsentInput(sessionID))
    }

    func testOtherKeepsUnsentInput() throws {
        let manager = makeManager()
        let (sessionID, session) = try makePane(manager)
        session.simulateUserInput(.text)
        session.simulateUserInput(.other)
        XCTAssertTrue(manager.hasUnsentInput(sessionID))
        let (idle, idleSession) = try makePane(manager)
        idleSession.simulateUserInput(.other)
        XCTAssertFalse(manager.hasUnsentInput(idle))
    }

    func testSendTextDoesNotSetUnsentInput() throws {
        let manager = makeManager()
        let (sessionID, session) = try makePane(manager)
        session.sendText("執行一輪")
        XCTAssertFalse(manager.hasUnsentInput(sessionID))
    }

    func testAnyInputStillClearsAnsweredAttention() throws {
        for kind in [TerminalUserInput.text, .submit, .interrupt, .other] {
            let manager = makeManager()
            let (sessionID, session) = try makePane(manager)
            XCTAssertTrue(manager.raiseAgentAlert(.answered("好了", at: Date()), for: sessionID))
            session.simulateUserInput(kind)
            XCTAssertEqual(manager.attentionCount, 0, "\(kind)")
        }
    }
}
