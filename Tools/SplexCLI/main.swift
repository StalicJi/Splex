import Foundation

/// `splex`：把 argv 變成一行請求送給 Splex，再把回應印出來。規則都在 App 與 Shared，這裡只負責接線。
enum SplexCommand {
    /// spec 5：App 沒有提供服務時不注入 `SPLEX_SOCKET`／`SPLEX_SESSION_TOKEN`。
    private static let missingServiceMessage = "這個終端機沒有可用的 Splex 服務（不是 Splex 終端機，或同一版本的另一個 Splex 正在服務）"

    /// 先解析再看環境變數，所以 `--help`、`--version` 與參數錯誤不需要 Splex 終端機。
    static func run(arguments: [String], environment: [String: String], cwd: String) -> (stdout: String, stderr: String, exitCode: Int32) {
        switch ControlCommandLine.parse(arguments: arguments, cwd: cwd, readPrompt: readPrompt) {
        case .help(let text), .version(let text):
            return (text + "\n", "", 0)
        case .usageError(let message, let json):
            return ControlCommandLine.renderLocalError(.usageError, message: message, json: json)
        case .recordClaudeUsage:
            recordClaudeUsage(environment: environment)
            return ("", "", 0)
        case .request(let command, let json):
            guard let socketPath = environment["SPLEX_SOCKET"], !socketPath.isEmpty,
                  let token = environment["SPLEX_SESSION_TOKEN"], !token.isEmpty else {
                return ControlCommandLine.renderLocalError(.connectionFailed, message: missingServiceMessage, json: json)
            }
            let request = ControlRequest(version: ControlProtocol.version, token: token, cwd: cwd, command: command)
            switch ControlClient.send(request, socketPath: socketPath) {
            case .success(let response):
                return ControlCommandLine.render(response, json: json)
            case .failure(let failure):
                return ControlCommandLine.renderLocalError(.connectionFailed, message: failure.message, json: json)
            }
        }
    }

    /// statusline 的 stdout 會顯示在 claude 畫面上，所以不論成敗都不輸出；超過上限的輸入不記錄。
    private static func recordClaudeUsage(environment: [String: String]) {
        guard let input = try? readLimited(FileHandle.standardInput),
              input.count <= ControlProtocol.maxPromptBytes else { return }
        ClaudeUsageRecorder.record(
            statusLineInput: input, snapshotURL: ClaudeUsageRecorder.snapshotURL(environment: environment), now: Date())
    }

    private static func readPrompt(_ source: PromptSource) throws -> Data {
        switch source {
        case .text(let text):
            return Data(text.utf8)
        case .file(let path):
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            return try readLimited(handle)
        case .standardInput:
            return try readLimited(FileHandle.standardInput)
        }
    }

    /// 最多讀 `maxPromptBytes + 1` bytes：多出的那一個 byte 讓 parse 判斷超過上限，又不必把大檔整個讀進來。
    private static func readLimited(_ handle: FileHandle) throws -> Data {
        let limit = ControlProtocol.maxPromptBytes + 1
        var data = Data()
        while data.count < limit, let chunk = try handle.read(upToCount: limit - data.count), !chunk.isEmpty {
            data.append(chunk)
        }
        return data
    }
}

let output = SplexCommand.run(
    arguments: Array(CommandLine.arguments.dropFirst()),
    environment: ProcessInfo.processInfo.environment,
    cwd: FileManager.default.currentDirectoryPath)
try? FileHandle.standardOutput.write(contentsOf: Data(output.stdout.utf8))
try? FileHandle.standardError.write(contentsOf: Data(output.stderr.utf8))
exit(output.exitCode)
