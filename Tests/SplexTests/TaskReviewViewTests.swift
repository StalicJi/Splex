import AppKit
import XCTest
@testable import Splex

/// 審閱畫面：摘要列、與 Git 歷史互斥、終端機隱藏但不 resize、⌘R 與 Esc。使用假 git 與假終端機引擎。
@MainActor
final class TaskReviewViewTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private let git = FakeTaskGit()
    private var controller: MainWindowController?
    private var tasks: TaskManager!
    private var workspaces: WorkspaceManager!
    private var fixture: ClaudeHomeFixture?
    private var appWorkspaceID: WorkspaceID!
    /// `makeClaudeTask` 建立的 Manager 讀這個值當作 Splex 是否在前景。
    private var isAppActive = true

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        fixture?.remove()
        try await super.tearDown()
    }

    /// `lastCheck`：任務上一次的檢查結果；檢查用的指紋讀 `git`（假的）。
    private func makeController(
        state: TaskState = .reviewing, lastCheck: TaskCheckRun? = nil, terminalEngine: TerminalEngine? = nil
    ) throws -> (MainWindowController, NSWindow, TaskModel) {
        let workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: terminalEngine ?? engine), autosaver: nil,
            directoryExists: { $0 == "/work/app.worktrees/fix-login" }, locateConversation: { _ in nil })
        let workspaceID = try workspaces.createWorkspace(
            name: "Fix Login", workingDirectory: "/work/app.worktrees/fix-login", linkToProject: false)
        var task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: "/work/app.worktrees/fix-login", workspaceID: workspaceID, state: state, createdAt: Date())
        task.lastCheck = lastCheck
        tasks = TaskManager(workspaces: workspaces, git: git, document: TaskDocument(tasks: [task]), save: { _ in })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: tasks, git: git, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        self.workspaces = workspaces
        return (controller, try XCTUnwrap(controller.window), task)
    }

    private static let claudePid: Int32 = 4242

    /// 「App」與任務「Fix Login」兩個 Workspace，選取任務那個；任務窗格跑的是 claude（pid 4242），
    /// claude 的狀態讀暫存家目錄（`ClaudeHomeFixture`）。回傳任務與 claude 窗格的 Session。
    private func makeClaudeTask(state: TaskState) throws -> (MainWindowController, NSWindow, TaskModel, SessionID) {
        let fixture = try ClaudeHomeFixture()
        self.fixture = fixture
        let workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { ["/work/app", "/work/app.worktrees/fix-login"].contains($0) },
            isAppActive: { [unowned self] in self.isAppActive }, locateConversation: { _ in nil })
        self.workspaces = workspaces
        appWorkspaceID = try workspaces.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let workspaceID = try workspaces.createWorkspace(
            name: "Fix Login", workingDirectory: "/work/app.worktrees/fix-login", linkToProject: false)
        let claude = try activeSession(in: workspaceID)
        let session = try XCTUnwrap(workspaces.liveSession(claude) as? FakeTerminalSession)
        session.codingAgent = .claude
        session.foregroundProcessID = Self.claudePid

        let task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: "/work/app.worktrees/fix-login", workspaceID: workspaceID, state: state, createdAt: Date())
        tasks = TaskManager(workspaces: workspaces, git: git, document: TaskDocument(tasks: [task]), save: { _ in })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: workspaces,
            agentSources: AgentSources(
                usage: AgentUsageHomeFixture.empty,
                activity: AgentActivitySource(home: fixture.home)),
            tasks: tasks,
            logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        return (controller, try XCTUnwrap(controller.window), task, claude)
    }

    private func activeSession(in workspaceID: WorkspaceID) throws -> SessionID {
        let tab = try XCTUnwrap(workspaces.workspace(workspaceID)?.selectedTab)
        return try XCTUnwrap(tab.paneSessions[tab.activePaneID])
    }

    private func registerClaude(status: String, waitingFor: String? = nil) throws {
        let fixture = try XCTUnwrap(fixture)
        try fixture.register(pid: Self.claudePid, sessionId: "s1", status: status, waitingFor: waitingFor)
        try fixture.appendTranscript(sessionId: "s1", [])
    }

    /// 讀一次 claude 狀態並等它讀完；用獨立的 `AgentMonitor`，不必等主視窗每秒一次的定時讀取。
    private func refresh(_ monitor: AgentMonitor) {
        var isDone = false
        monitor.refresh { isDone = true }
        waitUntil("讀完 claude 狀態") { isDone }
    }

    private func setReview(files: Int, insertions: Int, deletions: Int, ahead: Int) {
        git.review = TaskReview(
            mergeBase: String(repeating: "a", count: 40),
            changes: (0..<files).map { GitFileChange(status: .modified, path: "f\($0).txt", oldPath: nil) },
            insertions: insertions, deletions: deletions, baseAheadCount: ahead)
    }

    func testSummaryShowsCountsAndBaseAhead() throws {
        setReview(files: 12, insertions: 340, deletions: 58, ahead: 3)
        let (_, window, _) = try makeController()

        waitUntil("摘要列顯示數量") {
            self.texts(in: window).contains("修改 12 個檔案  +340 −58  ·  main 已前進 3 個 commit")
        }

        setReview(files: 1, insertions: 2, deletions: 0, ahead: 0)
        try button("重新整理", in: window).performClick(nil)
        waitUntil("基底沒有前進時不顯示那一段") { self.texts(in: window).contains("修改 1 個檔案  +2 −0") }
    }

    func testReviewPaletteInBothScopesAndAppearances() throws {
        git.review = TaskReview(mergeBase: String(repeating: "a", count: 40),
                                changes: [GitFileChange(status: .modified, path: "Login.swift", oldPath: nil)],
                                insertions: 1, deletions: 1, baseAheadCount: 0)
        git.diff = GitDiff(lines: [
            GitDiffLine(kind: .hunkHeader, text: "@@ -1,2 +1,2 @@"),
            GitDiffLine(kind: .deletion, text: "-let n = 2"),
            GitDiffLine(kind: .addition, text: "+let n = 3"),
            GitDiffLine(kind: .context, text: " print(n)"),
        ], isBinary: false, isTruncated: false)
        let savedScope = UserDefaults.standard.object(forKey: "SplexGitChangesScope")
        defer { UserDefaults.standard.set(savedScope, forKey: "SplexGitChangesScope") }
        let (_, window, _) = try makeController()
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1320, height: 720))
        let root = try XCTUnwrap(window.contentView?.superview)
        let review = try XCTUnwrap(descendants(of: NSView.self, in: root)
            .first { $0.identifier?.rawValue == "TaskReview" && !$0.isHiddenOrHasHiddenAncestor })
        let header = try XCTUnwrap((review.subviews.first as? NSStackView)?.arrangedSubviews.first)
        let brief = try XCTUnwrap(descendants(of: TaskBriefPanel.self, in: review).first)
        let outline = try XCTUnwrap(descendants(of: NSOutlineView.self, in: review).first)
        let search = try XCTUnwrap(descendants(of: NSSearchField.self, in: review).first)
        let allChanges = try XCTUnwrap(descendants(of: NSScrollView.self, in: review)
            .first { $0.accessibilityLabel() == "全部變更" })
        waitUntil("審閱已讀出檔案") { self.texts(in: window).contains("修改 1 個檔案  +1 −1") }

        for (suffix, name) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            window.appearance = appearance
            for scope in [GitChangesPane.Scope.singleFile, .all] {
                let scopeButton = try XCTUnwrap(descendants(of: NSButton.self, in: header)
                    .first { $0.identifier?.rawValue == "changesScope.\(scope.rawValue)" })
                scopeButton.performClick(nil)
                let diff = try XCTUnwrap(descendants(of: GitDiffView.self, in: review)
                    .first { !$0.isHiddenOrHasHiddenAncestor })
                let scroll = try XCTUnwrap(descendants(of: NSScrollView.self, in: diff).first)
                let table = try XCTUnwrap(scroll.documentView as? NSTableView)
                waitUntil("審閱 diff 已載入") { table.numberOfRows > 0 }
                settle(window)

                let scene = "task-review-\(scope.rawValue)-\(suffix)"
                let bitmap = try capturePaletteScreenshot(of: root, named: scene, in: self)
                let dark = name == .darkAqua
                appearance.performAsCurrentDrawingAppearance {
                    let panel = dark ? NSColor(srgbRed: 20/255, green: 20/255, blue: 20/255, alpha: 1)
                        : NSColor.textBackgroundColor.resolvedSRGB
                    XCTAssertEqual(table.backgroundColor.resolvedSRGB, panel, "\(scene) diff 表格")
                    XCTAssertEqual(scroll.backgroundColor.resolvedSRGB, panel, "\(scene) diff 捲動區")
                    if scope == .singleFile {
                        let list = dark ? panel : NSColor.controlBackgroundColor.resolvedSRGB
                        XCTAssertEqual(outline.backgroundColor.resolvedSRGB, list, "\(scene) 逐檔清單")
                    } else {
                        XCTAssertEqual(allChanges.backgroundColor.resolvedSRGB, panel, "\(scene) 全部變更")
                    }
                }

                let surround: [UInt] = dark ? [10, 10, 10] : [243, 245, 248]
                func check(_ point: NSPoint, in view: NSView, _ expected: [UInt], _ label: String) {
                    let point = view.convert(point, to: root)
                    let x = Int(point.x * CGFloat(bitmap.pixelsWide) / root.bounds.width)
                    let y = Int((root.bounds.height - point.y) * CGFloat(bitmap.pixelsHigh) / root.bounds.height)
                    guard (0..<bitmap.pixelsWide).contains(x), (0..<bitmap.pixelsHigh).contains(y) else {
                        XCTFail("\(scene) \(label) 取樣點超出視窗")
                        return
                    }
                    var channels = [UInt](repeating: 0, count: bitmap.samplesPerPixel)
                    bitmap.getPixel(&channels, atX: x, y: y)
                    for (value, target) in zip(channels, expected) {
                        XCTAssertEqual(Double(value), Double(target), accuracy: 2, "\(scene) \(label)")
                    }
                }
                check(NSPoint(x: 4, y: header.bounds.midY), in: header, surround, "摘要列")
                check(NSPoint(x: brief.bounds.midX, y: brief.bounds.height - 12), in: brief, surround, "簡報面板")
                if scope == .singleFile {
                    check(NSPoint(x: -3, y: search.bounds.midY), in: search, surround, "搜尋欄外圍")
                    check(NSPoint(x: 60, y: outline.bounds.height - 20), in: outline,
                          dark ? [20, 20, 20] : [255, 255, 255], "檔案清單像素")
                }
            }
        }
    }

    /// 生命週期動作只在任務列；審閱摘要列只負責內容（貼到 {agent}、重新整理）。
    func testReviewShowsEachTaskActionExactlyOnce() throws {
        let (_, window, _) = try makeController()
        let bar = try XCTUnwrap(descendants(of: TaskBarView.self, in: window.contentView).first)
        let review = try XCTUnwrap(descendants(of: NSView.self, in: window.contentView)
            .first { $0.identifier?.rawValue == "TaskReview" && !$0.isHiddenOrHasHiddenAncestor })

        for title in ["繼續修改", "合併…"] {
            let matches = visibleButtons(in: window.contentView).filter { $0.title == title }
            XCTAssertEqual(matches.count, 1, "「\(title)」只出現一次")
            XCTAssertTrue(matches.allSatisfy { $0.isDescendant(of: bar) }, "「\(title)」在任務列")
        }
        let reviewTitles = visibleButtons(in: review).map(\.title)
        for title in ["繼續修改", "合併…", "丟棄任務…"] {
            XCTAssertFalse(reviewTitles.contains(title), "審閱畫面沒有「\(title)」：\(reviewTitles)")
        }
        XCTAssertTrue(reviewTitles.contains("貼到 claude") && reviewTitles.contains("重新整理"), "\(reviewTitles)")
    }

    func testReviewHidesTerminalsWithoutResizing() throws {
        let (_, window, task) = try makeController(state: .working)
        window.contentView?.layoutSubtreeIfNeeded()
        let terminalArea = try XCTUnwrap(descendants(of: TerminalAreaView.self, in: window.contentView).first)
        let frame = terminalArea.frame

        // 工具列項目裡是 Tab 列加搜尋列，Tab 列本身在裡面。
        let tabsItemView = window.toolbar?.flattenedItems.first { $0.itemIdentifier == MainWindowController.tabsToolbarItem }?.view
        let tabStrip = try XCTUnwrap(descendants(of: TabStripView.self, in: tabsItemView).first)
        XCTAssertFalse(tabStrip.isHidden)

        tasks.startReview(task.id)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(terminalArea.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(terminalArea.frame, frame, "隱藏不改變終端機大小")
        XCTAssertFalse(engine.createdSessions.contains { $0.isClosed }, "claude 繼續在背景執行")
        XCTAssertTrue(tabStrip.isHidden, "審閱時標題列的 Tab 跟著終端機隱藏")

        tasks.resumeWork(task.id)
        XCTAssertFalse(terminalArea.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(tabStrip.isHidden)
    }

    func testReviewAndGitHistoryAreExclusive() throws {
        let (controller, window, task) = try makeController()

        controller.toggleGitHistory(nil)
        XCTAssertTrue(controller.isShowingGitHistory)
        XCTAssertEqual(tasks.task(task.id)?.state, .working, "開 Git 歷史時審閱回到進行中")

        let bar = try XCTUnwrap(descendants(of: TaskBarView.self, in: window.contentView).first)
        try button("審閱變更", in: bar).performClick(nil)
        XCTAssertFalse(controller.isShowingGitHistory, "審閱時關掉 Git 歷史")
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
    }

    func testRefreshAndEscape() throws {
        let (_, window, task) = try makeController()
        waitUntil("第一次讀取") { self.git.callNames().filter { $0 == "review" }.count == 1 }
        let review = try XCTUnwrap(descendants(of: NSView.self, in: window.contentView)
            .first { $0.identifier?.rawValue == "TaskReview" })

        let refresh = try button("重新整理", in: window)
        XCTAssertEqual(refresh.keyEquivalent, "r")
        XCTAssertEqual(refresh.keyEquivalentModifierMask, .command)
        refresh.performClick(nil)
        waitUntil("再讀一次") { self.git.callNames().filter { $0 == "review" }.count == 2 }

        review.cancelOperation(nil)
        XCTAssertEqual(tasks.task(task.id)?.state, .working, "Esc 等同繼續修改")
    }

    func testEmptyReviewShowsMessage() throws {
        setReview(files: 0, insertions: 0, deletions: 0, ahead: 0)
        let (_, window, _) = try makeController()

        waitUntil("沒有修改時顯示說明") { self.texts(in: window).contains("這個任務還沒有修改。") }
    }

    // MARK: - 審閱蓋住終端機

    func testPromptJumpUsesActiveSessionAndRespectsAvailabilityAndReview() throws {
        let (controller, _, task) = try makeController(state: .working, terminalEngine: RecordingTerminalEngine())
        let firstID = try activeSession(in: task.workspaceID)
        let first = try XCTUnwrap(workspaces.liveSession(firstID) as? RecordingTerminalSession)
        let firstPane = try XCTUnwrap(workspaces.selectedWorkspace?.selectedTab?.activePaneID)
        let secondID = try XCTUnwrap(workspaces.split(firstPane, placement: .right, in: task.workspaceID))
        let active = try XCTUnwrap(workspaces.liveSession(secondID) as? RecordingTerminalSession)
        XCTAssertEqual(try activeSession(in: task.workspaceID), secondID)
        let previous = menuItem(#selector(MainWindowController.jumpToPreviousPrompt(_:)))
        let next = menuItem(#selector(MainWindowController.jumpToNextPrompt(_:)))

        XCTAssertTrue(controller.validateMenuItem(previous))
        XCTAssertTrue(controller.validateMenuItem(next))
        controller.jumpToPreviousPrompt(nil)
        controller.jumpToNextPrompt(nil)
        XCTAssertEqual(active.commands.count, 2)
        guard case .previousPrompt? = active.commands.first, case .nextPrompt? = active.commands.last else {
            return XCTFail("應依序收到上一個、下一個提示列指令")
        }
        XCTAssertTrue(first.commands.isEmpty)

        active.commandsEnabled = false
        XCTAssertFalse(controller.validateMenuItem(previous))
        XCTAssertFalse(controller.validateMenuItem(next))
        controller.jumpToPreviousPrompt(nil)
        controller.jumpToNextPrompt(nil)
        XCTAssertEqual(active.commands.count, 2)

        active.commandsEnabled = true
        tasks.startReview(task.id)
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
        XCTAssertFalse(controller.validateMenuItem(previous))
        XCTAssertFalse(controller.validateMenuItem(next))
        controller.jumpToPreviousPrompt(nil)
        controller.jumpToNextPrompt(nil)
        XCTAssertEqual(active.commands.count, 2)
        XCTAssertTrue(first.commands.isEmpty)
    }

    func testTerminalCommandsAreDisabledWhileReviewing() throws {
        let (controller, _, task) = try makeController()
        let tabBefore = try XCTUnwrap(workspaces.workspace(task.workspaceID)?.selectedTab)
        let sessionsBefore = engine.createdSessions.count

        for action in MainWindowController.terminalActions {
            XCTAssertFalse(controller.validateMenuItem(menuItem(action)), "審閱中停用 \(action)")
        }
        controller.closePane(nil)
        controller.splitRight(nil)

        let tabAfter = try XCTUnwrap(workspaces.workspace(task.workspaceID)?.selectedTab)
        XCTAssertEqual(tabAfter.layout.paneIDs, tabBefore.layout.paneIDs, "直接呼叫 action 也不分割、不關窗格")
        XCTAssertEqual(engine.createdSessions.count, sessionsBefore, "不開新的終端機")
        XCTAssertTrue(engine.createdSessions.allSatisfy { !$0.isClosed }, "終端機都還在")

        tasks.resumeWork(task.id)
        XCTAssertTrue(controller.validateMenuItem(menuItem(#selector(MainWindowController.closePane(_:)))))
    }

    /// ⌃1～9 切換 Tab 走 `NumberKeyShortcut`，不經過選單；審閱中一樣擋下。⌘1～9 切換 Workspace 不受影響。
    func testControlDigitDoesNotSwitchTabWhileReviewing() throws {
        let (controller, window, task, _) = try makeClaudeTask(state: .reviewing)
        let firstTab = try XCTUnwrap(workspaces.workspace(task.workspaceID)?.selectedTabID)
        workspaces.newTab(in: task.workspaceID)
        let secondTab = try XCTUnwrap(workspaces.workspace(task.workspaceID)?.selectedTabID)
        workspaces.selectTab(firstTab, in: task.workspaceID)
        let tabItem = menuItem(#selector(MainWindowController.selectTabByNumber(_:)))
        tabItem.tag = 2
        let savedMenu = NSApp.mainMenu
        NSApp.mainMenu = nil
        defer { NSApp.mainMenu = savedMenu }

        XCTAssertFalse(controller.validateMenuItem(tabItem), "審閱中停用切換 Tab")
        try sendDigit(2, modifier: .control, to: window)
        XCTAssertEqual(workspaces.workspace(task.workspaceID)?.selectedTabID, firstTab, "審閱中 ⌃2 不切換 Tab")

        tasks.resumeWork(task.id)
        XCTAssertTrue(controller.validateMenuItem(tabItem))
        try sendDigit(2, modifier: .control, to: window)
        XCTAssertEqual(workspaces.workspace(task.workspaceID)?.selectedTabID, secondTab, "離開審閱後 ⌃2 照常切換")

        tasks.startReview(task.id)
        try sendDigit(1, modifier: .command, to: window)
        XCTAssertEqual(workspaces.selectedWorkspace?.id, appWorkspaceID, "審閱中 ⌘1 仍可切換 Workspace")
    }

    func testCoveredTerminalNeverBecomesFirstResponder() throws {
        engine.makeFocusView = { FocusableView() }
        let (controller, window, task) = try makeController(state: .working)
        let content = try contentController(of: window)
        let session = try XCTUnwrap(engine.createdSessions.last)
        content.focusActiveTerminal(force: true)
        XCTAssertTrue(window.firstResponder === session.focusView, "前提：終端機有焦點")

        tasks.startReview(task.id)
        XCTAssertFalse(isInTerminal(window.firstResponder), "開始審閱時焦點離開終端機")
        let review = try XCTUnwrap(descendants(of: NSView.self, in: window.contentView)
            .first { $0.identifier?.rawValue == "TaskReview" })
        XCTAssertTrue(window.makeFirstResponder(review))
        content.focusActiveTerminal(force: true)
        XCTAssertFalse(isInTerminal(window.firstResponder), "審閱中不把焦點交給終端機")

        tasks.resumeWork(task.id)
        content.focusActiveTerminal(force: true)
        XCTAssertTrue(window.firstResponder === session.focusView, "離開審閱後焦點回到終端機")

        controller.toggleGitHistory(nil)
        XCTAssertTrue(controller.isShowingGitHistory)
        XCTAssertFalse(isInTerminal(window.firstResponder), "開 Git 歷史時焦點離開終端機")
        content.focusActiveTerminal(force: true)
        XCTAssertFalse(isInTerminal(window.firstResponder), "Git 歷史開著時不把焦點交給終端機")
    }

    /// commit 清單收起時 Git 歷史沒有東西接焦點，焦點也不能留在被蓋住的終端機上。
    func testOpeningGitHistoryWithCollapsedLogMovesFocusOffTerminal() throws {
        let key = "SplexGitLogCollapsed"
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.set(true, forKey: key)
        engine.makeFocusView = { FocusableView() }
        let (controller, window, _) = try makeController(state: .working)
        let session = try XCTUnwrap(engine.createdSessions.last)
        try contentController(of: window).focusActiveTerminal(force: true)
        XCTAssertTrue(window.firstResponder === session.focusView, "前提：終端機有焦點")

        controller.toggleGitHistory(nil)

        XCTAssertTrue(controller.isShowingGitHistory)
        XCTAssertFalse(isInTerminal(window.firstResponder), "焦點不留在被蓋住的終端機")
    }

    func testAgentAlertWhileReviewingSameTaskIsRaised() throws {
        let (_, _, task, _) = try makeClaudeTask(state: .reviewing)
        let monitor = AgentMonitor(
            manager: workspaces, activitySource: AgentActivitySource(home: try XCTUnwrap(fixture).home))
        XCTAssertEqual(workspaces.selectedWorkspace?.id, task.workspaceID, "前提：審閱中的任務被選取")

        try registerClaude(status: "busy")
        refresh(monitor)
        try registerClaude(status: "waiting", waitingFor: "permission prompt")
        refresh(monitor)

        XCTAssertEqual(workspaces.attentionCount, 1, "審閱蓋住 claude 窗格，等你授權的提示照常進來")
    }

    /// 進入審閱只算看到，回答完成要等使用者在 claude 窗格輸入才清（The Answered Rule）。
    func testStartingReviewKeepsAnsweredNotice() throws {
        let (_, window, task, claude) = try makeClaudeTask(state: .working)
        workspaces.newTab(in: task.workspaceID)
        let other = try activeSession(in: task.workspaceID)
        XCTAssertNotEqual(other, claude)
        // 在背景時提出兩則提示，作用中的窗格才不會被當成正在看。
        isAppActive = false
        XCTAssertTrue(workspaces.raiseAgentAlert(.answered("好了", at: Date()), for: claude))
        XCTAssertTrue(workspaces.raiseAgentAlert(.waiting("等你授權"), for: other))
        isAppActive = true

        let bar = try XCTUnwrap(descendants(of: TaskBarView.self, in: window.contentView).first)
        try button("審閱變更", in: bar).performClick(nil)

        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
        XCTAssertEqual(Set(workspaces.attentionNotices.map(\.sessionID)), [claude, other], "回答完成與等你授權都保留")
    }

    func testSwitchingBackToReviewingWorkspaceKeepsItsNotice() throws {
        let (_, _, task, claude) = try makeClaudeTask(state: .reviewing)
        workspaces.selectWorkspace(appWorkspaceID)
        XCTAssertTrue(workspaces.raiseAgentAlert(.waiting("等你授權"), for: claude))

        workspaces.selectWorkspace(task.workspaceID)

        XCTAssertEqual(workspaces.attentionCount, 1, "切回來時 claude 窗格仍被審閱蓋住，不算看過")
    }

    /// 從審閱直接切到 Git 歷史，終端機一直被蓋著，claude 的提示不能在切換途中被當成看過。
    func testOpeningGitHistoryFromReviewKeepsNotice() throws {
        let (controller, _, task, claude) = try makeClaudeTask(state: .reviewing)
        XCTAssertTrue(workspaces.raiseAgentAlert(.waiting("等你授權"), for: claude))

        controller.toggleGitHistory(nil)

        XCTAssertTrue(controller.isShowingGitHistory)
        XCTAssertEqual(tasks.task(task.id)?.state, .working)
        XCTAssertEqual(workspaces.attentionCount, 1)
    }

    // MARK: - 簡報面板

    func testBriefPanelCollapsesFromMenu() throws {
        let (controller, window, _) = try makeController()
        let toggle = #selector(MainWindowController.toggleTaskBrief(_:))
        XCTAssertNotNil(visiblePanel(in: window), "審閱時預設顯示簡報面板")
        let item = menuItem(toggle)
        XCTAssertTrue(controller.validateMenuItem(item))
        XCTAssertEqual(item.state, .on)

        XCTAssertTrue(NSApp.sendAction(toggle, to: controller, from: nil))
        XCTAssertNil(visiblePanel(in: window), "選單收起簡報")
        XCTAssertTrue(controller.validateMenuItem(item))
        XCTAssertEqual(item.state, .off)

        // 同一次 App 執行期間記住：離開審閱再回來仍是收起的。
        controller.toggleReview(nil)
        controller.toggleReview(nil)
        XCTAssertNil(visiblePanel(in: window))

        XCTAssertTrue(NSApp.sendAction(toggle, to: controller, from: nil))
        XCTAssertNotNil(visiblePanel(in: window))
    }

    /// 簡報顯示時變更區是審閱畫面寬度減掉面板（320）與分隔線（1）；收起（手動或窄於 681pt 自動收起）時撐滿整個寬度。
    func testChangesAreaFillsWidthWhenBriefCollapses() throws {
        let (review, window) = try makeStandaloneReview(width: 1000)
        let layout = try reviewLayout(of: review)
        XCTAssertEqual(layout.body.frame.width, 1000, accuracy: 1)
        XCTAssertEqual(layout.header.frame.width, layout.body.frame.width, accuracy: 1, "摘要列也撐滿寬度")
        XCTAssertFalse(layout.panel.isHiddenOrHasHiddenAncestor, "1000pt 時顯示簡報")
        XCTAssertEqual(layout.changes.frame.width, layout.body.frame.width - 321, accuracy: 1, "顯示時留給面板 320＋分隔線")

        review.isBriefVisible = false
        settle(window)
        XCTAssertTrue(layout.panel.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(layout.changes.frame.width, layout.body.frame.width, accuracy: 1, "手動收起後變更區撐滿")

        review.isBriefVisible = true
        settle(window)
        XCTAssertEqual(layout.changes.frame.width, layout.body.frame.width - 321, accuracy: 1, "再顯示時回到原寬度")

        window.setContentSize(NSSize(width: 681, height: 600))
        settle(window)
        XCTAssertFalse(layout.panel.isHiddenOrHasHiddenAncestor, "681pt 仍顯示簡報")
        XCTAssertEqual(layout.changes.frame.width, 360, accuracy: 1)

        window.setContentSize(NSSize(width: 680, height: 600))
        settle(window)
        XCTAssertTrue(layout.panel.isHiddenOrHasHiddenAncestor, "680pt 自動收起")
        XCTAssertEqual(layout.body.frame.width, 680, accuracy: 1)
        XCTAssertEqual(layout.changes.frame.width, layout.body.frame.width, accuracy: 1, "自動收起後變更區撐滿")

        // 640pt 最小視窗扣掉 Sidebar 後審閱畫面約 420pt：撐滿寬度的限制不能把視窗撐寬。
        window.setContentSize(NSSize(width: 420, height: 600))
        settle(window)
        XCTAssertEqual(window.contentView?.frame.width ?? 0, 420, accuracy: 1, "審閱畫面不把視窗撐寬")
        XCTAssertEqual(layout.body.frame.width, 420, accuracy: 1)
        XCTAssertEqual(layout.changes.frame.width, 420, accuracy: 1)
    }

    /// 獨立的審閱畫面放在指定寬度的視窗裡，載入任務「Fix Login」。
    private func makeStandaloneReview(width: CGFloat) throws -> (TaskReviewViewController, NSWindow) {
        setReview(files: 2, insertions: 3, deletions: 1, ahead: 0)
        let (_, _, task) = try makeController()
        let review = TaskReviewViewController(comments: ReviewCommentBook())
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 600), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.contentViewController = review
        window.setContentSize(NSSize(width: width, height: 600))
        window.orderFront(nil)
        addTeardownBlock { window.orderOut(nil) }
        review.load(task, from: tasks)
        settle(window)
        return (review, window)
    }

    /// 面板顯示與否在 `viewDidLayout` 決定，改了之後要再排一次版才看得到結果。
    private func settle(_ window: NSWindow) {
        for _ in 0..<3 { window.contentView?.layoutSubtreeIfNeeded() }
    }

    /// 審閱畫面下方的 body（變更區＋簡報外框）；面板的外框就是 body 的第二個子 View。
    private func reviewLayout(
        of review: TaskReviewViewController
    ) throws -> (header: NSView, body: NSView, changes: NSView, panel: TaskBriefPanel) {
        let panel = try XCTUnwrap(descendants(of: TaskBriefPanel.self, in: review.view).first)
        let body = try XCTUnwrap(panel.superview?.superview as? NSStackView)
        let changes = try XCTUnwrap(body.arrangedSubviews.first)
        let header = try XCTUnwrap((body.superview as? NSStackView)?.arrangedSubviews.first, "摘要列是外層 stack 的第一個")
        return (header, body, changes, panel)
    }

    func testCommentCountIncludesAttachedFailure() throws {
        // 指紋與檢查結束時相同：進入審閱重算過期時不會把附上旗標關掉。
        git.fingerprints = ["end"]
        let (controller, window, task) = try makeController(lastCheck: .failedTestRun())
        workspaces.saveTestCheck(forRepository: "/work/app")
        controller.taskChecks.setAttachesFailure(true, for: task.id)

        XCTAssertEqual(controller.pendingFeedbackCount(for: task.id), 1)
        XCTAssertNoThrow(try button("意見 (1)", in: window), "附上的檢查失敗算一則")
        XCTAssertTrue(try button("貼到 claude", in: window).isEnabled)

        let panel = try XCTUnwrap(visiblePanel(in: window))
        try button("貼到 claude 時附上這段", in: panel).performClick(nil)
        XCTAssertFalse(controller.taskChecks.attachesFailure(task.id))
        XCTAssertEqual(controller.pendingFeedbackCount(for: task.id), 0)
        XCTAssertFalse(visibleButtons(in: window.contentView).contains { $0.title.hasPrefix("意見") })
        XCTAssertFalse(try button("貼到 claude", in: window).isEnabled)
    }

    func testCommentListShowsAttachedFailureAndRemoves() throws {
        // 指紋與檢查結束時相同：進入審閱重算過期時不會把附上旗標關掉。
        git.fingerprints = ["end"]
        let (controller, window, task) = try makeController(lastCheck: .failedTestRun())
        workspaces.saveTestCheck(forRepository: "/work/app")
        controller.taskChecks.setAttachesFailure(true, for: task.id)
        window.orderFront(nil)

        try button("意見 (1)", in: window).performClick(nil)
        let review = try reviewController(of: window)
        let list = try XCTUnwrap(review.commentList, "打開意見清單")
        XCTAssertTrue(descendants(of: NSTextField.self, in: list.view).map(\.stringValue).contains("檢查失敗：測試"))
        try button("移除", in: list.view).performClick(nil)
        XCTAssertFalse(controller.taskChecks.attachesFailure(task.id), "「移除」和面板勾選框是同一個旗標")
        XCTAssertNil(review.commentList, "清單沒有內容時關閉")
    }

    func testEnteringReviewRefreshesStaleness() throws {
        let (controller, _, task) = try makeController(state: .working, lastCheck: .failedTestRun())
        workspaces.saveTestCheck(forRepository: "/work/app")
        git.fingerprints = ["changed"]

        controller.toggleReview(nil)

        waitUntil("進入審閱後重算指紋，與結束時不同就標成過期") { controller.taskChecks.status(of: task.id).isStale }
    }

    private func visiblePanel(in window: NSWindow) -> TaskBriefPanel? {
        descendants(of: TaskBriefPanel.self, in: window.contentView).first { !$0.isHiddenOrHasHiddenAncestor }
    }

    private func reviewController(of window: NSWindow) throws -> TaskReviewViewController {
        try XCTUnwrap(contentController(of: window).children.lazy.compactMap { $0 as? TaskReviewViewController }.first)
    }

    // MARK: - 輔助

    /// 跟 `MainWindowLayoutTests.testControlDigitSwitchesTabWithoutMenu` 一樣從 App 的事件分派送出，
    /// `NumberKeyShortcut` 的本地監看才收得到。
    private func sendDigit(_ digit: Int, modifier: NSEvent.ModifierFlags, to window: NSWindow) throws {
        let keyCodes: [Int: UInt16] = [1: 18, 2: 19]
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifier, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\(digit)",
            charactersIgnoringModifiers: "\(digit)", isARepeat: false, keyCode: try XCTUnwrap(keyCodes[digit])))
        NSApp.sendEvent(event)
    }

    private func menuItem(_ action: Selector) -> NSMenuItem {
        NSMenuItem(title: "", action: action, keyEquivalent: "")
    }

    private func isInTerminal(_ responder: NSResponder?) -> Bool {
        guard let view = responder as? NSView else { return false }
        return engine.createdSessions.contains { view.isDescendant(of: $0.view) }
    }

    private func contentController(of window: NSWindow) throws -> WorkspaceContentViewController {
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        return try XCTUnwrap(split.splitViewItems.lazy.compactMap { $0.viewController as? WorkspaceContentViewController }.first)
    }

    private func texts(in window: NSWindow) -> [String] {
        descendants(of: NSTextField.self, in: window.contentView).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func button(_ title: String, in root: Any) throws -> NSButton {
        let view = (root as? NSWindow)?.contentView ?? root as? NSView
        return try XCTUnwrap(visibleButtons(in: view).first { $0.title == title }, "找不到按鈕「\(title)」")
    }

    private func visibleButtons(in root: NSView?) -> [NSButton] {
        descendants(of: NSButton.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

/// 能取得鍵盤焦點的 View；一般 NSView 不接受焦點，makeFirstResponder 會直接失敗。
private final class FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
}
