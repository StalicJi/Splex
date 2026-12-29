import AppKit
import XCTest
@testable import Splex

/// AI CLI 用量：解析 Claude Code 快照與 Codex 紀錄、從暫存目錄讀檔、標題列用量依設定顯示。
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

        XCTAssertEqual(pro.keepingFresher(than: plus), pro, "升級 Pro：5h 變成沒有資料")
        XCTAssertEqual(plus.keepingFresher(than: pro), pro, "較舊的紀錄不會蓋掉畫面上的數字")

        let backToPlus = codex(seen(4, resetsAt: 20_000, at: 3_000), seen(3, resetsAt: 900_000, at: 3_000), at: 3_000)
        XCTAssertEqual(backToPlus.keepingFresher(than: pro), backToPlus, "換回 Plus：5h 回來")
    }

    func testCodexCapsuleFollowsPlanChangesAcrossRolloutRecords() throws {
        let fixture = AgentUsageHomeFixture(home: home)
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-16T01:02:00Z"))
        try FileManager.default.createDirectory(at: fixture.titlebarRollout.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let view = AgentUsageStatusView(usageSource: fixture.source, now: { now })
        let plus = codexLine(timestamp: "2026-10-16T01:00:00.000Z", primary: 56, secondary: 40)
        let pro = #"{"timestamp":"2026-10-16T01:01:00.000Z","rate_limits":{"limit_id":"codex","plan_type":"prolite","primary":{"used_percent":2,"window_minutes":10080}}}"#
        let backToPlus = codexLine(timestamp: "2026-10-16T01:02:00.000Z", primary: 56, secondary: 40)

        try plus.write(to: fixture.titlebarRollout, atomically: true, encoding: .utf8)
        refresh(view)
        assertCapsuleProviders([.codex], in: view)
        XCTAssertEqual(visibleLabelTexts(in: view), ["5h 56%  7d 40%"])

        try [plus, pro].joined(separator: "\n").write(to: fixture.titlebarRollout, atomically: true, encoding: .utf8)
        refresh(view)
        assertCapsuleProviders([.codex], in: view)
        XCTAssertEqual(visibleLabelTexts(in: view), ["7d 2%"])
        let button = try XCTUnwrap(view.arrangedSubviews.first as? NSButton)
        for detail in [button.toolTip, button.accessibilityLabel()] {
            let detail = try XCTUnwrap(detail)
            XCTAssertTrue(detail.contains("每週 2%"))
            for absent in ["5h", "5 小時", "沒有資料"] { XCTAssertFalse(detail.contains(absent), detail) }
        }

        try [plus, pro, backToPlus].joined(separator: "\n").write(to: fixture.titlebarRollout, atomically: true, encoding: .utf8)
        refresh(view)
        assertCapsuleProviders([.codex], in: view)
        XCTAssertEqual(visibleLabelTexts(in: view), ["5h 56%  7d 40%"])
    }

    func testCodexCapsuleKeepsAndNamesWindowsByRecordedDuration() throws {
        let fixture = AgentUsageHomeFixture(home: home)
        let now = Date()
        try FileManager.default.createDirectory(at: fixture.titlebarRollout.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)

        func check(_ windows: String, label: String, details: String) throws {
            try #"{"rate_limits":{\#(windows)}}"#.write(to: fixture.titlebarRollout, atomically: true, encoding: .utf8)
            let view = AgentUsageStatusView(usageSource: fixture.source, now: { now })
            refresh(view)
            let button = try XCTUnwrap(view.arrangedSubviews.first as? NSButton)
            assertCapsuleProviders([.codex], in: view)
            XCTAssertEqual(visibleLabelTexts(in: button), [label])
            XCTAssertTrue(try XCTUnwrap(button.toolTip).contains(details), button.toolTip ?? "")
            XCTAssertEqual(button.accessibilityLabel(), button.toolTip)
        }

        try check(#""primary":{"used_percent":60,"window_minutes":43200}"#,
                  label: "30d 60%", details: "30 天 60%")
        try check(#""primary":{"used_percent":60,"window_minutes":43200},"secondary":{"used_percent":40,"window_minutes":10080}"#,
                  label: "7d 40%  30d 60%", details: "每週 40%；30 天 60%")
        try check(#""primary":{"used_percent":30},"secondary":{"used_percent":20}"#,
                  label: "5h 30%  7d 20%", details: "5 小時 30%；每週 20%")
        try check(#""primary":{"used_percent":25,"window_minutes":720},"secondary":{"used_percent":35,"window_minutes":1440}"#,
                  label: "12h 25%  1d 35%", details: "12 小時 25%；1 天 35%")
        try check(#""primary":{"used_percent":25,"window_minutes":299},"secondary":{"used_percent":35,"window_minutes":10079}"#,
                  label: "5h 25%  7d 35%", details: "5 小時 25%；每週 35%")
    }

    func testStatusLegendSampleColumnsFitEveryRow() throws {
        let controller = StatusLegendWindowController()
        let window = try XCTUnwrap(controller.window)
        let content = try XCTUnwrap(window.contentView as? NSStackView)
        content.layoutSubtreeIfNeeded()
        let samples = content.arrangedSubviews.compactMap { $0 as? NSStackView }.flatMap { section in
            section.arrangedSubviews.dropFirst().compactMap { ($0 as? NSStackView)?.arrangedSubviews.first }
        }
        let dataLabels = samples.compactMap { $0 as? NSTextField }.filter { $0.font == Typography.data }
        let sshSamples = samples.compactMap { $0 as? NSStackView }
        XCTAssertEqual(dataLabels.count, 6)
        XCTAssertEqual(sshSamples.count, 2)
        XCTAssertLessThanOrEqual(content.bounds.width, 460)
        let firstDataLabel = try XCTUnwrap(dataLabels.first)
        let dataColumnWidth = firstDataLabel.alignmentRect(forFrame: firstDataLabel.frame).width
        for sample in samples {
            let name = (sample as? NSTextField)?.stringValue ?? String(describing: type(of: sample))
            XCTAssertLessThanOrEqual(sample.intrinsicContentSize.width, sample.bounds.width, name)
        }
        for sample in (dataLabels as [NSView]) + sshSamples {
            XCTAssertEqual(sample.alignmentRect(forFrame: sample.frame).width, dataColumnWidth, accuracy: 0.5)
        }
    }

    /// 定時讀取讀到舊 session 寫的快照時，標題列維持原本的數字；同一區間用量上升時照常更新。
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
        let segment = try XCTUnwrap(view.arrangedSubviews.first as? NSButton)
        assertCapsuleProviders([.claude], in: view)
        XCTAssertEqual(descendants(of: NSTextField.self, in: segment).map(\.stringValue), ["5h 24%  7d 41%"], "不退回舊數字")
        XCTAssertEqual(view.usages.first?.updatedAt, Date(timeIntervalSince1970: 1_792_230_970), "更新時間也不被舊數字刷新")

        try claudeSnapshot.replacingOccurrences(of: "41.2", with: "47")
            .write(to: reader.claudeSnapshot, atomically: true, encoding: .utf8)
        refresh(view)
        XCTAssertEqual(view.usages.first?.weekly?.usedPercent, 47, "新數字照常更新")
    }

    /// 每週額度被手動提前重設（重設時間不變、百分比變低）時，標題列跟著較晚收到的數字走，不必重開 Splex。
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

    // MARK: - 標題列與設定

    func testFullUsageCapsulesShareLayoutWithCenteredProviderLogos() throws {
        let fixture = AgentUsageHomeFixture(home: home)
        try fixture.writeTitlebarUsage()
        let view = AgentUsageStatusView(usageSource: fixture.source)
        refresh(view)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 48))
        host.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            view.centerYAnchor.constraint(equalTo: host.centerYAnchor),
        ])
        host.layoutSubtreeIfNeeded()

        assertCapsuleProviders([.claude, .codex], in: view)
        XCTAssertEqual(visibleLabelTexts(in: view), ["5h 42%  7d 18%", "7d 60%"])
        XCTAssertEqual(view.arrangedSubviews.count, 2)
        for (button, agent) in zip(view.arrangedSubviews, [CodingAgent.claude, .codex]) {
            let ring = try XCTUnwrap(descendants(of: AgentUsageRingView.self, in: button).first)
            let label = try XCTUnwrap(descendants(of: NSTextField.self, in: button).first)
            let ringFrame = ring.convert(ring.bounds, to: button)
            let labelParent = try XCTUnwrap(label.superview)
            let labelFrame = labelParent.convert(label.alignmentRect(forFrame: label.frame), to: button)
            XCTAssertEqual(button.bounds.height, 24, accuracy: 0.5)
            XCTAssertEqual(ringFrame.width, 18, accuracy: 0.5)
            XCTAssertEqual(ringFrame.height, 18, accuracy: 0.5)
            XCTAssertEqual(ringFrame.minX, 3, accuracy: 0.5)
            XCTAssertEqual(ringFrame.minY, 3, accuracy: 0.5)
            XCTAssertEqual(labelFrame.minX - ringFrame.maxX, 4, accuracy: 0.5)
            XCTAssertEqual(button.bounds.maxX - labelFrame.maxX, 6, accuracy: 0.5)

            let logo = try XCTUnwrap(descendants(of: AgentUsageLogoView.self, in: ring).first)
            XCTAssertEqual(try XCTUnwrap(logo.image), try XCTUnwrap(agent.icon))
            XCTAssertFalse(logo.isHiddenOrHasHiddenAncestor)
            let logoFrame = logo.convert(logo.bounds, to: ring)
            XCTAssertEqual(logoFrame.width, 10, accuracy: 0.5)
            XCTAssertEqual(logoFrame.height, 10, accuracy: 0.5)
            XCTAssertEqual(logoFrame.midX, ring.bounds.midX, accuracy: 0.5)
            XCTAssertEqual(logoFrame.midY, ring.bounds.midY, accuracy: 0.5)
        }
    }

    func testClaudeEmptyCapsuleKeepsItsLogoWhenOfferingConnectionOrWaiting() throws {
        AgentUsagePreferences.enabledProviders = [.claude]
        let connection = try makeConnection()
        let view = makeView(connection: connection)
        refresh(view)

        func checkForms(text: String, compactWidth: CGFloat) throws {
            let button = try XCTUnwrap(view.arrangedSubviews.first as? NSButton)
            for (width, tabWidth, texts) in [(800.0, 240.0, [text]), (compactWidth, 160.0, [text]), (100.0, 0.0, [])] {
                XCTAssertEqual(view.fit(in: width), tabWidth)
                XCTAssertEqual(visibleLabelTexts(in: button), texts)
                let ring = try XCTUnwrap(descendants(of: AgentUsageRingView.self, in: button).first)
                XCTAssertNil(ring.percent)
                XCTAssertTrue(button.accessibilityLabel()?.localizedCaseInsensitiveContains("Claude") == true)
                let logo = try XCTUnwrap(descendants(of: AgentUsageLogoView.self, in: ring).first)
                XCTAssertEqual(try XCTUnwrap(logo.image), try XCTUnwrap(CodingAgent.claude.icon))
                XCTAssertFalse(logo.isHiddenOrHasHiddenAncestor)
            }
        }

        try checkForms(text: "啟用用量", compactWidth: 280)
        XCTAssertEqual(ClaudeUsageConnectionPrompt.run(connection: connection, present: { _ in .alertFirstButtonReturn }),
                       .connected)
        refresh(view)
        try checkForms(text: "—", compactWidth: 220)
    }

    func testLogoTintTracksAppearanceWhileRingTracksUsage() throws {
        let fixture = AgentUsageHomeFixture(home: home)
        let now = Date()
        try fixture.writeTitlebarUsage(now: now)
        let view = AgentUsageStatusView(usageSource: fixture.source, now: { now })
        view.appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        refresh(view)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 48))
        host.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            view.centerYAnchor.constraint(equalTo: host.centerYAnchor),
        ])
        host.layoutSubtreeIfNeeded()
        let rings = descendants(of: AgentUsageRingView.self, in: view)
        XCTAssertEqual(rings.count, 2)
        let claude = try XCTUnwrap(descendants(of: AgentUsageLogoView.self, in: rings.first).first)
        let codex = try XCTUnwrap(descendants(of: AgentUsageLogoView.self, in: rings.last).first)
        let darkCodex = try renderedLogoColor(codex)
        let darkClaude = try renderedLogoColor(claude)

        for (percent, expectedStroke) in [(49, TechAccent.color), (50, NSColor.systemOrange),
                                          (80, NSColor.systemRed), (100, NSColor.systemRed)] {
            try fixture.writeTitlebarCodexUsage(percent: percent)
            refresh(view)
            XCTAssertEqual(rings.last?.percent, percent)
            XCTAssertEqual(rings.last?.strokeColor(), expectedStroke)
            XCTAssertEqual(try renderedLogoColor(codex), darkCodex)
            XCTAssertEqual(try renderedLogoColor(claude), darkClaude)
        }

        view.appearance = try XCTUnwrap(NSAppearance(named: .aqua))
        let lightCodex = try renderedLogoColor(codex)
        XCTAssertGreaterThan(darkCodex.relativeLuminance, 0.5)
        XCTAssertLessThan(lightCodex.relativeLuminance, 0.5)
        XCTAssertEqual(try renderedLogoColor(claude), darkClaude)
        XCTAssertEqual(darkClaude.redComponent, 217 / 255, accuracy: 0.03)
        XCTAssertEqual(darkClaude.greenComponent, 119 / 255, accuracy: 0.03)
        XCTAssertEqual(darkClaude.blueComponent, 87 / 255, accuracy: 0.03)
    }

    private func renderedLogoColor(_ logo: AgentUsageLogoView) throws -> NSColor {
        let width = Int(logo.bounds.width * 2)
        let height = Int(logo.bounds.height * 2)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: 2, y: 2)
        context.cgContext.clear(logo.bounds)
        logo.draw(logo.bounds)

        var sample = NSColor.clear
        for y in 0..<height {
            for x in 0..<width {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                   color.alphaComponent > sample.alphaComponent {
                    sample = color
                }
            }
        }
        XCTAssertGreaterThan(sample.alphaComponent, 0.5, "標誌有實際繪製的像素")
        return sample.resolvedSRGB
    }

    func testStatusViewShowsEnabledProvidersOnly() throws {
        let usageSource = AgentUsageSource(reader: try makeReader(), claudeConnection: try makeConnection())
        let view = AgentUsageStatusView(usageSource: usageSource, now: { Date(timeIntervalSince1970: 1_792_230_000) })
        refresh(view)
        XCTAssertEqual(view.usages.map(\.provider), [.claude, .codex], "預設全部顯示")
        XCTAssertFalse(view.isHidden)
        let segments = view.arrangedSubviews.compactMap { $0 as? NSButton }
        assertCapsuleProviders([.claude, .codex], in: view)
        XCTAssertEqual(segments.map { visibleLabelTexts(in: $0) }, [["5h 24%  7d 41%"], ["5h 34%  7d 56%"]])
        XCTAssertEqual(descendants(of: AgentUsageRingView.self, in: view).map(\.percent), [41, 56])
        XCTAssertTrue(segments.first?.accessibilityLabel()?.hasPrefix("Claude：5 小時 24%") == true, "VoiceOver 念出名稱與兩個時段")

        AgentUsagePreferences.setEnabled(false, for: .codex)
        refresh(view)
        XCTAssertEqual(view.usages.map(\.provider), [.claude])
        assertCapsuleProviders([.claude], in: view)
        XCTAssertEqual(visibleLabelTexts(in: view), ["5h 24%  7d 41%"])
        XCTAssertEqual(descendants(of: AgentUsageRingView.self, in: view).count, 1)

        AgentUsagePreferences.setEnabled(false, for: .claude)
        refresh(view)
        XCTAssertTrue(view.isHidden, "都沒勾選時整段隱藏")
    }

    func testCheckedCodexWithoutDataLeavesOnlyClaudeRing() throws {
        AgentUsagePreferences.enabledProviders = [.claude, .codex]
        let fixture = AgentUsageHomeFixture(home: home)
        try fixture.writeTitlebarUsage()
        try FileManager.default.removeItem(at: fixture.titlebarRollout)
        let view = AgentUsageStatusView(usageSource: fixture.source)
        refresh(view)

        XCTAssertEqual(AgentUsagePreferences.enabledProviders, [.claude, .codex])
        XCTAssertEqual(descendants(of: AgentUsageRingView.self, in: view).map(\.percent), [42])
        assertCapsuleProviders([.claude], in: view)
        XCTAssertEqual(visibleLabelTexts(in: view), ["5h 42%  7d 18%"])
    }

    func testCapsulesHaveIndependentWidthAndStaleness() throws {
        let fixture = AgentUsageHomeFixture(home: home)
        let now = Date()
        try fixture.writeTitlebarUsage(now: now)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-601)],
                                              ofItemAtPath: fixture.titlebarRollout.path)
        let view = AgentUsageStatusView(usageSource: fixture.source, now: { now })
        refresh(view)
        let two = view.arrangedSubviews
        XCTAssertEqual(two.count, 2)
        XCTAssertEqual(two.map(\.alphaValue), [1, 0.45], "只有過期的 Codex 膠囊變淡")
        XCTAssertEqual(view.fittingSize.width, two.reduce(8) { $0 + $1.intrinsicContentSize.width }, accuracy: 0.5)

        try FileManager.default.removeItem(at: fixture.titlebarRollout)
        refresh(view)
        let claude = try XCTUnwrap(view.arrangedSubviews.first)
        XCTAssertEqual(view.arrangedSubviews, [claude])
        XCTAssertEqual(view.fittingSize.width, claude.intrinsicContentSize.width, accuracy: 0.5)
    }

    /// tooltip 與語音標籤只列有資料的時段；過期時整個膠囊變淡。
    func testMissingWindowIsOmittedAndStaleUsageDims() throws {
        let reader = try makeReader()
        try #"{"updated_at":1792230970,"rate_limits":{"seven_day":{"used_percentage":41.2,"resets_at":1792800000}}}"#
            .write(to: reader.claudeSnapshot, atomically: true, encoding: .utf8)
        AgentUsagePreferences.setEnabled(false, for: .codex)

        var now = Date(timeIntervalSince1970: 1_792_230_970 + 60)
        let usageSource = AgentUsageSource(reader: reader, claudeConnection: try makeConnection())
        let view = AgentUsageStatusView(usageSource: usageSource, refreshInterval: 3600, now: { now })
        refresh(view)
        var segment = try XCTUnwrap(view.arrangedSubviews.first as? NSButton)
        assertCapsuleProviders([.claude], in: view)
        XCTAssertEqual(descendants(of: NSTextField.self, in: segment).map(\.stringValue), ["7d 41%"], "只顯示有資料的時段")
        let spoken = try XCTUnwrap(segment.accessibilityLabel())
        XCTAssertTrue(spoken.contains("每週 41%"))
        XCTAssertFalse(spoken.contains("5 小時"))
        XCTAssertFalse(spoken.contains("沒有資料"))
        let usage = try XCTUnwrap(view.usages.first)
        XCTAssertEqual(segment.toolTip, AgentUsageStatusView.description(of: usage, now: now))
        XCTAssertEqual(segment.accessibilityLabel(), segment.toolTip)
        XCTAssertEqual(segment.alphaValue, 1, "剛更新的數字不變淡")

        now = Date(timeIntervalSince1970: 1_792_230_970 + AgentUsageStatusView.staleInterval + 60)
        refresh(view)
        segment = try XCTUnwrap(view.arrangedSubviews.first as? NSButton)
        XCTAssertLessThan(segment.alphaValue, 1, "太久沒更新時變淡")
        XCTAssertTrue(segment.toolTip?.contains("超過 10 分鐘沒有更新") == true, segment.toolTip ?? "")

        XCTAssertEqual(segment.alphaValue, 0.45)
        XCTAssertEqual(segment.toolTip, AgentUsageStatusView.description(of: usage, now: now))
        XCTAssertEqual(segment.accessibilityLabel(), segment.toolTip)
    }

    func testRingSelectsLargerWindowAfterApplyingResets() throws {
        AgentUsagePreferences.enabledProviders = [.claude]
        let reader = try makeReader()
        let source = AgentUsageSource(reader: reader, claudeConnection: try makeConnection())
        let seconds = 1_792_230_980
        let now = Date(timeIntervalSince1970: TimeInterval(seconds))

        func check(fiveHour: Int, weekly: Int, fiveHourReset: Int, weeklyReset: Int,
                   label expectedLabel: String, percent: Int, color: NSColor) throws {
            try """
            {"updated_at":\(seconds),"rate_limits":{"five_hour":{"used_percentage":\(fiveHour),"resets_at":\(fiveHourReset)},
            "seven_day":{"used_percentage":\(weekly),"resets_at":\(weeklyReset)}}}
            """.write(to: reader.claudeSnapshot, atomically: true, encoding: .utf8)
            let view = AgentUsageStatusView(usageSource: source, now: { now })
            refresh(view)
            let segment = try XCTUnwrap(view.arrangedSubviews.first as? NSButton)
            let ring = try XCTUnwrap(descendants(of: AgentUsageRingView.self, in: segment).first)
            let label = try XCTUnwrap(descendants(of: NSTextField.self, in: segment).first)
            assertCapsuleProviders([.claude], in: view)
            XCTAssertEqual(label.stringValue, expectedLabel)
            XCTAssertEqual(ring.percent, percent)
            XCTAssertEqual(ring.strokeColor(), color)
            XCTAssertEqual(ring.intrinsicContentSize, NSSize(width: 18, height: 18))
            let title = label.attributedStringValue
            label.effectiveAppearance.performAsCurrentDrawingAppearance {
                let secondaryRanges = ["5h", "7d"].map { (title.string as NSString).range(of: $0) }
                for index in 0..<title.length {
                    XCTAssertEqual(title.attribute(.font, at: index, effectiveRange: nil) as? NSFont, Typography.data)
                    let color = title.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor
                    let isPeriod = secondaryRanges.contains { NSLocationInRange(index, $0) }
                    let character = (title.string as NSString).substring(with: NSRange(location: index, length: 1))
                    if character != " " {
                        XCTAssertEqual(color, (isPeriod ? NSColor.secondaryLabelColor : .labelColor).usingColorSpace(.sRGB),
                                       "\(expectedLabel) 位置 \(index)")
                    }
                }
            }

            let usage = try XCTUnwrap(view.usages.first)
            let detail = AgentUsageStatusView.description(of: usage, now: now)
            XCTAssertEqual(segment.toolTip, detail)
            XCTAssertEqual(segment.accessibilityLabel(), detail)
            XCTAssertTrue(detail.contains("更新於"))
            if fiveHourReset <= seconds { XCTAssertTrue(detail.contains("5 小時 已重設")) }
            if weeklyReset > seconds { XCTAssertTrue(detail.contains("1 小時 0 分後重設")) }
        }

        let future = seconds + 3600
        try check(fiveHour: 42, weekly: 18, fiveHourReset: future, weeklyReset: future,
                  label: "5h 42%  7d 18%", percent: 42, color: TechAccent.color)
        try check(fiveHour: 30, weekly: 50, fiveHourReset: future, weeklyReset: future,
                  label: "5h 30%  7d 50%", percent: 50, color: .systemOrange)
        try check(fiveHour: 90, weekly: 80, fiveHourReset: seconds, weeklyReset: future,
                  label: "5h 0%  7d 80%", percent: 80, color: .systemRed)
    }

    func testWeeklyOnlyRingShowsResetInsteadOfMissingFiveHourWindow() throws {
        AgentUsagePreferences.enabledProviders = [.codex]
        let fixture = AgentUsageHomeFixture(home: home)
        let now = Date()
        try fixture.writeTitlebarUsage(now: now)
        try fixture.writeTitlebarCodexUsage(percent: 60, resetsAt: Int(now.timeIntervalSince1970))
        let view = AgentUsageStatusView(usageSource: fixture.source, now: { now })
        refresh(view)

        let segment = try XCTUnwrap(view.arrangedSubviews.first as? NSButton)
        let ring = try XCTUnwrap(descendants(of: AgentUsageRingView.self, in: segment).first)
        assertCapsuleProviders([.codex], in: view)
        XCTAssertEqual(visibleLabelTexts(in: segment), ["7d 0%"])
        XCTAssertEqual(ring.percent, 0)
        XCTAssertEqual(ring.strokeColor(), TechAccent.color)
        let detail = AgentUsageStatusView.description(of: try XCTUnwrap(view.usages.first), now: now)
        XCTAssertTrue(detail.contains("每週 已重設"))
        XCTAssertFalse(detail.contains("5 小時"))
        XCTAssertFalse(detail.contains("沒有資料"))
        XCTAssertEqual(segment.toolTip, detail)
        XCTAssertEqual(segment.accessibilityLabel(), detail)
    }

    /// 點用量膠囊立即讀取；畫面更新後可以再次點擊。
    func testRefreshButtonRereadsUsageImmediately() throws {
        let reader = try makeReader()
        let usageSource = AgentUsageSource(reader: reader, claudeConnection: try makeConnection())
        let view = AgentUsageStatusView(usageSource: usageSource, refreshInterval: 3600, now: { Date(timeIntervalSince1970: 1_792_230_000) })
        refresh(view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 80),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let content = try XCTUnwrap(window.contentView)
        content.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            view.topAnchor.constraint(equalTo: content.topAnchor),
        ])
        refresh(view)
        window.layoutIfNeeded()
        let button = try XCTUnwrap(view.arrangedSubviews.first as? NSButton, "圓環和文字一起當按鈕")
        XCTAssertEqual(button.accessibilityLabel(), button.toolTip)
        XCTAssertTrue(window.makeFirstResponder(button))
        XCTAssertTrue(window.firstResponder === button)

        try claudeSnapshot.replacingOccurrences(of: "23.5", with: "61")
            .write(to: reader.claudeSnapshot, atomically: true, encoding: .utf8)
        button.performClick(nil)

        waitUntil("按下後立刻讀到新數字") { view.usages.first?.fiveHour?.usedPercent == 61 }
        XCTAssertTrue((view.arrangedSubviews.first as? NSButton)?.isEnabled == true, "讀完後可以再按")
        assertCapsuleProviders([.claude, .codex], in: view)
        XCTAssertEqual(visibleLabelTexts(in: view).first, "5h 61%  7d 41%")
        XCTAssertTrue(view.arrangedSubviews.first === button, "更新數字時沿用原本的按鈕")
        XCTAssertTrue(window.firstResponder === button, "按膠囊重讀後保留焦點")
        XCTAssertEqual(button.accessibilityLabel(), button.toolTip)

        refresh(view)
        XCTAssertTrue(view.arrangedSubviews.first === button, "數字相同時也沿用原本的按鈕")
        XCTAssertTrue(window.firstResponder === button)
        XCTAssertTrue(button.isEnabled, "讀完後原本的按鈕仍可操作")

        AgentUsagePreferences.setEnabled(false, for: .claude)
        AgentUsagePreferences.setEnabled(false, for: .codex)
        refresh(view)
        XCTAssertTrue(view.isHidden, "沒有用量時整段（含按鈕）隱藏")
    }

    func testMainWindowAndSettingsReadUsageFromInjectedHome() throws {
        let fixture = AgentUsageHomeFixture(home: home)
        try fixture.writeTitlebarUsage()
        try fixture.source.claudeConnection.connect()
        let controller = try makeController()
        let window = try XCTUnwrap(controller.window)
        defer { window.orderOut(nil) }
        let toolbar = try XCTUnwrap(window.toolbar)
        let status = try usageView(in: toolbar)
        XCTAssertNil(descendants(of: AgentUsageStatusView.self, in: window.contentView).first)
        try assertUsageToolbarOrder(toolbar)
        let usage = try XCTUnwrap(toolbar.items.first { $0.view === status })
        let tabs = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == MainWindowController.tabsToolbarItem })
        let trailing = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == MainWindowController.trailingButtonsToolbarItem })
        XCTAssertEqual(usage.visibilityPriority, .low)
        XCTAssertLessThan(usage.visibilityPriority.rawValue, tabs.visibilityPriority.rawValue)
        XCTAssertLessThan(usage.visibilityPriority.rawValue, trailing.visibilityPriority.rawValue)
        refresh(status)
        window.layoutIfNeeded()
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        XCTAssertEqual(status.window, window)
        XCTAssertEqual(status.frame.height, 24, accuracy: 0.5)
        XCTAssertGreaterThan(status.frame.width, 0)
        assertCapsuleProviders([.claude, .codex], in: status)
        XCTAssertEqual(visibleLabelTexts(in: status), ["5h 42%  7d 18%", "7d 60%"], "標題列讀取注入的用量快照與紀錄")
        XCTAssertEqual(status.claudeState, .connected(hasData: true), "標題列讀取注入的 Claude 設定與腳本")

        controller.showSettings(nil)
        let settingsWindow = try XCTUnwrap(controller.settingsWindow)
        defer { settingsWindow.close() }
        let settingsContent = try XCTUnwrap(settingsWindow.contentView)
        let codexEmptyNote = "還沒有 Codex 的用量紀錄。"
        let updated = visibleLabelTexts(in: settingsContent)
        XCTAssertTrue(updated.contains("已接上"), "設定視窗讀到已接上的 Claude 設定與用量")
        XCTAssertFalse(updated.contains(codexEmptyNote), "設定視窗讀到注入的 Codex 用量")

        try FileManager.default.removeItem(at: fixture.source.reader.claudeSnapshot)
        try FileManager.default.removeItem(at: fixture.titlebarRollout)
        controller.showSettings(nil)
        let emptied = visibleLabelTexts(in: settingsContent)
        XCTAssertTrue(emptied.contains(ClaudeUsageConnectionPrompt.connectedWaitingNotice), "Claude 快照移除後顯示等待用量")
        XCTAssertTrue(emptied.contains(codexEmptyNote), "Codex 紀錄移除後顯示沒有用量")
    }

    func testRefreshMenuRereadsUsageWithToolbarHidden() throws {
        AgentUsagePreferences.enabledProviders = [.codex]
        let fixture = AgentUsageHomeFixture(home: home)
        try fixture.writeTitlebarUsage()
        let controller = try makeController()
        let toolbar = try XCTUnwrap(controller.window?.toolbar)
        let view = try usageView(in: toolbar)
        refresh(view)
        assertCapsuleProviders([.codex], in: view)
        XCTAssertEqual(visibleLabelTexts(in: view), ["7d 60%"])
        let item = try viewMenuItem("重新讀取用量")

        toolbar.isVisible = false
        XCTAssertTrue(controller.validateMenuItem(item))
        try fixture.writeTitlebarCodexUsage(percent: 76)
        try perform(item, on: controller)
        waitUntil("工具列收起時仍能從選單立刻讀到新數字") { view.usages.first?.weekly?.usedPercent == 76 }
        toolbar.isVisible = true
        controller.window?.layoutIfNeeded()
        assertCapsuleProviders([.codex], in: view)
        XCTAssertEqual(visibleLabelTexts(in: view), ["7d 76%"])

        AgentUsagePreferences.enabledProviders = []
        XCTAssertFalse(controller.validateMenuItem(item))
    }

    func testUsageOverflowMenuRefreshesAndValidates() throws {
        AgentUsagePreferences.enabledProviders = [.codex]
        let fixture = AgentUsageHomeFixture(home: home)
        try fixture.writeTitlebarUsage()
        let controller = try makeController()
        let toolbar = try XCTUnwrap(controller.window?.toolbar)
        let view = try usageView(in: toolbar)
        refresh(view)
        let toolbarItem = try XCTUnwrap(toolbar.items.first { $0.view === view })
        let item = try XCTUnwrap(toolbarItem.menuFormRepresentation)
        XCTAssertEqual(item.title, "重新讀取用量")
        XCTAssertTrue(item.target === controller)
        let menu = NSMenu()
        menu.addItem(item)
        menu.update()
        XCTAssertTrue(item.isEnabled)

        try fixture.writeTitlebarCodexUsage(percent: 76)
        let action = try XCTUnwrap(item.action)
        XCTAssertTrue(NSApp.sendAction(action, to: item.target, from: item))
        waitUntil("從工具列溢位項目更新用量") { visibleLabelTexts(in: view) == ["7d 76%"] }
        assertCapsuleProviders([.codex], in: view)

        AgentUsagePreferences.enabledProviders = []
        menu.update()
        XCTAssertFalse(item.isEnabled)
    }

    func testFocusModeCollapsesUsageAndRestoresCurrentData() throws {
        AgentUsagePreferences.enabledProviders = [.claude, .codex]
        let fixture = AgentUsageHomeFixture(home: home)
        try fixture.writeTitlebarUsage()
        let controller = try makeController(usageRefreshInterval: 0.1)
        let window = try XCTUnwrap(controller.window)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let toolbar = try XCTUnwrap(window.toolbar)
        let view = try usageView(in: toolbar)
        let sidebarWasVisible = controller.isSidebarVisible

        func toggleFocusModeAndWaitForAnimation() {
            let completed = expectation(description: "Focus Mode 動畫完成")
            NSAnimationContext.runAnimationGroup({ _ in
                controller.toggleFocusMode(nil)
            }, completionHandler: {
                completed.fulfill()
            })
            wait(for: [completed], timeout: 5)
        }

        func waitForSidebarRestoration() {
            waitUntil("離開 Focus Mode 後還原 Sidebar 和品牌項目") {
                controller.isSidebarVisible == sidebarWasVisible
                    && toolbar.items.contains { $0.itemIdentifier == MainWindowController.brandToolbarItem } == sidebarWasVisible
            } onTimeout: {
                "Sidebar 目前為 \(controller.isSidebarVisible)，原本為 \(sidebarWasVisible)，項目為 \(toolbar.items.map(\.itemIdentifier))"
            }
        }

        assertCapsuleProviders([.claude, .codex], in: view)
        XCTAssertEqual(visibleLabelTexts(in: view), ["5h 42%  7d 18%", "7d 60%"])

        toggleFocusModeAndWaitForAnimation()
        try assertTabBordersTrailingButtons(in: window)
        XCTAssertTrue(view.isHidden)
        XCTAssertNil(view.window)

        try fixture.writeTitlebarCodexUsage(percent: 76)
        waitUntil("Focus Mode 期間仍會輪詢") { view.usages.first { $0.provider == .codex }?.weekly?.usedPercent == 76 }
        XCTAssertTrue(view.isHidden, "Focus Mode 期間收到新數字，膠囊仍然收起")
        XCTAssertNil(view.window)
        AgentUsagePreferences.enabledProviders = [.codex]
        refresh(view)

        toggleFocusModeAndWaitForAnimation()
        waitForSidebarRestoration()
        layoutUsageToolbar(window)
        try assertUsageToolbarOrder(toolbar)
        XCTAssertGreaterThan(view.frame.width, 0)
        assertCapsuleProviders([.codex], in: view)
        XCTAssertEqual(visibleLabelTexts(in: view), ["7d 76%"])

        toggleFocusModeAndWaitForAnimation()
        waitUntil("進入 Focus Mode 後 Sidebar 與品牌都收起") {
            !controller.isSidebarVisible && !toolbar.items.contains { $0.itemIdentifier == MainWindowController.brandToolbarItem }
        }
        AgentUsagePreferences.enabledProviders = []
        toggleFocusModeAndWaitForAnimation()
        waitForSidebarRestoration()
        try assertTabBordersTrailingButtons(in: window)
        XCTAssertTrue(view.isHidden, "離開 Focus Mode 時採用目前的顯示設定")
    }

    func testAllUsageFormsKeepCapsulesActionsAndKeyboardFocus() throws {
        let fixture = AgentUsageHomeFixture(home: home)
        let updatedAt = Date(timeIntervalSince1970: 1_792_230_959)
        try fixture.writeTitlebarUsage(now: updatedAt)
        func writeCodexUsage(percent: Int) throws {
            try fixture.writeTitlebarCodexUsage(percent: percent)
            try FileManager.default.setAttributes([.modificationDate: updatedAt], ofItemAtPath: fixture.titlebarRollout.path)
        }
        try writeCodexUsage(percent: 60)
        let view = AgentUsageStatusView(usageSource: fixture.source, now: { updatedAt })
        refresh(view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 80),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let content = try XCTUnwrap(window.contentView)
        content.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            view.topAnchor.constraint(equalTo: content.topAnchor),
        ])
        window.layoutIfNeeded()
        let buttons = try view.arrangedSubviews.map { try XCTUnwrap($0 as? NSButton) }
        let claude = try XCTUnwrap(buttons.first)
        XCTAssertEqual(buttons.count, 2)
        XCTAssertTrue(window.makeFirstResponder(claude))
        let hints = buttons.map(\.toolTip)
        let spokenLabels = buttons.map { $0.accessibilityLabel() }
        let cases: [(CGFloat, [String])] = [
            (800, ["5h 42%  7d 18%", "7d 60%"]),
            (380, ["42%", "60%"]),
            (220, []),
            (800, ["5h 42%  7d 18%", "7d 60%"]),
        ]
        for (index, entry) in cases.enumerated() {
            let (width, labels) = entry
            try writeCodexUsage(percent: 60)
            refresh(view)
            _ = view.fit(in: width)
            window.layoutIfNeeded()
            XCTAssertEqual(visibleLabelTexts(in: view), labels)
            let rings = descendants(of: AgentUsageRingView.self, in: view)
            XCTAssertEqual(rings.map(\.percent), [42, 60])
            assertCapsuleProviders([.claude, .codex], in: view)
            for (button, ring) in zip(buttons, rings) {
                XCTAssertTrue(descendants(of: AgentUsageLogoView.self, in: ring).first?.isHiddenOrHasHiddenAncestor == false)
                if labels.isEmpty {
                    XCTAssertEqual(button.bounds.width, 24, accuracy: 0.5)
                    XCTAssertEqual(button.bounds.height, 24, accuracy: 0.5)
                    let ringFrame = ring.convert(ring.bounds, to: button)
                    XCTAssertEqual(ringFrame.midX, button.bounds.midX, accuracy: 0.5)
                }
            }
            XCTAssertEqual(view.arrangedSubviews, buttons)
            XCTAssertEqual(buttons.map(\.toolTip), hints)
            XCTAssertEqual(buttons.map { $0.accessibilityLabel() }, spokenLabels)
            XCTAssertTrue(window.firstResponder === claude)

            let updated = 70 + index
            try writeCodexUsage(percent: updated)
            buttons[index % buttons.count].performClick(nil)
            waitUntil("以目前的用量形式點擊膠囊可重新讀取") {
                view.usages.first { $0.provider == .codex }?.weekly?.usedPercent == Double(updated)
            }
            XCTAssertTrue(window.firstResponder === claude)
        }
    }

    func testClaudeConnectionAndWaitingLabelsInAllUsageForms() throws {
        AgentUsagePreferences.enabledProviders = [.claude]
        let connection = try makeConnection()
        var promptCount = 0
        let fixture = AgentUsageHomeFixture(home: home)
        let view = AgentUsageStatusView(usageSource: fixture.source, prompt: { _ in
            promptCount += 1
            return .failed
        })
        refresh(view)
        let button = try XCTUnwrap(view.arrangedSubviews.first as? NSButton)
        let tooltip = button.toolTip
        let spokenLabel = button.accessibilityLabel()
        let reservations: [CGFloat] = [240, 160, 0]
        let offerWidths: [CGFloat] = [800, 280, 100]
        for (index, width) in offerWidths.enumerated() {
            XCTAssertEqual(view.fit(in: width), reservations[index])
            XCTAssertEqual(visibleLabelTexts(in: view), index < 2 ? ["啟用用量"] : [])
            XCTAssertNil(descendants(of: AgentUsageRingView.self, in: view).first?.percent)
            XCTAssertEqual(button.toolTip, tooltip)
            XCTAssertEqual(button.accessibilityLabel(), spokenLabel)
            button.performClick(nil)
            XCTAssertEqual(promptCount, index + 1)
            refresh(view)
        }

        XCTAssertEqual(ClaudeUsageConnectionPrompt.run(connection: connection, present: { _ in .alertFirstButtonReturn }),
                       .connected)
        refresh(view)
        let waitingWidths: [CGFloat] = [800, 220, 100]
        for (index, width) in waitingWidths.enumerated() {
            XCTAssertEqual(view.fit(in: width), reservations[index])
            XCTAssertEqual(visibleLabelTexts(in: view), index < 2 ? ["—"] : [])
            XCTAssertNil(descendants(of: AgentUsageRingView.self, in: view).first?.percent)
            XCTAssertEqual(button.toolTip, ClaudeUsageConnectionPrompt.connectedWaitingNotice)
            XCTAssertEqual(button.accessibilityLabel(), button.toolTip)
        }

        try fixture.writeTitlebarUsage()
        button.performClick(nil)
        waitUntil("等待資料時按下膠囊會重新讀取") { view.claudeState == .connected(hasData: true) }
        XCTAssertEqual(promptCount, offerWidths.count)
        assertCapsuleProviders([.claude], in: view)
    }

    func testUsageToolbarItemsAreIsolatedAcrossWindows() throws {
        AgentUsagePreferences.enabledProviders = [.claude, .codex]
        AgentUsagePreferences.isClaudePromptDismissed = true
        try AgentUsageHomeFixture(home: home).writeTitlebarUsage()
        let withUsage = try makeController()
        let firstWindow = try XCTUnwrap(withUsage.window)
        let firstToolbar = try XCTUnwrap(firstWindow.toolbar)
        let firstUsage = try usageView(in: firstToolbar)
        defer { firstUsage.stopPolling() }

        let secondHome = try CodexHomeFixture()
        defer { secondHome.remove() }
        let fixture = AgentUsageHomeFixture(home: secondHome.home)
        try fixture.writeTitlebarUsage()
        let withoutUsage = try makeController(usageHome: secondHome.home)
        let secondWindow = try XCTUnwrap(withoutUsage.window)
        let secondToolbar = try XCTUnwrap(secondWindow.toolbar)
        let secondUsage = try usageView(in: secondToolbar)
        defer { secondUsage.stopPolling() }
        XCTAssertNotEqual(firstToolbar.identifier, secondToolbar.identifier)

        let original = firstToolbar.items.map(\.itemIdentifier)
        let missingUsage = secondToolbar.items.map(\.itemIdentifier).filter { $0 != MainWindowController.usageToolbarItem }
        XCTAssertEqual(firstToolbar.items.map(\.itemIdentifier), secondToolbar.items.map(\.itemIdentifier))
        try FileManager.default.removeItem(at: fixture.source.reader.claudeSnapshot)
        try FileManager.default.removeItem(at: fixture.titlebarRollout)
        refresh(secondUsage)
        XCTAssertEqual(secondToolbar.items.map(\.itemIdentifier), missingUsage)
        XCTAssertEqual(firstToolbar.items.map(\.itemIdentifier), original)

        withUsage.toggleFocusMode(nil)
        XCTAssertFalse(firstToolbar.items.contains { $0.itemIdentifier == MainWindowController.usageToolbarItem })
        XCTAssertEqual(secondToolbar.items.map(\.itemIdentifier), missingUsage)
        withUsage.toggleFocusMode(nil)
        waitUntil("離開 Focus Mode 後工具列項目順序恢復") {
            firstToolbar.items.map(\.itemIdentifier) == original
        }
        XCTAssertEqual(secondToolbar.items.map(\.itemIdentifier), missingUsage)
    }

    func testEmptyToolbarUsageHasZeroWidthAndCanReappear() throws {
        AgentUsagePreferences.enabledProviders = []
        let controller = try makeController()
        let window = try XCTUnwrap(controller.window)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let toolbar = try XCTUnwrap(window.toolbar)

        try assertTabBordersTrailingButtons(in: window)
        AgentUsagePreferences.enabledProviders = [.claude, .codex]
        try assertTabBordersTrailingButtons(in: window)

        try AgentUsageHomeFixture(home: home).writeTitlebarUsage()
        try perform(viewMenuItem("重新讀取用量"), on: controller)
        let view = try usageView(in: toolbar)
        layoutUsageToolbar(window)
        try assertUsageToolbarOrder(toolbar)
        XCTAssertGreaterThan(view.frame.width, 0)
        assertCapsuleProviders([.claude, .codex], in: view)
        XCTAssertEqual(visibleLabelTexts(in: view), ["5h 42%  7d 18%", "7d 60%"])

        AgentUsagePreferences.enabledProviders = []
        refresh(view)
        try assertTabBordersTrailingButtons(in: window)
        XCTAssertTrue(view.isHidden)
        XCTAssertNil(view.window)
    }

    func testHiddenUsageKeepsPollingForData() throws {
        AgentUsagePreferences.enabledProviders = [.claude, .codex]
        AgentUsagePreferences.isClaudePromptDismissed = true
        let fixture = AgentUsageHomeFixture(home: home)
        let controller = try makeController(usageRefreshInterval: 0.1)
        let window = try XCTUnwrap(controller.window)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let toolbar = try XCTUnwrap(window.toolbar)
        let connectItem = try viewMenuItem("啟用 Claude 用量…")
        try assertTabBordersTrailingButtons(in: window)
        XCTAssertFalse(controller.validateMenuItem(connectItem))

        _ = try makeConnection()
        waitUntil("膠囊不在工具列時仍會輪詢 Claude 接上狀態") { controller.validateMenuItem(connectItem) }
        try assertTabBordersTrailingButtons(in: window)

        try fixture.writeTitlebarUsage()
        let view = try usageView(in: toolbar)
        try assertUsageToolbarOrder(toolbar)
        waitUntil("用量項目掛進視窗", timeout: 5) { view.window === window }
        XCTAssertTrue(view.window === window, "新資料出現在同一個視窗")
        assertCapsuleProviders([.claude, .codex], in: view)
        XCTAssertEqual(visibleLabelTexts(in: view), ["5h 42%  7d 18%", "7d 60%"])

        window.close()
        try fixture.writeTitlebarCodexUsage(percent: 80)
        RunLoop.current.run(until: Date().addingTimeInterval(0.45))
        XCTAssertEqual(view.usages.first { $0.provider == .codex }?.weekly?.usedPercent, 60, "關窗後停止定時讀取")
    }

    func testOverflowedUsageKeepsPollingWhileDetached() throws {
        AgentUsagePreferences.enabledProviders = [.claude, .codex]
        let fixture = AgentUsageHomeFixture(home: home)
        try fixture.writeTitlebarUsage()
        let controller = try makeController(usageRefreshInterval: 0.1, showsIssues: true)
        let window = try XCTUnwrap(controller.window)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let toolbar = try XCTUnwrap(window.toolbar)
        let view = try usageView(in: toolbar)
        waitUntil("調整視窗前用量在工具列上") {
            window.layoutIfNeeded()
            return view.window === window
        }
        XCTAssertTrue(view.window === window)

        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let content = try XCTUnwrap(split.splitViewItems[1].viewController as? WorkspaceContentViewController)
        split.splitViewItems[0].isCollapsed = false
        // 窄視窗會縮回 Sidebar。搜尋列加上四顆右側按鈕，讓這個測試的空間確實不足。
        content.searchBar.showSearch(TerminalSearchState(needle: "abc"))
        window.minSize = NSSize(width: 610, height: window.minSize.height)
        window.setContentSize(NSSize(width: 610, height: 480))
        layoutUsageToolbar(window)
        waitUntil("窄視窗將用量收進工具列溢位選單") {
            window.layoutIfNeeded()
            return view.window == nil
        } onTimeout: {
            "視窗寬 \(window.frame.width)pt，Sidebar 寬 \(split.splitViewItems[0].viewController.view.bounds.width)pt，"
                + "可見項目 \(toolbar.visibleItems?.map { $0.itemIdentifier.rawValue } ?? [])"
        }
        XCTAssertTrue(toolbar.items.contains { $0.view === view }, "進溢位選單時保留用量項目")
        XCTAssertFalse(toolbar.visibleItems?.contains { $0.view === view } ?? false)

        try fixture.writeTitlebarCodexUsage(percent: 76)
        waitUntil("用量收進溢位選單時仍會定時讀取") { view.usages.first { $0.provider == .codex }?.weekly?.usedPercent == 76 }
        content.searchBar.hideSearch()
        window.setContentSize(NSSize(width: 1180, height: 720))
        layoutUsageToolbar(window)
        XCTAssertTrue(view.window === window)
        assertCapsuleProviders([.claude, .codex], in: view)
        XCTAssertEqual(visibleLabelTexts(in: view), ["5h 42%  7d 18%", "7d 76%"])
    }

    func testClaudeUsageMenuDoesNotPromptWhenClaudeIsUnchecked() throws {
        _ = try makeConnection()
        AgentUsagePreferences.enabledProviders = [.claude]
        var promptCount = 0
        let controller = try makeController(usagePrompt: { _ in
            promptCount += 1
            return .declined
        })
        let toolbar = try XCTUnwrap(controller.window?.toolbar)
        let view = try usageView(in: toolbar)
        let item = try viewMenuItem("啟用 Claude 用量…")
        AgentUsagePreferences.enabledProviders = [.codex]
        refresh(view)
        XCTAssertEqual(view.claudeState, .notConnected)
        XCTAssertFalse(controller.validateMenuItem(item))
        try perform(item, on: controller)
        XCTAssertEqual(promptCount, 0)

        AgentUsagePreferences.enabledProviders = [.claude]
        refresh(view)
        XCTAssertTrue(controller.validateMenuItem(item))
        AgentUsagePreferences.enabledProviders = []
        XCTAssertFalse(controller.validateMenuItem(item), "取消勾選立即停用，無須等待背景讀取")
        try perform(item, on: controller)
        XCTAssertEqual(promptCount, 0)
    }

    func testClaudeUsageMenuUsesTheCapsulePromptEvenWhenDismissed() throws {
        AgentUsagePreferences.enabledProviders = [.claude]
        let fixture = AgentUsageHomeFixture(home: home)
        var promptStates: [ClaudeUsageConnection.State] = []
        let controller = try makeController(usagePrompt: { connection in
            let state = connection.state(hasUsageData: fixture.source.reader.read(.claude) != nil)
            promptStates.append(state)
            return ClaudeUsageConnectionPrompt.run(connection: connection, present: { _ in
                state == .ownStatusLine ? .alertFirstButtonReturn : .alertSecondButtonReturn
            })
        })
        let toolbar = try XCTUnwrap(controller.window?.toolbar)
        let item = try viewMenuItem("啟用 Claude 用量…")
        XCTAssertFalse(controller.validateMenuItem(item))

        _ = try makeConnection()
        try perform(viewMenuItem("重新讀取用量"), on: controller)
        let view = try usageView(in: toolbar)
        XCTAssertEqual(view.claudeState, .notConnected)
        XCTAssertTrue(controller.validateMenuItem(item))
        try XCTUnwrap(offerButton(in: view)).performClick(nil)
        waitUntil("按下「不要」後膠囊收起") { view.isHidden }
        XCTAssertTrue(AgentUsagePreferences.isClaudePromptDismissed)

        XCTAssertTrue(controller.validateMenuItem(item))
        try perform(item, on: controller)
        XCTAssertEqual(promptStates, [.notConnected, .notConnected])

        try fixture.writeTitlebarUsage()
        refresh(view)
        XCTAssertEqual(view.claudeState, .ownStatusLine)
        XCTAssertTrue(controller.validateMenuItem(item))
        try perform(item, on: controller)
        waitUntil("從選單接上後更新膠囊") { view.claudeState == .connected(hasData: true) }
        XCTAssertEqual(promptStates, [.notConnected, .notConnected, .ownStatusLine])
        XCTAssertFalse(controller.validateMenuItem(item))

        try FileManager.default.removeItem(at: fixture.source.reader.claudeSnapshot)
        refresh(view)
        XCTAssertEqual(view.claudeState, .connected(hasData: false))
        XCTAssertFalse(controller.validateMenuItem(item))

        try #"{"statusLine":{"type":"command","command":"echo mine"}}"#
            .write(to: home.appending(path: ".claude/settings.json"), atomically: true, encoding: .utf8)
        refresh(view)
        XCTAssertEqual(view.claudeState, .overridden)
        XCTAssertFalse(controller.validateMenuItem(item))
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

    /// 標題列聽 `AgentUsagePreferences.didChange` 重新整理；設定頁按完接上／中斷連接後要馬上更新。
    func testSettingsConnectionButtonsNotifyStatusBar() throws {
        let gitHub = makeGitHubSettingsDoubles()
        let settings = SettingsWindowController(
            usageSource: try makeUsageSource(), usageReader: { _ in nil },
            claudePrompt: { ClaudeUsageConnectionPrompt.run(connection: $0, present: { _ in .alertFirstButtonReturn }) },
            gitHubPreferences: gitHub.preferences, gitHubTokenReader: gitHub.tokenReader)
        defer { settings.close() }
        settings.showWindow(nil)

        let view = makeView(connection: try makeConnection())
        view.startPolling()
        defer { view.stopPolling() }
        refresh(view)
        XCTAssertEqual(view.claudeState, .notConnected)

        let connected = expectation(forNotification: AgentUsagePreferences.didChange, object: nil)
        connectionButton(in: settings)?.performClick(nil)
        wait(for: [connected], timeout: 1)
        waitUntil("設定接上後膠囊更新") { view.claudeState == .connected(hasData: false) }
        XCTAssertTrue((view.arrangedSubviews.first as? NSButton)?.accessibilityLabel()?.localizedCaseInsensitiveContains("Claude") == true)
        XCTAssertEqual(visibleLabelTexts(in: view), ["—"])
        XCTAssertEqual(connectionButton(in: settings)?.title, "中斷連接")

        let disconnected = expectation(forNotification: AgentUsagePreferences.didChange, object: nil)
        connectionButton(in: settings)?.performClick(nil)
        wait(for: [disconnected], timeout: 1)
        waitUntil("設定中斷連接後膠囊更新") { view.claudeState == .notConnected }
        XCTAssertNotNil(offerButton(in: view))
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

    // MARK: - 啟用用量（標題列提示與確認視窗）

    func testStatusViewOffersConnectWhenNotConnected() throws {
        AgentUsagePreferences.setEnabled(false, for: .codex)
        let view = makeView(connection: try makeConnection())
        refresh(view)
        XCTAssertEqual(view.claudeState, .notConnected)
        XCTAssertFalse(view.isHidden)
        XCTAssertEqual(visibleLabelTexts(in: view), ["啟用用量"])
        let button = try XCTUnwrap(offerButton(in: view))
        XCTAssertEqual(button.toolTip, "讓 Splex 接上 Claude Code 的 statusline，就能在這裡看到 5 小時與每週用量")
        XCTAssertFalse(button.isBordered)
        XCTAssertEqual(button.accessibilityLabel(), "Claude 啟用用量")
    }

    func testDeclineHidesConnectOffer() throws {
        AgentUsagePreferences.setEnabled(false, for: .codex)
        let view = makeView(connection: try makeConnection(), prompt: { _ in .declined })
        refresh(view)
        let button = try XCTUnwrap(offerButton(in: view))
        button.performClick(nil)
        XCTAssertTrue(AgentUsagePreferences.isClaudePromptDismissed)
        waitUntil("按下「不要」後提示消失") { view.isHidden }
        XCTAssertNil(offerButton(in: view))
    }

    func testAcceptConnectsAndShowsPlaceholder() throws {
        AgentUsagePreferences.setEnabled(false, for: .codex)
        let connection = try makeConnection()
        let view = makeView(connection: connection, prompt: {
            ClaudeUsageConnectionPrompt.run(connection: $0, present: { _ in .alertFirstButtonReturn })
        })
        refresh(view)
        let button = try XCTUnwrap(offerButton(in: view))
        button.performClick(nil)

        XCTAssertEqual(connection.currentStatusLineCommand(), ClaudeUsageConnection.statusLineCommand)
        waitUntil("接上後顯示佔位") { view.claudeState == .connected(hasData: false) }
        let segment = try XCTUnwrap(view.arrangedSubviews.first as? NSButton)
        XCTAssertEqual(visibleLabelTexts(in: segment), ["—"])
        let ring = try XCTUnwrap(descendants(of: AgentUsageRingView.self, in: segment).first)
        XCTAssertNil(ring.percent, "等待資料時圓環只有軌道")
        XCTAssertEqual(segment.toolTip, ClaudeUsageConnectionPrompt.connectedWaitingNotice)
        XCTAssertEqual(segment.accessibilityLabel(), segment.toolTip)
        XCTAssertTrue(segment.toolTip?.contains("已接上") == true, segment.toolTip ?? "")
        XCTAssertTrue(segment.toolTip?.contains(ClaudeUsageConnectionPrompt.restartNotice) == true)
        XCTAssertNil(offerButton(in: view))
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
        let segment = try XCTUnwrap(view.arrangedSubviews.first as? NSButton)
        XCTAssertTrue(segment.toolTip?.contains("statusline 已被改掉，到設定頁重新接上") == true, segment.toolTip ?? "")
        XCTAssertTrue(segment.toolTip?.contains("Claude：5 小時") == true, "原本的 tooltip 仍在")
        let detail = AgentUsageStatusView.description(of: try XCTUnwrap(view.usages.first), now: Date(timeIntervalSince1970: 1_792_230_000))
        XCTAssertEqual(segment.toolTip, detail + "。statusline 已被改掉，到設定頁重新接上")
        XCTAssertEqual(segment.accessibilityLabel(), segment.toolTip)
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

    private func offerButton(in view: NSView) -> NSButton? {
        descendants(of: NSButton.self, in: view).first { $0.accessibilityLabel() == "Claude 啟用用量" }
    }

    private func usageView(in toolbar: NSToolbar, file: StaticString = #filePath, line: UInt = #line) throws -> AgentUsageStatusView {
        waitUntil("用量項目出現在工具列", timeout: 5, file: file, line: line) {
            toolbar.items.contains { $0.itemIdentifier == MainWindowController.usageToolbarItem }
        }
        return try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == MainWindowController.usageToolbarItem }?.view
                             as? AgentUsageStatusView, file: file, line: line)
    }

    private func assertUsageToolbarOrder(_ toolbar: NSToolbar, file: StaticString = #filePath, line: UInt = #line) throws {
        let identifiers = toolbar.items.map(\.itemIdentifier)
        let tabs = try XCTUnwrap(identifiers.firstIndex(of: MainWindowController.tabsToolbarItem), file: file, line: line)
        XCTAssertEqual(Array(identifiers[tabs...].prefix(3)), [
            MainWindowController.tabsToolbarItem, MainWindowController.usageToolbarItem, MainWindowController.trailingButtonsToolbarItem,
        ], file: file, line: line)
    }

    private func layoutUsageToolbar(_ window: NSWindow) {
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        window.layoutIfNeeded()
        window.contentView?.superview?.layoutSubtreeIfNeeded()
    }

    private func assertTabBordersTrailingButtons(
        in window: NSWindow, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        layoutUsageToolbar(window)
        let toolbar = try XCTUnwrap(window.toolbar, file: file, line: line)
        XCTAssertFalse(toolbar.items.contains { $0.itemIdentifier == MainWindowController.usageToolbarItem }, file: file, line: line)
        let tabs = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == MainWindowController.tabsToolbarItem }?.view,
                                 file: file, line: line)
        let firstButton = try XCTUnwrap(toolbar.flattenedItems.first { $0.itemIdentifier == MainWindowController.gitHistoryToolbarItem }?.view,
                                        file: file, line: line)
        XCTAssertTrue(tabs.window === window && firstButton.window === window, file: file, line: line)
        let gap = firstButton.convert(firstButton.bounds, to: nil).minX - tabs.convert(tabs.bounds, to: nil).maxX
        XCTAssertEqual(gap, 0, accuracy: Spacing.small, "Tab 列右緣與右側按鈕的實際間距：\(gap)", file: file, line: line)
    }

    private func viewMenuItem(_ title: String) throws -> NSMenuItem {
        try XCTUnwrap(MainMenu.make().item(withTitle: "顯示方式")?.submenu?.item(withTitle: title))
    }

    private func perform(_ item: NSMenuItem, on controller: MainWindowController) throws {
        let action = try XCTUnwrap(item.action)
        XCTAssertTrue(controller.tryToPerform(action, with: item))
    }

    private func makeController(
        usageHome: URL? = nil,
        usageRefreshInterval: TimeInterval = 30,
        showsIssues: Bool = false,
        usagePrompt: @escaping (ClaudeUsageConnection) -> ClaudeUsageConnectionPrompt.Outcome = { _ in .declined }
    ) throws -> MainWindowController {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()), autosaver: nil,
            locateConversation: { _ in nil })
        _ = try manager.createWorkspace(name: "Usage", workingDirectory: root.path, linkToProject: false)
        let issues = makeIssueListDoubles(isGitHubEnabled: showsIssues)
        let gitHub = makeGitHubSettingsDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture(home: usageHome ?? home).agentSources, logRoot: TestCheckLogs.root,
            gitLab: issues.gitLab, gitHub: issues.gitHub, scopeResolver: issues.scopeResolver,
            gitHubPreferences: gitHub.preferences, gitHubTokenReader: gitHub.tokenReader,
            issueListDefaults: issues.defaults, usageRefreshInterval: usageRefreshInterval, usagePrompt: usagePrompt)
        controller.window?.setFrameAutosaveName("")
        controller.window?.setContentSize(NSSize(width: 1180, height: 720))
        return controller
    }

    private static let connectionButtonTitles = ["接上 Claude Code", "中斷連接", "重新接上"]

    private func connectionButton(in settings: SettingsWindowController) -> NSButton? {
        descendants(of: NSButton.self, in: settings.window?.contentView)
            .first { Self.connectionButtonTitles.contains($0.title) && !$0.isHiddenOrHasHiddenAncestor }
    }

    private func visibleLabelTexts(in root: NSView?) -> [String] {
        descendants(of: NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func assertCapsuleProviders(
        _ providers: [AgentUsageProvider], in view: AgentUsageStatusView, file: StaticString = #filePath, line: UInt = #line
    ) {
        let labels = view.arrangedSubviews.compactMap { ($0 as? NSButton)?.accessibilityLabel() }
        let prefixes = labels.map { $0.components(separatedBy: "：").first }
        XCTAssertEqual(prefixes, providers.map { Optional($0.title) }, file: file, line: line)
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
