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
        for phrase in ["派工內容", work.brief.items[0], "退回紀錄（1 次）", "測試結果", "第 1 輪", "第 2 輪",
                       "檢查結果不適用", "沿用上一輪", "第 3 輪", "沒有設定", "未開啟自動檢查",
                       "無法開始檢查", "檢查已停止", "逾時", "尚未執行檢查", "差異", "+4  −2", "任務已不在"] {
            XCTAssertTrue(labels.contains { $0.contains(phrase) }, phrase)
        }
        try botButton("展開輸出", in: panel).performClick(nil)
        XCTAssertTrue(botViews(NSTextField.self, in: panel).contains { $0.stringValue == "模擬失敗輸出" })
        let clip = panel.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 120))
        fixture.center.updateWorks { works in
            let index = works.firstIndex { $0.id == work.id }!
            works[index].reason = "背景更新了工作紀錄"
        }
        XCTAssertEqual(panel.selectedWork, work.id)
        XCTAssertEqual(clip.bounds.minY, 120, accuracy: 1)
        XCTAssertTrue(botViews(NSTextField.self, in: panel).contains { $0.stringValue == "模擬失敗輸出" })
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
    var first = BotWorkTestSupport.round()
    first.verdict = .returnForChanges
    first.reason = String(repeating: "這是模擬退回理由，請補上零值和空白輸入的測試。", count: 9)
    let step = TaskCheckStep(checkID: CheckID(), name: "模擬單元測試", command: "exit 1",
                             state: .failed(exitCode: 1), duration: 2, outputTail: "模擬失敗輸出")
    let failed = TaskCheckRun(startFingerprint: nil, endFingerprint: nil, startedAt: Date(),
                              finishedAt: Date(), steps: [step], outcome: .failed(step: 0))
    first.check = .finished(failed)
    var reused = BotWorkRound(startedAt: Date(), check: first.check, checkApplies: false)
    reused.changes = (1...30).map { BotReviewFile(path: "Sources/模擬資料/DelayField\($0).swift", insertions: 4, deletions: 2) }
    var approved = BotWork(id: BotWorkID(), groupID: f.group.id, brief: BotWorkTestSupport.brief, createdAt: Date(),
                           taskID: TaskID(), base: .init(branch: "main", commit: String(repeating: "a", count: 40),
                                                        hasUncommittedChanges: false),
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
        sampleWork("已合併的工作", state: .finished, in: f.group),
        sampleWork("已丟棄的工作", state: .finished, in: f.group),
    ]) }
    return approved
}

private func sampleWork(_ title: String, state: BotWork.State, in group: BotGroup) -> BotWork {
    BotWork(id: BotWorkID(), groupID: group.id, brief: .init(title: title, items: ["模擬內容"]),
            createdAt: Date(), state: state)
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
