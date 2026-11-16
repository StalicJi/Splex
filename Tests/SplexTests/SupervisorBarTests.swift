import AppKit
import XCTest
@testable import Splex

/// 主管列的狀態文字、按鈕動作，以及「開啟 MR」的網址組法。
@MainActor
final class SupervisorBarTests: XCTestCase {
    private func status(
        isPaused: Bool = false, nextRunAt: Date? = nil, lastSkip: KnockSkipReason? = nil,
        folderMissing: Bool = false, isRunning: Bool = true
    ) -> SupervisorBarStatus {
        SupervisorBarStatus(
            isPaused: isPaused, nextRunAt: nextRunAt, lastSkip: lastSkip, folderMissing: folderMissing, isRunning: isRunning)
    }

    private func makeBar(_ status: SupervisorBarStatus) -> SupervisorBarView {
        let bar = SupervisorBarView(frame: NSRect(x: 0, y: 0, width: 900, height: SupervisorBarView.height))
        bar.update(status: status)
        bar.layoutSubtreeIfNeeded()
        return bar
    }

    func testNextRunShowsClockTime() {
        var components = DateComponents()
        components.year = 2026; components.month = 11; components.day = 16; components.hour = 14; components.minute = 5
        let date = Calendar.current.date(from: components)!
        let bar = makeBar(status(nextRunAt: date))
        XCTAssertTrue(texts(in: bar).contains("下一輪 14:05"), "\(texts(in: bar))")
    }

    func testPausedShowsPausedAndResumeButton() {
        let bar = makeBar(status(isPaused: true, nextRunAt: Date()))
        XCTAssertTrue(texts(in: bar).contains("已暫停"))
        XCTAssertNotNil(button("繼續", in: bar))
        XCTAssertNil(button("暫停", in: bar))
    }

    func testRunningShowsPauseButton() {
        let bar = makeBar(status(nextRunAt: Date()))
        XCTAssertNotNil(button("暫停", in: bar))
        XCTAssertNil(button("繼續", in: bar))
    }

    func testUnsentInputText() {
        let bar = makeBar(status(nextRunAt: Date(), lastSkip: .unsentInput))
        XCTAssertTrue(texts(in: bar).contains("主管窗格有未送出的輸入"), "\(texts(in: bar))")
    }

    func testNotRunningShowsRestart() {
        let bar = makeBar(status(isPaused: true, isRunning: false))
        XCTAssertTrue(texts(in: bar).contains("主管沒在執行"))
        XCTAssertNotNil(button("重新啟動", in: bar))
    }

    func testFolderMissingShowsRegenerateAndWinsOverNotRunning() {
        let bar = makeBar(status(folderMissing: true, isRunning: false))
        XCTAssertTrue(texts(in: bar).contains("資料夾不見了"))
        XCTAssertNotNil(button("重新產生", in: bar))
        XCTAssertNil(button("重新啟動", in: bar))
    }

    func testStatusTextPriority() {
        XCTAssertEqual(status(isPaused: true, lastSkip: .unsentInput, folderMissing: true, isRunning: false).text, "資料夾不見了")
        XCTAssertEqual(status(isPaused: true, lastSkip: .unsentInput, isRunning: false).text, "主管沒在執行")
        XCTAssertEqual(status(isPaused: true, lastSkip: .unsentInput).text, "已暫停")
        XCTAssertEqual(status(lastSkip: .unsentInput).text, "主管窗格有未送出的輸入")
    }

    func testButtonsSendActions() {
        let bar = makeBar(status(nextRunAt: Date()))
        var actions: [SupervisorBarAction] = []
        bar.onAction = { actions.append($0) }
        for title in ["暫停", "立即執行", "編輯主管", "開啟資料夾"] { button(title, in: bar)?.performClick(nil) }
        XCTAssertEqual(actions, [.pause, .runNow, .edit, .openFolder])
    }

    func testRunNowSendsAction() {
        let bar = makeBar(status(nextRunAt: Date()))
        var actions: [SupervisorBarAction] = []
        bar.onAction = { actions.append($0) }
        button("立即執行", in: bar)?.performClick(nil)
        XCTAssertEqual(actions, [.runNow])
    }

    func testResumeRestartRegenerateActions() {
        var actions: [SupervisorBarAction] = []
        let paused = makeBar(status(isPaused: true))
        paused.onAction = { actions.append($0) }
        button("繼續", in: paused)?.performClick(nil)
        let stopped = makeBar(status(isRunning: false))
        stopped.onAction = { actions.append($0) }
        button("重新啟動", in: stopped)?.performClick(nil)
        let missing = makeBar(status(folderMissing: true))
        missing.onAction = { actions.append($0) }
        button("重新產生", in: missing)?.performClick(nil)
        XCTAssertEqual(actions, [.resume, .restart, .regenerate])
    }

    func testSidebarTextPrefixesStatus() {
        XCTAssertEqual(status(isPaused: true).sidebarText, "主管 · 已暫停")
        XCTAssertEqual(status(isRunning: false).sidebarText, "主管 · 主管沒在執行")
    }

    func testMergeRequestsURLEncodesBranchOnce() {
        var config = SupervisorConfig(gitLabProject: "group/sub/project", allowedAuthors: [], supervisorAllow: [], workerAllow: [])
        config.gitLabBaseURL = "https://gitlab.example.com/"
        XCTAssertEqual(
            config.mergeRequestsURL(sourceBranch: "task/fix-login")?.absoluteString,
            "https://gitlab.example.com/group/sub/project/-/merge_requests?scope=all&state=all&source_branch=task%2Ffix-login")
    }

    func testMergeRequestsURLNilWithoutBaseURL() {
        let config = SupervisorConfig(gitLabProject: "g/p", allowedAuthors: [], supervisorAllow: [], workerAllow: [])
        XCTAssertNil(config.mergeRequestsURL(sourceBranch: "task/x"))
    }

    private func texts(in root: NSView) -> [String] {
        descendants(of: NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func button(_ title: String, in root: NSView) -> NSButton? {
        descendants(of: NSButton.self, in: root).first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView) -> [View] {
        root.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }
}
