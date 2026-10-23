import XCTest
@testable import Splex

final class TaskRepositoryTests: XCTestCase {
    private var directory: URL!
    private var repository: TaskRepository!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TaskRepositoryTests-\(UUID().uuidString)", isDirectory: true)
        // 刻意不先建立目錄，驗證存檔時會自動建立。
        repository = TaskRepository(fileURL: directory.appendingPathComponent("tasks.json"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testLoadWithoutFileReturnsEmpty() {
        XCTAssertEqual(repository.load(), .empty)
    }

    func testSaveRoundTripsEveryState() throws {
        let document = TaskDocument(tasks: [
            Self.sampleTask(state: .working),
            Self.sampleTask(state: .reviewing),
            Self.sampleTask(state: .missing),
            Self.sampleTask(state: .cleanupFailed(step: .removeWorktree, message: "x")),
        ])
        try repository.save(document)
        XCTAssertEqual(repository.load(), .loaded(document))
    }

    func testDefaultFileSitsNextToWorkspaces() throws {
        XCTAssertEqual(try TaskRepository.defaultFileURL().deletingLastPathComponent(),
                       try WorkspaceRepository.defaultFileURL().deletingLastPathComponent())
        XCTAssertEqual(try TaskRepository.defaultFileURL().lastPathComponent, "tasks.json")
    }

    func testCorruptedFileIsBackedUpAndRecovered() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: repository.fileURL)

        guard case .recovered(_, let backupURL?) = repository.load() else {
            return XCTFail("損毀的檔案應該回傳 recovered 並備份")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: repository.fileURL.path), "原檔應已移走")
        XCTAssertTrue(backupURL.lastPathComponent.hasPrefix("tasks.unreadable-"))
        XCTAssertEqual(try String(contentsOf: backupURL, encoding: .utf8), "{ not json")
    }

    func testNewerSchemaVersionIsNotOverwritten() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"schemaVersion": 999, "tasks": []}"#.utf8).write(to: repository.fileURL)

        guard case .recovered(let reason, let backupURL?) = repository.load() else {
            return XCTFail("較新版本的設定檔應該被備份保留")
        }
        XCTAssertTrue(reason.contains("999"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))
    }

    func testDecodesRecordWithoutOriginAsManual() throws {
        let data = try TaskRepository.encode(TaskDocument(tasks: [Self.sampleTask(state: .working)]))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("origin"), "舊紀錄不含 origin 鍵")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: repository.fileURL)

        guard case .loaded(let document) = repository.load() else {
            return XCTFail("不含 origin 的舊紀錄應該能正常載入")
        }
        XCTAssertNil(document.tasks.first?.origin)
    }

    func testOriginRoundTrips() throws {
        var task = Self.sampleTask(state: .working)
        task.origin = TaskOrigin(workspaceID: WorkspaceID(), paneID: PaneID(), workspaceName: "app")
        let document = TaskDocument(tasks: [task])

        let data = try TaskRepository.encode(document)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: repository.fileURL)

        XCTAssertEqual(repository.load(), .loaded(document))
        guard case .loaded(let loaded) = repository.load() else { return XCTFail() }
        XCTAssertEqual(loaded.tasks.first?.origin, task.origin)
    }

    static func sampleTask(state: TaskState) -> TaskModel {
        TaskModel(
            id: TaskID(), name: "修登入", prompt: "把登入改好\n第二行", repositoryRoot: "/w/splex",
            baseBranch: "main", baseCommit: String(repeating: "a", count: 40), branch: "task/20261018-1",
            worktreePath: "/w/splex.worktrees/20261018-1", workspaceID: WorkspaceID(), state: state,
            createdAt: Date(timeIntervalSince1970: 1_760_000_000))
    }
}
