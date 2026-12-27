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
        /// 不帶值的選項（目前只有 `--full-access`）。
        var flags: Set<String> = []
        var json = false
        var wantsHelp = false
        var wantsVersion = false
        var firstError: String?
    }

    /// `task`（開 worktree 的任務）與 `tab`（同目錄的 Tab agent）共用解析與驗證，只有訊息的說法不同。
    private enum CommandGroup: String {
        case task, tab

        /// 接在「給」後面的名詞；英文名詞前後補空白，讓中英文混排好讀。
        var nameTarget: String { self == .task ? "任務名稱" : " Tab agent 名稱" }

        var promptTarget: String { self == .task ? "任務描述" : " Tab agent 的描述" }

        /// 任務由使用者在 Splex 合併；CLI 只能丟棄自己開、已經在 Splex 外合併好的任務（`task discard`）。
        var subcommands: [String] {
            let shared = ["new", "list", "status", "wait"]
            return self == .task ? shared + ["discard"] : shared + ["close"]
        }

        var nameExample: String { self == .task ? "fix-login" : "write-tests" }

        var heredocExample: String {
            switch self {
            case .task:
                """
                範例：
                  splex task new --name fix-login --prompt-file - <<'EOF'
                  修正登入頁在 Safari 上按 Enter 沒反應的問題
                  EOF
                """
            case .tab:
                """
                範例：
                  splex tab new --name write-tests --prompt-file - <<'EOF'
                  幫 LoginViewModel 補單元測試；只改 Tests/ 底下的檔案，不要 commit。
                  EOF
                """
            }
        }
    }

    private static let valueOptions: Set<String> = ["--name", "--prompt", "--prompt-file", "--base", "--repo", "--agent", "--timeout"]
    private static let newOptions: Set<String> = ["--name", "--prompt", "--prompt-file", "--base", "--repo", "--agent"]
    private static let tabNewOptions: Set<String> = ["--name", "--prompt", "--prompt-file", "--agent"]
    private static let departmentSendOptions: Set<String> = ["--to", "--topic", "--thread", "--message", "--message-file", "--kind"]
    private static let flagOptions: Set<String> = ["--full-access"]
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
                if flagOptions.contains(option) {
                    if value != nil { fail("\(option) 不接受值") }
                    if !parsed.flags.insert(option).inserted { fail("\(option) 只能給一次") }
                    continue
                }
                guard valueOptions.contains(option) || (parsed.words.first == "dept" && departmentSendOptions.contains(option)) else {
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
        if words.first == "dept" { return departmentHelp }
        guard words.count >= 2, let group = CommandGroup(rawValue: words[0]) else { return helpText }
        return commandHelp("\(group.rawValue) \(words[1])") ?? helpText
    }

    /// `usage` 是本機指令，不送請求給 Splex；不是 `usage` 開頭就回 nil 交給一般流程。
    private static func usageOutcome(from parsed: ParsedArguments) throws -> ParseOutcome? {
        guard parsed.words.first == "usage" else { return nil }
        guard parsed.words.count == 2, parsed.words[1] == "record-claude", parsed.options.isEmpty, parsed.flags.isEmpty else {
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
        if first == "dept" { return try departmentCommand(from: parsed, cwd: cwd, readMessage: readPrompt) }
        guard let group = CommandGroup(rawValue: first) else {
            throw UsageError(message: "不認得的指令：\(first)。用法見 splex --help")
        }
        guard parsed.words.count >= 2 else {
            throw UsageError(message: "缺少子指令（\(group.subcommands.joined(separator: "、"))）。用法見 splex --help")
        }
        let subcommand = parsed.words[1]
        guard group.subcommands.contains(subcommand) else {
            throw UsageError(message: "不認得的子指令：\(group.rawValue) \(subcommand)。用法見 splex --help")
        }
        let operands = Array(parsed.words.dropFirst(2))
        let allowed: Set<String> = switch subcommand {
        case "new": (group == .task ? newOptions : tabNewOptions).union(flagOptions)
        case "wait": ["--timeout"]
        default: []
        }
        if let extra = parsed.options.keys.sorted().first(where: { !allowed.contains($0) })
            ?? parsed.flags.sorted().first(where: { !allowed.contains($0) }) {
            throw usage("\(group.rawValue) \(subcommand) 不接受 \(extra)", group: group, command: subcommand)
        }

        switch subcommand {
        case "new":
            guard operands.isEmpty else {
                throw usage("\(group.rawValue) new 不接受位置參數：\(operands[0])；名稱與描述請用 --name 與 --prompt-file", group: group, command: "new")
            }
            return try makeNewCommand(
                group: group, options: parsed.options, fullAccess: parsed.flags.contains("--full-access"), cwd: cwd,
                readPrompt: readPrompt)
        case "list":
            guard operands.isEmpty else { throw usage("\(group.rawValue) list 不接受參數：\(operands[0])", group: group, command: "list") }
            return group == .task ? .taskList : .tabList
        case "status":
            guard operands.count == 1 else { throw usage("\(group.rawValue) status 要給剛好一個\(idNoun(group))", group: group, command: "status") }
            return group == .task ? .taskStatus(id: operands[0]) : .tabStatus(id: operands[0])
        case "close":
            guard operands.count == 1 else { throw usage("tab close 要給剛好一個\(idNoun(group))", group: group, command: "close") }
            return .tabClose(id: operands[0])
        case "discard":
            guard operands.count == 1 else { throw usage("task discard 要給剛好一個\(idNoun(group))", group: group, command: "discard") }
            return .taskDiscard(id: operands[0])
        default:
            return try makeWaitCommand(group: group, ids: operands, timeoutText: parsed.options["--timeout"])
        }
    }

    private static func departmentCommand(
        from parsed: ParsedArguments, cwd: String, readMessage: (PromptSource) throws -> Data
    ) throws -> ControlCommand {
        let operands = Array(parsed.words.dropFirst(2))
        let options = parsed.options
        func usage(_ message: String) -> UsageError {
            UsageError(message: "\(message)\n用法見 splex dept --help")
        }
        guard parsed.flags.isEmpty else { throw usage("dept 不接受 \(parsed.flags.sorted().joined(separator: "、"))") }
        switch parsed.words.dropFirst().first {
        case "list" where operands.isEmpty && options.isEmpty:
            return .departmentList
        case "log" where operands.count == 1 && options.isEmpty:
            return .departmentLog(id: operands[0])
        case "send" where operands.isEmpty && Set(options.keys).isSubset(of: departmentSendOptions):
            let topic = options["--topic"]
            let thread = options["--thread"]
            guard let to = options["--to"], !to.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (topic == nil) != (thread == nil) else {
                throw usage("send 要給 --to，並從 --topic、--thread 選一個。")
            }
            if to.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "user", thread == nil {
                throw usage("--to user 要搭配 --thread。")
            }
            let kind: DepartmentSendArguments.Kind
            if let raw = options["--kind"] {
                guard let parsedKind = DepartmentSendArguments.Kind(rawValue: raw) else {
                    throw usage("--kind 要給 ask、reply 或 handoff。")
                }
                kind = parsedKind
            } else {
                kind = topic == nil ? .reply : .handoff
            }
            let source: PromptSource
            switch (options["--message"], options["--message-file"]) {
            case (.some(let message), nil): source = .text(message)
            case (nil, "-"): source = .standardInput
            case (nil, .some(let path)) where !path.isEmpty: source = .file(absolutePath(path, cwd: cwd))
            default: throw usage("send 要從 --message、--message-file 選一個。")
            }
            let data: Data
            do {
                data = try readMessage(source)
            } catch {
                throw usage("無法讀取訊息：\(error.localizedDescription)")
            }
            guard data.count <= ControlProtocol.maxDepartmentMessageBytes,
                  let message = String(data: data, encoding: .utf8),
                  !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw usage("訊息須為 16 KiB 以內的 UTF-8 文字，且不能只有空白。")
            }
            return .departmentSend(DepartmentSendArguments(to: to, topic: topic, thread: thread, message: message, kind: kind))
        default:
            throw usage("dept 接受 list、send 與 log <對話 ID>。")
        }
    }

    private static func usage(_ message: String, group: CommandGroup, command: String) -> UsageError {
        UsageError(message: "\(message)\n用法見 splex \(group.rawValue) \(command) --help")
    }

    /// 接在「個」後面的 ID 名詞；英文名詞前補空白，讓中英文混排好讀。
    private static func idNoun(_ group: CommandGroup) -> String {
        group == .task ? "任務 ID" : " Tab agent ID"
    }

    private static func makeNewCommand(
        group: CommandGroup,
        options: [String: String],
        fullAccess: Bool,
        cwd: String,
        readPrompt: (PromptSource) throws -> Data
    ) throws -> ControlCommand {
        let name = try validatedName(options["--name"], group: group)
        let source: PromptSource
        switch (options["--prompt"], options["--prompt-file"]) {
        case (nil, nil):
            throw UsageError(message: "必須用 --prompt 或 --prompt-file 給\(group.promptTarget)。\n\(group.heredocExample)")
        case (.some, .some):
            throw UsageError(message: "--prompt 與 --prompt-file 只能擇一。\n\(group.heredocExample)")
        case (let text?, nil):
            source = .text(text)
        case (nil, let path?):
            guard !path.isEmpty else { throw usage("--prompt-file 不能是空字串", group: group, command: "new") }
            source = path == "-" ? .standardInput : .file(absolutePath(path, cwd: cwd))
        }
        let prompt = try validatedPrompt(source: source, group: group, readPrompt: readPrompt)
        let agentType = try validatedAgent(options["--agent"], group: group)
        if fullAccess, agentType != .codex {
            throw usage("--full-access 只能搭配 --agent codex", group: group, command: "new")
        }
        guard group == .task else {
            return .tabNew(TabNewArguments(name: name, prompt: prompt, agentType: agentType, fullAccess: fullAccess))
        }
        let base = options["--base"]
        if base?.isEmpty == true { throw usage("--base 不能是空字串", group: group, command: "new") }
        let repo = options["--repo"]
        if repo?.isEmpty == true { throw usage("--repo 不能是空字串", group: group, command: "new") }
        return .taskNew(TaskNewArguments(
            name: name, prompt: prompt, base: base, repo: repo.map { absolutePath($0, cwd: cwd) }, agentType: agentType,
            fullAccess: fullAccess))
    }

    private static func validatedAgent(_ rawAgent: String?, group: CommandGroup) throws -> TaskAgent {
        guard let rawAgent else { return .claude }
        guard let agent = TaskAgent(rawValue: rawAgent) else {
            let available = TaskAgent.allCases.map(\.rawValue).joined(separator: "、")
            throw usage("--agent 只能是 \(available)（收到「\(rawAgent)」）", group: group, command: "new")
        }
        return agent
    }

    private static func validatedName(_ rawName: String?, group: CommandGroup) throws -> String {
        guard let rawName else {
            // tab 的名稱不會變成 branch，所以不建議用英文
            let hint = group == .task ? "建議用英文，例如 --name \(group.nameExample)" : "例如 --name \(group.nameExample)"
            throw UsageError(message: "必須用 --name 給\(group.nameTarget)（\(hint)）。\n\(group.heredocExample)")
        }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { throw usage("名稱不能是空白", group: group, command: "new") }
        if name.count > maxNameLength {
            throw usage("名稱最多 \(maxNameLength) 個字元（目前 \(name.count) 個）", group: group, command: "new")
        }
        if name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            throw usage("名稱不能含換行、tab 等控制字元", group: group, command: "new")
        }
        return name
    }

    /// 描述照原樣送出（不去頭尾空白），只在本機擋掉空白、超過 64 KiB 與不是 UTF-8 的內容。
    private static func validatedPrompt(source: PromptSource, group: CommandGroup, readPrompt: (PromptSource) throws -> Data) throws -> String {
        let data: Data
        do {
            data = try readPrompt(source)
        } catch {
            throw UsageError(message: "無法讀取描述（\(describe(source))）：\(error.localizedDescription)")
        }
        if data.count > ControlProtocol.maxPromptBytes {
            throw usage("描述超過 64 KiB（上限 \(ControlProtocol.maxPromptBytes) bytes）", group: group, command: "new")
        }
        guard let prompt = String(data: data, encoding: .utf8) else {
            throw usage("描述必須是 UTF-8 文字", group: group, command: "new")
        }
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let blank = group == .task ? "任務描述是空白。" : "描述是空白。"
            throw UsageError(message: "\(blank)\n\(group.heredocExample)")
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

    private static func makeWaitCommand(group: CommandGroup, ids: [String], timeoutText: String?) throws -> ControlCommand {
        var seen = Set<String>()
        let uniqueIDs = ids.filter { seen.insert($0).inserted }
        let name = "\(group.rawValue) wait"
        if uniqueIDs.isEmpty { throw usage("\(name) 至少要給一個\(idNoun(group))", group: group, command: "wait") }
        if uniqueIDs.count > ControlProtocol.maxWaitIDs {
            throw usage("\(name) 最多 \(ControlProtocol.maxWaitIDs) 個\(idNoun(group))（去掉重複後有 \(uniqueIDs.count) 個）", group: group, command: "wait")
        }
        var timeout = ControlProtocol.defaultWaitTimeout
        if let timeoutText {
            guard let value = Int(timeoutText), (0...ControlProtocol.maxWaitTimeout).contains(value) else {
                throw usage("--timeout 必須是 0–\(ControlProtocol.maxWaitTimeout) 的整數秒數（收到 \(timeoutText)）", group: group, command: "wait")
            }
            timeout = value
        }
        return group == .task ? .taskWait(ids: uniqueIDs, timeout: timeout) : .tabWait(ids: uniqueIDs, timeout: timeout)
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
    private static let tabListHeader = ["id", "name", "agent", "reason", "workspace", "tab", "openedBy", "agentType"]
    private static let tabGoneDescription = "已不在（窗格已關閉，或 ID 有誤；用 splex tab list 查）"
    private static let backgroundWaitAdvice = "在 Claude Code 裡請用背景執行 wait，或讓 --timeout 小於 Bash 工具的逾時，逾時（結束碼 4）後再呼叫一次。前景執行時請把 Bash 工具的 timeout 設成 600000（10 分鐘），--timeout 用 540。"

    /// `noun` 是「任務」或「Tab agent」；英文名詞前後補空白，讓中英文混排好讀。
    static func userActionAdvice(_ noun: String) -> String {
        let spaced = noun.first?.isASCII == true
        let leading = spaced ? " \(noun)" : noun
        let surrounded = spaced ? " \(noun) " : noun
        return "若 wait 返回時有\(surrounded)是 waiting、unknown 或 starting，代表它在等使用者到 Splex 處理：請告訴使用者是哪個\(leading)、原因（reason 欄），不要馬上對這些\(surrounded)再呼叫 wait（會立刻返回）。"
    }
    /// 原文來自 spec 4.4；Ruling 10 補上 Bash 工具預設 120 秒逾時的寫法。
    /// claude 與 codex 都引導去背景 `wait`，agent 最後的回覆隨輸出回來；codex 另外提醒等授權看不出來。
    private static func newTaskNote(id: String, agentType: TaskAgent) -> String {
        var note = "審閱與合併由使用者在 Splex 操作。\(replyAdvice)\(backgroundWaitAdvice)\(userActionAdvice("任務"))"
        if !agentType.reportsWaitingForApproval {
            note += "codex 在等授權時 Splex 看不出來，wait 可能等到逾時（結束碼 4）；需要時用 splex task status \(id) 查詢。"
        }
        return note
    }

    /// App 組 `tab.new` 回應時用的 `next`／`note`。claude 與 codex 都引導去背景 `wait`：
    /// 背景指令結束時 Claude Code 會叫醒開 Tab 的 agent，它最後的回覆也隨 `wait` 的輸出一起回來。
    static func tabAgentHints(id: String, agentType: TaskAgent, workspaceName: String, tabNumber: Int) -> (next: String?, note: String) {
        let sameDirectory = "新 Tab 和你在同一個目錄、沒有隔離；要隔離請用 splex task new。"
        let reporting = "回報時請告訴使用者是 \(workspaceName) 的第 \(tabNumber) 個 Tab；驗收完、不會再要它修改時，請執行 splex tab close \(id) 關掉它，才會釋出名額。"
        var note = sameDirectory + replyAdvice + backgroundWaitAdvice + userActionAdvice("Tab agent") + reporting
        if !agentType.reportsWaitingForApproval {
            note += "codex 在等授權時 Splex 看不出來，wait 可能等到逾時（結束碼 4）；需要時用 splex tab status \(id) 查詢。"
        }
        return ("splex tab wait \(id) --timeout \(foregroundWaitTimeout)", note)
    }

    /// 和 `AgentSummaries.maxReplyLength` 一致（CLI 不連結 App 的型別，這裡另外寫）。
    private static let replyLengthText = "4000"
    private static let replyBlockDescription = "夾在「--- <名稱>（<ID>）最後的回覆 ---」與「--- 回覆結束 ---」之間；--json 時是 lastReply"
    private static let replyAdvice = "它停下來時，wait 與 status 的輸出會附上它最後的回覆（\(replyBlockDescription)），不用另外讀檔；回覆超過 \(replyLengthText) 字會截斷，結果很長時仍請在描述裡指定 repo 外的結果檔（例如 $TMPDIR 底下）。"

    /// agent 閒置時附在 `status`／`wait` 輸出最後的回覆，照原文保留換行；前面空一行和欄位分開。
    private static func replyBlocks(_ agents: [(name: String, id: String, reply: String?)]) -> String {
        agents.compactMap { agent in
            agent.reply.map { "\n--- \(agent.name)（\(agent.id)）最後的回覆 ---\n\($0)\n--- 回覆結束 ---\n" }
        }.joined()
    }

    private static func replyBlocks(_ tasks: [ControlTaskSummary]) -> String {
        replyBlocks(tasks.map { ($0.name, $0.id, $0.lastReply) })
    }

    private static func replyBlocks(_ tabs: [ControlTabAgentSummary]) -> String {
        replyBlocks(tabs.map { ($0.name, $0.id, $0.lastReply) })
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
            return (keyValueLines(task) + replyBlocks([task]), "", exitCode)
        case .tasks(let tasks):
            return (table(tasks), "", exitCode)
        case .wait(let result):
            let goneLines = result.gone.map { "gone\t\(escapeField($0))\t\(goneDescription)\n" }.joined()
            let stderr = result.timedOut
                ? "splex: 等待逾時，上面是每個任務當下的狀態；要繼續等就再執行一次同樣的 wait。\n"
                : ""
            return (table(result.tasks) + goneLines + replyBlocks(result.tasks), stderr, exitCode)
        case .taskDiscarded(let discarded):
            return (lines([("discarded", discarded.id), ("name", discarded.name), ("branch", discarded.branch)]), "", exitCode)
        case .tabCreated(let created):
            let hints = [("next", created.next), ("note", created.note)].compactMap { key, value in value.map { (key, $0) } }
            return (keyValueLines(created.tab) + lines(hints), "", exitCode)
        case .tabAgent(let tab):
            return (keyValueLines(tab) + replyBlocks([tab]), "", exitCode)
        case .tabAgents(let tabs):
            return (table(tabs), "", exitCode)
        case .tabWait(let result):
            let goneLines = result.gone.map { "gone\t\(escapeField($0))\t\(tabGoneDescription)\n" }.joined()
            let stderr = result.timedOut
                ? "splex: 等待逾時，上面是每個 Tab agent 當下的狀態；要繼續等就再執行一次同樣的 wait。\n"
                : ""
            return (table(result.tabs) + goneLines + replyBlocks(result.tabs), stderr, exitCode)
        case .tabClosed(let closed):
            return (lines([("closed", closed.id), ("name", closed.name), ("workspace", closed.workspaceName)]), "", exitCode)
        case .departmentList(let list):
            let rows = list.departments.map { [$0.name, $0.duty, $0.agentType, $0.status, String($0.isSelf)] }
            return (departmentTable(header: ["name", "duty", "agentType", "status", "self"], rows: rows), "", exitCode)
        case .departmentSent(let sent):
            return (lines([("thread", sent.thread), ("count", String(sent.count)), ("held", String(sent.held))]), "", exitCode)
        case .departmentLog(let log):
            let header = lines([("thread", log.thread), ("topic", log.topic)])
            let rows = log.entries.map { [$0.createdAt, $0.sender, $0.kind, $0.status, $0.message] }
            return (header + departmentTable(header: ["createdAt", "sender", "kind", "status", "message"], rows: rows), "", exitCode)
        case .failure(_, let message):
            return ("", "splex: \(message)\n", exitCode)
        }
    }

    private static func exitCode(for response: ControlResponse) -> Int32 {
        switch response {
        case .task, .tasks, .taskDiscarded, .tabCreated, .tabAgent, .tabAgents, .tabClosed,
             .departmentList, .departmentSent, .departmentLog: 0
        case .wait(let result): result.timedOut ? 4 : 0
        case .tabWait(let result): result.timedOut ? 4 : 0
        case .failure(.usageError, _): 2
        case .failure(.busy, _), .failure(.connectionFailed, _): 3
        case .failure: 1
        }
    }

    private static func departmentTable(header: [String], rows: [[String]]) -> String {
        ([header] + rows).map { $0.map(escapeField).joined(separator: "\t") + "\n" }.joined()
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

    private static func table(_ tabs: [ControlTabAgentSummary]) -> String {
        let rows = tabs.map { tab in
            [tab.id, tab.name, tab.agent ?? "", tab.reason ?? "", tab.workspaceName, tab.tabNumber.map(String.init) ?? "", tab.openedBy?.workspaceName ?? "", tab.agentType.rawValue]
                .map(escapeField)
        }
        return ([tabListHeader] + rows).map { $0.joined(separator: "\t") + "\n" }.joined()
    }

    private static func keyValueLines(_ tab: ControlTabAgentSummary) -> String {
        lines([
            ("id", tab.id),
            ("name", tab.name),
            ("agentType", tab.agentType.rawValue),
            ("workingDirectory", tab.workingDirectory),
            ("workspace", tab.workspaceName),
            ("tab", tab.tabNumber.map(String.init) ?? ""),
            ("agent", tab.agent ?? ""),
            ("reason", tab.reason ?? ""),
            ("openedBy", tab.openedBy?.workspaceName ?? ""),
            ("createdAt", tab.createdAtText),
        ])
    }

    private static func lines(_ pairs: [(String, String)]) -> String {
        pairs.map { "\($0.0)\t\(escapeField($0.1))\n" }.joined()
    }

    /// `next`／`note` 只在任務進行中時印出（`task new` 的結果一定是進行中）。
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
        if task.state == "working" {
            pairs.append(("next", "splex task wait \(task.id) --timeout \(foregroundWaitTimeout)"))
            pairs.append(("note", newTaskNote(id: task.id, agentType: task.agentType)))
        }
        return lines(pairs)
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
        splex：讓 Splex 終端機裡的 claude 把工作分給另一個 agent，查詢它的狀態，並等它停下來。有兩種分工：
          任務（splex task …）：每個任務有自己的 worktree、task/ branch、Workspace 與 agent（claude 或 codex）。
            什麼時候用：工作要和現在的目錄隔離，或完成後要由使用者審閱、合併。
          Tab agent（splex tab …）：在同一個 Workspace、同一個目錄開一個背景 Tab，讓另一個 claude 或 codex 帶著描述啟動；沒有 worktree、沒有隔離。
            什麼時候用：小而快的平行幫手（補測試、查資料、跑檢查），改的檔案和你不重疊，不需要審閱與合併。
        任務 ID 與 Tab agent ID 不能混用：task 指令只認任務 ID，tab 指令只認 Tab agent ID。
        \(reviewNotice)
        \(tabReviewNotice)

        用法：
        \(usageLines)
          splex <指令> --help
          splex --version
        所有指令都接受 --json，改輸出一行 JSON；需要程式化處理時請用 --json。

        \(newSection)

        \(listSection)

        \(statusSection)

        \(waitSection)

        \(discardSection)

        \(tabNewSection)

        \(tabListSection)

        \(tabStatusSection)

        \(tabWaitSection)

        \(tabCloseSection)

        \(departmentHelp)

        \(outputSection)

        \(exitCodeSection)

        \(allowlistSection)

        \(usageSection)
        """

    static func commandHelp(_ name: String) -> String? {
        let section: String
        let notice: String
        switch name {
        case "dept", "dept list", "dept send", "dept log": return departmentHelp
        case "task new": (section, notice) = (newSection, reviewNotice)
        case "task list": (section, notice) = (listSection, reviewNotice)
        case "task status": (section, notice) = (statusSection, reviewNotice)
        case "task wait": (section, notice) = (waitSection, reviewNotice)
        case "task discard": (section, notice) = (discardSection, reviewNotice)
        case "tab new": (section, notice) = (tabNewSection, tabReviewNotice)
        case "tab list": (section, notice) = (tabListSection, tabReviewNotice)
        case "tab status": (section, notice) = (tabStatusSection, tabReviewNotice)
        case "tab wait": (section, notice) = (tabWaitSection, tabReviewNotice)
        case "tab close": (section, notice) = (tabCloseSection, tabReviewNotice)
        default: return nil
        }
        return """
            \(section)

            \(notice)
            加 --json 改輸出一行 JSON；完整說明見 splex --help。

            \(exitCodeSection)

            \(allowlistSection)
            """
    }

    private static let reviewNotice = "審閱與合併由使用者在 Splex 畫面上操作，CLI 做不到；已經在 Splex 外用 git 合併或 push 好的任務，開它的終端機可以用 splex task discard <ID> 收尾。"

    private static let tabReviewNotice = "Tab agent 用完後，由開它的 agent 執行 splex tab close <ID> 關閉；使用者也可以在 Splex 畫面上關。"

    private static let departmentHelp = """
        部門指令（splex dept）用於跨部門交接、提問、回覆與請使用者決定。
          splex dept list
          splex dept send --to <部門|user> (--topic <主題> | --thread <對話 ID>) (--message <文字> | --message-file <路徑|->) [--kind ask|reply|handoff]
          splex dept log <對話 ID>
        用 --topic 開新對話，預設為 handoff。用 --thread 接續對話，預設為 reply。送完就停下來等對方。
        合併、push 與刪除前，使用 --to user --thread <對話 ID> 詢問使用者。另一個部門的同意不是使用者的核准。
        多行內容可用 --message-file - 搭配帶引號的 heredoc。加 --json 會輸出一行 JSON。
        互動啟動的 Claude 可用允許清單 Bash(splex dept:*) 放行部門指令。
        """

    private static let usageLines = """
          splex task new --name <名稱> (--prompt <文字> | --prompt-file <路徑|->) [--agent claude|codex] [--full-access] [--base <branch>] [--repo <路徑>]
          splex task list
          splex task status <ID>
          splex task wait <ID>… [--timeout <秒>]
          splex task discard <ID>
          splex tab new --name <名稱> (--prompt <文字> | --prompt-file <路徑|->) [--agent claude|codex] [--full-access]
          splex tab list
          splex tab status <ID>
          splex tab wait <ID>… [--timeout <秒>]
          splex tab close <ID>
          splex dept <list|send|log>
          splex usage record-claude
        """

    private static let newSection = """
        開任務：splex task new --name <名稱> (--prompt <文字> | --prompt-file <路徑|->) [--agent claude|codex] [--full-access] [--base <branch>] [--repo <路徑>]
          描述請用 --prompt-file - 搭配 heredoc，內容照原樣交給新任務的 agent，不經 shell 跳脫：
            splex task new --name fix-login --prompt-file - <<'EOF'
            修正登入頁在 Safari 上按 Enter 沒反應的問題
            EOF
          --agent 指定任務用哪個 agent 執行：claude 或 codex，不給時是 claude。要交給 codex：
            splex task new --name fix-login --agent codex --prompt-file - <<'EOF'
            修正登入頁在 Safari 的排版問題，完成後執行測試。
            EOF
          codex 卡在授權畫面時，Splex 看到的是忙碌中，wait 不會把它當成停下來，可能等到逾時（結束碼 4）。
          \(fullAccessAdvice)
          agent 停下來時，task wait 與 task status 會附上它最後的回覆（超過 4000 字截斷）；審閱與合併仍由使用者在 Splex 操作。
          --prompt 與 --prompt-file 一定要給其中一個；只有 --prompt-file - 會讀 stdin。描述最多 64 KiB。
          名稱建議用英文：名稱裡的英數字會變成 branch（例如 task/fix-login），全是中文時 branch 是日期編號。
          名稱去掉前後空白後 1–100 個字元，不能含換行、tab 等控制字元。
          --repo 預設是目前目錄（在任務的 worktree 裡執行也會落在同一個主 repo）。
          --base 預設是主工作目錄目前的 branch；只能指定主工作目錄的本機 branch，不能用任務 branch。
          由 CLI 開、還沒合併或丟棄的任務最多 5 個。
          task new 中途被中斷（例如 Bash 工具逾時或使用者中斷）時，任務可能已經建立；
          請先執行 splex task list 確認，再決定要不要重開。
          成功時一行一個 key<TAB>value：id、name、agentType、branch、worktree 等，以及可以直接複製的 wait 指令（next）與 note。
        """

    private static let listSection = """
        列出任務：splex task list
          每個任務一列，tab 分隔，第一列是欄名：id、name、state、agent、reason、openedBy、agentType（claude 或 codex，放在最後一欄）。
          openedBy 是開任務的 Workspace 名稱；使用者手動建立的任務是空白。
        """

    private static let statusSection = """
        查任務狀態：splex task status <ID>
          ID 是完整的任務 ID（task new 或 task list 印出的 UUID）。輸出一行一個 key<TAB>value。
          state：working（進行中）、reviewing（等使用者審閱）、missing（worktree、branch 或 Workspace 不見了）、cleanupFailed（合併或丟棄後清理沒做完）。
          agent：running（工作中）、idle（閒置）、waiting（在等使用者，reason 說明原因）、
                 unknown（讀不到 agent 的狀態）、starting（agent 尚未啟動）、exited（沒有執行中的 agent，終端機回到 shell）。
          agent 是 idle 時，欄位後面空一行，附上它最後的回覆，夾在「--- <名稱>（<ID>）最後的回覆 ---」與「--- 回覆結束 ---」之間（--json 時是 lastReply）。
        """

    private static let waitSection = """
        等待任務：splex task wait <ID>… [--timeout <秒>]
          等到每個任務的 agent 停下來（閒置、在等使用者、已結束，或任務離開進行中）才返回，並印出每個任務最後的狀態；
          agent 閒置的任務另外附上它最後的回覆（格式同 splex task status）。
          一次可以給 1～32 個 ID；已不在清單的任務（可能已合併或丟棄，或 ID 有誤）列為 gone。
          --timeout 預設 1800 秒，範圍 0–86400，0 表示立刻檢查一次。逾時時結束碼 4，仍印出每個任務當下的狀態。
          在 Claude Code 裡請用背景執行：Bash 工具設定 run_in_background: true，再執行
            splex task wait <ID> <ID>
          若在前景執行，--timeout 要小於 Bash 工具的逾時，結束碼 4 時再呼叫一次。
          Bash 工具預設 120 秒就逾時，前景執行時請把 Bash 工具的 timeout 設成 600000（10 分鐘），--timeout 用 540：
            splex task wait <ID> --timeout 540
          \(userActionAdvice("任務"))
        """

    /// 插進其他段落的單行說明（多行字串插進去時，第二行以後的縮排會跑掉）。
    private static let fullAccessAdvice = "--full-access 只能搭配 --agent codex：codex 帶 --dangerously-bypass-approvals-and-sandbox 啟動，不會停下來等授權、沒有沙箱（可以連網、跑 Docker、改 worktree 以外的檔案，也能 git push）；只在使用者明確同意的工作流使用，不給時照 codex 自己的設定。"

    private static let discardSection = """
        丟棄任務：splex task discard <ID>
          效果和 Splex 畫面上的丟棄相同：結束任務的終端機、刪 Workspace、worktree、task/ branch 與紀錄，並釋出 CLI 任務的名額。
          給在 Splex 外用 git 合併或 push 任務後收尾用；沒合併、要放棄的任務請使用者在畫面上丟棄（畫面會先列出會丟掉什麼）。
          以下情況一律拒絕（結束碼 1），沒有強制選項，被拒時訊息會說明原因：
            不是你自己（這個終端機）用 splex task new 開的任務；
            任務的 state 不是 working 或 reviewing（例如 cleanupFailed、missing），或正在合併、清理；
            agent 不是 idle 或 exited（還在工作就先 splex task wait <ID>）；
            worktree 裡還有 Tab agent（先用 splex tab close <ID> 關掉）；
            worktree 有還沒 commit 的檔案；
            task/ branch 或 worktree 目前的 commit 有既沒合併進基底 branch、也沒 push 的 commit
              （合併請用 merge 或 fast-forward，squash 合併看不出已合併；push 時本機的 origin/… 追蹤分支要跟著更新，用完整網址 push 後請 git fetch）。
          成功時印出 discarded（ID）、name、branch。清理中途失敗時結束碼 1，任務停在 cleanupFailed、仍佔名額，請使用者到 Splex 重試清理。
        """

    private static let tabNewSection = """
        開 Tab agent：splex tab new --name <名稱> (--prompt <文字> | --prompt-file <路徑|->) [--agent claude|codex] [--full-access]
          在你所在的 Workspace、執行 splex 時的目錄，新增一個背景 Tab 並啟動另一個 agent（claude 或 codex，預設 claude）。
          新 Tab 和你在同一個目錄、沒有隔離（沒有 worktree 與 branch）；要隔離請用 splex task new。
          描述請用 --prompt-file - 搭配 heredoc，內容照原樣交給新 Tab 的 agent，不經 shell 跳脫：
            splex tab new --name write-tests --prompt-file - <<'EOF'
            幫 LoginViewModel 補單元測試；只改 Tests/ 底下的檔案，不要 commit。
            完成後把摘要寫到 $TMPDIR/write-tests.md
            EOF
          描述裡請寫清楚：
            分工：哪些檔案歸誰改，兩邊不要改同一個檔案。
            commit：建議由你統一 commit；子 agent 不要 commit、git stash、git checkout、git reset，也不要全專案格式化，以免吃進或弄掉對方的改動。
            build 與測試：避免兩邊同時跑（會搶 DerivedData 等鎖）。
            結果：它停下來時，wait 與 status 會附上它最後的回覆（超過 4000 字截斷）。結果很長時，指定 repo 外的結果檔（例如 $TMPDIR/<名稱>.md），
              不要放在 repo 裡，以免被 git add -A 一起 commit，wait 返回後再讀。
          --prompt 與 --prompt-file 一定要給其中一個；只有 --prompt-file - 會讀 stdin。描述最多 64 KiB。
          名稱不會變成 branch，用中文或英文都可以；去掉前後空白後 1–100 個字元，不能含換行、tab 等控制字元。
          codex 卡在授權畫面時，Splex 看到的是忙碌中，wait 可能等到逾時（結束碼 4）；需要時用 splex tab status <ID> 查詢。
          \(fullAccessAdvice)
          回報時請告訴使用者是「<Workspace> 第 N 個 Tab」（成功輸出的 workspace 與 tab 欄；Tab 編號之後關 Tab 或拖動 Tab 都會改變）。
          Tab agent 最多 5 個，關掉才會釋出名額；驗收完、不會再要它修改時，請執行 splex tab close <ID>。
          在任務的 worktree 裡開 Tab agent 時，任務的檢查會等它停下來才自動跑；合併前請確認它已經做完。
          任務 ID 與 Tab agent ID 不能混用。
          tab new 中途被中斷（例如 Bash 工具逾時或使用者中斷）時，Tab 可能已經開了；
          請先執行 splex tab list 確認，再決定要不要重開。
          成功時一行一個 key<TAB>value：id、name、agentType、workingDirectory、workspace、tab 等，以及可以直接複製的 wait 指令（next）與 note。
        """

    private static let tabListSection = """
        列出 Tab agent：splex tab list
          每個 Tab agent 一列，tab 分隔，第一列是欄名：id、name、agent、reason、workspace、tab、openedBy、agentType（claude 或 codex，放在最後一欄）。
          tab 是查詢當下的 Tab 編號（1 起算，和 Inspector 卡片的「Tab N」、⌃N 捷徑同一套編號）。
        """

    private static let tabStatusSection = """
        查 Tab agent 狀態：splex tab status <ID>
          ID 是完整的 Tab agent ID（tab new 或 tab list 印出的 UUID），不是任務 ID。輸出一行一個 key<TAB>value。
          agent：running（工作中）、idle（閒置）、waiting（在等使用者，reason 說明原因）、
                 unknown（讀不到 agent 的狀態）、starting（前景不是該 agent：還在啟動，或已改跑別的程式，60 秒後算停下來）、exited（沒有執行中的 agent，終端機回到 shell）。
          agent 是 idle 時，欄位後面空一行，附上它最後的回覆，夾在「--- <名稱>（<ID>）最後的回覆 ---」與「--- 回覆結束 ---」之間（--json 時是 lastReply）。
        """

    private static let tabWaitSection = """
        等待 Tab agent：splex tab wait <ID>… [--timeout <秒>]
          等到每個 Tab agent 停下來（閒置、在等使用者或已結束）才返回，並印出每個 Tab agent 最後的狀態；
          閒置的 Tab agent 另外附上它最後的回覆（格式同 splex tab status）。
          一次可以給 1～32 個 ID；已不在的 ID（窗格已關閉，或 ID 有誤）列為 gone。
          --timeout 預設 1800 秒，範圍 0–86400，0 表示立刻檢查一次。逾時時結束碼 4，仍印出每個 Tab agent 當下的狀態。
          在 Claude Code 裡請用背景執行：Bash 工具設定 run_in_background: true，再執行
            splex tab wait <ID> <ID>
          若在前景執行，--timeout 要小於 Bash 工具的逾時，結束碼 4 時再呼叫一次。
          Bash 工具預設 120 秒就逾時，前景執行時請把 Bash 工具的 timeout 設成 600000（10 分鐘），--timeout 用 540：
            splex tab wait <ID> --timeout 540
          \(userActionAdvice("Tab agent"))
          回報時請告訴使用者是「<Workspace> 第 N 個 Tab」。
        """

    private static let tabCloseSection = """
        關閉 Tab agent：splex tab close <ID>
          關掉 Tab agent 的終端機並釋出名額。使用者在同一個 Tab 另外分割的窗格會留著，其餘情況 Tab 一併關閉。
          只能關你自己（這個終端機）用 splex tab new 開的；別的終端機或使用者開的關不了。
          agent 是 idle 或 exited 才能關，其他狀態一律拒絕，沒有強制關閉的選項；被拒時訊息會說明原因。
          停下來不等於做完：請先讀過結果檔、驗收完，確定不會再要它修改才關。關掉後畫面內容就看不到了。
          成功時印出 closed（ID）、name、workspace。
        """

    private static let outputSection = #"""
        輸出：
          預設是固定欄位文字：list 與 wait 為 tab 分隔、第一列是欄名；new、status、discard 與 close 一行一個 key<TAB>value。
          欄位裡的 \、tab、換行、CR 與其他控制字元會寫成 \\、\t、\n、\r、\u{XX} 這種字面字串，不做寬度對齊。
          需要程式化處理時請加 --json：stdout 是一行 JSON（失敗時也是），stderr 不另外輸出。
          文字模式的錯誤寫到 stderr，第一行以「splex: 」開頭。
        """#

    private static let exitCodeSection = """
        結束碼：
          0  成功（wait：全部停下來，包括全部都已不在清單）
          1  Splex 拒絕請求（例如名稱或基底不合規則、CLI 任務或 Tab agent 已達上限、找不到任務或 Tab agent、沒有授權）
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
            Bash(splex task discard:*)
            Bash(splex tab list:*)
            Bash(splex tab status:*)
            Bash(splex tab wait:*)
            Bash(splex tab close:*)
          task new 請保留詢問，因為新任務會把描述交給一個新的 agent（claude 或 codex）執行；--full-access 也會在這時一起被看到。
          task discard 可以放行，因為 Splex 只讓你丟自己開的、commit 都已合併或已 push、沒有未 commit 檔案的任務。
          tab new 請保留詢問，因為它會把描述交給一個新的 agent 執行。
          tab close 可以放行，因為 Splex 只讓你關自己開的、已經停下來的 Tab agent。
        不要印出或寫下 SPLEX_SESSION_TOKEN（這個終端機連到 Splex 的憑證）。
        """
}
