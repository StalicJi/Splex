import AppKit
import XCTest
@testable import Splex

/// 審閱可以暫離（spec C3）：離開審閱保留意見，只在貼上成功、丟棄任務、合併完成時清掉；
/// 任務進行中而且有還沒貼的意見時，Sidebar 第二行與任務列寫出「意見 N」。
/// claude 的狀態由 `ClaudeHomeFixture` 模擬，git 與終端機都是假的。
@MainActor
final class ReviewCommentsKeptTests: XCTestCase {
    private static let pid: Int32 = 4343
    private static let worktreePath = "/work/app.worktrees/fix-login"
    private static let diff = GitOutputParser.diff(from: "@@ -10,3 +10,4 @@ f\n a\n b\n+c\n d\n", isTruncated: false)

    private var engine = FakeTerminalEngine()
    private var git = FakeTaskGit()
    private var book = ReviewCommentBook()
    private var fixture: ClaudeHomeFixture!
    private var controller: MainWindowController?
    private var workspaces: WorkspaceManager!
    private var tasks: TaskManager!

    override func setUp() async throws {
        try await super.setUp()
        fixture = try ClaudeHomeFixture()
    }

    override func tearDown() async throws {
        closeWindow()
        fixture.remove()
        try await super.tearDown()
    }

    // MARK: - 審閱中 claude 要授權

    /// 原本的死結：貼不進去（claude 在等授權），離開審閱又會丟掉意見。現在可以先回終端機回答，回來再貼。
    func testWaitingClaudeDuringReviewCanBeAnsweredWithoutLosingComments() throws {
        engine.makeFocusView = { FocusableView() }
        let (window, task, session) = try makeController()
        let first = try saveComment(for: task, body: "第一則：這裡要處理錯誤")
        let second = try saveComment(for: task, body: "第二則：補上測試")
        try registerClaude(status: "waiting", waitingFor: "permission prompt")

        try button("貼到 claude", in: reviewView(in: window)).performClick(nil)
        try expectSheet(containing: "先回到終端機處理", in: window)
        try dismissSheet(in: window)

        try button("繼續修改", in: taskBar(in: window)).performClick(nil)
        XCTAssertEqual(tasks.task(task.id)?.state, .working)
        XCTAssertNil(window.attachedSheet, "離開審閱不再詢問")
        XCTAssertEqual(book.comments(for: task.id), [first, second], "意見保留")
        let responder = try XCTUnwrap(window.firstResponder as? NSView, "\(String(describing: window.firstResponder))")
        XCTAssertTrue(responder.isDescendant(of: session.view), "焦點交給任務 claude 的終端機")

        try registerClaude(status: "idle")
        try button("審閱變更", in: taskBar(in: window)).performClick(nil)
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
        try button("貼到 claude", in: reviewView(in: window)).performClick(nil)

        waitUntil("貼上後回到進行中") { self.tasks.task(task.id)?.state == .working }
        let pasted = try XCTUnwrap(session.sentTexts.last)
        XCTAssertTrue(pasted.contains(first.body), pasted)
        XCTAssertTrue(pasted.contains(second.body), pasted)
        XCTAssertTrue(book.comments(for: task.id).isEmpty, "貼上成功才清掉")
    }

    // MARK: - 意見的清除時機

    func testCommentsClearedOnPasteDiscardAndMerge() throws {
        // 只是回到進行中：保留。
        var (window, task, _) = try makeController()
        try saveComment(for: task)
        tasks.resumeWork(task.id)
        XCTAssertEqual(book.comments(for: task.id).count, 1, "只是回到進行中不清掉")

        // 貼上成功。
        (window, task, _) = try makeController()
        try saveComment(for: task)
        try registerClaude(status: "idle")
        try button("貼到 claude", in: reviewView(in: window)).performClick(nil)
        waitUntil("貼上後回到進行中") { self.tasks.task(task.id)?.state == .working }
        XCTAssertTrue(book.comments(for: task.id).isEmpty, "貼上成功後清掉")

        // 丟棄任務。
        (window, task, _) = try makeController()
        try saveComment(for: task)
        try chooseFromMoreMenu("丟棄任務…", in: window)
        var sheet = try expectSheet(containing: "要丟棄任務「Fix Login」嗎？", in: window)
        try button("丟棄", in: sheet.contentView).performClick(nil)
        waitUntil("丟棄後任務紀錄移除") { self.tasks.task(task.id) == nil }
        XCTAssertTrue(book.comments(for: task.id).isEmpty, "丟棄任務後清掉")

        // 合併：確認丟掉並完成合併。
        (window, task, _) = try makeController()
        git.headBranches[Self.worktreePath] = task.branch
        try saveComment(for: task)
        try button("合併…", in: taskBar(in: window)).performClick(nil)
        sheet = try expectSheet(containing: "合併會結束任務，1 則意見還沒貼，要丟掉嗎？", in: window)
        try button("丟掉", in: sheet.contentView).performClick(nil)
        waitUntil("確認後出現合併 sheet") { self.findButton("合併", in: window.attachedSheet?.contentView) != nil }
        XCTAssertEqual(book.comments(for: task.id).count, 1, "合併還沒完成前不清掉")
        try button("合併", in: window.attachedSheet?.contentView).performClick(nil)
        waitUntil("合併後任務紀錄移除") { self.tasks.task(task.id) == nil }
        XCTAssertTrue(book.comments(for: task.id).isEmpty, "合併完成後清掉")
    }

    func testCommentsKeptWhenMergeIsBlockedOrCancelled() throws {
        let (window, task, _) = try makeController()
        try saveComment(for: task)

        // 確認 sheet 按取消：不合併，意見保留。
        try button("合併…", in: taskBar(in: window)).performClick(nil)
        var sheet = try expectSheet(containing: "合併會結束任務，1 則意見還沒貼，要丟掉嗎？", in: window)
        try button("取消", in: sheet.contentView).performClick(nil)
        waitUntil("取消後關閉") { window.attachedSheet == nil }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        XCTAssertFalse(git.callNames().contains("branchExists"), "取消時不開始合併檢查")
        XCTAssertEqual(book.comments(for: task.id).count, 1)

        // 假 git 沒設任務 branch 的 HEAD：合併檢查回 `.blocked`，任務沒有合併。
        try button("合併…", in: taskBar(in: window)).performClick(nil)
        sheet = try expectSheet(containing: "合併會結束任務，1 則意見還沒貼，要丟掉嗎？", in: window)
        try button("丟掉", in: sheet.contentView).performClick(nil)
        try expectSheet(containing: "還不能合併「Fix Login」", in: window)
        try dismissSheet(in: window)
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
        XCTAssertEqual(book.comments(for: task.id).count, 1, "合併被擋下時意見保留")

        // 合併 sheet 按取消：還原 squash，任務留在審閱中，意見保留。
        git.headBranches[Self.worktreePath] = task.branch
        try button("合併…", in: taskBar(in: window)).performClick(nil)
        sheet = try expectSheet(containing: "合併會結束任務，1 則意見還沒貼，要丟掉嗎？", in: window)
        try button("丟掉", in: sheet.contentView).performClick(nil)
        waitUntil("出現合併 sheet") { self.findButton("合併", in: window.attachedSheet?.contentView) != nil }
        try button("取消", in: window.attachedSheet?.contentView).performClick(nil)
        waitUntil("取消合併後還原") { self.git.callNames().contains("resetMerge") && !self.tasks.isBusy(task.id) }
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
        XCTAssertEqual(book.comments(for: task.id).count, 1, "取消合併時意見保留")
    }

    func testCancelMergeKeepsOrdinaryReviewDiffSelectionAndFocus() throws {
        let scopeKey = "SplexGitChangesScope"
        let originalScope = UserDefaults.standard.object(forKey: scopeKey)
        UserDefaults.standard.set("singleFile", forKey: scopeKey)
        defer { UserDefaults.standard.set(originalScope, forKey: scopeKey) }
        let (window, task, _) = try makeController()
        XCTAssertNil(task.botName)
        git.headBranches[Self.worktreePath] = task.branch
        let review = try reviewView(in: window)
        let outline = try XCTUnwrap(descendants(of: NSOutlineView.self, in: review).first)
        let diff = try XCTUnwrap(descendants(of: GitDiffView.self, in: review).first { !$0.isHiddenOrHasHiddenAncestor })
        waitUntil("逐檔 diff 已載入") { !diff.rows.isEmpty && outline.selectedRow >= 0 }
        let selection = outline.selectedRowIndexes
        XCTAssertTrue(window.makeFirstResponder(outline))
        let responder = try XCTUnwrap(window.firstResponder)
        try XCTUnwrap(controller).mergeSelectedTask(nil)
        let sheet = try expectSheet(containing: "合併任務「Fix Login」到 main", in: window)
        func reviewCalls() -> [String] {
            git.callNames().filter { $0 == "review" || $0 == "reviewDiff" }
        }
        let calls = reviewCalls()
        XCTAssertTrue(calls.contains("reviewDiff"))
        try button("取消", in: sheet.contentView).performClick(nil)
        waitUntil("合併視窗關閉且已還原") { window.attachedSheet == nil && !self.tasks.isBusy(task.id) }
        XCTAssertEqual(reviewCalls(), calls)
        XCTAssertEqual(outline.selectedRowIndexes, selection)
        XCTAssertTrue(window.firstResponder === responder)
    }

    // MARK: - 意見數

    func testSidebarAndTaskBarShowUnpastedCount() throws {
        let (window, task, _) = try makeController()
        try saveComment(for: task)
        try saveComment(for: task, body: "第二則")

        tasks.resumeWork(task.id)

        let table = try XCTUnwrap(descendants(of: NSTableView.self, in: window.contentView)
            .first { $0.accessibilityLabel() == "Workspace 清單" })
        let row = try XCTUnwrap(workspaces.workspaces.firstIndex { $0.id == task.workspaceID })
        XCTAssertTrue(rowTexts(table, row: row).contains("任務 · 進行中 · 意見 2"), "\(rowTexts(table, row: row))")
        let barTexts = texts(in: try taskBar(in: window))
        XCTAssertTrue(barTexts.contains { $0.contains("意見 2") }, "\(barTexts)")
    }

    // MARK: - 回到審閱時判斷沒打開的檔案

    /// 意見在沒打開的 b.txt：離開審閱期間那一行被改掉，回到審閱不打開 b.txt 也要標「位置已變動」。
    func testMovedAnchorMarkedInUnopenedFileAfterReturning() throws {
        git = FakeTaskGit()
        git.review = TaskReview(
            mergeBase: String(repeating: "a", count: 40),
            changes: [GitFileChange(status: .modified, path: "a.txt", oldPath: nil),
                      GitFileChange(status: .modified, path: "b.txt", oldPath: nil)],
            insertions: 2, deletions: 0, baseAheadCount: 0)
        git.diff = Self.diff
        book = ReviewCommentBook()
        let workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { $0 == Self.worktreePath }, locateConversation: { _ in nil })
        let workspaceID = try workspaces.createWorkspace(
            name: "Fix Login", workingDirectory: Self.worktreePath, linkToProject: false)
        let task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: Self.worktreePath, workspaceID: workspaceID, state: .reviewing, createdAt: Date())
        let tasks = TaskManager(workspaces: workspaces, git: git, document: TaskDocument(tasks: [task]), save: { _ in })
        let review = TaskReviewViewController(comments: book)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.contentViewController = review
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        let rows = GitDiffLayout.unified(Self.diff)
        let row = try XCTUnwrap(rows.firstIndex { $0.new?.number == 12 })
        let anchor = try XCTUnwrap(ReviewCommentAnchor(rows: rows, selection: IndexSet(integer: row), clickedSide: nil))
        book.save(ReviewComment(change: GitFileChange(status: .modified, path: "b.txt", oldPath: nil),
                                anchor: anchor, body: "b 的第 12 行"), for: task.id)

        review.load(task, from: tasks)
        waitUntil("畫面停在 a.txt") { self.git.calls.contains("reviewDiff a.txt") }

        review.cancelRequests()
        git.diff = GitOutputParser.diff(from: "@@ -10,3 +10,4 @@ f\n a\n b\n+X\n d\n", isTruncated: false)
        review.load(task, from: tasks)

        waitUntil("沒打開的 b.txt 也判斷出位置已變動") { review.commentListEntries().map(\.state) == [.moved] }
    }

    // MARK: - 輔助

    /// 建立「App」與審閱中的任務「Fix Login」兩個 Workspace，選取任務那個；任務窗格跑的是 claude。
    /// 再呼叫一次會先關掉上一個視窗，換一組新的任務與意見。
    private func makeController() throws -> (NSWindow, TaskModel, FakeTerminalSession) {
        closeWindow()
        git = FakeTaskGit()
        git.review = TaskReview(
            mergeBase: String(repeating: "a", count: 40),
            changes: [GitFileChange(status: .modified, path: "f0.txt", oldPath: nil)],
            insertions: 1, deletions: 0, baseAheadCount: 0)
        git.diff = Self.diff
        book = ReviewCommentBook()
        workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { ["/work/app", Self.worktreePath].contains($0) }, locateConversation: { _ in nil })
        _ = try workspaces.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let workspaceID = try workspaces.createWorkspace(
            name: "Fix Login", workingDirectory: Self.worktreePath, linkToProject: false)
        let tab = try XCTUnwrap(workspaces.workspace(workspaceID)?.selectedTab)
        let sessionID = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        let session = try XCTUnwrap(workspaces.liveSession(sessionID) as? FakeTerminalSession)
        session.codingAgent = .claude
        session.foregroundProcessID = Self.pid

        let task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: Self.worktreePath, workspaceID: workspaceID, state: .reviewing, createdAt: Date())
        tasks = TaskManager(workspaces: workspaces, git: git, document: TaskDocument(tasks: [task]), save: { _ in })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: workspaces,
            agentSources: AgentSources(
                usage: AgentUsageHomeFixture.empty,
                activity: AgentActivitySource(home: fixture.home)),
            tasks: tasks,
            reviewComments: book, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        return (try XCTUnwrap(controller.window), task, session)
    }

    private func closeWindow() {
        if let window = controller?.window {
            window.attachedSheet.map(window.endSheet)
            window.orderOut(nil)
        }
        controller = nil
    }

    private func registerClaude(status: String, waitingFor: String? = nil) throws {
        try fixture.register(pid: Self.pid, sessionId: "s1", status: status, waitingFor: waitingFor)
        try fixture.appendTranscript(sessionId: "s1", [])
    }

    @discardableResult
    private func saveComment(for task: TaskModel, body: String = "這裡要處理錯誤") throws -> ReviewComment {
        let rows = GitDiffLayout.unified(Self.diff)
        let row = try XCTUnwrap(rows.firstIndex { $0.new?.number == 12 })
        let anchor = try XCTUnwrap(ReviewCommentAnchor(rows: rows, selection: IndexSet(integer: row), clickedSide: nil))
        let comment = ReviewComment(
            change: GitFileChange(status: .modified, path: "f0.txt", oldPath: nil), anchor: anchor, body: body)
        book.save(comment, for: task.id)
        return comment
    }

    @discardableResult
    private func expectSheet(
        containing text: String, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line
    ) throws -> NSWindow {
        waitUntil("顯示「\(text)」", file: file, line: line) {
            window.attachedSheet.map { self.texts(in: $0.contentView).contains { $0.contains(text) } } ?? false
        } onTimeout: {
            "目前的 sheet：\(window.attachedSheet.map { self.texts(in: $0.contentView) } ?? [])"
        }
        return try XCTUnwrap(window.attachedSheet, file: file, line: line)
    }

    private func dismissSheet(in window: NSWindow) throws {
        let sheet = try XCTUnwrap(window.attachedSheet)
        window.endSheet(sheet)
        waitUntil("關閉 sheet") { window.attachedSheet == nil }
    }

    private func reviewView(in window: NSWindow) throws -> NSView {
        try XCTUnwrap(descendants(of: NSView.self, in: window.contentView)
            .first { $0.identifier?.rawValue == "TaskReview" && !$0.isHiddenOrHasHiddenAncestor }, "找不到審閱畫面")
    }

    private func taskBar(in window: NSWindow) throws -> TaskBarView {
        try XCTUnwrap(descendants(of: TaskBarView.self, in: window.contentView).first, "找不到任務列")
    }

    /// 生命週期動作只在任務列；「丟棄任務…」在任務列的 ⋯ 選單。
    private func chooseFromMoreMenu(_ title: String, in window: NSWindow) throws {
        let more = try XCTUnwrap(descendants(of: NSButton.self, in: try taskBar(in: window))
            .first { $0.accessibilityLabel() == "更多" }, "找不到 ⋯ 按鈕")
        let menu = try XCTUnwrap(more.menu)
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title == title }, "⋯ 選單沒有「\(title)」")
        menu.performActionForItem(at: index)
    }

    private func rowTexts(_ table: NSTableView, row: Int) -> [String] {
        descendants(of: NSTextField.self, in: table.view(atColumn: 0, row: row, makeIfNecessary: true))
            .filter { !$0.isHidden }.map(\.stringValue)
    }

    private func texts(in root: NSView?) -> [String] {
        descendants(of: NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func button(_ title: String, in root: NSView?) throws -> NSButton {
        try XCTUnwrap(findButton(title, in: root), "找不到按鈕「\(title)」")
    }

    /// 輪詢用：找不到時不記錄失敗（`XCTUnwrap` 即使被 `try?` 接住也會記一次失敗）。
    private func findButton(_ title: String, in root: NSView?) -> NSButton? {
        descendants(of: NSButton.self, in: root).first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

private final class FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
}
