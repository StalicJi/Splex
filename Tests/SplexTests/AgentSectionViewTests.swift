import AppKit
import XCTest
@testable import Splex

/// Inspector 的 AGENTS 區塊：主對話狀態、子代理與最近事件，資料來自 `AgentActivity`。
@MainActor
final class AgentSectionViewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_792_000_100)
    private let engine = FakeTerminalEngine()

    private var sample: AgentActivity {
        AgentActivity(
            sessionId: "s1", status: .waiting("permission prompt"), statusChangedAt: Date(timeIntervalSince1970: 1_792_000_090),
            lastAnswer: nil,
            subagents: [
                Subagent(id: "a1", name: "讀程式", state: .running, activity: "Read App.swift",
                         startedAt: Date(timeIntervalSince1970: 1_792_000_000), lastActivityAt: Date(timeIntervalSince1970: 1_792_000_050)),
                Subagent(id: "a3", name: "建置", state: .failed("建置失敗"), activity: "Bash 執行建置",
                         startedAt: Date(timeIntervalSince1970: 1_792_000_010), lastActivityAt: Date(timeIntervalSince1970: 1_792_000_060)),
            ])
    }

    func testSectionShowsMainStatusSubagentsAndEvents() throws {
        let section = AgentSectionView()
        section.show(.activity(sample), now: now)
        let texts = texts(in: section)
        for expected in ["CLAUDE CODE", "WAIT", "SUBAGENTS", "RUN", "FAIL", "Read App.swift", "建置失敗", "EVENTS", "建置 失敗"] {
            XCTAssertTrue(texts.contains(expected), "缺少「\(expected)」")
        }
        let subagentsTitle = try XCTUnwrap(texts.firstIndex(of: "SUBAGENTS"))
        XCTAssertEqual(texts[subagentsTitle + 1], "2", "小標題旁是子代理數量")
        XCTAssertTrue(texts.contains("10 秒前有動作"), "在等你時不算閒置")
        for removed in ["AGENTS", "TASKS", "ATTENTION", "SUGGESTED ACTION", "BLOCK"] {
            XCTAssertFalse(texts.contains(removed), "不該再有「\(removed)」")
        }
    }

    func testSectionEmptyStates() {
        let section = AgentSectionView()
        section.show(.notClaude, now: now)
        XCTAssertTrue(texts(in: section).contains("這個窗格沒有執行 Claude Code。"))
        section.show(.noActivity, now: now)
        XCTAssertTrue(texts(in: section).contains("讀不到 Claude Code 的狀態。"))
        XCTAssertFalse(texts(in: section).contains { $0.contains("agent-supervisor") }, "不再提示安裝 mod")

        let idle = AgentActivity(sessionId: "s1", status: .idle, statusChangedAt: now, lastAnswer: "好了", subagents: [])
        section.show(.activity(idle), now: now)
        XCTAssertTrue(texts(in: section).contains("沒有子代理。"))
        XCTAssertTrue(texts(in: section).contains("IDLE"))
        let idleLonger = AgentActivity(sessionId: "s1", status: .idle, statusChangedAt: now.addingTimeInterval(-30),
                                       lastAnswer: "好了", subagents: [])
        section.show(.activity(idleLonger), now: now)
        XCTAssertTrue(texts(in: section).contains("閒置 30 秒"))
    }

    /// 長時間的 session 會累積幾十個子代理：執行中的排最前面，已結束的由新到舊只列幾筆。
    func testSubagentsShowRunningFirstAndLimitFinished() throws {
        let finished = (0..<7).map { index in
            Subagent(id: "d\(index)", name: "完成 \(index)", state: .completed, activity: "x",
                     startedAt: Date(timeIntervalSince1970: 1_792_000_000 + Double(index)),
                     lastActivityAt: Date(timeIntervalSince1970: 1_792_000_010 + Double(index)))
        }
        let runningAgent = Subagent(id: "r", name: "正在跑", state: .running, activity: "x",
                                    startedAt: Date(timeIntervalSince1970: 1_791_000_000), lastActivityAt: now)
        let activity = AgentActivity(sessionId: "s1", status: .busy, statusChangedAt: now, lastAnswer: nil,
                                     subagents: [runningAgent] + finished)
        let section = AgentSectionView()
        section.show(.activity(activity), now: now)
        let allNames = Set([runningAgent.name] + finished.map(\.name))
        let names = texts(in: section).filter(allNames.contains)
        XCTAssertEqual(names, ["正在跑", "完成 6", "完成 5", "完成 4", "完成 3", "完成 2"])
        XCTAssertTrue(texts(in: section).contains("另有 2 個已結束"))
        let texts = texts(in: section)
        let subagentsTitle = try XCTUnwrap(texts.firstIndex(of: "SUBAGENTS"))
        XCTAssertEqual(texts[subagentsTitle + 1], "8", "數量是整個 session 的子代理，包含收起來的")
    }

    /// 已結束的子代理第二行不顯示最後一個工具（常是 SubagentHandback 這種內部工具）；失敗的只顯示原因。
    func testFinishedSubagentsHideActivity() {
        func agent(_ id: String, _ state: Subagent.State, activity: String) -> Subagent {
            Subagent(id: id, name: "子代理 \(id)", state: state, activity: activity,
                     startedAt: Date(timeIntervalSince1970: 1_792_000_000), lastActivityAt: Date(timeIntervalSince1970: 1_792_000_050))
        }
        let activity = AgentActivity(sessionId: "s1", status: .busy, statusChangedAt: now, lastAnswer: nil, subagents: [
            agent("r", .running, activity: "Read App.swift"),
            agent("c", .completed, activity: "SubagentHandback"),
            agent("s", .stopped, activity: "Bash make"),
            agent("f", .failed("建置失敗"), activity: "Bash xcodebuild"),
            agent("n", .failed(nil), activity: "Grep TODO"),
        ])
        let section = AgentSectionView()
        section.show(.activity(activity), now: now)
        let texts = texts(in: section)
        XCTAssertTrue(texts.contains("Read App.swift"), "執行中的顯示目前動作")
        XCTAssertTrue(texts.contains("建置失敗"), "失敗的顯示原因")
        for hidden in ["SubagentHandback", "Bash make", "Bash xcodebuild", "Grep TODO"] {
            XCTAssertFalse(texts.contains(hidden), "已結束的不顯示「\(hidden)」")
        }
    }

    /// 標頭右側：閒置時寫「閒置 N」，在忙或在等你時寫「N 前有動作」；幾秒內才動過就寫「剛剛有動作」。
    func testLastActionText() {
        let lastAction = Date(timeIntervalSince1970: 1_792_233_290)
        let soon = Date(timeIntervalSince1970: 1_792_233_291)
        let later = Date(timeIntervalSince1970: 1_792_233_320)
        XCTAssertEqual(AgentSectionView.lastActionText(since: lastAction, now: soon, isIdle: true), "剛剛有動作")
        XCTAssertEqual(AgentSectionView.lastActionText(since: lastAction, now: soon, isIdle: false), "剛剛有動作")
        XCTAssertEqual(AgentSectionView.lastActionText(since: lastAction, now: later, isIdle: true), "閒置 30 秒")
        XCTAssertEqual(AgentSectionView.lastActionText(since: lastAction, now: later, isIdle: false), "30 秒前有動作")
    }

    func testInspectorShowsActivePaneActivity() throws {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { $0 == "/work/a" })
        _ = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let session = try XCTUnwrap(engine.createdSessions.last)
        session.codingAgent = .claude
        session.foregroundProcessID = 4242
        let activity = sample
        let inspector = InspectorViewController(manager: manager, agentActivity: { _ in activity })
        _ = inspector.view
        inspector.refreshAgents()
        let section = try XCTUnwrap(descendants(of: AgentSectionView.self, in: inspector.view).first)
        XCTAssertTrue(texts(in: section).contains("SUBAGENTS"))
    }

    // MARK: - 輔助

    private func texts(in root: NSView) -> [String] {
        root.subviews.flatMap { subview in
            ((subview as? NSTextField).map { [$0.stringValue] } ?? []) + texts(in: subview)
        }
    }

    private func descendants<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        root.subviews.flatMap { subview in ((subview as? T).map { [$0] } ?? []) + descendants(of: type, in: subview) }
    }
}
