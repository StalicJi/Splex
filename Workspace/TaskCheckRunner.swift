import Darwin
import Foundation

protocol TaskCheckRunning: AnyObject, Sendable {
    /// 回傳的紀錄 `endFingerprint` 為 nil、`modifiedPaths` 為空，由 coordinator 補上。
    /// `onProgress` 只在每個步驟開始與結束時呼叫。
    func run(
        _ plan: TaskCheckPlan, startFingerprint: String?,
        onProgress: @escaping @MainActor @Sendable (TaskCheckRun) -> Void
    ) async -> TaskCheckRun
    /// `force == false`：SIGTERM，`terminateGrace` 秒後仍在就 SIGKILL（使用者停止）。
    /// `force == true`：直接 SIGKILL（App 結束）。
    func cancel(force: Bool)
}

/// 在 worktree 依序執行檢查步驟：開程序、計時、逾時、停止、寫 log、取尾段。
///
/// 一個 runner 只跑一次計畫（coordinator 每次都建新的）；在 `run` 之前呼叫 `cancel` 也算數，`run` 會直接回傳 cancelled。
///
/// 用 `posix_spawn` 而不用 `Process`：`Process` 會在主程序結束時自己回收它，無法保證對程序群組送訊號
/// 一定發生在回收之前（回收後 pgid 可能被新程序重用，訊號就送錯人）。這裡以 `waitid(WNOWAIT)` 等主程序結束但不回收，
/// 送完訊號、讀完輸出之後才 `waitpid`。
final class TaskCheckRunner: TaskCheckRunning {
    /// log 超過 `maxLogBytes` 時接在結尾的說明。
    static let logTruncationNotice = "\n［Splex：輸出超過上限，之後的內容沒有寫進這個檔案］\n"

    private let control: GroupControl

    convenience init() {
        self.init(groupSignals: .system)
    }

    /// 測試注入：模擬殺不死的程序或殺不完的群組。
    init(groupSignals: ProcessGroupSignals) {
        control = GroupControl(signals: groupSignals)
    }

    func cancel(force: Bool) {
        control.requestStop(force: force)
    }

    func run(
        _ plan: TaskCheckPlan, startFingerprint: String?,
        onProgress: @escaping @MainActor @Sendable (TaskCheckRun) -> Void
    ) async -> TaskCheckRun {
        var run = TaskCheckRun(
            startFingerprint: startFingerprint, endFingerprint: nil, startedAt: Date(), finishedAt: nil,
            steps: plan.steps.map { TaskCheckStep(checkID: $0.checkID, name: $0.name, command: $0.command, state: .pending) },
            outcome: .running)
        run.outcome = await execute(plan, recordingInto: &run, onProgress: onProgress)
        run.finishedAt = Date()
        return run
    }

    private func execute(
        _ plan: TaskCheckPlan, recordingInto run: inout TaskCheckRun,
        onProgress: @escaping @MainActor @Sendable (TaskCheckRun) -> Void
    ) async -> TaskCheckOutcome {
        guard control.openWakePipe() else { return .couldNotStart(reason: "無法建立 pipe：\(String(cString: strerror(errno)))") }
        defer { control.closeWakePipe() }
        Self.clearLogs(in: plan.logDirectory)

        for (index, step) in plan.steps.enumerated() {
            guard let output = FilePipe.open() else {
                return .couldNotStart(reason: "無法建立 pipe：\(String(cString: strerror(errno)))")
            }
            let launch = control.launch { Self.spawn(step.command, plan: plan, outputFD: output.write) }
            let spawnedAt = DispatchTime.now()
            close(output.write)
            let child: pid_t
            switch launch {
            case .started(let pid): child = pid
            case .stopped: close(output.read); return .cancelled
            case .failed(let reason): close(output.read); return .couldNotStart(reason: reason)
            }

            run.steps[index].state = .running
            await onProgress(run)
            let logURL = plan.logDirectory.appendingPathComponent(TaskCheckPlan.logFileName(step: index, checkID: step.checkID))
            let result = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async { [control] in
                    continuation.resume(returning: StepSupervisor(
                        child: child, spawnedAt: spawnedAt, outputFD: output.read, plan: plan, control: control,
                        logURL: logURL).run())
                }
            }
            run.steps[index].duration = result.duration
            run.steps[index].outputTail = result.tail
            // 使用者停止時，被打斷的步驟沒有結果，維持 pending（尾段與時間仍保留給面板）。
            if control.isStopRequested { run.steps[index].state = .pending; return .cancelled }

            switch result.ending {
            case .exited(0): run.steps[index].state = .passed
            case .exited(let code): run.steps[index].state = .failed(exitCode: code)
            case .timedOut: run.steps[index].state = .timedOut
            }
            let failed = run.steps[index].state != .passed
            if failed {
                for later in run.steps.indices where later > index { run.steps[later].state = .skipped }
            }
            await onProgress(run)
            if failed { return .failed(step: index) }
        }
        return .passed
    }

    /// 只刪 `.log`：資料夾由呼叫端指定，不連帶刪掉不是 runner 寫的東西。寫不進去時之後開檔會失敗，照常執行。
    private static func clearLogs(in directory: URL) {
        let manager = FileManager.default
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let items = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for item in items where item.pathExtension == "log" {
            try? manager.removeItem(at: item)
        }
    }

    private static func spawn(_ command: String, plan: TaskCheckPlan, outputFD: Int32) -> GroupControl.Launch {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: plan.worktree, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .failed("找不到 worktree：\(plan.worktree)")
        }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // SETSID：主程序自成新 session（因此也自成新群組，pgid＝pid），停止時用 killpg 一次結束整串子程序。
        // 不用 SETPGROUP：新 session 沒有控制終端機，`zsh -i` 不會開 job control 把指令放進別的群組，
        // 從 Terminal 直接執行 App 時也不會和那個終端機搶前景。
        // SETSIGDEF／SETSIGMASK：App 忽略或遮蔽的訊號（例如 SIGPIPE）會跨 exec 繼承，要重設成預設。
        // CLOEXEC_DEFAULT：子程序只拿到下面指定的 stdin／stdout／stderr，不會握住 App 其他的檔案描述子。
        let flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT
        posix_spawnattr_setflags(&attributes, Int16(flags))
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, outputFD, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, outputFD, STDERR_FILENO)
        posix_spawn_file_actions_addchdir_np(&actions, plan.worktree)

        // 合併完 App 環境與計畫的環境變數之後，最後一步移除控制變數（第 6 節）。
        let environment = InheritedSessionEnvironment.removingControlVariables(
            from: ProcessInfo.processInfo.environment.merging(plan.environment) { _, planned in planned })
        let argv = ([plan.shell.executable] + plan.shell.argumentsBeforeCommand + [command]).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        var pid: pid_t = 0
        let error = posix_spawn(&pid, plan.shell.executable, &actions, &attributes, argv, envp)
        guard error == 0 else { return .failed("無法啟動 \(plan.shell.executable)：\(String(cString: strerror(error)))") }
        return .started(pid)
    }
}

/// 對程序群組送訊號與探測成員的方式；正式版用 `.system`，測試注入假的來模擬殺不死的程序。
struct ProcessGroupSignals: Sendable {
    var send: @Sendable (_ group: pid_t, _ signal: Int32) -> Void
    /// 實測 macOS：群組只剩殭屍主程序時 `killpg(group, 0)` 回傳 EPERM，還有活著的成員時成功。
    var hasLiveMembers: @Sendable (_ group: pid_t) -> Bool

    static let system = ProcessGroupSignals(
        send: { group, signal in _ = killpg(group, signal) },
        hasLiveMembers: { group in killpg(group, 0) == 0 })
}

/// 讓 `cancel()` 能從其他執行緒對目前的程序群組送訊號。
///
/// `activeGroup` 只在主程序「已啟動、尚未回收」時有值，所有訊號都在鎖內對它送出，
/// 所以不會送到已回收、可能被重用的 pgid。`launch` 也在鎖內啟動程序，`cancel()` 不會夾在「檢查要不要停」與「啟動」之間漏掉。
private final class GroupControl: @unchecked Sendable {
    enum Launch {
        case started(pid_t)
        case failed(String)
        case stopped
    }

    private let signals: ProcessGroupSignals
    private let lock = NSLock()
    private var stopRequested = false
    private var forceRequested = false
    private var activeGroup: pid_t?
    private var mainExited = false
    private var wakeRead: Int32 = -1
    private var wakeWrite: Int32 = -1

    init(signals: ProcessGroupSignals) {
        self.signals = signals
    }

    var isStopRequested: Bool { locked { stopRequested } }
    var isForceRequested: Bool { locked { forceRequested } }
    var hasMainExited: Bool { locked { mainExited } }
    var wakeFD: Int32 { locked { wakeRead } }

    func openWakePipe() -> Bool {
        guard let wake = FilePipe.open() else { return false }
        _ = fcntl(wake.write, F_SETFL, O_NONBLOCK)
        locked { (wakeRead, wakeWrite) = (wake.read, wake.write) }
        return true
    }

    func closeWakePipe() {
        locked {
            close(wakeRead)
            close(wakeWrite)
            (wakeRead, wakeWrite) = (-1, -1)
        }
    }

    func launch(_ spawn: () -> Launch) -> Launch {
        locked {
            guard !stopRequested else { return .stopped }
            let launch = spawn()
            if case .started(let pid) = launch {
                activeGroup = pid
                mainExited = false
            }
            return launch
        }
    }

    func requestStop(force: Bool) {
        locked {
            stopRequested = true
            forceRequested = forceRequested || force
            if let group = activeGroup { signals.send(group, force ? SIGKILL : SIGTERM) }
            wake()
        }
    }

    var groupHasLiveMembers: Bool {
        locked {
            guard let group = activeGroup else { return false }
            return signals.hasLiveMembers(group)
        }
    }

    func signalGroup(_ signal: Int32) {
        locked {
            if let group = activeGroup { signals.send(group, signal) }
        }
    }

    /// 只認目前的主程序：被放棄的程序之後才結束時，不能把下一個步驟誤判成已結束。
    func markMainExited(_ pid: pid_t) {
        locked {
            guard activeGroup == pid else { return }
            mainExited = true
            wake()
        }
    }

    /// 回收主程序前呼叫，之後不再對這個 pgid 送訊號。
    func releaseGroup() {
        locked { activeGroup = nil }
    }

    private func wake() {
        var byte: UInt8 = 1
        if wakeWrite >= 0 { _ = write(wakeWrite, &byte, 1) }
    }

    // NSLocking.withLock 需要 macOS 14。
    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private struct FilePipe {
    let read: Int32
    let write: Int32

    /// 兩端都設 FD_CLOEXEC，App 其他地方啟動的程序不會繼承；讀端設非阻塞給 poll 用。
    static func open() -> FilePipe? {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { return nil }
        for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(fds[0], F_SETFL, O_NONBLOCK)
        return FilePipe(read: fds[0], write: fds[1])
    }
}

/// 在背景執行緒看著一個步驟：讀輸出、逾時、停止後的 SIGKILL、主程序結束後的清理與回收。
///
/// 步驟以主程序結束為準，不以 pipe EOF 為準：用 setsid 脫離群組的背景程序會一直握著 pipe，
/// 所以主程序結束後最多再讀 `outputDrain` 秒就關閉讀端。
private struct StepSupervisor {
    enum Ending: Equatable {
        case exited(Int32)
        case timedOut
    }

    struct Result {
        let ending: Ending
        let tail: String
        let duration: TimeInterval
    }

    let child: pid_t
    /// 逾時與耗時從啟動那一刻算，不含等待 `onProgress` 回到主執行緒的時間。
    let spawnedAt: DispatchTime
    let outputFD: Int32
    let plan: TaskCheckPlan
    let control: GroupControl
    let logURL: URL

    func run() -> Result {
        watchForExit()
        let timeoutAt = spawnedAt + plan.timeout
        var log = LogWriter(url: logURL, limit: plan.maxLogBytes)
        var tail = OutputTail()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var outputOpen = true
        var timedOut = false
        var stopping = false
        var killAt: DispatchTime?
        var abandonAt: DispatchTime?
        var abandoned = false
        var exitedAt: DispatchTime?
        var drainUntil: DispatchTime?

        while true {
            let now = DispatchTime.now()
            if exitedAt == nil, control.hasMainExited || mainExitedOnCheck() {
                exitedAt = now
                // 清掉步驟留下的子程序。主程序還沒回收，pgid 不會被重用。
                control.signalGroup(SIGTERM)
            }
            if control.isStopRequested {
                if !stopping {
                    // cancel() 已在鎖內送出 SIGTERM（或 SIGKILL），這裡只排寬限後的 SIGKILL。
                    stopping = true
                    killAt = now + plan.terminateGrace
                }
                // 強制停止（含一般停止後再強制）不等寬限。
                if control.isForceRequested, let deadline = killAt, deadline > now { killAt = now }
            } else if !stopping, exitedAt == nil, now >= timeoutAt {
                stopping = true
                timedOut = true
                killAt = now + plan.terminateGrace
                control.signalGroup(SIGTERM)
            }
            if killAt != nil, let abandonAt, now >= abandonAt {
                // 殺不死的程序（不可中斷 I/O）不能讓檢查、合併與同 Project 的佇列永遠等。
                abandoned = true
                break
            }
            if let deadline = killAt {
                // 停止或逾時時，主程序常常很快就結束（正式環境的主程序多半就是使用者的指令），
                // 但同群組的子程序可能忽略 TERM。主程序結束後仍要等到寬限結束再 SIGKILL 整個群組，
                // 期間不回收主程序，殭屍會保留 pgid。群組只剩殭屍時就不必再等。
                // 寬限到了之後持續補送，直到只剩殭屍：送訊號當下正在 fork 的子程序可能沒收到。
                if exitedAt != nil, !control.groupHasLiveMembers {
                    killAt = nil
                } else if now >= deadline {
                    control.signalGroup(SIGKILL)
                    if abandonAt == nil { abandonAt = now + plan.abandonAfterKill }
                }
            }
            if exitedAt != nil, killAt == nil, drainUntil == nil { drainUntil = now + plan.outputDrain }
            if killAt == nil, let drainUntil, !outputOpen || now >= drainUntil { break }
            let pendingAbandon = abandonAt.flatMap { $0 > now ? $0 : nil }
            let wakeAt: DispatchTime?
            if exitedAt == nil {
                // 已送過 SIGKILL 就只等主程序結束的事件或放棄期限，不重複喚醒。
                wakeAt = [stopping ? nil : timeoutAt, killAt.flatMap { $0 > now ? $0 : nil }, pendingAbandon]
                    .compactMap { $0 }.min()
            } else if let killAt {
                // 群組成員結束沒有事件可等，短間隔輪詢是否只剩殭屍。
                wakeAt = [killAt > now ? min(killAt, now + 0.05) : now + 0.05, pendingAbandon].compactMap { $0 }.min()
            } else {
                wakeAt = [drainUntil, pendingAbandon].compactMap { $0 }.min()
            }
            waitForEvent(output: outputOpen ? outputFD : -1, until: wakeAt)
            if outputOpen {
                let count = read(outputFD, &buffer, buffer.count)
                if count > 0 {
                    tail.append(buffer[..<count])
                    log.append(buffer[..<count])
                } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                    outputOpen = false
                }
            }
        }
        close(outputFD)
        log.close()
        control.releaseGroup()
        let exitCode: Int32
        if abandoned, exitedAt == nil {
            // 主程序殺不死：同步回收會一直卡住，改在背景等它結束；結束碼照被 SIGKILL 記。
            DispatchQueue.global(qos: .utility).async { [child] in _ = Self.reap(child) }
            exitCode = 128 + SIGKILL
        } else {
            exitCode = Self.reap(child)
        }
        let duration = Double((exitedAt ?? .now()).uptimeNanoseconds - spawnedAt.uptimeNanoseconds) / 1_000_000_000
        return Result(ending: timedOut ? .timedOut : .exited(exitCode), tail: tail.text, duration: duration)
    }

    private func watchForExit() {
        DispatchQueue.global(qos: .utility).async { [child, control] in
            var info = siginfo_t()
            // WNOWAIT：只等結束、不回收；回收留到送完訊號之後（見 GroupControl）。
            while waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
            control.markMainExited(child)
        }
    }

    /// 每輪自己查一次，不只靠 `watchForExit` 的通知。WNOWAIT 不回收，WNOHANG 不等待。
    private func mainExitedOnCheck() -> Bool {
        var info = siginfo_t()
        return waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT | WNOHANG) == 0 && info.si_pid == child
    }

    private func waitForEvent(output: Int32, until deadline: DispatchTime?) {
        let wakeFD = control.wakeFD
        var fds = [pollfd(fd: output, events: Int16(POLLIN), revents: 0), pollfd(fd: wakeFD, events: Int16(POLLIN), revents: 0)]
        var timeout: Int32 = -1
        if let deadline {
            let now = DispatchTime.now().uptimeNanoseconds
            let remaining = deadline.uptimeNanoseconds > now ? (deadline.uptimeNanoseconds - now + 999_999) / 1_000_000 : 0
            timeout = Int32(min(remaining, UInt64(Int32.max)))
        }
        _ = poll(&fds, nfds_t(fds.count), timeout)
        var discard = [UInt8](repeating: 0, count: 64)
        while read(wakeFD, &discard, discard.count) > 0 {}
    }

    private static func reap(_ pid: pid_t) -> Int32 {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 {
            guard errno == EINTR else { return -1 }
        }
        let signal = status & 0x7f
        // 被訊號結束記為 128＋訊號編號，與 Shell 的 $? 相同。
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }
}

/// 只留最後 8 KB 原始輸出；結束時取最後 40 行，再經過 `sanitizedOutput`。
private struct OutputTail {
    private static let byteLimit = 8 * 1024
    private static let lineLimit = 40
    private static let newline = UInt8(ascii: "\n")
    private var bytes: [UInt8] = []

    mutating func append(_ chunk: ArraySlice<UInt8>) {
        bytes += chunk
        if bytes.count > 2 * Self.byteLimit { bytes.removeFirst(bytes.count - Self.byteLimit) }
    }

    var text: String {
        var window = Self.droppingPartialCharacter(bytes.suffix(Self.byteLimit))
        while window.last == Self.newline { window = window.dropLast() }
        // 以位元組切行：\r\n 在 String 裡是一個字元，用字元切會切不開。
        let lines = window.split(separator: Self.newline, omittingEmptySubsequences: false).suffix(Self.lineLimit)
        let sanitized = ReviewFeedbackPrompt.sanitizedOutput(
            lines.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n"))
        // 無效的 UTF-8 會解碼成較長的 U+FFFD，最後再確保不超過 8 KB。
        return String(decoding: Self.droppingPartialCharacter(Array(sanitized.utf8).suffix(Self.byteLimit)), as: UTF8.self)
    }

    private static func droppingPartialCharacter(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        bytes.drop { $0 & 0xC0 == 0x80 }
    }
}

/// 原樣寫入步驟的完整輸出，超過上限就停止並在結尾加上說明。開檔或寫入失敗時停用，檢查照常執行。
private struct LogWriter {
    private var fd: Int32
    private var remaining: Int

    init(url: URL, limit: Int) {
        fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o644)
        remaining = limit
    }

    mutating func append(_ chunk: ArraySlice<UInt8>) {
        guard fd >= 0 else { return }
        if chunk.count <= remaining {
            remaining -= chunk.count
            writeAll(chunk)
        } else {
            writeAll(chunk.prefix(remaining))
            writeAll(ArraySlice(TaskCheckRunner.logTruncationNotice.utf8))
            close()
        }
    }

    mutating func close() {
        if fd >= 0 { Darwin.close(fd) }
        fd = -1
    }

    private mutating func writeAll(_ bytes: ArraySlice<UInt8>) {
        var pending = bytes
        while !pending.isEmpty, fd >= 0 {
            let written = pending.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if written > 0 {
                pending = pending.dropFirst(written)
            } else if errno != EINTR {
                close()
            }
        }
    }
}
