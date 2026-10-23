import AppKit
import XCTest
@testable import Splex

/// 畫面上每個動作（任務列、窗格標題列、工具列）都要在主選單找到對應項目，讓鍵盤也能做到。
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

    func testEveryOnScreenActionHasMenuEquivalent() throws {
        let workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil, directoryExists: { _ in true })
        _ = try workspaces.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let controller = MainWindowController(manager: workspaces)
        self.controller = controller
        let window = try XCTUnwrap(controller.window)

        var onScreen: [String: Selector] = [:]
        for action in [TaskBarAction.review, .resume, .discard, .retryCleanup, .merge, .forget, .pasteFeedback] {
            onScreen["任務列 \(action)"] = Self.menuAction(for: action)
        }
        for action in [PaneHeaderAction.activate, .splitRight, .splitDown, .toggleZoom, .close, .showSubagents] {
            Self.menuAction(for: action).map { onScreen["窗格標題列 \(action)"] = $0 }
        }
        for item in window.toolbar?.items ?? [] {
            item.action.map { onScreen["工具列 \(item.itemIdentifier.rawValue)"] = $0 }
        }
        XCTAssertFalse((window.toolbar?.items ?? []).compactMap(\.action).isEmpty, "工具列應該有帶 action 的項目")

        let menuActions = Self.allActions(in: MainMenu.make())
        let missing = onScreen.filter { !menuActions.contains($0.value) }.map(\.key).sorted()
        XCTAssertTrue(missing.isEmpty, "沒有選單項目的畫面動作：\(missing)")
    }
}
