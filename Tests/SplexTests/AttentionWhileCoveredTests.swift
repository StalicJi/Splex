import XCTest
@testable import Splex

/// 終端機被 Git 歷史或審閱蓋住時，Manager 不能把它當成「使用者正在看」。
@MainActor
final class AttentionWhileCoveredTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private var changes: [WorkspaceChange] = []

    private func makeManager() -> WorkspaceManager {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/a"].contains($0) },
            isAppActive: { true })
        manager.onChange = { [unowned self] in self.changes.append($0) }
        return manager
    }

    /// 建立一個 Workspace（選取中），回傳它與作用中窗格的 Session。
    private func makeSelectedWorkspace(in manager: WorkspaceManager) throws -> (id: WorkspaceID, active: SessionID) {
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let workspace = try XCTUnwrap(manager.workspace(id))
        let tab = try XCTUnwrap(workspace.selectedTab)
        return (id, try XCTUnwrap(tab.paneSessions[tab.activePaneID]))
    }

    // MARK: - 測試

    func testAgentAlertWhileCoveredIsRaised() throws {
        let manager = makeManager()
        let (_, active) = try makeSelectedWorkspace(in: manager)
        manager.isTerminalCovered = { true }

        XCTAssertTrue(manager.raiseAgentAlert(.waiting("等你授權"), for: active))
        XCTAssertEqual(manager.attentionCount, 1)
    }

    func testUncoveringClearsNoticeOfNowVisibleTerminal() throws {
        let manager = makeManager()
        let (_, active) = try makeSelectedWorkspace(in: manager)
        manager.isTerminalCovered = { true }
        manager.raiseAgentAlert(.waiting("等你授權"), for: active)
        changes.removeAll()

        manager.isTerminalCovered = { false }
        manager.terminalCoverageDidChange()

        XCTAssertEqual(manager.attentionCount, 0)
        XCTAssertTrue(changes.contains(.attention))
    }

    func testCoverageChangeWithoutNoticeChangeSendsNothing() throws {
        let manager = makeManager()
        _ = try makeSelectedWorkspace(in: manager)
        changes.removeAll()

        manager.terminalCoverageDidChange()

        XCTAssertFalse(changes.contains(.attention))
    }

    func testClearAnsweredNoticesKeepsOtherKinds() throws {
        let manager = makeManager()
        let (id, first) = try makeSelectedWorkspace(in: manager)
        manager.newTab(in: id)
        let tab = try XCTUnwrap(manager.workspace(id)?.selectedTab)
        let second = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        XCTAssertNotEqual(first, second)
        manager.isTerminalCovered = { true }
        manager.raiseAgentAlert(.answered("好了", at: Date()), for: first)
        manager.raiseAgentAlert(.waiting("等你授權"), for: second)
        changes.removeAll()

        manager.clearAnsweredNotices(in: id)

        XCTAssertEqual(manager.attentionCount, 1)
        XCTAssertEqual(manager.attentionNotices.first?.sessionID, second)
        XCTAssertTrue(changes.contains(.attention))
    }
}
