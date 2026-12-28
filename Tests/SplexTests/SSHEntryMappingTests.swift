import XCTest
@testable import Splex

private final class TestClock: @unchecked Sendable {
    var time = Date(timeIntervalSince1970: 1_000)
}

@MainActor
final class SSHEntryMappingTests: XCTestCase {
    private let engine = FakeTerminalEngine()
    private let clock = TestClock()
    private var manager: WorkspaceManager!
    private var workspaceID: WorkspaceID!

    override func setUpWithError() throws {
        try super.setUpWithError()
        manager = WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/app", "/work/other"].contains($0) },
            locateConversation: { _ in nil },
            now: { [clock] in clock.time })
        workspaceID = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
    }

    private func command(_ text: String) throws -> SSHCommand {
        try SSHCommand.parse(text).get()
    }

    /// 依版面順序列出 Workspace 目前所有窗格的 Session。
    private func paneSessionIDs(in id: WorkspaceID? = nil) -> [SessionID] {
        guard let workspace = manager.workspace(id ?? workspaceID) else { return [] }
        return workspace.tabs.flatMap { tab in tab.layout.paneIDs.compactMap { tab.paneSessions[$0] } }
    }

    private func fakeSession(_ sessionID: SessionID) throws -> FakeTerminalSession {
        try XCTUnwrap(manager.liveSession(sessionID) as? FakeTerminalSession)
    }

    private func firstPane() throws -> PaneID {
        try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab?.activePaneID)
    }

    private func addSecondPane() throws -> SessionID {
        manager.split(try firstPane(), placement: .right, in: workspaceID)
        return try XCTUnwrap(paneSessionIDs().last)
    }

    private func connectionID(of sessionID: SessionID) -> SSHConnectionID? {
        manager.workspace(workspaceID)?.sessions[sessionID]?.sshConnectionID
    }

    func testSavedWithoutPanesIsDisconnected() throws {
        let id = try manager.addSSHConnection(name: "甲", command: command("a@one"), to: workspaceID)
        let entries = manager.sshEntries(in: workspaceID)
        XCTAssertEqual(entries.map(\.id), [.saved(id)])
        XCTAssertFalse(entries[0].isConnected)
        XCTAssertTrue(entries[0].isSaved)
        XCTAssertEqual(entries[0].sessions, [])
    }

    func testManualSshWithSameArgumentsMapsToSavedAndFillsID() throws {
        let id = try manager.addSSHConnection(name: "甲", command: command("-p 22 a"), to: workspaceID)
        let sessionID = try XCTUnwrap(paneSessionIDs().first)
        try fakeSession(sessionID).sshCommand = command("-p 22 a")
        manager.refreshStatuses()

        let entries = manager.sshEntries(in: workspaceID)
        XCTAssertEqual(entries.map(\.id), [.saved(id)])
        XCTAssertTrue(entries[0].isConnected)
        XCTAssertEqual(entries[0].sessions, [sessionID])
        XCTAssertEqual(connectionID(of: sessionID), id)
    }

    func testDifferentArgumentsBecomeUnsavedAndClearStaleID() throws {
        let id = try manager.addSSHConnection(name: "甲", command: command("-p 22 a"), to: workspaceID)
        let sessionID = try XCTUnwrap(paneSessionIDs().first)
        let fake = try fakeSession(sessionID)
        fake.sshCommand = try command("-p 22 a")
        manager.refreshStatuses()
        XCTAssertEqual(connectionID(of: sessionID), id)

        fake.sshCommand = try command("a -p 22")
        manager.refreshStatuses()

        let entries = manager.sshEntries(in: workspaceID)
        XCTAssertEqual(entries.map(\.id), [.saved(id), .unsaved(try command("a -p 22"))])
        XCTAssertFalse(entries[0].isConnected)
        XCTAssertTrue(entries[1].isConnected)
        XCTAssertFalse(entries[1].isSaved)
        XCTAssertNil(connectionID(of: sessionID))
    }

    func testPanesWithSameUnsavedArgumentsMergeIntoOneEntry() throws {
        let second = try addSecondPane()
        let sessionIDs = paneSessionIDs()
        for sessionID in sessionIDs { try fakeSession(sessionID).sshCommand = command("host") }
        manager.refreshStatuses()

        let entries = manager.sshEntries(in: workspaceID)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].sessions.count, 2)
        XCTAssertTrue(entries[0].sessions.contains(second))
        XCTAssertEqual(entries[0].name, "host")
    }

    func testUnsavedEntryDisappearsWhenSshEnds() throws {
        let sessionID = try XCTUnwrap(paneSessionIDs().first)
        let fake = try fakeSession(sessionID)
        fake.sshCommand = try command("host")
        manager.refreshStatuses()
        XCTAssertEqual(manager.sshEntries(in: workspaceID).count, 1)

        fake.sshCommand = nil
        manager.refreshStatuses()
        XCTAssertEqual(manager.sshEntries(in: workspaceID), [])
    }

    func testPendingLaunchCountsAsConnectedBeforeDetected() throws {
        let id = try manager.addSSHConnection(name: "甲", command: command("host"), to: workspaceID)
        let sessionID = try XCTUnwrap(paneSessionIDs().first)
        manager.markLaunched(sessionID, connection: id, command: try command("host"))
        manager.refreshStatuses()

        let entries = manager.sshEntries(in: workspaceID)
        XCTAssertEqual(entries.map(\.id), [.saved(id)])
        XCTAssertTrue(entries[0].isConnected)
        XCTAssertEqual(entries[0].sessions, [sessionID])
    }

    func testPendingLaunchExpiresAfterTenSeconds() throws {
        let id = try manager.addSSHConnection(name: "甲", command: command("host"), to: workspaceID)
        let sessionID = try XCTUnwrap(paneSessionIDs().first)
        manager.markLaunched(sessionID, connection: id, command: try command("host"))

        clock.time += 9
        manager.refreshStatuses()
        XCTAssertTrue(manager.sshEntries(in: workspaceID)[0].isConnected)

        clock.time += 1
        manager.refreshStatuses()
        XCTAssertFalse(manager.sshEntries(in: workspaceID)[0].isConnected)
        XCTAssertNil(manager.launchedSSH[sessionID])
    }

    func testLaunchedWithAliasArgumentsStaysMappedToConnection() throws {
        let id = try manager.addSSHConnection(name: "甲", command: command("host"), to: workspaceID)
        let sessionID = try XCTUnwrap(paneSessionIDs().first)
        manager.markLaunched(sessionID, connection: id, command: try command("host"))
        try fakeSession(sessionID).sshCommand = command("-A host")
        manager.refreshStatuses()

        let entries = manager.sshEntries(in: workspaceID)
        XCTAssertEqual(entries.map(\.id), [.saved(id)])
        XCTAssertEqual(entries[0].sessions, [sessionID])
        XCTAssertEqual(connectionID(of: sessionID), id)
        XCTAssertEqual(manager.launchedSSH[sessionID]?.hasStarted, true)
    }

    func testLaunchedEntryClearedWhenSshEnds() throws {
        let id = try manager.addSSHConnection(name: "甲", command: command("host"), to: workspaceID)
        let sessionID = try XCTUnwrap(paneSessionIDs().first)
        let fake = try fakeSession(sessionID)
        manager.markLaunched(sessionID, connection: id, command: try command("host"))
        fake.sshCommand = try command("host")
        manager.refreshStatuses()

        fake.sshCommand = nil
        manager.refreshStatuses()
        XCTAssertNil(manager.launchedSSH[sessionID])
        XCTAssertFalse(manager.sshEntries(in: workspaceID)[0].isConnected)

        fake.sshCommand = try command("other")
        manager.refreshStatuses()
        let entries = manager.sshEntries(in: workspaceID)
        XCTAssertEqual(entries.map(\.id), [.saved(id), .unsaved(try command("other"))])
        XCTAssertFalse(entries[0].isConnected)
    }

    func testClosingPaneDuringPendingLaunchRemovesEntry() throws {
        let id = try manager.addSSHConnection(name: "甲", command: command("host"), to: workspaceID)
        let second = try addSecondPane()
        manager.markLaunched(second, connection: id, command: try command("host"))
        XCTAssertTrue(manager.sshEntries(in: workspaceID)[0].isConnected)

        let pane = try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab?.activePaneID)
        manager.closePane(pane, in: workspaceID)
        manager.refreshStatuses()

        XCTAssertFalse(manager.sshEntries(in: workspaceID)[0].isConnected)
        XCTAssertNil(manager.launchedSSH[second])
    }

    func testTransferClearsIDAndLaunchedRecord() throws {
        let id = try manager.addSSHConnection(name: "甲", command: command("host"), to: workspaceID)
        let second = try addSecondPane()
        let other = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        try fakeSession(second).sshCommand = command("host")
        manager.markLaunched(second, connection: id, command: try command("host"))
        manager.refreshStatuses()
        XCTAssertEqual(connectionID(of: second), id)

        let pane = try XCTUnwrap(manager.workspace(workspaceID)?.tabs.first?.paneSessions.first { $0.value == second }?.key)
        XCTAssertTrue(try manager.transfer(.pane(pane), to: other))

        XCTAssertNil(manager.launchedSSH[second])
        XCTAssertNil(manager.workspace(other)?.sessions[second]?.sshConnectionID)
        XCTAssertEqual(manager.sshEntries(in: other).map(\.id), [.unsaved(try command("host"))])
        XCTAssertFalse(manager.sshEntries(in: workspaceID)[0].isConnected)
    }

    func testRemovingConnectionKeepsPaneAsUnsaved() throws {
        let id = try manager.addSSHConnection(name: "甲", command: command("host"), to: workspaceID)
        let sessionID = try XCTUnwrap(paneSessionIDs().first)
        let fake = try fakeSession(sessionID)
        manager.markLaunched(sessionID, connection: id, command: try command("host"))
        fake.sshCommand = try command("host")
        manager.refreshStatuses()

        manager.removeSSHConnection(id, in: workspaceID)
        XCTAssertTrue(manager.sshEntries(in: workspaceID).map(\.id) == [.unsaved(try command("host"))])
        XCTAssertNil(connectionID(of: sessionID))
        XCTAssertNil(manager.launchedSSH[sessionID])
        XCTAssertTrue(manager.liveSession(sessionID) != nil)
    }

    func testSaveUnsavedLinksLivePanesAndRejectsSecretTool() throws {
        let sessionID = try XCTUnwrap(paneSessionIDs().first)
        try fakeSession(sessionID).sshCommand = command("host")
        manager.refreshStatuses()

        let id = try manager.saveUnsavedSSH(command("host"), in: workspaceID)
        XCTAssertEqual(connectionID(of: sessionID), id)
        let entries = manager.sshEntries(in: workspaceID)
        XCTAssertEqual(entries.map(\.id), [.saved(id)])
        XCTAssertEqual(entries[0].sessions, [sessionID])

        let secret = SSHCommand(arguments: ["-o", "ProxyCommand=sshpass", "host"])
        XCTAssertThrowsError(try manager.saveUnsavedSSH(secret, in: workspaceID)) {
            XCTAssertEqual($0 as? SSHCommandError, .secretTool)
        }
    }

    func testEditingConnectionKeepsLaunchedPanesMapped() throws {
        let id = try manager.addSSHConnection(name: "甲", command: command("host"), to: workspaceID)
        let sessionID = try XCTUnwrap(paneSessionIDs().first)
        manager.markLaunched(sessionID, connection: id, command: try command("host"))
        try fakeSession(sessionID).sshCommand = command("host")
        manager.refreshStatuses()

        try manager.updateSSHConnection(id, name: "甲", command: command("-p 2222 host"), in: workspaceID)
        manager.refreshStatuses()

        let entries = manager.sshEntries(in: workspaceID)
        XCTAssertEqual(entries.map(\.id), [.saved(id)])
        XCTAssertEqual(entries[0].sessions, [sessionID])
        XCTAssertEqual(connectionID(of: sessionID), id)
    }

    func testEditingAfterSaveKeepsPaneMappedAndRecordClearedWhenSshEnds() throws {
        let sessionID = try XCTUnwrap(paneSessionIDs().first)
        let fake = try fakeSession(sessionID)
        fake.sshCommand = try command("host")
        manager.refreshStatuses()

        let id = try manager.saveUnsavedSSH(command("host"), in: workspaceID)
        XCTAssertEqual(manager.launchedSSH[sessionID]?.connection, id)
        XCTAssertEqual(manager.launchedSSH[sessionID]?.hasStarted, true)

        try manager.updateSSHConnection(id, name: "甲", command: command("-p 2222 host"), in: workspaceID)
        manager.refreshStatuses()
        XCTAssertEqual(manager.sshEntries(in: workspaceID).map(\.id), [.saved(id)])
        XCTAssertEqual(connectionID(of: sessionID), id)

        fake.sshCommand = nil
        manager.refreshStatuses()
        XCTAssertNil(manager.launchedSSH[sessionID])
        XCTAssertFalse(manager.sshEntries(in: workspaceID)[0].isConnected)
    }
}
