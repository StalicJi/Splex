import XCTest
@testable import Splex

/// `splex` 命令列的純函式：argv → 指令或參數錯誤、回應 → 輸出文字與結束碼（spec 4.1、4.4）。
final class ControlCommandLineTests: XCTestCase {
    private struct ReadFailure: LocalizedError {
        var errorDescription: String? { "找不到檔案" }
    }

    private var readSources: [PromptSource] = []

    private func parse(
        _ arguments: [String],
        cwd: String = "/Users/me/app",
        standardInput: String = "修正登入頁",
        file: Data? = nil
    ) -> ParseOutcome {
        ControlCommandLine.parse(arguments: arguments, cwd: cwd) { source in
            self.readSources.append(source)
            switch source {
            case .text(let text): return Data(text.utf8)
            case .standardInput: return Data(standardInput.utf8)
            case .file:
                guard let file else { throw ReadFailure() }
                return file
            }
        }
    }

    private func assertUsageError(
        _ arguments: [String],
        standardInput: String = "修正登入頁",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard case .usageError(let message, _) = parse(arguments, standardInput: standardInput) else {
            return XCTFail("應為參數錯誤：\(arguments)", file: file, line: line)
        }
        XCTAssertFalse(message.isEmpty, file: file, line: line)
    }

    private let summary = ControlTaskSummary(
        id: "5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33",
        name: "fix-login",
        agentType: .claude,
        branch: "task/fix-login",
        worktreePath: "/Users/me/Projects/app.worktrees/fix-login",
        state: "working",
        agent: "running",
        reason: nil,
        openedBy: OpenedBy(workspaceName: "app"),
        createdAt: Date(timeIntervalSince1970: 1_792_764_000)
    )

    // MARK: - parse

    func testDepartmentSendReadsLiteralMultilineStandardInput() {
        let outcome = parse(
            ["dept", "send", "--to", "SITE", "--topic", "欄位", "--message-file", "-", "--json"],
            standardInput: "第一行 \"$HOME\"\n第二行"
        )

        XCTAssertEqual(outcome, .request(.departmentSend(.init(to: "SITE", topic: "欄位",
            message: "第一行 \"$HOME\"\n第二行", kind: .handoff)), json: true))
        XCTAssertEqual(readSources, [.standardInput])
    }

    func testDepartmentSendRequiresThreadForUserAndRejectsAnExplicitSender() {
        assertUsageError(["dept", "send", "--to", "user", "--topic", "授權", "--message", "請核准"])
        assertUsageError(["dept", "send", "--to", "SITE", "--topic", "欄位", "--thread", "abc", "--message", "請檢查"])
        assertUsageError(["dept", "send", "--from", "EMS", "--to", "SITE", "--topic", "欄位", "--message", "請檢查"])
        XCTAssertEqual(parse(["dept", "send", "--to", "user", "--thread", "abc", "--message", "請核准"]),
            .request(.departmentSend(.init(to: "user", thread: "abc", message: "請核准", kind: .reply)), json: false))
    }

    func testDepartmentLogEscapesLineBreaksAndTabsInPlainOutput() {
        let response = ControlResponse.departmentLog(.init(thread: "abc", topic: "欄位", entries: [
            .init(sender: "EMS", kind: "handoff", status: "delivered", message: "第一行\n\t第二行\\", createdAt: "2026-12-27T08:00:00Z"),
        ]))
        let output = ControlCommandLine.render(response, json: false)
        XCTAssertEqual(output.stdout, "thread\tabc\ntopic\t欄位\ncreatedAt\tsender\tkind\tstatus\tmessage\n"
            + "2026-12-27T08:00:00Z\tEMS\thandoff\tdelivered\t第一行\\n\\t第二行\\\\\n")
        XCTAssertEqual(output.exitCode, 0)
        let json = ControlCommandLine.render(response, json: true)
        XCTAssertEqual(try ControlResponse.decode(Data(json.stdout.utf8), for: .departmentLog(id: "abc")), response)
    }

    func testTaskNewReadsStandardInputForPromptFileDash() {
        let outcome = parse(["task", "new", "--name", "fix-login", "--prompt-file", "-"])

        XCTAssertEqual(outcome, .request(.taskNew(TaskNewArguments(name: "fix-login", prompt: "修正登入頁", base: nil, repo: nil)), json: false))
        XCTAssertEqual(readSources, [.standardInput])
    }

    func testTaskNewWithPromptTextBaseAndRelativeRepo() {
        let outcome = parse(["task", "new", "--name", "  fix-login ", "--prompt", "做事", "--base", "main", "--repo", "../other", "--json"])

        XCTAssertEqual(outcome, .request(.taskNew(TaskNewArguments(name: "fix-login", prompt: "做事", base: "main", repo: "/Users/me/other")), json: true))
    }

    func testTaskNewResolvesPromptFileAgainstCwd() {
        let outcome = parse(["task", "new", "--name", "a", "--prompt-file", "notes/p.md"], file: Data("內容".utf8))

        XCTAssertEqual(outcome, .request(.taskNew(TaskNewArguments(name: "a", prompt: "內容", base: nil, repo: nil)), json: false))
        XCTAssertEqual(readSources, [.file("/Users/me/app/notes/p.md")])
    }

    func testTaskNewPromptRuleViolationsAreUsageErrors() {
        assertUsageError(["task", "new", "--name", "a"])
        assertUsageError(["task", "new", "--name", "a", "--prompt", "x", "--prompt-file", "-"])
        assertUsageError(["task", "new", "--name", "a", "--prompt", "  \n "])
        assertUsageError(["task", "new", "--name", "a", "--prompt-file", "-"], standardInput: "\n\n")
        assertUsageError(["task", "new", "--name", "a", "--prompt-file", "-"], standardInput: String(repeating: "x", count: 65_537))
    }

    func testPromptAtLimitIsAccepted() {
        let prompt = String(repeating: "x", count: 65_536)

        let outcome = parse(["task", "new", "--name", "a", "--prompt-file", "-"], standardInput: prompt)

        XCTAssertEqual(outcome, .request(.taskNew(TaskNewArguments(name: "a", prompt: prompt, base: nil, repo: nil)), json: false))
    }

    func testMissingUsageErrorMentionsHeredocExample() {
        guard case .usageError(let message, _) = parse(["task", "new", "--name", "a"]) else {
            return XCTFail("應為參數錯誤")
        }
        XCTAssertTrue(message.contains("--prompt-file - <<'EOF'"))
    }

    func testUnreadablePromptFileIsUsageErrorWithDescription() {
        guard case .usageError(let message, _) = parse(["task", "new", "--name", "a", "--prompt-file", "/missing"]) else {
            return XCTFail("應為參數錯誤")
        }
        XCTAssertTrue(message.contains("找不到檔案"))
    }

    func testTaskNewNameRuleViolationsAreUsageErrors() {
        assertUsageError(["task", "new", "--prompt", "x"])
        assertUsageError(["task", "new", "--name", "   ", "--prompt", "x"])
        assertUsageError(["task", "new", "--name", "fix\nlogin", "--prompt", "x"])
        assertUsageError(["task", "new", "--name", "fix\tlogin", "--prompt", "x"])
        assertUsageError(["task", "new", "--name", String(repeating: "名", count: 101), "--prompt", "x"])
    }

    func testNameOfHundredCharactersIsAccepted() {
        let name = String(repeating: "名", count: 100)

        XCTAssertEqual(parse(["task", "new", "--name", name, "--prompt", "x"]), .request(.taskNew(TaskNewArguments(name: name, prompt: "x", base: nil, repo: nil)), json: false))
    }

    func testListAndStatus() {
        XCTAssertEqual(parse(["task", "list"]), .request(.taskList, json: false))
        XCTAssertEqual(parse(["--json", "task", "list"]), .request(.taskList, json: true))
        XCTAssertEqual(parse(["task", "status", "ID-1"]), .request(.taskStatus(id: "ID-1"), json: false))
        assertUsageError(["task", "status"])
        assertUsageError(["task", "status", "a", "b"])
        assertUsageError(["task", "list", "extra"])
    }

    func testWaitDeduplicatesIDsAndDefaultsTimeout() {
        XCTAssertEqual(parse(["task", "wait", "a", "a", "b"]), .request(.taskWait(ids: ["a", "b"], timeout: 1800), json: false))
    }

    func testWaitTimeoutRange() {
        XCTAssertEqual(parse(["task", "wait", "a", "--timeout", "0"]), .request(.taskWait(ids: ["a"], timeout: 0), json: false))
        XCTAssertEqual(parse(["task", "wait", "a", "--timeout=86400"]), .request(.taskWait(ids: ["a"], timeout: 86_400), json: false))
        assertUsageError(["task", "wait", "a", "--timeout", "86401"])
        assertUsageError(["task", "wait", "a", "--timeout", "-1"])
        assertUsageError(["task", "wait", "a", "--timeout", "soon"])
        assertUsageError(["task", "wait", "a", "--timeout"])
    }

    func testWaitIDCountLimits() {
        let thirtyTwo = (1...32).map { "id-\($0)" }
        XCTAssertEqual(parse(["task", "wait"] + thirtyTwo), .request(.taskWait(ids: thirtyTwo, timeout: 1800), json: false))
        assertUsageError(["task", "wait"] + thirtyTwo + ["id-33"])
        assertUsageError(["task", "wait"])
    }

    func testUnknownCommandsAndOptionsAreUsageErrors() {
        assertUsageError([])
        assertUsageError(["task"])
        assertUsageError(["task", "merge"])
        assertUsageError(["review"])
        assertUsageError(["task", "list", "--verbose"])
        assertUsageError(["task", "new", "--name", "a", "--name", "b", "--prompt", "x"])
    }

    func testParsesUsageRecordClaude() {
        XCTAssertEqual(parse(["usage", "record-claude"]), .recordClaudeUsage)
        guard case .usageError(let message, _) = parse(["usage", "x"]) else { return XCTFail("應為參數錯誤") }
        XCTAssertTrue(message.contains("usage x"), message)
        XCTAssertTrue(ControlCommandLine.helpText.contains("splex usage record-claude"))
        XCTAssertTrue(ControlCommandLine.helpText.contains("給 Claude Code statusline 用"))
    }

    func testAgentOptionSelectsCodex() {
        XCTAssertEqual(
            parse(["task", "new", "--name", "n", "--prompt", "p", "--agent", "codex"]),
            .request(.taskNew(TaskNewArguments(name: "n", prompt: "p", base: nil, repo: nil, agentType: .codex)), json: false))
        XCTAssertEqual(
            parse(["task", "new", "--name", "n", "--prompt", "p"]),
            .request(.taskNew(TaskNewArguments(name: "n", prompt: "p", base: nil, repo: nil, agentType: .claude)), json: false))
    }

    func testUnknownOrEmptyAgentIsUsageError() {
        for value in ["copilot", ""] {
            guard case .usageError(let message, _) = parse(["task", "new", "--name", "n", "--prompt", "p", "--agent", value]) else {
                return XCTFail("應為參數錯誤：\(value)")
            }
            XCTAssertTrue(message.contains("claude") && message.contains("codex"), message)
            let output = ControlCommandLine.renderLocalError(.usageError, message: message, json: false)
            XCTAssertEqual(output.exitCode, 2)
        }
    }

    func testRepeatedAgentUsesGenericMessage() {
        guard case .usageError(let message, _) = parse(["task", "new", "--name", "n", "--prompt", "p", "--agent", "claude", "--agent", "codex"]) else {
            return XCTFail("應為參數錯誤")
        }
        XCTAssertEqual(message, "--agent 只能給一次")
    }

    func testHelpCoversAgentOption() {
        let newHelp = ControlCommandLine.commandHelp("task new")!
        for text in [ControlCommandLine.helpText, newHelp] {
            for phrase in [
                "[--agent claude|codex]",
                "splex task new --name fix-login --agent codex --prompt-file - <<'EOF'",
                "不給時是 claude",
                "codex 卡在授權畫面",
            ] {
                XCTAssertTrue(text.contains(phrase), "說明缺少：\(phrase)")
            }
        }
        let full = ControlCommandLine.helpText
        for old in [
            "並等待任務的 claude 停下來",
            "Workspace 與 claude。",
            "交給新任務的 claude",
            "讀不到 claude 的狀態",
            "claude 尚未啟動",
            "claude 已結束",
            "每個任務的 claude 停下來",
            "交給一個新的 claude 執行",
        ] {
            XCTAssertFalse(full.contains(old), "舊句子仍在：\(old)")
        }
        for new in [
            "有兩種分工",
            "Workspace 與 agent（claude 或 codex）",
            "交給新任務的 agent",
            "讀不到 agent 的狀態",
            "agent 尚未啟動",
            "沒有執行中的 agent，終端機回到 shell",
            "每個任務的 agent 停下來",
            "交給一個新的 agent（claude 或 codex）執行",
            "什麼時候用：",
            "id、name、agentType、branch、worktree 等，以及可以直接複製的 wait 指令（next）與 note。",
            "task wait 與 task status 會附上它最後的回覆",
        ] {
            XCTAssertTrue(full.contains(new), "新句子缺少：\(new)")
        }
    }

    func testHelpAndVersion() {
        XCTAssertEqual(parse(["--help"]), .help(ControlCommandLine.helpText))
        XCTAssertEqual(parse(["-h"]), .help(ControlCommandLine.helpText))
        XCTAssertEqual(parse(["task", "wait", "--help"]), .help(ControlCommandLine.commandHelp("task wait")!))
        XCTAssertEqual(parse(["task", "new", "--name", "a", "--help"]), .help(ControlCommandLine.commandHelp("task new")!))
        XCTAssertEqual(parse(["--version"]), .version("splex 0.4.0（協定 2）"))
    }

    func testUsageErrorCarriesJSONFlag() {
        XCTAssertEqual(parse(["task", "list", "extra"]), .usageError("task list 不接受參數：extra\n用法見 splex task list --help", json: false))
        guard case .usageError(_, let json) = parse(["--json", "task", "wait"]) else {
            return XCTFail("應為參數錯誤")
        }
        XCTAssertTrue(json)
    }

    func testJSONConsumedAsOptionValueIsNotTheFlag() {
        guard case .usageError(_, let json) = parse(["task", "new", "--name", "--json"]) else {
            return XCTFail("應為參數錯誤（缺描述）")
        }
        XCTAssertFalse(json)
    }

    // MARK: - render

    func testListRendersTabSeparatedRowsWithHeader() {
        var manual = summary
        manual.id = "B"
        manual.name = "手動"
        manual.state = "reviewing"
        manual.agent = "waiting"
        manual.reason = "等你授權"
        manual.openedBy = nil

        let output = ControlCommandLine.render(.tasks([summary, manual]), json: false)

        XCTAssertEqual(output.stdout, """
        id\tname\tstate\tagent\treason\topenedBy\tagentType
        5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33\tfix-login\tworking\trunning\t\tapp\tclaude
        B\t手動\treviewing\twaiting\t等你授權\t\tclaude

        """)
        XCTAssertEqual(output.stderr, "")
        XCTAssertEqual(output.exitCode, 0)
    }

    func testFieldsWithControlCharactersAreEscaped() {
        var tricky = summary
        tricky.name = "a\tb\nc\\d"

        let output = ControlCommandLine.render(.tasks([tricky]), json: false)

        let row = output.stdout.split(separator: "\n")[1]
        XCTAssertEqual(row.split(separator: "\t", omittingEmptySubsequences: false)[1], #"a\tb\nc\\d"#)
    }

    func testEscapeField() {
        XCTAssertEqual(ControlCommandLine.escapeField("plain 中文"), "plain 中文")
        XCTAssertEqual(ControlCommandLine.escapeField("a\\b\tc\nd\re"), #"a\\b\tc\nd\re"#)
        XCTAssertEqual(ControlCommandLine.escapeField("\u{1B}[0m\u{7F}"), #"\u{1B}[0m\u{7F}"#)
    }

    func testTaskRendersKeyValueLinesWithWaitHint() {
        let output = ControlCommandLine.render(.task(summary), json: false)

        let lines = output.stdout.split(separator: "\n").map(String.init)
        XCTAssertEqual(Array(lines.prefix(5)), [
            "id\t5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33",
            "name\tfix-login",
            "agentType\tclaude",
            "branch\ttask/fix-login",
            "worktree\t/Users/me/Projects/app.worktrees/fix-login",
        ])
        XCTAssertTrue(lines.contains("state\tworking"))
        XCTAssertTrue(lines.contains("agent\trunning"))
        XCTAssertTrue(lines.contains("reason\t"))
        XCTAssertTrue(lines.contains("openedBy\tapp"))
        XCTAssertTrue(lines.contains("createdAt\t2026-10-23T14:00:00Z"))
        XCTAssertTrue(lines.contains("next\tsplex task wait 5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33 --timeout 540"))
        XCTAssertTrue(lines.contains { $0.hasPrefix("note\t審閱與合併由使用者在 Splex 操作。") })
        XCTAssertTrue(lines.contains { $0.hasPrefix("note\t") && $0.contains("600000") && $0.contains("--timeout 用 540") })
        XCTAssertEqual(output.exitCode, 0)
    }

    private var codexSummary: ControlTaskSummary {
        var codex = summary
        codex.agentType = .codex
        return codex
    }


    func testKeyValueOutputPutsAgentTypeAfterName() {
        let lines = ControlCommandLine.render(.task(codexSummary), json: false).stdout.split(separator: "\n").map(String.init)

        XCTAssertEqual(lines.prefix(4).map { $0.split(separator: "\t").first.map(String.init) }, ["id", "name", "agentType", "branch"])
        XCTAssertEqual(lines[2], "agentType\tcodex")
    }

    func testTableAddsAgentTypeAsLastColumn() {
        let output = ControlCommandLine.render(.tasks([codexSummary]), json: false)

        let rows = output.stdout.split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false) }
        XCTAssertEqual(rows[0].map(String.init), ["id", "name", "state", "agent", "reason", "openedBy", "agentType"])
        XCTAssertEqual(rows[1].last.map(String.init), "codex")
    }

    /// codex 任務也引導去背景 wait（回覆隨 wait 回來），另外提醒等授權看不出來。
    func testCodexTaskPrintsWaitHint() {
        let lines = ControlCommandLine.render(.task(codexSummary), json: false).stdout.split(separator: "\n").map(String.init)

        XCTAssertTrue(lines.contains("next\tsplex task wait 5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33 --timeout 540"))
        let note = lines.first { $0.hasPrefix("note\t") } ?? ""
        XCTAssertTrue(note.hasPrefix("note\t審閱與合併由使用者在 Splex 操作。"))
        XCTAssertTrue(note.contains("最後的回覆"))
        XCTAssertTrue(note.hasSuffix("codex 在等授權時 Splex 看不出來，wait 可能等到逾時（結束碼 4）；需要時用 splex task status 5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33 查詢。"))
        let claudeNote = ControlCommandLine.render(.task(summary), json: false).stdout
        XCTAssertTrue(claudeNote.contains("最後的回覆"))
        XCTAssertFalse(claudeNote.contains("codex 在等授權"))
    }

    /// agent 停下來時，task status 與 wait 在原本的輸出後面附上最後的回覆。
    func testRenderTaskReplyAfterStatusAndWait() {
        var done = summary
        done.state = "reviewing"
        done.agent = "idle"
        done.lastReply = "完成：\n- 修好登入"
        let block = "--- fix-login（5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33）最後的回覆 ---\n完成：\n- 修好登入\n--- 回覆結束 ---\n"

        let status = ControlCommandLine.render(.task(done), json: false)
        XCTAssertTrue(status.stdout.hasSuffix("createdAt\t2026-10-23T14:00:00Z\n\n" + block), status.stdout)

        let wait = ControlCommandLine.render(.wait(ControlWaitResult(tasks: [done, summary], gone: ["X"], timedOut: false)), json: false)
        XCTAssertTrue(wait.stdout.hasSuffix("\n\n" + block), wait.stdout)
        XCTAssertEqual(wait.stdout.components(separatedBy: "最後的回覆 ---").count, 2, "沒有回覆的不印")
        XCTAssertFalse(ControlCommandLine.render(.tasks([done]), json: false).stdout.contains("最後的回覆"), "清單維持一列一個")
    }

    func testCodexTaskThatIsNotWorkingHasNeitherNextNorNote() {
        var reviewing = codexSummary
        reviewing.state = "reviewing"

        let lines = ControlCommandLine.render(.task(reviewing), json: false).stdout.split(separator: "\n").map(String.init)

        XCTAssertFalse(lines.contains { $0.hasPrefix("next\t") || $0.hasPrefix("note\t") })
    }

    func testFailureExitCodes() {
        let limit = ControlCommandLine.render(.failure(.limitReached, "CLI 任務已有 5 個"), json: false)
        XCTAssertEqual(limit.exitCode, 1)
        XCTAssertEqual(limit.stdout, "")
        XCTAssertEqual(limit.stderr, "splex: CLI 任務已有 5 個\n")

        XCTAssertEqual(ControlCommandLine.render(.failure(.busy, "Splex 忙碌中，稍後再試"), json: false).exitCode, 3)
        XCTAssertEqual(ControlCommandLine.render(.failure(.unauthorized, "x"), json: false).exitCode, 1)
        XCTAssertEqual(ControlCommandLine.render(.failure(.internal, "x"), json: false).exitCode, 1)
    }

    func testWaitTimedOutExitsFour() {
        let output = ControlCommandLine.render(.wait(ControlWaitResult(tasks: [summary], gone: [], timedOut: true)), json: false)

        XCTAssertEqual(output.exitCode, 4)
        XCTAssertTrue(output.stdout.contains("5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33\tfix-login\tworking"))
    }

    func testWaitAllGoneExitsZero() {
        let output = ControlCommandLine.render(.wait(ControlWaitResult(tasks: [], gone: ["X", "Y"], timedOut: false)), json: false)

        XCTAssertEqual(output.exitCode, 0)
        XCTAssertTrue(output.stdout.contains("gone\tX\t已不在清單（可能已合併或丟棄，或 ID 有誤）\n"))
        XCTAssertTrue(output.stdout.contains("gone\tY\t已不在清單"))
    }

    func testJSONRenderingWritesOneLineToStdout() throws {
        let failure = ControlCommandLine.render(.failure(.busy, "忙碌"), json: true)
        XCTAssertEqual(failure.stderr, "")
        XCTAssertEqual(failure.exitCode, 3)
        XCTAssertTrue(failure.stdout.hasSuffix("\n"))
        XCTAssertEqual(failure.stdout.filter { $0 == "\n" }.count, 1)
        let decoded = try ControlResponse.decode(Data(failure.stdout.utf8), for: .taskList)
        XCTAssertEqual(decoded, .failure(.busy, "忙碌"))

        let wait = ControlCommandLine.render(.wait(ControlWaitResult(tasks: [], gone: [], timedOut: true)), json: true)
        XCTAssertEqual(wait.exitCode, 4)
    }

    func testRenderLocalErrorInJSONMode() throws {
        let usage = ControlCommandLine.renderLocalError(.usageError, message: "缺少指令", json: true)
        XCTAssertEqual(usage.exitCode, 2)
        XCTAssertEqual(usage.stderr, "")
        XCTAssertEqual(usage.stdout.filter { $0 == "\n" }.count, 1)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(usage.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(object["ok"] as? Bool, false)
        let error = try XCTUnwrap(object["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? String, "usage_error")
        XCTAssertEqual(error["message"] as? String, "缺少指令")

        let connection = ControlCommandLine.renderLocalError(.connectionFailed, message: "Splex 沒有在執行", json: true)
        XCTAssertEqual(connection.exitCode, 3)
        XCTAssertEqual(connection.stderr, "")
        XCTAssertEqual(try ControlResponse.decode(Data(connection.stdout.utf8), for: .taskList), .failure(.connectionFailed, "Splex 沒有在執行"))
    }

    func testRenderLocalErrorInTextMode() {
        let usage = ControlCommandLine.renderLocalError(.usageError, message: "缺少指令", json: false)
        XCTAssertEqual(usage.stdout, "")
        XCTAssertEqual(usage.stderr, "splex: 缺少指令\n")
        XCTAssertEqual(usage.exitCode, 2)

        let connection = ControlCommandLine.renderLocalError(.connectionFailed, message: "Splex 沒有在執行", json: false)
        XCTAssertEqual(connection.stdout, "")
        XCTAssertEqual(connection.stderr, "splex: Splex 沒有在執行\n")
        XCTAssertEqual(connection.exitCode, 3)

        XCTAssertEqual(ControlCommandLine.renderLocalError(.limitReached, message: "x", json: false).exitCode, 1)
    }

    func testRenderUsesSameExitCodesForLocalErrorCodes() {
        XCTAssertEqual(ControlCommandLine.render(.failure(.usageError, "x"), json: false).exitCode, 2)
        XCTAssertEqual(ControlCommandLine.render(.failure(.connectionFailed, "x"), json: true).exitCode, 3)
    }

    func testJSONSuccessLeavesStderrEmpty() {
        for response: ControlResponse in [
            .task(summary),
            .tasks([summary]),
            .wait(ControlWaitResult(tasks: [summary], gone: ["X"], timedOut: true)),
        ] {
            XCTAssertEqual(ControlCommandLine.render(response, json: true).stderr, "")
        }
    }

    // MARK: - help

    func testHelpTextCoversSpecPoints() {
        let help = ControlCommandLine.helpText
        for phrase in [
            "審閱與合併",
            "run_in_background",
            "--timeout 540",
            "600000",
            "結束碼 4",
            "不要馬上對這些任務再呼叫 wait",
            "splex task list",
            "splex task new --name fix-login --prompt-file - <<'EOF'",
            "名稱建議用英文",
            "Bash(splex task list:*)",
            "Bash(splex task status:*)",
            "Bash(splex task wait:*)",
            "SPLEX_SESSION_TOKEN",
            "--json",
        ] {
            XCTAssertTrue(help.contains(phrase), "說明缺少：\(phrase)")
        }
    }

    func testCommandHelpExistsForEverySubcommand() {
        for name in ["task new", "task list", "task status", "task wait"] {
            XCTAssertNotNil(ControlCommandLine.commandHelp(name), name)
        }
        XCTAssertNil(ControlCommandLine.commandHelp("task merge"))
        XCTAssertTrue(ControlCommandLine.commandHelp("task wait")!.contains("run_in_background"))
        XCTAssertTrue(ControlCommandLine.commandHelp("task wait")!.contains("600000"))
        XCTAssertTrue(ControlCommandLine.commandHelp("task new")!.contains("splex task list"))
    }

    // MARK: - tab 輸出

    private let tabAgentSummary = ControlTabAgentSummary(
        id: "8B0E3C4A-1F2D-4E5B-9A6C-7D8E9F0A1B2C",
        name: "write-tests",
        agentType: .claude,
        workingDirectory: "/Users/me/Projects/app",
        workspaceName: "app",
        tabNumber: 3,
        agent: "starting",
        reason: "前景不是 claude（還在啟動，或已改跑別的程式）",
        openedBy: OpenedBy(workspaceName: "app"),
        createdAt: Date(timeIntervalSince1970: 1_792_764_000)
    )

    private func tabCreated(agentType: TaskAgent) -> ControlTabCreated {
        var tab = tabAgentSummary
        tab.agentType = agentType
        let hints = ControlCommandLine.tabAgentHints(id: tab.id, agentType: agentType, workspaceName: "app", tabNumber: 3)
        return ControlTabCreated(tab: tab, next: hints.next, note: hints.note)
    }

    func testRenderTabCreatedForClaudePrintsNextAndNote() {
        let output = ControlCommandLine.render(.tabCreated(tabCreated(agentType: .claude)), json: false)

        let lines = output.stdout.split(separator: "\n").map(String.init)
        XCTAssertEqual(Array(lines.prefix(10)), [
            "id\t8B0E3C4A-1F2D-4E5B-9A6C-7D8E9F0A1B2C",
            "name\twrite-tests",
            "agentType\tclaude",
            "workingDirectory\t/Users/me/Projects/app",
            "workspace\tapp",
            "tab\t3",
            "agent\tstarting",
            "reason\t前景不是 claude（還在啟動，或已改跑別的程式）",
            "openedBy\tapp",
            "createdAt\t2026-10-23T14:00:00Z",
        ])
        XCTAssertEqual(lines.count, 12)
        XCTAssertEqual(lines[10], "next\tsplex tab wait 8B0E3C4A-1F2D-4E5B-9A6C-7D8E9F0A1B2C --timeout 540")
        XCTAssertTrue(lines[11].hasPrefix("note\t新 Tab 和你在同一個目錄"))
        XCTAssertTrue(lines[11].contains("第 3 個 Tab"))
        XCTAssertEqual(output.stderr, "")
        XCTAssertEqual(output.exitCode, 0)
    }

    func testRenderTabCreatedForCodexPrintsNext() {
        let output = ControlCommandLine.render(.tabCreated(tabCreated(agentType: .codex)), json: false)

        let lines = output.stdout.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.contains("next\tsplex tab wait 8B0E3C4A-1F2D-4E5B-9A6C-7D8E9F0A1B2C --timeout 540"))
        XCTAssertEqual(lines.last.map { $0.hasPrefix("note\t") }, true)
        XCTAssertTrue(lines.last?.hasSuffix("codex 在等授權時 Splex 看不出來，wait 可能等到逾時（結束碼 4）；需要時用 splex tab status 8B0E3C4A-1F2D-4E5B-9A6C-7D8E9F0A1B2C 查詢。") == true)
    }

    /// codex 停下來時，status 與 wait 在原本的輸出後面附上最後的回覆，照原文保留換行。
    func testRenderTabReplyAfterStatusAndWait() {
        var codex = tabAgentSummary
        codex.agentType = .codex
        codex.agent = "idle"
        codex.reason = nil
        codex.lastReply = "完成：\n- 改了\tA"
        let block = "--- write-tests（8B0E3C4A-1F2D-4E5B-9A6C-7D8E9F0A1B2C）最後的回覆 ---\n完成：\n- 改了\tA\n--- 回覆結束 ---\n"

        let status = ControlCommandLine.render(.tabAgent(codex), json: false)
        XCTAssertTrue(status.stdout.hasPrefix("id\t8B0E3C4A-1F2D-4E5B-9A6C-7D8E9F0A1B2C\n"))
        XCTAssertTrue(status.stdout.hasSuffix("createdAt\t2026-10-23T14:00:00Z\n\n" + block), status.stdout)

        let wait = ControlCommandLine.render(.tabWait(ControlTabWaitResult(tabs: [codex, tabAgentSummary], gone: ["X"], timedOut: false)), json: false)
        XCTAssertTrue(wait.stdout.hasSuffix("已不在（窗格已關閉，或 ID 有誤；用 splex tab list 查）\n\n" + block), wait.stdout)
        XCTAssertEqual(wait.stdout.components(separatedBy: "最後的回覆 ---").count, 2, "沒有回覆的不印")

        let list = ControlCommandLine.render(.tabAgents([codex]), json: false)
        XCTAssertFalse(list.stdout.contains("最後的回覆"), "清單維持一列一個")
    }

    func testRenderTabStatusHasNoNextOrNote() {
        var unnumbered = tabAgentSummary
        unnumbered.tabNumber = nil
        unnumbered.openedBy = nil

        let output = ControlCommandLine.render(.tabAgent(unnumbered), json: false)

        let lines = output.stdout.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(lines.count, 11, "10 欄加結尾換行")
        XCTAssertFalse(output.stdout.contains("next\t"))
        XCTAssertFalse(output.stdout.contains("note\t"))
        XCTAssertTrue(lines.contains("tab\t"))
        XCTAssertTrue(lines.contains("openedBy\t"))
        XCTAssertEqual(output.exitCode, 0)
    }

    func testRenderTabAgentsTable() {
        let output = ControlCommandLine.render(.tabAgents([tabAgentSummary]), json: false)

        XCTAssertEqual(output.stdout, """
        id\tname\tagent\treason\tworkspace\ttab\topenedBy\tagentType
        8B0E3C4A-1F2D-4E5B-9A6C-7D8E9F0A1B2C\twrite-tests\tstarting\t前景不是 claude（還在啟動，或已改跑別的程式）\tapp\t3\tapp\tclaude

        """)
        XCTAssertEqual(output.exitCode, 0)
    }

    func testRenderTabWaitGoneAndTimeout() {
        let result = ControlTabWaitResult(tabs: [tabAgentSummary], gone: ["X"], timedOut: true)

        let output = ControlCommandLine.render(.tabWait(result), json: false)

        XCTAssertTrue(output.stdout.hasPrefix("id\tname\tagent\treason\tworkspace\ttab\topenedBy\tagentType\n"))
        XCTAssertTrue(output.stdout.hasSuffix("gone\tX\t已不在（窗格已關閉，或 ID 有誤；用 splex tab list 查）\n"))
        XCTAssertEqual(output.exitCode, 4)
        XCTAssertEqual(output.stderr, "splex: 等待逾時，上面是每個 Tab agent 當下的狀態；要繼續等就再執行一次同樣的 wait。\n")
        XCTAssertFalse(output.stderr.contains("任務"))
        let finished = ControlCommandLine.render(.tabWait(ControlTabWaitResult(tabs: [], gone: ["X"], timedOut: false)), json: false)
        XCTAssertEqual(finished.exitCode, 0)
        XCTAssertEqual(finished.stderr, "")
    }

    func testTabAgentHintsUseTabWording() {
        let claude = ControlCommandLine.tabAgentHints(id: "ID", agentType: .claude, workspaceName: "app", tabNumber: 3)
        let codex = ControlCommandLine.tabAgentHints(id: "ID", agentType: .codex, workspaceName: "app", tabNumber: 3)

        XCTAssertEqual(claude.next, "splex tab wait ID --timeout 540")
        XCTAssertTrue(claude.note.contains("若 wait 返回時有 Tab agent 是 waiting"))
        XCTAssertFalse(claude.note.contains("任務"))
        XCTAssertTrue(claude.note.hasSuffix("回報時請告訴使用者是 app 的第 3 個 Tab；驗收完、不會再要它修改時，請執行 splex tab close ID 關掉它，才會釋出名額。"))
        XCTAssertTrue(codex.note.contains("splex tab close ID"))
        XCTAssertEqual(codex.next, "splex tab wait ID --timeout 540")
        XCTAssertTrue(codex.note.contains("背景執行 wait"))
        XCTAssertTrue(codex.note.contains("最後的回覆"))
        XCTAssertTrue(claude.note.contains("它停下來時，wait 與 status 的輸出會附上它最後的回覆"))
        XCTAssertFalse(claude.note.contains("CLI 讀不到") || codex.note.contains("CLI 讀不到"))
        XCTAssertFalse(claude.note.contains("codex 在等授權"), "等授權的限制只寫給 codex")
        XCTAssertEqual(
            ControlCommandLine.userActionAdvice("任務"),
            "若 wait 返回時有任務是 waiting、unknown 或 starting，代表它在等使用者到 Splex 處理：請告訴使用者是哪個任務、原因（reason 欄），不要馬上對這些任務再呼叫 wait（會立刻返回）。")
    }

    // MARK: - tab 子指令

    private func usageMessage(_ arguments: [String], standardInput: String = "修正登入頁", file: StaticString = #filePath, line: UInt = #line) -> String {
        guard case .usageError(let message, _) = parse(arguments, standardInput: standardInput) else {
            XCTFail("應為參數錯誤：\(arguments)", file: file, line: line)
            return ""
        }
        return message
    }

    func testParsesTabCommands() {
        XCTAssertEqual(parse(["tab", "new", "--name", "n", "--prompt", "p"]),
                       .request(.tabNew(TabNewArguments(name: "n", prompt: "p", agentType: .claude)), json: false))
        XCTAssertEqual(parse(["tab", "new", "--name", "n", "--prompt", "p", "--agent", "codex"]),
                       .request(.tabNew(TabNewArguments(name: "n", prompt: "p", agentType: .codex)), json: false))
        XCTAssertEqual(parse(["tab", "list"]), .request(.tabList, json: false))
        XCTAssertEqual(parse(["tab", "status", "X"]), .request(.tabStatus(id: "X"), json: false))
        XCTAssertEqual(parse(["tab", "close", "X"]), .request(.tabClose(id: "X"), json: false))
        XCTAssertEqual(parse(["tab", "wait", "A", "B", "A", "--timeout", "0"]),
                       .request(.tabWait(ids: ["A", "B"], timeout: 0), json: false))
    }

    func testTabNewRejectsBaseAndRepo() {
        for option in ["--base", "--repo"] {
            let message = usageMessage(["tab", "new", "--name", "n", "--prompt", "p", option, "x"])
            XCTAssertTrue(message.contains("tab new 不接受 \(option)"), message)
            XCTAssertTrue(message.contains("用法見 splex tab new --help"), message)
        }
    }

    func testTabNewNameErrorDoesNotSuggestEnglish() {
        let message = usageMessage(["tab", "new", "--prompt", "p"])
        let expected = """
            必須用 --name 給 Tab agent 名稱（例如 --name write-tests）。
            範例：
              splex tab new --name write-tests --prompt-file - <<'EOF'
              幫 LoginViewModel 補單元測試；只改 Tests/ 底下的檔案，不要 commit。
              EOF
            """
        XCTAssertEqual(message, expected)
        XCTAssertFalse(message.contains("英文"))
        XCTAssertFalse(message.contains("branch"))
    }

    func testTabPromptErrorsUseTabWording() {
        let example = "splex tab new --name write-tests --prompt-file - <<'EOF'"
        let missing = usageMessage(["tab", "new", "--name", "n"])
        XCTAssertTrue(missing.hasPrefix("必須用 --prompt 或 --prompt-file 給 Tab agent 的描述。"), missing)
        XCTAssertTrue(missing.contains(example), missing)
        let blank = usageMessage(["tab", "new", "--name", "n", "--prompt-file", "-"], standardInput: "  \n")
        XCTAssertTrue(blank.hasPrefix("描述是空白。"), blank)
        XCTAssertTrue(blank.contains(example), blank)
        XCTAssertFalse(blank.contains("任務"))
    }

    func testTabErrorsSayTabAgent() {
        let none = usageMessage(["tab", "wait"])
        XCTAssertTrue(none.contains("tab wait 至少要給一個 Tab agent ID"), none)
        let two = usageMessage(["tab", "status", "A", "B"])
        XCTAssertTrue(two.contains("Tab agent ID"), two)
        let many = usageMessage(["tab", "wait"] + (0..<33).map { "ID\($0)" })
        XCTAssertTrue(many.contains("Tab agent ID"), many)
        for message in [none, two, many] {
            XCTAssertFalse(message.contains("任務"), message)
        }
    }

    func testTabAgentAndTimeoutValidation() {
        let agent = usageMessage(["tab", "new", "--name", "n", "--prompt", "p", "--agent", "copilot"])
        XCTAssertTrue(agent.contains("--agent 只能是 claude、codex"), agent)
        XCTAssertTrue(agent.contains("用法見 splex tab new --help"), agent)
        let timeout = usageMessage(["tab", "wait", "X", "--timeout", "86401"])
        XCTAssertTrue(timeout.contains("用法見 splex tab wait --help"), timeout)
    }

    func testTabHelpTopics() {
        XCTAssertEqual(parse(["tab", "new", "--help"]), .help(ControlCommandLine.commandHelp("tab new")!))
        guard case .help(let wait) = parse(["tab", "wait", "--help"]) else { return XCTFail("應為說明") }
        XCTAssertTrue(wait.contains("run_in_background"))
        XCTAssertTrue(wait.contains("splex tab wait"))
    }

    func testTabStatusHelpExplainsStarting() throws {
        let help = try XCTUnwrap(ControlCommandLine.commandHelp("tab status"))
        XCTAssertTrue(help.contains("前景不是該 agent：還在啟動，或已改跑別的程式，60 秒後算停下來"))
    }

    func testTabCloseRejectsWrongArguments() {
        for arguments in [["tab", "close"], ["tab", "close", "A", "B"]] {
            let message = usageMessage(arguments)
            XCTAssertTrue(message.contains("tab close 要給剛好一個 Tab agent ID"), message)
            XCTAssertTrue(message.contains("用法見 splex tab close --help"), message)
        }
        let force = usageMessage(["tab", "close", "A", "--timeout", "5"])
        XCTAssertTrue(force.contains("tab close 不接受 --timeout"), force)
    }

    /// 任務由使用者合併，CLI 沒有 `task close`；只能用 `task discard` 收尾。
    func testTaskHasNoCloseCommand() {
        let message = usageMessage(["task", "close", "A"])
        XCTAssertTrue(message.contains("不認得的子指令：task close"), message)
        let missing = usageMessage(["task"])
        XCTAssertTrue(missing.contains("（new、list、status、wait、discard）"), missing)
        let tab = usageMessage(["tab"])
        XCTAssertTrue(tab.contains("（new、list、status、wait、close）"), tab)
    }

    func testTaskDiscardParsesOneID() {
        XCTAssertEqual(parse(["task", "discard", "A"]), .request(.taskDiscard(id: "A"), json: false))
        XCTAssertEqual(parse(["task", "discard", "A", "--json"]), .request(.taskDiscard(id: "A"), json: true))
        for arguments in [["task", "discard"], ["task", "discard", "A", "B"]] {
            let message = usageMessage(arguments)
            XCTAssertTrue(message.contains("task discard 要給剛好一個任務 ID"), message)
            XCTAssertTrue(message.contains("用法見 splex task discard --help"), message)
        }
        XCTAssertTrue(usageMessage(["task", "discard", "A", "--force"]).contains("不認得的選項：--force"), "沒有強制選項")
        XCTAssertTrue(usageMessage(["task", "discard", "A", "--full-access"]).contains("task discard 不接受 --full-access"))
        XCTAssertTrue(usageMessage(["tab", "discard", "A"]).contains("不認得的子指令：tab discard"))
    }

    func testTaskDiscardHelp() throws {
        let help = try XCTUnwrap(ControlCommandLine.commandHelp("task discard"))
        for phrase in ["splex task discard <ID>", "畫面上的丟棄相同", "釋出", "這個終端機", "idle 或 exited", "splex tab close <ID>",
                       "還沒 commit", "既沒合併進基底 branch、也沒 push", "squash", "git fetch", "沒有強制選項", "cleanupFailed"] {
            XCTAssertTrue(help.contains(phrase), "task discard 說明缺少：\(phrase)")
        }
        XCTAssertTrue(ControlCommandLine.helpText.contains("splex task discard <ID>"))
        XCTAssertTrue(ControlCommandLine.helpText.contains("Bash(splex task discard:*)"))
        XCTAssertFalse(ControlCommandLine.helpText.contains("（以及丟棄任務）"), "舊說明要拿掉")
    }

    func testRenderTaskDiscarded() {
        let response = ControlResponse.taskDiscarded(ControlTaskDiscarded(id: "X", name: "修\t登入", branch: "task/fix-login"))

        let output = ControlCommandLine.render(response, json: false)

        XCTAssertEqual(output.stdout, "discarded\tX\nname\t修\\t登入\nbranch\ttask/fix-login\n")
        XCTAssertEqual(output.stderr, "")
        XCTAssertEqual(output.exitCode, 0)
        XCTAssertEqual(ControlCommandLine.render(.failure(.notDiscardable, "m"), json: false).exitCode, 1)
    }

    func testFullAccessFlagOnlyWithCodex() {
        XCTAssertEqual(
            parse(["task", "new", "--name", "fix", "--prompt", "p", "--agent", "codex", "--full-access"]),
            .request(.taskNew(TaskNewArguments(
                name: "fix", prompt: "p", base: nil, repo: nil, agentType: .codex, fullAccess: true)), json: false))
        XCTAssertEqual(
            parse(["tab", "new", "--full-access", "--name", "fix", "--prompt", "p", "--agent", "codex"]),
            .request(.tabNew(TabNewArguments(name: "fix", prompt: "p", agentType: .codex, fullAccess: true)), json: false))
        XCTAssertEqual(
            parse(["tab", "new", "--name", "fix", "--prompt", "p", "--agent", "codex"]),
            .request(.tabNew(TabNewArguments(name: "fix", prompt: "p", agentType: .codex, fullAccess: false)), json: false))

        let claude = usageMessage(["task", "new", "--name", "fix", "--prompt", "p", "--full-access"])
        XCTAssertTrue(claude.contains("--full-access 只能搭配 --agent codex"), claude)
        XCTAssertTrue(usageMessage(["tab", "new", "--name", "f", "--prompt", "p", "--agent", "codex", "--full-access=yes"])
            .contains("--full-access 不接受值"))
        XCTAssertTrue(usageMessage(["tab", "new", "--name", "f", "--prompt", "p", "--agent", "codex", "--full-access", "--full-access"])
            .contains("--full-access 只能給一次"))
        XCTAssertTrue(usageMessage(["task", "list", "--full-access"]).contains("task list 不接受 --full-access"))
    }

    func testFullAccessHelp() throws {
        for name in ["task new", "tab new"] {
            let help = try XCTUnwrap(ControlCommandLine.commandHelp(name))
            for phrase in ["[--full-access]", "只能搭配 --agent codex", "--dangerously-bypass-approvals-and-sandbox", "沒有沙箱", "使用者明確同意"] {
                XCTAssertTrue(help.contains(phrase), "\(name) 說明缺少：\(phrase)")
            }
        }
    }

    func testTabCloseHelp() throws {
        let help = try XCTUnwrap(ControlCommandLine.commandHelp("tab close"))
        for phrase in ["splex tab close <ID>", "自己", "idle", "exited", "結果檔", "名額"] {
            XCTAssertTrue(help.contains(phrase), "tab close 說明缺少：\(phrase)")
        }
        XCTAssertNil(ControlCommandLine.commandHelp("task close"))
        XCTAssertTrue(ControlCommandLine.helpText.contains("splex tab close <ID>"))
        XCTAssertTrue(ControlCommandLine.helpText.contains("Bash(splex tab close:*)"))
        XCTAssertFalse(ControlCommandLine.helpText.contains("CLI 不能關"), "舊說明要拿掉")
    }

    func testRenderTabClosed() {
        let response = ControlResponse.tabClosed(ControlTabClosed(id: "X", name: "寫\t測試", workspaceName: "總窗口"))

        let output = ControlCommandLine.render(response, json: false)

        XCTAssertEqual(output.stdout, "closed\tX\nname\t寫\\t測試\nworkspace\t總窗口\n")
        XCTAssertEqual(output.stderr, "")
        XCTAssertEqual(output.exitCode, 0)
        XCTAssertEqual(ControlCommandLine.render(.failure(.agentNotStopped, "m"), json: false).exitCode, 1)
    }

    func testTabNewHelpCoversSpec47() throws {
        let help = try XCTUnwrap(ControlCommandLine.commandHelp("tab new"))
        for phrase in ["沒有隔離", "git stash", "checkout", "reset", "全專案格式化", "DerivedData", "$TMPDIR", "最後的回覆",
                       "第 N 個 Tab", "釋出名額", "任務的檢查", "不能混用", "splex tab list"] {
            XCTAssertTrue(help.contains(phrase), "tab new 說明缺少：\(phrase)")
        }
        XCTAssertTrue(ControlCommandLine.helpText.contains("Bash(splex tab wait:*)"))
        XCTAssertTrue(ControlCommandLine.helpText.contains("Bash(splex tab list:*)"))
        XCTAssertTrue(ControlCommandLine.helpText.contains("Bash(splex tab status:*)"))
        XCTAssertTrue(ControlCommandLine.helpText.contains("不能混用"))
        XCTAssertTrue(ControlCommandLine.helpText.contains("tab new 請保留詢問"))
        XCTAssertTrue(try XCTUnwrap(ControlCommandLine.commandHelp("tab wait")).contains(ControlCommandLine.userActionAdvice("Tab agent")))
    }

    func testTaskMessagesUnchanged() {
        XCTAssertEqual(
            usageMessage(["task", "new", "--prompt", "p"]),
            """
            必須用 --name 給任務名稱（建議用英文，例如 --name fix-login）。
            範例：
              splex task new --name fix-login --prompt-file - <<'EOF'
              修正登入頁在 Safari 上按 Enter 沒反應的問題
              EOF
            """)
        XCTAssertEqual(usageMessage(["task", "wait"]), "task wait 至少要給一個任務 ID\n用法見 splex task wait --help")
        XCTAssertEqual(
            usageMessage(["task", "wait", "X", "--timeout", "86401"]),
            "--timeout 必須是 0–86400 的整數秒數（收到 86401）\n用法見 splex task wait --help")
    }
}
