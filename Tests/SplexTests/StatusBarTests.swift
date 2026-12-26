import AppKit
import XCTest
@testable import Splex

/// 主視窗底部狀態列：放大提示、目錄，以及「重新啟動已結束的終端機」。
@MainActor
final class StatusBarTests: XCTestCase {
    private let engine = FakeTerminalEngine()
    private var controller: MainWindowController?

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        try await super.tearDown()
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }

    func testShowsZoomHintBranchPathAndRestart() throws {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { $0 == "/work/app" }, locateConversation: { _ in nil })
        let id = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let firstPane = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.activePaneID)
        manager.split(firstPane, placement: .right, in: id)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        let window = try XCTUnwrap(controller.window)

        // 放大作用中的窗格（第二個），結束全部後只重啟它，讓第一個窗格維持已結束。
        manager.toggleZoom(in: id)
        let zoomedPane = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.zoomedPaneID)
        manager.terminateSessions(in: id)
        manager.restartSession(in: zoomedPane, workspaceID: id)
        window.contentView?.layoutSubtreeIfNeeded()

        let bar = try XCTUnwrap(descendants(of: ChromeStatusBar.self, in: window.contentView).first)
        XCTAssertNil(descendants(of: AgentUsageStatusView.self, in: bar).first)
        let visibleTexts = descendants(of: NSTextField.self, in: window.contentView)
            .filter { !$0.isHiddenOrHasHiddenAncestor }
            .map(\.stringValue)
        XCTAssertTrue(visibleTexts.contains("已放大窗格（⇧⌘↩ 還原）"))
        XCTAssertTrue(visibleTexts.contains("/work/app"))

        let restartButton = try XCTUnwrap(descendants(of: NSButton.self, in: window.contentView).first {
            $0.title == "重新啟動已結束的終端機" && !$0.isHiddenOrHasHiddenAncestor
        })
        restartButton.performClick(nil)

        let tab = try XCTUnwrap(manager.workspace(id)?.selectedTab)
        for pane in tab.layout.paneIDs {
            let sessionID = try XCTUnwrap(tab.paneSessions[pane])
            XCTAssertNotNil(manager.liveSession(sessionID), "兩個窗格都要有執行中的 session")
        }
    }

    func testUnchangedStatusSegmentsKeepTheirSeparator() throws {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { $0 == "/work/app" }, locateConversation: { _ in nil })
        let workspace = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        manager.terminateSessions(in: workspace)
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        let content = try XCTUnwrap(split.splitViewItems.compactMap { $0.viewController as? WorkspaceContentViewController }.first)
        let bar = try XCTUnwrap(descendants(of: ChromeStatusBar.self, in: content.view).first)
        let separator = try XCTUnwrap(descendants(of: ChromeRuleView.self, in: bar).first)

        content.reload()

        XCTAssertTrue(descendants(of: ChromeRuleView.self, in: bar).first === separator)
    }
}
