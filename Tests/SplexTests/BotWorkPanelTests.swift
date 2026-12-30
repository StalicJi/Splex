import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotWorkPanelTests: XCTestCase {
    func testFourSectionsAndRoundHistoryStayAvailableAfterTaskRemoval() async throws {
        let fixture = try await BotWorkFixture()
        let work = addSimulatedHistory(to: fixture)
        let controller = try groupWindow(fixture)
        let window = try XCTUnwrap(controller.window)
        controller.showBotGroup(fixture.group.id)
        let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: window.contentView).first)
        let list = botViews(NSTextField.self, in: panel).map(\.stringValue)
        for section in ["需要你（1）", "進行中（1）", "已規劃（1）", "已完成（2）"] {
            XCTAssertTrue(list.contains(section), section)
        }
        try botButton(work.brief.title, in: panel).performClick(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        let labels = botViews(NSTextField.self, in: panel).map(\.stringValue)
        for phrase in ["交辦內容", work.brief.items[0], "第 1 次退回", "經過", "第 1 輪", "第 2 輪",
                       "檢查結果不適用", "沿用上一輪", "第 3 輪", "沒有設定", "未開啟自動檢查",
                       "無法開始檢查", "檢查已停止", "逾時", "尚未執行檢查", "差異", "+4  −2", "任務已不在",
                       "總監 → 主程", "基底 main · aaaaaaaaaaaa", "未提交修改未帶入", "二進位檔", "模擬單元測試 · 失敗 · 2 秒"] {
            XCTAssertTrue(labels.contains { $0.contains(phrase) }, phrase)
        }
        try botButton("展開輸出", in: panel).performClick(nil)
        XCTAssertTrue(botViews(NSTextField.self, in: panel).contains { $0.stringValue == "模擬失敗輸出" })
        let clip = panel.scroll.contentView
        XCTAssertTrue(window.makeFirstResponder(try botButton("編輯檢查…", in: panel)))
        clip.scroll(to: NSPoint(x: 0, y: 120))
        fixture.center.updateWorks { works in
            let index = works.firstIndex { $0.id == work.id }!
            works[index].reason = "背景更新了工作紀錄"
            works[index].rounds.append(.init(startedAt: Date()))
        }
        XCTAssertEqual(panel.selectedWork, work.id)
        XCTAssertEqual(clip.bounds.minY, 120, accuracy: 1)
        XCTAssertTrue(botViews(NSTextField.self, in: panel).contains { $0.stringValue == "模擬失敗輸出" })
        XCTAssertTrue(window.firstResponder === (try botButton("編輯檢查…", in: panel)))
        XCTAssertEqual(try botButton("收起輸出", in: panel).accessibilityLabel(), "第 1 輪第 1 項輸出")
        XCTAssertFalse(controller.validateMenuItem(try groupAction(.openReview)))
    }

    func testActionsAndMenuNavigateReviewTerminalAndResumeWithText() async throws {
        let f = try await BotWorkFixture()
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        let plan = try f.plan(start: false)
        let work = try XCTUnwrap(controller.botWork)
        controller.showBot(f.group.leadID)
        XCTAssertFalse(controller.validateMenuItem(try groupAction(.workList)))
        controller.showBotGroup(f.group.id)
        XCTAssertTrue(controller.validateMenuItem(try groupAction(.workList)))
        XCTAssertFalse(controller.validateMenuItem(try groupAction(.deleteGroup)))
        let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: window.contentView).first)
        try botButton(BotWorkTestSupport.brief.title, in: panel).performClick(nil)
        XCTAssertTrue(controller.validateMenuItem(try groupAction(.startWork)))
        XCTAssertTrue(controller.validateMenuItem(try groupAction(.deletePlan)))
        XCTAssertFalse(controller.validateMenuItem(try groupAction(.resumeWork)))
        controller.groupBotAction(try groupAction(.startWork))
        let development = try await f.runner(0)
        let task = try f.task(plan)
        XCTAssertTrue(controller.validateMenuItem(try groupAction(.stopWork)))
        try f.write("sample.txt", "模擬差異", in: development.request?.directory)
        try development.develop()
        try await f.runner(1).review(.pass)
        try await f.waitForState(.awaitingDecision, plan)
        let clip = panel.scroll.contentView
        let reviewButton = try botButton("開啟審閱", in: panel)
        XCTAssertTrue(clip.bounds.insetBy(dx: -1, dy: -1).contains(reviewButton.convert(reviewButton.bounds, to: clip)))
        let document = try XCTUnwrap(panel.scroll.documentView)
        let labels = botViews(NSTextField.self, in: panel)
        let positions = try ["Modbus V2", "等你決定", "交辦內容", "經過", "差異"].map { title in
            let label = try XCTUnwrap(labels.first { $0.stringValue == title })
            return label.convert(label.bounds, to: document).minY
        }
        XCTAssertEqual(positions, positions.sorted())
        XCTAssertTrue((positions[1]..<positions[2]).contains(reviewButton.convert(reviewButton.bounds, to: document).minY))
        try botButton("開啟審閱", in: panel).performClick(nil)
        XCTAssertEqual(f.workspaces.selectedWorkspace?.id, task.workspaceID)
        XCTAssertEqual(f.tasks.task(task.id)?.state, .reviewing)
        XCTAssertFalse(f.tasks.isBusy(task.id))
        let content = try botContent(window)
        XCTAssertFalse(content.isShowingBotChat)
        try await f.wait { self.botViews(NSTextField.self, in: content.review.view).contains { $0.stringValue.contains("sample.txt") } }

        controller.showBotGroup(f.group.id)
        try botButton(BotWorkTestSupport.brief.title, in: panel).performClick(nil)
        try botButton("前往終端機", in: panel).performClick(nil)
        XCTAssertEqual(f.workspaces.selectedWorkspace?.id, task.workspaceID)
        XCTAssertEqual(f.tasks.task(task.id)?.state, .working)
        controller.showBotGroup(f.group.id)
        try botButton(BotWorkTestSupport.brief.title, in: panel).performClick(nil)
        try botButton("繼續…", in: panel).performClick(nil)
        let sheet = try XCTUnwrap(window.attachedSheet)
        let editor = try XCTUnwrap(botViews(NSTextView.self, in: sheet.contentView).first)
        editor.string = "模擬續作指示"
        try botButton("繼續", in: sheet.contentView).performClick(nil)
        let resumed = try await f.runner(2)
        defer { resumed.finish(.stopped) }
        XCTAssertTrue(resumed.request?.prompt.contains("模擬續作指示") == true)
        try botButton("停止", in: panel).performClick(nil)
        XCTAssertEqual(work.work(plan)?.state, .needsAttention)
        XCTAssertFalse(controller.validateMenuItem(try groupAction(.deletePlan)))
    }
}

@MainActor
@discardableResult
func addSimulatedHistory(to f: BotWorkFixture) -> BotWork {
    let id = BotWorkID()
    var first = BotWorkTestSupport.round()
    f.center.updateWorks({ _ in }, notice: (f.group, id, .init(kind: .dispatch, text: "模擬派工至 main")))
    first.verdict = .returnForChanges
    first.reason = String(repeating: "這是模擬退回理由，請補上零值和空白輸入的測試。", count: 9)
    let step = TaskCheckStep(checkID: CheckID(), name: "模擬單元測試", command: "exit 1",
                             state: .failed(exitCode: 1), duration: 2, outputTail: "模擬失敗輸出")
    let failed = TaskCheckRun(startFingerprint: nil, endFingerprint: nil, startedAt: Date(),
                              finishedAt: Date(), steps: [step], outcome: .failed(step: 0))
    first.check = .finished(failed)
    first.finishedAt = failed.finishedAt
    var reused = BotWorkRound(startedAt: Date(), check: first.check, checkApplies: false)
    reused.changes = (1...30).map { BotReviewFile(path: "Sources/模擬資料/DelayField\($0).swift", insertions: 4, deletions: 2) }
    reused.changes?.append(.init(path: "模擬圖檔.png", insertions: nil, deletions: nil))
    var approved = BotWork(id: id, groupID: f.group.id, brief: BotWorkTestSupport.brief, createdAt: Date(),
                           taskID: TaskID(), base: .init(branch: "main", commit: String(repeating: "a", count: 40),
                                                        hasUncommittedChanges: true),
                           state: .awaitingDecision, rejectionCount: 1, rounds: [first, reused])
    var timedOut = failed
    timedOut.steps[0].state = .timedOut
    timedOut.steps[0].duration = 90.5
    for check: BotCheckOutcome? in [.unconfigured, .automaticDisabled, .couldNotStart("模擬"), .stopped, .finished(timedOut), nil] {
        approved.rounds.append(BotWorkRound(startedAt: Date(), check: check))
    }
    f.center.updateWorks { $0.append(contentsOf: [approved,
        sampleWork("正在開發", state: .developing, in: f.group),
        sampleWork("規劃中的工作", state: .planned, in: f.group),
        sampleWork("已合併的工作", state: .finished, in: f.group, removalReason: .merged),
        sampleWork("已丟棄的工作", state: .finished, in: f.group, removalReason: .discarded),
    ]) }
    return approved
}

private func sampleWork(_ title: String, state: BotWork.State, in group: BotGroup, removalReason: TaskRemovalReason? = nil) -> BotWork {
    BotWork(id: BotWorkID(), groupID: group.id, brief: .init(title: title, items: ["模擬內容"]),
            createdAt: Date(), state: state, removalReason: removalReason)
}

extension BotWorkPanelTests {
    func testFailedDispatchCanBeDeletedThroughDetailAndMenu() async throws {
        let f = try await BotWorkFixture()
        let failed = BotWorkTestSupport.work(.needsAttention, in: f.group.id)
        f.center.updateWorks { $0.append(failed) }
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        controller.showBotGroup(f.group.id)
        let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: window.contentView).first)
        for useMenu in [false, true] {
            try botButton(failed.brief.title, in: panel).performClick(nil)
            XCTAssertTrue(controller.validateMenuItem(try groupAction(.deletePlan)))
            let delete = try botButton("刪除", in: panel)
            if useMenu { controller.groupBotAction(try groupAction(.deletePlan)) }
            else { delete.performClick(nil) }
            let confirmation = try XCTUnwrap(window.attachedSheet)
            try botButton("刪除", in: confirmation.contentView).performClick(nil)
            try await f.wait { f.coordinator.work(failed.id) == nil && window.attachedSheet == nil }
            if !useMenu { f.center.updateWorks { $0.append(failed) } }
        }
        XCTAssertTrue(controller.validateMenuItem(try groupAction(.deleteGroup)))
    }

    func testEarlierDiffIdentifiesItsRoundAndSkippedStepSaysNotRun() async throws {
        let f = try await BotWorkFixture()
        var first = BotWorkTestSupport.round()
        let steps: [TaskCheckStep] = [
            .init(checkID: CheckID(), name: "模擬失敗", command: "false", state: .failed(exitCode: 1), duration: 1),
            .init(checkID: CheckID(), name: "模擬略過", command: "true", state: .skipped, duration: nil),
        ]
        first.check = .finished(.init(startFingerprint: nil, endFingerprint: nil, startedAt: Date(), finishedAt: Date(),
                                     steps: steps, outcome: .failed(step: 0)))
        let work = BotWorkTestSupport.work(.checking, in: f.group.id, rounds: [first, .init(startedAt: Date())])
        f.center.updateWorks { $0.append(work) }
        let controller = try groupWindow(f)
        controller.showBotGroup(f.group.id)
        let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: controller.window?.contentView).first)
        try botButton(work.brief.title, in: panel).performClick(nil)
        let labels = botViews(NSTextField.self, in: panel).map(\.stringValue)
        XCTAssertTrue(labels.contains("模擬略過 · 未執行"))
        XCTAssertFalse(labels.contains("模擬略過 · 通過"))
        XCTAssertTrue(labels.contains("第 1 輪審查時的差異"))
        XCTAssertTrue(labels.contains { $0.contains("sample.txt") })
    }

    func testWorktreeUnavailableExplainsDisabledActions() async throws {
        let f = try await BotWorkFixture()
        let id = try await f.tasks.createBotTask(repository: f.repository.path, name: "模擬任務", prompt: "模擬", botName: "主程")
        let task = try XCTUnwrap(f.tasks.task(id))
        let work = BotWorkTestSupport.work(.needsAttention, in: f.group.id, taskID: id)
        f.center.updateWorks { $0.append(work) }
        try FileManager.default.moveItem(atPath: task.worktreePath, toPath: f.directory.url.appendingPathComponent("moved").path)
        XCTAssertFalse(f.coordinator.actions(for: work.id).contains(.openReview))
        XCTAssertFalse(f.coordinator.actions(for: work.id).contains(.resume))
        await f.tasks.reconcileOnLaunch()
        XCTAssertEqual(f.tasks.task(id)?.state, .missing)
        let controller = try groupWindow(f)
        controller.showBotGroup(f.group.id)
        let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: controller.window?.contentView).first)
        try botButton(work.brief.title, in: panel).performClick(nil)
        XCTAssertTrue(botViews(NSTextField.self, in: panel).contains {
            $0.stringValue.contains("worktree 遺失") && $0.stringValue.contains("無法開啟審閱或繼續")
        })
        XCTAssertFalse(controller.validateMenuItem(try groupAction(.openReview)))
        XCTAssertFalse(controller.validateMenuItem(try groupAction(.resumeWork)))
    }

    func testEscapeReturnsToListWithoutExpandingCollapsedInspector() async throws {
        let f = try await BotWorkFixture()
        let work = BotWorkTestSupport.work(.planned, in: f.group.id)
        f.center.updateWorks { $0.append(work) }
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        controller.showBotGroup(f.group.id)
        let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: window.contentView).first)
        try botButton(work.brief.title, in: panel).performClick(nil)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        split.splitViewItems.last?.isCollapsed = true
        XCTAssertFalse(controller.isInspectorVisible)
        controller.cancelOperation(nil)
        XCTAssertNil(panel.selectedWork)
        XCTAssertFalse(controller.isInspectorVisible)
        XCTAssertTrue(try botContent(window).isShowingBotChat)
        controller.cancelOperation(nil)
        XCTAssertFalse(try botContent(window).isShowingBotChat)
    }
}

extension BotWorkPanelTests {
    func testTimelineFollowsLiveWorkThroughStopsQueueInterjectionAndRepair() async throws {
        let f = try await BotWorkFixture()
        let check = ProjectCheck(id: CheckID(), name: "模擬檢查", command: "true")
        f.workspaces.saveCheckSettings(.init(checks: [check]), forRepository: f.repository.path)
        var checkRunners: [FakeTaskCheckRunner] = []
        let controller = try groupWindow(f, makeCheck: {
            let runner = FakeTaskCheckRunner()
            checkRunners.append(runner)
            return runner
        })
        let window = try XCTUnwrap(controller.window)
        let coordinator = try XCTUnwrap(controller.botWork)
        let id = try f.plan(start: false)
        controller.showBotGroup(f.group.id)
        let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: window.contentView).first)
        try botButton(BotWorkTestSupport.brief.title, in: panel).performClick(nil)
        func label(_ text: String) throws -> NSTextField {
            try XCTUnwrap(botViews(NSTextField.self, in: panel).last { $0.stringValue == text }, text)
        }
        func time(for title: String) throws -> NSTextField {
            try XCTUnwrap(botViews(NSTextField.self, in: label(title).superview).last)
        }
        func assertOnlyLastNodeIsRunning(file: StaticString = #filePath, line: UInt = #line) {
            let timeline = botViews(BotWorkTimelineView.self, in: panel).first
            let badges = botViews(StatusBadge.self, in: timeline)
            XCTAssertEqual(badges.filter { $0.status == .running }.count, 1, file: file, line: line)
            XCTAssertEqual(badges.last?.status, .running, file: file, line: line)
        }
        func resume(_ note: String = "") throws {
            try botButton("繼續…", in: panel).performClick(nil)
            let sheet = try XCTUnwrap(window.attachedSheet)
            try XCTUnwrap(botViews(NSTextView.self, in: sheet.contentView).first).string = note
            try botButton("繼續", in: sheet.contentView).performClick(nil)
        }
        func stop(_ runner: BotFakeRunner? = nil) async throws {
            try botButton("停止", in: panel).performClick(nil)
            runner?.finish(.stopped)
            try await f.wait { coordinator.actions(for: id).contains(.resume) }
            _ = try label("停下")
        }

        let peer = try await f.tasks.create(.init(repositoryRoot: f.repository.path, baseBranch: "main",
                                                  name: "先執行的檢查", prompt: "測試佇列"))
        controller.taskChecks.toggleRun(peer)
        defer {
            coordinator.stop(id)
            controller.taskChecks.stop(peer)
            f.runners.last?.finish(.stopped)
        }
        try botButton("派工", in: panel).performClick(nil)
        let first = try await f.runner(0)
        XCTAssertTrue(try time(for: "主程開發中").stringValue.hasSuffix(" 秒"))
        try await stop(first)
        try resume("模擬續作話語")
        let developer = try await f.runner(1)
        _ = try label("模擬續作話語")
        try f.write("sample.txt", "模擬差異\n", in: developer.request?.directory)
        try developer.develop()
        let task = try f.task(id)
        try await f.wait { controller.taskChecks.status(of: task.id).queuedBehind == peer }
        assertOnlyLastNodeIsRunning()
        XCTAssertEqual(try time(for: "檢查中").stringValue, "")
        let completedDevelopment = try XCTUnwrap(coordinator.work(id)?.rounds.last?.developedAt)
        let saved = try BotRepository.decode(Data(contentsOf: f.botStore.fileURL))
        XCTAssertEqual(saved.works.first { $0.id == id }?.rounds.last?.developedAt?.timeIntervalSince1970,
                       completedDevelopment.timeIntervalSince1970.rounded(.down))
        let developmentTime = try XCTUnwrap(time(for: "開發完成").toolTip)
        try await stop()
        try resume()
        try await f.wait { controller.taskChecks.status(of: task.id).queuedBehind == peer }
        await controller.taskChecks.stopAndWait(peer)
        let chat = try XCTUnwrap(controller.botChat)
        chat.composer.string = "請問檢查的用途"
        chat.textDidChange(Notification(name: NSText.didChangeNotification, object: chat.composer))
        chat.send()
        let interjection = try await f.runner(2)
        try await f.wait { checkRunners.count == 2 && checkRunners[1].isRunning }
        checkRunners[1].finish(.passed)
        try await f.waitForState(.reviewing, id)
        XCTAssertEqual(try time(for: "總監審查中").stringValue, "")
        let checkRound = try XCTUnwrap(coordinator.work(id)?.rounds.last)
        XCTAssertNil(checkRound.developedAt)
        XCTAssertNil(checkRound.developerReply)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(checkRound.check?.run?.finishedAt), completedDevelopment)
        XCTAssertNotNil(try time(for: "檢查通過").toolTip)

        try interjection.finish(reply: BotLeadReply(reply: "說明檢查", remember: "", work: nil, plans: []))
        let review = try await f.runner(3)
        let clock = try time(for: "總監審查中")
        let initial = clock.stringValue
        XCTAssertFalse(initial.isEmpty)
        assertOnlyLastNodeIsRunning()
        XCTAssertTrue(try label("總監審查中").accessibilityLabel()?.contains(initial) == true)
        try await f.wait { clock.stringValue != initial }
        XCTAssertTrue(try time(for: "總監審查中") === clock)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        split.splitViewItems.last?.isCollapsed = true
        let before = clock.stringValue
        try await Task.sleep(for: .milliseconds(1_100))
        XCTAssertEqual(clock.stringValue, before)
        let reopenedAt = Date()
        split.splitViewItems.last?.isCollapsed = false
        try await f.wait { clock.stringValue != before }
        let work = try XCTUnwrap(coordinator.work(id))
        let start = try XCTUnwrap(coordinator.turnStartedAt(for: work, in: f.group))
        XCTAssertTrue([reopenedAt, Date()].map { BotUI.duration($0.timeIntervalSince(start)) }.contains(clock.stringValue))

        try await stop(review)
        try resume()
        let repeated = try await f.runner(4)
        let carried = try XCTUnwrap(coordinator.work(id)?.rounds.last)
        XCTAssertNil(carried.developerReply)
        XCTAssertEqual(carried.check, checkRound.check)
        _ = try label("這一輪沿用上一輪的檢查結果。")
        let checkTimes = try botViews(NSTextField.self, in: panel)
            .filter { $0.stringValue == "檢查通過" }.map { title in
                try XCTUnwrap(botViews(NSTextField.self, in: title.superview).last).toolTip
            }
        XCTAssertEqual(checkTimes.count, 2)
        XCTAssertNotNil(checkTimes.first ?? nil)
        XCTAssertNil(checkTimes.last ?? nil)
        XCTAssertEqual(botViews(NSTextField.self, in: panel).count { $0.stringValue == "開發完成" }, 1)
        XCTAssertEqual(try time(for: "開發完成").toolTip, developmentTime)

        try repeated.review(.returnForChanges, reason: "請補零值測試")
        let repair = try await f.runner(5)
        _ = try label("主程修正中")
        _ = try label("修正中")
        _ = try label("第 1 次退回")
        _ = try label("請補零值測試")
        _ = try label("第 4 輪審查時的差異")
        assertOnlyLastNodeIsRunning()
        try await stop(repair)
    }
}

extension BotWorkPanelTests {
    func testDispatchAppearsInRetryRoundWithNoticeTime() async throws {
        let f = try await BotWorkFixture()
        try await f.run("checkout", "--detach", "-q")
        let id = try f.plan(start: false)
        let controller = try groupWindow(f)
        let coordinator = try XCTUnwrap(controller.botWork)
        let window = try XCTUnwrap(controller.window)
        controller.showBotGroup(f.group.id)
        let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: window.contentView).first)
        try botButton(BotWorkTestSupport.brief.title, in: panel).performClick(nil)
        try botButton("派工", in: panel).performClick(nil)
        try await f.wait { coordinator.actions(for: id).contains(.resume) }
        XCTAssertTrue(f.tasks.tasks.isEmpty)
        try await f.run("checkout", "-q", "main")
        try await Task.sleep(for: .milliseconds(1_100))
        try botButton("繼續…", in: panel).performClick(nil)
        try botButton("繼續", in: window.attachedSheet?.contentView).performClick(nil)
        let developer = try await f.runner(0)
        defer { coordinator.stop(id); developer.finish(.stopped) }

        let timeline = try XCTUnwrap(botViews(BotWorkTimelineView.self, in: panel).first)
        let labels = botViews(NSTextField.self, in: timeline).map(\.stringValue)
        let stop = try XCTUnwrap(labels.firstIndex(of: "停下"))
        let retry = try XCTUnwrap(labels.firstIndex(of: "第 2 輪"))
        let dispatch = try XCTUnwrap(labels.firstIndex(of: "總監派工"))
        XCTAssertLessThan(try XCTUnwrap(labels.firstIndex(of: "第 1 輪")), stop)
        XCTAssertLessThan(stop, retry)
        XCTAssertLessThan(retry, dispatch)
        let notice = try XCTUnwrap(f.center.messages(in: f.group.conversationID).first {
            $0.workID == id && $0.workNoticeKind == .dispatch
        })
        let dispatchLabel = try XCTUnwrap(botViews(NSTextField.self, in: timeline).first { $0.stringValue == "總監派工" })
        let date = try XCTUnwrap(botViews(NSTextField.self, in: dispatchLabel.superview).last)
        XCTAssertEqual(date.toolTip, notice.time.formatted(date: .complete, time: .standard))
    }

    func testWorkListRestoresFocusAfterBackEscapeAndRemoval() async throws {
        let f = try await BotWorkFixture()
        let taskID = try await f.tasks.createBotTask(repository: f.repository.path, name: "模擬工作",
                                                     prompt: "模擬派工", botName: "主程")
        let selected = BotWorkTestSupport.work(.awaitingDecision, in: f.group.id, taskID: taskID)
        let fallback = BotWork(id: .init(), groupID: f.group.id, brief: .init(title: "另一件工作", items: ["模擬"]),
                               createdAt: Date())
        let finished = sampleWork("已結束的工作", state: .finished, in: f.group)
        f.center.updateWorks { $0.append(contentsOf: [selected, fallback, finished]) }
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        controller.showBotGroup(f.group.id)
        let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: window.contentView).first)
        try botButton(selected.brief.title, in: panel).performClick(nil)
        let back = try botButton("‹ 工作清單", in: panel)
        XCTAssertTrue(window.makeFirstResponder(back))
        back.performClick(nil)
        XCTAssertTrue(window.firstResponder === (try botButton(selected.brief.title, in: panel)), "返回清單")

        try botButton(selected.brief.title, in: panel).performClick(nil)
        XCTAssertTrue(window.makeFirstResponder(try botButton("繼續…", in: panel)))
        controller.cancelOperation(nil)
        XCTAssertTrue(window.firstResponder === (try botButton(selected.brief.title, in: panel)), "Esc 返回清單")

        XCTAssertTrue(window.makeFirstResponder(try botButton(selected.brief.title, in: panel)))
        f.center.updateWorks { $0.removeAll { $0.id == selected.id } }
        XCTAssertTrue(window.firstResponder === (try botButton(fallback.brief.title, in: panel)), "清單移除焦點列")

        try botButton(fallback.brief.title, in: panel).performClick(nil)
        XCTAssertTrue(window.makeFirstResponder(try botButton("‹ 工作清單", in: panel)))
        f.center.updateWorks { $0.removeAll { $0.id == fallback.id } }
        XCTAssertTrue(window.firstResponder === (try botButton(finished.brief.title, in: panel)), "明細的工作被移除")

        let editor = try XCTUnwrap(controller.botChat).composer
        XCTAssertTrue(window.makeFirstResponder(editor))
        f.center.updateWorks { $0[0].reason = "背景更新" }
        XCTAssertTrue(window.firstResponder === editor, "對話輸入框保留焦點")
    }

    func testEndedWorkUsesMatchingStatusAndAnnouncementInListAndDetail() async throws {
        let f = try await BotWorkFixture()
        let endings: [(TaskRemovalReason?, String, String)] = [
            (.merged, "checkmark.circle", "已合併"), (.discarded, "stop.circle", "停止"),
            (.forgotten, "stop.circle", "停止"), (nil, "stop.circle", "停止"),
        ]
        let works = endings.enumerated().map { index, ending in
            BotWork(id: .init(), groupID: f.group.id, brief: .init(title: "模擬結束 \(index)", items: ["模擬"]),
                    createdAt: Date(), state: .finished, removalReason: ending.0)
        }
        f.center.updateWorks { $0.append(contentsOf: works) }
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        controller.showBotGroup(f.group.id)
        let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: window.contentView).first)
        for (index, pair) in zip(works, endings).enumerated() {
            let (work, ending) = pair
            let (_, symbol, spoken) = ending
            let row = try botButton(work.brief.title, in: panel)
            let listBadges = botViews(StatusBadge.self, in: panel)
            let listBadge = try XCTUnwrap(listBadges.reversed().dropFirst(index).first)
            XCTAssertEqual(listBadge.symbolName, symbol, work.brief.title)
            XCTAssertTrue(row.accessibilityLabel()?.contains(spoken) == true, work.brief.title)
            row.performClick(nil)
            let badges = botViews(StatusBadge.self, in: panel)
            XCTAssertEqual(badges.first?.symbolName, symbol, work.brief.title)
            XCTAssertEqual(badges.last?.symbolName, symbol, work.brief.title)
            XCTAssertEqual(badges.last?.indicator?.spokenName, spoken, work.brief.title)
            try botButton("‹ 工作清單", in: panel).performClick(nil)
        }
    }

    func testStopNodeShowsAndAnnouncesItsOwnReason() async throws {
        let f = try await BotWorkFixture()
        let controller = try groupWindow(f)
        let id = try f.plan(start: false)
        let window = try XCTUnwrap(controller.window)
        controller.showBotGroup(f.group.id)
        let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: window.contentView).first)
        try botButton(BotWorkTestSupport.brief.title, in: panel).performClick(nil)
        try botButton("派工", in: panel).performClick(nil)
        let developer = try await f.runner(0)
        let reason = "模擬開發中斷原因"
        developer.finish(.failed(reason))
        try await f.waitForState(.needsAttention, id)
        let timeline = try XCTUnwrap(botViews(BotWorkTimelineView.self, in: panel).first)
        let stop = try XCTUnwrap(botViews(NSTextField.self, in: timeline).first { $0.stringValue == "停下" })
        let details = botViews(NSTextField.self, in: stop.superview?.superview).map(\.stringValue)
        XCTAssertTrue(details.contains { $0.contains(reason) }, "停下保留自己的原因")
        XCTAssertTrue(stop.accessibilityLabel()?.contains(reason) == true, "節點語音包含小字")
    }
}

extension BotWorkPanelTests {
    func testReturningToLongWorkListScrollsOnlyToRestoredFocus() async throws {
        let f = try await BotWorkFixture()
        let works = (1...30).map { sampleWork("模擬工作 \($0)", state: .planned, in: f.group) }
        f.center.updateWorks { $0.append(contentsOf: works.reversed()) }
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        controller.showBotGroup(f.group.id)
        let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: window.contentView).first)
        let clip = panel.scroll.contentView

        func assertVisibleFocus(_ work: BotWork) throws {
            let row = try botButton(work.brief.title, in: panel)
            XCTAssertTrue(window.firstResponder === row)
            let content = try XCTUnwrap(row.superview)
            XCTAssertTrue(clip.bounds.insetBy(dx: -1, dy: -1).contains(content.convert(content.bounds, to: clip)), work.brief.title)
        }

        for index in [14, 29] {
            try botButton(works[index].brief.title, in: panel).performClick(nil)
            let back = try botButton("‹ 工作清單", in: panel)
            XCTAssertTrue(window.makeFirstResponder(back))
            if index == 14 { back.performClick(nil) } else { controller.cancelOperation(nil) }
            try assertVisibleFocus(works[index])
        }

        let last = try botButton(works[29].brief.title, in: panel)
        last.scrollToVisible(last.bounds)
        XCTAssertTrue(window.makeFirstResponder(last))
        f.center.updateWorks { $0.removeAll { $0.id == works[29].id } }
        try assertVisibleFocus(works[0])

        clip.scroll(to: NSPoint(x: 0, y: 420))
        f.center.updateWorks { $0[0].reason = "背景更新保留面板焦點" }
        XCTAssertEqual(clip.bounds.minY, 420, accuracy: 1)
        XCTAssertTrue(window.firstResponder === (try botButton(works[0].brief.title, in: panel)))

        let editor = try XCTUnwrap(controller.botChat).composer
        XCTAssertTrue(window.makeFirstResponder(editor))
        f.center.updateWorks { $0[0].reason = "背景更新" }
        XCTAssertEqual(clip.bounds.minY, 420, accuracy: 1)
        XCTAssertTrue(window.firstResponder === editor)
    }
}
