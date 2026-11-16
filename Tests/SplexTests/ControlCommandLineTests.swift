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
            "並等待任務的 agent 停下來",
            "Workspace 與 agent（claude 或 codex）",
            "交給新任務的 agent",
            "讀不到 agent 的狀態",
            "agent 尚未啟動",
            "沒有執行中的 agent，終端機回到 shell",
            "每個任務的 agent 停下來",
            "交給一個新的 agent（claude 或 codex）執行",
            "讓 Splex 終端機裡的 claude 開任務",
            "id、name、agentType、branch、worktree 等，以及（claude 任務才有）可以直接複製的 wait 指令（next）。",
        ] {
            XCTAssertTrue(full.contains(new), "新句子缺少：\(new)")
        }
    }

    func testHelpAndVersion() {
        XCTAssertEqual(parse(["--help"]), .help(ControlCommandLine.helpText))
        XCTAssertEqual(parse(["-h"]), .help(ControlCommandLine.helpText))
        XCTAssertEqual(parse(["task", "wait", "--help"]), .help(ControlCommandLine.commandHelp("task wait")!))
        XCTAssertEqual(parse(["task", "new", "--name", "a", "--help"]), .help(ControlCommandLine.commandHelp("task new")!))
        XCTAssertEqual(parse(["--version"]), .version("splex 0.3.0（協定 3）"))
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

    private static let codexNote = "已交給 codex。codex 在等授權時 Splex 看不出來，wait 可能等到逾時。請回報任務 ID，結果由使用者在 Splex 審閱；需要時用 splex task status 5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33 查詢。"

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

    func testCodexTaskNewHasNoWaitHint() {
        let lines = ControlCommandLine.render(.task(codexSummary), json: false).stdout.split(separator: "\n").map(String.init)

        XCTAssertFalse(lines.contains { $0.hasPrefix("next\t") })
        XCTAssertTrue(lines.contains("note\t" + Self.codexNote))
    }

    func testCodexTaskStatusHasNoWaitHint() {
        let output = ControlCommandLine.render(.task(codexSummary), json: false)

        XCTAssertFalse(output.stdout.contains("splex task wait"))
        XCTAssertFalse(output.stdout.contains("next\t"))
        XCTAssertTrue(output.stdout.contains("note\t" + Self.codexNote + "\n"))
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
        let decoded = try JSONDecoder().decode(ControlResponse.self, from: Data(failure.stdout.utf8))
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
        XCTAssertEqual(try JSONDecoder().decode(ControlResponse.self, from: Data(connection.stdout.utf8)), .failure(.connectionFailed, "Splex 沒有在執行"))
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

    // MARK: - submit／send／close

    func testSubmitAndCloseParseWithOneID() {
        XCTAssertEqual(parse(["task", "submit", "ID-1"]), .request(.taskSubmit(id: "ID-1"), json: false))
        XCTAssertEqual(parse(["task", "close", "ID-1", "--json"]), .request(.taskClose(id: "ID-1"), json: true))
    }

    func testSubmitAndCloseRequireExactlyOneID() {
        assertUsageError(["task", "submit"])
        assertUsageError(["task", "close"])
        assertUsageError(["task", "submit", "A", "B"])
        assertUsageError(["task", "close", "A", "B"])
        assertUsageError(["task", "submit", "A", "--message", "x"])
    }

    func testSendWithMessageText() {
        XCTAssertEqual(
            parse(["task", "send", "ID-1", "--message", "請補測試"]),
            .request(.taskSend(id: "ID-1", message: "請補測試"), json: false))
    }

    func testSendReadsStandardInputForMessageFileDash() {
        XCTAssertEqual(
            parse(["task", "send", "ID-1", "--message-file", "-"], standardInput: "多行\n訊息"),
            .request(.taskSend(id: "ID-1", message: "多行\n訊息"), json: false))
        XCTAssertEqual(readSources, [.standardInput])
    }

    func testSendResolvesMessageFileAgainstCwd() {
        _ = parse(["task", "send", "ID-1", "--message-file", "notes/m.txt"], file: Data("內容".utf8))
        XCTAssertEqual(readSources, [.file("/Users/me/app/notes/m.txt")])
    }

    func testSendMessageRuleViolationsAreUsageErrors() {
        assertUsageError(["task", "send", "ID-1"])
        assertUsageError(["task", "send", "--message", "x"])
        assertUsageError(["task", "send", "ID-1", "--message", "x", "--message-file", "-"])
        assertUsageError(["task", "send", "ID-1", "--message", "  \n"])
        assertUsageError(["task", "send", "ID-1", "--message-file", ""])
        assertUsageError(["task", "send", "ID-1", "--message-file", "nope.txt"])
        assertUsageError(["task", "send", "A", "B", "--message", "x"])
        assertUsageError(["task", "send", "ID-1", "--message", "x", "--prompt", "y"])
    }

    func testSendMessageSizeLimit() {
        let atLimit = String(repeating: "a", count: ControlProtocol.maxPromptBytes)
        guard case .request = parse(["task", "send", "ID-1", "--message-file", "-"], standardInput: atLimit) else {
            return XCTFail("剛好上限應該接受")
        }
        assertUsageError(["task", "send", "ID-1", "--message-file", "-"], standardInput: atLimit + "a")
    }

    func testNewRejectsMessageOptions() {
        assertUsageError(["task", "new", "--name", "a", "--prompt", "b", "--message", "c"])
    }

    func testRenderClosed() {
        let output = ControlCommandLine.render(.closed(ControlCloseResult(id: "ID-1", branch: "task/fix")), json: false)

        XCTAssertEqual(output.stdout, "closed\tID-1\nbranch\ttask/fix\n")
        XCTAssertEqual(output.stderr, "")
        XCTAssertEqual(output.exitCode, 0)
    }

    func testRenderClosedWithWarningAddsWarningLine() {
        let result = ControlCloseResult(id: "ID-1", branch: "task/fix", warning: "MR 已合併，但 Splex 清理未完成")
        let output = ControlCommandLine.render(.closed(result), json: false)

        XCTAssertEqual(output.stdout, "closed\tID-1\nbranch\ttask/fix\nwarning\tMR 已合併，但 Splex 清理未完成\n")
        XCTAssertEqual(output.exitCode, 0)
    }

    func testRenderClosedJSONIsOneLine() {
        let output = ControlCommandLine.render(.closed(ControlCloseResult(id: "ID-1", branch: "task/fix")), json: true)

        XCTAssertEqual(output.stdout.filter { $0 == "\n" }.count, 1)
        XCTAssertTrue(output.stdout.contains("\"closed\":true"))
        XCTAssertEqual(output.exitCode, 0)
    }

    func testStatusShowsCheckLines() {
        var task = summary
        task.state = "awaitingMerge"
        task.port = 4110
        task.submittedCommit = "abc1234"
        task.check = ControlCheckSummary(outcome: "failed", stale: true, failedStep: "test", outputTail: "第一行\n第二行\tX")

        let lines = ControlCommandLine.render(.task(task), json: false).stdout.split(separator: "\n").map(String.init)

        XCTAssertTrue(lines.contains("state\tawaitingMerge"))
        XCTAssertTrue(lines.contains("port\t4110"))
        XCTAssertTrue(lines.contains("submittedCommit\tabc1234"))
        XCTAssertTrue(lines.contains("check\tfailed"))
        XCTAssertTrue(lines.contains("checkStale\ttrue"))
        XCTAssertTrue(lines.contains("checkFailedStep\ttest"))
        XCTAssertTrue(lines.contains("checkOutput\t第一行\\n第二行\\tX"))
    }

    func testStatusOmitsCheckLinesWhenAbsent() {
        let text = ControlCommandLine.render(.task(summary), json: false).stdout
        for key in ["port\t", "submittedCommit\t", "check\t", "checkStale\t", "checkFailedStep\t", "checkOutput\t"] {
            XCTAssertFalse(text.contains("\n\(key)") || text.hasPrefix(key), key)
        }
        var fresh = summary
        fresh.check = ControlCheckSummary(outcome: "passed", stale: false, failedStep: nil, outputTail: nil)
        let freshText = ControlCommandLine.render(.task(fresh), json: false).stdout
        XCTAssertTrue(freshText.contains("check\tpassed\n"))
        XCTAssertFalse(freshText.contains("checkStale"))
    }

    func testNewFailureCodesExitOne() {
        for code in [ControlErrorCode.wrongState, .checksNotPassed, .notMerged, .setupFailed, .gitLabFailed] {
            XCTAssertEqual(ControlCommandLine.render(.failure(code, "x"), json: false).exitCode, 1, code.rawValue)
        }
        XCTAssertEqual(ControlCommandLine.render(.failure(.busy, "x"), json: false).exitCode, 3)
    }

    func testHelpListsNewSubcommands() {
        let help = ControlCommandLine.helpText
        for phrase in [
            "splex task submit <ID>",
            "splex task send <ID> (--message <文字> | --message-file <路徑|->)",
            "splex task close <ID>",
            "只有開這個任務的主管 Workspace",
            "awaitingMerge",
            "submittedCommit",
            "wrong_state", "checks_not_passed", "not_merged", "setup_failed", "gitlab_failed",
        ] {
            XCTAssertTrue(help.contains(phrase), "說明缺少：\(phrase)")
        }
        for name in ["task submit", "task send", "task close"] {
            let section = ControlCommandLine.commandHelp(name)
            XCTAssertNotNil(section, name)
            XCTAssertTrue(section!.contains("只有開這個任務的主管 Workspace"), name)
        }
        XCTAssertEqual(parse(["task", "send", "--help"]), .help(ControlCommandLine.commandHelp("task send")!))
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

    /// 主管會讀 help：審閱說明要和 submit／close 一致，允許清單要明說 submit／send／close 保留確認，close 要說明 warning 行。
    func testHelpExplainsSupervisorCommandsAndCloseWarning() {
        let help = ControlCommandLine.helpText
        XCTAssertTrue(help.contains("本機審閱與合併由使用者在 Splex 操作；CLI 只能送出（push）與在 GitLab 合併後關閉"))
        XCTAssertFalse(help.contains("CLI 做不到"), "舊說法和 submit／close 矛盾")
        XCTAssertTrue(help.contains("splex task submit／send／close 會 push、對 agent 輸入文字，請保留確認，不要加入允許清單"))
        XCTAssertEqual(
            ControlCommandLine.commandHelp("task submit")?.contains("請保留確認，不要加入允許清單"), true, "單一指令的說明也帶允許清單段落")
        let close = ControlCommandLine.commandHelp("task close") ?? ""
        XCTAssertTrue(close.contains("warning<TAB>"), close)
        XCTAssertTrue(help.contains("清理未完成時多一行 warning"))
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
}
