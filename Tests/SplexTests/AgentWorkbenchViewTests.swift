import AppKit
import XCTest
@testable import Splex

/// Inspector「AI 窗格」區段：標題與數量、每個 AI 窗格一張卡片、依 sessionID 重用卡片，以及捲到作用中卡片。
@MainActor
final class AgentWorkbenchViewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_792_000_100)

    private func summary(_ sessionID: SessionID = SessionID(), tab: Int = 1, title: String = "Claude Code",
                         isActive: Bool = false, changedAgo: TimeInterval = 30) -> AgentPaneSummary {
        let activity = AgentActivity(sessionId: "s", status: .idle, statusChangedAt: now.addingTimeInterval(-changedAgo),
                                     lastAnswer: "好了", subagents: [])
        return AgentPaneSummary(sessionID: sessionID, tabNumber: tab, title: title, codingAgent: .claude, status: .idle,
                                notice: nil, activity: activity, isActive: isActive)
    }

    private func summary(status: SessionStatus) -> AgentPaneSummary {
        AgentPaneSummary(sessionID: SessionID(), tabNumber: 1, title: "窗格", codingAgent: .claude, status: status,
                         notice: nil, activity: nil, isActive: false)
    }

    private func summaries(_ sessionIDs: [SessionID], activeIndex: Int? = nil, changedAgo: TimeInterval = 30) -> [AgentPaneSummary] {
        sessionIDs.enumerated().map { index, sessionID in
            summary(sessionID, tab: index + 1, title: "窗格 \(index + 1)", isActive: index == activeIndex, changedAgo: changedAgo)
        }
    }

    /// 放進視窗才會捲到作用中的卡片（收起或不在畫面上時不捲）。
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        super.tearDown()
    }

    private func laidOut(_ workbench: AgentWorkbenchView, width: CGFloat = 296, height: CGFloat = 600) -> AgentWorkbenchView {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 700), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSView()
        window.contentView?.addSubview(workbench)
        windows.append(window)
        workbench.frame = NSRect(x: 0, y: 0, width: width, height: height)
        workbench.layoutSubtreeIfNeeded()
        return workbench
    }

    /// 排版後等主佇列上已排定的工作（排版時延後的捲動）跑完；主佇列依序執行，排在後面的這一個跑到就代表前面的都跑完了。
    private func layOutAndDrainMainQueue(_ workbench: AgentWorkbenchView) {
        workbench.layoutSubtreeIfNeeded()
        let drained = expectation(description: "主佇列已排定的工作跑完")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)
    }

    /// 捲到作用中卡片延到排版結束後才做：一邊排版一邊等到卡片看得到。
    private func waitUntilVisible(_ card: AgentPaneCardView, in workbench: AgentWorkbenchView, _ description: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        waitUntil(description, timeout: 2, file: file, line: line) {
            workbench.layoutSubtreeIfNeeded()
            return (try? isVisible(card, in: workbench)) == true
        }
    }

    private func isVisible(_ card: AgentPaneCardView, in workbench: AgentWorkbenchView) throws -> Bool {
        let scroll = try scrollView(in: workbench)
        let documentView = try XCTUnwrap(scroll.documentView)
        return scroll.documentVisibleRect.intersects(card.convert(card.bounds, to: documentView))
    }

    private func scrollToBottom(_ workbench: AgentWorkbenchView) throws {
        let scroll = try scrollView(in: workbench)
        let documentView = try XCTUnwrap(scroll.documentView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: documentView.frame.height - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func testHeaderShowsTitleAndPerStatusCounts() throws {
        let workbench = laidOut(AgentWorkbenchView())
        workbench.show([summary(status: .idle), summary(status: .running), summary(status: .idle)], now: now)

        XCTAssertTrue(visibleTexts(in: workbench).contains("AI 窗格"))
        let group = try countGroup(in: workbench)
        XCTAssertFalse(group.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(countEntries(in: group), [.init(status: .running, number: "1"), .init(status: .idle, number: "2")])
    }

    func testHeaderOrdersWaitFailRunIdleAndShowsGlyphOnlyBadges() throws {
        let workbench = laidOut(AgentWorkbenchView())
        workbench.show([.idle, .running, .failed, .waiting].map { summary(status: $0) }, now: now)

        let group = try countGroup(in: workbench)
        XCTAssertEqual(countEntries(in: group).map(\.status), [.waiting, .failed, .running, .idle])
        XCTAssertTrue(descendants(of: StatusBadge.self, in: group).allSatisfy { $0.style == .glyph })
    }

    func testHeaderHidesZeroKindsAndFailOnlyWhenPresent() throws {
        let workbench = laidOut(AgentWorkbenchView())
        workbench.show([summary(status: .running), summary(status: .running)], now: now)
        XCTAssertEqual(countEntries(in: try countGroup(in: workbench)), [.init(status: .running, number: "2")])

        workbench.show([summary(status: .running), summary(status: .failed)], now: now)
        XCTAssertEqual(countEntries(in: try countGroup(in: workbench)).map(\.status), [.failed, .running])

        workbench.show([summary(status: .running)], now: now)
        XCTAssertEqual(countEntries(in: try countGroup(in: workbench)).map(\.status), [.running])
    }

    func testHeaderAccessibilityLabelAndToolTipAreTheSameSentence() throws {
        let workbench = laidOut(AgentWorkbenchView())
        workbench.show([.idle, .running, .failed, .waiting, .idle].map { summary(status: $0) }, now: now)

        let group = try countGroup(in: workbench)
        let sentence = "5 個 AI 窗格：1 個在等你、1 個失敗、1 個執行中、2 個閒置"
        XCTAssertEqual(group.accessibilityLabel(), sentence)
        XCTAssertEqual(group.toolTip, sentence)
        XCTAssertTrue(group.isAccessibilityElement())
    }

    func testHeaderCountViewsAreKeptWhileCountsStaySame() throws {
        let workbench = laidOut(AgentWorkbenchView())
        workbench.show([summary(status: .running)], now: now)
        let badge = try XCTUnwrap(descendants(of: StatusBadge.self, in: try countGroup(in: workbench)).first)

        workbench.show([summary(status: .running)], now: now.addingTimeInterval(2))

        XCTAssertTrue(descendants(of: StatusBadge.self, in: try countGroup(in: workbench)).first === badge, "數量沒變不重建")
    }

    func testCompactHeaderKeepsGlyphBadgesOnOneLine() throws {
        let workbench = laidOut(AgentWorkbenchView(), width: 240)
        workbench.isCompact = true
        workbench.show([.waiting, .failed, .running, .idle].map { summary(status: $0) }, now: now)
        workbench.layoutSubtreeIfNeeded()

        let group = try countGroup(in: workbench)
        XCTAssertTrue(descendants(of: StatusBadge.self, in: group).allSatisfy { $0.style == .glyph })
        XCTAssertLessThanOrEqual(group.convert(group.bounds, to: workbench).maxX, workbench.bounds.width)
        XCTAssertLessThan(group.frame.height, 24, "同一行")
    }

    func testEmptyState() throws {
        let workbench = laidOut(AgentWorkbenchView())
        workbench.show([], now: now)

        XCTAssertTrue(visibleTexts(in: workbench).contains("這個 Workspace 沒有執行 Claude Code 或 Codex 的窗格。"))
        XCTAssertTrue(try countGroup(in: workbench).isHiddenOrHasHiddenAncestor, "沒有卡片時不顯示數量")
        XCTAssertTrue(workbench.cards.isEmpty)

        workbench.show([summary()], now: now)
        XCTAssertFalse(visibleTexts(in: workbench).contains("這個 Workspace 沒有執行 Claude Code 或 Codex 的窗格。"))
    }

    /// 每 2 秒更新、窗格組成不變時，卡片 View 是同一個物件，不拆掉重建（避免閃爍）。
    func testRefreshReusesCardViews() {
        let workbench = laidOut(AgentWorkbenchView())
        let ids = [SessionID(), SessionID(), SessionID()]
        workbench.show(summaries(ids, changedAgo: 30), now: now)
        let before = workbench.cards

        workbench.show(summaries(ids, changedAgo: 32), now: now)

        XCTAssertEqual(workbench.cards.count, 3)
        for (old, new) in zip(before, workbench.cards) {
            XCTAssertTrue(old === new, "同一個窗格沿用同一張卡片")
        }
        XCTAssertEqual(workbench.cards.map { $0.summary?.sessionID }, ids)
    }

    func testRemovesCardsForGonePanes() {
        let workbench = laidOut(AgentWorkbenchView())
        let ids = [SessionID(), SessionID(), SessionID()]
        workbench.show(summaries(ids), now: now)
        let gone = workbench.cards[1]

        workbench.show(summaries([ids[0], ids[2]]), now: now)

        XCTAssertEqual(workbench.cards.count, 2)
        XCTAssertEqual(workbench.cards.map { $0.summary?.sessionID }, [ids[0], ids[2]])
        XCTAssertNil(gone.superview, "關閉的窗格不留卡片")
        XCTAssertFalse(descendants(of: AgentPaneCardView.self, in: workbench).contains { $0 === gone })
    }

    /// 兩個窗格標題相同時仍各有一張卡片，點了跳到各自的窗格。
    func testSameTitlesKeepSeparateCards() {
        let workbench = laidOut(AgentWorkbenchView())
        let first = SessionID()
        let second = SessionID()
        var revealed: [SessionID] = []
        workbench.onReveal = { revealed.append($0) }

        workbench.show([summary(first, tab: 1), summary(second, tab: 2)], now: now)

        XCTAssertEqual(workbench.cards.count, 2)
        XCTAssertTrue(workbench.cards[1].accessibilityPerformPress())
        XCTAssertEqual(revealed, [second])
    }

    func testScrollsActiveCardIntoViewWhenActiveChanges() throws {
        let workbench = laidOut(AgentWorkbenchView(), height: 300)
        let ids = (0..<10).map { _ in SessionID() }
        workbench.show(summaries(ids, activeIndex: 0), now: now)
        layOutAndDrainMainQueue(workbench)

        workbench.show(summaries(ids, activeIndex: 9), now: now)
        workbench.layoutSubtreeIfNeeded()

        let scroll = try scrollView(in: workbench)
        XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).frame.height, scroll.frame.height, "卡片放不下，要捲動")
        waitUntilVisible(try XCTUnwrap(workbench.cards.last), in: workbench, "作用中窗格改變時捲到它的卡片")
    }

    /// 排版途中不強制排版也不捲動（避免巢狀排版）；這次排版結束、主佇列輪到時才捲到作用中卡片。
    func testScrollToActiveCardWaitsUntilLayoutPassEnds() throws {
        let workbench = laidOut(AgentWorkbenchView(), height: 300)
        let ids = (0..<10).map { _ in SessionID() }
        workbench.show(summaries(ids, activeIndex: 0), now: now)
        layOutAndDrainMainQueue(workbench)

        workbench.show(summaries(ids, activeIndex: 9), now: now)
        workbench.layoutSubtreeIfNeeded()
        let last = try XCTUnwrap(workbench.cards.last)
        XCTAssertFalse(try isVisible(last, in: workbench), "排版當下還沒捲")

        waitUntilVisible(last, in: workbench, "排版結束後捲到作用中窗格的卡片")
    }

    /// 使用者往下捲後，作用中窗格沒變的更新不能把畫面捲回去。
    func testRefreshKeepsScrollPositionWhenActiveUnchanged() throws {
        let workbench = laidOut(AgentWorkbenchView(), height: 300)
        let ids = (0..<10).map { _ in SessionID() }
        workbench.show(summaries(ids, activeIndex: 0), now: now)
        layOutAndDrainMainQueue(workbench)
        let scroll = try scrollView(in: workbench)
        let documentView = try XCTUnwrap(scroll.documentView)
        let bottom = documentView.frame.height - scroll.contentView.bounds.height
        XCTAssertGreaterThan(bottom, 0)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom))
        scroll.reflectScrolledClipView(scroll.contentView)
        let before = scroll.documentVisibleRect.origin.y

        workbench.show(summaries(ids, activeIndex: 0, changedAgo: 32), now: now)
        layOutAndDrainMainQueue(workbench)

        XCTAssertEqual(scroll.documentVisibleRect.origin.y, before, accuracy: 0.5, "作用中窗格沒變時不捲動")
    }

    /// 點作用中窗格的「子代理 N」：作用中沒變，也要捲到它的卡片。
    func testRevealActiveCardScrollsEvenWhenActiveUnchanged() throws {
        let workbench = laidOut(AgentWorkbenchView(), height: 300)
        let ids = (0..<10).map { _ in SessionID() }
        workbench.show(summaries(ids, activeIndex: 0), now: now)
        layOutAndDrainMainQueue(workbench)
        try scrollToBottom(workbench)
        let first = try XCTUnwrap(workbench.cards.first)
        XCTAssertFalse(try isVisible(first, in: workbench))

        workbench.revealActiveCard()
        workbench.layoutSubtreeIfNeeded()

        waitUntilVisible(first, in: workbench, "捲回作用中窗格的卡片")
    }

    /// 不在畫面上（不在視窗裡）時的排版不算捲過：放進視窗後才捲到作用中窗格的卡片。
    func testPendingScrollWaitsUntilWorkbenchIsInWindow() throws {
        let workbench = AgentWorkbenchView()
        workbench.frame = NSRect(x: 0, y: 0, width: 296, height: 300)
        let ids = (0..<10).map { _ in SessionID() }
        // 選中間那張：停在最上面時看不到它，只有真的捲到它才看得到。
        workbench.show(summaries(ids, activeIndex: 5), now: now)
        workbench.layoutSubtreeIfNeeded()
        let scroll = try scrollView(in: workbench)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)

        _ = laidOut(workbench, height: 300)

        waitUntilVisible(workbench.cards[5], in: workbench, "放進視窗後捲到作用中窗格的卡片")
    }

    /// 子代理很多的卡片不在卡片內捲動，而是由區段本身捲動。
    func testCardWithManySubagentsScrollsWithWorkbench() throws {
        let workbench = laidOut(AgentWorkbenchView(), height: 300)
        let subagents = (0..<40).map {
            Subagent(id: "a\($0)", name: "子代理 \($0)", state: .running, activity: "思考中",
                     startedAt: now.addingTimeInterval(-100), lastActivityAt: now.addingTimeInterval(-10))
        }
        let activity = AgentActivity(sessionId: "s", status: .busy, statusChangedAt: now.addingTimeInterval(-30),
                                     lastAnswer: nil, subagents: subagents)
        workbench.show([AgentPaneSummary(sessionID: SessionID(), tabNumber: 1, title: "Claude Code", codingAgent: .claude,
                                         status: .running, notice: nil, activity: activity, isActive: true)], now: now)
        workbench.layoutSubtreeIfNeeded()

        let scrolls = descendants(of: NSScrollView.self, in: workbench)
        XCTAssertEqual(scrolls.count, 1, "只有區段本身捲動")
        let scroll = try XCTUnwrap(scrolls.first)
        XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).frame.height, scroll.frame.height, "放不下的子代理隨區段捲動")
        let card = try XCTUnwrap(workbench.cards.first)
        XCTAssertEqual(card.frame.height, card.fittingSize.height, accuracy: 1, "卡片跟內容一樣高")
    }

    func testCompactPropagatesToCards() {
        let workbench = laidOut(AgentWorkbenchView())
        workbench.show([summary(), summary()], now: now)

        workbench.isCompact = true
        XCTAssertTrue(workbench.cards.allSatisfy(\.isCompact))

        workbench.show([summary(), summary(), summary()], now: now)
        XCTAssertTrue(workbench.cards.allSatisfy(\.isCompact), "之後新增的卡片也是精簡版面")
    }

    // MARK: - 輔助

    private func countGroup(in root: NSView) throws -> NSView {
        try XCTUnwrap(descendants(of: NSView.self, in: root).first { $0.identifier?.rawValue == "agentPaneCount" })
    }

    private struct CountEntry: Equatable {
        let status: SessionStatus
        let number: String
    }

    /// 標題列右側由左到右的「符號＋數字」。
    private func countEntries(in group: NSView) -> [CountEntry] {
        descendants(of: StatusBadge.self, in: group).compactMap { badge in
            guard let status = badge.status,
                  let number = badge.superview.flatMap({ descendants(of: NSTextField.self, in: $0).first?.stringValue })
            else { return nil }
            return CountEntry(status: status, number: number)
        }
    }

    private func scrollView(in root: NSView) throws -> NSScrollView {
        try XCTUnwrap(descendants(of: NSScrollView.self, in: root).first)
    }

    private func visibleTexts(in root: NSView) -> [String] {
        descendants(of: NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func descendants<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        root.subviews.flatMap { subview in ((subview as? T).map { [$0] } ?? []) + descendants(of: type, in: subview) }
    }
}
