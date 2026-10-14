import XCTest
@testable import DevMux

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
