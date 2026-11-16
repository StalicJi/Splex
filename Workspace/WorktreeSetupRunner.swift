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

        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell.executable)
        process.arguments = shell.argumentsBeforeCommand + [command]
        process.currentDirectoryURL = URL(fileURLWithPath: worktree, isDirectory: true)
        process.environment = InheritedSessionEnvironment.removingControlVariables(
            from: ProcessInfo.processInfo.environment.merging(environment) { _, planned in planned })
        process.standardInput = FileHandle.nullDevice

        // stdout 與 stderr 併進同一條管線，在背景持續讀取，避免輸出過多塞滿管線。
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let capture = TailCapture()
        let reachedEndOfOutput = DispatchSemaphore(value: 0)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                reachedEndOfOutput.signal()
            } else {
                capture.append(chunk)
            }
        }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return .couldNotStart("無法啟動初始化指令：\(error.localizedDescription)")
        }
        try? pipe.fileHandleForWriting.close()

        var didTimeOut = false
        if exited.wait(timeout: .now() + dispatchInterval(timeout)) == .timedOut {
            didTimeOut = true
            process.terminate()
            if exited.wait(timeout: .now() + killGracePeriod) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                exited.wait()
            }
        }
        if reachedEndOfOutput.wait(timeout: .now() + drainGracePeriod) == .timedOut {
            pipe.fileHandleForReading.readabilityHandler = nil
        }

        let tail = capture.text
        if didTimeOut { return .timedOut(outputTail: tail) }
        if process.terminationReason == .exit && process.terminationStatus == 0 { return .succeeded }
        return .failed(exitCode: process.terminationStatus, outputTail: tail)
    }

    private static func dispatchInterval(_ duration: Duration) -> DispatchTimeInterval {
        let components = duration.components
        let milliseconds = components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000
        return .milliseconds(Int(min(milliseconds, Int64(Int.max))))
    }
}

/// `OutputTail` 是值型別；讀取回呼與結束後取用在不同執行緒，用鎖保護。
private final class TailCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var tail = OutputTail()

    func append(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        tail.append(ArraySlice(data))
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return tail.text
    }
}
