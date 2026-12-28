import AppKit
import XCTest
@testable import Splex

@MainActor
final class DepartmentWindowTests: XCTestCase {
    func testDepartmentCoverBlocksTerminalAndClosesOnWorkspaceChangeAndReveal() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(isGitHubEnabled: true))
        defer { scene.close() }
        let terminal = try XCTUnwrap(scene.manager.selectedWorkspace?.selectedTab?.paneSessions.values.first)
        let selectedTab = scene.manager.selectedWorkspace?.selectedTabID
        let action = try scene.menuItem("顯示往來紀錄")
        let terminalView = try XCTUnwrap(scene.manager.liveSession(terminal)?.view as? DepartmentTestTerminalView)
        scene.window.makeFirstResponder(terminalView)
        let resizes = terminalView.resizes

        scene.perform(action)
        XCTAssertTrue(scene.content.isTerminalCovered)
        XCTAssertTrue(scene.manager.isTerminalCovered())
        XCTAssertFalse(scene.window.firstResponder === terminalView)
        XCTAssertFalse(scene.controller.validateMenuItem(NSMenuItem(
            title: "", action: #selector(MainWindowController.newTab(_:)), keyEquivalent: "")))
        scene.controller.cancelOperation(nil)
        XCTAssertFalse(scene.content.isTerminalCovered)
        XCTAssertEqual(scene.manager.selectedWorkspace?.selectedTabID, selectedTab)
        XCTAssertTrue(scene.window.firstResponder === terminalView)
        XCTAssertEqual(terminalView.resizes, resizes)

        scene.perform(action)
        scene.content.setGitLabVisible(true)
        XCTAssertTrue(scene.content.isShowingGitLab)
        scene.perform(action)
        XCTAssertFalse(scene.content.isShowingGitLab)
        XCTAssertTrue(scene.content.isTerminalCovered)
        scene.controller.reveal(terminal)
        XCTAssertFalse(scene.content.isTerminalCovered)

        scene.perform(action)
        scene.manager.selectWorkspace(scene.departments[1].workspaceID)
        XCTAssertFalse(scene.content.isTerminalCovered)
    }

    func testResumeAllPreservesIndividuallyPausedConversation() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(isGitHubEnabled: true))
        defer { scene.close() }
        let toggle = try scene.menuItem("暫停對話")
        let all = try scene.menuItem("全部暫停")
        let history = try scene.openHistory()
        let first = try XCTUnwrap(scene.center.conversations.first?.id)
        let second = try XCTUnwrap(scene.center.conversations.last?.id)
        scene.perform(toggle)
        XCTAssertEqual(scene.center.conversations.first { $0.id == first }?.state, .paused(.user))
        XCTAssertEqual(scene.center.conversations.first { $0.id == second }?.state, .active)
        XCTAssertEqual(history.tabs.items.map { $0.indicator?.symbolName }, ["pause.fill", "circle"])
        XCTAssertTrue(scene.labels(in: history).contains { $0.contains("你暫停了這段對話") })
        XCTAssertTrue(scene.controller.validateMenuItem(all))
        XCTAssertEqual(all.title, "全部暫停")

        scene.perform(all)
        XCTAssertTrue(scene.center.isAllPaused)
        XCTAssertFalse(scene.controller.validateMenuItem(toggle))
        XCTAssertEqual(toggle.title, "繼續")
        XCTAssertNotNil(toggle.toolTip)
        XCTAssertFalse(history.pause.isEnabled)
        XCTAssertTrue(scene.views(DepartmentSidebarRow.self).allSatisfy { $0.badge.symbolName == "pause.fill" })
        XCTAssertEqual(history.tabs.items.map { $0.indicator?.symbolName }, ["pause.fill", "pause.fill"])
        scene.perform(all)
        XCTAssertFalse(scene.center.isAllPaused)
        XCTAssertEqual(scene.center.conversations.first { $0.id == first }?.state, .paused(.user))
        XCTAssertEqual(scene.center.conversations.first { $0.id == second }?.state, .active)
        scene.perform(toggle)
        XCTAssertEqual(scene.center.conversations.first { $0.id == first }?.state, .active)
    }

    func testHistoryShowsLiteralTextAndMaintainsReadingPosition() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let history = try scene.openHistory()
        let thread = try XCTUnwrap(scene.center.conversations.first)
        let source = "<b>原文</b> **粗體** https://example.invalid"
        _ = try scene.center.send(in: thread.id, from: .user, to: .department(scene.departments[0].id),
                                  kind: .assignment, body: source)
        try scene.center.recordStoppedWithoutMessage(scene.departments[0].id, in: thread.id)
        for index in 0..<26 {
            _ = try scene.center.send(in: thread.id, from: .user, to: .department(scene.departments[1].id),
                                      kind: .interjection, body: "訊息 \(index)")
        }
        let body = try XCTUnwrap(scene.views(NSTextField.self, in: history).first { $0.stringValue == source })
        XCTAssertTrue(body.isSelectable)
        XCTAssertNil(body.attributedStringValue.attribute(.link, at: 0, effectiveRange: nil))
        XCTAssertTrue(scene.labels(in: history).contains("你  →  EMS"))
        XCTAssertTrue(scene.labels(in: history).contains { $0.contains("EMS 停下來了，沒有傳訊息") })
        let scroll = history.scroll
        scene.window.layoutIfNeeded()
        history.revealNewest()
        let bottom = scroll.contentView.bounds.minY
        XCTAssertGreaterThan(bottom, 0)
        _ = try scene.center.send(in: thread.id, from: .user, to: .bothDepartments, kind: .interjection, body: "在底部")
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, bottom)
        XCTAssertFalse(history.hasNewMessages)

        scroll.contentView.scroll(to: NSPoint(x: 0, y: 35))
        scroll.reflectScrolledClipView(scroll.contentView)
        _ = try scene.center.send(in: thread.id, from: .user, to: .bothDepartments, kind: .interjection, body: "閱讀時收到")
        XCTAssertEqual(scroll.contentView.bounds.minY, 35, accuracy: 1)
        XCTAssertTrue(history.hasNewMessages)
        history.newMessages.performClick(nil)
        XCTAssertFalse(history.hasNewMessages)
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, bottom)

        let second = try XCTUnwrap(scene.center.conversations.last)
        let tab = try XCTUnwrap(scene.views(NSButton.self, in: history.tabs).first {
            $0.identifier?.rawValue == second.id.description && $0.accessibilityRole() == .radioButton
        })
        tab.performClick(nil)
        XCTAssertFalse(scene.labels(in: history).contains(source))
        XCTAssertTrue(scene.labels(in: history).contains("發版前檢查"))
    }

    func testInterjectionSendsMultilineTextAndKeepsPerThreadDraftAndTarget() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let history = try scene.openHistory()
        let thread = try XCTUnwrap(scene.center.conversations.first)
        let other = try XCTUnwrap(scene.center.conversations.last)
        scene.perform(try scene.menuItem("插話"))
        XCTAssertTrue(scene.window.firstResponder === history.composer)
        XCTAssertFalse(history.send.isEnabled)
        history.recipient.selectedSegment = 2
        history.recipient.sendAction(history.recipient.action, to: history.recipient.target)
        history.composer.insertText("第一行", replacementRange: NSRange(location: NSNotFound, length: 0))
        history.composer.insertNewline(nil)
        history.composer.insertText("第二行", replacementRange: NSRange(location: NSNotFound, length: 0))
        let commandReturn = try scene.returnEvent(command: true)
        XCTAssertTrue(history.composer.performKeyEquivalent(with: commandReturn))
        let sent = try XCTUnwrap(scene.center.conversations.first?.messages.last)
        XCTAssertEqual(sent.body, "第一行\n第二行")
        XCTAssertEqual(sent.destination, .departments([scene.departments[0].id: .waiting, scene.departments[1].id: .waiting]))
        XCTAssertEqual(history.composer.string, "")
        XCTAssertFalse(history.send.isEnabled)
        try scene.center.pauseConversation(thread.id)
        history.composer.insertText("暫停時交辦", replacementRange: NSRange(location: NSNotFound, length: 0))
        history.send.performClick(nil)
        XCTAssertTrue(scene.labels(in: history).contains("EMS · 繼續後送出"))

        history.composer.setMarkedText("ㄏㄠˇ", selectedRange: NSRange(location: 3, length: 0),
                                       replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(history.composer.hasMarkedText())
        XCTAssertTrue(history.composer.performKeyEquivalent(with: commandReturn))
        XCTAssertEqual(scene.center.conversations.first?.messages.count, 2)
        history.composer.keyDown(with: try scene.returnEvent(command: false))
        XCTAssertEqual(scene.center.conversations.first?.messages.count, 2)
        history.composer.unmarkText()
        history.composer.string = "這一段的草稿"
        history.textDidChange(Notification(name: NSText.didChangeNotification, object: history.composer))
        history.composer.cancelOperation(nil)
        XCTAssertTrue(scene.content.isTerminalCovered)
        XCTAssertFalse(scene.window.firstResponder === history.composer)
        history.tabs.onSelect?(TabID(other.id.rawValue))
        XCTAssertEqual(history.composer.string, "")
        history.tabs.onSelect?(TabID(thread.id.rawValue))
        XCTAssertEqual(history.composer.string, "這一段的草稿")
        XCTAssertEqual(history.recipient.selectedSegment, 2)
    }

    func testDecisionButtonsUseTheMessageSenderAndClearSidebarCount() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let thread = try XCTUnwrap(scene.center.conversations.first?.id)
        let site = scene.departments[1]
        let message = try scene.center.relayMessage(in: thread, from: site.id, to: .user, kind: .question, body: "可以合併嗎？")
        let history = try scene.openHistory()
        let reply = try scene.button("回覆", in: history)
        XCTAssertTrue(scene.labels(in: history).contains("合併和 push 只有你能核准"))
        reply.performClick(nil)
        XCTAssertTrue(scene.window.firstResponder === history.composer)
        XCTAssertEqual(history.recipient.selectedSegment, 1)
        XCTAssertEqual(scene.center.pendingDecisionCount(for: site.id), 1)
        try scene.button("已處理", in: history).performClick(nil)
        XCTAssertEqual(scene.center.pendingDecisionCount(for: site.id), 0)
        XCTAssertFalse(scene.center.conversations.first?.messages.first(where: { $0.id == message.id })?.needsUserDecision ?? true)
        XCTAssertFalse(scene.views(DepartmentSidebarRow.self).contains { $0.summary.stringValue == "1 件等你" })
    }

    func testUnconfirmedDeliveryButtonsAffectOnlyTheirRecipient() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let thread = try XCTUnwrap(scene.center.conversations.first?.id)
        let ems = scene.departments[0].id
        let site = scene.departments[1].id
        let message = try scene.center.send(in: thread, from: .user, to: .bothDepartments, kind: .assignment, body: "請確認")
        let emsAttempt = try XCTUnwrap(try scene.center.nextDelivery(for: ems))
        let siteAttempt = try XCTUnwrap(try scene.center.nextDelivery(for: site))
        try scene.center.reportDelivery(emsAttempt.address, outcome: .unconfirmed)
        try scene.center.reportDelivery(siteAttempt.address, outcome: .unconfirmed)
        let history = try scene.openHistory()
        XCTAssertTrue(scene.labels(in: history).contains("EMS · 沒有確認收到"))
        XCTAssertTrue(scene.labels(in: history).contains("SITE · 沒有確認收到"))
        XCTAssertTrue(scene.labels(in: history).contains { $0.contains("沒有確認收到，對話暫停") })
        let retry = scene.views(NSButton.self, in: history).filter { $0.title == "再送一次" }
        XCTAssertEqual(retry.count, 2)
        retry.first?.performClick(nil)
        let remaining = try scene.button("當作已送達", in: history)
        remaining.performClick(nil)
        let updated = try XCTUnwrap(scene.center.conversations.first?.messages.first(where: { $0.id == message.id }))
        XCTAssertEqual(updated.deliveryState(for: ems), .held)
        XCTAssertEqual(updated.deliveryState(for: site), .delivered)
    }

    func testEmptyDepartmentMenuDisablesUnavailableActions() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), populated: false)
        defer { scene.close() }
        for title in ["新增對話…", "暫停對話", "全部暫停", "插話", "前往終端機", "編輯部門…", "重新開啟分頁",
                      "結束對話…", "移除部門…"] {
            XCTAssertFalse(scene.controller.validateMenuItem(try scene.menuItem(title)), title)
        }
        XCTAssertTrue(scene.controller.validateMenuItem(try scene.menuItem("新增部門…")))
        let history = try scene.openHistory()
        XCTAssertTrue(try scene.button("新增部門…", in: history).isEnabled)
        XCTAssertTrue(scene.views(NSButton.self, in: history).filter { $0.title == "新增對話…" }.isEmpty)
        XCTAssertTrue(scene.labels(in: scene.window.contentView).contains("WORKSPACES"))
        XCTAssertTrue(scene.labels(in: scene.window.contentView).contains("DEPARTMENTS"))
        XCTAssertTrue(scene.views(DepartmentSidebarRow.self).isEmpty)
    }

    func testSidebarAtBothWidthsAndEightRowsHasASeparateScrollArea() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        for i in 4...8 {
            let workspace = try scene.manager.createWorkspace(name: "W\(i)", workingDirectory: "/work/w\(i)", linkToProject: false)
            _ = try scene.center.createDepartment(.init(name: "D\(i)", duty: String(repeating: "完整職責", count: 12),
                                                        workspaceID: workspace, agentType: .claude))
        }
        let split = try XCTUnwrap(scene.window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(scene.views(DepartmentSidebarView.self).first)
        let sidebarRoot = split.splitViewItems[0].viewController.view
        let terminalList = try XCTUnwrap(scene.views(NSTableView.self, in: sidebarRoot).first)
        let scroll = try XCTUnwrap(scene.views(NSScrollView.self, in: sidebar).first)
        scene.window.setContentSize(NSSize(width: 1360, height: 800))
        scene.window.alphaValue = 0
        scene.window.orderBack(nil)
        scene.window.layoutIfNeeded()
        for width: CGFloat in [240, 220] {
            split.splitView.setPosition(width, ofDividerAt: 0)
            scene.window.layoutIfNeeded()
            XCTAssertEqual(sidebar.bounds.width, width, accuracy: 1,
                           "Sidebar \(sidebar.frame), split \(split.splitView.frame)")
            let rows = scene.views(DepartmentSidebarRow.self, in: sidebar)
            XCTAssertEqual(rows.count, 8)
            XCTAssertEqual(rows[3].summary.stringValue, "沒有執行")
            XCTAssertTrue(rows[3].accessibilityLabel()?.contains("D4，已結束，沒有執行") == true)
            XCTAssertEqual(rows[3].duty.toolTip, String(repeating: "完整職責", count: 12))
            XCTAssertEqual(rows[3].duty.lineBreakMode, .byTruncatingTail)
            let heading = try XCTUnwrap(scene.views(NSTextField.self, in: sidebar).first { $0.stringValue == "DEPARTMENTS" })
            let pause = try XCTUnwrap(scene.views(NSButton.self, in: sidebar).first { $0.accessibilityLabel() == "全部暫停" })
            let add = try XCTUnwrap(scene.views(NSButton.self, in: sidebar).first { $0.accessibilityLabel() == "新增部門…" })
            let a = heading.convert(heading.bounds, to: sidebar)
            let b = pause.convert(pause.bounds, to: sidebar)
            let c = add.convert(add.bounds, to: sidebar)
            XCTAssertGreaterThanOrEqual(b.minX, a.maxX)
            XCTAssertGreaterThanOrEqual(c.minX, b.maxX)
            XCTAssertLessThanOrEqual(c.maxX, sidebar.bounds.maxX)
            XCTAssertEqual(pause.imagePosition == .imageOnly, width == 220)
            XCTAssertGreaterThan(scroll.documentView?.bounds.height ?? 0, scroll.contentView.bounds.height)
            let workspaceClip = try XCTUnwrap(terminalList.enclosingScrollView?.contentView)
            XCTAssertGreaterThanOrEqual(terminalList.rows(in: workspaceClip.documentVisibleRect).length, 3,
                                        "Workspace 版面 \(workspaceClip.bounds)")
        }
    }

    func testCreateValidatesEligibleWorkspacesAndReportsLaunchFailureThenConfirmsRemoval() throws {
        let scene = try DepartmentWindowFixture(
            issues: makeIssueListDoubles(), departmentSocketPath: "/tmp/splex-test-department-ui.sock",
            extras: ["Alpha", "Beta", "Task"], taskWorkspace: "Task")
        defer { scene.close() }
        scene.perform(try scene.menuItem("新增部門…"))
        let sheet = try XCTUnwrap(scene.window.attachedSheet)
        let form = try XCTUnwrap(sheet.contentView)
        let workspaces = try XCTUnwrap(scene.views(NSPopUpButton.self, in: form).first { $0.accessibilityLabel() == "Workspace" })
        XCTAssertEqual(workspaces.itemTitles, ["Alpha", "Beta"])
        let name = try XCTUnwrap(scene.views(NSTextField.self, in: form).first { $0.isEditable && $0.accessibilityLabel() == "名稱" })
        let duty = try XCTUnwrap(scene.views(NSTextField.self, in: form).first { $0.isEditable && $0.accessibilityLabel() == "職責" })
        XCTAssertEqual(name.stringValue, "Alpha")
        let create = try scene.button("建立", in: form)
        func enter(_ content: String, in field: NSTextField) {
            field.stringValue = content
            field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        enter("維護測試", in: duty)
        enter("ems", in: name)
        XCTAssertFalse(create.isEnabled)
        XCTAssertTrue(scene.labels(in: form).contains("已經有同名的部門。"))
        enter("QA", in: name)
        XCTAssertTrue(create.isEnabled)
        scene.engine.failNextSession = true
        create.performClick(nil)
        waitUntil("啟動錯誤寫在執行方式旁") { scene.labels(in: form).contains { $0.contains("無法開啟部門的分頁") } }
        XCTAssertTrue(scene.window.attachedSheet === sheet)
        XCTAssertEqual(scene.center.departments.count, 3)
        create.performClick(nil)
        waitUntil("建立後關閉 sheet") { scene.window.attachedSheet == nil }
        let department = try XCTUnwrap(scene.center.departments.first { $0.name == "QA" })
        XCTAssertNotNil(department.paneID)
        let session = try XCTUnwrap(scene.engine.createdSessions.last)
        let qaConversation = try scene.center.openConversation(
            topic: "測試交接", between: scene.departments[0].id, and: department.id)
        let remove = try scene.menuItem("移除部門…")
        scene.perform(remove)
        let confirmation = try XCTUnwrap(scene.window.attachedSheet?.contentView)
        let text = scene.labels(in: confirmation).joined(separator: " ")
        for requirement in ["對話會結束", "往來紀錄會保留", "終端機不會關閉"] { XCTAssertTrue(text.contains(requirement), text) }
        try scene.button("取消", in: confirmation).performClick(nil)
        waitUntil("取消移除") { scene.window.attachedSheet == nil }
        XCTAssertTrue(scene.center.departments.contains { $0.id == department.id })
        XCTAssertEqual(scene.center.conversations.first { $0.id == qaConversation }?.state, .active)
        scene.perform(remove)
        try scene.button("移除部門", in: try XCTUnwrap(scene.window.attachedSheet?.contentView)).performClick(nil)
        waitUntil("確認移除") { !scene.center.departments.contains { $0.id == department.id } }
        XCTAssertEqual(session.closeCount, 0)
        XCTAssertEqual(scene.center.conversations.first { $0.id == qaConversation }?.state, .ended)
    }

    func testImmediateSendAppearsOnOnlyTheFirstBlockedMessage() throws {
        let claude = try ClaudeHomeFixture()
        defer { claude.remove() }
        try claude.register(pid: 4242, sessionId: "ems", status: "idle")
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), agentSources: .init(
            usage: AgentUsageHomeFixture.empty,
            activity: AgentActivitySource(home: claude.home)))
        defer { scene.close() }
        let ems = scene.departments[0]
        let session = try scene.runAgent(ems, pid: 4242)
        session.simulateUserInput()
        let thread = try XCTUnwrap(scene.center.conversations.first?.id)
        let first = try scene.center.send(in: thread, from: .user, to: .department(ems.id), kind: .assignment, body: "最前面")
        let second = try scene.center.send(in: thread, from: .user, to: .department(ems.id), kind: .interjection, body: "後一則")
        let history = try scene.openHistory()
        let immediate = scene.views(NSButton.self, in: history).filter { $0.title == "立即送出" }
        XCTAssertEqual(immediate.count, 1)
        immediate.first?.performClick(nil)
        waitUntil("實際貼入假部門窗格並送出 Return") { session.sentReturnKeys == 1 }
        XCTAssertEqual(session.sentTexts.count, 1)
        XCTAssertTrue(session.sentTexts.first?.contains("最前面") == true)
        XCTAssertFalse(session.sentTexts.first?.contains("後一則") == true)
        let messages = try XCTUnwrap(scene.center.conversations.first?.messages)
        XCTAssertEqual(messages.first(where: { $0.id == first.id })?.deliveryState(for: ems.id), .sending)
        XCTAssertEqual(messages.first(where: { $0.id == second.id })?.deliveryState(for: ems.id), .waiting)
    }

    func testAutomaticPauseReasonsAreRenderedInHistory() throws {
        let high = DepartmentUsage(usedPercent: 80, resetsAt: Date().addingTimeInterval(3600))
        let usageScene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), usage: { _ in high })
        defer { usageScene.close() }
        let thread = try XCTUnwrap(usageScene.center.conversations.first)
        let receiver = usageScene.departments[0].id
        _ = try usageScene.center.send(in: thread.id, from: .user, to: .department(receiver), kind: .assignment, body: "開始")
        XCTAssertNil(try usageScene.center.nextDelivery(for: receiver))
        let usageView = try usageScene.openHistory()
        XCTAssertTrue(usageScene.labels(in: usageView).contains { $0.contains("5h 用量已達 80%，對話暫停") })

        let limitScene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { limitScene.close() }
        let limit = try XCTUnwrap(limitScene.center.conversations.first)
        for index in 1...10 {
            _ = try limitScene.center.relayMessage(in: limit.id, from: limitScene.departments[0].id,
                                                   to: .department(limitScene.departments[1].id),
                                                   kind: .reply, body: "回覆 \(index)")
        }
        let limitView = try limitScene.openHistory()
        XCTAssertTrue(limitScene.labels(in: limitView).contains { $0.contains("已達來回次數上限，對話暫停") })
    }

    func testRecoveredConversationKeepsTimestampedRestartPauseNotice() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DepartmentPause-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = DepartmentRepository(fileURL: folder.appendingPathComponent("departments.json"))
        let before = try DepartmentCenter(repository: repo)
        let a = try before.createDepartment(.init(name: "A", duty: "維護後端", workspaceID: WorkspaceID(), agentType: .claude))
        let b = try before.createDepartment(.init(name: "B", duty: "維護前端", workspaceID: WorkspaceID(), agentType: .codex))
        let thread = try before.startConversation(topic: "重新開啟", between: a.id, and: b.id, firstRecipient: a.id, body: "待送訊息")
        let restart = Date(timeIntervalSince1970: 1_800_000_001)
        let recovered = try DepartmentCenter(repository: repo, now: { restart })
        let conversation = try XCTUnwrap(recovered.conversations.first { $0.id == thread })
        guard case .system(let notice) = conversation.entries.last else { return XCTFail("需要重開後的暫停分隔行") }
        XCTAssertEqual(notice.createdAt, restart)
        XCTAssertEqual(notice.body, "Splex 重新開啟，對話暫停")
        XCTAssertEqual(conversation.state, .paused(.reopenedApp))
    }

    func testConversationControlsHaveVoiceLabelsAndKeyViewOrder() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let conversation = try XCTUnwrap(scene.center.conversations.first)
        _ = try scene.center.relayMessage(in: conversation.id, from: scene.departments[0].id, to: .user,
                                          kind: .question, body: "請核准")
        try scene.runAgent(scene.departments[0], pid: 4242)
        let history = try scene.openHistory()
        scene.window.recalculateKeyViewLoop()
        let controls: [NSView] = [
            history.pause, try scene.button("回覆", in: history), try scene.button("前往終端機", in: history),
            try scene.button("已處理", in: history), history.recipient, history.composer, history.send
        ]
        var visited = Set<ObjectIdentifier>()
        var next: NSView? = history.pause
        while let view = next, visited.insert(ObjectIdentifier(view)).inserted {
            next = view.nextKeyView
        }
        for control in controls {
            XCTAssertFalse(control.accessibilityLabel()?.isEmpty ?? true)
            XCTAssertTrue(visited.contains(ObjectIdentifier(control)), "\(control.accessibilityLabel() ?? "") 不在 Tab 順序")
        }
        try scene.button("前往終端機", in: history).performClick(nil)
        XCTAssertFalse(scene.content.isTerminalCovered)
    }

}

@MainActor
final class DepartmentWindowFixture {
    let center: DepartmentCenter
    let manager: WorkspaceManager
    let controller: MainWindowController
    let content: WorkspaceContentViewController
    let window: NSWindow
    let departments: [Department]
    let engine: FakeTerminalEngine
    let clock = Clock()
    private let zoomDefaults: ReadingZoomDefaults?

    @MainActor
    final class Clock {
        var instant = Date()
        func setTime(hour: Int, minute: Int) {
            instant = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: instant) ?? instant
        }
    }

    init(
        issues: IssueListTestDoubles, populated: Bool = true, departmentSocketPath: String? = nil,
        agentSources: AgentSources = AgentUsageHomeFixture.emptyAgentSources,
        usage: @escaping (TaskAgent) -> DepartmentUsage? = { _ in nil },
        inspectProcess: @escaping (Int32) -> AgentProcess? = { _ in nil },
        extras: [String] = [], taskWorkspace: String? = nil, departmentCount: Int? = nil,
        readingZoomDefaults: UserDefaults? = nil
    ) throws {
        let zoomDefaults = try readingZoomDefaults == nil ? ReadingZoomDefaults() : nil
        self.zoomDefaults = zoomDefaults
        let defaults = try XCTUnwrap(readingZoomDefaults ?? zoomDefaults?.defaults)
        let center = try DepartmentCenter(repository: DepartmentRepository(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            now: { [clock] in clock.instant }, usage: usage, writeInBackground: { _ in })
        self.center = center
        let engine = FakeTerminalEngine()
        engine.makeView = { DepartmentTestTerminalView() }
        self.engine = engine
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine),
            autosaver: nil, directoryExists: { _ in true }, locateConversation: { _ in nil }, departments: center,
            departmentSocketPath: departmentSocketPath)
        self.manager = manager
        let count = departmentCount ?? (populated ? 3 : 0)
        let names = ["EMS", "SITE", "SPLEX"] + (3..<max(3, count)).map { "W" + String($0) }
        let duties = ["能源管理後端與電表匯入", "場站網站前端", "終端機 App 本身"]
        var records: [Department] = []
        var workspaces: [WorkspaceID] = []
        for (index, name) in names.enumerated() {
            let id = try manager.createWorkspace(
                name: name.lowercased(), workingDirectory: "/work/\(name.lowercased())", linkToProject: false)
            workspaces.append(id)
            if index < count {
                records.append(try center.createDepartment(.init(
                    name: name, duty: duties.indices.contains(index) ? duties[index] : "維護專案",
                    workspaceID: id, agentType: index == 1 ? .codex : .claude)))
            }
        }
        var tasks: TaskManager?
        for name in extras {
            let directory = "/work/\(name.lowercased())"
            let id = try manager.createWorkspace(name: name, workingDirectory: directory, linkToProject: false)
            if name == taskWorkspace {
                let task = TaskModel(id: TaskID(), name: name, prompt: "測試", repositoryRoot: "/work/ems", baseBranch: "main",
                                     baseCommit: String(repeating: "a", count: 40), branch: "task/example",
                                     worktreePath: directory, workspaceID: id, state: .working, createdAt: Date())
                tasks = TaskManager(workspaces: manager, git: FakeTaskGit(), document: TaskDocument(tasks: [task]), save: { _ in })
            }
        }
        manager.selectWorkspace(workspaces[0])
        departments = records
        if records.count >= 3 {
            _ = try center.openConversation(topic: "場站代碼欄位", between: records[0].id, and: records[1].id)
            _ = try center.openConversation(topic: "發版前檢查", between: records[1].id, and: records[2].id)
        }
        let controller = MainWindowController(
            manager: manager, agentSources: agentSources, tasks: tasks, inspectProcess: inspectProcess, logRoot: TestCheckLogs.root,
            gitLab: issues.gitLab, gitHub: issues.gitHub, scopeResolver: issues.scopeResolver,
            issueListDefaults: defaults, readingZoom: ReadingZoom(defaults: defaults))
        self.controller = controller
        window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        content = try XCTUnwrap(split.splitViewItems[1].viewController as? WorkspaceContentViewController)
        controller.stopAgentMonitor()
        window.layoutIfNeeded()
    }

    func menuItem(_ title: String) throws -> NSMenuItem {
        let menu = try XCTUnwrap(MainMenu.make().items.first { $0.submenu?.title == "部門" }?.submenu)
        return try XCTUnwrap(menu.items.first { $0.title == title })
    }

    func perform(_ item: NSMenuItem) {
        guard let action = item.action else { return XCTFail("缺少選單動作") }
        XCTAssertTrue(controller.tryToPerform(action, with: item))
    }

    func openHistory() throws -> DepartmentHistoryView {
        perform(try menuItem("顯示往來紀錄"))
        window.layoutIfNeeded()
        return try XCTUnwrap(content.departmentHistory)
    }

    func views<View: NSView>(_ type: View.Type, in root: NSView? = nil) -> [View] {
        guard let root = root ?? window.contentView else { return [] }
        return ([root as? View].compactMap { $0 }) + root.subviews.flatMap { views(type, in: $0) }
    }

    func labels(in root: NSView?) -> [String] {
        views(NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    func button(_ title: String, in root: NSView) throws -> NSButton {
        try XCTUnwrap(views(NSButton.self, in: root).first { $0.title == title })
    }

    func returnEvent(command: Bool) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: command ? .command : [],
                                     timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                     characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    }

    @discardableResult
    func runAgent(_ department: Department, pid: Int32) throws -> FakeTerminalSession {
        let workspace = try XCTUnwrap(manager.workspace(department.workspaceID))
        let tab = try XCTUnwrap(workspace.selectedTab)
        let id = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        let session = try XCTUnwrap(manager.liveSession(id) as? FakeTerminalSession)
        session.codingAgent = department.agentType.codingAgent
        session.foregroundProcessID = pid
        session.workingDirectory = workspace.workingDirectory
        try center.setPane(tab.activePaneID, for: department.id)
        return session
    }

    func renameDepartmentTab(_ department: Department, title: String) throws {
        let tab = try XCTUnwrap(manager.workspace(department.workspaceID)?.selectedTab)
        manager.renameTab(tab.id, in: department.workspaceID, to: title)
    }

    func close() {
        controller.stopAgentMonitor()
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        window.orderOut(nil)
        zoomDefaults?.remove()
    }
}

@MainActor
private final class DepartmentTestTerminalView: NSView {
    private(set) var resizes = 0
    override var acceptsFirstResponder: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { resizes += 1 }
        super.setFrameSize(newSize)
    }
}
