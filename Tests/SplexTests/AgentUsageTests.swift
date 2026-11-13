import AppKit
import XCTest
@testable import Splex

/// AI CLI 用量：解析 Claude Code 快照與 Codex 紀錄、從暫存目錄讀檔、狀態列區段依設定顯示。
@MainActor
final class AgentUsageTests: XCTestCase {
    private var root: URL!
    private var savedProviders: Any?
    private let providersKey = "SplexUsageProviders"

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SplexUsage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // 設定與 Debug App 共用 UserDefaults，測試結束後還原使用者的選擇。
        savedProviders = UserDefaults.standard.object(forKey: providersKey)
        UserDefaults.standard.removeObject(forKey: providersKey)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        UserDefaults.standard.set(savedProviders, forKey: providersKey)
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
        let view = AgentUsageStatusView(reader: try makeReader(), now: { Date(timeIntervalSince1970: 1_792_230_000) })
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
        let view = AgentUsageStatusView(reader: reader, refreshInterval: 3600, now: { now })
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
        let view = AgentUsageStatusView(reader: reader, refreshInterval: 3600, now: { Date(timeIntervalSince1970: 1_792_230_000) })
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

    func testSettingsCheckboxesToggleProviders() throws {
        let gitHub = makeGitHubSettingsDoubles()
        let settings = SettingsWindowController(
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
        let claudeUsage = AgentUsage(provider: .claude, fiveHour: nil, weekly: nil, updatedAt: Date())
        var claudeHasData = false
        let gitHub = makeGitHubSettingsDoubles()
        let settings = SettingsWindowController(usageReader: { provider in
            provider == .claude && claudeHasData ? claudeUsage : nil
        }, gitHubPreferences: gitHub.preferences, gitHubTokenReader: gitHub.tokenReader)
        defer { settings.close() }
        let claudeText = "目前讀不到 Claude Code 用量：需要 statusline 寫出 ~/.claude/splex-usage.json"
        let codexText = "目前讀不到 Codex 用量：~/.codex/sessions 沒有紀錄"

        settings.showWindow(nil)
        var texts = visibleLabelTexts(in: settings.window?.contentView)
        XCTAssertTrue(texts.contains { $0.contains(claudeText) })
        XCTAssertTrue(texts.contains { $0.contains(codexText) })

        claudeHasData = true
        settings.showWindow(nil)
        texts = visibleLabelTexts(in: settings.window?.contentView)
        XCTAssertFalse(texts.contains { $0.contains(claudeText) }, "有資料就不說讀不到")
        XCTAssertTrue(texts.contains { $0.contains(codexText) })

        let codex = try XCTUnwrap(descendants(of: NSButton.self, in: settings.window?.contentView).first { $0.title == "Codex" })
        codex.performClick(nil)
        texts = visibleLabelTexts(in: settings.window?.contentView)
        XCTAssertFalse(texts.contains { $0.contains(codexText) }, "取消勾選後不再說明")
    }

    // MARK: - 輔助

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
