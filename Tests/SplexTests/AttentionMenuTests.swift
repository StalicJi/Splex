import AppKit
import XCTest
@testable import Splex

/// 需要注意清單：「新的」與「看過、仍在等你」兩段、空狀態說明、第二行的等待時間。
@MainActor
final class AttentionMenuTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private let referenceDate = Date(timeIntervalSince1970: 1_000_000)

    private func makeManager() -> WorkspaceManager {
        WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/app", "/work/other"].contains($0) }, locateConversation: { _ in nil })
    }

    private func refreshedMenu(_ attentionMenu: AttentionMenu) -> NSMenu {
        attentionMenu.menuNeedsUpdate(attentionMenu.menu)
        return attentionMenu.menu
    }

    private func sessionID(of workspaceID: WorkspaceID, in manager: WorkspaceManager) throws -> SessionID {
        try XCTUnwrap(manager.workspace(workspaceID)?.sessions.keys.first)
    }

    func testMenuListsNewAndStillWaitingOnce() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let appSession = try XCTUnwrap(engine.createdSessions.last)
        let other = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        appSession.simulateAttention(.bell)
        manager.setAgentWaiting(
            AgentWaiting(text: "等你授權", since: referenceDate.addingTimeInterval(-5 * 60 + 10)),
            for: try sessionID(of: other, in: manager))
        let attentionMenu = AttentionMenu(manager: manager, now: { self.referenceDate })

        let menu = refreshedMenu(attentionMenu)

        let titles = menu.items.map { $0.attributedTitle?.string ?? $0.title }
        XCTAssertEqual(titles.first, "新的（1）")
        XCTAssertEqual(titles.filter { $0.hasPrefix("App · ") }.count, 1, "新的提示只列在「新的」")
        let headerIndex = try XCTUnwrap(titles.firstIndex(of: "看過、仍在等你（1）"))
        XCTAssertFalse(menu.items[headerIndex].isEnabled)
        XCTAssertEqual(titles[headerIndex + 1].components(separatedBy: "\n").last, "等你授權 · 已等 4 分鐘")
        XCTAssertEqual(titles.filter { $0.hasPrefix("Other · ") }.count, 1)
        XCTAssertEqual(menu.items.last?.title, "跳到下一個需要注意的終端機")
        XCTAssertEqual(menu.items.last?.isEnabled, true)
        _ = app
    }

    func testStillWaitingDurationWording() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let attentionMenu = AttentionMenu(manager: manager, now: { self.referenceDate })

        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: referenceDate.addingTimeInterval(-30)),
                                for: try sessionID(of: app, in: manager))
        var detail = refreshedMenu(attentionMenu).items.compactMap { $0.attributedTitle?.string }
            .first { $0.hasPrefix("App · ") }
        XCTAssertEqual(detail?.components(separatedBy: "\n").last, "等你授權 · 剛開始等")

        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: referenceDate.addingTimeInterval(-5 * 60)),
                                for: try sessionID(of: app, in: manager))
        detail = refreshedMenu(attentionMenu).items.compactMap { $0.attributedTitle?.string }
            .first { $0.hasPrefix("App · ") }
        XCTAssertEqual(detail?.components(separatedBy: "\n").last, "等你授權 · 已等 5 分鐘")
    }

    func testFailedNoticeListedUnderNew() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        _ = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        XCTAssertTrue(manager.raiseAgentAlert(
            .failed(agentID: "a1", name: "reviewer", reason: "逾時"), for: try sessionID(of: app, in: manager)))
        let attentionMenu = AttentionMenu(manager: manager, now: { self.referenceDate })

        let titles = refreshedMenu(attentionMenu).items.map { $0.attributedTitle?.string ?? $0.title }

        XCTAssertEqual(titles.first, "新的（1）")
        XCTAssertTrue(titles[1].hasPrefix("App · "), titles[1])
        XCTAssertFalse(titles.contains { $0.hasPrefix("看過、仍在等你") })
    }

    func testEmptyMenuExplainsWhatAppearsHere() {
        let manager = makeManager()
        let attentionMenu = AttentionMenu(manager: manager, now: { self.referenceDate })

        let menu = refreshedMenu(attentionMenu)

        XCTAssertEqual(menu.items.prefix(2).map(\.title), [
            "沒有需要注意的終端機",
            "claude 在等你、回答完成、子代理失敗、長指令結束、響鈴或送出通知時會列在這裡",
        ])
        XCTAssertFalse(menu.items[0].isEnabled)
        XCTAssertFalse(menu.items[1].isEnabled)
        XCTAssertEqual(menu.items[2].title, "任務檢查失敗、等你審閱與讀不到狀態的窗格也會列在這裡")
        XCTAssertFalse(menu.items[2].isEnabled)
        XCTAssertEqual(menu.items.last?.title, "跳到下一個需要注意的終端機")
        XCTAssertEqual(menu.items.last?.isEnabled, false, "沒有下一站時停用")
    }

    func testCommandNoticeIsListed() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let appSession = try XCTUnwrap(engine.createdSessions.last)
        _ = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        appSession.foregroundArguments = ["make"]
        manager.refreshStatuses()
        appSession.foregroundArguments = ["-zsh"]
        appSession.simulateCommandFinished(exitCode: 1, duration: 12)
        let attentionMenu = AttentionMenu(manager: manager, now: { self.referenceDate })

        let menu = refreshedMenu(attentionMenu)

        let titles = menu.items.map { $0.attributedTitle?.string ?? $0.title }
        XCTAssertEqual(titles.first, "新的（1）")
        let noticeTitle = try XCTUnwrap(titles.first { $0.hasPrefix("App · ") })
        XCTAssertTrue(noticeTitle.components(separatedBy: "\n").last?.contains("指令失敗（結束碼 1，12 秒）：") == true, noticeTitle)
    }
}
