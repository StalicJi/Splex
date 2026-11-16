import AppKit
import XCTest
@testable import Splex

/// 畫面上每個動作（任務列、窗格標題列、工具列、「我的單」檢視）都要在主選單找到對應項目，讓鍵盤也能做到。
@MainActor
final class MenuCoverageTests: XCTestCase {
    private var controller: MainWindowController?

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        try await super.tearDown()
    }

    private static func allActions(in menu: NSMenu) -> Set<Selector> {
        var actions: Set<Selector> = []
        for item in menu.items {
            item.action.map { actions.insert($0) }
            if let submenu = item.submenu { actions.formUnion(allActions(in: submenu)) }
        }
        return actions
    }

    /// 任務列按鈕對應的選單 action；新增 `TaskBarAction` case 時這裡不補會編譯失敗。
    private static func menuAction(for action: TaskBarAction) -> Selector {
        switch action {
        case .review, .resume: #selector(MainWindowController.toggleReview(_:))
        case .discard: #selector(MainWindowController.discardSelectedTask(_:))
        case .retryCleanup: #selector(MainWindowController.retrySelectedTaskCleanup(_:))
        case .merge: #selector(MainWindowController.mergeSelectedTask(_:))
        case .forget: #selector(MainWindowController.forgetSelectedTask(_:))
        case .pasteFeedback: #selector(MainWindowController.pasteReviewFeedback(_:))
        case .openMergeRequest: #selector(MainWindowController.openTaskMergeRequest(_:))
        }
    }

    /// 主管列按鈕對應的選單 action。「重新啟動」「重新產生」是只在壞掉時才出現的修復按鈕，
    /// 比照窗格標題列的 `activate`，沒有選單項目（資料夾不見時「編輯主管…」仍可重寫設定，重新啟動可關掉窗格再開）。
    private static func menuAction(for action: SupervisorBarAction) -> Selector? {
        switch action {
        case .pause, .resume: #selector(MainWindowController.toggleSupervisorPause(_:))
        case .runNow: #selector(MainWindowController.runSupervisorNow(_:))
        case .edit: #selector(MainWindowController.editSupervisor(_:))
        case .openFolder: #selector(MainWindowController.openSupervisorFolder(_:))
        case .restart, .regenerate: nil
        }
    }

    /// 窗格標題列按鈕對應的選單 action；`activate` 只是點一下切換作用中窗格，沒有選單項目。
    private static func menuAction(for action: PaneHeaderAction) -> Selector? {
        switch action {
        case .activate: nil
        case .splitRight: #selector(MainWindowController.splitRight(_:))
        case .splitDown: #selector(MainWindowController.splitDown(_:))
        case .toggleZoom: #selector(MainWindowController.togglePaneZoom(_:))
        case .close: #selector(MainWindowController.closePane(_:))
        case .showSubagents: #selector(MainWindowController.toggleInspectorPanel(_:))
        }
    }

    // 這兩份清單要涵蓋 enum 的每個 case；menuAction(for:) 的 switch 在新增 case 時會編譯失敗，
    // 提醒同時補上這裡（enum 不是 CaseIterable，所以清單手寫）。
    private static let taskBarActions: [TaskBarAction] = [.review, .resume, .discard, .retryCleanup, .merge, .forget, .pasteFeedback, .openMergeRequest]
    private static let supervisorBarActions: [SupervisorBarAction] = [.pause, .resume, .runNow, .edit, .openFolder, .restart, .regenerate]
    private static let paneHeaderActions: [PaneHeaderAction] = [.activate, .splitRight, .splitDown, .toggleZoom, .close, .showSubagents]

    func testEveryOnScreenActionHasMenuEquivalent() throws {
        let workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil, directoryExists: { _ in true })
        _ = try workspaces.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        // 勾選 GitHub，工具列才有「我的單」按鈕，一起檢查。
        let issueList = makeIssueListDoubles(isGitHubEnabled: true)
        let controller = MainWindowController(manager: workspaces, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        let window = try XCTUnwrap(controller.window)

        var onScreen: [String: Selector] = [:]
        for action in Self.taskBarActions {
            onScreen["任務列 \(action)"] = Self.menuAction(for: action)
        }
        for action in Self.supervisorBarActions {
            Self.menuAction(for: action).map { onScreen["主管列 \(action)"] = $0 }
        }
        for action in Self.paneHeaderActions {
            Self.menuAction(for: action).map { onScreen["窗格標題列 \(action)"] = $0 }
        }
        for action in GitLabViewController.buttonActions {
            onScreen["我的單檢視 \(action)"] = action
        }
        // 點「已關閉 N」子標題展開／收合，和選單是同一個開關。
        onScreen["我的單檢視 已關閉子標題"] = #selector(MainWindowController.toggleClosedIssues(_:))
        for item in window.toolbar?.items ?? [] {
            item.action.map { onScreen["工具列 \(item.itemIdentifier.rawValue)"] = $0 }
        }
        XCTAssertFalse((window.toolbar?.items ?? []).compactMap(\.action).isEmpty, "工具列應該有帶 action 的項目")
        XCTAssertNotNil(window.toolbar?.items.first { $0.itemIdentifier == MainWindowController.gitLabToolbarItem },
                        "前提：工具列有「我的單」按鈕")

        let menuActions = Self.allActions(in: MainMenu.make())
        let missing = onScreen.filter { !menuActions.contains($0.value) }.map(\.key).sorted()
        XCTAssertTrue(missing.isEmpty, "沒有選單項目的畫面動作：\(missing)")
    }
}
