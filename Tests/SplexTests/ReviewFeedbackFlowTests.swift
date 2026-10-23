import AppKit
import XCTest
@testable import Splex

/// 主視窗的審閱意見流程：貼到 claude（依 claude 狀態）、離開審閱前確認丟掉意見、任務離開審閱時清掉意見。
/// claude 的狀態由 `ClaudeHomeFixture` 模擬，git 與終端機都是假的。
@MainActor
final class ReviewFeedbackFlowTests: XCTestCase {
    private static let pid: Int32 = 4242
    private static let diff = GitOutputParser.diff(from: "@@ -10,3 +10,4 @@ f\n a\n b\n+c\n d\n", isTruncated: false)

    private var engine = FakeTerminalEngine()
    private let git = FakeTaskGit()
    private let book = ReviewCommentBook()
    private let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
    private var fixture: ClaudeHomeFixture!
    private var controller: MainWindowController?
    private var workspaces: WorkspaceManager!
    private var tasks: TaskManager!
    private var appWorkspaceID: WorkspaceID!

    override func setUp() async throws {
        try await super.setUp()
        fixture = try ClaudeHomeFixture()
        git.review = TaskReview(
            mergeBase: String(repeating: "a", count: 40),
            changes: [GitFileChange(status: .modified, path: "f0.txt", oldPath: nil)],
            insertions: 1, deletions: 0, baseAheadCount: 0)
        git.diff = Self.diff
    }

    override func tearDown() async throws {
        if let window = controller?.window {
            window.attachedSheet.map(window.endSheet)
            window.orderOut(nil)
        }
        controller = nil
        pasteboard.releaseGlobally()
        fixture.remove()
        try await super.tearDown()
    }

    /// 建立「App」與審閱中的任務「Fix Login」兩個 Workspace，選取任務那個；任務窗格跑的是 claude（pid 4242）。
    private func makeController() throws -> (NSWindow, TaskModel, FakeTerminalSession) {
        workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { ["/work/app", "/work/app.worktrees/fix-login"].contains($0) })
        appWorkspaceID = try workspaces.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let workspaceID = try workspaces.createWorkspace(
            name: "Fix Login", workingDirectory: "/work/app.worktrees/fix-login", linkToProject: false)
        let tab = try XCTUnwrap(workspaces.workspace(workspaceID)?.selectedTab)
        let sessionID = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        let session = try XCTUnwrap(workspaces.liveSession(sessionID) as? FakeTerminalSession)
        session.codingAgent = .claude
        session.foregroundProcessID = Self.pid

        let task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: "/work/app.worktrees/fix-login", workspaceID: workspaceID, state: .reviewing, createdAt: Date())
        tasks = TaskManager(workspaces: workspaces, git: git, document: TaskDocument(tasks: [task]), save: { _ in })
        let controller = MainWindowController(
            manager: workspaces, tasks: tasks, agentReader: ClaudeActivityReader(home: fixture.home),
            reviewComments: book)
        controller.feedbackPasteboard = pasteboard
        self.controller = controller
        return (try XCTUnwrap(controller.window), task, session)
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

    // MARK: - 貼到 claude

    func testPasteWhenIdleFillsInputAndResumes() throws {
        let (window, task, session) = try makeController()
        try registerClaude(status: "idle")
        let comment = try saveComment(for: task)

        try button("貼到 claude", in: reviewView(in: window)).performClick(nil)

        waitUntil("貼上後回到進行中") { self.tasks.task(task.id)?.state == .working }
        XCTAssertEqual(session.sentTexts, [ReviewFeedbackPrompt.make([comment])])
        XCTAssertTrue(book.comments(for: task.id).isEmpty)
        XCTAssertNil(window.attachedSheet)
    }

    func testRepeatedPasteWhileInFlightPastesOnce() throws {
        let (window, task, session) = try makeController()
        try registerClaude(status: "idle")
        try saveComment(for: task)
        let paste = try button("貼到 claude", in: reviewView(in: window))

        paste.performClick(nil)
        paste.performClick(nil)

        waitUntil("貼上後回到進行中") { self.tasks.task(task.id)?.state == .working }
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(session.sentTexts.count, 1, "貼上進行中再按不會貼第二次")
    }

    func testBusyAndWaitingShowReasonAndKeepComments() throws {
        let (window, task, session) = try makeController()
        try saveComment(for: task)

        try registerClaude(status: "busy")
        try button("貼到 claude", in: reviewView(in: window)).performClick(nil)
        try expectSheet(containing: "claude 正在工作，等這一輪結束再貼", in: window)
        try dismissSheet(in: window)

        try registerClaude(status: "waiting", waitingFor: "permission prompt")
        try button("貼到 claude", in: reviewView(in: window)).performClick(nil)
        try expectSheet(containing: "claude 在等你：等你授權，先回到終端機處理", in: window)

        XCTAssertTrue(session.sentTexts.isEmpty)
        XCTAssertEqual(book.comments(for: task.id).count, 1, "意見保留")
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
    }

    func testNoClaudeOffersCopy() throws {
        let (window, task, session) = try makeController()
        session.codingAgent = nil
        let comment = try saveComment(for: task)

        try button("貼到 claude", in: reviewView(in: window)).performClick(nil)
        let sheet = try expectSheet(containing: "這個任務沒有執行中的 claude", in: window)
        XCTAssertNoThrow(try button("取消", in: sheet.contentView))
        try button("複製意見", in: sheet.contentView).performClick(nil)

        waitUntil("複製到剪貼簿") { self.pasteboard.string(forType: .string) != nil }
        XCTAssertEqual(pasteboard.string(forType: .string), ReviewFeedbackPrompt.make([comment]))
        XCTAssertEqual(book.comments(for: task.id).count, 1, "沒貼上時意見保留")
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
    }

    func testUnknownStatusAsksBeforePasting() throws {
        let (window, task, session) = try makeController()
        let comment = try saveComment(for: task)

        try button("貼到 claude", in: reviewView(in: window)).performClick(nil)
        var sheet = try expectSheet(containing: "無法確認 claude 是否閒置，仍要貼上？", in: window)
        try button("取消", in: sheet.contentView).performClick(nil)
        waitUntil("取消後關閉") { window.attachedSheet == nil }
        // 取消的結果在下一輪才處理完，處理完之前再按「貼到 claude」會被當成重複觸發。
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(session.sentTexts.isEmpty)
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)

        try button("貼到 claude", in: reviewView(in: window)).performClick(nil)
        sheet = try expectSheet(containing: "無法確認 claude 是否閒置，仍要貼上？", in: window)
        try button("貼上", in: sheet.contentView).performClick(nil)

        waitUntil("貼上後回到進行中") { self.tasks.task(task.id)?.state == .working }
        XCTAssertEqual(session.sentTexts, [ReviewFeedbackPrompt.make([comment])])
        XCTAssertTrue(book.comments(for: task.id).isEmpty)
    }

    // MARK: - 有未貼上意見時離開審閱

    func testResumeWithCommentsConfirmsFirst() throws {
        let (window, task, _) = try makeController()
        try assertResumeConfirms(task: task, in: window) { try self.button("繼續修改", in: self.reviewView(in: window)) }
    }

    func testTaskBarResumeAlsoConfirms() throws {
        let (window, task, _) = try makeController()
        let bar = try XCTUnwrap(descendants(of: TaskBarView.self, in: window.contentView).first)
        try assertResumeConfirms(task: task, in: window) { try self.button("繼續修改", in: bar) }
    }

    func testMergeWithCommentsConfirmsFirst() throws {
        let (window, task, _) = try makeController()
        try saveComment(for: task)

        try button("合併…", in: reviewView(in: window)).performClick(nil)
        let sheet = try expectSheet(containing: "丟掉 1 則未貼上的意見？", in: window)
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        XCTAssertFalse(git.callNames().contains("branchExists"), "確認前不開始合併檢查")

        // 假 git 沒設任務 branch 的 HEAD，合併檢查會回 `.blocked`：任務留在審閱中，意見也要留著。
        try button("丟掉", in: sheet.contentView).performClick(nil)
        waitUntil("確認後才開始合併檢查") { self.git.callNames().contains("branchExists") }
        try expectSheet(containing: "還不能合併「Fix Login」", in: window)
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
        XCTAssertEqual(book.comments(for: task.id).count, 1, "合併被擋下時意見不清掉")
    }

    func testConfirmDoesNothingWhenTaskLeftReviewMeanwhile() throws {
        let (window, task, _) = try makeController()
        try saveComment(for: task)

        try button("合併…", in: reviewView(in: window)).performClick(nil)
        let sheet = try expectSheet(containing: "丟掉 1 則未貼上的意見？", in: window)
        tasks.resumeWork(task.id)
        try button("丟掉", in: sheet.contentView).performClick(nil)
        waitUntil("關閉確認") { window.attachedSheet == nil }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))

        XCTAssertFalse(git.callNames().contains("branchExists"), "任務已不在審閱中，不開始合併")
        XCTAssertEqual(tasks.task(task.id)?.state, .working)
    }

    func testOpeningGitHistoryWithCommentsConfirmsFirst() throws {
        let (window, task, _) = try makeController()
        let controller = try XCTUnwrap(controller)
        try saveComment(for: task)

        controller.toggleGitHistory(nil)
        var sheet = try expectSheet(containing: "丟掉 1 則未貼上的意見？", in: window)
        try button("取消", in: sheet.contentView).performClick(nil)
        waitUntil("取消後關閉") { window.attachedSheet == nil }
        XCTAssertFalse(controller.isShowingGitHistory, "取消時不開 Git 歷史")
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
        XCTAssertEqual(book.comments(for: task.id).count, 1)

        controller.toggleGitHistory(nil)
        sheet = try expectSheet(containing: "丟掉 1 則未貼上的意見？", in: window)
        try button("丟掉", in: sheet.contentView).performClick(nil)
        waitUntil("丟掉後打開 Git 歷史") { controller.isShowingGitHistory }
        XCTAssertEqual(tasks.task(task.id)?.state, .working)
        XCTAssertTrue(book.comments(for: task.id).isEmpty)
    }

    func testDiscardDoesNotAskAboutComments() throws {
        let (window, task, _) = try makeController()
        try saveComment(for: task)

        try button("丟棄任務…", in: reviewView(in: window)).performClick(nil)

        let sheet = try expectSheet(containing: "要丟棄任務「Fix Login」嗎？", in: window)
        XCTAssertFalse(texts(in: sheet.contentView).contains { $0.contains("未貼上的意見") })
    }

    // MARK: - 意見的保留與清除

    func testCommentsSurviveSwitchingWorkspace() throws {
        let (window, task, _) = try makeController()
        try saveComment(for: task)
        XCTAssertNoThrow(try button("意見 (1)", in: reviewView(in: window)))

        workspaces.selectWorkspace(appWorkspaceID)
        workspaces.selectWorkspace(task.workspaceID)

        XCTAssertEqual(book.comments(for: task.id).count, 1)
        XCTAssertNoThrow(try button("意見 (1)", in: reviewView(in: window)))
    }

    func testCommentsClearedWhenTaskLeavesReview() throws {
        let (_, task, _) = try makeController()
        try saveComment(for: task)

        tasks.resumeWork(task.id)

        XCTAssertTrue(book.comments(for: task.id).isEmpty)
    }

    // MARK: - 輔助

    /// 按一次取消：仍在審閱、意見還在；再按一次並按「丟掉」：回到進行中、意見清空。
    private func assertResumeConfirms(
        task: TaskModel, in window: NSWindow, resumeButton: () throws -> NSButton,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        try saveComment(for: task)

        try resumeButton().performClick(nil)
        var sheet = try expectSheet(containing: "丟掉 1 則未貼上的意見？", in: window)
        try button("取消", in: sheet.contentView).performClick(nil)
        waitUntil("取消後關閉") { window.attachedSheet == nil }
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing, file: file, line: line)
        XCTAssertEqual(book.comments(for: task.id).count, 1, file: file, line: line)

        try resumeButton().performClick(nil)
        sheet = try expectSheet(containing: "丟掉 1 則未貼上的意見？", in: window)
        try button("丟掉", in: sheet.contentView).performClick(nil)
        waitUntil("丟掉後回到進行中") { self.tasks.task(task.id)?.state == .working }
        XCTAssertTrue(book.comments(for: task.id).isEmpty, file: file, line: line)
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

    private func texts(in root: NSView?) -> [String] {
        descendants(of: NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func button(_ title: String, in root: NSView?) throws -> NSButton {
        try XCTUnwrap(descendants(of: NSButton.self, in: root)
            .first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }, "找不到按鈕「\(title)」")
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}
