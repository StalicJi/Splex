import AppKit
import XCTest
@testable import Splex

/// Inspector「AI 窗格」的一張卡片：標題列是主對話，下面是最後回答與執行中、失敗的子代理，資料來自 `AgentPaneSummary`。
@MainActor
final class AgentPaneCardViewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_792_000_100)

    private func activity(_ status: AgentActivity.Status? = .idle, answer: String? = nil,
                          changedAgo: TimeInterval = 30, subagents: [Subagent] = []) -> AgentActivity {
        AgentActivity(sessionId: "s1", status: status, statusChangedAt: now.addingTimeInterval(-changedAgo),
                      lastAnswer: answer, subagents: subagents)
    }

    private func summary(status: SessionStatus = .idle, tab: Int = 2, notice: String? = nil, activity: AgentActivity?,
                         agent: CodingAgent = .claude, title: String = "介面大小", isActive: Bool = false) -> AgentPaneSummary {
        AgentPaneSummary(sessionID: SessionID(), tabNumber: tab, title: title, codingAgent: agent, status: status,
                         notice: notice, activity: activity, isActive: isActive)
    }

    private func subagent(_ name: String, _ state: Subagent.State, endedAgo: TimeInterval = 10) -> Subagent {
        Subagent(id: name, name: name, state: state, activity: "思考中",
                 startedAt: now.addingTimeInterval(-100), lastActivityAt: now.addingTimeInterval(-endedAgo))
    }

    private func laidOut(_ card: AgentPaneCardView, width: CGFloat = 296) -> AgentPaneCardView {
        card.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        card.layoutSubtreeIfNeeded()
        return card
    }

    func testCardShowsTitleStatusDetailAndAnswer() {
        let card = AgentPaneCardView()
        card.show(summary(activity: activity(answer: "已把寬度改成 320")), now: now)
        let texts = visibleTexts(in: card)
        for expected in ["介面大小", "Tab 2 · 閒置 30 秒", "已把寬度改成 320"] {
            XCTAssertTrue(texts.contains(expected), "缺少「\(expected)」")
        }
        XCTAssertFalse(texts.contains("IDLE"), "狀態只有符號")
        XCTAssertEqual(try? mainBadge(in: card).indicator, StatusIndicator.idle)
        XCTAssertFalse(texts.contains { $0.contains("作用中窗格") })
    }

    func testStatusComesFromSummaryNotActivity() throws {
        let card = AgentPaneCardView()
        card.show(summary(status: .waiting, activity: activity(.idle)), now: now)
        let badge = try mainBadge(in: card)
        XCTAssertEqual(badge.indicator?.token, "WAIT")
    }

    func testActiveTitleIsEmphasizedWithoutBackground() throws {
        let card = AgentPaneCardView()
        card.show(summary(activity: activity(), isActive: true), now: now)
        XCTAssertEqual(try view(identifier: "agentPaneTitle", in: card, as: NSTextField.self).font, Typography.textEmphasized)
        XCTAssertNil(card.layer?.backgroundColor)
        let activeFill = try XCTUnwrap(try cardFill(of: card), "卡片有底色")
        let group = try XCTUnwrap(descendants(of: InspectorGroupView.self, in: card).first)
        group.increasesContrast = false
        XCTAssertEqual(group.contentBorderWidth, 1)

        card.show(summary(activity: activity(), isActive: false), now: now)
        XCTAssertEqual(try view(identifier: "agentPaneTitle", in: card, as: NSTextField.self).font, Typography.text)
        XCTAssertNil(card.layer?.backgroundColor)
        let inactiveFill = try XCTUnwrap(try cardFill(of: card).flatMap(NSColor.init(cgColor:)))
        group.effectiveAppearance.performAsCurrentDrawingAppearance {
            XCTAssertEqual(inactiveFill.composited(over: Chrome.panel).cgColor, activeFill, "作用中與一般卡片的可見底色相同")
        }
        XCTAssertEqual(group.contentBorderWidth, 0)
    }

    func testNoticeDetailUsesLabelColor() throws {
        let card = AgentPaneCardView()
        card.show(summary(tab: 1, notice: "回答完成", activity: activity()), now: now)
        let detail = try view(identifier: "agentPaneDetail", in: card, as: NSTextField.self)
        XCTAssertEqual(detail.stringValue, "Tab 1 · 回答完成")
        XCTAssertEqual(detail.textColor, .labelColor)
        XCTAssertEqual(detail.toolTip, "Tab 1 · 回答完成", "tooltip 是完整的第二行")

        card.show(summary(tab: 1, activity: activity()), now: now)
        XCTAssertEqual(detail.textColor, .secondaryLabelColor)

        card.show(summary(tab: 1, activity: nil), now: now)
        XCTAssertEqual(detail.stringValue, "Tab 1")
    }

    func testAnswerIsLimitedToThreeLinesWithTooltip() throws {
        let card = AgentPaneCardView()
        card.show(summary(activity: activity(answer: "已把寬度改成 320")), now: now)
        let answer = try view(identifier: "agentPaneAnswer", in: card, as: NSTextField.self)
        XCTAssertEqual(answer.maximumNumberOfLines, 3)
        XCTAssertEqual(answer.toolTip, "已把寬度改成 320")
        XCTAssertFalse(answer.isHiddenOrHasHiddenAncestor)

        card.show(summary(activity: activity(answer: nil)), now: now)
        XCTAssertTrue(answer.isHiddenOrHasHiddenAncestor)
    }

    func testAnswerWithoutSpacesStaysWithinThreeLines() throws {
        let card = laidOut(AgentPaneCardView())
        card.show(summary(activity: activity(answer: String(repeating: "a", count: 200))), now: now)
        card.layoutSubtreeIfNeeded()
        let answer = try view(identifier: "agentPaneAnswer", in: card, as: NSTextField.self)
        let lineHeight = try XCTUnwrap(answer.font).boundingRectForFont.height
        XCTAssertLessThanOrEqual(answer.frame.height, ceil(lineHeight) * 3 + 1)
        XCTAssertGreaterThan(answer.frame.height, 0)
    }

    /// spec 4.2：回答摘要最多 3 行。長回答要真的換行排滿 3 行，不能只剩一行截斷；短回答維持一行；卡片高度仍等於內容。
    func testLongAnswerWrapsToThreeLines() throws {
        let longAnswer = "已把 Inspector 改成 AI 工作台：拿掉 Workspace 卡片與 TERMINALS 名冊，每個 Claude Code／Codex 窗格一張卡片，"
            + "顯示狀態、最後回答與執行中的子代理。另外修正了點「子代理 N」時不會捲到卡片的問題，全套 696 個測試都通過。"
        for isCompact in [false, true] {
            let (card, host) = hosted(answer: longAnswer, isCompact: isCompact)
            let answer = try view(identifier: "agentPaneAnswer", in: card, as: NSTextField.self)
            let lineHeight = try XCTUnwrap(answer.font).boundingRectForFont.height
            XCTAssertGreaterThan(answer.frame.height, lineHeight * 2, "compact=\(isCompact)：長回答換到第 3 行")
            XCTAssertLessThanOrEqual(answer.frame.height, ceil(lineHeight) * 3 + 1, "compact=\(isCompact)：最多 3 行")
            XCTAssertLessThanOrEqual(host.convert(answer.bounds, from: answer).maxX, host.bounds.width, "compact=\(isCompact)：不超出卡片")
            XCTAssertEqual(card.frame.height, card.fittingSize.height, accuracy: 1, "compact=\(isCompact)：卡片高度等於內容")
            XCTAssertEqual(answer.toolTip, longAnswer, "tooltip 是完整回答")
        }

        let (shortCard, _) = hosted(answer: "好了，已經 push。")
        let shortAnswer = try view(identifier: "agentPaneAnswer", in: shortCard, as: NSTextField.self)
        let lineHeight = try XCTUnwrap(shortAnswer.font).boundingRectForFont.height
        XCTAssertGreaterThan(shortAnswer.frame.height, 0)
        XCTAssertLessThanOrEqual(shortAnswer.frame.height, ceil(lineHeight) + 1, "短回答只有一行")

        let (noSpaceCard, noSpaceHost) = hosted(answer: String(repeating: "a", count: 200))
        let noSpaceAnswer = try view(identifier: "agentPaneAnswer", in: noSpaceCard, as: NSTextField.self)
        XCTAssertLessThanOrEqual(noSpaceAnswer.frame.height, ceil(lineHeight) * 3 + 1, "沒有空白的長字串也最多 3 行")
        XCTAssertLessThanOrEqual(noSpaceHost.convert(noSpaceAnswer.bounds, from: noSpaceAnswer).maxX, noSpaceHost.bounds.width)
    }

    /// 點到回答區（不可選取的 label）時，仍由整張卡片處理。
    func testClickOnAnswerActivatesCard() throws {
        let card = AgentPaneCardView()
        var activated = 0
        card.onActivate = { activated += 1 }
        card.show(summary(activity: activity(answer: "已把寬度改成 320")), now: now)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 296, height: 600))
        host.addSubview(card)
        card.frame = host.bounds
        card.layoutSubtreeIfNeeded()
        let answer = try view(identifier: "agentPaneAnswer", in: card, as: NSTextField.self)
        XCTAssertFalse(answer.isSelectable)
        let center = host.convert(NSPoint(x: answer.bounds.midX, y: answer.bounds.midY), from: answer)
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: center, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let hit = try XCTUnwrap(host.hitTest(center))
        XCTAssertTrue(hit.isDescendant(of: answer), "點到的是回答，現在是 \(hit)")
        hit.mouseDown(with: event)
        XCTAssertEqual(activated, 1)
        card.mouseDown(with: event)
        XCTAssertEqual(activated, 2)
    }

    func testNoActivityShowsUnreadableNote() {
        let card = AgentPaneCardView()
        card.show(summary(activity: nil), now: now)
        XCTAssertTrue(visibleTexts(in: card).contains("讀不到 Claude Code 的狀態。"))
        XCTAssertTrue(descendants(of: NSTextField.self, in: card)
            .filter { $0.identifier?.rawValue == "agentPaneAnswer" }.allSatisfy(\.isHiddenOrHasHiddenAncestor))
        XCTAssertFalse(visibleTexts(in: card).contains("子代理"))
    }

    func testCodexPaneCardUsesCodexWording() {
        let card = AgentPaneCardView()
        card.show(summary(activity: nil, agent: .codex), now: now)
        XCTAssertTrue(visibleTexts(in: card).contains("讀不到 Codex 的狀態。"))
        card.show(summary(activity: nil, agent: .claude), now: now)
        XCTAssertTrue(visibleTexts(in: card).contains("讀不到 Claude Code 的狀態。"))
    }

    /// 長時間的 session 會累積很多子代理：只列執行中與失敗的，失敗的新的在前；計數仍是全部。
    func testSubagentsListOnlyRunningAndFailed() {
        let agents = [
            subagent("跑", .running),
            subagent("完成1", .completed), subagent("完成2", .completed),
            subagent("停", .stopped),
            subagent("舊失敗", .failed("舊"), endedAgo: 50), subagent("新失敗", .failed("新"), endedAgo: 5),
        ]
        let card = AgentPaneCardView()
        card.show(summary(activity: activity(.busy, subagents: agents)), now: now)
        let rows = descendants(of: NSView.self, in: card).filter { $0.identifier?.rawValue == "subagentRow" }
        let tokens = rows.flatMap { descendants(of: StatusBadge.self, in: $0) }.compactMap(\.indicator?.token)
        XCTAssertEqual(tokens, ["RUN", "FAIL", "FAIL"])
        let names = rows.flatMap { descendants(of: NSTextField.self, in: $0) }.map(\.stringValue)
        XCTAssertLessThan(try! XCTUnwrap(names.firstIndex(of: "新失敗")), try! XCTUnwrap(names.firstIndex(of: "舊失敗")))
        let texts = visibleTexts(in: card)
        XCTAssertTrue(texts.contains("1 執行中/6"))
        XCTAssertFalse(texts.contains { $0.contains("另有") })
    }

    func testSubagentSectionHiddenWithoutRunningOrFailed() {
        let card = AgentPaneCardView()
        card.show(summary(activity: activity(.idle, subagents: [subagent("完成", .completed), subagent("停", .stopped)])), now: now)
        XCTAssertFalse(visibleTexts(in: card).contains("子代理"))
        XCTAssertTrue(descendants(of: TreeBranchView.self, in: card).filter { !$0.isHiddenOrHasHiddenAncestor }.isEmpty)
    }

    /// 每列的語音名稱與 tooltip：名稱、狀態、經過時間；已結束的再加結束時間。
    func testSubagentRowAccessibilityLabel() {
        let running = Subagent(id: "a1", name: "讀程式", state: .running, activity: "Read App.swift",
                               startedAt: Date(timeIntervalSince1970: 1_792_000_000),
                               lastActivityAt: Date(timeIntervalSince1970: 1_792_000_050))
        let failed = Subagent(id: "a3", name: "建置", state: .failed("建置失敗"), activity: "Bash 執行建置",
                              startedAt: Date(timeIntervalSince1970: 1_792_000_010),
                              lastActivityAt: Date(timeIntervalSince1970: 1_792_000_060))
        let card = AgentPaneCardView()
        card.show(summary(activity: activity(.waiting("permission prompt"), subagents: [running, failed])), now: now)
        let rows = descendants(of: NSView.self, in: card).filter { $0.identifier?.rawValue == "subagentRow" }
        XCTAssertEqual(rows.count, 2)
        guard rows.count == 2 else { return }
        XCTAssertEqual(rows[0].accessibilityLabel(), "讀程式，執行中，1 分 40 秒，Read App.swift")
        XCTAssertEqual(rows[0].toolTip, "讀程式，執行中，1 分 40 秒")
        let endTime = Self.clockTime(Date(timeIntervalSince1970: 1_792_000_060))
        XCTAssertEqual(rows[1].accessibilityLabel(), "建置，失敗，50 秒，\(endTime) 結束，建置失敗")
        XCTAssertEqual(rows[1].toolTip, "建置，失敗，50 秒，\(endTime) 結束")
        XCTAssertTrue(rows.allSatisfy { $0.isAccessibilityElement() })
    }

    func testCardIsAccessibilityButton() throws {
        let card = AgentPaneCardView()
        var activated = 0
        card.onActivate = { activated += 1 }
        card.show(summary(activity: activity(answer: "已把寬度改成 320"), isActive: true), now: now)
        XCTAssertEqual(card.accessibilityRole(), .button)
        XCTAssertEqual(card.accessibilityLabel(),
                       "Claude Code，介面大小，Tab 2，\(SessionStatus.idle.spokenName)，閒置 30 秒，已把寬度改成 320")
        XCTAssertTrue(card.isAccessibilitySelected())
        XCTAssertTrue(card.accessibilityPerformPress())
        XCTAssertEqual(activated, 1)
        XCTAssertEqual(card.accessibilityChildren()?.count, 0, "標題、狀態與回答只由卡片念一次")

        card.show(summary(activity: nil), now: now)
        XCTAssertEqual(card.accessibilityChildren()?.count, 0, "讀不到狀態的說明也只由卡片念")

        card.show(summary(activity: activity(.busy, subagents: [subagent("跑", .running), subagent("壞", .failed("x"))])), now: now)
        let list = try XCTUnwrap(card.accessibilityChildren()?.first as? NSView)
        XCTAssertEqual(card.accessibilityChildren()?.count, 1, "只剩子代理清單")
        XCTAssertEqual(list.accessibilityRole(), .list)
        let rows = descendants(of: NSView.self, in: list).filter { $0.identifier?.rawValue == "subagentRow" }
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { $0.isAccessibilityElement() }, "子代理列仍各自是元素")

        card.show(summary(activity: activity(), isActive: false), now: now)
        XCTAssertFalse(card.isAccessibilitySelected())
    }

    func testCompactCardHidesElapsed() {
        let card = AgentPaneCardView()
        card.isCompact = true
        card.show(summary(activity: activity(.busy, subagents: [subagent("跑", .running), subagent("壞", .failed("x"))])), now: now)
        XCTAssertFalse(descendants(of: StatusBadge.self, in: card).filter { !$0.isHiddenOrHasHiddenAncestor }.isEmpty)
        XCTAssertFalse(visibleTexts(in: card).contains(where: isElapsedTime))
    }

    /// 卡片不自己捲動（spec 4.1）：子代理再多也全部排出來，卡片跟內容一樣高，只有 Inspector 的區段捲動。
    func testManySubagentsGrowCardInsteadOfScrolling() {
        let many = (0..<40).map { subagent("子代理 \($0)", .running) }
        let card = AgentPaneCardView()
        card.show(summary(activity: activity(.busy, subagents: many)), now: now)
        card.translatesAutoresizingMaskIntoConstraints = false
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 296, height: 300))
        host.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: host.topAnchor),
            card.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
        host.layoutSubtreeIfNeeded()

        XCTAssertTrue(descendants(of: NSScrollView.self, in: card).isEmpty, "卡片內沒有捲動區")
        XCTAssertEqual(card.frame.height, card.fittingSize.height, accuracy: 1, "卡片高度等於全部內容")
        XCTAssertGreaterThan(card.frame.height, host.frame.height, "40 個子代理全部排出來")
    }

    // MARK: - 輔助

    /// 像 Inspector 一樣：卡片寬度跟著外層、高度由內容決定。
    private func hosted(answer: String, isCompact: Bool = false, width: CGFloat = 296) -> (AgentPaneCardView, NSView) {
        let card = AgentPaneCardView()
        card.isCompact = isCompact
        card.show(summary(activity: activity(answer: answer)), now: now)
        card.translatesAutoresizingMaskIntoConstraints = false
        let host = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 600))
        host.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: host.topAnchor),
            card.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
        host.layoutSubtreeIfNeeded()
        return (card, host)
    }

    private func isElapsedTime(_ text: String) -> Bool {
        text.range(of: #"^\d+ (秒|分 \d+ 秒|小時 \d+ 分)$"#, options: .regularExpression) != nil
    }

    private func mainBadge(in card: AgentPaneCardView) throws -> StatusBadge {
        try view(identifier: "mainConversationStatus", in: card, as: StatusBadge.self)
    }

    private func view<T: NSView>(identifier: String, in root: NSView, as type: T.Type) throws -> T {
        try XCTUnwrap(descendants(of: type, in: root).first { $0.identifier?.rawValue == identifier }, identifier)
    }

    /// 卡片（`InspectorGroupView` 裡有底色的那層）的底色。
    private func cardFill(of card: AgentPaneCardView) throws -> CGColor? {
        let group = try XCTUnwrap(descendants(of: InspectorGroupView.self, in: card).first)
        return group.subviews.compactMap { $0.layer?.backgroundColor }.first
    }

    private static func clockTime(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    private func visibleTexts(in root: NSView) -> [String] {
        descendants(of: NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func descendants<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        root.subviews.flatMap { subview in ((subview as? T).map { [$0] } ?? []) + descendants(of: type, in: subview) }
    }
}
