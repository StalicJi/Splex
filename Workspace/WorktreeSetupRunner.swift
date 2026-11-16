import Foundation

enum WorktreeSetupOutcome: Equatable, Sendable {
    case succeeded
    case failed(exitCode: Int32, outputTail: String)
    case timedOut(outputTail: String)
    case couldNotStart(String)
}

protocol WorktreeSetupRunning: Sendable {
    func run(_ setup: WorktreeSetup, worktree: String, environment: [String: String]) async -> WorktreeSetupOutcome
}

/// 在新任務的 worktree 內執行 Project 的初始化指令（agent 啟動前）。
/// `ProcessRunner` 不支援工作目錄，所以直接用 `Foundation.Process`。
struct WorktreeSetupRunner: WorktreeSetupRunning {
    /// SIGTERM 之後等多久才改送 SIGKILL。
    private static let killGracePeriod: DispatchTimeInterval = .seconds(2)
    /// 程序結束後等輸出管線關閉的上限，避免背景子程序握著管線而卡住。
    private static let drainGracePeriod: DispatchTimeInterval = .seconds(1)

    let shell: ShellInvocation
    /// 只給測試用；非 nil 時取代 `setup.timeoutMinutes`。
    let timeoutOverride: Duration?

    init(shell: ShellInvocation = .login, timeoutOverride: Duration? = nil) {
        self.shell = shell
        self.timeoutOverride = timeoutOverride
    }

    func run(_ setup: WorktreeSetup, worktree: String, environment: [String: String]) async -> WorktreeSetupOutcome {
        let timeout = timeoutOverride ?? .seconds(setup.timeoutMinutes * 60)
        let shell = shell
        return await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: Self.runBlocking(
                    shell: shell, command: setup.command, worktree: worktree,
                    environment: environment, timeout: timeout))
            }
        }
    }

    private static func runBlocking(
        shell: ShellInvocation, command: String, worktree: String,
        environment: [String: String], timeout: Duration
    ) -> WorktreeSetupOutcome {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: worktree, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .couldNotStart("worktree 目錄不存在：\(worktree)")
        }
        var pipeFDs: [Int32] = [0, 0]
        guard pipe(&pipeFDs) == 0 else { return .couldNotStart("無法建立輸出管線：\(String(cString: strerror(errno)))") }
        let (readFD, writeFD) = (pipeFDs[0], pipeFDs[1])
        _ = fcntl(readFD, F_SETFD, FD_CLOEXEC)

        let child: pid_t
        switch spawn(shell: shell, command: command, worktree: worktree, environment: environment, outputFD: writeFD) {
        case .success(let pid): child = pid
        case .failure(let reason):
            close(readFD)
            close(writeFD)
            return .couldNotStart(reason.message)
        }
        close(writeFD)

        // stdout 與 stderr 併進同一條管線，在背景持續讀取，避免輸出過多塞滿管線。
        let capture = TailCapture()
        let reader = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            capture.drain(readFD)
            reader.signal()
        }
        let exited = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            var info = siginfo_t()
            // WNOWAIT：只等結束、不回收，殭屍會保留 pgid，之後對群組送訊號才不會打到被重用的 pgid。
            while waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
            exited.signal()
        }

        var didTimeOut = false
        if exited.wait(timeout: .now() + dispatchInterval(timeout)) == .timedOut {
            didTimeOut = true
            killpg(child, SIGTERM)
            if exited.wait(timeout: .now() + killGracePeriod) == .timedOut {
                killpg(child, SIGKILL)
                exited.wait()
            }
            // 主程序結束後，仍要等整個群組的子程序退出；寬限到了就 SIGKILL。
            let deadline = DispatchTime.now() + killGracePeriod
            while killpg(child, 0) == 0, DispatchTime.now() < deadline { usleep(50_000) }
            killpg(child, SIGKILL)
        } else {
            // 正常結束也清掉指令留下的子程序，與 TaskCheckRunner 相同。
            killpg(child, SIGTERM)
        }

        var status: Int32 = 0
        while waitpid(child, &status, 0) == -1, errno == EINTR {}
        if reader.wait(timeout: .now() + drainGracePeriod) == .timedOut {
            capture.stop()
            reader.wait()
        }
        close(readFD)

        let tail = capture.text
        if didTimeOut { return .timedOut(outputTail: tail) }
        let signal = status & 0x7f
        if signal == 0 {
            let exitCode = (status >> 8) & 0xff
            return exitCode == 0 ? .succeeded : .failed(exitCode: exitCode, outputTail: tail)
        }
        // 被訊號結束記為 128＋訊號編號，與 Shell 的 $? 相同。
        return .failed(exitCode: 128 + signal, outputTail: tail)
    }

    private struct SpawnFailure: Error { let message: String }

    /// 用 posix_spawn 啟動：SETSID 讓主程序自成 session 與群組（pgid＝pid），逾時時可用 killpg 一次結束整串；
    /// 同時避免 `-i` 的 login shell 自行開 job control。與 TaskCheckRunner 的做法一致。
    private static func spawn(
        shell: ShellInvocation, command: String, worktree: String,
        environment: [String: String], outputFD: Int32
    ) -> Result<pid_t, SpawnFailure> {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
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
        posix_spawn_file_actions_addchdir_np(&actions, worktree)

        let merged = InheritedSessionEnvironment.removingControlVariables(
            from: ProcessInfo.processInfo.environment.merging(environment) { _, planned in planned })
        let argv = ([shell.executable] + shell.argumentsBeforeCommand + [command]).map { strdup($0) } + [nil]
        let envp = merged.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        var pid: pid_t = 0
        let error = posix_spawn(&pid, shell.executable, &actions, &attributes, argv, envp)
        guard error == 0 else {
            return .failure(SpawnFailure(message: "無法啟動 \(shell.executable)：\(String(cString: strerror(error)))"))
        }
        return .success(pid)
    }

    private static func dispatchInterval(_ duration: Duration) -> DispatchTimeInterval {
        let components = duration.components
        let milliseconds = components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000
        return .milliseconds(Int(min(milliseconds, Int64(Int.max))))
    }
}

/// `OutputTail` 是值型別；讀取執行緒與結束後取用在不同執行緒，用鎖保護。
private final class TailCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var tail = OutputTail()
    private var stopRequested = false

    /// 讀到管線關閉為止；`stop()` 後在下一次逾時檢查時離開（背景子程序握著管線時用）。
    func drain(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, 100)
            if ready > 0 {
                let count = read(fd, &buffer, buffer.count)
                if count > 0 {
                    lock.lock()
                    tail.append(buffer[..<count])
                    lock.unlock()
                } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                    return
                }
            } else if ready < 0 && errno != EINTR {
                return
            }
            lock.lock()
            let shouldStop = stopRequested
            lock.unlock()
            if shouldStop && ready <= 0 { return }
        }
    }

    func stop() {
        lock.lock()
        stopRequested = true
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return tail.text
    }
}
