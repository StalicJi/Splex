import XCTest
@testable import Splex

/// 假的 GitLab 查詢：不碰真的 GitLab、git 或 Keychain。
private struct FakeSupervisorGitLabLookup: SupervisorGitLabLookup {
    var gitLabURL: URL? = URL(string: "https://gitlab.example.com")
    var projectPath: String? = "group/app"
    var username: String? = "alice"

    func baseURL() -> URL? { gitLabURL }
    func projectPath(forRepository root: String) async -> String? { projectPath }
    func currentUsername() async -> String? { username }
}

/// 驗證主管的建立、編輯、移除、重新產生與它對任務的並行規則。
@MainActor
final class SupervisorManagerTests: XCTestCase {
    private let repositoryRoot = "/work/app"
    private var folderRoot: URL!
    private var engine = FakeTerminalEngine()
    private var workspaces: WorkspaceManager!
    private var tasks: TaskManager!

    override func setUp() async throws {
        folderRoot = FileManager.default.temporaryDirectory.appendingPathComponent("SupervisorManagerTests-\(UUID())")
        try FileManager.default.createDirectory(at: folderRoot, withIntermediateDirectories: true)
        let root = folderRoot!
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    }

    private func makeManager(
        lookup: FakeSupervisorGitLabLookup = FakeSupervisorGitLabLookup(), checks: [String] = ["make test"]
    ) -> SupervisorManager {
        engine = FakeTerminalEngine()
        let settings = ProjectCheckSettings(checks: checks.map { ProjectCheck(id: CheckID(), name: $0, command: $0) })
        let project = ProjectModel(id: ProjectID(), name: "app", rootDirectory: repositoryRoot, checkSettings: settings)
        workspaces = WorkspaceManager(
            document: WorkspaceDocument(projects: [project]), sessions: TerminalSessionManager(engine: engine),
            autosaver: nil, directoryExists: { _ in true })
        tasks = TaskManager(workspaces: workspaces, git: FakeTaskGit(), document: TaskDocument(), save: { _ in })
        return SupervisorManager(workspaces: workspaces, tasks: tasks, gitLab: lookup, folderRoot: folderRoot)
    }

    private var projectID: ProjectID? { workspaces.project(forRepository: repositoryRoot)?.id }

    private func createDefault(_ manager: SupervisorManager) async throws -> WorkspaceID {
        let draft = try await manager.makeDraft(forRepository: repositoryRoot)
        return try manager.create(draft, forRepository: repositoryRoot)
    }

    private func assertSupervisorError(
        _ expected: SupervisorError, file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("應該丟錯", file: file, line: line)
        } catch let error as SupervisorError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("錯誤型別不符：\(error)", file: file, line: line)
        }
    }

    // MARK: - 草稿

    func testMakeDraftUsesDefaultsAndCurrentUser() async throws {
        let manager = makeManager()
        let draft = try await manager.makeDraft(forRepository: repositoryRoot)
        XCTAssertEqual(draft.config, SupervisorDefaults.config(
            gitLabProject: "group/app", author: "alice", checkCommands: ["make test"],
            gitLabBaseURL: "https://gitlab.example.com", repositoryRoot: repositoryRoot))
        XCTAssertEqual(draft.rules, SupervisorDefaults.rules)
    }

    func testMakeDraftWithoutUsernameLeavesAuthorsEmpty() async throws {
        let manager = makeManager(lookup: FakeSupervisorGitLabLookup(username: nil))
        let draft = try await manager.makeDraft(forRepository: repositoryRoot)
        XCTAssertEqual(draft.config.allowedAuthors, [])
    }

    func testMakeDraftThrowsForNonGitLabRepository() async {
        let manager = makeManager(lookup: FakeSupervisorGitLabLookup(projectPath: nil))
        await assertSupervisorError(.notGitLabProject) {
            _ = try await manager.makeDraft(forRepository: repositoryRoot)
        }
    }

    func testMakeDraftThrowsWhenGitLabIsNotConfigured() async {
        let manager = makeManager(lookup: FakeSupervisorGitLabLookup(gitLabURL: nil))
        await assertSupervisorError(.gitLabNotConfigured) {
            _ = try await manager.makeDraft(forRepository: repositoryRoot)
        }
    }

    /// 使用者可能從「開啟資料夾」手改檔案，編輯主管要以資料夾為準，不能拿記憶體裡的舊版蓋回去。
    func testMakeDraftReadsFolderEditsMadeOutsideSplex() async throws {
        let manager = makeManager()
        _ = try await createDefault(manager)
        let folder = SupervisorFolder(url: folderRoot.appendingPathComponent("app"))
        var edited = try folder.readConfig()
        edited.pollMinutes = 9
        try folder.write(config: edited, rules: "手改的規則")

        let reread = try await manager.makeDraft(forRepository: repositoryRoot)
        XCTAssertEqual(reread.config.pollMinutes, 9)
        XCTAssertEqual(reread.rules, "手改的規則")
    }

    // MARK: - 建立

    func testCreateWritesFolderAndOpensWorkspaceInProjectGroup() async throws {
        let manager = makeManager()
        let workspaceID = try await createDefault(manager)

        let folderURL = folderRoot.appendingPathComponent("app")
        let folder = SupervisorFolder(url: folderURL)
        XCTAssertTrue(folder.isPresent)
        XCTAssertEqual(try folder.readConfig().gitLabProject, "group/app")
        XCTAssertEqual(try folder.readRules(), SupervisorDefaults.rules)

        let workspace = try XCTUnwrap(workspaces.workspace(workspaceID))
        XCTAssertEqual(workspace.name, "主管 · app")
        XCTAssertEqual(workspace.projectID, projectID)
        XCTAssertEqual(workspace.workingDirectory, folderURL.path)
        XCTAssertEqual(workspaces.selectedWorkspace?.id, workspaceID)
        let session = try XCTUnwrap(engine.createdSessions.last)
        XCTAssertEqual(session.configuration.command, SupervisorManager.launchCommand)
        XCTAssertEqual(
            SupervisorManager.launchCommand, #""${SHELL:-/bin/zsh}" -lic 'claude; exec "${SHELL:-/bin/zsh}" -l'"#)

        XCTAssertEqual(
            manager.binding(forRepository: repositoryRoot),
            SupervisorBinding(directory: folderURL.path, workspaceID: workspaceID))
    }

    /// RULES.md 用「主管 · <repo 目錄名>」收養孤兒任務，資料夾撞名加 -2 時名稱不能跟著變。
    func testWorkspaceNameUsesRepositoryNameWhenFolderIsSuffixed() async throws {
        let taken = folderRoot.appendingPathComponent("app")
        try FileManager.default.createDirectory(at: taken, withIntermediateDirectories: true)
        let manager = makeManager()
        let workspaceID = try await createDefault(manager)

        XCTAssertEqual(manager.binding(forRepository: repositoryRoot)?.directory, folderRoot.appendingPathComponent("app-2").path)
        XCTAssertEqual(workspaces.workspace(workspaceID)?.name, "主管 · app")
    }

    func testCreateAgainReusesFolderKeptForTheSameRepository() async throws {
        let manager = makeManager()
        _ = try await createDefault(manager)
        let kept = manager.remove(forRepository: repositoryRoot)
        try "{\"schemaVersion\":1,\"note\":\"保留\"}".write(
            toFile: kept + "/state.json", atomically: true, encoding: .utf8)

        _ = try await createDefault(manager)
        XCTAssertEqual(manager.binding(forRepository: repositoryRoot)?.directory, kept)
        XCTAssertTrue(try String(contentsOfFile: kept + "/state.json", encoding: .utf8).contains("保留"))
    }

    func testCreateRejectsInvalidConfig() async throws {
        let manager = makeManager()
        var draft = try await manager.makeDraft(forRepository: repositoryRoot)
        draft.config.allowedAuthors = []

        await assertSupervisorError(.invalidConfig(.noAuthors)) {
            _ = try manager.create(draft, forRepository: repositoryRoot)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folderRoot.appendingPathComponent("app").path))
        XCTAssertNil(manager.binding(forRepository: repositoryRoot))
        XCTAssertTrue(workspaces.workspaces.isEmpty)
    }

    func testCreateRejectsSecondSupervisorForSameRepository() async throws {
        let manager = makeManager()
        let draft = try await manager.makeDraft(forRepository: repositoryRoot)
        _ = try manager.create(draft, forRepository: repositoryRoot)
        await assertSupervisorError(.alreadyConfigured) {
            _ = try manager.create(draft, forRepository: repositoryRoot)
        }
    }

    // MARK: - 編輯

    func testSaveReportsRestartOnlyWhenSupervisorAllowChanged() async throws {
        let manager = makeManager()
        _ = try await createDefault(manager)
        var draft = try await manager.makeDraft(forRepository: repositoryRoot)

        draft.config.pollMinutes = 15
        XCTAssertEqual(try manager.save(draft, forRepository: repositoryRoot), .saved)
        let folder = SupervisorFolder(url: folderRoot.appendingPathComponent("app"))
        XCTAssertEqual(try folder.readConfig().pollMinutes, 15)

        draft.config.supervisorAllow.append("Bash(ls:*)")
        XCTAssertEqual(try manager.save(draft, forRepository: repositoryRoot), .needsRestart)
        XCTAssertEqual(try folder.readConfig().supervisorAllow.last, "Bash(ls:*)")

        draft.rules = "新規則"
        XCTAssertEqual(try manager.save(draft, forRepository: repositoryRoot), .saved)
        XCTAssertEqual(try folder.readRules(), "新規則")
    }

    func testSaveWithoutSupervisorThrows() async throws {
        let manager = makeManager()
        let draft = try await manager.makeDraft(forRepository: repositoryRoot)
        await assertSupervisorError(.notConfigured) {
            _ = try manager.save(draft, forRepository: repositoryRoot)
        }
    }

    // MARK: - 任務規則

    func testPolicyUsesConfiguredLimitAndWorkerSettings() async throws {
        let manager = makeManager()
        var draft = try await manager.makeDraft(forRepository: repositoryRoot)
        draft.config.maxConcurrent = 3
        let workspaceID = try manager.create(draft, forRepository: repositoryRoot)
        let settingsPath = folderRoot.appendingPathComponent("app/worker-settings.json").path

        let expected = SupervisedTaskPolicy(maxWorking: 3, workerSettingsPath: settingsPath)
        XCTAssertEqual(manager.policy(forWorkspace: workspaceID), expected)
        XCTAssertEqual(tasks.supervisorPolicy(workspaceID), expected, "建構時就接上 TaskManager")
        XCTAssertNil(manager.policy(forWorkspace: WorkspaceID()))

        draft.config.maxConcurrent = 4
        _ = try manager.save(draft, forRepository: repositoryRoot)
        XCTAssertEqual(manager.policy(forWorkspace: workspaceID)?.maxWorking, 4)
    }

    func testSupervisorForWorkspaceReturnsRootBindingAndConfig() async throws {
        let manager = makeManager()
        let workspaceID = try await createDefault(manager)

        let supervisor = try XCTUnwrap(manager.supervisor(forWorkspace: workspaceID))
        XCTAssertEqual(supervisor.root, repositoryRoot)
        XCTAssertEqual(supervisor.binding.workspaceID, workspaceID)
        XCTAssertEqual(supervisor.config?.gitLabProject, "group/app")
    }

    /// 重開 App 後資料夾不見了：主管仍要查得到（主管列才能顯示「重新產生」），設定為 nil，
    /// policy 不能退回「不是主管」（否則任務改算 CLI 上限），而是標成設定讀不到。
    func testSupervisorStaysKnownWhenFolderMissingAfterRelaunch() async throws {
        let manager = makeManager()
        let workspaceID = try await createDefault(manager)
        let reopened = SupervisorManager(
            workspaces: workspaces, tasks: tasks, gitLab: FakeSupervisorGitLabLookup(), folderRoot: folderRoot)
        try FileManager.default.removeItem(at: folderRoot.appendingPathComponent("app"))

        let supervisor = try XCTUnwrap(reopened.supervisor(forWorkspace: workspaceID))
        XCTAssertEqual(supervisor.root, repositoryRoot)
        XCTAssertNil(supervisor.config)
        let settingsPath = folderRoot.appendingPathComponent("app/worker-settings.json").path
        XCTAssertEqual(
            reopened.policy(forWorkspace: workspaceID), SupervisedTaskPolicy(maxWorking: nil, workerSettingsPath: settingsPath))
    }

    func testUnreadableConfigFileKeepsSupervisorWithoutConfig() async throws {
        let manager = makeManager()
        let workspaceID = try await createDefault(manager)
        let reopened = SupervisorManager(
            workspaces: workspaces, tasks: tasks, gitLab: FakeSupervisorGitLabLookup(), folderRoot: folderRoot)
        try Data("{壞掉".utf8).write(to: folderRoot.appendingPathComponent("app/supervisor.json"))

        XCTAssertNotNil(reopened.supervisor(forWorkspace: workspaceID))
        XCTAssertNil(reopened.supervisor(forWorkspace: workspaceID)?.config)
        XCTAssertNil(reopened.policy(forWorkspace: workspaceID)?.maxWorking)
    }

    /// 使用者在資料夾手改 maxConcurrent 為 100：讀回時夾成 5。
    func testHandEditedLimitIsClampedAfterRelaunch() async throws {
        let manager = makeManager()
        let workspaceID = try await createDefault(manager)
        let file = folderRoot.appendingPathComponent("app/supervisor.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        object["maxConcurrent"] = 100
        try JSONSerialization.data(withJSONObject: object).write(to: file)

        let reopened = SupervisorManager(
            workspaces: workspaces, tasks: tasks, gitLab: FakeSupervisorGitLabLookup(), folderRoot: folderRoot)
        XCTAssertEqual(reopened.policy(forWorkspace: workspaceID)?.maxWorking, 5)
    }

    func testPolicyIsLoadedFromFolderAfterRelaunch() async throws {
        let manager = makeManager()
        var draft = try await manager.makeDraft(forRepository: repositoryRoot)
        draft.config.maxConcurrent = 5
        let workspaceID = try manager.create(draft, forRepository: repositoryRoot)

        // 模擬重開 App：同一份文件、全新的 SupervisorManager。
        let reopened = SupervisorManager(
            workspaces: workspaces, tasks: tasks, gitLab: FakeSupervisorGitLabLookup(), folderRoot: folderRoot)
        XCTAssertEqual(reopened.policy(forWorkspace: workspaceID)?.maxWorking, 5)
    }

    // MARK: - 暫停、重新啟動

    func testSetPausedUpdatesBinding() async throws {
        let manager = makeManager()
        _ = try await createDefault(manager)
        manager.setPaused(true, forRepository: repositoryRoot)
        XCTAssertEqual(manager.binding(forRepository: repositoryRoot)?.isPaused, true)
        manager.setPaused(false, forRepository: repositoryRoot)
        XCTAssertEqual(manager.binding(forRepository: repositoryRoot)?.isPaused, false)
    }

    /// 任務的 origin 記著主管 Workspace ID，所以重新啟動要在原 Workspace 的原窗格裡換掉 claude。
    func testRestartRelaunchesClaudeInSameWorkspace() async throws {
        let manager = makeManager()
        let workspaceID = try await createDefault(manager)
        let first = try XCTUnwrap(engine.createdSessions.last)

        try manager.restart(forRepository: repositoryRoot)

        XCTAssertTrue(first.isClosed)
        XCTAssertEqual(engine.createdSessions.count, 2)
        XCTAssertEqual(engine.createdSessions.last?.configuration.command, SupervisorManager.launchCommand)
        XCTAssertEqual(manager.binding(forRepository: repositoryRoot)?.workspaceID, workspaceID)
        XCTAssertEqual(workspaces.workspace(workspaceID)?.tabs.count, 1)
    }

    // MARK: - 移除與重新產生

    func testRemoveKeepsFolderAndClearsBinding() async throws {
        let manager = makeManager()
        let workspaceID = try await createDefault(manager)

        let kept = manager.remove(forRepository: repositoryRoot)

        XCTAssertEqual(kept, folderRoot.appendingPathComponent("app").path)
        XCTAssertTrue(SupervisorFolder(url: URL(fileURLWithPath: kept)).isPresent)
        XCTAssertNil(manager.binding(forRepository: repositoryRoot))
        XCTAssertNil(workspaces.workspace(workspaceID))
        XCTAssertNil(manager.policy(forWorkspace: workspaceID))
    }

    func testDeletingSupervisorWorkspaceRemovesBinding() async throws {
        let manager = makeManager()
        let workspaceID = try await createDefault(manager)

        workspaces.deleteWorkspace(workspaceID)

        XCTAssertNil(manager.binding(forRepository: repositoryRoot))
        XCTAssertNil(manager.policy(forWorkspace: workspaceID))
        XCTAssertTrue(SupervisorFolder(url: folderRoot.appendingPathComponent("app")).isPresent)
    }

    func testRegenerateRecreatesMissingFolder() async throws {
        let manager = makeManager()
        var draft = try await manager.makeDraft(forRepository: repositoryRoot)
        draft.config.pollMinutes = 7
        draft.rules = "保留的規則"
        _ = try manager.create(draft, forRepository: repositoryRoot)
        let folder = SupervisorFolder(url: folderRoot.appendingPathComponent("app"))
        try FileManager.default.removeItem(at: folder.url)

        let result = try await manager.regenerate(forRepository: repositoryRoot)

        XCTAssertEqual(result, .restoredFromCache)
        XCTAssertTrue(folder.isPresent)
        XCTAssertEqual(try folder.readConfig().pollMinutes, 7)
        XCTAssertEqual(try folder.readRules(), "保留的規則")
    }

    /// App 重開後記憶體沒有設定，資料夾又不見時，「重新產生」用預設值重建，不能走進死路。
    func testRegenerateAfterRelaunchRebuildsFromDefaults() async throws {
        let manager = makeManager()
        var draft = try await manager.makeDraft(forRepository: repositoryRoot)
        draft.config.pollMinutes = 7
        let workspaceID = try manager.create(draft, forRepository: repositoryRoot)
        let reopened = SupervisorManager(
            workspaces: workspaces, tasks: tasks, gitLab: FakeSupervisorGitLabLookup(), folderRoot: folderRoot)
        let folder = SupervisorFolder(url: folderRoot.appendingPathComponent("app"))
        try FileManager.default.removeItem(at: folder.url)

        let result = try await reopened.regenerate(forRepository: repositoryRoot)

        XCTAssertEqual(result, .rebuiltFromDefaults)
        XCTAssertTrue(folder.isPresent)
        let config = try folder.readConfig()
        XCTAssertEqual(config.gitLabProject, "group/app")
        XCTAssertEqual(config.repositoryRoot, repositoryRoot)
        XCTAssertEqual(config.pollMinutes, SupervisorConfig(
            gitLabProject: "", allowedAuthors: [], supervisorAllow: [], workerAllow: []).pollMinutes)
        XCTAssertEqual(try folder.readRules(), SupervisorDefaults.rules)
        XCTAssertNotNil(reopened.policy(forWorkspace: workspaceID))
    }

    func testRegenerateRebuildFailsLikeMakeDraftWhenGitLabLookupFails() async throws {
        let manager = makeManager()
        _ = try await createDefault(manager)
        let reopened = SupervisorManager(
            workspaces: workspaces, tasks: tasks, gitLab: FakeSupervisorGitLabLookup(projectPath: nil),
            folderRoot: folderRoot)
        try FileManager.default.removeItem(at: folderRoot.appendingPathComponent("app"))

        await assertSupervisorError(.notGitLabProject) {
            _ = try await reopened.regenerate(forRepository: repositoryRoot)
        }
    }

    func testRestartWithMissingFolderThrows() async throws {
        let manager = makeManager()
        _ = try await createDefault(manager)
        try FileManager.default.removeItem(at: folderRoot.appendingPathComponent("app"))
        await assertSupervisorError(.folderMissing) {
            try manager.restart(forRepository: repositoryRoot)
        }
    }
}
