import AppKit
import XCTest
@testable import Splex

/// Inspector 的「作用中窗格」卡片：標題列是主對話（AI icon、標題、狀態），下面是子代理樹，資料來自 `AgentActivity`。
@MainActor
final class AgentSectionViewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_792_000_100)
    private let engine = FakeTerminalEngine()
    private let pane = AgentSectionView.PaneContext(tabNumber: 1, title: "App 內 supervisor 測試", codingAgent: .claude)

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

    private func activity(_ status: AgentActivity.Status?, subagents: [Subagent] = []) -> AgentActivity {
        AgentActivity(sessionId: "s1", status: status, statusChangedAt: now, lastAnswer: nil, subagents: subagents)
    }

    func testCardShowsMainConversationAndSubagents() throws {
        let section = AgentSectionView()
        section.show(.activity(sample), pane: pane, now: now)
        let texts = texts(in: section)
        for expected in ["作用中窗格 · Tab 1", "App 內 supervisor 測試", "WAIT", "10 秒前有動作",
                         "子代理", "1 執行中/2", "RUN", "FAIL", "Read App.swift", "建置失敗"] {
            XCTAssertTrue(texts.contains(expected), "缺少「\(expected)」")
        }
        for removed in ["CLAUDE CODE", "SUBAGENTS", "EVENTS", "建置 失敗", "讀程式 開始", "AGENTS"] {
            XCTAssertFalse(texts.contains(removed), "不該再有「\(removed)」")
        }
        let icon = try XCTUnwrap(descendants(of: NSImageView.self, in: section).first {
            $0.identifier?.rawValue == "codingAgentIcon"
        })
        XCTAssertFalse(icon.isHidden, "標題列前面是 AI CLI 的 icon")
        XCTAssertEqual(icon.toolTip, "Claude Code")
        let group = try XCTUnwrap(descendants(of: InspectorGroupView.self, in: section).first)
        XCTAssertEqual(group.accessibilityLabel(), "作用中窗格 · Tab 1")
    }

    /// 在等你是唯一的有色色塊（One Plate Rule）；RUN、IDLE 是彩色文字。
    func testMainBadgeIsPlateOnlyWhenWaiting() throws {
        let section = AgentSectionView()
        section.show(.activity(activity(.waiting("permission prompt"))), pane: pane, now: now)
        XCTAssertEqual(try mainBadge(in: section).indicator?.token, "WAIT")
        XCTAssertTrue(try mainBadge(in: section).isShowingPlate, "在等你時是色塊")

        section.show(.activity(activity(.busy)), pane: pane, now: now)
        XCTAssertEqual(try mainBadge(in: section).indicator?.token, "RUN")
        XCTAssertFalse(try mainBadge(in: section).isShowingPlate, "在忙時是文字")

        section.show(.activity(activity(.idle)), pane: pane, now: now)
        XCTAssertEqual(try mainBadge(in: section).indicator?.token, "IDLE")
        XCTAssertFalse(try mainBadge(in: section).isShowingPlate)

        section.show(.activity(activity(.idle, subagents: [running("r")])), pane: pane, now: now)
        XCTAssertEqual(try mainBadge(in: section).indicator?.token, "RUN", "有子代理在跑就不算閒置")
    }

    func testCardEmptyStates() {
        let section = AgentSectionView()
        section.show(.notAgent, pane: pane, now: now)
        XCTAssertTrue(visibleTexts(in: section).contains("這個窗格沒有執行 Claude Code 或 Codex。"))
        XCTAssertTrue(visibleTexts(in: section).contains("作用中窗格 · Tab 1"))
        XCTAssertFalse(visibleTexts(in: section).contains("App 內 supervisor 測試"), "不是 AI CLI 時只有一行說明")
        section.show(.noActivity, pane: pane, now: now)
        XCTAssertTrue(visibleTexts(in: section).contains("讀不到 Claude Code 的狀態。"))
        XCTAssertFalse(visibleTexts(in: section).contains("這個窗格沒有執行 Claude Code 或 Codex。"))

        let idleLonger = AgentActivity(sessionId: "s1", status: .idle, statusChangedAt: now.addingTimeInterval(-30),
                                       lastAnswer: "好了", subagents: [])
        section.show(.activity(idleLonger), pane: pane, now: now)
        let texts = visibleTexts(in: section)
        XCTAssertTrue(texts.contains("閒置 30 秒"))
        XCTAssertFalse(texts.contains("讀不到 Claude Code 的狀態。"))
        XCTAssertFalse(texts.contains("子代理"), "沒有子代理時整段不顯示")
        XCTAssertFalse(texts.contains("沒有子代理。"))
        XCTAssertTrue(descendants(of: TreeBranchView.self, in: section).filter { !$0.isHiddenOrHasHiddenAncestor }.isEmpty)
    }

    /// 長時間的 session 會累積幾十個子代理：執行中的排最前面，已結束的由新到舊只列幾筆，用樹狀線表示從屬。
    func testSubagentTreeShowsRunningFirstAndLimitsFinished() throws {
        let finished = (0..<6).map { index in
            Subagent(id: "d\(index)", name: "完成 \(index)", state: .completed, activity: "x",
                     startedAt: Date(timeIntervalSince1970: 1_792_000_000 + Double(index)),
                     lastActivityAt: Date(timeIntervalSince1970: 1_792_000_010 + Double(index)))
        }
        let runningAgent = running("正在跑")
        let section = AgentSectionView()
        section.show(.activity(activity(.busy, subagents: [runningAgent] + finished)), pane: pane, now: now)
        let texts = texts(in: section)
        let allNames = Set([runningAgent.name] + finished.map(\.name))
        XCTAssertEqual(texts.filter(allNames.contains), ["正在跑", "完成 5", "完成 4", "完成 3", "完成 2", "完成 1"])
        XCTAssertTrue(texts.contains("另有 1 個已結束"))
        XCTAssertTrue(texts.contains("1 執行中/7"), "數量是整個 session 的子代理，包含收起來的")

        let branches = descendants(of: TreeBranchView.self, in: section)
        XCTAssertEqual(branches.count, 7, "每列一個分支，包含「另有 N 個已結束」")
        XCTAssertEqual(branches.map(\.isLast), [false, false, false, false, false, false, true], "只有最後一列是 └")
    }

    /// 已結束的子代理第二行不顯示最後一個工具（常是 SubagentHandback 這種內部工具）；失敗的只顯示原因。
    func testFinishedSubagentsHideActivity() {
        func agent(_ id: String, _ state: Subagent.State, activity: String) -> Subagent {
            Subagent(id: id, name: "子代理 \(id)", state: state, activity: activity,
                     startedAt: Date(timeIntervalSince1970: 1_792_000_000), lastActivityAt: Date(timeIntervalSince1970: 1_792_000_050))
        }
        let section = AgentSectionView()
        section.show(.activity(activity(.busy, subagents: [
            agent("r", .running, activity: "Read App.swift"),
            agent("c", .completed, activity: "SubagentHandback"),
            agent("s", .stopped, activity: "Bash make"),
            agent("f", .failed("建置失敗"), activity: "Bash xcodebuild"),
            agent("n", .failed(nil), activity: "Grep TODO"),
        ])), pane: pane, now: now)
        let texts = texts(in: section)
        XCTAssertTrue(texts.contains("Read App.swift"), "執行中的顯示目前動作")
        XCTAssertTrue(texts.contains("建置失敗"), "失敗的顯示原因")
        for hidden in ["SubagentHandback", "Bash make", "Bash xcodebuild", "Grep TODO"] {
            XCTAssertFalse(texts.contains(hidden), "已結束的不顯示「\(hidden)」")
        }
        let badges = descendants(of: StatusBadge.self, in: section).filter { $0.identifier?.rawValue != "mainConversationStatus" }
        XCTAssertEqual(badges.compactMap(\.indicator?.token), ["RUN", "DONE", "STOP", "FAIL", "FAIL"], "子代理狀態用同一個狀態欄位")
        XCTAssertEqual(badges.map(\.style), Array(repeating: .full, count: 5))
    }

    /// 每列的語音名稱與 tooltip：名稱、狀態、經過時間；已結束的再加結束時間。
    func testSubagentRowAccessibilityLabel() throws {
        let section = AgentSectionView()
        section.show(.activity(sample), pane: pane, now: now)
        let rows = descendants(of: NSView.self, in: section).filter { $0.identifier?.rawValue == "subagentRow" }
        XCTAssertEqual(rows.count, 2)
        guard rows.count == 2 else { return }
        XCTAssertEqual(rows[0].accessibilityLabel(), "讀程式，執行中，1 分 40 秒，Read App.swift")
        XCTAssertEqual(rows[0].toolTip, "讀程式，執行中，1 分 40 秒")
        let endTime = Self.clockTime(Date(timeIntervalSince1970: 1_792_000_060))
        XCTAssertEqual(rows[1].accessibilityLabel(), "建置，失敗，50 秒，\(endTime) 結束，建置失敗")
        XCTAssertEqual(rows[1].toolTip, "建置，失敗，50 秒，\(endTime) 結束")
        XCTAssertTrue(rows.allSatisfy { $0.isAccessibilityElement() })
    }

    /// 標頭第二行：閒置時寫「閒置 N」，在忙或在等你時寫「N 前有動作」；幾秒內才動過就寫「剛剛有動作」。
    func testLastActionText() {
        let lastAction = Date(timeIntervalSince1970: 1_792_233_290)
        let soon = Date(timeIntervalSince1970: 1_792_233_291)
        let later = Date(timeIntervalSince1970: 1_792_233_320)
        XCTAssertEqual(AgentSectionView.lastActionText(since: lastAction, now: soon, isIdle: true), "剛剛有動作")
        XCTAssertEqual(AgentSectionView.lastActionText(since: lastAction, now: soon, isIdle: false), "剛剛有動作")
        XCTAssertEqual(AgentSectionView.lastActionText(since: lastAction, now: later, isIdle: true), "閒置 30 秒")
        XCTAssertEqual(AgentSectionView.lastActionText(since: lastAction, now: later, isIdle: false), "30 秒前有動作")
    }

    // MARK: - 在 Inspector 裡

    /// 卡片標題是作用中窗格所在的 Tab；窗格標題拿掉 Claude Code 加在前面的狀態符號（名冊也是）。
    func testInspectorShowsActivePaneWithCleanedTitle() throws {
        let (inspector, _) = try makeInspector(activity: sample)
        let section = try XCTUnwrap(descendants(of: AgentSectionView.self, in: inspector.view).first)
        let texts = texts(in: section)
        XCTAssertTrue(texts.contains("作用中窗格 · Tab 1"))
        XCTAssertTrue(texts.contains("App 內 supervisor 測試"))
        XCTAssertTrue(texts.contains("子代理"))
        XCTAssertFalse(texts.contains { $0.contains("◐") })

        let rosterRows = descendants(of: NSView.self, in: inspector.view).filter { $0.accessibilityRole() == .button }
        let rosterRow = try XCTUnwrap(rosterRows.first { ($0.accessibilityLabel() ?? "").hasPrefix("Tab 1，") })
        XCTAssertEqual(rosterRow.accessibilityLabel()?.hasPrefix("Tab 1，App 內 supervisor 測試，"), true, "名冊也用清理過的標題")
        XCTAssertFalse(self.texts(in: inspector.view).contains { $0.contains("◐") }, "Inspector 不顯示 Claude Code 的狀態符號")
        XCTAssertTrue(rosterRow.isAccessibilitySelected(), "作用中的窗格在名冊上是選取狀態（無彩灰底）")
    }

    // MARK: - Codex

    func testCodexPaneCardUsesCodexWording() {
        let section = AgentSectionView()
        let codexPane = AgentSectionView.PaneContext(tabNumber: 1, title: "codex", codingAgent: .codex)
        section.show(.noActivity, pane: codexPane, now: now)
        XCTAssertTrue(visibleTexts(in: section).contains("讀不到 Codex 的狀態。"))
        section.show(.noActivity, pane: pane, now: now)
        XCTAssertTrue(visibleTexts(in: section).contains("讀不到 Claude Code 的狀態。"))
        section.show(.notAgent, pane: codexPane, now: now)
        XCTAssertTrue(visibleTexts(in: section).contains("這個窗格沒有執行 Claude Code 或 Codex。"))
    }

    func testInspectorShowsCodexPaneActivity() throws {
        let codex = AgentActivity(sessionId: "th1", status: .busy, statusChangedAt: now, lastAnswer: nil, subagents: [
            Subagent(id: "c1", name: "Rawls（explorer）", state: .running, activity: "exec_command",
                     startedAt: now.addingTimeInterval(-10), lastActivityAt: now),
        ])
        let (inspector, _) = try makeInspector(activity: codex, agent: .codex)
        let section = try XCTUnwrap(descendants(of: AgentSectionView.self, in: inspector.view).first)
        let texts = texts(in: section)
        XCTAssertTrue(texts.contains("1 執行中/1"), "Codex 窗格也顯示子代理")
        XCTAssertTrue(texts.contains("Rawls（explorer）"))
        XCTAssertFalse(texts.contains { $0.hasPrefix("這個窗格沒有執行") })
    }

    func testInspectorHidesActivePaneCardWithoutWorkspace() throws {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true })
        let inspector = InspectorViewController(manager: manager)
        _ = inspector.view
        inspector.reload()
        let section = try XCTUnwrap(descendants(of: AgentSectionView.self, in: inspector.view).first)
        XCTAssertTrue(section.isHidden, "沒有 Workspace 時不顯示作用中窗格卡片")
    }

    /// Inspector 窄於 260pt 時：狀態欄位只有符號，子代理的經過時間移到 tooltip。
    func testCompactInspectorShowsGlyphBadgesWithoutElapsedTime() throws {
        let (inspector, _) = try makeInspector(activity: sample)
        layOut(inspector, width: 200, height: 700)
        let badges = descendants(of: StatusBadge.self, in: inspector.view).filter { !$0.isHiddenOrHasHiddenAncestor }
        XCTAssertFalse(badges.isEmpty)
        XCTAssertTrue(badges.allSatisfy { $0.style == .glyph }, "窄的時候狀態欄位只有符號")
        XCTAssertFalse(visibleTexts(in: inspector.view).contains(where: isElapsedTime), "經過時間移到 tooltip")

        layOut(inspector, width: 320, height: 700)
        let wideBadges = descendants(of: StatusBadge.self, in: inspector.view).filter { !$0.isHiddenOrHasHiddenAncestor }
        XCTAssertTrue(wideBadges.allSatisfy { $0.style == .full }, "變寬後換回完整的狀態欄位")
        XCTAssertTrue(visibleTexts(in: inspector.view).contains(where: isElapsedTime))
    }

    /// Inspector 用目前時間計算，所以只認格式（「50 秒」「1 分 2 秒」「3 小時 4 分」）。
    private func isElapsedTime(_ text: String) -> Bool {
        text.range(of: #"^\d+ (秒|分 \d+ 秒|小時 \d+ 分)$"#, options: .regularExpression) != nil
    }

    /// 內容少時卡片跟內容一樣高，下面留白；不再吃滿 Inspector 剩下的高度。
    func testActivePaneCardFitsItsContent() throws {
        let (inspector, _) = try makeInspector(activity: activity(.idle))
        layOut(inspector, width: 320, height: 700)
        let section = try XCTUnwrap(descendants(of: AgentSectionView.self, in: inspector.view).first)
        XCTAssertEqual(section.frame.height, section.fittingSize.height, accuracy: 1, "卡片高度等於內容高度")
        let frame = section.convert(section.bounds, to: inspector.view)
        XCTAssertGreaterThan(frame.minY, 300, "卡片下方留白")
    }

    /// 子代理多到放不下時，在卡片內捲動，卡片不超出 Inspector。
    func testActivePaneCardScrollsWhenSubagentsOverflow() throws {
        let many = (0..<40).map { running("子代理 \($0)") }
        let (inspector, _) = try makeInspector(activity: activity(.busy, subagents: many))
        layOut(inspector, width: 320, height: 500)
        let section = try XCTUnwrap(descendants(of: AgentSectionView.self, in: inspector.view).first)
        let frame = section.convert(section.bounds, to: inspector.view)
        XCTAssertGreaterThanOrEqual(frame.minY, -0.5, "卡片不超出 Inspector 下緣")
        let scroll = try XCTUnwrap(descendants(of: VerticalScrollView.self, in: section).first)
        XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).frame.height, scroll.frame.height + 1, "放不下的子代理在卡片內捲動")
    }

    // MARK: - 輔助

    private func running(_ name: String) -> Subagent {
        Subagent(id: name, name: name, state: .running, activity: "思考中",
                 startedAt: Date(timeIntervalSince1970: 1_792_000_000), lastActivityAt: now)
    }

    private func makeInspector(activity: AgentActivity, agent: CodingAgent = .claude) throws -> (InspectorViewController, WorkspaceManager) {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { $0 == "/work/a" })
        _ = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let session = try XCTUnwrap(engine.createdSessions.last)
        session.codingAgent = agent
        session.foregroundProcessID = 4242
        session.title = "◐ App 內 supervisor 測試"
        let inspector = InspectorViewController(manager: manager, agentActivity: { _ in activity })
        _ = inspector.view
        inspector.reload()
        return (inspector, manager)
    }

    private func layOut(_ inspector: InspectorViewController, width: CGFloat, height: CGFloat) {
        inspector.view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        inspector.view.layoutSubtreeIfNeeded()
        // 寬度改變後切換精簡版面會更動內容，再排一次。
        inspector.view.layoutSubtreeIfNeeded()
    }

    private func mainBadge(in section: AgentSectionView) throws -> StatusBadge {
        try XCTUnwrap(descendants(of: StatusBadge.self, in: section).first { $0.identifier?.rawValue == "mainConversationStatus" })
    }

    private static func clockTime(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    private func texts(in root: NSView) -> [String] {
        root.subviews.flatMap { subview in
            ((subview as? NSTextField).map { [$0.stringValue] } ?? []) + texts(in: subview)
        }
    }

    private func visibleTexts(in root: NSView) -> [String] {
        descendants(of: NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func descendants<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        root.subviews.flatMap { subview in ((subview as? T).map { [$0] } ?? []) + descendants(of: type, in: subview) }
    }
}
