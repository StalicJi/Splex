import Foundation

struct GitCommandOutput: Sendable {
    let data: Data
    /// 輸出超過上限，只保留前段，子程序已被結束。
    let isTruncated: Bool

    var text: String { String(decoding: data, as: UTF8.self) }
}

/// 執行 `/usr/bin/git` 並收集輸出。
///
/// 每個指令都帶 `--no-pager` 與 `core.quotePath=false`；環境變數 `GIT_OPTIONAL_LOCKS=0` 讓唯讀指令不去更新 index，
/// 避免和同時在跑的 agent 搶鎖，`LC_ALL=C` 讓錯誤訊息固定為英文，才能判斷錯誤種類。
/// Swift Task 被取消時會結束子程序，不會留下殘留的 git 程序。
struct GitCommandRunner: Sendable {
    var executable = URL(fileURLWithPath: "/usr/bin/git")

    /// `isReadOnly` 為 false 時不設 `GIT_OPTIONAL_LOCKS=0`（寫入型指令需要正常取得鎖）；
    /// exit code 在 `acceptedExitCodes` 內視為成功（例如 `git diff --no-index` 有差異時回傳 1）。
    /// 有 `timeout` 時超過秒數就結束 git 並丟 `GitError.commandFailed`；不等輸出讀完，
    /// 因為 hook 之類的孫程序可能還握著輸出管線，讀取會一直卡到它結束。
    func run(
        _ arguments: [String], in directory: String, maxOutputBytes: Int = .max,
        isReadOnly: Bool = true, acceptedExitCodes: Set<Int32> = [0],
        environment: [String: String] = [:], timeout: TimeInterval? = nil
    ) async throws -> GitCommandOutput {
        let handle = ProcessHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let result = ResumeOnce(continuation)
                DispatchQueue.global(qos: .userInitiated).async {
                    result.resume(with: Result {
                        try runBlocking(
                            arguments, in: directory, maxOutputBytes: maxOutputBytes, isReadOnly: isReadOnly,
                            acceptedExitCodes: acceptedExitCodes, environment: environment, handle: handle)
                    })
                }
                if let timeout {
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) {
                        let command = arguments.first.map { "git \($0)" } ?? "git"
                        // 先搶到回傳權再結束 git：反過來的話，結束後的 CancellationError 可能先回傳。
                        let timedOut = result.resume(with: .failure(GitError.commandFailed(
                            stderr: "\(command) 超過 \(Int(timeout.rounded())) 秒沒有完成，已中止（可能是 hook 或網路卡住）。")))
                        if timedOut { handle.cancel() }
                    }
                }
            }
        } onCancel: {
            handle.cancel()
        }
    }

    private func runBlocking(
        _ arguments: [String], in directory: String, maxOutputBytes: Int, isReadOnly: Bool,
        acceptedExitCodes: Set<Int32>, environment extraEnvironment: [String: String], handle: ProcessHandle
    ) throws -> GitCommandOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-C", directory, "--no-pager", "-c", "core.quotePath=false"] + arguments
        var environment = ProcessInfo.processInfo.environment
        if isReadOnly {
            environment["GIT_OPTIONAL_LOCKS"] = "0"
        }
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["LC_ALL"] = "C"
        environment.merge(extraEnvironment) { _, extra in extra }
        process.environment = environment
        let standardOutput = Pipe()
        let standardError = Pipe()
        process.standardOutput = standardOutput
        process.standardError = standardError
        process.standardInput = FileHandle.nullDevice

        guard handle.attach(process) else { throw CancellationError() }
        do {
            try process.run()
        } catch {
            throw GitError.gitNotFound(detail: error.localizedDescription)
        }

        // stderr 在另一條執行緒讀，避免 stderr 的緩衝區滿了卡住子程序。
        let errorData = DataBox()
        let errorReading = DispatchGroup()
        errorReading.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errorData.data = standardError.fileHandleForReading.readDataToEndOfFile()
            errorReading.leave()
        }

        var data = Data()
        var isTruncated = false
        let reader = standardOutput.fileHandleForReading
        while true {
            let chunk = reader.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
            if data.count > maxOutputBytes {
                isTruncated = true
                data = data.prefix(maxOutputBytes)
                process.terminate()
                break
            }
        }
        errorReading.wait()
        process.waitUntilExit()

        if handle.isCancelled { throw CancellationError() }
        if isTruncated { return GitCommandOutput(data: data, isTruncated: true) }
        guard acceptedExitCodes.contains(process.terminationStatus) else {
            throw Self.error(fromStandardError: String(decoding: errorData.data, as: UTF8.self))
        }
        return GitCommandOutput(data: data, isTruncated: false)
    }

    static func error(fromStandardError stderr: String) -> GitError {
        let message = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if message.contains("not a git repository") {
            return .notARepository
        }
        // 沒裝 Command Line Tools 時，/usr/bin/git 只是個轉介程式，會印出 xcrun 的錯誤。
        if message.contains("xcrun: error") || message.contains("invalid active developer path") {
            return .gitNotFound(detail: message.components(separatedBy: "\n").first ?? message)
        }
        return .commandFailed(stderr: message)
    }
}

/// 讓取消動作可以從另一條執行緒結束子程序。
private final class ProcessHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool { locked { cancelled } }

    /// 已經取消時回傳 false，呼叫端就不啟動子程序。
    func attach(_ process: Process) -> Bool {
        locked {
            self.process = process
            return !cancelled
        }
    }

    func cancel() {
        let running: Process? = locked {
            cancelled = true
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

/// 執行完成與逾時兩邊搶著回傳結果，只有先到的那個生效。
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<GitCommandOutput, Error>?

    init(_ continuation: CheckedContinuation<GitCommandOutput, Error>) {
        self.continuation = continuation
    }

    /// 回傳這次有沒有生效（是不是第一個）。
    @discardableResult
    func resume(with result: Result<GitCommandOutput, Error>) -> Bool {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
        return pending != nil
    }
}
