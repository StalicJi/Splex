import XCTest
@testable import Splex

enum BotWorkTestSupport {
    static let brief = BotWorkBrief(title: "Modbus V2", items: ["加上延遲欄位", "單位毫秒"])

    static func work(
        _ state: BotWork.State, in groupID: BotGroupID, taskID: TaskID? = nil,
        nextStep: BotWork.Step = .develop, rounds: [BotWorkRound] = []
    ) -> BotWork {
        BotWork(id: BotWorkID(), groupID: groupID, brief: brief, createdAt: Date(),
                taskID: taskID, state: state, nextStep: nextStep, rounds: rounds)
    }

    static func round() -> BotWorkRound {
        let time = Date()
        return BotWorkRound(startedAt: time, finishedAt: time, developerReply: "完成開發", check: .unconfigured,
                            changes: [BotReviewFile(path: "sample.txt", insertions: 1, deletions: 0)],
                            reviewReply: "已核對", verdict: .pass, reason: "")
    }
}

@MainActor
final class BotWorkFixture {
    let directory: BotTemporaryDirectory
    let repository: URL
    let botStore: BotRepository
    let taskStore: TaskRepository
    let engine = FakeTerminalEngine()
    let git = TaskGitCLI()
    let workspaces: WorkspaceManager
    let projectID: ProjectID
    let selected: WorkspaceID
    private let runReal: (() -> any BotTurnRunning)?
    private let makeCheck: () -> TaskCheckRunning
    private(set) var runners: [BotFakeRunner] = []
    private(set) var tasks: TaskManager!
    private(set) var checks: TaskCheckCoordinator!
    private(set) var center: BotCenter!
    private(set) var coordinator: BotWorkCoordinator!
    private(set) var group: BotGroup!

    init(settings: ProjectCheckSettings = .init(), leadName: String = "總監", developerName: String = "主程",
         realRunner: (() -> any BotTurnRunning)? = nil, gitRunner: GitCommandRunner = .init(),
         makeCheck: @escaping () -> TaskCheckRunning = { BotTestCheckRunner() }) async throws {
        directory = try BotTemporaryDirectory()
        repository = directory.url.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        botStore = BotRepository(fileURL: directory.url.appendingPathComponent("bots.json"))
        taskStore = TaskRepository(fileURL: directory.url.appendingPathComponent("tasks.json"))
        self.runReal = realRunner
        self.makeCheck = makeCheck
        workspaces = WorkspaceManager(document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine),
                                      autosaver: nil, locateConversation: { _ in nil })
        selected = try workspaces.createWorkspace(name: "另一個工作區", workingDirectory: directory.url.path, linkToProject: false)
        projectID = workspaces.saveCheckSettings(settings, forRepository: repository.path)
        try await run("init", "-q", "-b", "main")
        try await run("config", "user.name", "Splex Test")
        try await run("config", "user.email", "splex@example.invalid")
        try await run("config", "commit.gpgsign", "false")
        try write("sample.txt", "基底\n")
        try write(".gitignore", ".check-count\n")
        try await run("add", "-A")
        try await run("commit", "-qm", "基底")
        reload(gitRunner: gitRunner)
        let lead = try makeBot(leadName, agent: .claude)
        let developer = try makeBot(developerName)
        group = try await coordinator.createGroup(name: "測試小組", leadID: lead.id, developerID: developer.id)
    }

    func reload(gitRunner: GitCommandRunner = .init(), reviewGit: (any TaskGit)? = nil) {
        let document: TaskDocument
        if case .loaded(let saved) = taskStore.load() { document = saved }
        else { document = TaskDocument() }
        let tasks = TaskManager(workspaces: workspaces, git: git, document: document, save: { [taskStore] in
            do { try taskStore.save($0) } catch { XCTFail(error.localizedDescription) }
        })
        let checks = TaskCheckCoordinator(tasks: tasks, workspaces: workspaces, git: git,
                                          logRoot: directory.url.appendingPathComponent("logs"), makeRunner: makeCheck)
        let center = BotCenter(repository: botStore, projectDirectory: { [weak workspaces] id in
            workspaces?.project(id).map { URL(fileURLWithPath: $0.rootDirectory) }
        }, makeRunner: { [unowned self] in
            if let runReal { return runReal() }
            let runner = BotFakeRunner()
            runners.append(runner)
            return runner
        })
        let coordinator = BotWorkCoordinator(center: center, tasks: tasks, checks: checks, workspaces: workspaces,
                                             git: reviewGit ?? git, gitRunner: gitRunner)
        tasks.onWillReleaseWorktree = { [weak coordinator] in await coordinator?.willReleaseWorktree($0) }
        tasks.onTaskRemoved = { [weak coordinator] in coordinator?.taskRemoved($0, reason: $1) }
        checks.onChange = { [weak coordinator] in coordinator?.checksDidChange() }
        self.tasks = tasks
        self.checks = checks
        self.center = center
        self.coordinator = coordinator
    }

    func makeBot(_ name: String, agent: TaskAgent = .codex, project: ProjectID? = nil) throws -> Bot {
        try center.create(.init(name: name, responsibility: "完成小組工作", agent: agent, projectID: project ?? projectID))
    }

    @discardableResult
    func plan(start: Bool = true, taskID: TaskID? = nil) throws -> BotWorkID {
        let work = BotWorkTestSupport.work(.planned, in: group.id, taskID: taskID)
        center.updateWorks { $0.append(work) }
        if start { try coordinator.start(work.id) }
        return work.id
    }

    func approve(in controller: MainWindowController, extraFiles: Int = 0) async throws -> BotWorkID {
        let id = try plan(start: false)
        let botWork = try XCTUnwrap(controller.botWork)
        let firstRunner = runners.count
        try botWork.start(id)
        let developer = try await runner(firstRunner)
        let worktree = try XCTUnwrap(developer.request?.directory)
        try write("sample.txt", "工作修改\n", in: worktree)
        for index in 0..<extraFiles {
            try write("extra-\(index).txt", "工作修改\n", in: worktree)
        }
        try developer.develop()
        try await runner(firstRunner + 1).review(.pass)
        try await waitForState(.awaitingDecision, id)
        workspaces.selectWorkspace(try task(id).workspaceID)
        return id
    }

    func runner(_ index: Int) async throws -> BotFakeRunner {
        try await wait { self.runners.indices.contains(index) && self.runners[index].request != nil }
        return runners[index]
    }

    func wait(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !predicate() {
            guard ContinuousClock.now < deadline else {
                XCTFail("等待流程逾時，工作狀態：\(center.works.map(\.stateText))", file: file, line: line)
                throw CocoaError(.fileReadUnknown)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func waitForState(_ state: BotWork.State, _ id: BotWorkID,
                      file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait({ self.coordinator.work(id)?.state == state }, file: file, line: line)
    }

    func task(_ id: BotWorkID) throws -> TaskModel {
        try XCTUnwrap(coordinator.work(id)?.taskID.flatMap(tasks.task))
    }

    func write(_ path: String, _ value: String, in directory: URL? = nil) throws {
        try Data(value.utf8).write(to: (directory ?? repository).appendingPathComponent(path))
    }

    @discardableResult
    func run(_ args: String..., in directory: URL? = nil) async throws -> String {
        try await GitCommandRunner().run(args, in: (directory ?? repository).path, isReadOnly: false).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

final class BotTestCheckRunner: TaskCheckRunning {
    private let runner = TaskCheckRunner()
    private let timeout: TimeInterval?

    init(timeout: TimeInterval? = nil) { self.timeout = timeout }

    func run(_ plan: TaskCheckPlan, startFingerprint: String?,
             onProgress: @escaping @MainActor @Sendable (TaskCheckRun) -> Void) async -> TaskCheckRun {
        var plan = plan
        plan.shell = ShellInvocation(executable: "/bin/sh", argumentsBeforeCommand: ["-c"])
        plan.terminateGrace = 0.1
        if let timeout { plan = TaskCheckPlan(worktree: plan.worktree, steps: plan.steps, timeout: timeout,
                                               environment: plan.environment, logDirectory: plan.logDirectory,
                                               shell: plan.shell, terminateGrace: plan.terminateGrace) }
        return await runner.run(plan, startFingerprint: startFingerprint, onProgress: onProgress)
    }

    func cancel(force: Bool) { runner.cancel(force: force) }
}

extension BotFakeRunner {
    func finish<T: Encodable>(reply: T) throws { finish(.completed(try JSONEncoder().encode(reply))) }

    func develop() throws { try finish(reply: BotDevelopmentReply(reply: "開發完成")) }

    func review(_ verdict: BotReviewReply.Verdict, reason: String = "") throws {
        try finish(reply: BotReviewReply(reply: "審查完成", verdict: verdict, reason: reason))
    }
}
