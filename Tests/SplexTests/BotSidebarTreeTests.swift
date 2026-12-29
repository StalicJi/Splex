import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotSidebarTreeTests: XCTestCase {
    func testDisclosureAndMenuUseCurrentWindowAndPreserveConversation() async throws {
        let f = try await BotWorkFixture()
        let solo = try f.makeBot("文件助理")
        let host = try groupWindow(f)
        let sidebar = try sidebar(in: host)
        let group = try row("測試小組", in: sidebar)
        let lead = try row("總監", in: sidebar)
        XCTAssertEqual(names(in: sidebar), ["測試小組", "總監", "主程", "文件助理"])
        XCTAssertTrue(labels(in: lead).contains("負責人"))
        XCTAssertTrue(labels(in: try row("主程", in: sidebar)).contains("開發者"))
        XCTAssertEqual(lead.menu?.items.map(\.title), ["編輯 Bot…", "刪除 Bot…"])

        let soloRow = try row(solo.name, in: sidebar)
        soloRow.performClick(nil)
        let toggle = try disclosure(in: sidebar)
        sidebar.window?.contentView?.layoutSubtreeIfNeeded()
        let container = try XCTUnwrap(toggle.superview)
        let midpoint = CGPoint(x: toggle.bounds.midX, y: toggle.bounds.midY)
        XCTAssertTrue(container.hitTest(toggle.convert(midpoint, to: container.superview)) === toggle)
        XCTAssertGreaterThanOrEqual(toggle.bounds.width, 20)
        XCTAssertGreaterThanOrEqual(toggle.bounds.height, 20)
        let action = try toggleAction()
        XCTAssertFalse(host.validateMenuItem(action))
        toggle.performClick(nil)
        XCTAssertEqual(names(in: sidebar), ["測試小組", "文件助理"])
        XCTAssertEqual(host.botChat?.selection, .bot(solo.id))
        XCTAssertTrue(try row(solo.name, in: sidebar) === soloRow)

        toggle.performClick(nil)
        XCTAssertEqual(names(in: sidebar), ["測試小組", "總監", "主程", "文件助理"])
        group.performClick(nil)
        XCTAssertEqual(host.botChat?.selection, .group(f.group.id))
        XCTAssertTrue(host.validateMenuItem(action))
        try row("總監", in: sidebar).performClick(nil)
        XCTAssertTrue(host.validateMenuItem(action))
        host.groupBotAction(action)
        XCTAssertEqual(host.botChat?.selection, .bot(f.group.leadID))
        XCTAssertEqual(selected(in: sidebar), [group])
        XCTAssertTrue(group.accessibilityLabel()?.contains("含目前的對話：總監") == true)

        let anotherLead = try f.makeBot("另一位負責人")
        let anotherDeveloper = try f.makeBot("另一位開發者")
        let another = try await XCTUnwrap(host.botWork).createGroup(
            name: "另一個小組", leadID: anotherLead.id, developerID: anotherDeveloper.id)
        f.reload()
        let reopened = try self.sidebar(in: groupWindow(f))
        XCTAssertEqual(names(in: reopened), ["測試小組", another.name, anotherLead.name, anotherDeveloper.name, solo.name])
        let delete = try XCTUnwrap(group.menu?.items.first)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(delete.action), to: delete.target, from: delete))
        try await f.wait { host.window?.attachedSheet != nil }
        try botButton("刪除", in: host.window?.attachedSheet?.contentView).performClick(nil)
        try await f.wait { self.names(in: sidebar).contains("總監") }
        XCTAssertEqual(names(in: sidebar), [another.name, anotherLead.name, anotherDeveloper.name, "總監", "主程", solo.name])
        XCTAssertNil(try json(f.botStore)["collapsedGroupIDs"])
    }

    func testSidebarKeepsRowIdentityAndScrollDuringBackgroundUpdates() async throws {
        let f = try await BotWorkFixture()
        for index in 1...8 { _ = try f.makeBot("助理 \(index)") }
        let host = try groupWindow(f)
        let sidebar = try sidebar(in: host)
        let scroll = try XCTUnwrap(botViews(NSScrollView.self, in: sidebar).first)
        let group = try row("測試小組", in: sidebar)
        let lead = try row("總監", in: sidebar)
        let solo = try row("助理 8", in: sidebar)
        f.center.updateWorks({ _ in }, notice: (f.group, BotWorkID(), .init(kind: .dispatch, text: "背景更新")))
        XCTAssertTrue(try row("測試小組", in: sidebar) === group)
        XCTAssertTrue(try row("總監", in: sidebar) === lead)
        XCTAssertTrue(try row("助理 8", in: sidebar) === solo)
        XCTAssertTrue(labels(in: group).contains("背景更新"))

        let window = try XCTUnwrap(host.window)
        let toggle = try disclosure(in: sidebar)
        XCTAssertTrue(window.makeFirstResponder(toggle))
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 80))
        scroll.reflectScrolledClipView(scroll.contentView)
        f.center.updateWorks({ _ in }, notice: (f.group, BotWorkID(), .init(kind: .dispatch, text: "再次更新")))
        XCTAssertTrue(window.firstResponder === toggle)
        XCTAssertEqual(scroll.contentView.bounds.minY, 80, accuracy: 1)
        try pressSpace(in: window)
        XCTAssertTrue(window.firstResponder === toggle)
        XCTAssertEqual(scroll.contentView.bounds.minY, 80, accuracy: 1)
        XCTAssertEqual(toggle.accessibilityValue() as? String, "已收合")
        toggle.performClick(nil)
        host.showBotGroup(f.group.id)
        XCTAssertTrue(window.makeFirstResponder(toggle))
        let action = try toggleAction()
        let maxY = scroll.contentView.documentRect.maxY - scroll.contentView.bounds.height
        scroll.contentView.scroll(to: CGPoint(x: 0, y: maxY))
        host.groupBotAction(action)
        XCTAssertTrue(window.firstResponder === toggle)
        XCTAssertEqual(scroll.contentView.bounds.minY, scroll.contentView.documentRect.maxY - scroll.contentView.bounds.height,
                       accuracy: 1)
        let spoken = botViews(NSButton.self, in: sidebar).compactMap { $0.accessibilityLabel() }
        XCTAssertEqual(Set(spoken).count, spoken.count)
        XCTAssertLessThanOrEqual(scroll.bounds.height, 236)
    }

    func testReloadShowsSharedMemberOnlyUnderFirstGroup() async throws {
        let f = try await BotWorkFixture()
        let developer = try f.makeBot("另一位開發者")
        let solo = try f.makeBot("文件助理")
        var saved = try BotRepository.decode(Data(contentsOf: f.botStore.fileURL))
        let second = BotGroup(id: .init(), name: "另一個小組", leadID: f.group.leadID,
                              developerID: developer.id, projectID: f.group.projectID)
        saved.groups.append(second)
        try f.botStore.save(saved)
        let before = try Data(contentsOf: f.botStore.fileURL)
        f.reload()

        let sidebar = try sidebar(in: groupWindow(f))
        XCTAssertEqual(names(in: sidebar), ["測試小組", "總監", "主程", second.name, developer.name, solo.name])
        XCTAssertEqual(try Data(contentsOf: f.botStore.fileURL), before)
        let firstToggle = try disclosure(in: sidebar)
        let secondToggle = try disclosure(in: sidebar, groupName: second.name)
        firstToggle.performClick(nil)
        XCTAssertEqual(names(in: sidebar), ["測試小組", second.name, developer.name, solo.name])
        secondToggle.performClick(nil)
        XCTAssertEqual(names(in: sidebar), ["測試小組", second.name, solo.name])
        firstToggle.performClick(nil)
        secondToggle.performClick(nil)
        XCTAssertEqual(names(in: sidebar), ["測試小組", "總監", "主程", second.name, developer.name, solo.name])
        let after = try BotRepository.decode(Data(contentsOf: f.botStore.fileURL))
        XCTAssertEqual(after.groups, saved.groups)
        XCTAssertEqual(after.bots, saved.bots)
    }

    func testReloadKeepsFirstGroupAndBotRowsWhenDocumentHasDuplicateIDs() async throws {
        let f = try await BotWorkFixture()
        let ignoredMember = try f.makeBot("留在單獨清單")
        let secondDeveloper = try f.makeBot("另一位開發者")
        let solo = try f.makeBot("文件助理")
        var duplicateSolo = solo
        duplicateSolo.configuration.name = "重複的文件助理"
        var saved = try BotRepository.decode(Data(contentsOf: f.botStore.fileURL))
        saved.bots.append(duplicateSolo)
        saved.groups += [
            BotGroup(id: f.group.id, name: "重複的小組", leadID: f.group.leadID,
                     developerID: ignoredMember.id, projectID: f.group.projectID),
            BotGroup(id: .init(), name: "另一個小組", leadID: f.group.leadID,
                     developerID: secondDeveloper.id, projectID: f.group.projectID),
        ]
        try f.botStore.save(saved)
        let before = try Data(contentsOf: f.botStore.fileURL)
        f.reload()

        let host = try groupWindow(f)
        let sidebar = try sidebar(in: host)
        let expected = ["測試小組", "總監", "主程", "另一個小組", secondDeveloper.name, ignoredMember.name, solo.name]
        XCTAssertEqual(names(in: sidebar), expected)
        host.showBotGroup(f.group.id)
        XCTAssertEqual(names(in: sidebar), expected)
        XCTAssertEqual(try Data(contentsOf: f.botStore.fileURL), before)
    }

    func testMenuCollapseRevealsGroupTakingFocusWithoutScrollingOnBackgroundUpdate() async throws {
        let f = try await BotWorkFixture()
        for index in 1...8 { _ = try f.makeBot("助理 \(index)") }
        let host = try groupWindow(f)
        let sidebar = try sidebar(in: host)
        let scroll = try XCTUnwrap(botViews(NSScrollView.self, in: sidebar).first)
        let document = try XCTUnwrap(scroll.documentView)
        let window = try XCTUnwrap(host.window)
        host.showBotGroup(f.group.id)
        let group = try row("測試小組", in: sidebar)
        let member = try row("總監", in: sidebar)
        let groupFrame = group.convert(group.bounds, to: document)
        let memberFrame = member.convert(member.bounds, to: document)
        XCTAssertTrue(window.makeFirstResponder(member))
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: groupFrame.maxY + 1))
        scroll.reflectScrolledClipView(clip)
        let before = document.visibleRect
        XCTAssertLessThan(groupFrame.maxY, before.minY)
        XCTAssertTrue(before.contains(memberFrame))

        f.center.updateWorks({ _ in }, notice: (f.group, .init(), .init(kind: .dispatch, text: "背景更新")))
        XCTAssertEqual(document.visibleRect.minY, before.minY, accuracy: 0.5)
        XCTAssertTrue(window.firstResponder === member)

        host.groupBotAction(try toggleAction())
        XCTAssertTrue(window.firstResponder === group)
        XCTAssertGreaterThan(clip.documentRect.height, clip.bounds.height + before.minY)
        XCTAssertTrue(document.visibleRect.contains(group.convert(group.bounds, to: document)))
        XCTAssertEqual(document.visibleRect.minY, groupFrame.minY, accuracy: 0.5)
    }

    func testNarrowCollapsedGroupKeepsWorkingSuffixVisibleForLongName() async throws {
        let name = String(repeating: "長", count: 20)
        let f = try await BotWorkFixture(developerName: name)
        let host = try groupWindow(f)
        let window = try XCTUnwrap(host.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        split.splitView.setPosition(220, ofDividerAt: 0)
        let sidebar = try sidebar(in: host)
        let toggle = try disclosure(in: sidebar)
        toggle.performClick(nil)
        try f.center.send("單獨工作", to: f.group.developerID)
        let runner = try await f.runner(0)
        defer { runner.finish(.stopped) }
        let group = try row("測試小組", in: sidebar)
        XCTAssertEqual(split.splitViewItems[0].viewController.view.bounds.width, 220, accuracy: 0.5)
        XCTAssertTrue(group.toolTip?.contains("\(name) · 工作中") == true)
        XCTAssertTrue(group.accessibilityLabel()?.contains("\(name) · 工作中") == true)
        let fields = botViews(NSTextField.self, in: group)
        if let combined = fields.first(where: { $0.stringValue == "\(name) · 工作中" }) {
            XCTAssertGreaterThanOrEqual(combined.frame.width + 0.5, combined.intrinsicContentSize.width,
                                        "同一欄尾端省略時會截掉工作中")
        }
        let suffix = try XCTUnwrap(fields.first { $0.stringValue == " · 工作中" })
        let member = try XCTUnwrap(fields.first { $0.stringValue == name })
        XCTAssertEqual(member.lineBreakMode, .byTruncatingTail)
        XCTAssertGreaterThan(member.frame.width, 0)
        XCTAssertLessThan(member.frame.width, member.intrinsicContentSize.width)
        XCTAssertGreaterThanOrEqual(suffix.frame.width + 0.5, suffix.intrinsicContentSize.width)
        let suffixFrame = suffix.convert(suffix.bounds, to: group)
        XCTAssertTrue(group.bounds.contains(suffixFrame))
        let suffixParent = try XCTUnwrap(suffix.superview)
        let textFrame = suffixParent.convert(suffix.alignmentRect(forFrame: suffix.frame), to: group)
        XCTAssertLessThanOrEqual(textFrame.maxX, toggle.convert(toggle.bounds, to: group).minX + 0.5)
    }

    func testNarrowGroupKeepsDevelopmentAndReviewSuffixesVisibleForLongNames() async throws {
        let leadName = String(repeating: "審", count: 20)
        let developerName = String(repeating: "開", count: 20)
        let f = try await BotWorkFixture(leadName: leadName, developerName: developerName)
        let host = try groupWindow(f)
        let split = try XCTUnwrap(host.window?.contentViewController as? NSSplitViewController)
        split.splitView.setPosition(220, ofDividerAt: 0)
        let sidebar = try sidebar(in: host)
        let toggle = try disclosure(in: sidebar)
        let id = try f.plan(start: false)
        try XCTUnwrap(host.botWork).start(id)
        let developer = try await f.runner(0)
        defer { developer.finish(.stopped) }
        let group = try row("測試小組", in: sidebar)
        XCTAssertEqual(split.splitViewItems[0].viewController.view.bounds.width, 220, accuracy: 0.5)

        func assertVisibleSuffix(_ status: String, after name: String) {
            host.window?.contentView?.layoutSubtreeIfNeeded()
            let context = "\(status)／\(toggle.accessibilityValue() as? String ?? "")"
            let full = name + status
            XCTAssertTrue(group.toolTip?.contains(full) == true, context)
            XCTAssertTrue(group.accessibilityLabel()?.contains(full) == true, context)
            let fields = botViews(NSTextField.self, in: group)
            if let combined = fields.first(where: { $0.stringValue == full }) {
                XCTAssertGreaterThanOrEqual(combined.frame.width + 0.5, combined.intrinsicContentSize.width, context)
                return
            }
            guard let member = fields.first(where: { $0.stringValue == name }),
                  let suffix = fields.first(where: { $0.stringValue == status }), let line = suffix.superview else {
                XCTFail(context)
                return
            }
            XCTAssertEqual(member.lineBreakMode, .byTruncatingTail, context)
            XCTAssertGreaterThan(member.frame.width, 0, context)
            XCTAssertLessThan(member.frame.width, member.intrinsicContentSize.width, context)
            XCTAssertGreaterThanOrEqual(suffix.frame.width + 0.5, suffix.intrinsicContentSize.width, context)
            let textFrame = line.convert(suffix.alignmentRect(forFrame: suffix.frame), to: group)
            XCTAssertTrue(group.bounds.contains(textFrame), context)
            XCTAssertLessThanOrEqual(textFrame.maxX, toggle.convert(toggle.bounds, to: group).minX + 0.5, context)
        }
        assertVisibleSuffix("開發中", after: developerName)
        toggle.performClick(nil)
        assertVisibleSuffix("開發中", after: developerName)

        try f.write("sample.txt", "工作修改\n", in: XCTUnwrap(developer.request?.directory))
        try developer.develop()
        let reviewer = try await f.runner(1)
        defer { reviewer.finish(.stopped) }
        assertVisibleSuffix("審查中", after: leadName)
        toggle.performClick(nil)
        assertVisibleSuffix("審查中", after: leadName)
    }

    func testCollapsedSummaryNamesSecondMemberThenBothWorkingDirectly() async throws {
        let f = try await BotWorkFixture()
        let sidebar = try sidebar(in: groupWindow(f))
        let group = try row("測試小組", in: sidebar)
        try disclosure(in: sidebar).performClick(nil)
        try f.center.send("開發者的單獨對話", to: f.group.developerID)
        let developer = try await f.runner(0)
        defer { developer.finish(.stopped) }
        XCTAssertTrue(hasNamedSummary("主程", suffix: " · 工作中", in: group))

        try f.center.send("負責人的單獨對話", to: f.group.leadID)
        let lead = try await f.runner(1)
        defer { lead.finish(.stopped) }
        XCTAssertTrue(hasNamedSummary("總監、主程", suffix: " · 工作中", in: group))
    }

    func testGroupSummaryTracksTheActiveTurnThroughQueuedChatAndReview() async throws {
        let check = FakeTaskCheckRunner()
        let settings = ProjectCheckSettings(checks: [.init(id: CheckID(), name: "模擬檢查", command: "true")])
        let f = try await BotWorkFixture(settings: settings)
        let host = try groupWindow(f, makeCheck: { check })
        defer { check.finish(.cancelled) }
        let sidebar = try sidebar(in: host)
        let work = try XCTUnwrap(host.botWork)
        let id = try f.plan(start: false)
        try work.start(id)
        let group = try row("測試小組", in: sidebar)
        XCTAssertTrue(labels(in: group).contains("建立任務中"))
        let developer = try await f.runner(0)
        defer { developer.finish(.stopped) }
        XCTAssertTrue(hasNamedSummary("主程", suffix: "開發中", in: group))
        try work.send("插話", in: f.group.id)
        XCTAssertTrue(hasNamedSummary("主程", suffix: "開發中", in: group))
        XCTAssertTrue(labels(in: try row("主程", in: sidebar)).contains("工作中"))

        let toggle = try disclosure(in: sidebar)
        toggle.performClick(nil)
        XCTAssertTrue(hasNamedSummary("主程", suffix: "開發中", in: group))
        let lead = try XCTUnwrap(f.center.bots.first { $0.id == f.group.leadID })
        try f.center.send("單獨問答", to: lead.id)
        let direct = try await f.runner(1)
        defer { direct.finish(.stopped) }
        XCTAssertTrue(hasNamedSummary("總監", suffix: " · 工作中", in: group))
        XCTAssertTrue(group.toolTip?.contains("主程開發中") == true)
        XCTAssertTrue(group.accessibilityLabel()?.contains("主程開發中") == true)
        host.showBot(lead.id)
        XCTAssertEqual(selected(in: sidebar), [group])
        XCTAssertTrue(labels(in: group).contains("目前對話：總監"))
        toggle.performClick(nil)
        XCTAssertEqual(selected(in: sidebar), [try row("總監", in: sidebar)])
        try direct.reply("單獨回答完成")

        try f.write("sample.txt", "工作修改\n", in: XCTUnwrap(developer.request?.directory))
        try developer.develop()
        try await f.wait { check.isRunning }
        XCTAssertTrue(labels(in: group).contains("檢查中"))
        let interruption = try await f.runner(2)
        defer { interruption.finish(.stopped) }
        let plan = BotWorkBrief(title: "另一件", items: ["另一個需求"])
        try interruption.finish(reply: BotLeadReply(reply: "已另外規劃", remember: "", work: plan, plans: []))
        try await f.wait { f.center.works.contains { $0.brief == plan && $0.state == .planned } }
        XCTAssertTrue(labels(in: group).contains("檢查中"))
        check.finish(.passed)
        let reviewer = try await f.runner(3)
        defer { reviewer.finish(.stopped) }
        XCTAssertTrue(hasNamedSummary("總監", suffix: "審查中", in: group))
        XCTAssertTrue(f.center.works.contains { $0.brief.title == "另一件" && $0.state == .planned })
        try reviewer.review(.returnForChanges, reason: "加上換行")
        let retry = try await f.runner(4)
        defer { retry.finish(.stopped) }
        XCTAssertTrue(labels(in: group).contains("退回修正，第 1 次"))
        try f.write("sample.txt", "修正後的工作\n", in: XCTUnwrap(retry.request?.directory))
        try retry.develop()
        try await f.wait { check.isRunning }
        check.finish(.passed)
        try await f.runner(5).review(.pass)
        try await f.waitForState(.awaitingDecision, id)
        toggle.performClick(nil)
        XCTAssertTrue(labels(in: group).contains("需要你 1"))
    }

    func testWorkUsesRunningSystemMessageEvenAfterAnUnrelatedNotice() async throws {
        let f = try await BotWorkFixture()
        let original = try XCTUnwrap(f.group)
        let group = BotGroup(id: original.id, name: original.name, leadID: original.developerID,
                             developerID: original.leadID, projectID: original.projectID)
        try f.center.removeGroup(original)
        try f.center.insertGroup(group)
        let sidebar = try sidebar(in: groupWindow(f))
        let row = try row(group.name, in: sidebar)
        let development = BotWorkTestSupport.work(.developing, in: group.id)
        let plan = BotWorkTestSupport.work(.planned, in: group.id)
        f.center.updateWorks { $0 = [development, plan] }
        try f.center.send("開發", to: group.developerID, in: group.conversationID,
                          from: .init(id: "system", name: "Splex", kind: .system),
                          options: .init(workID: development.id))
        let developer = try await f.runner(0)
        defer { developer.finish(.stopped) }
        f.center.updateWorks({ _ in }, notice: (group, plan.id, .init(kind: .dispatch, text: "已另存規劃")))
        XCTAssertTrue(hasNamedSummary("總監", suffix: "開發中", in: row))
        XCTAssertTrue(labels(in: try self.row("總監", in: sidebar)).contains("工作中"))
        developer.finish(.stopped)
        try await f.wait { !f.center.status(in: group.conversationID).isWorking }
        try f.center.send("模擬插話", to: group.leadID, in: group.conversationID, options: .init(workID: development.id))
        let interruption = try await f.runner(1)
        defer { interruption.finish(.stopped) }
        XCTAssertTrue(labels(in: row).contains("工作中 · 模擬插話"))
        f.center.updateWorks { $0[0].state = .checking }
        XCTAssertTrue(labels(in: row).contains("檢查中"))
        XCTAssertTrue(labels(in: try self.row("主程", in: sidebar)).contains("工作中"))
    }

    func testFailedSaveShowsReasonAndRecordsCollapseOnNextSave() async throws {
        let f = try await BotWorkFixture()
        let host = try groupWindow(f)
        let sidebar = try sidebar(in: host)
        let path = f.botStore.fileURL
        let original = path.appendingPathExtension("original")
        let bytes = try Data(contentsOf: path)
        let files = FileManager.default
        try files.moveItem(at: path, to: original)
        try files.createDirectory(at: path, withIntermediateDirectories: false)
        try disclosure(in: sidebar).performClick(nil)
        XCTAssertEqual(names(in: sidebar), ["測試小組"])
        try await f.wait {
            self.botViews(NSTextField.self, in: host.window?.attachedSheet?.contentView)
                .contains { $0.stringValue.contains("無法儲存 bots.json") }
        }
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        let window = try XCTUnwrap(host.window)
        window.endSheet(try XCTUnwrap(window.attachedSheet))
        try files.removeItem(at: path)
        try files.moveItem(at: original, to: path)
        try f.center.rewriteMemory(f.group.leadID, memory: "下次存檔")
        f.reload()
        XCTAssertEqual(names(in: try self.sidebar(in: groupWindow(f))), ["測試小組"])
        XCTAssertNil(f.center.persistenceError)
    }

    private func sidebar(in host: MainWindowController) throws -> BotSidebarView {
        try XCTUnwrap(botViews(BotSidebarView.self, in: host.window?.contentView).first)
    }

    private func rows(in sidebar: BotSidebarView) -> [NSButton] {
        (sidebar.window?.contentView ?? sidebar).layoutSubtreeIfNeeded()
        let document = botViews(NSScrollView.self, in: sidebar).first?.documentView
        return botViews(NSButton.self, in: document).filter { $0.menu != nil }.sorted {
            $0.convert($0.bounds, to: document).minY < $1.convert($1.bounds, to: document).minY
        }
    }

    private func names(in sidebar: BotSidebarView) -> [String] {
        rows(in: sidebar).compactMap { labels(in: $0).first }
    }

    private func row(_ name: String, in sidebar: BotSidebarView) throws -> NSButton {
        try XCTUnwrap(rows(in: sidebar).first { labels(in: $0).first == name }, name)
    }

    private func labels(in row: NSButton) -> [String] {
        botViews(NSTextField.self, in: row).map(\.stringValue)
    }

    private func selected(in sidebar: BotSidebarView) -> [NSButton] {
        rows(in: sidebar).filter { $0.accessibilityValue() as? String == "已選取" }
    }

    private func hasNamedSummary(_ names: String, suffix: String, in group: NSButton) -> Bool {
        let fields = labels(in: group)
        return fields.contains(names + suffix) || zip(fields, fields.dropFirst()).contains {
            $0.0 == names && $0.1 == suffix
        }
    }

    private func disclosure(in sidebar: BotSidebarView, groupName: String = "測試小組") throws -> NSButton {
        try XCTUnwrap(botViews(NSButton.self, in: sidebar).first {
            let name = $0.accessibilityLabel() ?? ""
            return name == "收合 \(groupName)" || name == "展開 \(groupName)"
        })
    }

    private func toggleAction() throws -> NSMenuItem {
        let menu = try XCTUnwrap(MainMenu.make().items.first { $0.submenu?.title == "Bot" }?.submenu)
        return try XCTUnwrap(menu.items.first { $0.title == "展開／收合小組" })
    }

    private func pressSpace(in window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                  timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                  characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        try XCTUnwrap(window.firstResponder).keyDown(with: event)
    }

    private func json(_ repository: BotRepository) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: repository.fileURL)) as? [String: Any])
    }
}

extension BotSidebarTreeTests {
    func testComponentLaysOutOneThreeAndFiveMembersAtBothWidths() throws {
        var panels: [NSView] = []
        for width: CGFloat in [220, 300] {
            for count in [1, 3, 5] {
                let members = (0..<count).map { index in
                    sampleMember(String(repeating: "名字很長的成員", count: 6) + " \(index)",
                                 role: "角色 \(index)", style: BotAvatarStyle.allCases[index], working: index < 2)
                }
                let group = BotSidebarGroup(id: .init(), name: "成員清單", members: members,
                                            summary: .init(text: "小組"), collapsed: false)
                let (panel, sidebar) = snapshot(group, width: width, appearance: .darkAqua, selection: .group(group.id))
                let allRows = rows(in: sidebar)
                XCTAssertEqual(names(in: sidebar), [group.name] + members.map(\.bot.name))
                for (index, row) in allRows.dropFirst().enumerated() {
                    let previous = allRows[index]
                    XCTAssertFalse(previous.convert(previous.bounds, to: panel).intersects(row.convert(row.bounds, to: panel)))
                    XCTAssertEqual(row.bounds.height, 34)
                    let fields = botViews(NSTextField.self, in: row)
                    let title = try XCTUnwrap(fields.first)
                    let suffix = try XCTUnwrap(fields.last)
                    XCTAssertEqual(title.lineBreakMode, .byTruncatingTail)
                    XCTAssertLessThan(title.frame.width, title.intrinsicContentSize.width)
                    XCTAssertGreaterThanOrEqual(suffix.frame.width + 0.5, suffix.intrinsicContentSize.width)
                    XCTAssertEqual(suffix.stringValue, index < 2 ? "工作中" : members[index].bot.roleName)
                    XCTAssertEqual(botViews(StatusBadge.self, in: row).first?.status, index < 2 ? .running : nil)
                }
                let avatar = try XCTUnwrap(botViews(BotGroupAvatar.self, in: sidebar).first)
                let reference = BotGroupAvatar(members.map(\.bot))
                reference.appearance = avatar.effectiveAppearance
                XCTAssertEqual(try botBitmap(avatar, scale: 2).representation(using: .png, properties: [:]),
                               try botBitmap(reference, scale: 2).representation(using: .png, properties: [:]))
                panels.append(panel)
            }
        }
        try saveBoard(panels, name: "tree-members-1-3-5")
    }

    func testComponentSnapshotsMatchMockStatesAtBothWidths() throws {
        let lead = sampleMember("Splex總監", role: "負責人", style: .square, agent: .claude)
        let developer = sampleMember("Splex 技術主管", role: "開發者", style: .visor)
        let workingLead = sampleMember(lead.bot.name, role: lead.bot.roleName, style: .square, agent: .claude, direct: true)
        let workingDeveloper = sampleMember(developer.bot.name, role: developer.bot.roleName, style: .visor, working: true)
        let time = Calendar.current.date(bySettingHour: 12, minute: 21, second: 0, of: Date())
        let groupID = BotGroupID()
        let solo = BotSidebarEntry(selection: .bot(.init()), name: "文件助理", summary: .init(text: "Claude Code"),
                                   avatar: .bot(.cyclops))
        let dev = "\(developer.bot.name)開發中"
        let approval = "審查已通過，等你決定是否合併。"
        func panel(_ summary: String, members: [BotSidebarGroup.Member], collapsed: Bool = false, count: Int = 0,
                   selection: BotSelection?, width: CGFloat, appearance: NSAppearance.Name) -> NSView {
            let group = BotSidebarGroup(id: groupID, name: "SPLEX團隊", members: members,
                                        summary: .init(text: summary, time: time), collapsed: collapsed, decisionCount: count)
            return snapshot(group, width: width, appearance: appearance, selection: selection, standalone: [solo]).0
        }
        for (mode, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            for width: CGFloat in [240, 220] {
                let panels = [
                    panel(approval, members: [lead, developer], count: 1,
                          selection: .group(groupID), width: width, appearance: appearance),
                    panel("退回修正，第 1 次", members: [lead, workingDeveloper],
                          selection: .group(groupID), width: width, appearance: appearance),
                    panel(dev, members: [lead, workingDeveloper], selection: .group(groupID), width: width, appearance: appearance),
                    panel(dev, members: [lead, workingDeveloper], collapsed: true,
                          selection: .group(groupID), width: width, appearance: appearance),
                ]
                try saveBoard(panels, name: width == 240 ? "tree-expanded-\(mode)" : "tree-220-\(mode)")
            }
        }
        let states = [
            panel(dev, members: [lead, workingDeveloper], selection: .group(groupID), width: 240, appearance: .darkAqua),
            panel(dev, members: [lead, workingDeveloper], collapsed: true,
                  selection: .group(groupID), width: 240, appearance: .darkAqua),
            panel(approval, members: [lead, developer], collapsed: true, count: 1, selection: nil, width: 240, appearance: .darkAqua),
            panel(dev, members: [workingLead, workingDeveloper], collapsed: true, selection: nil, width: 240, appearance: .darkAqua),
            panel(dev, members: [workingLead, workingDeveloper], collapsed: true, selection: .bot(workingLead.bot.id),
                  width: 240, appearance: .darkAqua),
        ]
        try saveBoard(states, name: "tree-collapsed-states-dark")
    }

    private func sampleMember(_ name: String, role: String, style: BotAvatarStyle, agent: TaskAgent = .codex,
                              working: Bool = false, direct: Bool = false) -> BotSidebarGroup.Member {
        let bot = Bot(id: .init(), configuration: .init(name: name, responsibility: "", agent: agent,
                                                       projectID: .init(), avatar: style))
        let time = Calendar.current.date(bySettingHour: 12, minute: 31, second: 0, of: Date())
        return .init(bot: .init(bot: bot, roleName: role), summary: .init(text: "", time: time),
                     workingDirectly: direct, workingInGroup: working)
    }

    private func snapshot(_ group: BotSidebarGroup, width: CGFloat, appearance: NSAppearance.Name,
                          selection: BotSelection?, standalone: [BotSidebarEntry] = []) -> (NSView, BotSidebarView) {
        let panel = NSView(frame: NSRect(x: 0, y: 0, width: width, height: max(202, 105 + 34 * CGFloat(group.members.count))))
        panel.appearance = NSAppearance(named: appearance)
        panel.wantsLayer = true
        panel.effectiveAppearance.performAsCurrentDrawingAppearance { panel.layer?.backgroundColor = Chrome.panel.cgColor }
        let sidebar = BotSidebarView(leading: WorkspaceSidebarViewController.contentLeading)
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(sidebar)
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            sidebar.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            sidebar.topAnchor.constraint(equalTo: panel.topAnchor),
        ])
        sidebar.show(groups: [group], standalone: standalone, selection: selection)
        panel.layoutSubtreeIfNeeded()
        XCTAssertTrue(botViews(NSTextField.self, in: sidebar).contains {
            $0.stringValue == "BOTS" && $0.frame.width + 0.5 >= $0.intrinsicContentSize.width
        })
        return (panel, sidebar)
    }

    private func saveBoard(_ panels: [NSView], name: String) throws {
        let images = try panels.map { panel in
            let heading = try XCTUnwrap(botViews(NSTextField.self, in: panel).first { $0.stringValue == "BOTS" })
            heading.needsDisplay = true
            return try XCTUnwrap(botBitmap(panel, scale: 2).cgImage)
        }
        let width = images.reduce(0) { $0 + $1.width + 4 } - 4
        let height = images.map(\.height).max() ?? 0
        let board = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                           bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        var x: CGFloat = 0
        for image in images {
            board.draw(image, in: NSRect(x: x, y: CGFloat(height - image.height),
                                        width: CGFloat(image.width), height: CGFloat(image.height)))
            x += CGFloat(image.width + 4)
        }
        try writeAvatarShot(NSBitmapImageRep(cgImage: try XCTUnwrap(board.makeImage())), name: name)
    }
}
