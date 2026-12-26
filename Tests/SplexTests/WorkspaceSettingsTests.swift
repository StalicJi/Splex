import XCTest
@testable import Splex

/// 編輯 Workspace / Project 設定：欄位驗證、只影響新的終端機、Project 關聯規則。
@MainActor
final class WorkspaceSettingsTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private var changes: [WorkspaceChange] = []

    private func makeManager() -> WorkspaceManager {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/a", "/work/a/src", "/work/b"].contains($0) }, locateConversation: { _ in nil })
        manager.onChange = { [unowned self] in self.changes.append($0) }
        return manager
    }

    private func draft(_ manager: WorkspaceManager, _ id: WorkspaceID) throws -> WorkspaceSettingsDraft {
        try XCTUnwrap(manager.settingsDraft(for: id))
    }

    /// 在作用中窗格旁分割，回傳新終端機實際收到的設定。
    private func splitAndCaptureConfiguration(
        _ manager: WorkspaceManager, _ id: WorkspaceID
    ) throws -> TerminalSessionConfiguration {
        let pane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        manager.split(pane, placement: .right, in: id)
        return try XCTUnwrap(engine.createdSessions.last).configuration
    }

    func testDraftReflectsCurrentSettings() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: true)

        let current = try draft(manager, id)

        XCTAssertEqual(current.name, "A")
        XCTAssertEqual(current.workingDirectory, "/work/a")
        XCTAssertEqual(current.defaultCommand, "")
        XCTAssertEqual(current.environment, [:])
        XCTAssertEqual(current.project, ProjectSettingsDraft(name: "a", environment: [:]))
    }

    func testAppliedSettingsAffectOnlyNewSessions() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: true)
        let running = try XCTUnwrap(engine.createdSessions.first)
        var updated = try draft(manager, id)
        updated.name = "  API  "
        updated.defaultCommand = " claude "
        updated.environment = ["SHARED": "workspace", "WS_ONLY": "1"]
        updated.project = ProjectSettingsDraft(name: "Backend", environment: ["SHARED": "project", "PJ_ONLY": "1"])

        try manager.applySettings(updated, to: id)

        XCTAssertFalse(running.isClosed, "執行中的終端機不受影響")
        XCTAssertEqual(manager.workspace(id)?.name, "API")
        XCTAssertEqual(manager.workspace(id)?.settings.defaultCommand, "claude")
        XCTAssertEqual(manager.project(manager.workspace(id)?.projectID)?.name, "Backend")
        XCTAssertTrue(changes.contains(.list) && changes.contains(.content(id)))

        let configuration = try splitAndCaptureConfiguration(manager, id)
        XCTAssertEqual(configuration.command, "claude")
        XCTAssertEqual(configuration.environment, ["SHARED": "workspace", "WS_ONLY": "1", "PJ_ONLY": "1"],
                       "Workspace 的環境變數優先於 Project")
    }

    func testBlankNameKeepsOldNameAndBlankCommandMeansLoginShell() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        var updated = try draft(manager, id)
        updated.defaultCommand = "claude"
        try manager.applySettings(updated, to: id)

        updated.name = "   "
        updated.defaultCommand = "  "
        try manager.applySettings(updated, to: id)

        XCTAssertEqual(manager.workspace(id)?.name, "A")
        XCTAssertNil(manager.workspace(id)?.settings.defaultCommand)
    }

    func testMissingDirectoryIsRejectedWithoutChangingAnything() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let before = manager.workspace(id)
        var updated = try draft(manager, id)
        updated.name = "B"
        updated.workingDirectory = "/missing"

        XCTAssertThrowsError(try manager.applySettings(updated, to: id)) { error in
            XCTAssertEqual(error as? WorkspaceManagerError, .directoryNotFound("/missing"))
        }
        XCTAssertEqual(manager.workspace(id), before)
    }

    func testWorkingDirectoryIsStandardized() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        var updated = try draft(manager, id)
        updated.workingDirectory = "/work/a/src/"
        try manager.applySettings(updated, to: id)
        XCTAssertEqual(manager.workspace(id)?.workingDirectory, "/work/a/src")
    }

    // MARK: - Project 關聯

    func testLinkingReusesExistingProjectForSameDirectory() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: true)
        var projectSettings = try XCTUnwrap(try draft(manager, a).project)
        projectSettings.environment = ["TOKEN": "x"]
        var updatedA = try draft(manager, a)
        updatedA.project = projectSettings
        try manager.applySettings(updatedA, to: a)
        let b = try manager.createWorkspace(name: "B", workingDirectory: "/work/a", linkToProject: false)

        let suggestion = manager.projectDraft(forLinking: b, directory: "/work/a")
        XCTAssertEqual(suggestion.environment, ["TOKEN": "x"], "勾選關聯時帶入既有 Project 的設定")
        var updatedB = try draft(manager, b)
        updatedB.project = suggestion
        try manager.applySettings(updatedB, to: b)

        XCTAssertEqual(manager.workspace(b)?.projectID, manager.workspace(a)?.projectID)
        XCTAssertEqual(manager.otherWorkspaceNames(sharingProjectWith: b), ["A"])
    }

    func testProjectDraftForNewDirectoryUsesFolderName() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/b", linkToProject: false)
        XCTAssertEqual(manager.projectDraft(forLinking: id, directory: "/work/b"),
                       ProjectSettingsDraft(name: "b", environment: [:]))
    }

    func testUnlinkingKeepsProjectForOtherWorkspaces() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: true)
        let projectID = try XCTUnwrap(manager.workspace(id)?.projectID)
        var updated = try draft(manager, id)
        updated.project = nil

        try manager.applySettings(updated, to: id)

        XCTAssertNil(manager.workspace(id)?.projectID)
        XCTAssertNotNil(manager.project(projectID), "解除關聯不刪除 Project")
    }

    func testChangingDirectoryKeepsProjectLink() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: true)
        let projectID = manager.workspace(id)?.projectID
        var updated = try draft(manager, id)
        updated.workingDirectory = "/work/a/src"

        try manager.applySettings(updated, to: id)

        XCTAssertEqual(manager.workspace(id)?.projectID, projectID, "Workspace 可以指向 Project 的子目錄")
    }

    func testBlankProjectNameFallsBackToFolderName() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: true)
        var updated = try draft(manager, id)
        updated.project?.name = " "
        try manager.applySettings(updated, to: id)
        XCTAssertEqual(manager.project(manager.workspace(id)?.projectID)?.name, "a")
    }

    func testSharedProjectEnvironmentReachesOtherWorkspaces() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: true)
        let b = try manager.createWorkspace(name: "B", workingDirectory: "/work/a", linkToProject: true)
        var updated = try draft(manager, a)
        updated.project?.environment = ["SHARED_TOKEN": "1"]

        try manager.applySettings(updated, to: a)

        XCTAssertEqual(try splitAndCaptureConfiguration(manager, b).environment, ["SHARED_TOKEN": "1"])
    }
}
