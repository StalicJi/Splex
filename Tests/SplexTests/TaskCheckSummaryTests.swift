import XCTest
@testable import Splex

@MainActor
final class TaskCheckSummaryTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_792_000_000)

    private func step(_ name: String, _ state: TaskCheckStep.StepState, duration: TimeInterval? = nil) -> TaskCheckStep {
        TaskCheckStep(checkID: CheckID(), name: name, command: "true", state: state, duration: duration)
    }

    private func status(
        _ phase: TaskCheckStatus.Phase, stale: Bool = false, steps: [TaskCheckStep] = [],
        finished: Date? = nil, behind: TaskID? = nil, reason: TaskCheckStatus.IncompleteReason? = nil
    ) -> TaskCheckStatus {
        TaskCheckStatus(
            phase: phase, isStale: stale, modifiedPaths: [], steps: steps, startedAt: start, finishedAt: finished,
            queuedBehind: behind, incompleteReason: reason)
    }

    private func make(_ status: TaskCheckStatus, autoRun: Bool = true, now: Date? = nil) -> TaskCheckSummary? {
        TaskCheckSummary.make(
            status, taskNamed: { _ in "修登入" }, autoRun: autoRun, now: now ?? start.addingTimeInterval(65))
    }

    private func hourMinute(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    func testNoneAndNeverRunProduceNothing() {
        XCTAssertNil(make(status(.none)))
        XCTAssertNil(make(status(.neverRun)))
    }

    func testQueuedBehindAnotherTask() {
        let summary = make(status(.queued, behind: TaskID()))
        XCTAssertEqual(summary?.category, .running)
        XCTAssertEqual(summary?.symbolName, "hourglass")
        XCTAssertEqual(summary?.text, "檢查排隊")
        XCTAssertEqual(summary?.tooltip, "同一個 repository 正在檢查 修登入")
        XCTAssertEqual(summary?.showsInSidebar, true)
    }

    func testQueuedWithoutBlockerOrName() {
        XCTAssertEqual(make(status(.queued))?.tooltip, "即將開始檢查")
        let unnamed = TaskCheckSummary.make(
            status(.queued, behind: TaskID()), taskNamed: { _ in nil }, autoRun: true, now: start)
        XCTAssertEqual(unnamed?.tooltip, "即將開始檢查")
    }

    func testRunningShowsStepAndElapsed() {
        let steps = [step("Build", .passed), step("測試", .running)]
        let summary = make(status(.running(step: 1, of: 2), steps: steps))
        XCTAssertEqual(summary?.category, .running)
        XCTAssertEqual(summary?.symbolName, "hourglass")
        XCTAssertEqual(summary?.text, "檢查中 2/2")
        XCTAssertEqual(summary?.tooltip, "正在執行 測試（2/2）· 1:05")
    }

    /// Sidebar 不顯示經過時間：tooltip 每秒都變會讓 Sidebar 每次輪詢都重載清單。
    func testRunningWithoutElapsedForSidebar() {
        let steps = [step("Build", .passed), step("測試", .running)]
        let summary = TaskCheckSummary.make(
            status(.running(step: 1, of: 2), steps: steps), taskNamed: { _ in nil }, autoRun: true,
            now: start.addingTimeInterval(65), includesElapsed: false)
        XCTAssertEqual(summary?.text, "檢查中 2/2")
        XCTAssertEqual(summary?.tooltip, "正在執行 測試（2/2）")
    }

    func testPassed() {
        let finished = start.addingTimeInterval(125)
        let steps = [step("Build", .passed), step("Test", .passed)]
        let summary = make(status(.passed, steps: steps, finished: finished))
        XCTAssertEqual(summary?.category, .passed)
        XCTAssertEqual(summary?.symbolName, "checkmark.circle")
        XCTAssertEqual(summary?.text, "檢查通過")
        XCTAssertEqual(summary?.tooltip, "Build、Test 都通過（共 2:05）· \(hourMinute(finished))")
        XCTAssertEqual(summary?.showsInSidebar, true)
    }

    func testFailedWithExitCode() {
        let steps = [step("Build", .passed), step("測試", .failed(exitCode: 2)), step("Lint", .skipped)]
        let summary = make(status(.failed(step: 1), steps: steps))
        XCTAssertEqual(summary?.category, .failed)
        XCTAssertEqual(summary?.symbolName, "xmark.circle.fill")
        XCTAssertEqual(summary?.text, "測試失敗")
        XCTAssertEqual(summary?.tooltip, "第 2/3 項，結束碼 2")
    }

    func testFailedByTimeout() {
        let steps = [step("測試", .timedOut, duration: 900)]
        let summary = make(status(.failed(step: 0), steps: steps))
        XCTAssertEqual(summary?.tooltip, "逾時（15 分鐘）")
    }

    func testCouldNotStart() {
        let summary = make(status(.couldNotStart("找不到 worktree")))
        XCTAssertEqual(summary?.category, .failed)
        XCTAssertEqual(summary?.symbolName, "xmark.circle.fill")
        XCTAssertEqual(summary?.text, "檢查無法開始")
        XCTAssertEqual(summary?.tooltip, "無法開始：找不到 worktree")
    }

    /// spec 8.2：tooltip 分成「已停止」或「App 結束時中斷」，再接重跑說明。
    func testIncompleteWithAutoRun() {
        let summary = make(status(.incomplete, reason: .stopped), autoRun: true)
        XCTAssertEqual(summary?.category, .incomplete)
        XCTAssertEqual(summary?.symbolName, "minus.circle")
        XCTAssertEqual(summary?.text, "檢查未完成")
        XCTAssertEqual(summary?.tooltip, "已停止；下次回答完成會重跑")
        XCTAssertEqual(summary?.showsInSidebar, false)
        XCTAssertEqual(make(status(.incomplete, reason: .interrupted), autoRun: true)?.tooltip, "App 結束時中斷；下次回答完成會重跑")
    }

    func testIncompleteWithoutAutoRun() {
        XCTAssertEqual(make(status(.incomplete, reason: .stopped), autoRun: false)?.tooltip, "已停止；從 任務 › 執行檢查 重跑")
        XCTAssertEqual(
            make(status(.incomplete, reason: .interrupted), autoRun: false)?.tooltip, "App 結束時中斷；從 任務 › 執行檢查 重跑")
    }

    func testStaleSuffixAndGray() {
        let finished = start.addingTimeInterval(30)
        let steps = [step("測試", .passed)]
        let summary = make(status(.passed, stale: true, steps: steps, finished: finished))
        XCTAssertEqual(summary?.text, "檢查通過（過期）")
        XCTAssertEqual(summary?.isStale, true)
        XCTAssertEqual(summary?.showsInSidebar, false)
        XCTAssertTrue(summary?.tooltip.contains("\(hourMinute(finished)) 之後又有變更") == true)

        let failed = make(status(.failed(step: 0), stale: true, steps: [step("測試", .failed(exitCode: 1))]))
        XCTAssertEqual(failed?.text, "測試失敗（過期）")
    }

    func testStaleIsIgnoredForRunningAndIncomplete() {
        XCTAssertEqual(make(status(.queued, stale: true))?.isStale, false)
        XCTAssertEqual(make(status(.incomplete, stale: true))?.text, "檢查未完成")
    }

    func testLongNameIsTruncatedMiddle() {
        let name = "integration-tests-with-long-name"
        let summary = make(status(.failed(step: 0), steps: [step(name, .failed(exitCode: 1))]))
        XCTAssertEqual(summary?.text, "integr…-name失敗")
        XCTAssertTrue(summary?.tooltip.contains(name) == true)
    }

    func testColorsFollowPaletteAndStaleIsGray() throws {
        let green = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
        let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        let gray = NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        let previous = StatusBadge.palette
        defer { StatusBadge.palette = previous }
        StatusBadge.palette = ANSIPalette(red: red, green: green, yellow: .yellow, brightBlack: gray)

        let passed = make(status(.passed, steps: [step("a", .passed)]))
        let failed = make(status(.failed(step: 0), steps: [step("a", .failed(exitCode: 1))]))
        let stale = make(status(.passed, stale: true, steps: [step("a", .passed)]))
        let queued = make(status(.queued))
        let aqua = try XCTUnwrap(NSAppearance(named: .aqua))
        XCTAssertNotEqual(passed?.color(in: aqua).resolvedSRGB, failed?.color(in: aqua).resolvedSRGB)
        XCTAssertEqual(stale?.color(in: aqua).resolvedSRGB, queued?.color(in: aqua).resolvedSRGB)
        XCTAssertNotEqual(stale?.color(in: aqua).resolvedSRGB, passed?.color(in: aqua).resolvedSRGB)
        XCTAssertNotNil(passed?.symbolImage())
    }

    func testColorDependsOnTheGivenAppearance() throws {
        let previous = StatusBadge.palette
        defer { StatusBadge.palette = previous }
        StatusBadge.palette = ANSIPalette(
            red: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), green: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1),
            yellow: .yellow, brightBlack: NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        let passed = try XCTUnwrap(make(status(.passed, steps: [step("a", .passed)])))
        let light = passed.color(in: try XCTUnwrap(NSAppearance(named: .aqua))).resolvedSRGB
        let dark = passed.color(in: try XCTUnwrap(NSAppearance(named: .darkAqua))).resolvedSRGB
        XCTAssertNotEqual(light, dark)
    }

    func testAccessibilityLabelAndSymbolDescription() throws {
        let finished = start.addingTimeInterval(30)
        let fresh = try XCTUnwrap(make(status(.passed, steps: [step("a", .passed)], finished: finished)))
        XCTAssertEqual(fresh.accessibilityLabel, "檢查通過")
        XCTAssertEqual(fresh.symbolImage().accessibilityDescription, "檢查通過")

        let stale = try XCTUnwrap(make(status(.passed, stale: true, steps: [step("a", .passed)], finished: finished)))
        XCTAssertEqual(stale.accessibilityLabel, "檢查通過（過期），\(hourMinute(finished)) 之後又有變更")
    }
}
