import AppKit
import XCTest
@testable import Splex

@MainActor
final class DepartmentCardTests: XCTestCase {
    func testWaitingPausedQueuedAndIdleCards() async throws {
        let cards = try DepartmentCardFixture(issues: makeIssueListDoubles())
        defer { cards.close() }
        try await cards.refreshEMS("idle")
        try cards.check(cards.ems, "和 SITE · 已停下", summary: "閒置")
        try cards.check(cards.site, "和 EMS · 已停下", summary: "沒有執行")

        let outbound = try cards.send(from: cards.ems, to: cards.site)
        try cards.check(cards.ems, "等 SITE 有空", summary: "來回 1/10")
        try cards.check(cards.site, "和 EMS · 有訊息待處理", summary: "沒有執行")
        try cards.deliverWithoutTurn(to: cards.site.id, message: outbound)
        try cards.check(cards.ems, "等 SITE 回覆", summary: "來回 1/10")
        try cards.check(cards.site, "和 EMS · 已停下", summary: "沒有執行")

        try cards.center.setAllPaused(true)
        try cards.check(cards.ems, "和 SITE · 已暫停", summary: "來回 1/10")
        XCTAssertEqual(try cards.row(cards.ems).badge.symbolName, "pause.fill")
        let decision = try cards.center.relayMessage(in: cards.thread, from: cards.ems.id, to: .user,
                                                     kind: .question, body: "可以繼續嗎？")
        try cards.check(cards.ems, "和 SITE · 等你決定", summary: "1 件等你")
        XCTAssertEqual(try cards.row(cards.ems).badge.symbolName, "pause.fill")
        try cards.center.markHandled(decision.id, in: cards.thread)
        try cards.center.setAllPaused(false)
        try cards.check(cards.ems, "和 SITE · 已停下", summary: "來回 2/10")
        try cards.center.endConversation(cards.thread)
        let row = try cards.row(cards.ems)
        XCTAssertEqual(row.duty.stringValue, cards.ems.duty)
        XCTAssertEqual(row.toolTip, cards.ems.duty)
    }

    func testOnlyDepartmentTurnsShowProcessingAndAuthorization() async throws {
        let cards = try DepartmentCardFixture(issues: makeIssueListDoubles())
        defer { cards.close() }
        let outbound = try cards.send(from: cards.ems, to: cards.site)
        try cards.deliverWithoutTurn(to: cards.site.id, message: outbound)
        try await cards.refreshEMS("idle")
        cards.terminal.simulateUserInput(submitted: true)
        try await cards.refreshEMS("busy")
        try cards.check(cards.ems, "等 SITE 回覆", summary: "來回 1/10")

        try cards.registerEMS("idle")
        _ = try cards.send(from: cards.site, to: cards.ems)
        try await cards.startTurn()
        try cards.check(cards.ems, "正在回覆 SITE", summary: "來回 2/10")
        _ = try cards.center.send(in: cards.thread, from: .user, to: .department(cards.ems.id),
                                  kind: .interjection, body: "下一則")
        try cards.check(cards.ems, "正在回覆 SITE", summary: "來回 2/10")
        try await cards.refreshEMS("busy")
        try await cards.refreshEMS("waiting", waitingFor: "permission prompt")
        try cards.check(cards.ems, "和 SITE · 等你授權", summary: "來回 2/10")
        try await cards.refreshEMS("waiting", waitingFor: "input needed")
        try cards.check(cards.ems, "和 SITE · 等你回答", summary: "來回 2/10")
        _ = try cards.send(from: cards.ems, to: cards.site)
        cards.observeEMS(.idle)
        try cards.check(cards.ems, "和 SITE · 有訊息待處理", summary: "來回 3/10")
        try cards.registerEMS("idle")
        try await cards.startTurn()
        try cards.check(cards.ems, "和 SITE · 處理中", summary: "來回 3/10")
    }

    func testUnconfirmedDeliveryAfterResumeOutranksIncomingAndOnlyAppearsOnSender() throws {
        let cards = try DepartmentCardFixture(issues: makeIssueListDoubles())
        defer { cards.close() }
        _ = try cards.send(from: cards.ems, to: cards.site)
        let attempt = try XCTUnwrap(cards.center.nextDelivery(for: cards.site.id))
        try cards.check(cards.ems, "等 SITE 有空", summary: "來回 1/10")
        try cards.check(cards.site, "和 EMS · 有訊息待處理", summary: "沒有執行")
        try cards.center.reportDelivery(attempt.address, outcome: .unconfirmed)
        try cards.check(cards.ems, "和 SITE · 已暫停", summary: "來回 1/10")
        try cards.check(cards.site, "和 EMS · 已暫停", summary: "沒有執行")

        try cards.center.resumeConversation(cards.thread)
        try cards.check(cards.ems, "SITE 沒有確認收到", summary: "來回 1/10")
        try cards.check(cards.site, "和 EMS · 已停下", summary: "沒有執行")
        _ = try cards.send(from: cards.site, to: cards.ems)
        try cards.check(cards.ems, "SITE 沒有確認收到", summary: "來回 2/10")
        try cards.check(cards.site, "等 EMS 有空", summary: "沒有執行")
        try cards.center.resolveUnconfirmedDelivery(attempt.address, resolution: .assumeDelivered)
        try cards.check(cards.ems, "和 SITE · 有訊息待處理", summary: "來回 2/10")
    }

    func testOldUnsentMessagesAreNotQueuedAfterReopening() throws {
        let cards = try DepartmentCardFixture(issues: makeIssueListDoubles())
        defer { cards.close() }
        _ = try cards.send(from: cards.ems, to: cards.site)
        try cards.center.endConversation(cards.thread)
        try cards.center.reopenConversation(cards.thread)
        try cards.center.resumeConversation(cards.thread)
        try cards.check(cards.ems, "和 SITE · 已停下", summary: "來回 1/10")
        try cards.check(cards.site, "和 EMS · 已停下", summary: "沒有執行")
    }

    func testPartnerStoppingWithoutReplyOnlyAppliesUntilNewDeliveryOrReply() throws {
        let cards = try DepartmentCardFixture(issues: makeIssueListDoubles())
        defer { cards.close() }
        let sent = try cards.send(from: cards.ems, to: cards.site)
        try cards.deliverWithoutTurn(to: cards.site.id, message: sent)
        try cards.center.recordStoppedWithoutMessage(cards.ems.id, in: cards.thread)
        try cards.check(cards.ems, "等 SITE 回覆", summary: "來回 1/10")
        try cards.center.recordStoppedWithoutMessage(cards.site.id, in: cards.thread)
        try cards.check(cards.ems, "SITE 停下了，沒有回覆", summary: "來回 1/10")
        try cards.check(cards.site, "和 EMS · 已停下", summary: "沒有執行")

        let followUp = try cards.center.send(in: cards.thread, from: .user, to: .department(cards.site.id),
                                             kind: .interjection, body: "新的交辦")
        try cards.check(cards.ems, "SITE 停下了，沒有回覆", summary: "來回 1/10")
        try cards.deliverWithoutTurn(to: cards.site.id, message: followUp)
        try cards.check(cards.ems, "等 SITE 回覆", summary: "來回 1/10")
        _ = try cards.center.relayMessage(in: cards.thread, from: cards.site.id, to: .user,
                                         kind: .reply, body: "已處理")
        try cards.check(cards.ems, "和 SITE · 已停下", summary: "來回 2/10")
    }

    func testTurnFinishingWithoutReplyUpdatesTheOtherCardAndRenamingFallsBack() async throws {
        let cards = try DepartmentCardFixture(issues: makeIssueListDoubles())
        defer { cards.close() }
        try cards.registerEMS("idle")
        _ = try cards.send(from: cards.site, to: cards.ems)
        try await cards.startTurn()
        cards.observeEMS(.busy)
        try cards.check(cards.site, "等 EMS 回覆", summary: "沒有執行")

        cards.observeEMS(.idle)
        try cards.check(cards.site, "EMS 停下了，沒有回覆", summary: "沒有執行")
        try cards.check(cards.ems, "和 SITE · 已停下", summary: "來回 1/10")
        try cards.center.updateDepartment(cards.ems.id, name: "後端", duty: cards.ems.duty)
        try cards.check(cards.site, "等 後端 回覆", summary: "沒有執行")
    }

    func testNoReplyUsesCompactTextInNarrowRowAndKeepsFullNameAndStatus() throws {
        let cards = try DepartmentCardFixture(issues: makeIssueListDoubles())
        defer { cards.close() }
        let sent = try cards.send(from: cards.ems, to: cards.site)
        try cards.deliverWithoutTurn(to: cards.site.id, message: sent)
        try cards.center.recordStoppedWithoutMessage(cards.site.id, in: cards.thread)
        let activity = try XCTUnwrap(DepartmentActivity.primary(
            for: cards.ems.id, conversations: cards.center.conversations, departments: cards.center.departments,
            turn: nil, allPaused: false))
        let longName = String(repeating: "場站管理", count: 5)
        var peer = activity.partner
        peer.name = longName
        let crowded = DepartmentActivity(
            conversationID: activity.conversationID, topic: activity.topic, partner: peer, status: activity.status,
            otherCount: 7, isPaused: false, messageCount: 1, messageLimit: 10, hasMessages: true)
        let sidebar = try XCTUnwrap(cards.scene.views(DepartmentSidebarView.self).first)
        let split = try XCTUnwrap(cards.scene.window.contentViewController as? NSSplitViewController)
        let sidebarRoot = try XCTUnwrap(split.splitViewItems.first?.viewController.view)
        let width = sidebarRoot.widthAnchor.constraint(equalToConstant: 240)
        width.isActive = true
        defer { width.isActive = false }
        sidebar.configure([.init(department: cards.ems, indicator: SessionStatus.idle.indicator, summary: "來回 1/10",
                                 pending: false, activity: crowded)], selected: cards.ems.id, allPaused: false, canAdd: false)
        let row = try cards.row(cards.ems)
        let line = try XCTUnwrap(row.activityView)
        let suffix = try XCTUnwrap(line.suffix)
        for (sidebarWidth, expected) in [(240.0, "停下了，沒有回覆"), (220.0, "沒有回覆"), (240.0, "停下了，沒有回覆")] {
            width.constant = sidebarWidth
            cards.scene.window.layoutIfNeeded()
            sidebar.layoutSubtreeIfNeeded()
            XCTAssertEqual(sidebar.bounds.width, sidebarWidth, accuracy: 0.1)
            XCTAssertEqual(suffix.stringValue, expected)
            XCTAssertGreaterThanOrEqual(suffix.bounds.width + 0.1, suffix.intrinsicContentSize.width)
        }
        width.constant = 220
        cards.scene.window.layoutIfNeeded()
        sidebar.layoutSubtreeIfNeeded()
        XCTAssertTrue(line.peerName.isHidden)
        XCTAssertEqual(line.other?.stringValue, "另 7 段")
        XCTAssertTrue(row.accessibilityLabel()?.contains("\(longName) 停下了，沒有回覆") == true)
        XCTAssertTrue(row.toolTip?.contains("\(longName) 停下了，沒有回覆") == true)
    }

    func testNewStatusesUseTheirPriorityAcrossConversations() throws {
        let cards = try DepartmentCardFixture(issues: makeIssueListDoubles())
        defer { cards.close() }
        let sent = try cards.send(from: cards.ems, to: cards.site)
        try cards.deliverWithoutTurn(to: cards.site.id, message: sent)
        try cards.center.recordStoppedWithoutMessage(cards.site.id, in: cards.thread)

        let app = cards.scene.departments[2]
        let appThread = try cards.center.openConversation(topic: "APP 對話", between: cards.ems.id, and: app.id)
        _ = try cards.send(from: cards.ems, to: app, in: appThread)
        try cards.check(cards.ems, "SITE 停下了，沒有回覆", summary: "來回 1/10")

        let attempt = try XCTUnwrap(cards.center.nextDelivery(for: app.id))
        try cards.center.reportDelivery(attempt.address, outcome: .unconfirmed)
        try cards.center.resumeConversation(appThread)
        _ = try cards.send(from: cards.site, to: cards.ems)
        try cards.check(cards.ems, "SPLEX 沒有確認收到", summary: "來回 1/10", topic: "APP 對話")

        try cards.center.resolveUnconfirmedDelivery(attempt.address, resolution: .assumeDelivered)
        try cards.check(cards.ems, "和 SITE · 有訊息待處理", summary: "來回 2/10")
    }

    func testCardSelectionAndSummaryFollowHighestPriorityAcrossHistoryTabs() async throws {
        let cards = try DepartmentCardFixture(issues: makeIssueListDoubles())
        defer { cards.close() }
        let app = cards.scene.departments[2]
        try cards.center.updateDepartment(app.id, name: "APP", duty: app.duty)
        let other = try cards.center.openConversation(topic: "APP 對話", between: cards.ems.id, and: app.id)
        let outbound = try cards.send(from: cards.ems, to: app, in: other)
        try cards.deliverWithoutTurn(to: app.id, message: outbound)
        let history = try cards.scene.openHistory()
        history.tabs.onSelect?(TabID(other.rawValue))
        try cards.registerEMS("idle")
        _ = try cards.send(from: cards.site, to: cards.ems)
        _ = try cards.send(from: cards.ems, to: cards.site)
        try await cards.startTurn()
        try cards.check(cards.ems, "正在回覆 SITE", summary: "來回 2/10")
        XCTAssertTrue(cards.scene.labels(in: try cards.row(cards.ems)).contains("另 1 段"))
        try cards.row(cards.ems).performClick(nil)
        try cards.checkSelectedTab(cards.thread, in: history)

        _ = try cards.center.relayMessage(in: other, from: cards.ems.id, to: .user, kind: .question, body: "請確認")
        try cards.check(cards.ems, "和 APP · 等你決定", summary: "1 件等你", topic: "APP 對話")
        try cards.row(cards.ems).performClick(nil)
        try cards.checkSelectedTab(other, in: history)
    }

    func testTiedStatusesUseLatestMessageTimeAcrossConversations() throws {
        let cards = try DepartmentCardFixture(issues: makeIssueListDoubles())
        defer { cards.close() }
        let app = cards.scene.departments[2]
        let other = try cards.center.openConversation(topic: "第二段", between: cards.ems.id, and: app.id)
        _ = try cards.send(from: app, to: cards.ems, in: other)
        cards.scene.clock.instant += 1
        _ = try cards.send(from: cards.site, to: cards.ems)
        try cards.check(cards.ems, "和 SITE · 有訊息待處理", summary: "來回 1/10")
        cards.scene.clock.instant += 1
        try cards.center.pauseConversation(other)
        try cards.center.resumeConversation(other)
        try cards.check(cards.ems, "和 SITE · 有訊息待處理", summary: "來回 1/10")
        _ = try cards.send(from: app, to: cards.ems, in: other)
        try cards.check(cards.ems, "和 SPLEX · 有訊息待處理", summary: "來回 2/10", topic: "第二段")
    }

    func testCurrentMarkIsUsedInsteadOfTheConversationSnapshot() throws {
        let cards = try DepartmentCardFixture(issues: makeIssueListDoubles())
        defer { cards.close() }
        var site = cards.site
        site.markNumber = 8
        let activity = try XCTUnwrap(DepartmentActivity.primary(
            for: cards.ems.id, conversations: cards.center.conversations, departments: [cards.ems, site],
            turn: nil, allPaused: false))
        let status = DepartmentCardStatusView(activity)
        XCTAssertEqual(status.mark.identifier?.rawValue, "department-mark-8")
        XCTAssertEqual(status.mark.frame.size, NSSize(width: 16, height: 16))
        XCTAssertFalse(status.mark.isAccessibilityElement())
    }

    func testProcessingDotsRespectReduceMotionAndStopOnCollapseAndTurnEnd() async throws {
        let cards = try DepartmentCardFixture(issues: makeIssueListDoubles())
        defer { cards.close() }
        try cards.registerEMS("idle")
        _ = try cards.send(from: cards.site, to: cards.ems)
        try await cards.startTurn()
        let processing = try cards.row(cards.ems)
        XCTAssertTrue(processing.accessibilityLabel()?.contains("正在回覆 SITE") == true)
        let dots = try XCTUnwrap(processing.activityView?.dots)
        let layers = try XCTUnwrap(dots.layer?.sublayers)
        XCTAssertEqual(layers.count, 3)
        XCTAssertTrue(layers.allSatisfy { $0.bounds.size == NSSize(width: 4, height: 4) })
        XCTAssertFalse(dots.isAccessibilityElement())
        dots.updateAnimation(visible: true, reduceMotion: false)
        XCTAssertTrue(dots.isAnimating)
        dots.updateAnimation(visible: true, reduceMotion: true)
        XCTAssertFalse(dots.isAnimating)
        XCTAssertTrue(layers.allSatisfy { $0.opacity > 0 && $0.backgroundColor != nil })

        let split = try XCTUnwrap(cards.scene.window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first)
        dots.updateAnimation(visible: true, reduceMotion: false)
        sidebar.isCollapsed = true
        XCTAssertFalse(dots.isAnimating)
        sidebar.isCollapsed = false
        dots.updateAnimation(visible: true, reduceMotion: false)
        cards.scene.window.orderOut(nil)
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: cards.scene.window)
        XCTAssertFalse(dots.isAnimating)
        cards.observeEMS(.busy)
        let currentDots = try XCTUnwrap(cards.row(cards.ems).activityView?.dots)
        currentDots.updateAnimation(visible: true, reduceMotion: false)
        cards.observeEMS(.idle)
        XCTAssertNil(try cards.row(cards.ems).activityView?.dots)
        XCTAssertFalse(currentDots.isAnimating)
    }

    func testTurnEndWithoutAConversationChangeUpdatesBothCards() async throws {
        let cards = try DepartmentCardFixture(issues: makeIssueListDoubles())
        defer { cards.close() }
        try cards.registerEMS("idle")
        let message = try cards.send(from: cards.site, to: cards.ems)
        try cards.check(cards.ems, "和 SITE · 有訊息待處理", summary: "來回 1/10")
        try cards.check(cards.site, "等 EMS 有空", summary: "沒有執行")
        try await cards.startTurn()
        try cards.check(cards.ems, "正在回覆 SITE", summary: "來回 1/10")
        cards.observeEMS(.busy)
        XCTAssertEqual(cards.center.conversations.first?.messages.first { $0.id == message.id }?
            .deliveryState(for: cards.ems.id), .delivered)
        try cards.check(cards.site, "等 EMS 回覆", summary: "沒有執行")

        _ = try cards.send(from: cards.ems, to: cards.site)
        try cards.check(cards.ems, "正在回覆 SITE", summary: "來回 2/10")
        try cards.check(cards.site, "和 EMS · 有訊息待處理", summary: "沒有執行")
        let beforeEnd = cards.center.conversations
        cards.observeEMS(.idle)
        XCTAssertEqual(cards.center.conversations, beforeEnd)
        try cards.check(cards.ems, "等 SITE 有空", summary: "來回 2/10")
        try cards.check(cards.site, "和 EMS · 有訊息待處理", summary: "沒有執行")
        try cards.center.pauseConversation(cards.thread)
        try cards.check(cards.ems, "和 SITE · 已暫停", summary: "來回 2/10")
        try cards.check(cards.site, "和 EMS · 已暫停", summary: "沒有執行")
        try cards.center.resumeConversation(cards.thread)
        try cards.center.updateDepartment(cards.site.id, name: "網站", duty: cards.site.duty)
        try cards.check(cards.ems, "等 網站 有空", summary: "來回 2/10")
        try cards.check(cards.site, "和 EMS · 有訊息待處理", summary: "沒有執行")
        try cards.center.endConversation(cards.thread)
        XCTAssertEqual(try cards.row(cards.ems).duty.stringValue, cards.ems.duty)
        XCTAssertEqual(try cards.row(cards.site).duty.stringValue, cards.site.duty)
    }
}

@MainActor
final class DepartmentCardFixture {
    let scene: DepartmentWindowFixture
    let home: ClaudeHomeFixture
    let ems: Department
    let site: Department
    let thread: DepartmentConversationID
    let channel: DepartmentChannel
    let sessionID: SessionID
    let terminal: FakeTerminalSession
    private let pid: Int32 = 4181
    private var statusTime = Date().timeIntervalSince1970 * 1_000

    var center: DepartmentCenter { scene.center }

    init(issues: IssueListTestDoubles, departmentCount: Int = 3) throws {
        home = try ClaudeHomeFixture()
        scene = try DepartmentWindowFixture(
            issues: issues,
            agentSources: AgentSources(usage: AgentUsageHomeFixture.emptyAgentSources.usage, activity: AgentActivitySource(
                claude: ClaudeActivityReader(home: home.home),
                codex: AgentUsageHomeFixture.emptyAgentSources.activity.codex)),
            departmentCount: departmentCount)
        ems = scene.departments[0]
        site = scene.departments[1]
        thread = try XCTUnwrap(scene.center.conversations.first?.id)
        try scene.center.endConversation(XCTUnwrap(scene.center.conversations.last?.id))
        channel = try XCTUnwrap(scene.controller.departmentChannel)
        terminal = try scene.runAgent(ems, pid: pid)
        sessionID = try XCTUnwrap(channel.pane(for: XCTUnwrap(scene.center.departments.first))?.sessionID)
    }

    func close() {
        scene.close()
        home.remove()
    }

    func registerEMS(_ status: String, waitingFor: String? = nil) throws {
        statusTime = max(statusTime + 1_000, (Date().timeIntervalSince1970 + 1) * 1_000)
        try home.register(pid: pid, sessionId: "ems", status: status, waitingFor: waitingFor,
                          statusUpdatedAt: statusTime)
    }

    func refreshEMS(_ status: String, waitingFor: String? = nil) async throws {
        try registerEMS(status, waitingFor: waitingFor)
        let refreshed = XCTestExpectation(description: "部門狀態更新")
        scene.controller.refreshAgents { refreshed.fulfill() }
        let result = await XCTWaiter.fulfillment(of: [refreshed], timeout: 2)
        XCTAssertEqual(result, .completed)
    }

    func observeEMS(_ status: AgentActivity.Status) {
        statusTime += 1_000
        let activity = AgentActivity(sessionId: "ems", status: status,
                                     statusChangedAt: Date(timeIntervalSince1970: statusTime / 1_000),
                                     lastAnswer: nil, subagents: [])
        _ = channel.observe([sessionID: activity])
    }

    func startTurn() async throws {
        let sent = await channel.deliverNext(to: ems.id)
        XCTAssertTrue(sent)
    }

    func send(from sender: Department, to recipient: Department, in conversation: DepartmentConversationID? = nil) throws
        -> DepartmentMessage {
        try center.relayMessage(in: conversation ?? thread, from: sender.id, to: .department(recipient.id),
                                kind: .reply, body: "部門訊息")
    }

    func deliverWithoutTurn(to recipient: DepartmentID, message: DepartmentMessage) throws {
        let delivery = try XCTUnwrap(center.nextDelivery(for: recipient))
        XCTAssertEqual(delivery.message.id, message.id)
        try center.reportDelivery(delivery.address, outcome: .delivered)
    }

    func checkSelectedTab(_ id: DepartmentConversationID, in history: DepartmentHistoryView) throws {
        let tab = try XCTUnwrap(scene.views(NSButton.self, in: history.tabs).first {
            $0.identifier?.rawValue == id.description && $0.accessibilityRole() == .radioButton
        })
        XCTAssertEqual(tab.state, .on)
    }

    func row(_ department: Department) throws -> DepartmentSidebarRow {
        try XCTUnwrap(scene.views(DepartmentSidebarRow.self).first { $0.identifier?.rawValue == department.id.description })
    }

    func check(_ department: Department, _ status: String, summary: String, topic: String = "場站代碼欄位",
               file: StaticString = #filePath, line: UInt = #line) throws {
        let row = try row(department)
        XCTAssertTrue(row.accessibilityLabel()?.contains(status) == true, row.accessibilityLabel() ?? "",
                      file: file, line: line)
        XCTAssertEqual(row.summary.stringValue, summary, file: file, line: line)
        let activity = try XCTUnwrap(row.activityView, file: file, line: line)
        XCTAssertEqual(activity.statusText, status, file: file, line: line)
        let partner = try XCTUnwrap(center.departments.first { $0.name == activity.peerName.stringValue },
                                    file: file, line: line)
        XCTAssertEqual(activity.mark.identifier?.rawValue, partner.markNumber.map { "department-mark-\($0)" },
                       file: file, line: line)
        XCTAssertFalse(activity.mark.isAccessibilityElement(), file: file, line: line)
        let processing = status.hasPrefix("正在回覆") || status.hasSuffix("· 處理中")
        XCTAssertEqual(activity.dots != nil, processing, file: file, line: line)
        if ["等你決定", "等你授權", "等你回答", "沒有確認收到"].contains(where: { status.hasSuffix($0) }) {
            XCTAssertEqual(activity.suffix?.textColor,
                           StatusColors.color(for: .waiting, palette: StatusBadge.palette,
                                              appearance: activity.effectiveAppearance),
                           file: file, line: line)
        }
        for text in [department.duty, topic, status] {
            XCTAssertTrue(row.toolTip?.contains(text) == true, row.toolTip ?? "", file: file, line: line)
        }
    }
}
