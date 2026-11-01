import AppKit
import XCTest
@testable import Splex

/// 審閱畫面的簡報面板（spec 8.4）：三個區段、驗收條件、檢查步驟與失敗展開、執行／停止與「完整輸出…」。
/// 面板單獨建立，狀態用固定的 `TaskCheckStatus`，不經過 coordinator。
@MainActor
final class TaskBriefPanelTests: XCTestCase {
    private func makeTask(criteria: [String] = [], confirmed: Set<Int> = []) -> TaskModel {
        var task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: "/work/app.worktrees/fix-login", workspaceID: WorkspaceID(), state: .reviewing,
            createdAt: Date())
        task.acceptanceCriteria = criteria
        task.confirmedCriteria = confirmed
        return task
    }

    private func step(
        _ name: String, _ state: TaskCheckStep.StepState, command: String = "make", duration: TimeInterval? = nil,
        tail: String = ""
    ) -> TaskCheckStep {
        TaskCheckStep(
            checkID: CheckID(), name: name, command: command, state: state, duration: duration, outputTail: tail)
    }

    private func status(
        _ phase: TaskCheckStatus.Phase, steps: [TaskCheckStep] = [], modifiedPaths: [String] = [],
        isStale: Bool = false, reason: TaskCheckStatus.IncompleteReason? = nil
    ) -> TaskCheckStatus {
        let startedAt = Date(timeIntervalSince1970: 1_792_000_000)
        return TaskCheckStatus(
            phase: phase, isStale: isStale, modifiedPaths: modifiedPaths, steps: steps, startedAt: startedAt,
            finishedAt: startedAt.addingTimeInterval(30), incompleteReason: reason)
    }

    private var failedStatus: TaskCheckStatus {
        status(.failed(step: 1), steps: [
            step("建置", .passed, duration: 12),
            step("測試", .failed(exitCode: 1), command: "make test", duration: 5, tail: "FAIL: LoginTests"),
            step("Lint", .skipped),
        ])
    }

    private func makePanel(
        task: TaskModel? = nil, status: TaskCheckStatus? = nil, attachesFailure: Bool = true, hasChecks: Bool = true
    ) -> TaskBriefPanel {
        let panel = TaskBriefPanel()
        panel.update(
            task: task ?? makeTask(), status: status ?? failedStatus, attachesFailure: attachesFailure,
            hasChecks: hasChecks)
        return panel
    }

    // MARK: - 區段

    func testNoTitleAndThreeSections() {
        let panel = makePanel(task: makeTask(criteria: ["可以登入", "錯誤密碼有提示"]))

        XCTAssertEqual(sectionTitles(in: panel), ["任務描述", "驗收條件", "檢查"])
        XCTAssertTrue(texts(in: panel).contains("把登入修好"), "任務描述是原文")
        XCTAssertFalse(texts(in: panel).contains { $0 == "簡報" || $0 == "任務簡報" }, "面板沒有標題")
    }

    func testCriteriaHiddenWhenEmpty() throws {
        XCTAssertEqual(sectionTitles(in: makePanel()), ["任務描述", "檢查"])

        let panel = makePanel(task: makeTask(criteria: ["可以登入", "錯誤密碼有提示"], confirmed: [1]))
        var toggled: [Int] = []
        panel.onToggleCriterion = { toggled.append($0) }
        XCTAssertTrue(texts(in: panel).contains("1/2"), "驗收條件右側 k/N：\(texts(in: panel))")
        let first = try checkbox(labeled: "可以登入", in: panel)
        let second = try checkbox(labeled: "錯誤密碼有提示", in: panel)
        XCTAssertEqual(first.state, .off)
        XCTAssertEqual(second.state, .on)

        first.performClick(nil)
        XCTAssertEqual(toggled, [0])
    }

    // MARK: - 檢查步驟

    func testFailedStepExpandedWithAttachCheckbox() throws {
        let panel = makePanel(attachesFailure: true)
        var attaches: [Bool] = []
        panel.onSetAttachesFailure = { attaches.append($0) }

        let texts = texts(in: panel)
        XCTAssertTrue(texts.contains("1/3 通過"), "檢查區右側摘要：\(texts)")
        XCTAssertTrue(texts.contains("make test"), "失敗步驟預設展開，顯示指令")
        XCTAssertTrue(texts.contains("結束碼 1"), "\(texts)")
        XCTAssertTrue(outputs(in: panel).contains("FAIL: LoginTests"), "輸出尾段")
        XCTAssertFalse(texts.contains("make"), "通過的步驟不展開")

        let attach = try button("貼到 claude 時附上這段", in: panel)
        XCTAssertEqual(attach.state, .on)
        attach.performClick(nil)
        XCTAssertEqual(attaches, [false])

        let detached = makePanel(attachesFailure: false)
        XCTAssertEqual(try button("貼到 claude 時附上這段", in: detached).state, .off)
    }

    func testFailedStepCanCollapse() throws {
        let panel = makePanel()
        let disclosure = try XCTUnwrap(
            descendants(of: NSButton.self, in: panel).first { $0.bezelStyle == .disclosure && !$0.isHiddenOrHasHiddenAncestor },
            "失敗步驟有展開按鈕")
        XCTAssertEqual(disclosure.state, .on, "預設展開")
        disclosure.performClick(nil)
        XCTAssertFalse(texts(in: panel).contains("make test"), "收起後不顯示指令")
    }

    func testTimedOutStepShowsTimeout() {
        let panel = makePanel(status: status(.failed(step: 0), steps: [
            step("測試", .timedOut, command: "make test", duration: 900),
        ]))
        XCTAssertTrue(texts(in: panel).contains("逾時（15 分鐘）"), "\(texts(in: panel))")
    }

    func testSignalExitShowsSignalName() {
        let panel = makePanel(status: status(.failed(step: 0), steps: [
            step("測試", .failed(exitCode: 137), command: "make test", duration: 3),
        ]))
        XCTAssertTrue(texts(in: panel).contains { $0.contains("SIGKILL") }, "\(texts(in: panel))")
    }

    func testSkippedAndPendingRows() throws {
        let panel = makePanel(status: status(.running(step: 1, of: 3), steps: [
            step("建置", .passed, duration: 12),
            step("測試", .running),
            step("Lint", .pending),
        ]))
        let pendingName = try label("Lint", in: panel)
        XCTAssertEqual(pendingName.textColor, .secondaryLabelColor, "pending 名稱轉灰（Legible Text Rule：不用 tertiary）")
        XCTAssertEqual(try label("建置", in: panel).textColor, .labelColor)
        XCTAssertTrue(texts(in: panel).contains("12 秒"), "耗時沿用 Inspector 子代理的寫法")

        XCTAssertTrue(texts(in: makePanel()).contains("略過"), "skipped 寫略過")

        // 使用者停止時，被打斷的那一步（第一個 pending）右側寫「已停止」；其餘 pending 留白。
        let stoppedSteps = [step("建置", .passed, duration: 12), step("測試", .pending, duration: 3), step("Lint", .pending)]
        let stopped = makePanel(status: status(.incomplete, steps: stoppedSteps, reason: .stopped))
        XCTAssertEqual(texts(in: stopped).filter { $0 == "已停止" }.count, 1, "\(texts(in: stopped))")
        XCTAssertEqual(try label("測試", in: stopped).textColor, .labelColor)
        XCTAssertEqual(try label("Lint", in: stopped).textColor, .secondaryLabelColor)

        // 讀狀態的原因，不靠耗時或尾段推測：剛開始就被停止、沒有耗時與輸出的那一步也寫「已停止」。
        let stoppedEarly = makePanel(status: status(.incomplete, steps: [
            step("建置", .passed, duration: 12), step("測試", .pending), step("Lint", .pending),
        ], reason: .stopped))
        XCTAssertEqual(texts(in: stoppedEarly).filter { $0 == "已停止" }.count, 1, "\(texts(in: stoppedEarly))")

        // App 結束時中斷不是使用者停止，不寫「已停止」。
        let interrupted = makePanel(status: status(.incomplete, steps: stoppedSteps, reason: .interrupted))
        XCTAssertFalse(texts(in: interrupted).contains("已停止"), "\(texts(in: interrupted))")
    }

    func testExitCode127Hint() {
        let hint = "找不到指令，請確認 PATH 或檢查設定"
        let missing = makePanel(status: status(.failed(step: 0), steps: [
            step("測試", .failed(exitCode: 127), command: "mak test", duration: 1),
        ]))
        XCTAssertTrue(texts(in: missing).contains(hint))
        XCTAssertFalse(texts(in: makePanel()).contains(hint), "其他結束碼不顯示")
    }

    func testModifiedPathsListedUpToFive() {
        let paths = (1...7).map { "Sources/File\($0).swift" }
        let panel = makePanel(status: status(.passed, steps: [step("建置", .passed, duration: 3)], modifiedPaths: paths))
        let texts = texts(in: panel)
        for path in paths.prefix(5) { XCTAssertTrue(texts.contains(path), path) }
        XCTAssertFalse(texts.contains(paths[5]), "最多列 5 個")
        XCTAssertTrue(texts.contains("等 2 個"), "\(texts)")
        XCTAssertTrue(texts.contains("合併時會一起帶入；不需要的話加進 .gitignore"))

        let clean = makePanel(status: status(.passed, steps: [step("建置", .passed, duration: 3)]))
        XCTAssertFalse(self.texts(in: clean).contains("合併時會一起帶入；不需要的話加進 .gitignore"))
    }

    func testNoChecksShowsEditButtonOnly() throws {
        let panel = makePanel(status: status(.none), hasChecks: false)
        var edits = 0
        panel.onEditChecks = { edits += 1 }

        XCTAssertEqual(sectionTitles(in: panel), ["任務描述", "檢查"])
        XCTAssertFalse(descendants(of: NSButton.self, in: panel).contains { $0.title == "執行檢查" }, "沒有檢查時沒有執行按鈕")
        try button("編輯檢查…", in: panel).performClick(nil)
        XCTAssertEqual(edits, 1)
    }

    func testRunButtonTitleFollowsStatus() throws {
        let running = makePanel(status: status(.running(step: 0, of: 2), steps: [
            step("建置", .running), step("測試", .pending),
        ]))
        var toggles = 0
        running.onToggleRun = { toggles += 1 }
        try button("停止檢查", in: running).performClick(nil)
        XCTAssertEqual(toggles, 1)
        XCTAssertTrue(texts(in: running).contains("檢查中"))

        XCTAssertNoThrow(try button("停止檢查", in: makePanel(status: status(.queued))))
        XCTAssertNoThrow(try button("執行檢查", in: makePanel()))
        XCTAssertNoThrow(try button("執行檢查", in: makePanel(status: status(.neverRun))))

        let stale = makePanel(status: status(.passed, steps: [step("建置", .passed, duration: 3)], isStale: true))
        XCTAssertTrue(texts(in: stale).contains("1/1 通過（過期）"), "\(texts(in: stale))")
    }

    func testFullOutputDisabledWithoutLog() throws {
        let panel = makePanel()
        let withoutLog = try button("完整輸出…", in: panel)
        XCTAssertFalse(withoutLog.isEnabled)
        XCTAssertEqual(withoutLog.toolTip, "沒有這一步的完整輸出（log 寫不進去或已清除）")

        let logURL = URL(fileURLWithPath: "/tmp/1-check.log")
        let withLog = TaskBriefPanel()
        withLog.logURLForStep = { $0 == 1 ? logURL : nil }
        var opened: [URL] = []
        withLog.onShowFullOutput = { opened.append($0) }
        withLog.update(task: makeTask(), status: failedStatus, attachesFailure: true, hasChecks: true)
        let button = try button("完整輸出…", in: withLog)
        XCTAssertTrue(button.isEnabled)
        button.performClick(nil)
        XCTAssertEqual(opened, [logURL])
    }

    func testFontsAreTypography() {
        let panel = makePanel(
            task: makeTask(criteria: ["可以登入"]),
            status: status(.failed(step: 1), steps: failedStatus.steps, modifiedPaths: ["a.swift"]))
        let fields = descendants(of: NSTextField.self, in: panel)
        XCTAssertFalse(fields.isEmpty)
        for field in fields {
            let size = field.font?.pointSize ?? 0
            XCTAssertTrue(size == 12 || size == 11, "「\(field.stringValue)」字級 \(size)")
        }
        for button in descendants(of: NSButton.self, in: panel) {
            if !button.title.isEmpty {
                XCTAssertEqual(button.font?.pointSize, 12, "「\(button.title)」")
            }
            XCTAssertFalse((button.accessibilityLabel() ?? button.title).isEmpty, "按鈕要有 accessibility label")
        }
        for textView in descendants(of: NSTextView.self, in: panel) {
            XCTAssertEqual(textView.font, Typography.data, "輸出尾段用 Data 字型")
        }
    }

    // MARK: - 修正第 1 輪：不重建、焦點、當掉後的紀錄、驗收條件文字

    func testQueuedUpdateKeepsOutputView() throws {
        let queued = status(.queued, steps: failedStatus.steps)
        let task = makeTask()
        let panel = makePanel(task: task, status: queued)
        let output = try XCTUnwrap(descendants(of: NSTextView.self, in: panel).first, "排隊時上次的失敗仍展開")

        panel.update(task: task, status: queued, attachesFailure: true, hasChecks: true)

        XCTAssertTrue(descendants(of: NSTextView.self, in: panel).first === output, "內容沒變時不換掉輸出")
    }

    func testRunningUpdateOnlyChangesElapsedInPlace() throws {
        let startedAt = Date(timeIntervalSince1970: 1_792_000_000)
        let running = TaskCheckStatus(
            phase: .running(step: 1, of: 2), isStale: false, modifiedPaths: [],
            steps: [step("建置", .passed, duration: 10), step("測試", .running)], startedAt: startedAt, finishedAt: nil)
        let task = makeTask()
        let panel = TaskBriefPanel()
        var now = startedAt.addingTimeInterval(15)
        panel.now = { now }
        panel.update(task: task, status: running, attachesFailure: false, hasChecks: true)
        let elapsed = try label("5 秒", in: panel)
        let stop = try button("停止檢查", in: panel)

        now = startedAt.addingTimeInterval(22)
        panel.update(task: task, status: running, attachesFailure: false, hasChecks: true)

        XCTAssertEqual(elapsed.stringValue, "12 秒", "經過時間原地更新")
        XCTAssertTrue(try label("12 秒", in: panel) === elapsed)
        XCTAssertTrue(try button("停止檢查", in: panel) === stop, "按鈕沒被換掉，焦點才不會被踢走")
    }

    func testRebuildRestoresFocus() throws {
        let task = makeTask(criteria: ["可以登入"])
        let panel = makePanel(task: task, attachesFailure: true)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: TaskBriefPanel.width, height: 800), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.contentView = panel
        let output = try XCTUnwrap(descendants(of: NSTextView.self, in: panel).first)
        XCTAssertTrue(window.makeFirstResponder(output))

        // 附上旗標變了要重建；輸出沿用同一個實例，焦點也還原。
        panel.update(task: task, status: failedStatus, attachesFailure: false, hasChecks: true)
        XCTAssertTrue(descendants(of: NSTextView.self, in: panel).first === output, "重建時沿用輸出")
        XCTAssertTrue(window.firstResponder === output, "重建後焦點還原到輸出")

        // 勾選框能不能當 first responder 取決於「鍵盤完整操作」設定；不能時明確標成略過，不靜默通過。
        let checkbox = try checkbox(labeled: "可以登入", in: panel)
        guard window.makeFirstResponder(checkbox) else {
            throw XCTSkip("勾選框無法取得焦點（系統沒開「鍵盤完整操作」），略過重建後的勾選框焦點檢查")
        }
        var confirmed = task
        confirmed.confirmedCriteria = [0]
        panel.update(task: confirmed, status: failedStatus, attachesFailure: false, hasChecks: true)
        let rebuilt = try self.checkbox(labeled: "可以登入", in: panel)
        XCTAssertEqual(rebuilt.state, .on)
        XCTAssertTrue(window.firstResponder === rebuilt, "重建後焦點回到同一條驗收條件")
    }

    /// 接進審閱畫面 Tab 循環的控制項依視覺順序：驗收條件勾選框、「執行檢查」、展開鈕、輸出尾段、附上勾選框、
    /// 「完整輸出…」；說明文字與任務描述不在其中。不靠 Full Keyboard Access，按鈕也列得出來。
    /// 面板重建後列出的是新的那一批控制項。
    func testKeyViewsFollowVisualOrder() {
        let panel = makePanel(task: makeTask(criteria: ["可以登入"]))

        let names = panel.keyViews.map { view -> String in
            if let button = view as? NSButton {
                return button.title.isEmpty ? (button.accessibilityLabel() ?? "") : button.title
            }
            return (view as? NSTextView)?.string ?? "\(type(of: view))"
        }
        XCTAssertEqual(names, ["可以登入", "執行檢查", "測試 的輸出", "FAIL: LoginTests", "貼到 claude 時附上這段", "完整輸出…"])

        panel.update(task: makeTask(), status: failedStatus, attachesFailure: true, hasChecks: false)
        XCTAssertEqual(panel.keyViews.compactMap { ($0 as? NSButton)?.title }, ["編輯檢查…"], "重建後換成新的控制項")
    }

    /// App 當掉時紀錄停在 outcome `.running`、步驟 `.running`，phase 是 `.incomplete`：不能顯示成還在跑。
    func testRunningStepOutsideRunningPhaseIsNotInProgress() throws {
        let crashed = makePanel(status: status(.incomplete, steps: [
            step("建置", .passed, duration: 12),
            step("測試", .running, tail: "half way"),
            step("Lint", .running),
        ], reason: .interrupted))
        let texts = texts(in: crashed)
        XCTAssertFalse(texts.contains("已停止"), "App 當掉算中斷，不是使用者停止：\(texts)")
        XCTAssertEqual(try label("Lint", in: crashed).textColor, .secondaryLabelColor, "其餘比照 pending")
        XCTAssertEqual(texts.filter { $0.hasSuffix("秒") || $0.hasSuffix("分") }, ["12 秒"], "只有結束的步驟有耗時，不累加")
        XCTAssertEqual(descendants(of: NSImageView.self, in: crashed).filter { $0.image != nil }.count, 1, "只有通過那一步有符號")
    }

    func testCriterionTextTogglesAndIsReadOnce() throws {
        let panel = makePanel(task: makeTask(criteria: ["可以登入"]))
        var toggled: [Int] = []
        panel.onToggleCriterion = { toggled.append($0) }
        let text = try label("可以登入", in: panel)
        XCTAssertFalse(text.isSelectable, "點文字是勾選，不是選取文字")
        XCTAssertFalse(text.isAccessibilityElement(), "VoiceOver 只念勾選框")

        let click = try XCTUnwrap(text.gestureRecognizers.first, "文字有點擊動作")
        let target = try XCTUnwrap(click.target as? NSObject)
        target.perform(try XCTUnwrap(click.action), with: click)
        XCTAssertEqual(toggled, [0])
    }

    // MARK: - 輔助

    private func sectionTitles(in panel: NSView) -> [String] {
        descendants(of: NSTextField.self, in: panel)
            .filter { $0.identifier == TaskBriefPanel.sectionTitleIdentifier && !$0.isHiddenOrHasHiddenAncestor }
            .map(\.stringValue)
    }

    private func texts(in root: NSView) -> [String] {
        descendants(of: NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func outputs(in root: NSView) -> [String] {
        descendants(of: NSTextView.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.string)
    }

    private func label(_ text: String, in root: NSView) throws -> NSTextField {
        try XCTUnwrap(descendants(of: NSTextField.self, in: root)
            .first { $0.stringValue == text && !$0.isHiddenOrHasHiddenAncestor }, "找不到「\(text)」")
    }

    private func button(_ title: String, in root: NSView) throws -> NSButton {
        try XCTUnwrap(descendants(of: NSButton.self, in: root)
            .first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }, "找不到按鈕「\(title)」")
    }

    private func checkbox(labeled text: String, in root: NSView) throws -> NSButton {
        try XCTUnwrap(descendants(of: NSButton.self, in: root)
            .first { $0.accessibilityLabel() == text && !$0.isHiddenOrHasHiddenAncestor }, "找不到勾選框「\(text)」")
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

extension TaskCheckRun {
    /// 測試用：第一步「測試」以結束碼 1 失敗的紀錄。
    static func failedTestRun(name: String = "測試", command: String = "make test", tail: String = "FAIL") -> TaskCheckRun {
        let startedAt = Date(timeIntervalSince1970: 1_792_000_000)
        return TaskCheckRun(
            startFingerprint: "start", endFingerprint: "end", startedAt: startedAt,
            finishedAt: startedAt.addingTimeInterval(5),
            steps: [TaskCheckStep(
                checkID: CheckID(), name: name, command: command, state: .failed(exitCode: 1), duration: 5,
                outputTail: tail)],
            outcome: .failed(step: 0))
    }
}

extension WorkspaceManager {
    /// 測試用：替 repository 設定一項檢查（Project 不存在時建立）。
    func saveTestCheck(forRepository root: String, name: String = "測試", command: String = "make test") {
        saveCheckSettings(
            ProjectCheckSettings(checks: [ProjectCheck(id: CheckID(), name: name, command: command)]),
            forRepository: root)
    }
}
