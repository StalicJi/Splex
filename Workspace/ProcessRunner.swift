import Foundation

struct ProcessResult: Sendable, Equatable {
    let exitCode: Int32
    let standardOutput: String
    let standardError: String
}

enum ProcessRunnerError: Error, Equatable {
    case launchFailed(String)
    case timedOut
}

protocol ProcessRunning: Sendable {
    /// `environment` 為 nil 時繼承 App 的環境；有值時整組取代。
    func run(_ executable: URL, _ arguments: [String], environment: [String: String]?, timeout: Duration) async throws -> ProcessResult
}

extension ProcessRunning {
    func run(_ executable: URL, _ arguments: [String], timeout: Duration) async throws -> ProcessResult {
        try await run(executable, arguments, environment: nil, timeout: timeout)
    }
}

/// 執行外部程式並收集輸出。
///
/// 非 0 結束碼照常回傳，由呼叫端判斷；逾時會結束子程序並丟 `.timedOut`；
/// 所在 Task 被取消時結束子程序並丟 `CancellationError`，不會留下殘留程序。
struct ProcessRunner: ProcessRunning {
    func run(_ executable: URL, _ arguments: [String], environment: [String: String]?, timeout: Duration) async throws -> ProcessResult {
        try await run(executable, arguments, environment: environment, currentDirectory: nil, timeout: timeout)
    }

    func run(_ executable: URL, _ arguments: [String], environment: [String: String]?,
             currentDirectory: URL?, timeout: Duration) async throws -> ProcessResult {
        let handle = ProcessHandle()
        let timer = Task {
            try await Task.sleep(for: timeout)
            handle.expire()
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try Self.runBlocking(executable, arguments, environment: environment,
                                             currentDirectory: currentDirectory, handle: handle)
                    })
                }
            }
        } onCancel: {
            handle.cancel()
        }
    }

    private static func runBlocking(_ executable: URL, _ arguments: [String], environment: [String: String]?,
                                    currentDirectory: URL?, handle: ProcessHandle) throws -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        if let environment { process.environment = environment }
        let standardOutput = Pipe()
        let standardError = Pipe()
        process.standardOutput = standardOutput
        process.standardError = standardError
        process.standardInput = FileHandle.nullDevice

        guard handle.attach(process) else { throw CancellationError() }
        do {
            try process.run()
        } catch {
            throw ProcessRunnerError.launchFailed(error.localizedDescription)
        }
        // attach 之後、run() 回來之前被取消或逾時時，`end()` 看到的程序還沒在跑，不會結束它；
        // 不補這一步，子程序會照常跑完（逾時的話可能永遠等下去）。run() 回來後 isRunning 已是 true，
        // 之後才到的取消由 `end()` 結束，兩邊不會漏。
        if handle.endReason != nil { process.terminate() }

        // 兩條 pipe 都要同時讀，任何一條緩衝區塞滿都會卡住子程序。
        let errorData = DataBox()
        let errorReading = DispatchGroup()
        errorReading.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errorData.data = standardError.fileHandleForReading.readDataToEndOfFile()
            errorReading.leave()
        }
        let outputData = standardOutput.fileHandleForReading.readDataToEndOfFile()
        errorReading.wait()
        process.waitUntilExit()

        switch handle.endReason {
        case .timedOut: throw ProcessRunnerError.timedOut
        case .cancelled: throw CancellationError()
        case nil: break
        }
        return ProcessResult(
            exitCode: process.terminationStatus,
            standardOutput: String(decoding: outputData, as: UTF8.self),
            standardError: String(decoding: errorData.data, as: UTF8.self))
    }
}

private final class ProcessHandle: @unchecked Sendable {
    enum EndReason { case cancelled, timedOut }

    private let lock = NSLock()
    private var process: Process?
    private var reason: EndReason?

    var endReason: EndReason? { locked { reason } }

    /// 已經被取消或逾時時回傳 false，呼叫端就不啟動子程序。
    func attach(_ process: Process) -> Bool {
        locked {
            self.process = process
            return reason == nil
        }
    }

    func cancel() { end(.cancelled) }

    func expire() { end(.timedOut) }

    /// 先到的原因為準（取消後才逾時，仍視為取消）。
    private func end(_ newReason: EndReason) {
        let running: Process? = locked {
            if reason == nil { reason = newReason }
            return process
        }
        if let running, running.isRunning { running.terminate() }
    }

    // NSLocking.withLock 需要 macOS 14。
    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}
