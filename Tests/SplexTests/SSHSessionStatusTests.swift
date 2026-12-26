import AppKit
import XCTest
@testable import Splex

/// 前景是 ssh 的窗格算 IDLE（沒有東西在本機跑）；響鈴照樣讓它變 WAIT。
@MainActor
final class SSHSessionStatusTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private var manager: WorkspaceManager!
    private var fake: FakeTerminalSession!
    private var workspaceID: WorkspaceID!
    private var sessionID: SessionID!
    private var changes: [WorkspaceChange] = []

    /// Workspace A 跑被測窗格，之後再建 B 讓 A 不是正在看的那個。
    override func setUpWithError() throws {
        try super.setUpWithError()
        manager = WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/a", "/work/b"].contains($0) },
            isAppActive: { true }, locateConversation: { _ in nil })
        workspaceID = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        fake = try XCTUnwrap(engine.createdSessions.last)
        sessionID = try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab?.paneSessions.values.first)
        _ = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        manager.onChange = { [unowned self] in changes.append($0) }
    }

    func testSSHPaneCountsAsIdle() {
        fake.isAtShellPrompt = false
        fake.sshCommand = SSHCommand(arguments: ["host"])
        XCTAssertEqual(manager.status(of: sessionID, in: workspaceID), .idle)
    }

    func testBellOnSSHPaneStillRaisesWait() {
        fake.sshCommand = SSHCommand(arguments: ["host"])
        XCTAssertTrue(fake.simulateAttention(.bell))
        XCTAssertEqual(manager.status(of: sessionID, in: workspaceID), .waiting)
    }

    func testSSHChangeNotifiesOnRefreshEvenIfStatusIsSame() {
        fake.isAtShellPrompt = true
        manager.refreshStatuses()
        changes.removeAll()
        fake.sshCommand = SSHCommand(arguments: ["host"])
        manager.refreshStatuses()
        XCTAssertTrue(changes.contains(.attention))
    }
}
