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

    func testRecordWithoutAgentTypeReadsAsClaude() throws {
        let data = try TaskRepository.encode(TaskDocument(tasks: [Self.sampleTask(state: .working)]))
        let withoutKey = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: #""agentType" : "claude","#, with: "")
        XCTAssertFalse(withoutKey.contains("agentType"), "舊紀錄不含 agentType 鍵")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(withoutKey.utf8).write(to: repository.fileURL)

        guard case .loaded(let document) = repository.load() else {
            return XCTFail("不含 agentType 的舊紀錄應該能正常載入")
        }
        XCTAssertEqual(document.tasks.first?.agentType, .claude)
    }

    func testCodexAgentTypeRoundTrips() throws {
        var task = Self.sampleTask(state: .working)
        task.agentType = .codex

        let data = try TaskRepository.encode(TaskDocument(tasks: [task]))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(#""agentType" : "codex""#))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: repository.fileURL)

        guard case .loaded(let loaded) = repository.load() else { return XCTFail() }
        XCTAssertEqual(loaded.tasks.first?.agentType, .codex)
    }

    /// 不認得的 agentType 只能讓那一筆退回 claude；不能讓整份 tasks.json 被當成損毀移走。
    func testUnknownAgentTypeKeepsEveryTask() throws {
        var first = Self.sampleTask(state: .working)
        first.agentType = .codex
        let second = Self.sampleTask(state: .reviewing)
        let data = try TaskRepository.encode(TaskDocument(tasks: [first, second]))
        var text = String(decoding: data, as: UTF8.self)
        let claudeRange = try XCTUnwrap(text.range(of: #""agentType" : "claude""#))
        text.replaceSubrange(claudeRange, with: #""agentType" : "copilot""#)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: repository.fileURL)

        guard case .loaded(let document) = repository.load() else {
            return XCTFail("不認得的 agentType 不應使整份紀錄被視為損毀")
        }
        XCTAssertEqual(document.tasks.map(\.agentType), [.codex, .claude])
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertFalse(leftovers.contains { $0.contains("unreadable") }, "\(leftovers)")
    }

    /// agentType 不是字串（例如數字）時，只讓那一筆退回 claude，不能讓整份 tasks.json 被移走。
    func testNonStringAgentTypeKeepsEveryTask() throws {
        var first = Self.sampleTask(state: .working)
        first.agentType = .codex
        let second = Self.sampleTask(state: .reviewing)
        let data = try TaskRepository.encode(TaskDocument(tasks: [first, second]))
        var text = String(decoding: data, as: UTF8.self)
        let claudeRange = try XCTUnwrap(text.range(of: #""agentType" : "claude""#))
        text.replaceSubrange(claudeRange, with: #""agentType" : 3"#)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: repository.fileURL)

        guard case .loaded(let document) = repository.load() else {
            return XCTFail("非字串的 agentType 不應使整份紀錄被視為損毀")
        }
        XCTAssertEqual(document.tasks.map(\.agentType), [.codex, .claude])
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertFalse(leftovers.contains { $0.contains("unreadable") }, "\(leftovers)")
    }

    static func sampleTask(state: TaskState) -> TaskModel {
        TaskModel(
            id: TaskID(), name: "修登入", prompt: "把登入改好\n第二行", repositoryRoot: "/w/splex",
            baseBranch: "main", baseCommit: String(repeating: "a", count: 40), branch: "task/20261018-1",
            worktreePath: "/w/splex.worktrees/20261018-1", workspaceID: WorkspaceID(), state: state,
            createdAt: Date(timeIntervalSince1970: 1_760_000_000))
    }
}
