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

    func testIssueURLRoundTripsAndMalformedValuesKeepTheDocument() throws {
        let url = "https://github.com/octo/demo/issues/12"
        var issue = Self.sampleTask(state: .working)
        issue.issueURL = url
        let manual = Self.sampleTask(state: .reviewing)
        var cli = Self.sampleTask(state: .working)
        cli.origin = TaskOrigin(workspaceID: WorkspaceID(), paneID: PaneID(), workspaceName: "CLI")
        var group = Self.sampleTask(state: .working)
        group.botName = "demo 小組"
        let document = TaskDocument(tasks: [issue, manual, cli, group])
        try repository.save(document)
        XCTAssertEqual(repository.load(), .loaded(document))
        let encoded = try Data(contentsOf: repository.fileURL)
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(json["schemaVersion"] as? Int, 1)
        var records = try XCTUnwrap(json["tasks"] as? [[String: Any]])
        XCTAssertEqual(records[0]["issueURL"] as? String, url)
        XCTAssertTrue(records.dropFirst().allSatisfy { $0["issueURL"] == nil })

        issue.issueURL = nil
        for bad: Any in [12, ["unexpected": url], NSNull(), "", "/issues/12", "javascript:alert(1)", "https://"] {
            records[0]["issueURL"] = bad
            json["tasks"] = records
            try JSONSerialization.data(withJSONObject: json).write(to: repository.fileURL)
            XCTAssertEqual(repository.load(), .loaded(TaskDocument(tasks: [issue, manual, cli, group])))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["tasks.json"])
    }

    @MainActor
    func testResavingWith467a13dLosesOnlyIssueURLAndRestoresTheOriginalMergeMessage() async throws {
        var issue = Self.sampleTask(state: .reviewing)
        issue.name = "#12 Closes #8"
        issue.issueURL = "https://github.com/octo/demo/issues/12"
        issue.agentType = .codex
        issue.acceptanceCriteria = ["重新登入"]
        issue.confirmedCriteria = [0]
        issue.settledCommits = ["fixture"]
        issue.lastCheck = TaskCheckRun(startFingerprint: "前", endFingerprint: "後",
            startedAt: issue.createdAt, finishedAt: issue.createdAt, steps: [], outcome: .passed)
        let manual = Self.sampleTask(state: .working)
        var cli = Self.sampleTask(state: .working)
        cli.origin = TaskOrigin(workspaceID: WorkspaceID(), paneID: PaneID(), workspaceName: "CLI")
        var group = Self.sampleTask(state: .cleanupFailed(step: .deleteBranch, message: "測試資料"))
        group.botName = "測試小組"
        group.mergeCommitted = true
        let document = TaskDocument(tasks: [issue, manual, cli, group])
        try repository.save(document)

        let legacy = VersionedJSONFile<TaskDocument467a13d>(fileURL: repository.fileURL)
        guard case .loaded(let oldDocument) = legacy.load() else { return XCTFail("舊版應讀到新版存檔") }
        XCTAssertEqual(oldDocument.schemaVersion, 1)
        XCTAssertEqual(oldDocument.tasks.map(\.id), document.tasks.map(\.id))
        try legacy.save(oldDocument)

        guard case .loaded(let reopened) = repository.load() else { return XCTFail("新版應讀到舊版重存的檔案") }
        issue.issueURL = nil
        XCTAssertEqual(reopened, TaskDocument(schemaVersion: 1, tasks: [issue, manual, cli, group]))
        let json = try String(contentsOf: repository.fileURL, encoding: .utf8)
        XCTAssertFalse(json.contains("\"issueURL\""))
        let workspaces = WorkspaceManager(document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: FakeTerminalEngine()), autosaver: nil, locateConversation: { _ in nil })
        let manager = TaskManager(workspaces: workspaces, git: FakeTaskGit(), document: reopened, save: { _ in })
        let message = try await manager.beginMerge(issue.id)
        XCTAssertEqual(message, "\(issue.name)\n\n\(issue.prompt)")
        try await manager.cancelMerge(issue.id)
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

    func testTaskWithoutCheckFieldsLoads() throws {
        try repository.save(TaskDocument(tasks: [Self.sampleTask(state: .working)]))
        let task = try loadedTasks(editing: { for key in ["acceptanceCriteria", "confirmedCriteria", "lastCheck"] { $0.removeValue(forKey: key) } })[0]
        XCTAssertEqual(task.acceptanceCriteria, [])
        XCTAssertEqual(task.confirmedCriteria, [])
        XCTAssertNil(task.lastCheck)
    }

    func testCorruptLastCheckKeepsOtherFields() throws {
        var original = Self.sampleTask(state: .working)
        original.acceptanceCriteria = ["a", "b"]
        original.confirmedCriteria = [1]
        try repository.save(TaskDocument(tasks: [original]))
        let task = try loadedTasks(editing: { $0["lastCheck"] = "壞掉" })[0]
        XCTAssertNil(task.lastCheck)
        XCTAssertEqual(task.acceptanceCriteria, ["a", "b"])
        XCTAssertEqual(task.confirmedCriteria, [1])
        XCTAssertEqual(task.name, original.name)
    }

    func testCheckFieldsRoundTrip() throws {
        let outcomes: [TaskCheckOutcome] = [
            .running, .passed, .failed(step: 1), .cancelled, .interrupted, .couldNotStart(reason: "沒有 Shell"),
        ]
        let tasks = outcomes.map { outcome -> TaskModel in
            var task = Self.sampleTask(state: .reviewing)
            task.acceptanceCriteria = ["能登入", "錯誤會提示"]
            task.confirmedCriteria = [0, 1]
            task.lastCheck = TaskCheckRun(
                startFingerprint: "abc", endFingerprint: nil,
                startedAt: Date(timeIntervalSince1970: 1_760_000_000),
                finishedAt: Date(timeIntervalSince1970: 1_760_000_060),
                steps: [
                    TaskCheckStep(checkID: CheckID(), name: "建置", command: "make", state: .passed, duration: 1.5),
                    TaskCheckStep(checkID: CheckID(), name: "測試", command: "make test",
                                  state: .failed(exitCode: 137), duration: 2, outputTail: "boom"),
                    TaskCheckStep(checkID: CheckID(), name: "慢", command: "sleep 9", state: .timedOut),
                    TaskCheckStep(checkID: CheckID(), name: "略過", command: "x", state: .skipped),
                    TaskCheckStep(checkID: CheckID(), name: "等待", command: "y", state: .pending),
                    TaskCheckStep(checkID: CheckID(), name: "跑", command: "z", state: .running),
                ],
                outcome: outcome, modifiedPaths: ["a.txt"])
            return task
        }
        let document = TaskDocument(tasks: tasks)
        try repository.save(document)
        XCTAssertEqual(repository.load(), .loaded(document))
    }

    func testConfirmedCriteriaOutOfRangeAreDropped() throws {
        var task = Self.sampleTask(state: .working)
        task.acceptanceCriteria = ["一", "二"]
        task.confirmedCriteria = [0, 5]
        try repository.save(TaskDocument(tasks: [task]))
        XCTAssertEqual(try loadedTasks(editing: { _ in })[0].confirmedCriteria, [0])
    }

    /// 把存好的檔案裡第一筆任務的 JSON 改過再載入。
    private func loadedTasks(editing edit: (inout [String: Any]) -> Void) throws -> [TaskModel] {
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: repository.fileURL)) as? [String: Any])
        var tasks = try XCTUnwrap(root["tasks"] as? [[String: Any]])
        edit(&tasks[0])
        root["tasks"] = tasks
        try JSONSerialization.data(withJSONObject: root).write(to: repository.fileURL)
        guard case .loaded(let document) = repository.load() else {
            XCTFail("文件應照常載入，不是 recovered")
            return []
        }
        return document.tasks
    }

    static func sampleTask(state: TaskState) -> TaskModel {
        TaskModel(
            id: TaskID(), name: "修登入", prompt: "把登入改好\n第二行", repositoryRoot: "/w/splex",
            baseBranch: "main", baseCommit: String(repeating: "a", count: 40), branch: "task/20261018-1",
            worktreePath: "/w/splex.worktrees/20261018-1", workspaceID: WorkspaceID(), state: state,
            createdAt: Date(timeIntervalSince1970: 1_760_000_000))
    }
}

/// 凍結 467a13d 的欄位、預設值與編碼規則，用來驗證降版重存。
private struct TaskModel467a13d: Codable, Equatable, Sendable {
    let id: TaskID
    var name: String
    var prompt: String
    let repositoryRoot: String
    var baseBranch: String
    let baseCommit: String
    let branch: String
    let worktreePath: String
    let workspaceID: WorkspaceID
    var state: TaskState
    let createdAt: Date
    var origin: TaskOrigin? = nil
    var botName: String? = nil
    var agentType: TaskAgent = .claude
    var acceptanceCriteria: [String] = []
    var confirmedCriteria: Set<Int> = []
    var lastCheck: TaskCheckRun? = nil
    var mergeCommitted = false
    var settledCommits: [String] = []
}

extension TaskModel467a13d {
    private enum CodingKeys: String, CodingKey {
        case id, name, prompt, repositoryRoot, baseBranch, baseCommit, branch, worktreePath
        case workspaceID, state, createdAt, origin, agentType, botName
        case acceptanceCriteria, confirmedCriteria, lastCheck, mergeCommitted, settledCommits
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(TaskID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        prompt = try container.decode(String.self, forKey: .prompt)
        repositoryRoot = try container.decode(String.self, forKey: .repositoryRoot)
        baseBranch = try container.decode(String.self, forKey: .baseBranch)
        baseCommit = try container.decode(String.self, forKey: .baseCommit)
        branch = try container.decode(String.self, forKey: .branch)
        worktreePath = try container.decode(String.self, forKey: .worktreePath)
        workspaceID = try container.decode(WorkspaceID.self, forKey: .workspaceID)
        state = try container.decode(TaskState.self, forKey: .state)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        origin = try container.decodeIfPresent(TaskOrigin.self, forKey: .origin)
        botName = try? container.decodeIfPresent(String.self, forKey: .botName)
        let agentName = (try? container.decodeIfPresent(String.self, forKey: .agentType)) ?? nil
        agentType = agentName.flatMap(TaskAgent.init(rawValue:)) ?? .claude
        acceptanceCriteria = (try? container.decodeIfPresent([String].self, forKey: .acceptanceCriteria)) ?? []
        let confirmed = (try? container.decodeIfPresent(Set<Int>.self, forKey: .confirmedCriteria)) ?? []
        confirmedCriteria = confirmed.filter { acceptanceCriteria.indices.contains($0) }
        lastCheck = (try? container.decodeIfPresent(TaskCheckRun.self, forKey: .lastCheck)) ?? nil
        mergeCommitted = (try? container.decodeIfPresent(Bool.self, forKey: .mergeCommitted)) ?? false
        settledCommits = (try? container.decodeIfPresent([String].self, forKey: .settledCommits)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(prompt, forKey: .prompt)
        try container.encode(repositoryRoot, forKey: .repositoryRoot)
        try container.encode(baseBranch, forKey: .baseBranch)
        try container.encode(baseCommit, forKey: .baseCommit)
        try container.encode(branch, forKey: .branch)
        try container.encode(worktreePath, forKey: .worktreePath)
        try container.encode(workspaceID, forKey: .workspaceID)
        try container.encode(state, forKey: .state)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(origin, forKey: .origin)
        try container.encodeIfPresent(botName, forKey: .botName)
        try container.encode(agentType.rawValue, forKey: .agentType)
        try container.encode(acceptanceCriteria, forKey: .acceptanceCriteria)
        try container.encode(confirmedCriteria.sorted(), forKey: .confirmedCriteria)
        try container.encodeIfPresent(lastCheck, forKey: .lastCheck)
        if mergeCommitted { try container.encode(true, forKey: .mergeCommitted) }
        if !settledCommits.isEmpty { try container.encode(settledCommits, forKey: .settledCommits) }
    }
}

private struct TaskDocument467a13d: VersionedDocument {
    static let currentSchemaVersion = 1

    var schemaVersion = TaskDocument467a13d.currentSchemaVersion
    var tasks: [TaskModel467a13d] = []
}
