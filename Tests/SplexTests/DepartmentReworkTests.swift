import AppKit
import ObjectiveC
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

    func testOpenHistorySelectsFirstIncomingConversationWithoutStealingSelection() throws {
        for hasSelectedDepartment in [false, true] {
            let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
            defer { scene.close() }
            show(scene)
            for conversation in scene.center.conversations { try scene.center.endConversation(conversation.id) }
            let ems = scene.departments[0]
            let site = scene.departments[1]
            let docs = try scene.center.createDepartment(
                .init(name: "DOCS", duty: "維護文件", workspaceID: try scene.manager.createWorkspace(
                    name: "docs", workingDirectory: "/work/docs", linkToProject: false), agentType: .claude))
            let history: DepartmentHistoryView
            if hasSelectedDepartment {
                let row = try XCTUnwrap(scene.views(DepartmentSidebarRow.self).last)
                row.onPress?()
                history = try XCTUnwrap(scene.content.departmentHistory)
                _ = try scene.center.startWithMessage(
                    topic: "其他部門", from: ems.id, to: site.id, kind: .question, body: "與文件部門無關")
                XCTAssertFalse(scene.labels(in: history.history).contains("與文件部門無關"))
                XCTAssertTrue(history.history.arrangedSubviews.isEmpty)
            } else {
                history = try scene.openHistory()
            }
            XCTAssertTrue(scene.content.isShowingDepartments)
            _ = try scene.center.startWithMessage(
                topic: "第一段符合的對話", from: docs.id, to: ems.id, kind: .question, body: "首次來訊")
            XCTAssertTrue(scene.labels(in: history.history).contains("首次來訊"))
            _ = try scene.center.startWithMessage(
                topic: "第二段符合的對話", from: docs.id, to: site.id, kind: .question, body: "稍後來訊")
            XCTAssertTrue(scene.labels(in: history.history).contains("首次來訊"))
            XCTAssertFalse(scene.labels(in: history.history).contains("稍後來訊"))
        }
    }

    func testArchivedConversationMenuUsesOnlySurvivingParticipantsWhileCovered() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        show(scene)
        let site = scene.departments[1]
        let splex = scene.departments[2]
        scene.manager.selectWorkspace(splex.workspaceID)
        _ = try scene.runAgent(site, pid: 431)
        _ = try scene.runAgent(splex, pid: 432)
        try scene.center.removeDepartment(scene.departments[0].id)
        let menu = scene.controller.departmentConversationMenu(includeNew: false)
        scene.perform(try XCTUnwrap(menu.items.first { $0.title == "場站代碼欄位" }))
        let edit = try scene.menuItem("編輯部門…")
        XCTAssertTrue(scene.controller.validateMenuItem(edit))
        scene.perform(edit)
        let sheet = try XCTUnwrap(scene.window.attachedSheet)
        let form = try XCTUnwrap(sheet.contentView)
        XCTAssertEqual(try field("名稱", scene, form).stringValue, site.name)
        try scene.button("取消", in: form).performClick(nil)
        try scene.center.removeDepartment(site.id)
        XCTAssertTrue(scene.content.isShowingDepartments)
        for title in ["編輯部門…", "移除部門…", "重新開啟分頁", "前往終端機"] {
            XCTAssertFalse(scene.controller.validateMenuItem(try scene.menuItem(title)), title)
        }
        scene.perform(try scene.menuItem("顯示往來紀錄"))
        XCTAssertTrue(scene.controller.validateMenuItem(edit))
        XCTAssertTrue(scene.controller.validateMenuItem(try scene.menuItem("前往終端機")))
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
        let conversation = try XCTUnwrap(scene.center.conversations.first)
        let message = try XCTUnwrap(conversation.messages.last)
        history.showFeedback(for: .init(conversationID: conversation.id, messageID: message.id,
                                        recipientID: scene.departments[0].id), in: conversation)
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
        XCTAssertTrue(send.toolTip?.contains("一起送") == true)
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

    private func clickWorkspaceRow(
        _ index: Int, in scene: DepartmentWindowFixture, clickCount: Int = 1, drag: Bool = false
    ) throws {
        let table = try sidebarTable(scene)
        let row = table.rect(ofRow: index)
        let point = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
        func event(_ type: NSEvent.EventType, displacement: CGFloat = 0) throws -> NSEvent {
            let location = NSPoint(x: point.x + displacement, y: point.y + displacement)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: scene.window.windowNumber, context: nil,
                                             eventNumber: 1, clickCount: clickCount, pressure: 1))
        }

        // 測試視窗離屏。暫時讓 AppKit 以一般按鍵視窗的規則處理真正的滑鼠事件。
        let method = try XCTUnwrap(class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.isKeyWindow)))
        let keyWindow: @convention(block) (NSWindow) -> Bool = { window in window === scene.window }
        let implementation = imp_implementationWithBlock(keyWindow)
        let original = method_setImplementation(method, implementation)
        defer {
            method_setImplementation(method, original)
            imp_removeBlock(implementation)
            NSApp.discardEvents(matching: [.leftMouseDragged, .leftMouseUp], before: nil)
        }
        XCTAssertTrue(scene.window.makeFirstResponder(table))
        if drag {
            for displacement in stride(from: CGFloat(6), through: 36, by: 6) {
                scene.window.postEvent(try event(.leftMouseDragged, displacement: displacement), atStart: false)
            }
        }
        scene.window.postEvent(try event(.leftMouseUp, displacement: drag ? 36 : 0), atStart: false)
        table.mouseDown(with: try event(.leftMouseDown))
    }

    private func selectedTerminal(in scene: DepartmentWindowFixture) throws -> NSView {
        let tab = try XCTUnwrap(scene.manager.selectedWorkspace?.selectedTab)
        let id = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        return try XCTUnwrap(scene.manager.liveSession(id)?.focusView)
    }

    func testDraggingWorkspaceRowsKeepsHistoryAndSidebarFocus() throws {
        let method = try XCTUnwrap(class_getInstanceMethod(
            NSView.self, #selector(NSView.beginDraggingSession(with:event:source:))))
        var sessions = 0
        // 讓 AppKit 實際判斷是否開始拖曳，將系統拖曳工作階段留在測試視窗內。
        let begin: @convention(block) (NSView, NSArray, NSEvent, AnyObject) -> NSDraggingSession = { _, _, _, _ in
            sessions += 1
            return NSDraggingSession()
        }
        let implementation = imp_implementationWithBlock(begin)
        let original = method_setImplementation(method, implementation)
        defer {
            method_setImplementation(method, original)
            imp_removeBlock(implementation)
        }
        for index in 0...1 {
            let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
            defer { scene.close() }
            show(scene)
            _ = try scene.openHistory()
            sessions = 0
            try clickWorkspaceRow(index, in: scene, drag: true)
            XCTAssertEqual(sessions, 1)
            XCTAssertTrue(scene.content.isShowingDepartments)
            XCTAssertTrue(scene.window.firstResponder === (try sidebarTable(scene)))
            scene.manager.selectWorkspace(scene.departments[2].workspaceID)
            XCTAssertFalse(scene.content.isShowingDepartments, "拖曳結束後的鍵盤或程式選取仍可關閉畫面")
        }
    }

    func testDoubleClickingWorkspaceRestoresRevealedFocus() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        show(scene)
        _ = try scene.openHistory()
        try clickWorkspaceRow(1, in: scene)
        try clickWorkspaceRow(1, in: scene, clickCount: 2)
        XCTAssertFalse(scene.content.isShowingDepartments)
        XCTAssertTrue(scene.window.firstResponder === (try selectedTerminal(in: scene)))
    }

    func testMouseSelectingCurrentOrAnotherWorkspaceRestoresContentFocusOnlyFromCover() throws {
        for covered in [true, false] {
            for index in 0...1 {
                let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
                defer { scene.close() }
                show(scene)
                if covered { _ = try scene.openHistory() }
                try clickWorkspaceRow(index, in: scene)
                XCTAssertEqual(scene.manager.selectedWorkspace?.id, scene.departments[index].workspaceID)
                XCTAssertFalse(scene.content.isShowingDepartments)
                if covered {
                    XCTAssertTrue(scene.window.firstResponder === (try selectedTerminal(in: scene)), "列 " + String(index))
                } else {
                    XCTAssertTrue(scene.window.firstResponder === (try sidebarTable(scene)))
                }
            }
        }
    }

    func testMouseWorkspaceSelectionRestoresRevealedReviewFocus() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), extras: ["Task"], taskWorkspace: "Task")
        defer { scene.close() }
        show(scene)
        let task = try XCTUnwrap(scene.controller.tasks.tasks.first)
        scene.manager.selectWorkspace(task.workspaceID)
        scene.controller.tasks.startReview(task.id)
        _ = try scene.openHistory()
        try clickWorkspaceRow(try sidebarTable(scene).selectedRow, in: scene)
        XCTAssertFalse(scene.content.isShowingDepartments)
        XCTAssertTrue((scene.window.firstResponder as? NSView)?.isDescendant(of: scene.content.review.view) == true)
    }

    func testMouseSelectingWorkspaceWithGitHistoryFocusesItsCommitList() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        show(scene)
        scene.manager.selectWorkspace(scene.departments[1].workspaceID)
        scene.controller.toggleGitHistory(nil)
        let commitList = try XCTUnwrap(scene.window.firstResponder as? NSTableView)
        scene.manager.selectWorkspace(scene.departments[0].workspaceID)
        _ = try scene.openHistory()
        try clickWorkspaceRow(1, in: scene)
        XCTAssertFalse(scene.content.isShowingDepartments)
        XCTAssertTrue(scene.content.isShowingGitHistory)
        XCTAssertTrue(scene.window.firstResponder === commitList)
    }

    func testReturnOnWorkspaceListClosesCoverAndFocusesTerminal() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        show(scene)
        _ = try scene.openHistory()
        XCTAssertTrue(scene.window.makeFirstResponder(try sidebarTable(scene)))
        scene.window.sendEvent(try scene.returnEvent(command: false))
        XCTAssertFalse(scene.content.isShowingDepartments)
        XCTAssertTrue(scene.window.firstResponder === (try selectedTerminal(in: scene)))
    }

    private func withFailedImmediateSend(
        _ check: (DepartmentWindowFixture, DepartmentHistoryView, DepartmentDeliveryAddress) throws -> Void
    ) throws {
        let claude = try ClaudeHomeFixture()
        defer { claude.remove() }
        try claude.register(pid: 4242, sessionId: "ems", status: "busy")
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), agentSources: .init(
            usage: AgentUsageHomeFixture.empty, activity: AgentActivitySource(home: claude.home)))
        defer { scene.close() }
        let ems = scene.departments[0]
        try scene.runAgent(ems, pid: 4242).simulateUserInput()
        let id = try XCTUnwrap(scene.center.conversations.first?.id)
        let message = try scene.center.send(in: id, from: .user, to: .department(ems.id), kind: .assignment, body: "待送")
        let history = try scene.openHistory()
        try scene.button("立即送出", in: history).performClick(nil)
        waitUntil("立即送出失敗提示") { self.hasDeliveryFeedback(scene, history) }
        try check(scene, history, .init(conversationID: id, messageID: message.id, recipientID: ems.id))
    }

    private func hasDeliveryFeedback(_ scene: DepartmentWindowFixture, _ history: DepartmentHistoryView) -> Bool {
        scene.labels(in: history).contains { $0.contains("目前仍未送出") }
    }

    func testFailedImmediateSendFeedbackClearsWhenItsDeliveryFinishes() throws {
        for outcome in [DepartmentDeliveryOutcome.delivered, .unconfirmed] {
            try withFailedImmediateSend { scene, history, address in
                let delivery = try XCTUnwrap(try scene.center.nextDelivery(for: address.recipientID))
                XCTAssertEqual(delivery.address.messageID, address.messageID)
                try scene.center.reportDelivery(delivery.address, outcome: outcome)
                XCTAssertFalse(hasDeliveryFeedback(scene, history))
                if outcome == .unconfirmed {
                    try scene.center.resolveUnconfirmedDelivery(address, resolution: .assumeDelivered)
                    XCTAssertFalse(hasDeliveryFeedback(scene, history))
                }
            }
        }
    }

    func testFailedImmediateSendFeedbackClearsOnTypingSendingAndEnding() throws {
        for action in ["typing", "send", "end"] {
            try withFailedImmediateSend { scene, history, address in
                switch action {
                case "typing":
                    history.focusComposer()
                    history.composer.insertText("新的字", replacementRange: NSRange(location: NSNotFound, length: 0))
                case "send":
                    history.composer.string = "新的字"
                    history.send.isEnabled = true
                    history.send.performClick(nil)
                    XCTAssertEqual(scene.center.conversations.first?.messages.last?.body, "新的字")
                default:
                    try scene.center.endConversation(address.conversationID)
                    // 檢查同一段對話重新開放後也不會看到先前的回饋。
                    try scene.center.reopenConversation(address.conversationID)
                }
                XCTAssertFalse(hasDeliveryFeedback(scene, history), action)
            }
        }
    }

    func testDepartmentSidebarStartsAtFirstRowAndKeepsUserScrollOnUpdate() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), departmentCount: 8)
        defer { scene.close() }
        show(scene)
        let sidebar = try XCTUnwrap(scene.views(DepartmentSidebarView.self).first)
        let scroll = try XCTUnwrap(scene.views(NSScrollView.self, in: sidebar).first)
        let rows = scene.views(DepartmentSidebarRow.self, in: sidebar)
        func visible() -> [NSUserInterfaceItemIdentifier?] {
            scene.views(DepartmentSidebarRow.self, in: sidebar).filter {
                let rect = $0.convert($0.bounds, to: scroll.contentView)
                return scroll.contentView.bounds.contains(NSPoint(x: rect.midX, y: rect.midY))
            }.map { $0.identifier }
        }
        XCTAssertEqual(visible(), Array(rows.prefix(4)).map { $0.identifier })
        XCTAssertEqual(scroll.contentView.documentVisibleRect.minY, 0, accuracy: 0.5,
                       "開啟時從第一列的文件起點開始")
        let last = try XCTUnwrap(rows.last)
        last.scrollToVisible(last.bounds)
        let origin = scroll.contentView.bounds.origin
        let lastVisible = visible()
        XCTAssertEqual(lastVisible.last, last.identifier)
        _ = try scene.center.relayMessage(in: try XCTUnwrap(scene.center.conversations.first?.id),
                                          from: scene.departments[0].id, to: .user, kind: .question, body: "請確認")
        scene.window.layoutIfNeeded()
        XCTAssertEqual(scroll.contentView.bounds.origin.y, origin.y, accuracy: 0.5)
        XCTAssertEqual(visible(), lastVisible)
    }

    func testSidebarSectionFramesMatchSpacingDesignAtBothWidths() throws {
        for count in [0, 3, 8] {
            let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), departmentCount: count)
            defer { scene.close() }
            show(scene)
            let split = try XCTUnwrap(scene.window.contentViewController as? NSSplitViewController)
            let root = split.splitViewItems[0].viewController.view
            let departments = try XCTUnwrap(scene.views(DepartmentSidebarView.self, in: root).first)
            let divider = try XCTUnwrap(departments.arrangedSubviews.last)
            let table = try sidebarTable(scene)

            for width: CGFloat in [240, 220] {
                split.splitView.setPosition(width, ofDividerAt: 0)
                scene.window.layoutIfNeeded()
                root.layoutSubtreeIfNeeded()
                XCTAssertEqual(root.bounds.width, width, accuracy: 0.5)
                func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: root) }
                let deptHeading = try XCTUnwrap(scene.views(NSTextField.self, in: departments).first { $0.stringValue == "DEPARTMENTS" })
                let workspaceHeading = try XCTUnwrap(scene.views(NSTextField.self, in: root).first { $0.stringValue == "WORKSPACES" })
                let deptHeader = try XCTUnwrap(departments.arrangedSubviews.first)
                let workspaceHeader = try XCTUnwrap(scene.views(NSStackView.self, in: root).first {
                    $0.arrangedSubviews.contains { $0 === workspaceHeading }
                })
                let firstWorkspace = try XCTUnwrap(table.rowView(atRow: 0, makeIfNecessary: true) as? SidebarTableRowView)
                firstWorkspace.layoutSubtreeIfNeeded()
                let card = try XCTUnwrap(firstWorkspace.visibleCardFrame)
                let workspaceCard = firstWorkspace.convert(card, to: root)
                XCTAssertEqual(frame(deptHeader).height, 24, accuracy: 0.5)
                XCTAssertEqual(frame(workspaceHeader).height, 24, accuracy: 0.5)
                XCTAssertEqual(frame(deptHeader).maxY - frame(deptHeading).midY, 12, accuracy: 0.5)
                XCTAssertEqual(frame(divider).minY - frame(workspaceHeading).midY, 12, accuracy: 0.5)
                XCTAssertEqual(frame(divider).minY - workspaceCard.maxY, 28, accuracy: 0.5)
                XCTAssertEqual(workspaceCard.height, 52, accuracy: 0.5)
                XCTAssertEqual(table.rect(ofRow: 1).minY - table.rect(ofRow: 0).minY, 60, accuracy: 0.5)

                let rows = scene.views(DepartmentSidebarRow.self, in: departments)
                if count == 0 {
                    XCTAssertEqual(frame(deptHeader).minY, frame(divider).maxY, accuracy: 0.5)
                    XCTAssertTrue(rows.isEmpty)
                    continue
                }
                let first = try XCTUnwrap(rows.first)
                let lastVisible = rows[min(4, count) - 1]
                XCTAssertEqual(frame(deptHeader).maxY - frame(first).maxY, 28, accuracy: 0.5)
                XCTAssertEqual(frame(first).height, 52, accuracy: 0.5)
                XCTAssertEqual(frame(first).minY - frame(rows[1]).maxY, 8, accuracy: 0.5)
                XCTAssertEqual(frame(lastVisible).minY - frame(divider).maxY, 12, accuracy: 0.5)
                let scroll = try XCTUnwrap(scene.views(NSScrollView.self, in: departments).first)
                XCTAssertEqual(scroll.contentView.bounds.height, CGFloat(min(4, count)) * 60, accuracy: 0.5)
            }
        }
    }

    func testRemovingDepartmentsWhileScrolledToBottomRevealsAllRemainingRows() throws {
        for (before, after) in [(8, 3), (5, 4)] {
            let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), departmentCount: before)
            defer { scene.close() }
            show(scene)
            let sidebar = try XCTUnwrap(scene.views(DepartmentSidebarView.self).first)
            let scroll = try XCTUnwrap(scene.views(NSScrollView.self, in: sidebar).first)
            let last = try XCTUnwrap(scene.views(DepartmentSidebarRow.self, in: sidebar).last)
            XCTAssertTrue(last.scrollToVisible(last.bounds))
            XCTAssertGreaterThan(scroll.contentView.documentVisibleRect.minY, 0)
            for department in scene.departments.dropFirst(after) { try scene.center.removeDepartment(department.id) }
            scene.window.layoutIfNeeded()
            XCTAssertEqual(scroll.contentView.documentVisibleRect.minY, 0, accuracy: 0.5)
            let remaining = scene.views(DepartmentSidebarRow.self, in: sidebar)
            XCTAssertEqual(remaining.count, after)
            for row in remaining {
                XCTAssertTrue(scroll.contentView.bounds.contains(row.convert(row.bounds, to: scroll.contentView)))
            }
        }
    }

    func testDepartmentSidebarSharesMinimumWindowHeightAndYieldsSpaceFirst() throws {
        for count in [0, 3, 8] {
            let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), departmentCount: count)
            defer { scene.close() }
            show(scene)
            let table = try sidebarTable(scene)
            let workspaceScroll = try XCTUnwrap(table.enclosingScrollView)
            let sidebar = try XCTUnwrap(scene.views(DepartmentSidebarView.self).first)
            let departmentScroll = try XCTUnwrap(scene.views(NSScrollView.self, in: sidebar).first)
            XCTAssertGreaterThanOrEqual(workspaceScroll.contentView.bounds.height, 3 * table.rowHeight)
            func resize(to height: CGFloat) {
                var frame = scene.window.frame
                frame.size.height = height
                scene.window.setFrame(frame, display: true)
                scene.window.layoutIfNeeded()
                scene.window.displayIfNeeded()
            }
            if count == 8 {
                resize(to: 470)
                XCTAssertGreaterThanOrEqual(workspaceScroll.contentView.bounds.height, 3 * table.rowHeight)
                XCTAssertLessThan(departmentScroll.contentView.bounds.height, 240)
            }
            resize(to: 368)
            XCTAssertEqual(scene.window.frame.height, 368, accuracy: 0.5, "部門數 " + String(count))
            if count > 0 {
                XCTAssertGreaterThanOrEqual(departmentScroll.contentView.bounds.height, 60)
                XCTAssertLessThan(departmentScroll.contentView.bounds.height, 120)
                if departmentScroll.contentView.bounds.height > 60.5 {
                    XCTAssertGreaterThanOrEqual(workspaceScroll.contentView.bounds.height, 3 * table.rowHeight)
                }
                let last = try XCTUnwrap(scene.views(DepartmentSidebarRow.self, in: sidebar).last)
                XCTAssertTrue(last.scrollToVisible(last.bounds))
            }
        }
    }

    func testResizingHistoryKeepsTopVisibleMessageAndEndFollowsNewMessages() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        show(scene)
        let id = try XCTUnwrap(scene.center.conversations.first?.id)
        let request = try scene.center.relayMessage(
            in: id, from: scene.departments[0].id, to: .user, kind: .question, body: "請確認")
        let history = try fillHistory(scene)
        let document = try XCTUnwrap(history.scroll.documentView)
        let row = history.history.arrangedSubviews[13]
        func topRow() -> NSView? {
            history.history.arrangedSubviews.first {
                $0.convert($0.bounds, to: document).maxY > history.scroll.contentView.bounds.minY
            }
        }
        let origin = row.convert(row.bounds, to: document).minY + 10
        history.scroll.contentView.scroll(to: NSPoint(x: 0, y: origin))
        history.scroll.reflectScrolledClipView(history.scroll.contentView)
        XCTAssertTrue(topRow() === row)
        scene.window.setContentSize(NSSize(width: 960, height: 660))
        scene.window.layoutIfNeeded()
        XCTAssertTrue(topRow() === row)
        XCTAssertEqual(history.scroll.contentView.bounds.minY - row.convert(row.bounds, to: document).minY, 10, accuracy: 1)
        try scene.center.markHandled(request.id, in: id)
        XCTAssertTrue(topRow() === row)
        XCTAssertEqual(history.scroll.contentView.bounds.minY - row.convert(row.bounds, to: document).minY, 10, accuracy: 1)
        history.focusHistory()
        scene.window.sendEvent(try key(NSEndFunctionKey, 119, scene))
        _ = try scene.center.send(in: id, from: .user, to: .bothDepartments, kind: .assignment, body: "到底後送達")
        scene.window.layoutIfNeeded()
        XCTAssertFalse(history.hasNewMessages)
        XCTAssertLessThanOrEqual(gap(history), 3)

        history.scroll.contentView.scroll(to: NSPoint(x: 0, y: 250))
        scene.window.setContentSize(NSSize(width: 1020, height: 690))
        scene.window.layoutIfNeeded()
        let bottom = document.bounds.height - history.scroll.contentView.bounds.height
        history.scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom))
        _ = try scene.center.send(in: id, from: .user, to: .bothDepartments, kind: .assignment, body: "捲到底後送達")
        XCTAssertFalse(history.hasNewMessages)
        XCTAssertLessThanOrEqual(gap(history), 3)
    }

    func testEnlargingHistoryClampsNearBottomAndKeepsReadingAnchorUntilNewMessage() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        show(scene)
        func resize(_ width: CGFloat, _ height: CGFloat) {
            scene.window.setContentSize(NSSize(width: width, height: height))
            scene.window.layoutIfNeeded()
        }
        resize(900, 600)
        let history = try fillHistory(scene)
        let clip = history.scroll.contentView
        let document = try XCTUnwrap(history.scroll.documentView)
        func scrollAboveBottom() -> CGFloat {
            history.revealNewest()
            clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY - 60))
            history.scroll.reflectScrolledClipView(clip)
            XCTAssertEqual(gap(history), 60, accuracy: 1)
            return clip.bounds.minY
        }
        let original = scrollAboveBottom()
        let row = try XCTUnwrap(history.history.arrangedSubviews.first {
            $0.convert($0.bounds, to: document).maxY > original
        })
        let offset = original - row.convert(row.bounds, to: document).minY
        resize(900, 1000)
        XCTAssertEqual(gap(history), 0, accuracy: 1)
        resize(900, 600)
        XCTAssertEqual(clip.bounds.minY - row.convert(row.bounds, to: document).minY, offset, accuracy: 1)
        resize(1700, 600)
        XCTAssertGreaterThanOrEqual(gap(history), -1)
        if !scene.controller.isInspectorVisible { scene.controller.toggleInspectorPanel(nil) }
        scene.window.layoutIfNeeded()
        _ = scrollAboveBottom()
        scene.controller.toggleInspectorPanel(nil)
        scene.window.layoutIfNeeded()
        XCTAssertGreaterThanOrEqual(gap(history), -1)

        _ = scrollAboveBottom()
        resize(1700, 1000)
        XCTAssertEqual(gap(history), 0, accuracy: 1)
        let id = try XCTUnwrap(scene.center.conversations.first?.id)
        _ = try scene.center.send(in: id, from: .user, to: .bothDepartments, kind: .assignment, body: "放大後的新訊息")
        scene.window.layoutIfNeeded()
        XCTAssertEqual(gap(history), 0, accuracy: 1)
        XCTAssertFalse(history.hasNewMessages)
    }

    func testAttentionOnAlreadyReviewingTaskDismissesTheDepartmentCover() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), extras: ["Task"], taskWorkspace: "Task")
        defer { scene.close() }
        show(scene)
        let task = try XCTUnwrap(scene.controller.tasks.tasks.first)
        scene.manager.selectWorkspace(task.workspaceID)
        scene.controller.tasks.startReview(task.id)
        scene.controller.checkStatusProvider = { _ in
            TaskCheckStatus(phase: .couldNotStart("找不到 make"), isStale: false, modifiedPaths: [], steps: [],
                            startedAt: nil, finishedAt: nil)
        }
        _ = try scene.openHistory()
        let menu = scene.controller.attentionMenu
        menu.menuNeedsUpdate(menu.menu)
        let item = try XCTUnwrap(menu.menu.items.first {
            $0.isEnabled && $0.action != nil && ($0.attributedTitle?.string ?? $0.title).contains("Task")
        })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        XCTAssertFalse(scene.content.isShowingDepartments)
        XCTAssertFalse(scene.content.review.view.isHiddenOrHasHiddenAncestor)
    }

    func testMarkingDecisionHandledRedrawsTheSameMessage() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let id = try XCTUnwrap(scene.center.conversations.first?.id)
        let request = try scene.center.relayMessage(in: id, from: scene.departments[0].id, to: .user,
                                                    kind: .question, body: "請你核准")
        let history = try scene.openHistory()
        XCTAssertTrue(scene.labels(in: history).contains("等你決定"))
        try scene.center.markHandled(request.id, in: id)
        let labels = scene.labels(in: history)
        XCTAssertTrue(labels.contains(request.body))
        XCTAssertTrue(labels.contains("提問"))
        XCTAssertFalse(labels.contains("等你決定"))
        XCTAssertFalse(labels.contains("合併和 push 只有你能核准"))
    }

}
