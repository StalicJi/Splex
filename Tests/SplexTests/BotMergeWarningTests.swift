import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotMergeWarningTests: XCTestCase {
    func testExistingReviewWarnsOnlyWhenApprovedContentChangedAndKeepsMergeEnabled() async throws {
        let f = try await BotWorkFixture()
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        let id = try f.plan(start: false)
        try XCTUnwrap(controller.botWork).start(id)
        let developer = try await f.runner(0)
        let task = try f.task(id)
        try f.write("sample.txt", "已審查\n", in: developer.request?.directory)
        try developer.develop()
        try await f.runner(1).review(.pass)
        try await f.waitForState(.awaitingDecision, id)
        f.workspaces.selectWorkspace(task.workspaceID)
        let head = try await f.run("rev-parse", "HEAD")
        for changed in [false, true] {
            if changed { try f.write("sample.txt", "審查後修改\n", in: developer.request?.directory) }
            controller.mergeSelectedTask(nil)
            try await f.wait { window.attachedSheet != nil }
            let sheet = try XCTUnwrap(window.attachedSheet)
            let labels = botViews(NSTextField.self, in: sheet.contentView).map(\.stringValue)
            XCTAssertEqual(labels.contains("審過之後內容又改了"), changed)
            XCTAssertTrue(try botButton("合併", in: sheet.contentView).isEnabled)
            try botButton("取消", in: sheet.contentView).performClick(nil)
            try await f.wait { window.attachedSheet == nil && !f.tasks.isBusy(task.id) }
            let actual = try await f.run("rev-parse", "HEAD")
            XCTAssertEqual(actual, head)
        }
    }

    func testMergeWaitsForTheBotBeforeShowingNeverApprovedWarningAndConflictNamesTheUser() async throws {
        let check = FakeTaskCheckRunner()
        check.finishesOnCancel = false
        let settings = ProjectCheckSettings(checks: [.init(id: CheckID(), name: "模擬檢查", command: "true")])
        let f = try await BotWorkFixture(settings: settings)
        let controller = try groupWindow(f, makeCheck: { check })
        defer { check.finish(.cancelled) }
        let window = try XCTUnwrap(controller.window)
        let work = try XCTUnwrap(controller.botWork)
        let id = try f.plan(start: false)
        try work.start(id)
        let developer = try await f.runner(0)
        let task = try f.task(id)
        try f.write("sample.txt", "工作修改\n", in: developer.request?.directory)
        f.workspaces.selectWorkspace(task.workspaceID)
        f.tasks.startReview(task.id)
        controller.taskChecks.toggleRun(task.id)
        try await f.wait { check.isRunning }
        controller.mergeSelectedTask(nil)
        try await f.wait { developer.stops == [false] }
        XCTAssertNil(window.attachedSheet)
        XCTAssertNil(f.tasks.stagedTaskCommit(task.id))
        XCTAssertTrue(check.cancelRequests.isEmpty)
        developer.finish(.stopped)
        try await f.wait { check.cancelRequests == [false] }
        XCTAssertNil(f.tasks.stagedTaskCommit(task.id))
        XCTAssertNil(window.attachedSheet)
        check.finish(.cancelled)
        try await f.wait { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertTrue(botViews(NSTextField.self, in: sheet.contentView).contains {
            $0.stringValue == "這件工作還沒有通過審查"
        })
        try botButton("取消", in: sheet.contentView).performClick(nil)
        try await f.wait { window.attachedSheet == nil && !f.tasks.isBusy(task.id) }
        try f.write("sample.txt", "主線修改\n")
        try await f.run("add", "sample.txt")
        try await f.run("commit", "-qm", "模擬主線修改")
        controller.mergeSelectedTask(nil)
        try await f.wait { window.attachedSheet != nil }
        let alert = botViews(NSTextField.self, in: window.attachedSheet?.contentView).map(\.stringValue)
        XCTAssertTrue(alert.contains { $0.contains("請在任務終端機 rebase") })
        XCTAssertFalse(alert.contains { $0.contains("請 codex") })
        XCTAssertEqual(TaskMergeSheet.botWarning(.unavailable), "無法確認內容是否跟審過的相同")
    }
}

extension BotMergeWarningTests {
    func testMissingReviewRecordWarnsThatContentCannotBeVerified() async throws {
        let f = try await BotWorkFixture()
        let id = try await f.tasks.createBotTask(repository: f.repository.path, name: "模擬孤立任務",
                                                  prompt: "模擬", botName: "主程")
        let task = try XCTUnwrap(f.tasks.task(id))
        try f.write("sample.txt", "沒有審查紀錄的內容\n", in: URL(fileURLWithPath: task.worktreePath))
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        f.workspaces.selectWorkspace(task.workspaceID)
        f.tasks.startReview(id)
        controller.mergeSelectedTask(nil)
        try await f.wait { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertTrue(botViews(NSTextField.self, in: sheet.contentView).contains {
            $0.stringValue == "無法確認內容是否跟審過的相同"
        })
        XCTAssertTrue(try botButton("合併", in: sheet.contentView).isEnabled)
        try botButton("取消", in: sheet.contentView).performClick(nil)
        try await f.wait { window.attachedSheet == nil && !f.tasks.isBusy(id) }
    }
}

extension BotMergeWarningTests {
    func testCompetingMergeSheetRollsBackBotAndOrdinaryTasksAndShowsInstruction() async throws {
        let first = try await BotWorkFixture()
        let firstID = try await first.tasks.createBotTask(repository: first.repository.path, name: "模擬先開始",
                                                          prompt: "模擬", botName: "主程")
        let firstTask = try XCTUnwrap(first.tasks.task(firstID))
        try first.write("sample.txt", "第一個暫存的合併\n", in: URL(fileURLWithPath: firstTask.worktreePath))
        let firstController = try groupWindow(first)
        let firstWindow = try XCTUnwrap(firstController.window)
        first.tasks.startReview(firstID)
        firstController.mergeTask(firstID)
        try await first.wait { firstWindow.attachedSheet != nil }
        let firstSheet = try XCTUnwrap(firstWindow.attachedSheet)

        for isBot in [true, false] {
            let f = try await BotWorkFixture()
            let id = try await f.tasks.createBotTask(repository: f.repository.path, name: "模擬第二件",
                                                     prompt: "模擬", botName: "主程")
            if !isBot { f.tasks.clearOrphanedBotNames(keeping: []) }
            let task = try XCTUnwrap(f.tasks.task(id))
            try f.write("sample.txt", "第二個暫存的合併\n", in: URL(fileURLWithPath: task.worktreePath))
            let controller = try groupWindow(f)
            let window = try XCTUnwrap(controller.window)
            f.tasks.startReview(id)
            let head = try await f.run("rev-parse", "HEAD")
            controller.mergeTask(id)
            try await f.wait { window.attachedSheet != nil || f.tasks.stagedTaskCommit(id) != nil }
            let notified = await botEventually { window.attachedSheet != nil }
            XCTAssertTrue(notified, "應提示先處理另一個合併視窗")
            if let notice = window.attachedSheet {
                XCTAssertTrue(botViews(NSTextField.self, in: notice.contentView).contains {
                    $0.stringValue.contains("請先處理另一個合併視窗")
                })
                window.endSheet(notice)
            }
            XCTAssertFalse(f.tasks.isBusy(id))
            XCTAssertNil(f.tasks.stagedTaskCommit(id))
            XCTAssertEqual(f.tasks.task(id)?.state, .reviewing)
            let staged = try await f.run("diff", "--cached", "--name-only")
            let main = try await f.run("rev-parse", "HEAD")
            XCTAssertEqual(staged, "")
            XCTAssertEqual(main, head)
            if f.tasks.isBusy(id) { try await f.tasks.cancelMerge(id) }
        }

        XCTAssertTrue(firstWindow.attachedSheet === firstSheet)
        XCTAssertNotNil(first.tasks.stagedTaskCommit(firstID))
        try botButton("取消", in: firstSheet.contentView).performClick(nil)
        try await first.wait { firstWindow.attachedSheet == nil && !first.tasks.isBusy(firstID) }
    }
}

extension BotMergeWarningTests {
    func testOpenDetailRestoresActionsAndScrollAfterMergeCancellationOrFailure() async throws {
        enum Outcome: String, CaseIterable { case cancel, rejected, conflict }
        let actions: Set<String> = ["開啟審閱", "繼續…"]
        let hookMessage = "SPLEX_TEST_MERGE_REJECTED"
        for outcome in Outcome.allCases {
            let f = try await BotWorkFixture()
            let controller = try groupWindow(f)
            let window = try XCTUnwrap(controller.window)
            let id = try await f.approve(in: controller, extraFiles: 20)
            let task = try f.task(id)
            controller.showBotGroup(f.group.id)
            let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: window.contentView).first)
            try botButton(BotWorkTestSupport.brief.title, in: panel).performClick(nil)
            func visibleActions() -> Set<String> {
                Set(botViews(NSButton.self, in: panel).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.title))
                    .intersection(actions)
            }
            XCTAssertEqual(visibleActions(), actions, outcome.rawValue)
            window.contentView?.layoutSubtreeIfNeeded()
            let clip = panel.scroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: 32))
            panel.scroll.reflectScrolledClipView(clip)
            let scrollY = clip.bounds.minY
            XCTAssertGreaterThan(scrollY, 0, outcome.rawValue)

            switch outcome {
            case .cancel: break
            case .rejected:
                let hooks = f.repository.appendingPathComponent(".git/hooks")
                try f.write("pre-commit", """
                    #!/bin/sh
                    [ "$(git symbolic-ref --short HEAD)" = main ] || exit 0
                    echo \(hookMessage) >&2
                    exit 1
                    """, in: hooks)
                try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                      ofItemAtPath: hooks.appendingPathComponent("pre-commit").path)
                try await f.run("config", "core.hooksPath", hooks.path)
            case .conflict:
                try f.write("sample.txt", "主線修改\n")
                try await f.run("add", "sample.txt")
                try await f.run("commit", "-qm", "模擬主線修改")
            }
            let head = try await f.run("rev-parse", "HEAD")
            controller.mergeSelectedTask(nil)
            try await f.wait { window.attachedSheet != nil }
            let sheet = try XCTUnwrap(window.attachedSheet)
            if outcome != .conflict {
                XCTAssertTrue(f.tasks.isBusy(task.id), outcome.rawValue)
                XCTAssertTrue(visibleActions().isEmpty, outcome.rawValue)
                XCTAssertEqual(clip.bounds.minY, scrollY, accuracy: 1, outcome.rawValue)
                try botButton(outcome == .cancel ? "取消" : "合併", in: sheet.contentView).performClick(nil)
            }
            if outcome == .cancel {
                try await f.wait { window.attachedSheet == nil && !f.tasks.isBusy(task.id) }
            } else {
                let expected = outcome == .conflict ? "和 main 有衝突，已還原合併" : "合併沒有完成，已還原"
                try await f.wait {
                    let texts = self.botViews(NSTextField.self, in: window.attachedSheet?.contentView).map(\.stringValue)
                    return texts.contains(expected) && (outcome == .conflict || texts.contains { $0.contains(hookMessage) })
                }
                XCTAssertFalse(f.tasks.isBusy(task.id), outcome.rawValue)
            }
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(visibleActions(), actions, outcome.rawValue)
            XCTAssertEqual(panel.selectedWork, id, outcome.rawValue)
            XCTAssertEqual(clip.bounds.minY, scrollY, accuracy: 1, outcome.rawValue)
            let main = try await f.run("rev-parse", "HEAD")
            let staged = try await f.run("diff", "--cached", "--name-only")
            XCTAssertEqual(main, head, outcome.rawValue)
            XCTAssertEqual(staged, "", outcome.rawValue)
            if let alert = window.attachedSheet { window.endSheet(alert) }
        }
    }
}
