import XCTest
@testable import Splex

final class WorkspaceRepositoryTests: XCTestCase {
    private var directory: URL!
    private var repository: WorkspaceRepository!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkspaceRepositoryTests-\(UUID().uuidString)", isDirectory: true)
        // 刻意不先建立目錄，驗證存檔時會自動建立。
        repository = WorkspaceRepository(fileURL: directory.appendingPathComponent("workspaces.json"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testLoadWithoutFileReturnsEmpty() {
        XCTAssertEqual(repository.load(), .empty)
    }

    func testSaveCreatesDirectoryAndRoundTrips() throws {
        let document = Self.sampleDocument()
        try repository.save(document)
        XCTAssertEqual(repository.load(), .loaded(document))
    }

    func testLegacyClaudeConversationRoundTripsWithoutDirectoryKey() throws {
        var original = Self.sampleDocument()
        let sessionID = try XCTUnwrap(original.workspaces[0].sessions.keys.first)
        let conversation = AgentConversation(agent: .claude, id: "legacy")
        original.workspaces[0].sessions[sessionID]?.agentConversation = conversation
        try repository.save(original)
        let legacy = try Data(contentsOf: repository.fileURL)

        guard case .loaded(let loaded) = repository.load() else {
            return XCTFail("沒有 directory 的舊存檔應正常載入")
        }
        XCTAssertEqual(loaded.schemaVersion, 1)
        XCTAssertEqual(loaded.workspaces[0].sessions[sessionID]?.agentConversation, conversation)
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("\"directory\""))
        try repository.save(loaded)
        XCTAssertEqual(try Data(contentsOf: repository.fileURL), legacy)
    }

    func testDictionaryKeyedByIDIsWrittenAsJSONObject() throws {
        try repository.save(Self.sampleDocument())
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: repository.fileURL)) as? [String: Any]
        let workspace = (json?["workspaces"] as? [[String: Any]])?.first
        XCTAssertNotNil(workspace?["sessions"] as? [String: Any], "以 ID 為 key 的 Dictionary 應序列化為 JSON 物件")
    }

    func testCorruptedFileIsBackedUpAndRecovered() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: repository.fileURL)

        guard case .recovered(_, let backupURL?) = repository.load() else {
            return XCTFail("損毀的檔案應該回傳 recovered 並備份")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: repository.fileURL.path), "原檔應已移走")
        XCTAssertEqual(try String(contentsOf: backupURL, encoding: .utf8), "{ not json")
    }

    func testNewerSchemaVersionIsNotOverwritten() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"schemaVersion": 999}"#.utf8).write(to: repository.fileURL)

        guard case .recovered(let reason, let backupURL?) = repository.load() else {
            return XCTFail("較新版本的設定檔應該被備份保留")
        }
        XCTAssertTrue(reason.contains("999"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))
    }

    func testFailedBackupBlocksWritesFromRepositoryCopy() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let backup = directory.appendingPathComponent("workspaces.unreadable-2027-01-15T08-00-00Z.json")
        let original = Data(#"{"schemaVersion": 999, "workspaces": []}"#.utf8)
        let previousBackup = Data("既有備份".utf8)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try original.write(to: repository.fileURL)
        try previousBackup.write(to: backup)
        let writer = try XCTUnwrap(repository)

        guard case .recovered(_, nil) = repository.load(now: now) else {
            return XCTFail("同名備份已存在，應回報備份失敗")
        }

        let data = try WorkspaceRepository.encode(WorkspaceDocument())
        XCTAssertThrowsError(try writer.write(data)) { error in
            XCTAssertEqual(error as? WorkspaceRepository.WriteError, .recoveryBackupFailed)
        }
        XCTAssertEqual(try Data(contentsOf: repository.fileURL), original)
        XCTAssertEqual(try Data(contentsOf: backup), previousBackup)
    }

    func testSuccessfulBackupAllowsSavingReplacement() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let original = Data("{ not json".utf8)
        try original.write(to: repository.fileURL)

        guard case .recovered(_, let backupURL?) = repository.load() else {
            return XCTFail("原檔應成功備份")
        }
        let document = Self.sampleDocument()
        try repository.save(document)

        XCTAssertEqual(repository.load(), .loaded(document))
        XCTAssertEqual(try Data(contentsOf: backupURL), original)
    }

    func testProjectWithoutCheckSettingsLoads() throws {
        try repository.save(Self.sampleDocument())
        let document = try loadedDocument(editingProject: { $0.removeValue(forKey: "checkSettings") })
        XCTAssertNil(document.projects.first?.checkSettings)
        XCTAssertEqual(document.projects.first?.environment, ["A": "1"])
    }

    func testCorruptCheckSettingsKeepsDocument() throws {
        try repository.save(Self.sampleDocument())
        let document = try loadedDocument(editingProject: { $0["checkSettings"] = 42 })
        XCTAssertNil(document.projects.first?.checkSettings)
        XCTAssertEqual(document.projects.first?.environment, ["A": "1"])
    }

    func testProjectCheckSettingsRoundTrip() throws {
        var document = Self.sampleDocument()
        document.projects[0].checkSettings = ProjectCheckSettings(
            checks: [
                ProjectCheck(id: CheckID(), name: "建置", command: "make"),
                ProjectCheck(id: CheckID(), name: "測試", command: "make test"),
                ProjectCheck(id: CheckID(), name: "Lint", command: "make lint"),
            ],
            runsAutomatically: false, timeoutMinutes: 30)
        try repository.save(document)
        XCTAssertEqual(repository.load(), .loaded(document))
    }

    /// 把存好的檔案裡第一個 project 的 JSON 改過再載入。
    private func loadedDocument(editingProject edit: (inout [String: Any]) -> Void) throws -> WorkspaceDocument {
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: repository.fileURL)) as? [String: Any])
        var projects = try XCTUnwrap(root["projects"] as? [[String: Any]])
        edit(&projects[0])
        root["projects"] = projects
        try JSONSerialization.data(withJSONObject: root).write(to: repository.fileURL)
        guard case .loaded(let document) = repository.load() else {
            XCTFail("文件應照常載入，不是 recovered")
            return WorkspaceDocument()
        }
        return document
    }

    static func sampleDocument() -> WorkspaceDocument {
        let workspaceID = WorkspaceID()
        let pane = PaneID()
        let sessionID = SessionID()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let session = SessionMetadata(
            id: sessionID, workspaceID: workspaceID,
            configuration: TerminalSessionConfiguration(workingDirectory: "/tmp"),
            lastWorkingDirectory: "/tmp/sub", lastTitle: "zsh", state: .terminated,
            createdAt: date, lastActivityAt: date)
        let tab = TerminalTabModel(
            id: TabID(), layout: SplitTree(pane: pane), activePaneID: pane, paneSessions: [pane: sessionID])
        let project = ProjectModel(id: ProjectID(), name: "tmp", rootDirectory: "/tmp", environment: ["A": "1"])
        let workspace = WorkspaceModel(
            id: workspaceID, name: "Daily", projectID: project.id, workingDirectory: "/tmp",
            tabs: [tab], selectedTabID: tab.id, sessions: [sessionID: session], createdAt: date, updatedAt: date)
        return WorkspaceDocument(projects: [project], workspaces: [workspace], selectedWorkspaceID: workspaceID)
    }
}
