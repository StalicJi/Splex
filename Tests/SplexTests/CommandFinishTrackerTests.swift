import XCTest
@testable import Splex

final class CommandFinishTrackerTests: XCTestCase {
    private var now: TimeInterval = 1000
    private let id = SessionID()
    private let shell = ["-zsh"]
    private let rule = CommandFinishRule(isEnabled: true, minimumDuration: 5)

    private func makeTracker() -> CommandFinishTracker {
        CommandFinishTracker(uptime: { [unowned self] in self.now })
    }

    private func result(_ duration: TimeInterval, exit: Int? = 0) -> CommandResult {
        CommandResult(exitCode: exit, duration: duration)
    }

    func testThreshold() {
        var tracker = makeTracker()
        XCTAssertNil(tracker.finish(id, result: result(4.9), foreground: shell, rule: rule))
        XCTAssertNotNil(tracker.finish(id, result: result(5), foreground: shell, rule: rule))
        var disabled = rule
        disabled.isEnabled = false
        XCTAssertNil(tracker.finish(id, result: result(60), foreground: shell, rule: disabled))
    }

    func testStoppedByUserIsSkipped() {
        var tracker = makeTracker()
        for code in [130, 143, 145, 146] {
            XCTAssertNil(tracker.finish(id, result: result(30, exit: code), foreground: shell, rule: rule), "\(code)")
        }
        let killed = tracker.finish(id, result: result(30, exit: 137), foreground: shell, rule: rule)
        XCTAssertEqual(killed?.status, .failed)
    }

    func testInteractiveSSHIsSkippedButOtherSSHAndAICLIAreNot() {
        var tracker = makeTracker()
        tracker.observe(id, arguments: ["ssh", "host"])
        XCTAssertNil(tracker.finish(id, result: result(30), foreground: shell, rule: rule))

        let commands = [
            ["ssh", "build-host", "make", "test"],
            ["ssh", "-N", "-L", "5432:db:5432", "bastion"],
            ["claude"],
            ["claude", "-p", "補測試"],
            ["codex", "exec", "x"],
        ]
        for command in commands {
            tracker.observe(id, arguments: command)
            let completion = tracker.finish(id, result: result(30), foreground: shell, rule: rule)
            XCTAssertEqual(completion?.commandText, CommandCompletion.commandText(from: command), "\(command)")
            XCTAssertNotNil(completion?.commandText)
        }
    }

    func testEventFromInsideForegroundProgramIsDroppedAndKeepsRecord() {
        var tracker = makeTracker()
        tracker.observe(id, arguments: ["ssh", "host"])
        XCTAssertNil(tracker.finish(id, result: result(30), foreground: ["ssh", "host"], rule: rule))
        XCTAssertNil(tracker.finish(id, result: result(30), foreground: shell, rule: rule))
    }

    func testLastObservedCommandWinsAndShellDoesNotOverwrite() {
        var tracker = makeTracker()
        tracker.observe(id, arguments: ["make", "build"])
        tracker.observe(id, arguments: ["make", "test"])
        tracker.observe(id, arguments: shell)
        tracker.observe(id, arguments: nil)
        tracker.observe(id, arguments: [])
        let completion = tracker.finish(id, result: result(30), foreground: shell, rule: rule)
        XCTAssertEqual(completion?.commandText, "make test")
    }

    func testStaleRecordOutsideCommandWindowIsIgnored() {
        var tracker = makeTracker()
        now = 1000
        tracker.observe(id, arguments: ["ssh", "host"])
        now = 1100
        let completion = tracker.finish(id, result: result(30), foreground: shell, rule: rule)
        XCTAssertNotNil(completion)
        XCTAssertNil(completion?.commandText)
    }

    func testRecordIsClearedAfterFinish() {
        var tracker = makeTracker()
        tracker.observe(id, arguments: ["sleep", "12"])
        XCTAssertEqual(tracker.finish(id, result: result(12), foreground: shell, rule: rule)?.commandText, "sleep 12")
        XCTAssertNil(tracker.finish(id, result: result(12), foreground: shell, rule: rule)?.commandText)
    }

    func testUnobservedCommandStillNotifiesWithoutName() {
        var tracker = makeTracker()
        let completion = tracker.finish(id, result: result(25), foreground: shell, rule: rule)
        XCTAssertEqual(completion?.summary, "指令完成（25 秒）")
    }

    func testRetainDropsClosedSessions() {
        var tracker = makeTracker()
        let keep = SessionID()
        tracker.observe(id, arguments: ["sleep", "12"])
        tracker.observe(keep, arguments: ["sleep", "13"])
        tracker.retain { $0 == keep }
        XCTAssertNil(tracker.finish(id, result: result(30), foreground: shell, rule: rule)?.commandText)
        XCTAssertEqual(tracker.finish(keep, result: result(30), foreground: shell, rule: rule)?.commandText, "sleep 13")
    }
}
