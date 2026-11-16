import AppKit
import XCTest
@testable import Splex

/// 主管列的狀態文字、按鈕動作，以及「開啟 MR」的網址組法。
@MainActor
final class SupervisorBarTests: XCTestCase {
    private func status(
        isPaused: Bool = false, nextRunAt: Date? = nil, lastSkip: KnockSkipReason? = nil,
        folderMissing: Bool = false, configUnreadable: Bool = false, isRunning: Bool = true
    ) -> SupervisorBarStatus {
        SupervisorBarStatus(
            isPaused: isPaused, nextRunAt: nextRunAt, lastSkip: lastSkip, folderMissing: folderMissing,
            configUnreadable: configUnreadable, isRunning: isRunning)
    }

    private func makeBar(_ status: SupervisorBarStatus) -> SupervisorBarView {
        let bar = SupervisorBarView(frame: NSRect(x: 0, y: 0, width: 900, height: SupervisorBarView.height))
        bar.update(status: status)
        bar.layoutSubtreeIfNeeded()
        return bar
    }

    func testNextRunShowsClockTime() {
        var components = DateComponents()
        components.year = 2026; components.month = 11; components.day = 16; components.hour = 14; components.minute = 5
        let date = Calendar.current.date(from: components)!
        let bar = makeBar(status(nextRunAt: date))
        XCTAssertTrue(texts(in: bar).contains("下一輪 14:05"), "\(texts(in: bar))")
    }

    func testPausedShowsPausedAndResumeButton() {
        let bar = makeBar(status(isPaused: true, nextRunAt: Date()))
        XCTAssertTrue(texts(in: bar).contains("已暫停"))
        XCTAssertNotNil(button("繼續", in: bar))
        XCTAssertNil(button("暫停", in: bar))
    }

    func testRunningShowsPauseButton() {
        let bar = makeBar(status(nextRunAt: Date()))
        XCTAssertNotNil(button("暫停", in: bar))
        XCTAssertNil(button("繼續", in: bar))
    }

    func testUnsentInputText() {
        let bar = makeBar(status(nextRunAt: Date(), lastSkip: .unsentInput))
        XCTAssertTrue(texts(in: bar).contains("主管窗格有未送出的輸入"), "\(texts(in: bar))")
    }

    func testNotRunningShowsRestart() {
        let bar = makeBar(status(isPaused: true, isRunning: false))
        XCTAssertTrue(texts(in: bar).contains("主管沒在執行"))
        XCTAssertNotNil(button("重新啟動", in: bar))
    }

    func testFolderMissingShowsRegenerateAndWinsOverNotRunning() {
        let bar = makeBar(status(folderMissing: true, isRunning: false))
        XCTAssertTrue(texts(in: bar).contains("資料夾不見了"))
        XCTAssertNotNil(button("重新產生", in: bar))
        XCTAssertNil(button("重新啟動", in: bar))
    }

    /// 資料夾還在、但 supervisor.json 讀不懂：同樣提供「重新產生」。
    func testConfigUnreadableShowsRegenerate() {
        let bar = makeBar(status(configUnreadable: true, isRunning: false))
        XCTAssertTrue(texts(in: bar).contains("設定檔讀不懂"), "\(texts(in: bar))")
        XCTAssertNil(button("重新啟動", in: bar))
        var actions: [SupervisorBarAction] = []
        bar.onAction = { actions.append($0) }
        button("重新產生", in: bar)?.performClick(nil)
        XCTAssertEqual(actions, [.regenerate])
        XCTAssertEqual(status(configUnreadable: true).sidebarText, "主管 · 設定檔讀不懂")
    }

    func testStatusTextPriority() {
        XCTAssertEqual(
            status(isPaused: true, lastSkip: .unsentInput, folderMissing: true, configUnreadable: true, isRunning: false).text,
            "資料夾不見了")
        XCTAssertEqual(status(isPaused: true, configUnreadable: true, isRunning: false).text, "設定檔讀不懂")
        XCTAssertEqual(status(isPaused: true, lastSkip: .unsentInput, folderMissing: true, isRunning: false).text, "資料夾不見了")
        XCTAssertEqual(status(isPaused: true, lastSkip: .unsentInput, isRunning: false).text, "主管沒在執行")
        XCTAssertEqual(status(isPaused: true, lastSkip: .unsentInput).text, "已暫停")
        XCTAssertEqual(status(lastSkip: .unsentInput).text, "主管窗格有未送出的輸入")
    }

    func testButtonsSendActions() {
        let bar = makeBar(status(nextRunAt: Date()))
        var actions: [SupervisorBarAction] = []
        bar.onAction = { actions.append($0) }
        for title in ["暫停", "立即執行", "編輯主管", "開啟資料夾"] { button(title, in: bar)?.performClick(nil) }
        XCTAssertEqual(actions, [.pause, .runNow, .edit, .openFolder])
    }

    func testRunNowSendsAction() {
        let bar = makeBar(status(nextRunAt: Date()))
        var actions: [SupervisorBarAction] = []
        bar.onAction = { actions.append($0) }
        button("立即執行", in: bar)?.performClick(nil)
        XCTAssertEqual(actions, [.runNow])
    }

    func testResumeRestartRegenerateActions() {
        var actions: [SupervisorBarAction] = []
        let paused = makeBar(status(isPaused: true))
        paused.onAction = { actions.append($0) }
        button("繼續", in: paused)?.performClick(nil)
        let stopped = makeBar(status(isRunning: false))
        stopped.onAction = { actions.append($0) }
        button("重新啟動", in: stopped)?.performClick(nil)
        let missing = makeBar(status(folderMissing: true))
        missing.onAction = { actions.append($0) }
        button("重新產生", in: missing)?.performClick(nil)
        XCTAssertEqual(actions, [.resume, .restart, .regenerate])
    }

    func testManualRunSkipReasonsShowInStatusText() {
        let expected: [KnockSkipReason: String] = [
            .busy: "主管忙碌中，這輪沒送出", .waiting: "主管在等你，這輪沒送出", .unknown: "讀不到主管狀態，這輪沒送出",
        ]
        for (reason, text) in expected {
            let bar = makeBar(status(nextRunAt: Date(), lastSkip: reason))
            XCTAssertTrue(texts(in: bar).contains(text), "\(reason)：\(texts(in: bar))")
        }
        // 使用者正在看、還沒到時間不算問題，回到下一輪時間。
        for reason in [KnockSkipReason.userWatching, .notDue] {
            XCTAssertTrue(status(nextRunAt: Date(), lastSkip: reason).text.hasPrefix("下一輪"), "\(reason)")
        }
    }

    func testSidebarTextPrefixesStatus() {
        XCTAssertEqual(status(isPaused: true).sidebarText, "主管 · 已暫停")
        XCTAssertEqual(status(isRunning: false).sidebarText, "主管 · 主管沒在執行")
    }

    func testMergeRequestsURLEncodesBranchOnce() {
        var config = SupervisorConfig(gitLabProject: "group/sub/project", allowedAuthors: [], supervisorAllow: [], workerAllow: [])
        config.gitLabBaseURL = "https://gitlab.example.com/"
        XCTAssertEqual(
            config.mergeRequestsURL(sourceBranch: "task/fix-login")?.absoluteString,
            "https://gitlab.example.com/group/sub/project/-/merge_requests?scope=all&state=all&source_branch=task%2Ffix-login")
    }

    func testMergeRequestsURLNilWithoutBaseURL() {
        let config = SupervisorConfig(gitLabProject: "g/p", allowedAuthors: [], supervisorAllow: [], workerAllow: [])
        XCTAssertNil(config.mergeRequestsURL(sourceBranch: "task/x"))
    }

    private func texts(in root: NSView) -> [String] {
        descendants(of: NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func button(_ title: String, in root: NSView) -> NSButton? {
        descendants(of: NSButton.self, in: root).first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView) -> [View] {
        root.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }
}

private struct StubSupervisorGitLab: SupervisorGitLabLookup {
    func baseURL() -> URL? { URL(string: "https://gitlab.example.com") }
    func projectPath(forRepository root: String) async -> String? { "group/app" }
    func currentUsername() async -> String? { "alice" }
}

/// 主視窗串接：主管列顯示條件、動作、「開啟 MR」網址與 Sidebar 第二行。使用假引擎、暫存資料夾與假 GitLab。
@MainActor
final class SupervisorBarControllerTests: XCTestCase {
    private let root = "/work/app"
    private var controller: MainWindowController!
    private var workspaces: WorkspaceManager!
    private var tasks: TaskManager!
    private var supervisorID: WorkspaceID!
    private var plainID: WorkspaceID!
    private var folderRoot: URL!
    private var opened: [URL] = []

    override func setUp() async throws {
        folderRoot = FileManager.default.temporaryDirectory.appendingPathComponent("SupervisorBarControllerTests-\(UUID())")
        try FileManager.default.createDirectory(at: folderRoot, withIntermediateDirectories: true)
        let root = folderRoot!
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()), autosaver: nil,
            directoryExists: { _ in true })
        plainID = try workspaces.createWorkspace(name: "Plain", workingDirectory: "/work/other", linkToProject: false)
        _ = try workspaces.createWorkspace(name: "App", workingDirectory: self.root, linkToProject: true)
        tasks = TaskManager(workspaces: workspaces, git: FakeTaskGit(), document: TaskDocument(), save: { _ in })
        let issueList = makeIssueListDoubles()
        controller = MainWindowController(
            manager: workspaces, tasks: tasks, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver,
            supervisorGitLab: StubSupervisorGitLab(), supervisorFolderRoot: folderRoot)
        controller.openURL = { [unowned self] in opened.append($0) }
        let draft = try await controller.supervisors.makeDraft(forRepository: self.root)
        supervisorID = try controller.supervisors.create(draft, forRepository: self.root)
    }

    override func tearDown() async throws {
        controller.window?.orderOut(nil)
        controller = nil
        try await super.tearDown()
    }

    private func makeTask(state: TaskState, origin: WorkspaceID?) -> TaskModel {
        var task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "p", repositoryRoot: root, baseBranch: "main",
            baseCommit: "a", branch: "task/fix-login", worktreePath: "/w", workspaceID: WorkspaceID(),
            state: state, createdAt: Date())
        task.origin = origin.map { TaskOrigin(workspaceID: $0, paneID: PaneID(), workspaceName: "主管") }
        return task
    }

    func testSupervisorBarStatusOnlyForSupervisorWorkspace() {
        XCTAssertNotNil(controller.supervisorBarStatus(forWorkspace: supervisorID))
        XCTAssertNil(controller.supervisorBarStatus(forWorkspace: plainID), "非主管 Workspace 不顯示主管列")
    }

    func testMergeRequestURLOnlyWhenAwaitingMergeWithKnownSupervisor() {
        XCTAssertEqual(
            controller.mergeRequestURL(of: makeTask(state: .awaitingMerge, origin: supervisorID))?.absoluteString,
            "https://gitlab.example.com/group/app/-/merge_requests?scope=all&state=all&source_branch=task%2\u{46}fix-login")
        XCTAssertNil(controller.mergeRequestURL(of: makeTask(state: .working, origin: supervisorID)))
        XCTAssertNil(controller.mergeRequestURL(of: makeTask(state: .awaitingMerge, origin: WorkspaceID())), "主管查不到")
        XCTAssertNil(controller.mergeRequestURL(of: makeTask(state: .awaitingMerge, origin: nil)))
    }

    func testOpenMergeRequestActionOpensURL() {
        let task = makeTask(state: .awaitingMerge, origin: supervisorID)
        tasks = TaskManager(workspaces: workspaces, git: FakeTaskGit(), document: TaskDocument(tasks: [task]), save: { _ in })
        let issueList = makeIssueListDoubles()
        let other = MainWindowController(
            manager: workspaces, tasks: tasks, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver,
            supervisorGitLab: StubSupervisorGitLab(), supervisorFolderRoot: folderRoot)
        other.openURL = { [unowned self] in opened.append($0) }
        defer { other.window?.orderOut(nil) }
        // 同一份 Project 的主管記在 workspaces 上，新的 controller 也查得到。
        XCTAssertNotNil(other.mergeRequestURL(of: task))
        other.handleTaskAction(.openMergeRequest, for: task.id)
        XCTAssertEqual(opened.map(\.absoluteString), [
            "https://gitlab.example.com/group/app/-/merge_requests?scope=all&state=all&source_branch=task%2\u{46}fix-login"])
    }

    /// 模擬重開 App：同一份 Workspace 文件、新的 controller（新的 SupervisorManager，沒有記憶體快取）。
    private func relaunchedController() -> MainWindowController {
        let issueList = makeIssueListDoubles()
        let relaunched = MainWindowController(
            manager: workspaces, tasks: tasks, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver,
            supervisorGitLab: StubSupervisorGitLab(), supervisorFolderRoot: folderRoot)
        relaunched.openURL = { [unowned self] in opened.append($0) }
        return relaunched
    }

    /// 重開後資料夾被刪：主管列仍在、顯示「資料夾不見了」，「重新產生」能把資料夾寫回。
    func testRelaunchWithMissingFolderKeepsBarAndRegenerates() async throws {
        let directory = try XCTUnwrap(controller.supervisors.supervisor(forWorkspace: supervisorID)?.binding.directory)
        let relaunched = relaunchedController()
        defer { relaunched.window?.orderOut(nil) }
        try FileManager.default.removeItem(atPath: directory)

        let status = try XCTUnwrap(relaunched.supervisorBarStatus(forWorkspace: supervisorID))
        XCTAssertEqual(status.text, "資料夾不見了")

        relaunched.handleSupervisorAction(.regenerate, forWorkspace: supervisorID)
        let folder = SupervisorFolder(url: URL(fileURLWithPath: directory))
        for _ in 0..<200 where (try? folder.readConfig()) == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(try? folder.readConfig(), "重新產生要寫回 supervisor.json")
        XCTAssertNotEqual(relaunched.supervisorBarStatus(forWorkspace: supervisorID)?.text, "資料夾不見了")
    }

    func testRelaunchWithUnreadableConfigShowsStatusInBarAndSidebar() throws {
        let directory = try XCTUnwrap(controller.supervisors.supervisor(forWorkspace: supervisorID)?.binding.directory)
        try Data("不是 JSON".utf8).write(to: URL(fileURLWithPath: directory).appendingPathComponent("supervisor.json"))
        let relaunched = relaunchedController()
        defer { relaunched.window?.orderOut(nil) }

        let status = try XCTUnwrap(relaunched.supervisorBarStatus(forWorkspace: supervisorID))
        XCTAssertEqual(status.text, "設定檔讀不懂")
        XCTAssertEqual(status.sidebarText, "主管 · 設定檔讀不懂")
        XCTAssertNil(relaunched.mergeRequestURL(of: makeTask(state: .awaitingMerge, origin: supervisorID)), "沒有設定就組不出網址")
    }

    func testOpenFolderActionOpensSupervisorFolder() throws {
        let directory = try XCTUnwrap(controller.supervisors.supervisor(forWorkspace: supervisorID)?.binding.directory)
        controller.handleSupervisorAction(.openFolder, forWorkspace: supervisorID)
        XCTAssertEqual(opened, [URL(fileURLWithPath: directory)])
    }

    func testPauseAndResumeActionsToggleBinding() {
        controller.handleSupervisorAction(.pause, forWorkspace: supervisorID)
        XCTAssertEqual(controller.supervisorBarStatus(forWorkspace: supervisorID)?.isPaused, true)
        controller.handleSupervisorAction(.resume, forWorkspace: supervisorID)
        XCTAssertEqual(controller.supervisorBarStatus(forWorkspace: supervisorID)?.isPaused, false)
    }

    func testSupervisorMenuItemsEnableOnlyInSupervisorWorkspace() {
        func validate(_ action: Selector) -> (Bool, String) {
            let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
            return (controller.validateMenuItem(item), item.title)
        }
        workspaces.selectWorkspace(plainID)
        XCTAssertFalse(validate(#selector(MainWindowController.toggleSupervisorPause(_:))).0)
        XCTAssertFalse(validate(#selector(MainWindowController.runSupervisorNow(_:))).0)
        XCTAssertFalse(validate(#selector(MainWindowController.openSupervisorFolder(_:))).0)
        XCTAssertFalse(validate(#selector(MainWindowController.openTaskMergeRequest(_:))).0)

        workspaces.selectWorkspace(supervisorID)
        XCTAssertEqual(validate(#selector(MainWindowController.toggleSupervisorPause(_:)))  == (true, "暫停主管"), true)
        XCTAssertTrue(validate(#selector(MainWindowController.runSupervisorNow(_:))).0)
        XCTAssertTrue(validate(#selector(MainWindowController.openSupervisorFolder(_:))).0)
        XCTAssertFalse(validate(#selector(MainWindowController.openTaskMergeRequest(_:))).0, "主管 Workspace 不是任務")

        XCTAssertTrue(NSApp.sendAction(#selector(MainWindowController.toggleSupervisorPause(_:)), to: controller, from: nil))
        XCTAssertEqual(validate(#selector(MainWindowController.toggleSupervisorPause(_:))) == (true, "繼續主管"), true)
    }

    func testSidebarSecondLineShowsSupervisorStatusAndNoticeWins() throws {
        let table = try sidebarTable()
        controller.handleSupervisorAction(.pause, forWorkspace: supervisorID)
        XCTAssertTrue(allTexts(table).contains("主管 · 主管沒在執行"), "\(allTexts(table))")

        // 假引擎沒有 claude，狀態是「主管沒在執行」；提示（等你授權）優先於它。
        workspaces.selectWorkspace(plainID)
        let sessionID = try XCTUnwrap(workspaces.workspace(supervisorID)?.sessions.keys.first)
        XCTAssertTrue(workspaces.raiseAgentAlert(.waiting("等你授權"), for: sessionID))
        XCTAssertFalse(allTexts(table).contains("主管 · 主管沒在執行"), "\(allTexts(table))")
    }

    private func sidebarTable() throws -> NSTableView {
        try XCTUnwrap(descendants(of: NSTableView.self, in: controller.window?.contentView)
            .first { $0.accessibilityLabel() == "Workspace 清單" })
    }

    private func allTexts(_ table: NSTableView) -> [String] {
        (0..<table.numberOfRows).flatMap { row in
            descendants(of: NSTextField.self, in: table.view(atColumn: 0, row: row, makeIfNecessary: true))
                .filter { !$0.isHidden }.map(\.stringValue)
        }
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }
}
