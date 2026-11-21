import XCTest
@testable import Splex

/// 用真的程序與暫存資料夾執行檢查步驟。
///
/// Shell 一律用 `/bin/sh -c`，不讀使用者的 `.zshrc`。牽涉計時的斷言都留了餘裕：
/// 逾時與取消的寬限設得比斷言的上限大很多，失敗時才分得出「沒有照規則停」和「機器太忙」。
@MainActor
final class TaskCheckRunnerTests: XCTestCase {
    private var root: URL!
    private var worktree: URL!
    private var logDirectory: URL!
    private let plainShell = ShellInvocation(executable: "/bin/sh", argumentsBeforeCommand: ["-c"])

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplexTaskCheckRunnerTests-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        worktree = root.appendingPathComponent("worktree", isDirectory: true)
        logDirectory = root.appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    // MARK: - 結束碼與步驟狀態

    func testAllStepsPass() async {
        let run = await runChecks(["echo one", "echo two"], startFingerprint: "start")

        XCTAssertEqual(run.outcome, .passed)
        XCTAssertEqual(run.steps.map(\.state), [.passed, .passed])
        XCTAssertEqual(run.steps.map(\.outputTail), ["one", "two"])
        XCTAssertTrue(run.steps.allSatisfy { $0.duration != nil })
        XCTAssertEqual(run.startFingerprint, "start")
        XCTAssertNil(run.endFingerprint)
        XCTAssertEqual(run.modifiedPaths, [])
        XCTAssertNotNil(run.finishedAt)
    }

    func testFailureSkipsRemainingSteps() async {
        let run = await runChecks(["true", "exit 3", "true"])

        XCTAssertEqual(run.steps.map(\.state), [.passed, .failed(exitCode: 3), .skipped])
        XCTAssertEqual(run.outcome, .failed(step: 1))
    }

    func testMissingCommandIs127() async {
        let run = await runChecks(["splex-command-that-does-not-exist"])

        XCTAssertEqual(run.steps.map(\.state), [.failed(exitCode: 127)])
    }

    func testSignalExitIsRecordedAs128Plus() async {
        let run = await runChecks(["kill -9 $$"])

        XCTAssertEqual(run.steps.map(\.state), [.failed(exitCode: 137)])
        XCTAssertEqual(run.outcome, .failed(step: 0))
    }

    // MARK: - 逾時與停止

    func testTimeoutKillsChildren() async throws {
        let startedAt = Date()
        let run = await runChecks(["sleep 30 & echo $! > child.pid; wait", "true"], timeout: 0.5)

        // 遠小於 sleep 30：訊號沒送到群組時，步驟會等 sleep 自己結束。
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 10)
        XCTAssertEqual(run.steps.map(\.state), [.timedOut, .skipped])
        XCTAssertEqual(run.outcome, .failed(step: 0))
        let child = try XCTUnwrap(readPID("child.pid"))
        await assertProcessGone(child)
    }

    func testCancelStopsGroup() async throws {
        let runner = TaskCheckRunner()
        let checks = plan(["sleep 30 & echo $! > child.pid; wait", "true"])
        let running = Task { await runner.run(checks, startFingerprint: nil) { _ in } }
        let child = try await waitForPID("child.pid")

        let cancelledAt = Date()
        runner.cancel(force: false)
        let run = await running.value

        XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 10)
        XCTAssertEqual(run.outcome, .cancelled)
        XCTAssertEqual(run.steps[1].state, .pending)
        XCTAssertNotNil(run.finishedAt)
        await assertProcessGone(child)
    }

    func testForceCancelKillsWithoutGrace() async throws {
        let runner = TaskCheckRunner()
        // 寬限設成 30 秒：如果強制停止還是等了寬限，會遠遠超過 1 秒。
        let checks = plan(["trap '' TERM; echo ready > ready; sleep 30"]) { $0.terminateGrace = 30 }
        let running = Task { await runner.run(checks, startFingerprint: nil) { _ in } }
        try await waitForFile("ready")

        let cancelledAt = Date()
        runner.cancel(force: true)
        let run = await running.value

        XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 1)
        XCTAssertEqual(run.outcome, .cancelled)
    }

    func testCancelSendsKillAfterGrace() async throws {
        let runner = TaskCheckRunner()
        let checks = plan(["trap '' TERM; echo ready > ready; sleep 30"]) { $0.terminateGrace = 0.5 }
        let running = Task { await runner.run(checks, startFingerprint: nil) { _ in } }
        try await waitForFile("ready")

        let cancelledAt = Date()
        runner.cancel(force: false)
        let run = await running.value

        // 忽略 SIGTERM 的程序要靠寬限後的 SIGKILL；沒送的話會等滿 sleep 30。
        XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 10)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(cancelledAt), 0.5)
        XCTAssertEqual(run.outcome, .cancelled)
    }

    func testCancelKillsChildThatOutlivesMain() async throws {
        let runner = TaskCheckRunner()
        let checks = plan([Self.mainExitsOnTermButChildIgnoresIt]) { $0.terminateGrace = 0.5 }
        let running = Task { await runner.run(checks, startFingerprint: nil) { _ in } }
        let child = try await waitForPID("child.pid")

        runner.cancel(force: false)
        let run = await running.value

        XCTAssertEqual(run.outcome, .cancelled)
        await assertProcessGone(child)
    }

    func testTimeoutKillsChildThatOutlivesMain() async throws {
        // 逾時從啟動就開始算：負載高時 perl 還沒設好忽略 TERM、寫出 child.pid，就收到逾時的 TERM 而整組結束，
        // 測不到「主程序結束、子程序還活著」（負載下實測 12 輪失敗 3 輪）。取消版的測試會先等 child.pid 才取消；
        // 這裡讓訊號先等 child.pid 寫好（最多 10 秒）才真的送出，逾時本身照樣 1 秒觸發。
        let childPIDPath = worktree.appendingPathComponent("child.pid").path
        let signals = ProcessGroupSignals(
            send: { group, signal in
                let deadline = Date().addingTimeInterval(10)
                while Date() < deadline,
                      ((try? FileManager.default.attributesOfItem(atPath: childPIDPath)[.size] as? Int) ?? 0) == 0 {
                    usleep(10_000)
                }
                _ = killpg(group, signal)
            },
            hasLiveMembers: ProcessGroupSignals.system.hasLiveMembers)
        let checks = plan([Self.mainExitsOnTermButChildIgnoresIt], timeout: 1) { $0.terminateGrace = 0.5 }
        let run = await TaskCheckRunner(groupSignals: signals).run(checks, startFingerprint: nil) { _ in }

        XCTAssertEqual(run.steps.map(\.state), [.timedOut])
        let child = try XCTUnwrap(readPID("child.pid"))
        await assertProcessGone(child)
    }

    func testCancelGivesUpWhenGroupCannotBeEmptied() async throws {
        // 模擬群組成員卡在不可中斷 I/O、SIGKILL 也殺不掉：探測器一直回報群組還有活成員。
        let stuck = LockedFlag(true)
        let signals = ProcessGroupSignals(send: ProcessGroupSignals.system.send, hasLiveMembers: { _ in stuck.value })
        let runner = TaskCheckRunner(groupSignals: signals)
        let checks = plan(["echo ready > ready; sleep 30"]) {
            $0.terminateGrace = 0.3
            $0.abandonAfterKill = 0.2
        }
        let running = Task { await runner.run(checks, startFingerprint: nil) { _ in } }
        try await waitForFile("ready")

        // 碼表要在 cancel() 之前開始：之後才開始的話，主執行緒在兩者之間被系統暫停多久，量到的就少多久，
        // 負載高時會低於下限（實測暫停約 110ms，量到 0.44 秒）。
        let cancelledAt = Date()
        runner.cancel(force: false)
        let elapsed = await secondsUntilDone(running, since: cancelledAt, limit: 5)
        // 沒有放棄上限時會一直補送 SIGKILL；測試結束前放手，避免卡住整個測試。
        stuck.value = false
        let run = await running.value

        let seconds = try XCTUnwrap(elapsed, "SIGKILL 之後沒有等待上限，run 一直沒有回傳")
        XCTAssertLessThan(seconds, 0.3 + 0.2 + 1.5)
        XCTAssertGreaterThanOrEqual(seconds, 0.3 + 0.2 - 0.05)
        XCTAssertEqual(run.outcome, .cancelled)
    }

    func testTimeoutGivesUpWhenMainCannotBeKilled() async throws {
        // 模擬殺不死的主程序：runner 送的訊號（TERM、KILL）都送不到，主程序只能等它自己結束。
        // 不用 shell 的 `trap '' TERM`：逾時從啟動就開始算，負載高時 shell 還沒執行到 trap 就收到 TERM 而結束，
        // main.pid 寫不出來（實測 12 輪失敗 6 輪）。
        let signals = ProcessGroupSignals(send: { _, _ in }, hasLiveMembers: ProcessGroupSignals.system.hasLiveMembers)
        let runner = TaskCheckRunner(groupSignals: signals)
        let checks = plan(["echo $$ > main.pid; sleep 30"], timeout: 0.3) {
            $0.terminateGrace = 0.3
            $0.abandonAfterKill = 0.2
        }
        let running = Task { await runner.run(checks, startFingerprint: nil) { _ in } }
        let main = try await waitForPID("main.pid")
        defer { killpg(main, SIGKILL) }

        let elapsed = await secondsUntilDone(running, since: Date(), limit: 5)
        // 沒有放棄上限時 poll 會無限等主程序結束；直接殺掉群組讓 run 回傳，測試才不會卡住。
        if elapsed == nil { killpg(main, SIGKILL) }
        let run = await running.value

        let seconds = try XCTUnwrap(elapsed, "主程序殺不死時 run 一直沒有回傳")
        XCTAssertLessThan(seconds, 0.3 + 0.3 + 0.2 + 1.5)
        XCTAssertEqual(run.steps.map(\.state), [.timedOut])
        XCTAssertEqual(run.outcome, .failed(step: 0))
    }

    /// 主程序收到 TERM 就馬上結束，背景的 perl 忽略 TERM：只能靠寬限後對群組送的 SIGKILL 結束它。
    /// 主程序先等 perl 設好忽略 TERM（寫出 pid 檔）才開始等待。
    private static let mainExitsOnTermButChildIgnoresIt = """
        perl -e '$SIG{TERM} = "IGNORE"; open(F, ">child.pid"); print F $$; close F; sleep 30' & \
        while [ ! -s child.pid ]; do sleep 0.05; done; trap 'exit 0' TERM; wait
        """

    func testCancelBeforeRunStartsNothing() async {
        let runner = TaskCheckRunner()
        runner.cancel(force: false)

        let run = await runner.run(plan(["echo ran > ran"]), startFingerprint: nil) { _ in }

        XCTAssertEqual(run.outcome, .cancelled)
        XCTAssertEqual(run.steps.map(\.state), [.pending])
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktree.appendingPathComponent("ran").path))
    }

    // MARK: - 無法開始

    func testMissingShellIsCouldNotStart() async {
        let run = await runChecks(["true", "true"]) {
            $0.shell = ShellInvocation(executable: "/nonexistent/sh", argumentsBeforeCommand: ["-c"])
        }

        guard case .couldNotStart = run.outcome else {
            return XCTFail("outcome 應為 couldNotStart，實際是 \(run.outcome)")
        }
        XCTAssertEqual(run.steps.map(\.state), [.pending, .pending])
    }

    func testMissingWorktreeIsCouldNotStart() async throws {
        try FileManager.default.removeItem(at: worktree)

        let run = await runChecks(["true"])

        guard case .couldNotStart = run.outcome else {
            return XCTFail("outcome 應為 couldNotStart，實際是 \(run.outcome)")
        }
        XCTAssertEqual(run.steps.map(\.state), [.pending])
    }

    // MARK: - 程序群組

    func testDetachedDaemonDoesNotHoldStep() async throws {
        // 等 perl 真的 setsid 完才結束主程序；否則它可能在脫離前就被步驟結束後的 SIGTERM 清掉，測不到握著 pipe 的情況。
        let daemon = "perl -e 'use POSIX; setsid(); open(F, \">daemon.pid\"); print F $$; close F; sleep 4' &"
        let waitForDaemon = "while [ ! -s daemon.pid ]; do sleep 0.05; done; exit 0"
        let startedAt = Date()
        let run = await runChecks(["\(daemon) \(waitForDaemon)"])
        // duration 量到主程序結束；扣掉它就是主程序結束後到步驟完成的時間，不受 perl 啟動快慢影響。
        let afterMainExit = Date().timeIntervalSince(startedAt) - (run.steps[0].duration ?? 0)
        if let daemonPID = readPID("daemon.pid") { kill(daemonPID, SIGKILL) }

        XCTAssertEqual(run.steps.map(\.state), [.passed])
        XCTAssertLessThan(afterMainExit, 2)
        // 等滿 outputDrain（預設 1 秒）才代表 pipe 確實被背景程序握著，是靠主程序結束收尾。
        XCTAssertGreaterThanOrEqual(afterMainExit, 0.9)
        XCTAssertNotNil(readPID("daemon.pid"))
    }

    func testEachStepHasOwnProcessGroup() async {
        let run = await runChecks(["ps -o pgid= -p $$; ps -o pid= -p $$"])

        let numbers = run.steps[0].outputTail.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertEqual(numbers.count, 2)
        XCTAssertEqual(numbers.first, numbers.last)
    }

    /// 每個步驟自成新 session（不只新群組）：沒有控制終端機，`zsh -i` 不會開 job control 把自己放進別的群組。
    func testEachStepStartsOwnSession() async throws {
        let running = Task {
            await runChecks(["echo $$ > main.pid; while [ ! -e go ]; do sleep 0.05; done"])
        }
        let main = try await waitForPID("main.pid")
        let session = getsid(main)
        FileManager.default.createFile(atPath: worktree.appendingPathComponent("go").path, contents: nil)
        let run = await running.value

        XCTAssertEqual(session, main, "主程序是自己 session 的 leader")
        XCTAssertEqual(run.steps.map(\.state), [.passed])
    }

    func testLeftoverChildIsTerminatedAfterStep() async throws {
        let run = await runChecks(["sleep 30 & echo $! > child.pid; exit 0"])

        XCTAssertEqual(run.steps.map(\.state), [.passed])
        let child = try XCTUnwrap(readPID("child.pid"))
        await assertProcessGone(child)
    }

    // MARK: - 尾段與 log

    func testTailIsLast40LinesWithin8KB() async {
        let run = await runChecks([
            "seq 1 100",
            "i=1; while [ $i -le 40 ]; do printf '%0300d\\n' $i; i=$((i+1)); done",
        ])

        XCTAssertEqual(run.steps[0].outputTail, (61...100).map(String.init).joined(separator: "\n"))
        let longTail = run.steps[1].outputTail
        XCTAssertLessThanOrEqual(longTail.utf8.count, 8 * 1024)
        XCTAssertTrue(longTail.hasSuffix(String(repeating: "0", count: 298) + "40"))
        XCTAssertFalse(longTail.hasPrefix(String(repeating: "0", count: 299) + "1\n"))
    }

    func testTailIsSanitized() async {
        let run = await runChecks(["printf '\\033[31mred\\033[0m\\a\\n'"])

        XCTAssertEqual(run.steps[0].outputTail, "red")
    }

    func testLogIsCappedAndMarked() async throws {
        let run = await runChecks(["i=0; while [ $i -lt 100 ]; do printf '%049d\\n' $i; i=$((i+1)); done"]) {
            $0.maxLogBytes = 1024
        }

        let log = try Data(contentsOf: logURL(step: 0, of: run))
        let notice = Data(TaskCheckRunner.logTruncationNotice.utf8)
        XCTAssertEqual(log.count, 1024 + notice.count)
        XCTAssertEqual(log.suffix(notice.count), notice)
        XCTAssertEqual(String(decoding: log.prefix(50), as: UTF8.self), String(repeating: "0", count: 49) + "\n")
        XCTAssertTrue(run.steps[0].outputTail.hasSuffix(String(repeating: "0", count: 47) + "99"))
    }

    func testLogKeepsRawOutputAndIsNamedByStep() async throws {
        let run = await runChecks(["true", "printf '\\033[31mred\\033[0m\\n'"])

        XCTAssertEqual(logURL(step: 1, of: run).lastPathComponent, "1-\(run.steps[1].checkID.rawValue.uuidString).log")
        XCTAssertEqual(try Data(contentsOf: logURL(step: 1, of: run)), Data("\u{1B}[31mred\u{1B}[0m\n".utf8))
    }

    func testOldLogsAreClearedBeforeRun() async throws {
        try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        let stale = logDirectory.appendingPathComponent("7-stale.log")
        try Data("old".utf8).write(to: stale)

        _ = await runChecks(["true"])

        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    }

    func testUnwritableLogDirectoryStillRuns() async throws {
        let blocker = root.appendingPathComponent("not-a-directory")
        try Data().write(to: blocker)
        logDirectory = blocker.appendingPathComponent("logs")

        let run = await runChecks(["echo still"])

        XCTAssertEqual(run.outcome, .passed)
        XCTAssertEqual(run.steps[0].outputTail, "still")
    }

    // MARK: - 環境與回呼

    func testEnvironmentIsPassedAsGiven() async {
        let run = await runChecks(["echo $A"], environment: ["A": "1"])

        XCTAssertEqual(run.steps[0].outputTail, "1")
    }

    func testControlVariablesAreRemoved() async {
        let run = await runChecks(
            ["echo \"${SPLEX_SESSION_TOKEN:-none} ${SPLEX_SOCKET:-none} $B\""],
            environment: ["SPLEX_SESSION_TOKEN": "forged", "SPLEX_SOCKET": "forged", "B": "2"])

        XCTAssertEqual(run.steps[0].outputTail, "none none 2")
    }

    func testProgressReportedAtStepBoundaries() async {
        let recorder = ProgressRecorder()
        let runner = TaskCheckRunner()

        _ = await runner.run(plan(["true", "true"]), startFingerprint: nil) { recorder.runs.append($0) }

        XCTAssertEqual(recorder.runs.map { $0.steps.map(\.state) }, [
            [.running, .pending],
            [.passed, .pending],
            [.passed, .running],
            [.passed, .passed],
        ])
        XCTAssertTrue(recorder.runs.allSatisfy { $0.outcome == .running })
    }

    func testLoginShellInvocation() {
        XCTAssertEqual(ShellInvocation.login.argumentsBeforeCommand, ["-lic"])
        XCTAssertFalse(ShellInvocation.login.executable.isEmpty)
    }

    // MARK: - 輔助

    private func plan(
        _ commands: [String], timeout: TimeInterval = 60, environment: [String: String] = [:],
        configure: (inout TaskCheckPlan) -> Void = { _ in }
    ) -> TaskCheckPlan {
        var plan = TaskCheckPlan(
            worktree: worktree.path,
            steps: commands.enumerated().map { TaskCheckPlan.Step(checkID: CheckID(), name: "檢查 \($0.offset + 1)", command: $0.element) },
            timeout: timeout, environment: environment, logDirectory: logDirectory, shell: plainShell)
        configure(&plan)
        return plan
    }

    private func runChecks(
        _ commands: [String], startFingerprint: String? = nil, timeout: TimeInterval = 60,
        environment: [String: String] = [:], configure: (inout TaskCheckPlan) -> Void = { _ in }
    ) async -> TaskCheckRun {
        let checks = plan(commands, timeout: timeout, environment: environment, configure: configure)
        return await TaskCheckRunner().run(checks, startFingerprint: startFingerprint) { _ in }
    }

    private func logURL(step index: Int, of run: TaskCheckRun) -> URL {
        logDirectory.appendingPathComponent(TaskCheckPlan.logFileName(step: index, checkID: run.steps[index].checkID))
    }

    private func readPID(_ name: String) -> pid_t? {
        guard let text = try? String(contentsOf: worktree.appendingPathComponent(name), encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func waitForFile(_ name: String) async throws {
        try await waitUntil("等不到 \(name)") {
            FileManager.default.fileExists(atPath: worktree.appendingPathComponent(name).path)
        }
    }

    private func waitForPID(_ name: String) async throws -> pid_t {
        try await waitUntil("等不到 \(name)") { readPID(name) != nil }
        return try XCTUnwrap(readPID(name))
    }

    /// 子程序被結束後，要等 launchd 回收才會從程序表消失，所以輪詢而不是只檢查一次。
    private func assertProcessGone(_ pid: pid_t, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await waitUntil("程序 \(pid) 還在") { kill(pid, 0) != 0 }
        } catch {
            kill(pid, SIGKILL)
            XCTFail("\(error)", file: file, line: line)
        }
    }

    /// 在 `limit` 秒內回傳就給從 `startedAt` 起經過的秒數，否則回傳 nil（呼叫端要負責讓 task 結束）。
    /// `startedAt` 由呼叫端在觸發動作（例如 cancel）之前取，量到的時間才不會少掉中間被系統暫停的那段。
    private func secondsUntilDone(
        _ task: Task<TaskCheckRun, Never>, since startedAt: Date, limit: TimeInterval
    ) async -> TimeInterval? {
        let done = LockedFlag(false)
        Task {
            _ = await task.value
            done.value = true
        }
        while !done.value {
            guard Date().timeIntervalSince(startedAt) < limit else { return nil }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return Date().timeIntervalSince(startedAt)
    }

    private func waitUntil(_ message: String, timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw WaitTimeout(message: message) }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

private struct WaitTimeout: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

@MainActor
private final class ProgressRecorder {
    var runs: [TaskCheckRun] = []
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool

    init(_ value: Bool) {
        stored = value
    }

    var value: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            stored = newValue
        }
    }
}
