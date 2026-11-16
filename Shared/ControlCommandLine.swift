import Foundation

/// 任務描述從哪裡來；`.text` 是 `--prompt` 的內容，呼叫端照 UTF-8 轉成 bytes 即可。
enum PromptSource: Sendable, Equatable {
    case text(String)
    case file(String)
    case standardInput
}

enum ParseOutcome: Sendable, Equatable {
    case request(ControlCommand, json: Bool)
    case help(String)
    case version(String)
    /// `splex usage record-claude`：從 stdin 讀 statusline JSON 記錄 Claude 用量，不需要 Splex 服務。
    case recordClaudeUsage
    /// `json` 是 argv 裡有沒有 `--json` 旗標（當成選項值的 `--json` 不算），讓 main 決定錯誤用哪種格式輸出。
    case usageError(String, json: Bool)
}

/// `splex` 命令列的純函式：argv → 指令、回應 → 輸出文字與結束碼。
/// 主要讀者是 Splex 終端機裡的 claude，所以輸出欄位與說明文字的措辭都要穩定。
enum ControlCommandLine {
    // MARK: - 解析

    private struct UsageError: Error {
        var message: String
    }

    /// 解析後的 argv：位置參數、帶值的選項與全域旗標。
    private struct ParsedArguments {
        var words: [String] = []
        var options: [String: String] = [:]
        var json = false
        var wantsHelp = false
        var wantsVersion = false
        var firstError: String?
    }

    private static let valueOptions: Set<String> = ["--name", "--prompt", "--prompt-file", "--base", "--repo", "--agent", "--timeout", "--message", "--message-file"]
    private static let newOptions: Set<String> = ["--name", "--prompt", "--prompt-file", "--base", "--repo", "--agent"]
    private static let sendOptions: Set<String> = ["--message", "--message-file"]
    private static let subcommands = ["new", "list", "status", "wait", "submit", "send", "close"]
    private static let maxNameLength = 100

    static func parse(arguments: [String], cwd: String, readPrompt: (PromptSource) throws -> Data) -> ParseOutcome {
        let parsed = scan(arguments)
        if parsed.wantsHelp {
            return .help(helpTopic(for: parsed.words))
        }
        if parsed.wantsVersion {
            return .version("splex \(ControlProtocol.cliVersion)（協定 \(ControlProtocol.version)）")
        }
        do {
            if let message = parsed.firstError { throw UsageError(message: message) }
            if let outcome = try usageOutcome(from: parsed) { return outcome }
            let command = try makeCommand(from: parsed, cwd: cwd, readPrompt: readPrompt)
            return .request(command, json: parsed.json)
        } catch let error as UsageError {
            return .usageError(error.message, json: parsed.json)
        } catch {
            return .usageError(error.localizedDescription, json: parsed.json)
        }
    }

    /// 依序掃過 argv：帶值的選項一律吃掉下一個參數（所以 `--prompt-file -` 的 `-`、`--timeout -1` 的 `-1` 都是值），
    /// 錯誤只記第一個並繼續掃，讓後面的 `--help` 仍然有效。
    private static func scan(_ arguments: [String]) -> ParsedArguments {
        var parsed = ParsedArguments()
        func fail(_ message: String) {
            if parsed.firstError == nil { parsed.firstError = message }
        }
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            index += 1
            switch argument {
            case "--json": parsed.json = true
            case "--help", "-h": parsed.wantsHelp = true
            case "--version": parsed.wantsVersion = true
            default:
                guard argument.hasPrefix("-"), argument != "-" else {
                    parsed.words.append(argument)
                    continue
                }
                var option = argument
                var value: String?
                if let equals = argument.firstIndex(of: "=") {
                    option = String(argument[..<equals])
                    value = String(argument[argument.index(after: equals)...])
                }
                guard valueOptions.contains(option) else {
                    fail("不認得的選項：\(option)")
                    continue
                }
                if value == nil {
                    guard index < arguments.count else {
                        fail("\(option) 後面要接一個值")
                        continue
                    }
                    value = arguments[index]
                    index += 1
                }
                if parsed.options[option] != nil {
                    fail("\(option) 只能給一次")
                }
                parsed.options[option] = value
            }
        }
        return parsed
    }

    private static func helpTopic(for words: [String]) -> String {
        guard words.count >= 2, words[0] == "task" else { return helpText }
        return commandHelp("task \(words[1])") ?? helpText
    }

    /// `usage` 是本機指令，不送請求給 Splex；不是 `usage` 開頭就回 nil 交給一般流程。
    private static func usageOutcome(from parsed: ParsedArguments) throws -> ParseOutcome? {
        guard parsed.words.first == "usage" else { return nil }
        guard parsed.words.count == 2, parsed.words[1] == "record-claude", parsed.options.isEmpty else {
            let subcommand = parsed.words.dropFirst().joined(separator: " ")
            throw UsageError(message: "不認得的子指令：usage \(subcommand)。用法見 splex --help")
        }
        return .recordClaudeUsage
    }

    private static func makeCommand(
        from parsed: ParsedArguments,
        cwd: String,
        readPrompt: (PromptSource) throws -> Data
    ) throws -> ControlCommand {
        guard let first = parsed.words.first else {
            throw UsageError(message: "缺少指令。用法見 splex --help")
        }
        guard first == "task" else {
            throw UsageError(message: "不認得的指令：\(first)。用法見 splex --help")
        }
        guard parsed.words.count >= 2 else {
            throw UsageError(message: "缺少子指令（new、list、status、wait、submit、send、close）。用法見 splex --help")
        }
        let subcommand = parsed.words[1]
        guard subcommands.contains(subcommand) else {
            throw UsageError(message: "不認得的子指令：task \(subcommand)。用法見 splex --help")
        }
        let operands = Array(parsed.words.dropFirst(2))
        let allowed: Set<String> = switch subcommand {
        case "new": newOptions
        case "wait": ["--timeout"]
        case "send": sendOptions
        default: []
        }
        if let extra = parsed.options.keys.sorted().first(where: { !allowed.contains($0) }) {
            throw usage("task \(subcommand) 不接受 \(extra)", command: subcommand)
        }

        switch subcommand {
        case "new":
            guard operands.isEmpty else {
                throw usage("task new 不接受位置參數：\(operands[0])；名稱與描述請用 --name 與 --prompt-file", command: "new")
            }
            return try makeTaskNew(options: parsed.options, cwd: cwd, readPrompt: readPrompt)
        case "list":
            guard operands.isEmpty else { throw usage("task list 不接受參數：\(operands[0])", command: "list") }
            return .taskList
        case "status":
            guard operands.count == 1 else { throw usage("task status 要給剛好一個任務 ID", command: "status") }
            return .taskStatus(id: operands[0])
        case "submit":
            return .taskSubmit(id: try singleID(operands, subcommand: "submit"))
        case "close":
            return .taskClose(id: try singleID(operands, subcommand: "close"))
        case "send":
            let id = try singleID(operands, subcommand: "send")
            return .taskSend(id: id, message: try makeSendMessage(options: parsed.options, cwd: cwd, readPrompt: readPrompt))
        default:
            return try makeTaskWait(ids: operands, timeoutText: parsed.options["--timeout"])
        }
    }

    private static func usage(_ message: String, command: String) -> UsageError {
        UsageError(message: "\(message)\n用法見 splex task \(command) --help")
    }

    private static let heredocExample = """
        範例：
          splex task new --name fix-login --prompt-file - <<'EOF'
          修正登入頁在 Safari 上按 Enter 沒反應的問題
          EOF
        """

    private static func makeTaskNew(
        options: [String: String],
        cwd: String,
        readPrompt: (PromptSource) throws -> Data
    ) throws -> ControlCommand {
        let name = try validatedName(options["--name"])
        let source: PromptSource
        switch (options["--prompt"], options["--prompt-file"]) {
        case (nil, nil):
            throw UsageError(message: "必須用 --prompt 或 --prompt-file 給任務描述。\n\(heredocExample)")
        case (.some, .some):
            throw UsageError(message: "--prompt 與 --prompt-file 只能擇一。\n\(heredocExample)")
        case (let text?, nil):
            source = .text(text)
        case (nil, let path?):
            guard !path.isEmpty else { throw usage("--prompt-file 不能是空字串", command: "new") }
            source = path == "-" ? .standardInput : .file(absolutePath(path, cwd: cwd))
        }
        let prompt = try validatedPrompt(source: source, readPrompt: readPrompt)
        let base = options["--base"]
        if base?.isEmpty == true { throw usage("--base 不能是空字串", command: "new") }
        let repo = options["--repo"]
        if repo?.isEmpty == true { throw usage("--repo 不能是空字串", command: "new") }
        let agentType = try validatedAgent(options["--agent"])
        return .taskNew(TaskNewArguments(
            name: name, prompt: prompt, base: base, repo: repo.map { absolutePath($0, cwd: cwd) }, agentType: agentType))
    }

    private static func singleID(_ operands: [String], subcommand: String) throws -> String {
        guard operands.count == 1 else { throw usage("task \(subcommand) 要給剛好一個任務 ID", command: subcommand) }
        return operands[0]
    }

    private static let sendExample = """
        範例：
          splex task send <ID> --message-file - <<'EOF'
          請補上登入失敗的測試
          EOF
        """

    /// `--message` 與 `--message-file` 的規則和 `task new` 的描述一致：擇一、`-` 讀 stdin、最多 64 KiB。
    private static func makeSendMessage(
        options: [String: String],
        cwd: String,
        readPrompt: (PromptSource) throws -> Data
    ) throws -> String {
        let source: PromptSource
        switch (options["--message"], options["--message-file"]) {
        case (nil, nil):
            throw UsageError(message: "必須用 --message 或 --message-file 給要傳的訊息。\n\(sendExample)")
        case (.some, .some):
            throw UsageError(message: "--message 與 --message-file 只能擇一。\n\(sendExample)")
        case (let text?, nil):
            source = .text(text)
        case (nil, let path?):
            guard !path.isEmpty else { throw usage("--message-file 不能是空字串", command: "send") }
            source = path == "-" ? .standardInput : .file(absolutePath(path, cwd: cwd))
        }
        return try validatedPrompt(
            source: source, readPrompt: readPrompt,
            label: "訊息", command: "send", blankMessage: "訊息是空白。\n\(sendExample)")
    }

    private static func validatedAgent(_ rawAgent: String?) throws -> TaskAgent {
        guard let rawAgent else { return .claude }
        guard let agent = TaskAgent(rawValue: rawAgent) else {
            let available = TaskAgent.allCases.map(\.rawValue).joined(separator: "、")
            throw usage("--agent 只能是 \(available)（收到「\(rawAgent)」）", command: "new")
        }
        return agent
    }

    private static func validatedName(_ rawName: String?) throws -> String {
        guard let rawName else {
            throw UsageError(message: "必須用 --name 給任務名稱（建議用英文，例如 --name fix-login）。\n\(heredocExample)")
        }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { throw usage("名稱不能是空白", command: "new") }
        if name.count > maxNameLength {
            throw usage("名稱最多 \(maxNameLength) 個字元（目前 \(name.count) 個）", command: "new")
        }
        if name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            throw usage("名稱不能含換行、tab 等控制字元", command: "new")
        }
        return name
    }

    /// 描述照原樣送出（不去頭尾空白），只在本機擋掉空白、超過 64 KiB 與不是 UTF-8 的內容。
    /// `task send` 的訊息沿用同一套規則，用 `label`、`command`、`blankMessage` 換掉錯誤訊息的措辭。
    private static func validatedPrompt(
        source: PromptSource,
        readPrompt: (PromptSource) throws -> Data,
        label: String = "描述",
        command: String = "new",
        blankMessage: String? = nil
    ) throws -> String {
        let data: Data
        do {
            data = try readPrompt(source)
        } catch {
            throw UsageError(message: "無法讀取\(label)（\(describe(source))）：\(error.localizedDescription)")
        }
        if data.count > ControlProtocol.maxPromptBytes {
            throw usage("\(label)超過 64 KiB（上限 \(ControlProtocol.maxPromptBytes) bytes）", command: command)
        }
        guard let prompt = String(data: data, encoding: .utf8) else {
            throw usage("\(label)必須是 UTF-8 文字", command: command)
        }
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw UsageError(message: blankMessage ?? "任務描述是空白。\n\(heredocExample)")
        }
        return prompt
    }

    private static func describe(_ source: PromptSource) -> String {
        switch source {
        case .text: "--prompt"
        case .file(let path): path
        case .standardInput: "stdin"
        }
    }

    private static func makeTaskWait(ids: [String], timeoutText: String?) throws -> ControlCommand {
        var seen = Set<String>()
        let uniqueIDs = ids.filter { seen.insert($0).inserted }
        if uniqueIDs.isEmpty { throw usage("task wait 至少要給一個任務 ID", command: "wait") }
        if uniqueIDs.count > ControlProtocol.maxWaitIDs {
            throw usage("task wait 最多 \(ControlProtocol.maxWaitIDs) 個任務 ID（去掉重複後有 \(uniqueIDs.count) 個）", command: "wait")
        }
        var timeout = ControlProtocol.defaultWaitTimeout
        if let timeoutText {
            guard let value = Int(timeoutText), (0...ControlProtocol.maxWaitTimeout).contains(value) else {
                throw usage("--timeout 必須是 0–\(ControlProtocol.maxWaitTimeout) 的整數秒數（收到 \(timeoutText)）", command: "wait")
            }
            timeout = value
        }
        return .taskWait(ids: uniqueIDs, timeout: timeout)
    }

    /// 純字串運算，不碰檔案系統；`..` 與 `.` 也一併整理掉。
    private static func absolutePath(_ path: String, cwd: String) -> String {
        let base = URL(fileURLWithPath: cwd, isDirectory: true)
        return URL(fileURLWithPath: path, isDirectory: false, relativeTo: base).standardizedFileURL.path
    }

    // MARK: - 輸出

    private static let listHeader = ["id", "name", "state", "agent", "reason", "openedBy", "agentType"]
    private static let goneDescription = "已不在清單（可能已合併或丟棄，或 ID 有誤）"
    private static let foregroundWaitTimeout = 540
    private static let userActionAdvice = "若 wait 返回時有任務是 waiting、unknown 或 starting，代表它在等使用者到 Splex 處理：請告訴使用者是哪個任務、原因（reason 欄），不要馬上對這些任務再呼叫 wait（會立刻返回）。"
    /// 原文來自 spec 4.4；Ruling 10 補上 Bash 工具預設 120 秒逾時的寫法。
    private static let newTaskNote = "審閱與合併由使用者在 Splex 操作。在 Claude Code 裡請用背景執行 wait，或讓 --timeout 小於 Bash 工具的逾時，逾時（結束碼 4）後再呼叫一次。前景執行時請把 Bash 工具的 timeout 設成 600000（10 分鐘），--timeout 用 540。\(Self.userActionAdvice)"
    private static func codexTaskNote(id: String) -> String {
        "已交給 codex。codex 在等授權時 Splex 看不出來，wait 可能等到逾時。請回報任務 ID，結果由使用者在 Splex 審閱；需要時用 splex task status \(id) 查詢。"
    }

    /// CLI 自己產生的錯誤（參數錯誤、連不到 Splex），格式與結束碼和 App 回的失敗一致：
    /// JSON 模式在 stdout 寫一行 `{"ok":false,"error":…}`、stderr 空；文字模式在 stderr 寫 `splex: <message>`。
    static func renderLocalError(_ code: ControlErrorCode, message: String, json: Bool) -> (stdout: String, stderr: String, exitCode: Int32) {
        render(.failure(code, message), json: json)
    }

    /// 結束碼依 spec 4.4：Splex 拒絕 1、參數錯誤 2、連不到或忙碌 3、`wait` 逾時 4。
    static func render(_ response: ControlResponse, json: Bool) -> (stdout: String, stderr: String, exitCode: Int32) {
        let exitCode = exitCode(for: response)
        if json {
            return (jsonLine(response), "", exitCode)
        }
        switch response {
        case .task(let task):
            return (keyValueLines(task), "", exitCode)
        case .tasks(let tasks):
            return (table(tasks), "", exitCode)
        case .wait(let result):
            let goneLines = result.gone.map { "gone\t\(escapeField($0))\t\(goneDescription)\n" }.joined()
            let stderr = result.timedOut
                ? "splex: 等待逾時，上面是每個任務當下的狀態；要繼續等就再執行一次同樣的 wait。\n"
                : ""
            return (table(result.tasks) + goneLines, stderr, exitCode)
        case .closed(let result):
            let warning = result.warning.map { "warning\t\(escapeField($0))\n" } ?? ""
            return ("closed\t\(escapeField(result.id))\nbranch\t\(escapeField(result.branch))\n\(warning)", "", exitCode)
        case .failure(_, let message):
            return ("", "splex: \(message)\n", exitCode)
        }
    }

    private static func exitCode(for response: ControlResponse) -> Int32 {
        switch response {
        case .task, .tasks, .closed: 0
        case .wait(let result): result.timedOut ? 4 : 0
        case .failure(.usageError, _): 2
        case .failure(.busy, _), .failure(.connectionFailed, _): 3
        case .failure: 1
        }
    }

    private static func jsonLine(_ response: ControlResponse) -> String {
        guard let data = try? ControlProtocol.makeEncoder().encode(response),
              let text = String(data: data, encoding: .utf8) else {
            return #"{"error":{"code":"internal","message":"無法把回應編碼成 JSON"},"ok":false}"# + "\n"
        }
        return text + "\n"
    }

    private static func table(_ tasks: [ControlTaskSummary]) -> String {
        let rows = tasks.map { task in
            [task.id, task.name, task.state, task.agent ?? "", task.reason ?? "", task.openedBy?.workspaceName ?? "", task.agentType.rawValue]
                .map(escapeField)
        }
        return ([listHeader] + rows).map { $0.joined(separator: "\t") + "\n" }.joined()
    }

    /// `next`／`note` 只在任務進行中時印出（`task new` 的結果一定是進行中）。
    /// 看不出等授權的 agent（codex）不引導去 `wait`，只留 `note`。
    private static func keyValueLines(_ task: ControlTaskSummary) -> String {
        var pairs: [(String, String)] = [
            ("id", task.id),
            ("name", task.name),
            ("agentType", task.agentType.rawValue),
            ("branch", task.branch),
            ("worktree", task.worktreePath),
            ("state", task.state),
            ("agent", task.agent ?? ""),
            ("reason", task.reason ?? ""),
            ("openedBy", task.openedBy?.workspaceName ?? ""),
            ("createdAt", task.createdAtText),
        ]
        if let port = task.port { pairs.append(("port", String(port))) }
        if let submittedCommit = task.submittedCommit { pairs.append(("submittedCommit", submittedCommit)) }
        if let check = task.check {
            pairs.append(("check", check.outcome))
            if check.stale { pairs.append(("checkStale", "true")) }
            if let failedStep = check.failedStep { pairs.append(("checkFailedStep", failedStep)) }
            if let outputTail = check.outputTail { pairs.append(("checkOutput", outputTail)) }
        }
        if task.state == "working" {
            if task.agentType.reportsWaitingForApproval {
                pairs.append(("next", "splex task wait \(task.id) --timeout \(foregroundWaitTimeout)"))
                pairs.append(("note", newTaskNote))
            } else {
                pairs.append(("note", codexTaskNote(id: task.id)))
            }
        }
        return pairs.map { "\($0.0)\t\(escapeField($0.1))\n" }.joined()
    }

    /// 欄位值裡的 `\`、tab、換行、CR 與其他控制字元寫成字面跳脫，確保一列就是一筆、tab 就是欄位分隔。
    static func escapeField(_ value: String) -> String {
        var escaped = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": escaped += "\\\\"
            case "\t": escaped += "\\t"
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case _ where scalar.properties.generalCategory == .control:
                let hex = String(scalar.value, radix: 16, uppercase: true)
                escaped += "\\u{" + String(repeating: "0", count: max(0, 2 - hex.count)) + hex + "}"
            default:
                escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }

    // MARK: - 說明

    static let helpText = """
        splex：讓 Splex 終端機裡的 claude 開任務、查詢任務，並等待任務的 agent 停下來。
        每個任務有自己的 worktree、task/ branch、Workspace 與 agent（claude 或 codex）。
        \(reviewNotice)

        用法：
        \(usageLines)
          splex <指令> --help
          splex --version
        所有指令都接受 --json，改輸出一行 JSON；需要程式化處理時請用 --json。

        \(newSection)

        \(listSection)

        \(statusSection)

        \(waitSection)

        \(submitSection)

        \(sendSection)

        \(closeSection)

        \(outputSection)

        \(exitCodeSection)

        \(allowlistSection)

        \(usageSection)
        """

    static func commandHelp(_ name: String) -> String? {
        let section: String
        switch name {
        case "task new": section = newSection
        case "task list": section = listSection
        case "task status": section = statusSection
        case "task wait": section = waitSection
        case "task submit": section = submitSection
        case "task send": section = sendSection
        case "task close": section = closeSection
        default: return nil
        }
        return """
            \(section)

            \(reviewNotice)
            加 --json 改輸出一行 JSON；完整說明見 splex --help。

            \(exitCodeSection)

            \(allowlistSection)
            """
    }

    private static let reviewNotice = "本機審閱與合併由使用者在 Splex 操作；CLI 只能送出（push）與在 GitLab 合併後關閉。"

    private static let usageLines = """
          splex task new --name <名稱> (--prompt <文字> | --prompt-file <路徑|->) [--agent claude|codex] [--base <branch>] [--repo <路徑>]
          splex task list
          splex task status <ID>
          splex task wait <ID>… [--timeout <秒>]
          splex task submit <ID>
          splex task send <ID> (--message <文字> | --message-file <路徑|->)
          splex task close <ID>
          splex usage record-claude
        """

    private static let newSection = """
        開任務：splex task new --name <名稱> (--prompt <文字> | --prompt-file <路徑|->) [--agent claude|codex] [--base <branch>] [--repo <路徑>]
          描述請用 --prompt-file - 搭配 heredoc，內容照原樣交給新任務的 agent，不經 shell 跳脫：
            splex task new --name fix-login --prompt-file - <<'EOF'
            修正登入頁在 Safari 上按 Enter 沒反應的問題
            EOF
          --agent 指定任務用哪個 agent 執行：claude 或 codex，不給時是 claude。要交給 codex：
            splex task new --name fix-login --agent codex --prompt-file - <<'EOF'
            修正登入頁在 Safari 的排版問題，完成後執行測試。
            EOF
          codex 卡在授權畫面時，Splex 看到的是忙碌中，wait 不會把它當成停下來，可能等到逾時（結束碼 4）。
          交給 codex 之後回報任務 ID 就好，結果由使用者在 Splex 審閱。
          --prompt 與 --prompt-file 一定要給其中一個；只有 --prompt-file - 會讀 stdin。描述最多 64 KiB。
          名稱建議用英文：名稱裡的英數字會變成 branch（例如 task/fix-login），全是中文時 branch 是日期編號。
          名稱去掉前後空白後 1–100 個字元，不能含換行、tab 等控制字元。
          --repo 預設是目前目錄（在任務的 worktree 裡執行也會落在同一個主 repo）。
          --base 預設是主工作目錄目前的 branch；只能指定主工作目錄的本機 branch，不能用任務 branch。
          由 CLI 開、還沒合併或丟棄的任務最多 5 個。
          task new 中途被中斷（例如 Bash 工具逾時或使用者中斷）時，任務可能已經建立；
          請先執行 splex task list 確認，再決定要不要重開。
          成功時一行一個 key<TAB>value：id、name、agentType、branch、worktree 等，以及（claude 任務才有）可以直接複製的 wait 指令（next）。
        """

    private static let listSection = """
        列出任務：splex task list
          每個任務一列，tab 分隔，第一列是欄名：id、name、state、agent、reason、openedBy、agentType（claude 或 codex，放在最後一欄）。
          openedBy 是開任務的 Workspace 名稱；使用者手動建立的任務是空白。
        """

    private static let statusSection = """
        查任務狀態：splex task status <ID>
          ID 是完整的任務 ID（task new 或 task list 印出的 UUID）。輸出一行一個 key<TAB>value。
          state：working（進行中）、reviewing（等使用者審閱）、awaitingMerge（已送出合併請求，等合併）、missing（worktree、branch 或 Workspace 不見了）、cleanupFailed（合併或丟棄後清理沒做完）。
          agent：running（工作中）、idle（閒置）、waiting（在等使用者，reason 說明原因）、
                 unknown（讀不到 agent 的狀態）、starting（agent 尚未啟動）、exited（沒有執行中的 agent，終端機回到 shell）。
          其他欄位（沒有值時整列省略）：
            port（任務的開發 port）、submittedCommit（送出合併請求時的 commit）、
            check（最近一次自動檢查的結果）、checkStale（只在檢查結果已過期時出現，值為 true）、
            checkFailedStep（失敗的步驟名稱）、checkOutput（失敗輸出的尾段，換行寫成 \\n）。
        """

    private static let waitSection = """
        等待任務：splex task wait <ID>… [--timeout <秒>]
          等到每個任務的 agent 停下來（閒置、在等使用者、已結束，或任務離開進行中）才返回，並印出每個任務最後的狀態。
          一次可以給 1～32 個 ID；已不在清單的任務（可能已合併或丟棄，或 ID 有誤）列為 gone。
          --timeout 預設 1800 秒，範圍 0–86400，0 表示立刻檢查一次。逾時時結束碼 4，仍印出每個任務當下的狀態。
          在 Claude Code 裡請用背景執行：Bash 工具設定 run_in_background: true，再執行
            splex task wait <ID> <ID>
          若在前景執行，--timeout 要小於 Bash 工具的逾時，結束碼 4 時再呼叫一次。
          Bash 工具預設 120 秒就逾時，前景執行時請把 Bash 工具的 timeout 設成 600000（10 分鐘），--timeout 用 540：
            splex task wait <ID> --timeout 540
          \(userActionAdvice)
        """

    private static let supervisorOnlyNotice = "只有開這個任務的主管 Workspace 能使用 submit、send、close；其他 Workspace 會被拒絕。"

    private static let submitSection = """
        送出合併請求：splex task submit <ID>
          把任務 branch 推上去並建立合併請求，成功後任務進入 awaitingMerge。輸出同 status，一行一個 key<TAB>value。
          \(supervisorOnlyNotice)
        \(errorCodeLines)
        """

    private static let sendSection = """
        傳訊息給任務的 agent：splex task send <ID> (--message <文字> | --message-file <路徑|->)
          訊息請用 --message-file - 搭配 heredoc，內容照原樣交給 agent，不經 shell 跳脫：
            splex task send <ID> --message-file - <<'EOF'
            請補上登入失敗的測試
            EOF
          --message 與 --message-file 一定要給其中一個；只有 --message-file - 會讀 stdin。訊息最多 64 KiB。
          成功時輸出同 status，一行一個 key<TAB>value。
          \(supervisorOnlyNotice)
        \(errorCodeLines)
        """

    private static let closeSection = """
        關閉已合併的任務：splex task close <ID>
          確認任務 branch 已在 GitLab 合併後，清理 worktree 與 Workspace。
          成功時輸出兩行：closed<TAB><ID> 與 branch<TAB><branch>。
          MR 已合併但 Splex 清理未完成時多一行 warning<TAB><說明>，請轉告使用者到 Splex 重試清理。
          \(supervisorOnlyNotice)
        \(errorCodeLines)
        """

    private static let errorCodeLines = """
        這三個指令的錯誤碼（寫在 stderr 的「splex: 」之後；加 --json 時在 error.code）：
          wrong_state        任務目前的狀態不能做這個動作
          checks_not_passed  自動檢查還沒通過（或結果已過期），不能送出
          not_merged         branch 還沒在 GitLab 合併，不能關閉
          setup_failed       任務的環境初始化沒完成
          gitlab_failed      呼叫 GitLab 失敗（例如推送或建立合併請求）
        """

    private static let outputSection = #"""
        輸出：
          預設是固定欄位文字：list 與 wait 為 tab 分隔、第一列是欄名；new、status、submit、send 一行一個 key<TAB>value；close 輸出 closed 與 branch 兩行（清理未完成時多一行 warning）。
          欄位裡的 \、tab、換行、CR 與其他控制字元會寫成 \\、\t、\n、\r、\u{XX} 這種字面字串，不做寬度對齊。
          需要程式化處理時請加 --json：stdout 是一行 JSON（失敗時也是），stderr 不另外輸出。
          文字模式的錯誤寫到 stderr，第一行以「splex: 」開頭。
        """#

    private static let exitCodeSection = """
        結束碼：
          0  成功（wait：全部停下來，包括全部都已不在清單）
          1  Splex 拒絕請求（例如名稱或基底不合規則、CLI 任務已達上限、找不到任務、沒有授權、狀態不符、檢查未通過、尚未合併）
          2  參數錯誤（CLI 自己檢查，沒有送出請求）
          3  連不到 Splex，或 Splex 忙碌中
          4  wait 逾時
        """

    private static let usageSection = """
        記錄 Claude 用量：splex usage record-claude
          給 Claude Code statusline 用：從 stdin 讀 statusline 的 JSON，把 rate_limits 合併進 ~/.claude/splex-usage.json。
          不需要 Splex 服務，不輸出任何文字，結束碼一律 0；通常由 Splex 產生的 statusline 腳本呼叫，不必手動執行。
        """

    private static let allowlistSection = """
        Claude Code 允許清單：
          建議只把下列規則加進允許清單：
            Bash(splex task list:*)
            Bash(splex task status:*)
            Bash(splex task wait:*)
          task new 請保留詢問，因為新任務會把描述交給一個新的 agent（claude 或 codex）執行。
          splex task submit／send／close 會 push、對 agent 輸入文字，請保留確認，不要加入允許清單。
        不要印出或寫下 SPLEX_SESSION_TOKEN（這個終端機連到 Splex 的憑證）。
        """
}
