import AppKit
import XCTest
@testable import Splex

/// AI CLI 用量：解析 Claude Code 快照與 Codex 紀錄、從暫存目錄讀檔、狀態列區段依設定顯示。
@MainActor
final class AgentUsageTests: XCTestCase {
    private var root: URL!
    private var savedProviders: Any?
    private let providersKey = "SplexUsageProviders"
    private var savedPromptDismissed: Any?
    private let promptDismissedKey = "SplexClaudeUsagePromptDismissed"

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SplexUsage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // 設定與 Debug App 共用 UserDefaults，測試結束後還原使用者的選擇。
        savedProviders = UserDefaults.standard.object(forKey: providersKey)
        UserDefaults.standard.removeObject(forKey: providersKey)
        savedPromptDismissed = UserDefaults.standard.object(forKey: promptDismissedKey)
        UserDefaults.standard.removeObject(forKey: promptDismissedKey)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        UserDefaults.standard.set(savedProviders, forKey: providersKey)
        UserDefaults.standard.set(savedPromptDismissed, forKey: promptDismissedKey)
        try await super.tearDown()
    }

    private let claudeSnapshot = """
    {"updated_at":1792230970,"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1792240000},\
    "seven_day":{"used_percentage":41.2,"resets_at":1792800000}}}
    """

    private func codexLine(timestamp: String, primary: Double, secondary: Double) -> String {
        """
        {"timestamp":"\(timestamp)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex",\
        "primary":{"used_percent":\(primary),"window_minutes":300,"resets_at":1792240000},\
        "secondary":{"used_percent":\(secondary),"window_minutes":10080,"resets_at":1792589961}}}}
        """
    }

    // MARK: - 解析

    func testParsesClaudeSnapshot() throws {
        let usage = try XCTUnwrap(AgentUsageParser.claude(from: Data(claudeSnapshot.utf8), fileDate: Date()))
        XCTAssertEqual(usage.fiveHour, AgentUsageWindow(usedPercent: 23.5, resetsAt: Date(timeIntervalSince1970: 1_792_240_000)))
        XCTAssertEqual(usage.weekly?.usedPercent, 41.2)
        XCTAssertEqual(usage.updatedAt, Date(timeIntervalSince1970: 1_792_230_970))
        XCTAssertNil(AgentUsageParser.claude(from: Data(#"{"rate_limits":{}}"#.utf8), fileDate: Date()), "沒有任何區間時不算有資料")
    }

    func testParsesLastCodexRateLimitsAndSkipsPartialFirstLine() throws {
        let tail = [
            #"t_count","rate_limits":{"primary":{"used_percent":99"#,  // 從檔案中間開始讀的半行
            codexLine(timestamp: "2026-10-16T01:00:00.000Z", primary: 10, secondary: 20),
            #"{"timestamp":"2026-10-16T01:05:00.000Z","type":"response_item","payload":{}}"#,
            codexLine(timestamp: "2026-10-16T02:00:00.123Z", primary: 34, secondary: 56),
        ].joined(separator: "\n")
        let usage = try XCTUnwrap(AgentUsageParser.codex(fromRolloutTail: tail, fileDate: Date()))
        XCTAssertEqual(usage.fiveHour?.usedPercent, 34, "取最後一筆")
        XCTAssertEqual(usage.weekly?.usedPercent, 56, "10080 分鐘是每週")
        XCTAssertEqual(usage.weekly?.resetsAt, Date(timeIntervalSince1970: 1_792_589_961))
        XCTAssertEqual(usage.weekly?.observedAt, usage.updatedAt, "收到時間是用量事件的時間")
        XCTAssertEqual(usage.fiveHour?.observedAt, usage.updatedAt)
        XCTAssertNil(AgentUsageParser.codex(fromRolloutTail: #"{"type":"response_item"}"#, fileDate: Date()))
    }

    func testExpiredWindowShowsZeroPercent() {
        let window = AgentUsageWindow(usedPercent: 87, resetsAt: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(AgentUsageStatusView.displayedPercent(window, now: Date(timeIntervalSince1970: 200)), 0)
        XCTAssertEqual(AgentUsageStatusView.displayedPercent(window, now: Date(timeIntervalSince1970: 50)), 87)
        XCTAssertEqual(AgentUsageStatusView.color(forPercent: 87), .systemRed)
        XCTAssertEqual(AgentUsageStatusView.color(forPercent: 60), .systemOrange)
        XCTAssertEqual(AgentUsageStatusView.color(forPercent: 10), .labelColor)
    }

    // MARK: - 不退回舊數字

    private func window(_ percent: Double, resetsAt seconds: TimeInterval?) -> AgentUsageWindow {
        AgentUsageWindow(usedPercent: percent, resetsAt: seconds.map(Date.init(timeIntervalSince1970:)))
    }

    private func usage(_ fiveHour: AgentUsageWindow?, _ weekly: AgentUsageWindow?, updatedAt seconds: TimeInterval) -> AgentUsage {
        AgentUsage(provider: .claude, fiveHour: fiveHour, weekly: weekly, updatedAt: Date(timeIntervalSince1970: seconds))
    }

    func testFresherWindowComparesResetTimeThenPercent() {
        let current = window(30, resetsAt: 10_000)
        XCTAssertEqual(AgentUsageWindow.fresher(window(45, resetsAt: 10_000), than: current)?.usedPercent, 45, "同一個區間用量上升")
        XCTAssertEqual(AgentUsageWindow.fresher(window(20, resetsAt: 10_000), than: current)?.usedPercent, 30, "同一個區間百分比變低是舊數字")
        XCTAssertEqual(AgentUsageWindow.fresher(window(20, resetsAt: 10_000 + 120), than: current)?.usedPercent, 30,
                       "重設時間差不到 10 分鐘仍算同一個區間")
        XCTAssertEqual(AgentUsageWindow.fresher(window(70, resetsAt: 10_000 - 18_000), than: current)?.usedPercent, 30,
                       "上一個區間的數字再高也不採用")
        XCTAssertEqual(AgentUsageWindow.fresher(window(2, resetsAt: 10_000 + 18_000), than: current)?.usedPercent, 2,
                       "新的區間剛開始，百分比低也要採用")
        XCTAssertEqual(AgentUsageWindow.fresher(nil, than: current), current, "讀到的沒有這個區間時保留")
        XCTAssertEqual(AgentUsageWindow.fresher(current, than: nil), current)
        XCTAssertEqual(AgentUsageWindow.fresher(window(5, resetsAt: nil), than: current)?.usedPercent, 5, "沒有重設時間無從比較，用新讀到的")
    }

    /// 兩邊都知道收到時間時，較晚收到的就是現況：涵蓋時間到自然重設與手動提前重設。
    func testFresherWindowPrefersLaterObservation() {
        func seen(_ percent: Double, resetsAt reset: TimeInterval, at observed: TimeInterval?) -> AgentUsageWindow {
            AgentUsageWindow(usedPercent: percent, resetsAt: Date(timeIntervalSince1970: reset),
                             observedAt: observed.map(Date.init(timeIntervalSince1970:)))
        }
        let pinned = seen(100, resetsAt: 600_000, at: 1_000)
        XCTAssertEqual(AgentUsageWindow.fresher(seen(0, resetsAt: 600_000, at: 2_000), than: pinned)?.usedPercent, 0,
                       "手動重設、重設時間不變：較晚收到的 0% 取代 100%")
        XCTAssertEqual(AgentUsageWindow.fresher(seen(0, resetsAt: 500_000, at: 2_000), than: pinned)?.usedPercent, 0,
                       "手動重設、重設時間提早：仍採用較晚收到的")
        XCTAssertEqual(AgentUsageWindow.fresher(seen(3, resetsAt: 1_200_000, at: 2_000), than: pinned)?.usedPercent, 3,
                       "時間到自然重設：新區間由較晚收到的 session 帶來")

        let current = seen(0, resetsAt: 600_000, at: 2_000)
        XCTAssertEqual(AgentUsageWindow.fresher(seen(100, resetsAt: 600_000, at: 1_500), than: current), current,
                       "很久沒對話的 session 帶來的 100% 擋下")
        XCTAssertEqual(AgentUsageWindow.fresher(seen(80, resetsAt: 1_200_000, at: 1_500), than: current), current,
                       "較早收到的數字就算重設時間較晚也擋下")
        XCTAssertEqual(AgentUsageWindow.fresher(seen(100, resetsAt: 600_000, at: nil), than: current), current,
                       "不知道何時收到的數字蓋不掉已知時間的")
        XCTAssertEqual(AgentUsageWindow.fresher(current, than: window(100, resetsAt: 600_000)), current,
                       "舊格式快照沒有收到時間：換成新數字")
        XCTAssertEqual(AgentUsageWindow.fresher(seen(20, resetsAt: 600_000, at: 2_000), than: seen(40, resetsAt: 600_000, at: 2_000))?.usedPercent,
                       40, "收到時間相同時沿用舊規則，同一個區間取較高的")
    }

    /// 截圖的情況：畫面上是新 session 的「5h 6%  7d 28%」，舊 session 寫進來「5h 沒資料、7d 19%」。
    func testUsageKeepsDisplayedNumbersWhenReadingOlderSession() {
        let displayed = usage(window(6, resetsAt: 20_000), window(28, resetsAt: 600_000), updatedAt: 1_000)
        let older = usage(nil, window(19, resetsAt: 600_000), updatedAt: 1_030)
        XCTAssertEqual(older.keepingFresher(than: displayed), displayed, "數字與更新時間都不變，太久沒更新時照樣變淡")

        let newer = usage(window(9, resetsAt: 20_000), window(19, resetsAt: 600_000), updatedAt: 1_060)
        let merged = newer.keepingFresher(than: displayed)
        XCTAssertEqual(merged.fiveHour?.usedPercent, 9, "採用較新的區間")
        XCTAssertEqual(merged.weekly?.usedPercent, 28, "舊的區間仍擋下")
        XCTAssertEqual(merged.updatedAt, Date(timeIntervalSince1970: 1_060), "有採用就更新時間")

        XCTAssertEqual(older.keepingFresher(than: nil), older, "畫面上還沒有數字時直接顯示")
    }

    /// Pro 方案（`plan_type` 是 `prolite`）只有每週區間：`primary` 是 10080 分鐘、`secondary` 是 null。
    func testCodexProRecordHasOnlyWeeklyWindow() throws {
        let line = #"{"timestamp":"2026-12-14T08:07:15.795Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":2.0,"window_minutes":10080,"resets_at":1797836486},"secondary":null,"plan_type":"prolite"}}}"#
        let usage = try XCTUnwrap(AgentUsageParser.codex(fromRolloutTail: line, fileDate: Date()))
        XCTAssertNil(usage.fiveHour)
        XCTAssertEqual(usage.weekly?.usedPercent, 2)
    }

    /// Codex 每筆紀錄都列出目前方案的全部區間：換方案後照最新一筆顯示，不留下前一個方案的區間。
    func testCodexUsageFollowsLatestRecordWhenPlanChanges() {
        func codex(_ fiveHour: AgentUsageWindow?, _ weekly: AgentUsageWindow?, at seconds: TimeInterval) -> AgentUsage {
            AgentUsage(provider: .codex, fiveHour: fiveHour, weekly: weekly, updatedAt: Date(timeIntervalSince1970: seconds))
        }
        func seen(_ percent: Double, resetsAt: TimeInterval, at seconds: TimeInterval) -> AgentUsageWindow {
            AgentUsageWindow(usedPercent: percent, resetsAt: Date(timeIntervalSince1970: resetsAt),
                             observedAt: Date(timeIntervalSince1970: seconds))
        }
        let plus = codex(seen(97, resetsAt: 5_000, at: 1_000), seen(37, resetsAt: 600_000, at: 1_000), at: 1_000)
        let pro = codex(nil, seen(2, resetsAt: 900_000, at: 2_000), at: 2_000)

        XCTAssertEqual(pro.keepingFresher(than: plus), pro, "升級 Pro：5h 變成沒有資料（顯示「—」）")
        XCTAssertEqual(plus.keepingFresher(than: pro), pro, "較舊的紀錄不會蓋掉畫面上的數字")

        let backToPlus = codex(seen(4, resetsAt: 20_000, at: 3_000), seen(3, resetsAt: 900_000, at: 3_000), at: 3_000)
        XCTAssertEqual(backToPlus.keepingFresher(than: pro), backToPlus, "換回 Plus：5h 回來")
    }

    /// 定時讀取讀到舊 session 寫的快照時，狀態列維持原本的數字；同一區間用量上升時照常更新。
    func testStatusViewIgnoresOlderSnapshot() throws {
        let reader = try makeReader()
        AgentUsagePreferences.setEnabled(false, for: .codex)
        let usageSource = AgentUsageSource(reader: reader, claudeConnection: try makeConnection())
        let view = AgentUsageStatusView(usageSource: usageSource, refreshInterval: 3600, now: { Date(timeIntervalSince1970: 1_792_230_000) })
        refresh(view)
        XCTAssertEqual(view.usages.first?.fiveHour?.usedPercent, 23.5)

        try #"{"updated_at":1792231000,"rate_limits":{"seven_day":{"used_percentage":12,"resets_at":1792800000}}}"#
            .write(to: reader.claudeSnapshot, atomically: true, encoding: .utf8)
        refresh(view)
        let segment = try XCTUnwrap(view.arrangedSubviews.first as? NSStackView)
        XCTAssertEqual(descendants(of: NSTextField.self, in: segment).map(\.stringValue), ["5h 24%  7d 41%"], "不退回舊數字")
        XCTAssertEqual(view.usages.first?.updatedAt, Date(timeIntervalSince1970: 1_792_230_970), "更新時間也不被舊數字刷新")

        try claudeSnapshot.replacingOccurrences(of: "41.2", with: "47")
            .write(to: reader.claudeSnapshot, atomically: true, encoding: .utf8)
        refresh(view)
        XCTAssertEqual(view.usages.first?.weekly?.usedPercent, 47, "新數字照常更新")
    }

    /// 每週額度被手動提前重設（重設時間不變、百分比變低）時，狀態列跟著較晚收到的數字走，不必重開 Splex。
    func testStatusViewFollowsManualReset() throws {
        let reader = try makeReader()
        AgentUsagePreferences.setEnabled(false, for: .codex)
        let usageSource = AgentUsageSource(reader: reader, claudeConnection: try makeConnection())
        let view = AgentUsageStatusView(usageSource: usageSource, refreshInterval: 3600, now: { Date(timeIntervalSince1970: 1_792_230_000) })
        func writeSnapshot(weekly: Int, observedAt: Int) throws {
            try #"{"updated_at":\#(observedAt),"rate_limits":{"seven_day":{"used_percentage":\#(weekly),"resets_at":1792800000,"observed_at":\#(observedAt)}}}"#
                .write(to: reader.claudeSnapshot, atomically: true, encoding: .utf8)
        }
        try writeSnapshot(weekly: 100, observedAt: 1_792_229_000)
        refresh(view)
        XCTAssertEqual(view.usages.first?.weekly?.usedPercent, 100)

        try writeSnapshot(weekly: 0, observedAt: 1_792_229_900)
        refresh(view)
        XCTAssertEqual(view.usages.first?.weekly?.usedPercent, 0, "較晚收到的 0% 取代畫面上的 100%")

        try writeSnapshot(weekly: 100, observedAt: 1_792_229_500)
        refresh(view)
        XCTAssertEqual(view.usages.first?.weekly?.usedPercent, 0, "較早收到的舊數字不會蓋回去")
    }

    // MARK: - 讀檔

    /// 最新的 Codex 紀錄沒有用量事件（剛開的 session）時，往前找上一份有的。
    func testReaderFindsLatestCodexRolloutWithUsage() throws {
        let reader = try makeReader()
        let usage = try XCTUnwrap(reader.read(.codex))
        XCTAssertEqual(usage.fiveHour?.usedPercent, 34)
        XCTAssertEqual(try XCTUnwrap(reader.read(.claude)).fiveHour?.usedPercent, 23.5)
    }

    // MARK: - 狀態列與設定

    func testStatusViewShowsEnabledProvidersOnly() throws {
        let usageSource = AgentUsageSource(reader: try makeReader(), claudeConnection: try makeConnection())
        let view = AgentUsageStatusView(usageSource: usageSource, now: { Date(timeIntervalSince1970: 1_792_230_000) })
        refresh(view)
        XCTAssertEqual(view.usages.map(\.provider), [.claude, .codex], "預設全部顯示")
        XCTAssertFalse(view.isHidden)
        let segments = view.arrangedSubviews.compactMap { $0 as? NSStackView }
        XCTAssertEqual(segments.map { descendants(of: NSTextField.self, in: $0).map(\.stringValue) },
                       [["5h 24%  7d 41%"], ["5h 34%  7d 56%"]], "5h 與 7d 之間用空白區隔，不用「·」")
        XCTAssertEqual(segments.map { descendants(of: NSImageView.self, in: $0).first?.image }, [CodingAgent.claude.icon, CodingAgent.codex.icon],
                       "名稱換成官方標誌")
        XCTAssertTrue(segments[0].accessibilityLabel()?.hasPrefix("Claude：5 小時 24%") == true, "VoiceOver 仍念出名稱")

        AgentUsagePreferences.setEnabled(false, for: .codex)
        refresh(view)
        XCTAssertEqual(view.usages.map(\.provider), [.claude])

        AgentUsagePreferences.setEnabled(false, for: .claude)
        refresh(view)
        XCTAssertTrue(view.isHidden, "都沒勾選時整段隱藏")
    }

    /// 某個區間沒有資料時顯示「—」佔位，兩家格式一致、寬度不跳動；超過 `staleInterval` 沒更新的那家整段變淡。
    func testMissingWindowKeepsPlaceAndStaleUsageDims() throws {
        let reader = try makeReader()
        try #"{"updated_at":1792230970,"rate_limits":{"seven_day":{"used_percentage":41.2,"resets_at":1792800000}}}"#
            .write(to: reader.claudeSnapshot, atomically: true, encoding: .utf8)
        AgentUsagePreferences.setEnabled(false, for: .codex)

        var now = Date(timeIntervalSince1970: 1_792_230_970 + 60)
        let usageSource = AgentUsageSource(reader: reader, claudeConnection: try makeConnection())
        let view = AgentUsageStatusView(usageSource: usageSource, refreshInterval: 3600, now: { now })
        refresh(view)
        var segment = try XCTUnwrap(view.arrangedSubviews.first as? NSStackView)
        XCTAssertEqual(descendants(of: NSTextField.self, in: segment).map(\.stringValue), ["5h —  7d 41%"], "缺的區間佔位")
        XCTAssertTrue(segment.accessibilityLabel()?.contains("5 小時沒有資料") == true)
        XCTAssertEqual(segment.alphaValue, 1, "剛更新的數字不變淡")

        now = Date(timeIntervalSince1970: 1_792_230_970 + AgentUsageStatusView.staleInterval + 60)
        refresh(view)
        segment = try XCTUnwrap(view.arrangedSubviews.first as? NSStackView)
        XCTAssertLessThan(segment.alphaValue, 1, "太久沒更新時變淡")
        XCTAssertTrue(segment.toolTip?.contains("超過 10 分鐘沒有更新") == true, segment.toolTip ?? "")

        let button = try XCTUnwrap(view.arrangedSubviews.last as? NSButton)
        XCTAssertEqual(button.contentTintColor, .tertiaryLabelColor, "↻ 比數字淡，不搶注意力")
        XCTAssertGreaterThan(view.customSpacing(after: segment), view.spacing, "↻ 與數字拉開距離")
    }

    /// 定時讀取之間數字可能落後，最右邊的 ↻ 按鈕按下就立刻重讀；整段隱藏時按鈕跟著隱藏。
    func testRefreshButtonRereadsUsageImmediately() throws {
        let reader = try makeReader()
        let usageSource = AgentUsageSource(reader: reader, claudeConnection: try makeConnection())
        let view = AgentUsageStatusView(usageSource: usageSource, refreshInterval: 3600, now: { Date(timeIntervalSince1970: 1_792_230_000) })
        refresh(view)
        let button = try XCTUnwrap(view.arrangedSubviews.last as? NSButton, "↻ 放在最右邊")
        XCTAssertEqual(button.toolTip, "重新整理用量")
        XCTAssertEqual(button.accessibilityLabel(), "重新整理用量")

        try claudeSnapshot.replacingOccurrences(of: "23.5", with: "61")
            .write(to: reader.claudeSnapshot, atomically: true, encoding: .utf8)
        button.performClick(nil)

        waitUntil("按下後立刻讀到新數字") { view.usages.first?.fiveHour?.usedPercent == 61 }
        XCTAssertTrue((view.arrangedSubviews.last as? NSButton)?.isEnabled == true, "讀完後可以再按")

        AgentUsagePreferences.setEnabled(false, for: .claude)
        AgentUsagePreferences.setEnabled(false, for: .codex)
        refresh(view)
        XCTAssertTrue(view.isHidden, "沒有用量時整段（含按鈕）隱藏")
    }

    func testMainWindowAndSettingsReadUsageFromInjectedHome() throws {
        let fixture = AgentUsageHomeFixture(home: home)
        let claudeFolder = home.appending(path: ".claude")
        let snapshot = claudeFolder.appending(path: "splex-usage.json")
        let rollout = home.appending(path: ".codex/sessions/2026/10/15/rollout-usage.jsonl")
        for folder in [claudeFolder, rollout.deletingLastPathComponent()] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let settings = ["statusLine": ["type": "command", "command": ClaudeUsageConnection.statusLineCommand]]
        try JSONSerialization.data(withJSONObject: settings).write(to: claudeFolder.appending(path: "settings.json"))
        try "#!/bin/sh\n".write(to: claudeFolder.appending(path: "splex-statusline.sh"), atomically: true, encoding: .utf8)
        let now = Int(Date().timeIntervalSince1970)
        try """
        {"updated_at":\(now),"rate_limits":{"five_hour":{"used_percentage":23},"seven_day":{"used_percentage":41}}}
        """.write(to: snapshot, atomically: true, encoding: .utf8)
        try #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":34,"window_minutes":300},"secondary":{"used_percent":56,"window_minutes":10080}}}}"#
            .write(to: rollout, atomically: true, encoding: .utf8)

        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()), autosaver: nil,
            locateConversation: { _ in nil })
        _ = try manager.createWorkspace(name: "Usage", workingDirectory: root.path, linkToProject: false)
        let issueList = makeIssueListDoubles()
        let gitHub = makeGitHubSettingsDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: fixture.agentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver,
            gitHubPreferences: gitHub.preferences, gitHubTokenReader: gitHub.tokenReader,
            issueListDefaults: issueList.defaults)
        defer { controller.window?.orderOut(nil) }

        let status = try XCTUnwrap(descendants(of: AgentUsageStatusView.self, in: controller.window?.contentView).first)
        refresh(status)
        XCTAssertEqual(visibleLabelTexts(in: status), ["5h 23%  7d 41%", "5h 34%  7d 56%"], "狀態列讀取注入的用量快照與紀錄")
        XCTAssertEqual(status.claudeState, .connected(hasData: true), "狀態列讀取注入的 Claude 設定與腳本")

        controller.showSettings(nil)
        let settingsWindow = try XCTUnwrap(controller.settingsWindow)
        defer { settingsWindow.close() }
        let settingsContent = try XCTUnwrap(settingsWindow.contentView)
        let codexEmptyNote = "還沒有 Codex 的用量紀錄。"
        let updated = visibleLabelTexts(in: settingsContent)
        XCTAssertTrue(updated.contains("已接上"), "設定視窗讀到已接上的 Claude 設定與用量")
        XCTAssertFalse(updated.contains(codexEmptyNote), "設定視窗讀到注入的 Codex 用量")

        try FileManager.default.removeItem(at: snapshot)
        try FileManager.default.removeItem(at: rollout)
        controller.showSettings(nil)
        let emptied = visibleLabelTexts(in: settingsContent)
        XCTAssertTrue(emptied.contains(ClaudeUsageConnectionPrompt.connectedWaitingNotice), "Claude 快照移除後顯示等待用量")
        XCTAssertTrue(emptied.contains(codexEmptyNote), "Codex 紀錄移除後顯示沒有用量")
    }

    func testSettingsCheckboxesToggleProviders() throws {
        let gitHub = makeGitHubSettingsDoubles()
        let settings = SettingsWindowController(
            usageSource: try makeUsageSource(),
            gitHubPreferences: gitHub.preferences, gitHubTokenReader: gitHub.tokenReader)
        settings.showWindow(nil)
        defer { settings.close() }
        let codex = try XCTUnwrap(descendants(of: NSButton.self, in: settings.window?.contentView).first { $0.title == "Codex" })
        XCTAssertEqual(codex.state, .on)
        codex.performClick(nil)
        XCTAssertEqual(AgentUsagePreferences.enabledProviders, [.claude])
        codex.performClick(nil)
        XCTAssertEqual(AgentUsagePreferences.enabledProviders, [.claude, .codex])
    }

    func testSettingsExplainsProviderWithoutData() throws {
        let gitHub = makeGitHubSettingsDoubles()
        let settings = SettingsWindowController(
            usageSource: try makeUsageSource(), usageReader: { _ in nil },
            gitHubPreferences: gitHub.preferences, gitHubTokenReader: gitHub.tokenReader)
        defer { settings.close() }
        let codexText = "還沒有 Codex 的用量紀錄。"

        settings.showWindow(nil)
        var texts = visibleLabelTexts(in: settings.window?.contentView)
        XCTAssertTrue(texts.contains { $0.contains("還沒接上 Claude Code") })
        XCTAssertFalse(texts.contains { $0.contains("需要 statusline 寫出") })
        XCTAssertTrue(texts.contains { $0.contains(codexText) })

        let codex = try XCTUnwrap(descendants(of: NSButton.self, in: settings.window?.contentView).first { $0.title == "Codex" })
        codex.performClick(nil)
        texts = visibleLabelTexts(in: settings.window?.contentView)
        XCTAssertFalse(texts.contains { $0.contains(codexText) }, "取消勾選後不再說明")

        let claude = try XCTUnwrap(descendants(of: NSButton.self, in: settings.window?.contentView).first { $0.title == "Claude Code" })
        claude.performClick(nil)
        texts = visibleLabelTexts(in: settings.window?.contentView)
        XCTAssertFalse(texts.contains { $0.contains("還沒接上 Claude Code") }, "取消勾選 Claude Code 就不顯示那一行")
        XCTAssertNil(connectionButton(in: settings), "也不顯示按鈕")
    }

    func testSettingsShowsConnectionStates() throws {
        let claudeFolder = home.appending(path: ".claude")
        let claudeUsage = AgentUsage(provider: .claude, fiveHour: nil, weekly: nil, updatedAt: Date())
        var hasData = false
        let gitHub = makeGitHubSettingsDoubles()
        let usageSource = AgentUsageHomeFixture(home: home).source
        let connection = usageSource.claudeConnection
        let settings = SettingsWindowController(
            usageSource: usageSource, usageReader: { $0 == .claude && hasData ? claudeUsage : nil },
            gitHubPreferences: gitHub.preferences, gitHubTokenReader: gitHub.tokenReader)
        defer { settings.close() }

        func check(_ text: String, button: String?, _ message: String) {
            settings.showWindow(nil)
            let texts = visibleLabelTexts(in: settings.window?.contentView)
            XCTAssertTrue(texts.contains { $0.contains(text) }, "\(message)：缺少「\(text)」")
            XCTAssertEqual(connectionButton(in: settings)?.title, button, message)
        }

        check("沒有偵測到 Claude Code", button: nil, "沒有 ~/.claude")

        try FileManager.default.createDirectory(at: claudeFolder, withIntermediateDirectories: true)
        let outcome = ClaudeUsageConnectionPrompt.run(connection: connection, present: { _ in .alertFirstButtonReturn })
        XCTAssertEqual(outcome, .connected)
        hasData = false
        check(ClaudeUsageConnectionPrompt.connectedWaitingNotice, button: "中斷連接", "已接上、還沒資料")
        hasData = true
        check("已接上", button: "中斷連接", "已接上、有資料")

        try #"{"statusLine":{"type":"command","command":"echo mine"}}"#
            .write(to: claudeFolder.appending(path: "settings.json"), atomically: true, encoding: .utf8)
        check("statusline 已被改掉，用量不會再更新", button: "重新接上", "被改掉")

        try FileManager.default.removeItem(at: claudeFolder.appending(path: "splex-statusline-original.json"))
        check("目前由你自己的 statusline 提供", button: "接上 Claude Code", "自己的 statusline")
    }

    func testSettingsConnectAndDisconnect() throws {
        let gitHub = makeGitHubSettingsDoubles()
        var promptCount = 0
        let settings = SettingsWindowController(
            usageSource: try makeUsageSource(), usageReader: { _ in nil },
            claudePrompt: { connection in
                promptCount += 1
                return ClaudeUsageConnectionPrompt.run(connection: connection, present: { _ in .alertFirstButtonReturn })
            },
            gitHubPreferences: gitHub.preferences, gitHubTokenReader: gitHub.tokenReader)
        defer { settings.close() }
        settings.showWindow(nil)
        XCTAssertEqual(connectionButton(in: settings)?.title, "接上 Claude Code")

        connectionButton(in: settings)?.performClick(nil)
        XCTAssertEqual(promptCount, 1)
        XCTAssertTrue(visibleLabelTexts(in: settings.window?.contentView).contains { $0.contains(ClaudeUsageConnectionPrompt.connectedWaitingNotice) })
        XCTAssertEqual(connectionButton(in: settings)?.title, "中斷連接")

        connectionButton(in: settings)?.performClick(nil)
        XCTAssertEqual(promptCount, 1, "中斷連接不經過確認視窗")
        XCTAssertEqual(connectionButton(in: settings)?.title, "接上 Claude Code")
        let settingsData = try Data(contentsOf: home.appending(path: ".claude/settings.json"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: settingsData) as? [String: Any])
        XCTAssertNil(object["statusLine"])
    }

    /// 狀態列聽 `AgentUsagePreferences.didChange` 重新整理；設定頁按完接上／中斷連接後要馬上更新。
    func testSettingsConnectionButtonsNotifyStatusBar() throws {
        let gitHub = makeGitHubSettingsDoubles()
        let settings = SettingsWindowController(
            usageSource: try makeUsageSource(), usageReader: { _ in nil },
            claudePrompt: { ClaudeUsageConnectionPrompt.run(connection: $0, present: { _ in .alertFirstButtonReturn }) },
            gitHubPreferences: gitHub.preferences, gitHubTokenReader: gitHub.tokenReader)
        defer { settings.close() }
        settings.showWindow(nil)

        let connected = expectation(forNotification: AgentUsagePreferences.didChange, object: nil)
        connectionButton(in: settings)?.performClick(nil)
        wait(for: [connected], timeout: 1)
        XCTAssertEqual(connectionButton(in: settings)?.title, "中斷連接")

        let disconnected = expectation(forNotification: AgentUsagePreferences.didChange, object: nil)
        connectionButton(in: settings)?.performClick(nil)
        wait(for: [disconnected], timeout: 1)
        XCTAssertEqual(connectionButton(in: settings)?.title, "接上 Claude Code")
    }

    func testSettingsDisconnectFailureShowsErrorAlert() throws {
        let gitHub = makeGitHubSettingsDoubles()
        var alerts: [NSAlert] = []
        let settings = SettingsWindowController(
            usageSource: try makeUsageSource(), usageReader: { _ in nil },
            claudePrompt: { ClaudeUsageConnectionPrompt.run(connection: $0, present: { _ in .alertFirstButtonReturn }) },
            claudeErrorPresenter: { alerts.append($0) },
            gitHubPreferences: gitHub.preferences, gitHubTokenReader: gitHub.tokenReader)
        defer { settings.close() }
        settings.showWindow(nil)
        connectionButton(in: settings)?.performClick(nil)
        try "壞掉".write(to: home.appending(path: ".claude/settings.json"), atomically: true, encoding: .utf8)
        connectionButton(in: settings)?.performClick(nil)
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(alerts.first?.informativeText, ClaudeUsageConnectionError.unreadableSettings.message)
    }

    // MARK: - 啟用用量（狀態列提示與確認視窗）

    func testStatusViewOffersConnectWhenNotConnected() throws {
        AgentUsagePreferences.setEnabled(false, for: .codex)
        let view = makeView(connection: try makeConnection())
        refresh(view)
        XCTAssertEqual(view.claudeState, .notConnected)
        XCTAssertFalse(view.isHidden)
        let button = try XCTUnwrap(descendants(of: NSButton.self, in: view).first { $0.title == "啟用用量" })
        XCTAssertEqual(button.toolTip, "讓 Splex 接上 Claude Code 的 statusline，就能在這裡看到 5 小時與每週用量")
        XCTAssertFalse(button.isBordered)
        XCTAssertEqual(button.accessibilityLabel(), "啟用用量")
    }

    func testDeclineHidesConnectOffer() throws {
        AgentUsagePreferences.setEnabled(false, for: .codex)
        let view = makeView(connection: try makeConnection(), prompt: { _ in .declined })
        refresh(view)
        let button = try XCTUnwrap(descendants(of: NSButton.self, in: view).first { $0.title == "啟用用量" })
        button.performClick(nil)
        XCTAssertTrue(AgentUsagePreferences.isClaudePromptDismissed)
        waitUntil("按下「不要」後提示消失") { view.isHidden }
        XCTAssertFalse(descendants(of: NSButton.self, in: view).contains { $0.title == "啟用用量" })
    }

    func testAcceptConnectsAndShowsPlaceholder() throws {
        AgentUsagePreferences.setEnabled(false, for: .codex)
        let connection = try makeConnection()
        let view = makeView(connection: connection, prompt: {
            ClaudeUsageConnectionPrompt.run(connection: $0, present: { _ in .alertFirstButtonReturn })
        })
        refresh(view)
        let button = try XCTUnwrap(descendants(of: NSButton.self, in: view).first { $0.title == "啟用用量" })
        button.performClick(nil)

        XCTAssertEqual(connection.currentStatusLineCommand(), ClaudeUsageConnection.statusLineCommand)
        waitUntil("接上後顯示佔位") { view.claudeState == .connected(hasData: false) }
        let segment = try XCTUnwrap(view.arrangedSubviews.first as? NSStackView)
        XCTAssertEqual(descendants(of: NSTextField.self, in: segment).map(\.stringValue), ["5h —  7d —"])
        XCTAssertTrue(segment.toolTip?.contains("已接上") == true, segment.toolTip ?? "")
        XCTAssertTrue(segment.toolTip?.contains(ClaudeUsageConnectionPrompt.restartNotice) == true)
        XCTAssertFalse(descendants(of: NSButton.self, in: view).contains { $0.title == "啟用用量" })
    }

    func testOverriddenStatusLineAddsHint() throws {
        AgentUsagePreferences.setEnabled(false, for: .codex)
        let connection = try makeConnection()
        try connection.connect()
        let settings = home.appending(path: ".claude/settings.json")
        try #"{"statusLine":{"type":"command","command":"echo mine"}}"#.write(to: settings, atomically: true, encoding: .utf8)
        let usageSource = AgentUsageSource(reader: try makeReader(), claudeConnection: connection)
        let view = AgentUsageStatusView(
            usageSource: usageSource, refreshInterval: 3600, now: { Date(timeIntervalSince1970: 1_792_230_000) })
        refresh(view)
        XCTAssertEqual(view.claudeState, .overridden)
        let segment = try XCTUnwrap(view.arrangedSubviews.first as? NSStackView)
        XCTAssertTrue(segment.toolTip?.contains("statusline 已被改掉，到設定頁重新接上") == true, segment.toolTip ?? "")
        XCTAssertTrue(segment.toolTip?.contains("Claude：5 小時") == true, "原本的 tooltip 仍在")
    }

    func testConfirmAlertText() {
        let alert = ClaudeUsageConnectionPrompt.makeConfirmAlert(for: .modifySettings(hasOriginalStatusLine: true, backsUpSettings: true))
        XCTAssertEqual(alert.messageText, "讓 Splex 接上 Claude Code 的狀態列？")
        let text = alert.informativeText
        XCTAssertTrue(text.contains("Splex 會修改 ~/.claude/settings.json 的 statusLine，讓 Claude Code 把 5 小時與每週用量交給 Splex。"))
        XCTAssertTrue(text.contains("你原本的狀態列會照常顯示。"))
        XCTAssertTrue(text.contains("改之前會備份成 settings.json.splex-backup，之後可以在 Splex 設定裡中斷連接，還原原本的設定。"))
        XCTAssertTrue(text.contains("已經開著的 claude 要重開才會生效。"))
        XCTAssertEqual(alert.buttons.map(\.title), ["啟用", "不要"])

        let without = ClaudeUsageConnectionPrompt.makeConfirmAlert(for: .modifySettings(hasOriginalStatusLine: false, backsUpSettings: true))
        XCTAssertFalse(without.informativeText.contains("你原本的狀態列會照常顯示"))

        let noSettings = ClaudeUsageConnectionPrompt.makeConfirmAlert(for: .modifySettings(hasOriginalStatusLine: false, backsUpSettings: false))
        XCTAssertFalse(noSettings.informativeText.contains("備份"), "沒有 settings.json 就沒有東西可備份")
        XCTAssertTrue(noSettings.informativeText.contains("之後可以在 Splex 設定裡中斷連接，還原原本的設定。"))
        XCTAssertTrue(noSettings.informativeText.contains("已經開著的 claude 要重開才會生效。"))
    }

    /// settings.json 已經指向 Splex、只是轉接腳本不見時，接上只補腳本，確認視窗不能說會改 settings.json。
    func testRestoreScriptAlertDoesNotClaimToModifySettings() {
        let alert = ClaudeUsageConnectionPrompt.makeConfirmAlert(for: .restoreScript)
        XCTAssertEqual(alert.messageText, "讓 Splex 補回 Claude Code 的轉接腳本？")
        let text = alert.informativeText
        XCTAssertFalse(text.contains("Splex 會修改 ~/.claude/settings.json"), text)
        XCTAssertFalse(text.contains("備份"), text)
        XCTAssertTrue(text.contains("不會修改 settings.json"), text)
        XCTAssertTrue(text.contains("~/.claude/splex-statusline.sh"), text)
        XCTAssertEqual(alert.buttons.map(\.title), ["補回", "不要"])
    }

    func testRunRestoresMissingScriptWithRestoreAlert() throws {
        let connection = try makeConnection()
        let settingsURL = home.appending(path: ".claude/settings.json")
        let settings = Data(#"{"statusLine":{"command":"sh \"$HOME/.claude/splex-statusline.sh\"","type":"command"}}"#.utf8)
        try settings.write(to: settingsURL)
        var texts: [String] = []

        let outcome = ClaudeUsageConnectionPrompt.run(connection: connection) { alert in
            texts.append(alert.informativeText)
            return .alertFirstButtonReturn
        }

        XCTAssertEqual(outcome, .connected)
        XCTAssertEqual(texts.count, 1, "補回成功不跳錯誤視窗")
        XCTAssertTrue(texts.first?.contains("不會修改 settings.json") ?? false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appending(path: ".claude/splex-statusline.sh").path))
        XCTAssertEqual(try Data(contentsOf: settingsURL), settings)
    }

    func testRunMentionsBackupOnlyWithSettingsFile() throws {
        let connection = try makeConnection()
        var texts: [String] = []
        let decline: (NSAlert) -> NSApplication.ModalResponse = { alert in
            texts.append(alert.informativeText)
            return .alertSecondButtonReturn
        }

        XCTAssertEqual(ClaudeUsageConnectionPrompt.run(connection: connection, present: decline), .declined)
        try "{}".write(to: home.appending(path: ".claude/settings.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(ClaudeUsageConnectionPrompt.run(connection: connection, present: decline), .declined)

        XCTAssertEqual(texts.count, 2)
        XCTAssertFalse(texts.first?.contains("備份") ?? true)
        XCTAssertTrue(texts.last?.contains("settings.json.splex-backup") ?? false)
    }

    func testRunShowsErrorWhenSettingsInvalid() throws {
        let connection = try makeConnection()
        try "not json".write(to: home.appending(path: ".claude/settings.json"), atomically: true, encoding: .utf8)
        var alerts: [NSAlert] = []
        let outcome = ClaudeUsageConnectionPrompt.run(connection: connection, present: { alert in
            alerts.append(alert)
            return .alertFirstButtonReturn
        })
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(alerts.count, 2)
        XCTAssertEqual(alerts.last?.informativeText, ClaudeUsageConnectionError.unreadableSettings.message)
    }

    // MARK: - 輔助

    private static let connectionButtonTitles = ["接上 Claude Code", "中斷連接", "重新接上"]

    private func connectionButton(in settings: SettingsWindowController) -> NSButton? {
        descendants(of: NSButton.self, in: settings.window?.contentView)
            .first { Self.connectionButtonTitles.contains($0.title) && !$0.isHiddenOrHasHiddenAncestor }
    }

    private func visibleLabelTexts(in root: NSView?) -> [String] {
        descendants(of: NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    /// 暫存目錄裡的 Claude 快照與兩天的 Codex 紀錄：較新的一天沒有用量事件。
    private func makeReader() throws -> AgentUsageReader {
        let claude = root.appendingPathComponent("splex-usage.json")
        try claudeSnapshot.write(to: claude, atomically: true, encoding: .utf8)
        let sessions = root.appendingPathComponent("sessions")
        let older = sessions.appendingPathComponent("2026/10/15/rollout-a.jsonl")
        let newer = sessions.appendingPathComponent("2026/10/16/rollout-b.jsonl")
        for url in [older, newer] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try codexLine(timestamp: "2026-10-15T02:00:00.000Z", primary: 34, secondary: 56).write(to: older, atomically: true, encoding: .utf8)
        try #"{"timestamp":"2026-10-16T01:00:00.000Z","type":"session_meta","payload":{}}"#.write(to: newer, atomically: true, encoding: .utf8)
        return AgentUsageReader(claudeSnapshot: claude, codexSessions: sessions)
    }

    private var home: URL { root.appending(path: "home") }

    /// 暫存假 HOME 的 `~/.claude`：有資料夾、沒有 Splex 的接上紀錄，有快照時就是 `.ownStatusLine`。
    private func makeUsageSource() throws -> AgentUsageSource {
        try FileManager.default.createDirectory(at: home.appending(path: ".claude"), withIntermediateDirectories: true)
        return AgentUsageHomeFixture(home: home).source
    }

    private func makeConnection() throws -> ClaudeUsageConnection {
        try makeUsageSource().claudeConnection
    }

    /// 沒有任何快照與 Codex 紀錄的讀取器，用來走「還沒接上」。
    private func makeView(
        connection: ClaudeUsageConnection,
        prompt: @escaping (ClaudeUsageConnection) -> ClaudeUsageConnectionPrompt.Outcome = { _ in .declined }
    ) -> AgentUsageStatusView {
        let reader = AgentUsageReader(
            claudeSnapshot: root.appending(path: "none/splex-usage.json"), codexSessions: root.appending(path: "none/sessions"))
        let usageSource = AgentUsageSource(reader: reader, claudeConnection: connection)
        return AgentUsageStatusView(
            usageSource: usageSource, refreshInterval: 3600, now: { Date(timeIntervalSince1970: 1_792_230_000) }, prompt: prompt)
    }

    private func refresh(_ view: AgentUsageStatusView) {
        let done = expectation(description: "讀取完成")
        view.refresh { done.fulfill() }
        wait(for: [done], timeout: 5)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }
}
