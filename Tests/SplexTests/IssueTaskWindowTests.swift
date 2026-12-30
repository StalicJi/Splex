import AppKit
import XCTest
@testable import Splex

@MainActor
final class IssueTaskWindowTests: XCTestCase {
    private let root = "/work/demo"
    private let pane = "/work/demo.worktrees/current"
    private let originalDirectory = "/work/source"
    private let title = "睡眠喚醒後登入會閃退"
    private let body = #"蓋上螢幕超過一小時再打開，按「登入」App 就關掉。\n\n- macOS 27.3，每次都會發生\n- 沒有睡眠時正常\n\n紀錄檔最後一行是 `token expired`。"#
    private let origin = OriginLookup.url("https://github.com/octo/demo.git")
    private let issueURL = "https://github.com/octo/demo/issues/12"
    private let check = ProjectCheck(id: CheckID(), name: "建置", command: "make")
    private let engine = FakeTerminalEngine()
    private let git = FakeTaskGit()
    private let probe = ControlledIssueOrigin()
    private let transport = GitLabFakeTransport()
    private var resolver: IssueScopeResolver!
    private var workspaces: WorkspaceManager!
    private var tasks: TaskManager!
    private var controller: MainWindowController!
    private var window: NSWindow!
    private var content: WorkspaceContentViewController!
    private var source: WorkspaceID!
    private var other: WorkspaceID!
    private var board: GitLabBoard!

    private func prepare(document: TaskDocument = TaskDocument(), closed: Bool = false, invalidURL: String? = nil) async throws {
        let doubles = makeIssueListDoubles()
        doubles.defaults.set(IssueListFilter.related.rawValue, forKey: IssueListFilter.defaultsKey)
        board = GitLabBoard(environment: .fakeGitHub(transport: transport, defaults: doubles.defaults))
        transport.set("user", .respond(GitHubTestJSON.user))
        serve(title: title, closed: closed, invalidURL: invalidURL)
        transport.set("/repos/octo/demo/issues/12/comments", .respond(GitHubJSON.list([
            GitHubJSON.comment(id: 1, user: "小美", body: "我這邊也遇到，重開 App 就好。"),
        ])))
        await probe.set(origin, for: pane)
        await probe.set(origin, for: root)
        resolver = IssueScopeResolver(probe: probe)
        engine.makeView = { IssueTaskFocusView() }
        let directories = [root, originalDirectory, pane]
        let exists: (String) -> Bool = { [git] in directories.contains($0) || git.worktrees.contains($0) }
        workspaces = WorkspaceManager(document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine),
            autosaver: nil, directoryExists: exists, locateConversation: { _ in nil })
        other = try workspaces.createWorkspace(name: "網站", workingDirectory: root, linkToProject: false)
        source = try workspaces.createWorkspace(name: "demo", workingDirectory: originalDirectory, linkToProject: false)
        try XCTUnwrap(engine.createdSessions.last).simulateWorkingDirectoryChange(pane)
        workspaces.saveCheckSettings(ProjectCheckSettings(checks: [check]), forRepository: root)
        git.mainWorktreeRoots = [pane: root, root: root, originalDirectory: originalDirectory]
        git.currentBranch = "dev"
        git.branches = ["dev", "main"]
        git.existingBranches = ["dev", "main"]
        git.commits["dev"] = String(repeating: "b", count: 40)
        git.commits["HEAD"] = git.commits["dev"]
        git.mainStatus = MainTreeStatus(branch: "dev", stagedPaths: [], unstagedOrUntrackedPaths: [])
        tasks = TaskManager(workspaces: workspaces, git: git, document: document, save: { _ in }, directoryExists: exists)
        controller = MainWindowController(manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: tasks, git: git, logRoot: TestCheckLogs.root,
            gitLab: doubles.gitLab, gitHub: board, scopeResolver: resolver, issueListDefaults: doubles.defaults,
            issueRefresher: IssueAutoRefresher(boards: []))
        window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        content = try XCTUnwrap(split.splitViewItems.compactMap { $0.viewController as? WorkspaceContentViewController }.first)
        controller.toggleGitLab(nil)
        if closed {
            try await wait { self.board.visibleItems.contains { $0.id == 12 } }
            content.gitLab.toggleClosedCollapsed(for: .issue)
            board.select(12, byUser: true)
        }
        try await wait { self.content.gitLab.selectedItem?.id == 12 }
    }

    override func tearDown() async throws {
        if let sheet = window?.attachedSheet { window.endSheet(sheet) }
        window?.orderOut(nil)
        board?.cancelAll()
        controller = nil
        await probe.releaseAll()
        try await super.tearDown()
    }

    private func serve(title: String, description: String? = nil, closed: Bool = false, invalidURL: String? = nil) {
        var issue = GitHubJSON.issue(id: 12, body: description ?? body, assignees: #"[{"id":9,"login":"me"}]"#)
            .replacingOccurrences(of: #""t12""#, with: "\"\(title)\"")
            .replacingOccurrences(of: #""labels":[{"name":"bug"}],"#, with: #""labels":[],"#)
            .replacingOccurrences(of: #","milestone":{"title":"M1"}"#, with: "")
            .replacingOccurrences(of: "2026-01-02T03:04:05Z",
                                  with: ISO8601DateFormatter().string(from: Date().addingTimeInterval(-300)))
        if closed {
            let time = ISO8601DateFormatter().string(from: Date())
            issue = issue.replacingOccurrences(of: #""state":"open""#, with: #""state":"closed","closed_at":"\#(time)""#)
        }
        if let invalidURL { issue = issue.replacingOccurrences(of: issueURL, with: invalidURL) }
        let second = GitHubJSON.issue(id: 11, number: 11,
            body: String(repeating: #"可以捲動到單據中段。\n\n"#, count: 45))
            .replacingOccurrences(of: "t11", with: "匯出 CSV 時中文變成亂碼")
        let third = GitHubJSON.issue(id: 9, number: 9).replacingOccurrences(of: "t9", with: "設定頁補上快捷鍵說明")
        transport.set("issues", .respond(GitHubJSON.list([issue, second, third, GitHubJSON.issue(id: 20, repo: "octo/other")])))
        transport.set("project-issues/octo/demo", .respond(GitHubJSON.list([issue, second, third])))
    }

    func testIssueButtonCreatesFromAppliedDirectoryAndPassesEditedPrompt() async throws {
        try await prepare()
        let sheet = try await openTask()
        let prompt = try prompt(in: sheet)
        let name = try nameField(in: sheet)
        XCTAssertEqual(name.stringValue, "#12 \(title)")
        XCTAssertTrue(labels(sheet).contains("demo#12 · 小明 開的"))
        XCTAssertTrue(labels(sheet).contains(root))
        XCTAssertEqual(views(NSPopUpButton.self, in: sheet.contentView).first?.titleOfSelectedItem, "dev")
        XCTAssertEqual(prompt.enclosingScrollView!.frame.height, 200, accuracy: 0.5)
        XCTAssertTrue(sheet.firstResponder === prompt)
        XCTAssertEqual(prompt.selectedRange(), NSRange(location: 0, length: 0))
        XCTAssertTrue(prompt.string.contains("> " + title))
        XCTAssertTrue(git.worktrees.isEmpty)
        XCTAssertTrue(tasks.tasks.isEmpty)
        let sessionsBefore = engine.createdSessions.count

        prompt.string = "先確認登入流程。\n" + prompt.string
        prompt.didChangeText()
        let criteria = try XCTUnwrap(views(NSTextView.self, in: sheet.contentView).first {
            $0.identifier?.rawValue == "acceptanceCriteria"
        })
        criteria.string = "不會閃退"
        criteria.didChangeText()
        let expected = prompt.string + "\n\n驗收條件：\n1. 不會閃退"
            + "\n\n完成後 Splex 會在 worktree 依序執行這些檢查，請先自己確認會通過：\n- 建置：make"
        let task = try await submit(sheet)
        XCTAssertEqual(task.branch, "task/12")
        XCTAssertEqual(task.issueURL, issueURL)
        XCTAssertEqual(task.repositoryRoot, root)
        XCTAssertEqual(task.baseBranch, "dev")
        XCTAssertEqual(engine.createdSessions.count, sessionsBefore + 1)
        XCTAssertEqual(engine.createdSessions.last?.configuration.environment[TaskManager.promptEnvironmentKey], expected)
        XCTAssertEqual(workspaces.selectedWorkspace?.id, task.workspaceID)
        XCTAssertTrue(window.firstResponder === engine.createdSessions.last?.view)
        XCTAssertFalse(content.isShowingGitLab)
    }

    func testCancelFailureAndSnapshotWhileTheListUpdates() async throws {
        try await prepare()
        board.select(11, byUser: true)
        let detail = content.gitLab.detailView
        let scroll = detail.scrollView.contentView
        content.gitLab.focusNewComment()
        let composer = try XCTUnwrap(window.firstResponder as? NSTextView)
        composer.string = "留言草稿"
        composer.didChangeText()
        window.contentView?.layoutSubtreeIfNeeded()
        scroll.scroll(to: NSPoint(x: 0, y: 35))
        detail.scrollView.reflectScrolledClipView(scroll)
        let offset = scroll.bounds.origin
        let cancelled = try await openTask()
        try button("取消", in: cancelled.contentView).performClick(nil)
        try await wait { self.window.attachedSheet == nil }
        XCTAssertEqual(content.gitLab.selectedItem?.id, 11)
        XCTAssertEqual(scroll.bounds.origin, offset)
        XCTAssertEqual(composer.string, "留言草稿")
        XCTAssertTrue(content.isShowingGitLab)
        XCTAssertTrue(git.worktrees.isEmpty)

        board.select(12, byUser: true)
        let sheet = try await openTask()
        let text = try prompt(in: sheet).string
        serve(title: "背景更新", description: "單據的新版描述")
        board.refresh()
        try await wait { self.content.gitLab.selectedItem?.description == "單據的新版描述" }
        XCTAssertEqual(try prompt(in: sheet).string, text)
        git.fail("addWorktree", with: GitError.commandFailed(stderr: "測試指定的錯誤"))
        try button("建立", in: sheet.contentView).performClick(nil)
        try await wait { self.labels(sheet).contains { $0.contains("測試指定的錯誤") } }
        XCTAssertTrue(content.isShowingGitLab)
        XCTAssertEqual(try prompt(in: sheet).string, text)
        let task = try await submit(sheet)
        XCTAssertEqual(task.prompt, text)
    }

    func testFreshOriginRejectsOldCacheAndInFlightLookupThenAllowsRetry() async throws {
        try await prepare()
        let sheet = try await openTask()
        let create = try button("建立", in: sheet.contentView)
        let location = IssueLocation(directory: root, isSSHPane: false)
        let settings = IssueScopeSettings(gitLabBaseURL: nil, isGitHubEnabled: true)
        await probe.holdNext(root)
        let background = Task { await resolver.scope(for: location, settings: settings) }
        try await waitAsync { await self.probe.isSuspended(self.root) }
        await probe.set(.url("https://github.com/octo/other.git"), for: root)
        create.performClick(nil)
        try await wait { self.labels(sheet).contains("這個 repository 不是 octo/demo，不能用來處理這張單。") }
        XCTAssertTrue(git.worktrees.isEmpty)
        XCTAssertTrue(tasks.tasks.isEmpty)
        await probe.releaseAll()
        let cachedProject = await background.value
        XCTAssertEqual(cachedProject, .project(.gitHub, path: "octo/demo"))
        XCTAssertEqual(resolver.cachedScope(for: location, settings: settings), cachedProject)

        await probe.set(.failed("讀取失敗"), for: root)
        create.performClick(nil)
        try await wait { self.labels(sheet).contains("無法確認這個 repository 的 origin，請再試一次。") }
        XCTAssertTrue(git.worktrees.isEmpty)
        await probe.set(.url("https://github.com/OCTO/DEMO.git"), for: root)
        let task = try await submit(sheet)
        XCTAssertEqual(task.issueURL, issueURL)
    }

    func testChoosingAnotherRepositoryChecksThatRepository() async throws {
        try await prepare()
        let alternate = URL(fileURLWithPath: "/work/other", isDirectory: true)
        git.mainWorktreeRoots[alternate.path] = alternate.path
        await probe.set(.url("https://github.com/octo/other.git"), for: alternate.path)
        controller.issueTaskRepositoryPicker = { _, directory, pick in
            XCTAssertEqual(directory, "/work/demo")
            pick(alternate)
        }
        let sheet = try await openTask()
        let text = try prompt(in: sheet).string
        try button("選擇…", in: sheet.contentView).performClick(nil)
        try await wait { self.labels(sheet).contains(alternate.path) }
        try button("建立", in: sheet.contentView).performClick(nil)
        try await wait { self.labels(sheet).contains("這個 repository 不是 octo/demo，不能用來處理這張單。") }
        XCTAssertEqual(try prompt(in: sheet).string, text)
        XCTAssertTrue(git.worktrees.isEmpty)
        XCTAssertTrue(tasks.tasks.isEmpty)
    }

    func testUnsupportedOriginIdentifiesTheWrongRepository() async throws {
        try await prepare()
        let sheet = try await openTask()
        await probe.set(.url("https://bitbucket.org/octo/demo.git"), for: root)
        let create = try button("建立", in: sheet.contentView)
        create.performClick(nil)
        try await wait { create.isEnabled }
        XCTAssertTrue(labels(sheet).contains("這個 repository 不是 octo/demo，不能用來處理這張單。"))
        XCTAssertTrue(tasks.tasks.isEmpty)
        XCTAssertTrue(git.worktrees.isEmpty)
    }

    private func draftControls(in sheet: NSWindow) throws -> [NSControl] {
        let buttons = try ["選擇…", "編輯檢查…", "Worktree 初始化…"].map { try button($0, in: sheet.contentView) }
        return buttons.map { $0 as NSControl } + views(NSPopUpButton.self, in: sheet.contentView) + [try nameField(in: sheet)]
    }

    func testIssueFormLocksTheDraftThroughOriginCheckAndWorktreeCreation() async throws {
        try await prepare()
        let sheet = try await openTask()
        let controls = try draftControls(in: sheet)
        let name = try nameField(in: sheet)
        let savedName = name.stringValue
        let prompt = try prompt(in: sheet)
        let criteria = try XCTUnwrap(views(NSTextView.self, in: sheet.contentView).first {
            $0.identifier?.rawValue == "acceptanceCriteria"
        })
        criteria.string = "驗收草稿"
        let savedPrompt = prompt.string + String(repeating: "\n> 多行描述", count: 40)
        prompt.string = savedPrompt
        prompt.setSelectedRange(NSRange(location: 0, length: 5))
        let selection = prompt.selectedRange()
        let clip = try XCTUnwrap(prompt.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: 30))
        let offset = clip.bounds.origin
        let popups = controls.compactMap { $0 as? NSPopUpButton }
        let chosen = popups.map(\.indexOfSelectedItem)
        let create = try button("建立", in: sheet.contentView)
        let cancel = try button("取消", in: sheet.contentView)

        func assertLocked() {
            XCTAssertTrue(controls.allSatisfy { !$0.isEnabled })
            XCTAssertFalse(prompt.isEditable)
            XCTAssertFalse(criteria.isEditable)
            XCTAssertTrue(prompt.isSelectable)
            XCTAssertTrue(cancel.isEnabled)
        }
        await probe.set(.noOrigin, for: root)
        await probe.holdNext(root)
        create.performClick(nil)
        try await waitAsync { await self.probe.isSuspended(self.root) }
        assertLocked()
        await probe.releaseAll()
        try await wait { self.labels(sheet).contains("無法確認這個 repository 的 origin，請再試一次。") }
        XCTAssertTrue(controls.allSatisfy(\.isEnabled))
        XCTAssertTrue(prompt.isEditable && criteria.isEditable)
        XCTAssertEqual(name.stringValue, savedName)
        XCTAssertEqual(prompt.string, savedPrompt)
        XCTAssertEqual(criteria.string, "驗收草稿")
        XCTAssertEqual(popups.map(\.indexOfSelectedItem), chosen)
        XCTAssertEqual(prompt.selectedRange(), selection)
        XCTAssertEqual(clip.bounds.origin, offset)

        await probe.set(origin, for: root)
        let gate = git.holdAddWorktree()
        defer { gate.release() }
        create.performClick(nil)
        try await wait { gate.isWaiting }
        assertLocked()
        cancel.performClick(nil)
        gate.release()
        try await wait { self.window.attachedSheet == nil }
        XCTAssertTrue(tasks.tasks.isEmpty)
    }

    func testDuplicateSubmissionAndCancellationDuringOriginOrWorktree() async throws {
        try await prepare()
        for key in ["取消", "Esc"] {
            let sheet = try await openTask()
            let create = try button("建立", in: sheet.contentView)
            await probe.holdNext(root)
            create.performClick(nil)
            try await waitAsync { await self.probe.isSuspended(self.root) }
            XCTAssertFalse(create.isEnabled)
            for _ in 0..<2 {
                create.performClick(nil)
                XCTAssertTrue(sheet.performKeyEquivalent(with: try event("\r", keyCode: 36, modifiers: .command, in: sheet)))
            }
            if key == "Esc" {
                XCTAssertTrue(sheet.performKeyEquivalent(with: try event("\u{1b}", keyCode: 53, in: sheet)))
            } else {
                try button(key, in: sheet.contentView).performClick(nil)
            }
            try await wait { self.window.attachedSheet == nil }
            await probe.releaseAll()
            XCTAssertTrue(tasks.tasks.isEmpty)
            XCTAssertTrue(content.isShowingGitLab)
            XCTAssertTrue(git.worktrees.isEmpty)
        }
        XCTAssertFalse(git.callNames().contains("addWorktree"))
        let cancelled = try await openTask()
        git.addWorktreeHangs = true
        try button("建立", in: cancelled.contentView).performClick(nil)
        try await wait { !self.git.worktrees.isEmpty }
        try button("取消", in: cancelled.contentView).performClick(nil)
        try await wait { self.window.attachedSheet == nil }
        XCTAssertTrue(git.worktrees.isEmpty)
        XCTAssertFalse(git.existingBranches.contains("task/12"))

        git.addWorktreeHangs = false
        let sheet = try await openTask()
        let create = try button("建立", in: sheet.contentView)
        let checkingCount = await probe.queryCount(root)
        await probe.holdNext(root)
        create.performClick(nil)
        try await waitAsync { await self.probe.isSuspended(self.root) }
        for _ in 0..<2 {
            create.performClick(nil)
            _ = sheet.performKeyEquivalent(with: try event("\r", keyCode: 36, modifiers: .command, in: sheet))
        }
        let gate = git.holdAddWorktree()
        defer { gate.release() }
        await probe.releaseAll()
        try await wait { gate.isWaiting }
        workspaces.selectWorkspace(other)
        controller.toggleGitLab(nil)
        engine.failNextSession = true
        gate.release()
        try await wait { self.window.attachedSheet == nil && self.tasks.tasks.count == 1 }
        let count = await probe.queryCount(root)
        XCTAssertEqual(count, checkingCount + 2, "一次核對加切換 Workspace 的範圍判斷")
        let task = try XCTUnwrap(tasks.tasks.first)
        XCTAssertEqual(workspaces.selectedWorkspace?.id, task.workspaceID)
        XCTAssertFalse(content.isShowingGitLab)
        XCTAssertEqual(engine.createdSessions.count, 2)
        XCTAssertEqual(workspaces.status(ofWorkspace: task.workspaceID), .failed)
    }

    func testHistoryUpdatesInPlaceAndNavigatesToReview() async throws {
        try await prepare()
        let first = try await createTask()
        try await reopen()
        let duplicate = try await openTask(waitForCreate: false)
        try await wait { self.labels(duplicate).contains("branch task/12 已經存在，請換一個名稱。") }
        XCTAssertFalse(try button("建立", in: duplicate.contentView).isEnabled)
        let longName = "#12 " + String(repeating: "查清楚喚醒後的登入錯誤", count: 8) + " B"
        let second = try await createTask(from: duplicate, name: longName)
        // 手動任務與另一個專案的同號單都不可出現在這張單的交辦紀錄。
        let manual = try await tasks.create(.init(repositoryRoot: root, baseBranch: "dev", name: "手動開啟",
                                                 prompt: "手動任務"))
        let foreign = try await tasks.create(.init(repositoryRoot: root, baseBranch: "dev", name: "另一單",
            prompt: "另一單", issueURL: "https://github.com/octo/other/issues/12"))
        try await reopen()
        let detail = content.gitLab.detailView
        let records = detail.handoffs
        let names = views(NSTextField.self, in: records).filter { $0.stringValue.hasPrefix("任務「") }
        XCTAssertEqual(names.map(\.stringValue), ["任務「\(longName)」", "任務「\(first.name)」"])
        XCTAssertEqual(names.first?.toolTip, names.first?.stringValue)
        XCTAssertEqual(names.first?.lineBreakMode, .byTruncatingTail)
        let bodyView = try XCTUnwrap(views(GitLabTextView.self, in: detail).first)
        content.gitLab.focusNewComment()
        let composer = try XCTUnwrap(window.firstResponder as? NSTextView)
        composer.string = "繼續寫"
        composer.didChangeText()
        let offset = detail.scrollView.contentView.bounds.origin
        tasks.startReview(second.id)
        XCTAssertTrue(content.isShowingGitLab)
        XCTAssertTrue(views(NSTextField.self, in: records).contains { $0.stringValue == "審閱中" })
        _ = await tasks.discard(first.id)
        XCTAssertEqual(views(NSTextField.self, in: records).filter { $0.stringValue.hasPrefix("任務「") }.count, 1)
        XCTAssertTrue(views(GitLabTextView.self, in: detail).first === bodyView)
        XCTAssertTrue(window.firstResponder === composer)
        XCTAssertEqual(composer.string, "繼續寫")
        XCTAssertEqual(detail.scrollView.contentView.bounds.origin, offset)
        let go = try button("前往", in: records)
        XCTAssertTrue(go.accessibilityLabel()?.contains(longName) == true)
        go.performClick(nil)
        XCTAssertEqual(workspaces.selectedWorkspace?.id, second.workspaceID)
        XCTAssertEqual(tasks.task(second.id)?.state, .reviewing)
        XCTAssertFalse(content.review.view.isHidden)
        XCTAssertTrue((window.firstResponder as? NSView)?.isDescendant(of: content.review.view) == true)
        XCTAssertFalse(content.isShowingGitLab)
        try await reopen()
        XCTAssertTrue(controller.validateMenuItem(try menuItem("前往最近的交辦")))
        try runMenu("前往最近的交辦")
        XCTAssertEqual(workspaces.selectedWorkspace?.id, second.workspaceID)
        try await reopen()
        workspaces.deleteWorkspace(second.workspaceID)
        XCTAssertFalse(controller.validateMenuItem(try menuItem("前往最近的交辦")))
        XCTAssertTrue(views(NSButton.self, in: records).isEmpty)
        XCTAssertNotNil(tasks.task(manual))
        XCTAssertNotNil(tasks.task(foreign))
    }

    func testSavedTaskReappearsWhenOpeningTheSameIssue() async throws {
        try await prepare()
        let task = try await createTask()
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("issue-history-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let repository = TaskRepository(fileURL: file)
        try repository.save(tasks.document)
        guard case .loaded(let loaded) = repository.load() else { return XCTFail("應讀到任務紀錄") }
        window.orderOut(nil)
        board.cancelAll()
        controller = nil
        try await prepare(document: loaded)
        XCTAssertTrue(views(NSTextField.self, in: content.gitLab.detailView.handoffs)
            .contains { $0.stringValue == "任務「\(task.name)」" })
    }

    func testRefreshKeepsHandoffRowsInPlaceUntilNavigationIsSafe() async throws {
        try await prepare()
        let task = try await createTask()
        try await reopen()
        try await wait { !self.board.isLoading && self.content.gitLab.canRefresh }
        let detail = content.gitLab.detailView
        let go = try button("前往", in: detail.handoffs)
        let body = try XCTUnwrap(views(GitLabTextView.self, in: detail).first)
        let menu = try menuItem("前往最近的交辦")
        window.setContentSize(NSSize(width: 800, height: 360))
        window.contentView?.layoutSubtreeIfNeeded()
        let clip = detail.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: 30))
        let position = clip.bounds.origin
        let bodyFrame = body.convert(body.bounds, to: detail)
        await probe.holdNext(pane)
        controller.refreshGitLab(nil)
        XCTAssertTrue(content.gitLab.isScopePending)
        try await waitAsync { await self.probe.isSuspended(self.pane) }
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(views(NSButton.self, in: detail.handoffs).first === go)
        XCTAssertFalse(go.isEnabled)
        XCTAssertEqual(clip.bounds.origin, position)
        XCTAssertEqual(body.convert(body.bounds, to: detail), bodyFrame)
        XCTAssertFalse(controller.validateMenuItem(menu))
        if !go.isEnabled { go.performClick(nil) }
        try runMenu(menu.title)
        XCTAssertTrue(content.isShowingGitLab)
        XCTAssertEqual(workspaces.selectedWorkspace?.id, source)
        await probe.releaseAll()
        try await wait { self.controller.validateMenuItem(menu) }

        await probe.holdNext(root)
        workspaces.selectWorkspace(other)
        XCTAssertTrue(content.gitLab.isScopePending)
        try await waitAsync { await self.probe.isSuspended(self.root) }
        XCTAssertTrue(views(NSButton.self, in: detail.handoffs).first === go)
        XCTAssertFalse(go.isEnabled)
        XCTAssertFalse(controller.validateMenuItem(menu))
        board.select(11, byUser: true)
        XCTAssertTrue(detail.handoffs.isHidden, "待定期間換單，清掉原本的交辦紀錄")
        board.select(12, byUser: true)
        XCTAssertFalse(try button("前往", in: detail.handoffs).isEnabled)
        await probe.releaseAll()
        try await wait { self.controller.validateMenuItem(menu) }
        try button("前往", in: detail.handoffs).performClick(nil)
        XCTAssertEqual(workspaces.selectedWorkspace?.id, task.workspaceID)
        XCTAssertTrue(window.firstResponder === engine.createdSessions.last?.view)
    }

    func testMergeSheetAndStagingUseCleanTitle() async throws {
        try await prepare()
        let cases = [
            ("#12 \(title)", "12 \(title)"),
            ("#12 Closes #8", "12 Closes 8"),
            ("#12 Fixes GH-8", "12 Fixes GH 8"),
            ("#12 resolves octo/x#9", "12 resolves octo x 9"),
            ("#12 close https://github.com/octo/x/issues/8", "12 close https github com octo x issues 8"),
            ("#12 implements !8", "12 implements 8"),
            ("#12 @name PROJ-8", "12 name PROJ 8"),
            ("#\u{FE0F}12 @\u{FE0F}name #\u{0301}8\u{2028} 完成", "\u{FE0F}12 \u{FE0F}name \u{0301}8 完成"),
            ("###", ""), ("#\u{FE0F}", ""), ("👩‍💻", ""),
        ]
        for (name, clean) in cases {
            let issueSheet = try await openTask()
            let description = try prompt(in: issueSheet)
            description.string += "\nCloses #8\n" + String(repeating: "內容", count: 1_000)
            description.didChangeText()
            let task = try await createTask(from: issueSheet, name: name)
            git.headBranches[task.worktreePath] = task.branch
            git.commits["HEAD"] = String(repeating: "f", count: 40)
            git.commits["refs/heads/\(task.branch)"] = git.commits["HEAD"]
            git.hasLeftovers = true
            tasks.startReview(task.id)
            controller.mergeSelectedTask(nil)
            try await wait { self.window.attachedSheet != nil }
            let sheet = try XCTUnwrap(window.attachedSheet)
            let editor = try XCTUnwrap(views(NSTextView.self, in: sheet.contentView).first)
            try await wait { !editor.string.isEmpty }
            let expected = clean.isEmpty ? task.branch : clean
            XCTAssertEqual(editor.string, expected)
            XCTAssertTrue(git.calls.contains("commitAll Splex: 合併前收齊 \(expected) 的修改"))
            if name == cases[0].0 {
                try button("取消", in: sheet.contentView).performClick(nil)
                try await wait { self.window.attachedSheet == nil }
                git.existingBranches.remove("dev")
                git.mainStatus = .init(branch: "main", stagedPaths: [], unstagedOrUntrackedPaths: [])
                controller.mergeSelectedTask(nil)
                try await wait { self.window.attachedSheet != nil }
                let picker = try XCTUnwrap(window.attachedSheet)
                views(NSPopUpButton.self, in: picker.contentView).first?.selectItem(withTitle: "main")
                try button("改用這個 branch", in: picker.contentView).performClick(nil)
                try await wait { self.window.attachedSheet != nil && self.window.attachedSheet !== picker }
                let changedSheet = try XCTUnwrap(window.attachedSheet)
                XCTAssertEqual(views(NSTextView.self, in: changedSheet.contentView).first?.string, expected)
                XCTAssertEqual(git.calls.filter { $0 == "commitAll Splex: 合併前收齊 \(expected) 的修改" }.count, 2)
                try button("取消", in: changedSheet.contentView).performClick(nil)
                try await wait { self.window.attachedSheet == nil }
                git.existingBranches.insert("dev")
                tasks.changeBaseBranch(task.id, to: "dev")
                git.mainStatus = .init(branch: "dev", stagedPaths: [], unstagedOrUntrackedPaths: [])
                controller.mergeSelectedTask(nil)
                try await wait { self.window.attachedSheet != nil }
            }
            let finalSheet = try XCTUnwrap(window.attachedSheet)
            let finalEditor = try XCTUnwrap(views(NSTextView.self, in: finalSheet.contentView).first)
            finalEditor.string = "自訂合併訊息"
            try button("合併", in: finalSheet.contentView).performClick(nil)
            try await wait { self.window.attachedSheet == nil && self.tasks.task(task.id) == nil }
            XCTAssertEqual(git.calls.last(where: { $0.hasPrefix("commit ") }), "commit 自訂合併訊息")
            try await reopen()
        }
        XCTAssertEqual(transport.postCount("/repos/octo/demo/issues/12/comments"), 0)
    }

    func testMenuEntryInvalidURLsAndClosedIssue() async throws {
        try await prepare(closed: true)
        let item = try menuItem("開任務…")
        XCTAssertEqual(item.keyEquivalent, "")
        XCTAssertEqual(try menuItem("前往最近的交辦").keyEquivalent, "")
        XCTAssertTrue(controller.validateMenuItem(item))
        try runMenu(item.title)
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertTrue(labels(sheet).contains("demo#12 · 小明 開的 · 已關閉"))
        try button("取消", in: sheet.contentView).performClick(nil)
        try await wait { self.window.attachedSheet == nil }
        for url in ["", "javascript:alert(1)", issueURL + String(repeating: "a", count: 2_000)] {
            serve(title: title, closed: true, invalidURL: url)
            board.refresh()
            try await wait { self.content.gitLab.selectedItem?.webURL == url }
            let open = try button("開任務…", in: content.gitLab.detailView)
            XCTAssertFalse(open.isEnabled)
            XCTAssertEqual(open.toolTip, "這張單沒有可用的網址")
            XCTAssertFalse(controller.validateMenuItem(item))
            try runMenu(item.title)
            XCTAssertNil(window.attachedSheet)
        }
        controller.toggleGitLab(nil)
        XCTAssertFalse(controller.validateMenuItem(item))
    }

    func testPendingSelectionAndOtherSheetBlockIssueEntry() async throws {
        try await prepare()
        let item = try menuItem("開任務…")
        let detail = content.gitLab.detailView
        let action = try button("開任務…", in: detail)
        window.recalculateKeyViewLoop()
        let table = content.gitLab.listView.table
        var nextKeyView = table.nextKeyView
        for _ in 0..<80 where nextKeyView !== action { nextKeyView = nextKeyView?.nextKeyView }
        XCTAssertTrue(nextKeyView === action)
        let otherSheet = NSPanel()
        window.beginSheet(otherSheet, completionHandler: nil)
        try runMenu(item.title)
        XCTAssertTrue(window.attachedSheet === otherSheet)
        window.attachedSheet.map(window.endSheet)
        await probe.holdNext(root)
        workspaces.selectWorkspace(other)
        try await waitAsync { await self.probe.isSuspended(self.root) }
        XCTAssertNil(content.gitLab.selectedItem)
        XCTAssertFalse(action.isEnabled)
        XCTAssertFalse(controller.validateMenuItem(item))
        try runMenu(item.title)
        XCTAssertNil(window.attachedSheet)
        await probe.releaseAll()
        try await wait { self.content.gitLab.selectedItem?.id == 12 }

        let search = content.gitLab.listView.searchField
        search.stringValue = "找不到的單據"
        search.sendAction(search.action, to: search.target)
        XCTAssertNil(content.gitLab.selectedItem)
        XCTAssertFalse(controller.validateMenuItem(item))
        try runMenu(item.title)
        XCTAssertNil(window.attachedSheet)
        search.stringValue = ""
        search.sendAction(search.action, to: search.target)

        let target = IssueCommentTarget(item: try XCTUnwrap(content.gitLab.selectedItem))
        controller.toggleGitLab(nil)
        await controller.revealIssueComment(target)
        let sheet = try await openTask()
        await probe.set(.url("https://github.com/octo/other.git"), for: root)
        try button("建立", in: sheet.contentView).performClick(nil)
        try await wait { self.labels(sheet).contains("這個 repository 不是 octo/demo，不能用來處理這張單。") }
        XCTAssertTrue(git.worktrees.isEmpty)
        try button("取消", in: sheet.contentView).performClick(nil)
        try await wait { self.window.attachedSheet == nil }

        controller.newTask(nil)
        let manual = try XCTUnwrap(window.attachedSheet)
        XCTAssertFalse(content.isShowingGitLab)
        XCTAssertEqual(try nameField(in: manual).stringValue, "")
        XCTAssertEqual(try prompt(in: manual).enclosingScrollView!.frame.height, 120, accuracy: 0.5)
        XCTAssertFalse(labels(manual).contains("單據："))
        XCTAssertTrue((manual.firstResponder as? NSTextView)?.delegate === (try nameField(in: manual)))
        let before = await probe.queryCount(root)
        let editor = try prompt(in: manual)
        editor.string = "從快捷鍵建立"
        editor.didChangeText()
        let gate = git.holdAddWorktree()
        defer { gate.release() }
        let submission = Task { try await createTask(from: manual, name: "From shortcut") }
        try await wait { gate.isWaiting }
        XCTAssertTrue(try draftControls(in: manual).allSatisfy(\.isEnabled))
        XCTAssertTrue(editor.isEditable)
        XCTAssertTrue(views(NSTextView.self, in: manual.contentView)
            .first { $0.identifier?.rawValue == "acceptanceCriteria" }?.isEditable == true)
        gate.release()
        let task = try await submission.value
        XCTAssertNil(task.issueURL)
        let after = await probe.queryCount(root)
        XCTAssertEqual(after, before)
    }

    func testOffscreenLayoutAndScreenshots() async throws {
        try await prepare()
        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            window.appearance = NSAppearance(named: appearance)
            let sheet = try await openTask()
            sheet.appearance = window.appearance
            try screenshot(try XCTUnwrap(sheet.contentView), name: "issue-task-sheet-\(name)", background: .windowBackgroundColor)
            try button("取消", in: sheet.contentView).performClick(nil)
            try await wait { self.window.attachedSheet == nil }
        }

        _ = try await createTask()
        try await reopen()
        let sheet = try await openTask(waitForCreate: false)
        _ = try await createTask(from: sheet, name: "#12 " + String(repeating: "確認登入失敗與工作階段恢復的紀錄", count: 5) + " B")
        try await reopen()
        content.gitLab.selectFilter(.all)
        try await wait { !self.board.isLoading && self.board.projectState.snapshot != nil }
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first)
        let root = try XCTUnwrap(window.contentView)
        let detail = content.gitLab.detailView
        let actions = try ["開任務…", "拷貝成 prompt", "在瀏覽器開啟", "拷貝連結"].map { try button($0, in: detail) }

        sidebar.isCollapsed = false
        window.setContentSize(NSSize(width: 1180, height: 720))
        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            window.appearance = NSAppearance(named: appearance)
            root.layoutSubtreeIfNeeded()
            content.gitLab.splitView.setPosition(340, ofDividerAt: 0)
            root.layoutSubtreeIfNeeded()
            let baseline = actions[0].frame.minY + actions[0].firstBaselineOffsetFromTop
            for action in actions.dropFirst() {
                XCTAssertEqual(action.frame.minY + action.firstBaselineOffsetFromTop, baseline, accuracy: 0.5)
            }
            try screenshot(root, name: "issue-task-detail-\(name)")
        }
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(NSSize(width: 640, height: 360))
        for collapsed in [true, false] {
            sidebar.isCollapsed = collapsed
            root.layoutSubtreeIfNeeded()
            if collapsed { content.gitLab.splitView.setPosition(content.gitLab.splitView.bounds.width - 321, ofDividerAt: 0) }
            root.layoutSubtreeIfNeeded()
            let row = try XCTUnwrap(actions.first?.superview)
            XCTAssertGreaterThan(actions.last!.frame.minY, actions.first!.frame.minY, "窄欄時動作按鈕換行")
            for action in actions {
                XCTAssertLessThanOrEqual(action.frame.maxX, row.bounds.maxX + 0.5)
                XCTAssertEqual(action.frame.width, action.fittingSize.width, accuracy: 0.5)
            }
            for (index, action) in actions.enumerated() {
                XCTAssertFalse(actions.dropFirst(index + 1).contains { action.frame.intersects($0.frame) })
            }
            try screenshot(root, name: collapsed ? "issue-task-detail-min-dark" : "issue-task-detail-min-sidebar-dark")
        }


    }

    private func screenshot(_ view: NSView, name: String, background: NSColor? = nil) throws {
        guard let folder = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"], !folder.isEmpty else { return }
        view.layoutSubtreeIfNeeded()
        let size = view.bounds.size
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(2 * size.width), pixelsHigh: Int(2 * size.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        view.displayIfNeeded()
        view.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: bitmap) }
        var image = bitmap
        if let background {
            // 離屏只擷取表單的內容，補上原生視窗底色才看得到淺色文字與按鈕輪廓。
            let capture = try XCTUnwrap(bitmap.cgImage)
            let canvas = try XCTUnwrap(CGContext(data: nil, width: capture.width, height: capture.height,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let rect = CGRect(x: 0, y: 0, width: capture.width, height: capture.height)
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                canvas.setFillColor(background.resolvedSRGB.cgColor)
                canvas.fill(rect)
                canvas.draw(capture, in: rect)
            }
            image = NSBitmapImageRep(cgImage: try XCTUnwrap(canvas.makeImage()))
            image.size = size
        }
        let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"), options: .atomic)
    }

    private func reopen() async throws {
        workspaces.selectWorkspace(source)
        if !content.isShowingGitLab { controller.toggleGitLab(nil) }
        try await wait { self.content.gitLab.selectedItem?.id == 12 }
    }

    private func createTask(from sheet: NSWindow? = nil, name: String? = nil) async throws -> TaskModel {
        let sheet = if let sheet { sheet } else { try await openTask() }
        if let name {
            let field = try nameField(in: sheet)
            field.stringValue = name
            (field.delegate as? NSTextFieldDelegate)?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        return try await submit(sheet)
    }

    private func submit(_ sheet: NSWindow) async throws -> TaskModel {
        let create = try button("建立", in: sheet.contentView)
        let count = tasks.tasks.count
        try await wait { create.isEnabled }
        create.performClick(nil)
        try await wait { self.window.attachedSheet == nil && self.tasks.tasks.count == count + 1 }
        return try XCTUnwrap(tasks.tasks.last)
    }

    private func openTask(waitForCreate: Bool = true) async throws -> NSWindow {
        let open = try button("開任務…", in: content.gitLab.detailView)
        XCTAssertTrue(open.isEnabled)
        // 離屏視窗沒有 key window，從按鈕的 responder chain 送出同一個動作。
        let action = try XCTUnwrap(open.action)
        var responder: NSResponder? = open
        while let current = responder, !current.responds(to: action) { responder = current.nextResponder }
        XCTAssertTrue(responder === controller)
        XCTAssertTrue(NSApp.sendAction(action, to: responder, from: open))
        let sheet = try XCTUnwrap(window.attachedSheet)
        if waitForCreate {
            let create = try button("建立", in: sheet.contentView)
            try await wait { create.isEnabled }
        }
        return sheet
    }

    private func nameField(in sheet: NSWindow) throws -> NSTextField {
        try XCTUnwrap(views(NSTextField.self, in: sheet.contentView).first { $0.placeholderString == "任務名稱" })
    }

    private func prompt(in sheet: NSWindow) throws -> NSTextView {
        try XCTUnwrap(views(NSScrollView.self, in: sheet.contentView).compactMap { $0.documentView as? NSTextView }
            .first { $0.identifier?.rawValue != "acceptanceCriteria" })
    }

    private func labels(_ sheet: NSWindow) -> [String] {
        views(NSTextField.self, in: sheet.contentView).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func button(_ title: String, in root: NSView?) throws -> NSButton {
        try XCTUnwrap(views(NSButton.self, in: root).first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }, title)
    }

    private func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return [view as? T].compactMap { $0 } + view.subviews.flatMap { views(type, in: $0) }
    }

    private func menuItem(_ title: String) throws -> NSMenuItem {
        let view = MainMenu.make().items.first { $0.title == "顯示方式" }?.submenu
        let issue = view?.items.first { $0.title == "我的單" }?.submenu
        return try XCTUnwrap(issue?.items.first { $0.title == title })
    }

    private func runMenu(_ title: String) throws {
        let item = try menuItem(title)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: controller, from: item))
    }

    private func event(
        _ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
    }

    private func wait(_ condition: () -> Bool, line: UInt = #line) async throws {
        try await waitAsync({ condition() }, line: line)
    }

    private func waitAsync(_ condition: () async -> Bool, line: UInt = #line) async throws {
        for _ in 0..<800 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("等待畫面或假查詢逾時", line: line)
        throw CocoaError(.userCancelled)
    }
}

private final class IssueTaskFocusView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

actor ControlledIssueOrigin: IssueLocationProbing {
    private var origins: [String: OriginLookup] = [:]
    private var counts: [String: Int] = [:]
    private var holds: Set<String> = []
    private var pending: [String: CheckedContinuation<Void, Never>] = [:]

    func set(_ origin: OriginLookup, for directory: String) { origins[directory] = origin }
    func holdNext(_ directory: String) { holds.insert(directory) }
    func isSuspended(_ directory: String) -> Bool { pending[directory] != nil }
    func queryCount(_ directory: String) -> Int { counts[directory, default: 0] }

    func releaseAll() {
        let suspended = pending
        pending.removeAll()
        suspended.values.forEach { $0.resume() }
    }

    func origin(of directory: String) async -> OriginLookup {
        let result = origins[directory] ?? .notRepository
        counts[directory, default: 0] += 1
        if holds.remove(directory) != nil {
            await withCheckedContinuation { pending[directory] = $0 }
        }
        return result
    }

    func sshHostname(for host: String) async -> String? { nil }
}

extension IssueTaskWindowTests {
    func testDetailOffersTheBotHandoffEntry() async throws {
        try await prepare()
        let action = try button("交給 Bot", in: content.gitLab.detailView)
        XCTAssertTrue(action.isEnabled)
        XCTAssertEqual(action.accessibilityLabel(), "交給 Bot")
    }
}
