import AppKit
import XCTest
@testable import Splex

@MainActor
final class DepartmentReworkTests: XCTestCase {
    private func show(_ scene: DepartmentWindowFixture) {
        scene.window.setContentSize(NSSize(width: 1360, height: 800))
        scene.window.alphaValue = 0
        scene.window.orderBack(nil)
        scene.window.layoutIfNeeded()
    }

    private func sidebarTable(_ scene: DepartmentWindowFixture) throws -> NSTableView {
        let split = try XCTUnwrap(scene.window.contentViewController as? NSSplitViewController)
        return try XCTUnwrap(scene.views(NSTableView.self, in: split.splitViewItems[0].viewController.view).first)
    }

    private func key(_ value: Int, _ code: UInt16, _ scene: DepartmentWindowFixture) throws -> NSEvent {
        let character = String(try XCTUnwrap(UnicodeScalar(value)))
        return try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: scene.window.windowNumber, context: nil, characters: character,
                                             charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
    }

    private func field(_ label: String, _ scene: DepartmentWindowFixture, _ form: NSView) throws -> NSTextField {
        try XCTUnwrap(scene.views(NSTextField.self, in: form).first { $0.isEditable && $0.accessibilityLabel() == label })
    }

    private func popup(_ label: String, _ scene: DepartmentWindowFixture, _ form: NSView) throws -> NSPopUpButton {
        try XCTUnwrap(scene.views(NSPopUpButton.self, in: form).first { $0.accessibilityLabel() == label })
    }

    private func set(_ text: String, _ field: NSTextField) {
        field.stringValue = text
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    private func fillHistory(_ scene: DepartmentWindowFixture) throws -> DepartmentHistoryView {
        let id = try XCTUnwrap(scene.center.conversations.first?.id)
        for i in 0..<30 {
            _ = try scene.center.send(in: id, from: .user, to: .bothDepartments, kind: .assignment,
                                      body: "第 \(i) 則 " + String(repeating: "很長的內容會換行 long words here ", count: i % 7 * 4))
        }
        return try scene.openHistory()
    }

    private func gap(_ history: DepartmentHistoryView) -> CGFloat {
        (history.scroll.documentView?.bounds.height ?? 0) - history.scroll.contentView.bounds.maxY
    }

    func testDuplicateWorkspaceNamesCreateInChosenWorkspace() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), departmentSocketPath: "/tmp/splex-review.sock",
                                                extras: ["Alpha"])
        defer { scene.close() }
        _ = try scene.manager.createWorkspace(name: "api", workingDirectory: "/work/one/api", linkToProject: false)
        _ = try scene.manager.createWorkspace(name: "api", workingDirectory: "/work/two/api", linkToProject: false)
        let w3 = try scene.manager.createWorkspace(name: "web", workingDirectory: "/work/web", linkToProject: false)
        scene.perform(try scene.menuItem("新增部門…"))
        let form = try XCTUnwrap(scene.window.attachedSheet?.contentView)
        let workspaces = try popup("Workspace", scene, form)
        XCTAssertEqual(workspaces.itemTitles, ["Alpha", "api · /work/one/api", "api · /work/two/api", "web"])
        workspaces.selectItem(withTitle: "web")
        workspaces.sendAction(workspaces.action, to: workspaces.target)
        set("網站", try field("職責", scene, form))
        set("WEB", try field("名稱", scene, form))
        try scene.button("建立", in: form).performClick(nil)
        waitUntil("建立") { scene.window.attachedSheet == nil }
        let made = try XCTUnwrap(scene.center.departments.last)
        XCTAssertEqual(made.workspaceID, w3)
    }

    func testDuplicatePaneTitlesAllowAdoptingTheSecondTab() throws {
        let claude = try ClaudeHomeFixture()
        defer { claude.remove() }
        for (pid, id) in [(1, "p1"), (2, "p2"), (3, "p3")] { try claude.register(pid: Int32(pid), sessionId: id, status: "idle") }
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), departmentSocketPath: "/tmp/splex-review.sock",
            agentSources: .init(usage: AgentUsageHomeFixture.empty, activity: AgentActivitySource(home: claude.home)), extras: ["Alpha"])
        defer { scene.close() }
        let ws = try XCTUnwrap(scene.manager.workspaces.first { $0.name == "Alpha" })
        scene.manager.newTab(in: ws.id); scene.manager.newTab(in: ws.id)
        let tabs = try XCTUnwrap(scene.manager.workspace(ws.id)?.tabs)
        var sessions: [FakeTerminalSession] = []
        for (index, tab) in tabs.enumerated() {
            let s = try XCTUnwrap(tab.paneSessions[tab.activePaneID].flatMap { scene.manager.liveSession($0) } as? FakeTerminalSession)
            s.codingAgent = .claude; s.foregroundProcessID = Int32(index + 1)
            s.simulateTitleChange(index < 2 ? "claude" : "other")
            sessions.append(s)
        }
        let refreshed = expectation(description: "refresh")
        scene.controller.refreshAgents { refreshed.fulfill() }
        wait(for: [refreshed], timeout: 5)
        scene.perform(try scene.menuItem("新增部門…"))
        let form = try XCTUnwrap(scene.window.attachedSheet?.contentView)
        let launch = try popup("執行方式", scene, form)
        XCTAssertEqual(launch.numberOfItems, 5)
        launch.selectItem(withTitle: "沿用 · 2 claude")
        launch.sendAction(launch.action, to: launch.target)
        set("測試", try field("職責", scene, form))
        let create = try scene.button("建立", in: form)
        create.performClick(nil)
        waitUntil("沿用") { sessions.contains { $0.sentReturnKeys > 0 } }
        XCTAssertEqual(sessions.map(\.sentReturnKeys), [0, 1, 0])
    }

    func testAttentionTaskWithFailedCheckRevealsReview() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), extras: ["Task"], taskWorkspace: "Task")
        defer { scene.close() }
        show(scene)
        let ws = try XCTUnwrap(scene.manager.workspaces.first { $0.name == "Task" })
        scene.manager.selectWorkspace(ws.id)
        scene.controller.checkStatusProvider = { _ in
            TaskCheckStatus(phase: .couldNotStart("找不到 make"), isStale: false, modifiedPaths: [], steps: [], startedAt: nil, finishedAt: nil)
        }
        _ = try scene.openHistory()
        let menu = scene.controller.attentionMenu
        menu.menuNeedsUpdate(menu.menu)
        let item = try XCTUnwrap(menu.menu.items.first { $0.isEnabled && $0.action != nil && ($0.attributedTitle?.string ?? $0.title).contains("Task") })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        scene.window.layoutIfNeeded()
        XCTAssertEqual(scene.controller.tasks.tasks.first?.state, .reviewing)
        XCTAssertFalse(scene.content.review.view.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(scene.content.isShowingDepartments)
    }

    func testGitHistoryToggleRevealsInsteadOfClosing() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        show(scene)
        scene.controller.toggleGitHistory(nil)
        XCTAssertTrue(scene.content.isShowingGitHistory)
        _ = try scene.openHistory()
        let item = NSMenuItem(title: "", action: #selector(MainWindowController.toggleGitHistory(_:)), keyEquivalent: "")
        XCTAssertTrue(scene.controller.validateMenuItem(item))
        XCTAssertEqual(item.state, .off)
        scene.controller.toggleGitHistory(nil)
        XCTAssertTrue(scene.content.isShowingGitHistory)
        XCTAssertFalse(scene.content.isShowingDepartments)
    }

    func testOpeningGitHistoryFromCoverKeepsUnreadTerminalNotice() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let workspace = try XCTUnwrap(scene.manager.selectedWorkspace)
        let session = try XCTUnwrap(workspace.selectedTab?.paneSessions.values.first.flatMap {
            scene.manager.liveSession($0) as? FakeTerminalSession
        })
        _ = try scene.openHistory()
        XCTAssertTrue(session.simulateAttention(.bell))
        scene.controller.toggleGitHistory(nil)
        XCTAssertTrue(scene.content.isShowingGitHistory)
        XCTAssertFalse(scene.content.isShowingDepartments)
        XCTAssertNotNil(scene.manager.latestAttention(in: workspace.id))
    }

    func testRecentConversationMenuOffersOpenThreadsAndTenArchives() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let recent = try scene.menuItem("最近的對話")
        XCTAssertTrue(scene.controller.validateMenuItem(recent))
        for index in 0...10 {
            let conversation = try scene.center.openConversation(
                topic: "已結束 \(index)", between: scene.departments[0].id, and: scene.departments[1].id)
            try scene.center.endConversation(conversation)
        }
        let menu = scene.controller.departmentConversationMenu(includeNew: false)
        let choices = menu.items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(Array(choices.map(\.title).prefix(2)), ["發版前檢查", "場站代碼欄位"])
        XCTAssertEqual(choices.dropFirst(2).map(\.title), (1...10).reversed().map { "已結束 \($0)" })
        scene.perform(try XCTUnwrap(choices.first))
        XCTAssertTrue(scene.content.isShowingDepartments)
        XCTAssertTrue(scene.labels(in: scene.content.departmentHistory).contains("發版前檢查"))
    }

    func testImmediateSendFeedbackStaysOnItsConversation() throws {
        let claude = try ClaudeHomeFixture()
        defer { claude.remove() }
        try claude.register(pid: 4242, sessionId: "site", status: "busy")
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), agentSources: .init(
            usage: AgentUsageHomeFixture.empty, activity: AgentActivitySource(home: claude.home)))
        defer { scene.close() }
        let ems = scene.departments[0]
        let s = try scene.runAgent(ems, pid: 4242)
        s.simulateUserInput()
        let first = scene.center.conversations[0].id, second = scene.center.conversations[1].id
        _ = try scene.center.send(in: first, from: .user, to: .department(ems.id), kind: .assignment, body: "x")
        let h = try scene.openHistory()
        try scene.button("立即送出", in: h).performClick(nil)
        h.tabs.onSelect?(TabID(second.rawValue))
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(s.sentReturnKeys, 0)
        XCTAssertFalse(scene.labels(in: h).contains { $0.contains("目前仍未送出") })
        h.tabs.onSelect?(TabID(first.rawValue))
        XCTAssertTrue(scene.labels(in: h).contains { $0.contains("目前仍未送出") })
    }

    func testSwitchingFromCoverByArrowPreservesSidebarFocus() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        show(scene)
        _ = try scene.openHistory()
        let table = try sidebarTable(scene)
        XCTAssertTrue(scene.window.makeFirstResponder(table))
        scene.window.sendEvent(try key(NSDownArrowFunctionKey, 125, scene))
        XCTAssertTrue(scene.window.firstResponder === table)
        XCTAssertEqual(scene.manager.selectedWorkspace?.id, scene.departments[1].workspaceID)
        XCTAssertFalse(scene.content.isShowingDepartments)
        scene.window.sendEvent(try key(NSDownArrowFunctionKey, 125, scene))
        XCTAssertEqual(scene.manager.selectedWorkspace?.id, scene.departments[2].workspaceID)
    }

    func testClickingSelectedWorkspaceClosesHistory() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        show(scene)
        _ = try scene.openHistory()
        let table = try sidebarTable(scene)
        let selected = try XCTUnwrap(scene.manager.selectedWorkspace?.id)
        XCTAssertGreaterThanOrEqual(table.selectedRow, 0)
        let row = table.rect(ofRow: table.selectedRow)
        let point = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 1,
                                               windowNumber: scene.window.windowNumber, context: nil,
                                               eventNumber: 1, clickCount: 1, pressure: 0))
        }
        scene.window.postEvent(try event(.leftMouseUp), atStart: false)
        table.mouseDown(with: try event(.leftMouseDown))
        XCTAssertEqual(scene.manager.selectedWorkspace?.id, selected)
        XCTAssertFalse(scene.content.isShowingDepartments)
    }

    func testSelectionByNumberAndCreationCloseHistory() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        _ = try scene.openHistory()
        let same = NSMenuItem()
        same.tag = try XCTUnwrap(WorkspaceOrdering.shortcutOrder(workspaces: scene.manager.workspaces, projects: scene.manager.projects)
            .firstIndex(of: scene.departments[0].workspaceID)) + 1
        scene.controller.selectWorkspaceByNumber(same)
        XCTAssertFalse(scene.content.isShowingDepartments)
        for create in [scene.controller.newWorkspace, scene.controller.newTask] {
            if !scene.content.isShowingDepartments { _ = try scene.openHistory() }
            create(nil)
            XCTAssertFalse(scene.content.isShowingDepartments)
            if let sheet = scene.window.attachedSheet { scene.window.endSheet(sheet) }
        }
    }

    func testEnteringReviewClosesHistoryAndFocusesReview() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), extras: ["Task"], taskWorkspace: "Task")
        defer { scene.close() }
        let task = try XCTUnwrap(scene.controller.tasks.tasks.first)
        scene.manager.selectWorkspace(task.workspaceID)
        _ = try scene.openHistory()
        scene.controller.tasks.startReview(task.id)
        XCTAssertFalse(scene.content.isShowingDepartments)
        XCTAssertTrue((scene.window.firstResponder as? NSView)?.isDescendant(of: scene.content.review.view) == true)
    }

    func testHistoryStaysAtBottomThroughLayoutChanges() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        show(scene)
        let history = try fillHistory(scene)
        history.revealNewest()
        scene.window.setContentSize(NSSize(width: 1200, height: 700))
        scene.window.layoutIfNeeded()
        XCTAssertLessThanOrEqual(gap(history), 3)
        scene.controller.toggleInspectorPanel(nil)
        scene.window.layoutIfNeeded()
        XCTAssertLessThanOrEqual(gap(history), 3)
        history.showFeedback("目前仍未送出。", in: try XCTUnwrap(scene.center.conversations.first?.id))
        scene.window.layoutIfNeeded()
        XCTAssertLessThanOrEqual(gap(history), 3)
    }

    func testHistoryCanScrollByKeyboardAndEscapeFromEmptyComposer() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        show(scene)
        let history = try fillHistory(scene)
        history.focusComposer()
        history.composer.cancelOperation(nil)
        XCTAssertTrue(scene.content.isShowingDepartments)
        XCTAssertFalse(scene.window.firstResponder === history.composer)
        if !scene.content.isShowingDepartments { _ = try scene.openHistory() }
        let bottom = history.scroll.contentView.bounds.minY
        scene.window.sendEvent(try key(NSPageUpFunctionKey, 116, scene))
        let pageUp = history.scroll.contentView.bounds.minY
        XCTAssertLessThan(pageUp, bottom)
        scene.window.sendEvent(try key(NSUpArrowFunctionKey, 126, scene))
        XCTAssertLessThan(history.scroll.contentView.bounds.minY, pageUp)
        scene.window.sendEvent(try key(NSHomeFunctionKey, 115, scene))
        XCTAssertEqual(history.scroll.contentView.bounds.minY, 0, accuracy: 1)
        scene.window.sendEvent(try key(NSEndFunctionKey, 119, scene))
        XCTAssertLessThanOrEqual(gap(history), 3)
    }

    func testVisibleMessageKeepsFieldAndSelectionAsDeliveryChanges() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let first = try XCTUnwrap(scene.center.conversations.first?.id)
        let ems = scene.departments[0].id
        let text = "可以選取的內容"
        _ = try scene.center.send(in: first, from: .user, to: .department(ems), kind: .assignment, body: text)
        let history = try scene.openHistory()
        let body = try XCTUnwrap(scene.views(NSTextField.self, in: history).first { $0.stringValue == text })
        body.selectText(nil)
        let editor = scene.window.firstResponder
        let sending = try XCTUnwrap(try scene.center.nextDelivery(for: ems))
        XCTAssertTrue(scene.window.firstResponder === editor)
        XCTAssertTrue(body.window === scene.window)
        try scene.center.reportDelivery(sending.address, outcome: .delivered)
        try scene.center.pauseConversation(first)
        XCTAssertTrue(body.window === scene.window)
        XCTAssertTrue(scene.window.firstResponder === editor)
    }

    func testSidebarFocusedDepartmentSurvivesRowUpdates() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        show(scene)
        let row = try XCTUnwrap(scene.views(DepartmentSidebarRow.self).last)
        let id = row.identifier
        XCTAssertTrue(scene.window.makeFirstResponder(row))
        _ = try scene.center.relayMessage(in: try XCTUnwrap(scene.center.conversations.first?.id),
                                          from: scene.departments[0].id, to: .user, kind: .question, body: "請確認")
        let focused = scene.window.firstResponder as? DepartmentSidebarRow
        XCTAssertEqual(focused?.identifier, id)
        XCTAssertTrue(focused?.window === scene.window)
    }

    func testManualPausePersistedTextIsNeutralAndUIUsesSecondPerson() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let conversation = try XCTUnwrap(scene.center.conversations.first?.id)
        try scene.center.pauseConversation(conversation)
        guard case .system(let notice) = scene.center.conversations.first?.entries.last else {
            return XCTFail("缺少暫停分隔行")
        }
        XCTAssertEqual(notice.body, "使用者暫停了這段對話")
        let history = try scene.openHistory()
        XCTAssertTrue(scene.labels(in: history).contains { $0.contains("你暫停了這段對話") })
    }

    func testLegacyPauseNoticeWithoutKindStillDecodes() throws {
        let data = Data(#"{"body":"你暫停了這段對話","createdAt":0}"#.utf8)
        let notice = try JSONDecoder().decode(DepartmentSystemNotice.self, from: data)
        XCTAssertEqual(notice.body, "你暫停了這段對話")
        XCTAssertEqual(notice.createdAt, Date(timeIntervalSinceReferenceDate: 0))
        XCTAssertNil(notice.kind)
    }

    func testDeliveryMenuUsesTheRecipientShownInItsTitle() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let first = try XCTUnwrap(scene.center.conversations.first?.id)
        let site = scene.departments[1].id
        let message = try scene.center.send(in: first, from: .user, to: .bothDepartments, kind: .assignment, body: "開始")
        let sending = try XCTUnwrap(try scene.center.nextDelivery(for: site))
        try scene.center.reportDelivery(sending.address, outcome: .unconfirmed)
        _ = try scene.openHistory()
        let retry = try scene.menuItem("再送一次")
        let assume = try scene.menuItem("當作已送達")
        XCTAssertTrue(scene.controller.validateMenuItem(retry))
        XCTAssertEqual(retry.title, "再送一次給 SITE")
        XCTAssertTrue(scene.controller.validateMenuItem(assume))
        XCTAssertEqual(assume.title, "當作已送達給 SITE")
        scene.perform(assume)
        let updated = scene.center.conversations.first?.messages.first(where: { $0.id == message.id })
        XCTAssertEqual(updated?.deliveryState(for: site), .delivered)
        XCTAssertEqual(updated?.deliveryState(for: scene.departments[0].id), .waiting)
    }

    func testImmediateSendWarnsThatTheTerminalDraftWillAlsoBeSubmitted() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let ems = scene.departments[0]
        try scene.runAgent(ems, pid: 4242).simulateUserInput()
        let first = try XCTUnwrap(scene.center.conversations.first?.id)
        _ = try scene.center.send(in: first, from: .user, to: .department(ems.id), kind: .assignment, body: "開始")
        let history = try scene.openHistory()
        XCTAssertTrue(scene.labels(in: history).contains { $0.contains("會連那些字一起送") })
        XCTAssertTrue(try scene.button("立即送出", in: history).toolTip?.contains("一起送") == true)
        let send = try scene.menuItem("立即送出")
        XCTAssertTrue(scene.controller.validateMenuItem(send))
        XCTAssertEqual(send.title, "立即送出給 EMS")
    }

    func testCommittedTextIsNotSentDuringComposition() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let history = try scene.openHistory()
        history.focusComposer()
        history.composer.insertText("已確定的字", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(history.send.isEnabled)
        history.composer.setMarkedText("ㄏㄠˇ", selectedRange: NSRange(location: 3, length: 0),
                                       replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(history.composer.hasMarkedText())
        XCTAssertTrue(history.composer.performKeyEquivalent(with: try scene.returnEvent(command: true)))
        XCTAssertTrue(scene.center.conversations.first?.messages.isEmpty == true)
        XCTAssertTrue(history.composer.hasMarkedText())
    }


    func testChannelRejectsAnAddressThatIsNotFirst() async throws {
        let claude = try ClaudeHomeFixture()
        defer { claude.remove() }
        try claude.register(pid: 4242, sessionId: "ems", status: "idle")
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), agentSources: .init(
            usage: AgentUsageHomeFixture.empty, activity: AgentActivitySource(home: claude.home)))
        defer { scene.close() }
        let ems = scene.departments[0]
        let session = try scene.runAgent(ems, pid: 4242)
        session.simulateUserInput()
        let thread = scene.center.conversations[0].id
        _ = try scene.center.send(in: thread, from: .user, to: .department(ems.id), kind: .assignment, body: "最前面")
        let second = try scene.center.send(in: thread, from: .user, to: .department(ems.id), kind: .interjection, body: "後一則")
        let channel = try XCTUnwrap(scene.controller.departmentChannel)
        let sent = await channel.sendImmediately(.init(conversationID: thread, messageID: second.id, recipientID: ems.id))
        XCTAssertFalse(sent)
        XCTAssertEqual(session.sentReturnKeys, 0)
    }

    func testStaleImmediateSendButtonCannotSendTheNewFirstMessage() throws {
        let claude = try ClaudeHomeFixture()
        defer { claude.remove() }
        try claude.register(pid: 4242, sessionId: "ems", status: "idle")
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), agentSources: .init(
            usage: AgentUsageHomeFixture.empty, activity: AgentActivitySource(home: claude.home)))
        defer { scene.close() }
        let ems = scene.departments[0]
        let session = try scene.runAgent(ems, pid: 4242)
        session.simulateUserInput()
        let first = try XCTUnwrap(scene.center.conversations.first?.id)
        _ = try scene.center.relayMessage(in: first, from: scene.departments[1].id, to: .department(ems.id),
                                          kind: .question, body: "原本排第一")
        let history = try scene.openHistory()
        let stale = try XCTUnwrap(try scene.button("立即送出", in: history) as? DepartmentButton)
        _ = try scene.center.send(in: first, from: .user, to: .department(ems.id), kind: .assignment, body: "新排第一")
        XCTAssertNil(stale.window)
        stale.onPress?()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(session.sentReturnKeys, 0)
    }
}
