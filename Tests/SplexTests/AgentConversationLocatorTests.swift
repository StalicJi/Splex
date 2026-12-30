import XCTest
@testable import Splex

/// 用假的家目錄模擬三個 AI CLI 的狀態檔，驗證對話對應規則：對得上才接回，分不出來時不猜。
final class AgentConversationLocatorTests: XCTestCase {
    private var home: URL!
    private let startedAt = Date(timeIntervalSince1970: 1_792_000_000)
    private lazy var process = AgentProcess(pid: 4242, startedAt: startedAt, workingDirectory: "/work/app")

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("AgentConversationLocatorTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    private var locator: AgentConversationLocator { AgentConversationLocator(homeDirectory: home) }

    private func write(_ text: String, to path: String) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - Claude Code

    func testClaudeUsesSessionRegisteredForPid() throws {
        try write(#"{"pid":4242,"sessionId":"abc","cwd":"/work/app"}"#, to: ".claude/sessions/4242.json")
        XCTAssertNil(locator.conversation(of: .claude, in: process), "還沒有對話內容時沒有可接回的對話")

        try write("{}", to: ".claude/projects/-work-app/abc.jsonl")
        XCTAssertEqual(locator.conversation(of: .claude, in: process),
                       AgentConversation(agent: .claude, id: "abc", directory: "/work/app"))

        let other = AgentProcess(pid: 9999, startedAt: startedAt, workingDirectory: "/work/app")
        XCTAssertNil(locator.conversation(of: .claude, in: other), "別的 pid 不能借用這段對話")
    }

    func testClaudeEncodesDirectoryFromMatchingTranscriptWithPunctuationAndChinese() throws {
        let directory = "/private/tmp/專案.a_b"
        let moved = AgentProcess(pid: 4242, startedAt: startedAt, workingDirectory: directory)
        try write(#"{"pid":4242,"sessionId":"abc","cwd":"/work/app"}"#, to: ".claude/sessions/4242.json")
        try write("{}", to: ".claude/projects/-private-tmp----a-b/abc.jsonl")

        let conversation = try XCTUnwrap(locator.conversation(of: .claude, in: moved))
        XCTAssertEqual(conversation.id, "abc")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(conversation)) as? [String: Any])
        XCTAssertEqual(json["directory"] as? String, directory)
    }

    /// 2.1.319 把對話停放成背景 job：前景登記檔多了 parkedJobId，對話 fork 成新 session 交給背景程序繼續。
    /// 接回要用 fork 出來的新 session，否則會回到停放前的舊對話，後面的進度看不到。
    func testClaudeFollowsParkedJobToForkedSession() throws {
        try write(#"{"pid":4242,"sessionId":"front","parkedJobId":"job1"}"#, to: ".claude/sessions/4242.json")
        try write(#"{"pid":5353,"sessionId":"forked","kind":"bg","jobId":"job1"}"#, to: ".claude/sessions/5353.json")
        // daemon 預先開好的備用程序也是 bg，但 jobId 不同，不能被認成這個窗格的 job。
        try write(#"{"pid":6464,"sessionId":"spare","kind":"bg","jobId":"spare1"}"#, to: ".claude/sessions/6464.json")
        try write("{}", to: ".claude/projects/-work-app/front.jsonl")
        try write("{}", to: ".claude/projects/-work-app/forked.jsonl")
        try write("{}", to: ".claude/projects/-work-app/spare.jsonl")

        XCTAssertEqual(locator.conversation(of: .claude, in: process), AgentConversation(agent: .claude, id: "forked"))
    }

    func testClaudeFallsBackToOwnSessionWhenParkedJobIsGone() throws {
        try write(#"{"pid":4242,"sessionId":"front","parkedJobId":"job1"}"#, to: ".claude/sessions/4242.json")
        try write("{}", to: ".claude/projects/-work-app/front.jsonl")

        XCTAssertEqual(locator.conversation(of: .claude, in: process),
                       AgentConversation(agent: .claude, id: "front", directory: "/work/app"),
                       "背景 job 已結束時用前景自己的對話")
    }

    // MARK: - Copilot

    func testCopilotUsesSessionHeldByPid() throws {
        try write("", to: ".copilot/session-state/other/inuse.1111.lock")
        try write("{}", to: ".copilot/session-state/other/events.jsonl")
        try write("", to: ".copilot/session-state/mine/inuse.4242.lock")
        XCTAssertNil(locator.conversation(of: .copilot, in: process), "還沒送出訊息的 session 不接回")

        try write("{}", to: ".copilot/session-state/mine/events.jsonl")
        XCTAssertEqual(locator.conversation(of: .copilot, in: process), AgentConversation(agent: .copilot, id: "mine"))
    }

    // MARK: - Codex

    /// 建立只有查詢用到的欄位的 threads 資料表。
    private func makeCodexDatabase(version: Int = 5, rows: [(id: String, cwd: String, updatedAt: Date, source: String, threadSource: String)]) throws {
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex/sessions"), withIntermediateDirectories: true)
        var sql = """
            CREATE TABLE threads (id TEXT PRIMARY KEY, rollout_path TEXT NOT NULL, updated_at INTEGER NOT NULL,
              updated_at_ms INTEGER, source TEXT NOT NULL, cwd TEXT NOT NULL, archived INTEGER NOT NULL DEFAULT 0,
              thread_source TEXT);
            """
        for row in rows {
            let rollout = home.appendingPathComponent(".codex/sessions/rollout-\(row.id).jsonl").path
            try "{}".write(toFile: rollout, atomically: true, encoding: .utf8)
            let ms = Int64(row.updatedAt.timeIntervalSince1970 * 1000)
            sql += "INSERT INTO threads VALUES ('\(row.id)', '\(rollout)', \(ms / 1000), \(ms), '\(row.source)', '\(row.cwd)', 0, '\(row.threadSource)');\n"
        }
        let sqlite = Process()
        sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        sqlite.arguments = [home.appendingPathComponent(".codex/state_\(version).sqlite").path, sql]
        try sqlite.run()
        sqlite.waitUntilExit()
        XCTAssertEqual(sqlite.terminationStatus, 0)
    }

    func testCodexPicksOnlyThreadInSameDirectorySinceProcessStarted() throws {
        let later = startedAt.addingTimeInterval(30)
        try makeCodexDatabase(rows: [
            ("mine", "/work/app", later, "cli", "user"),
            ("old", "/work/app", startedAt.addingTimeInterval(-3600), "cli", "user"),
            ("elsewhere", "/work/other", later, "cli", "user"),
            ("batch", "/work/app", later, "exec", "user"),
            ("child", "/work/app", later, #"{"subagent":"review"}"#, "subagent"),
        ])
        XCTAssertEqual(locator.conversation(of: .codex, in: process), AgentConversation(agent: .codex, id: "mine"))
    }

    func testCodexWithSeveralCandidatesFallsBackToPicker() throws {
        let later = startedAt.addingTimeInterval(30)
        try makeCodexDatabase(rows: [("one", "/work/app", later, "cli", "user"), ("two", "/work/app", later, "vscode", "")])
        XCTAssertEqual(locator.conversation(of: .codex, in: process), AgentConversation(agent: .codex, id: nil))
    }

    func testCodexWithoutConversationOrDatabaseHasNothingToResume() throws {
        XCTAssertNil(locator.conversation(of: .codex, in: process), "沒有資料庫")
        try makeCodexDatabase(rows: [("old", "/work/app", startedAt.addingTimeInterval(-3600), "cli", "user")])
        XCTAssertNil(locator.conversation(of: .codex, in: process), "程序啟動後沒有更新過的對話")
    }

    func testCodexReadsNewestStateDatabase() throws {
        try makeCodexDatabase(version: 4, rows: [("stale", "/work/app", startedAt.addingTimeInterval(30), "cli", "user")])
        try makeCodexDatabase(version: 5, rows: [("fresh", "/work/app", startedAt.addingTimeInterval(30), "cli", "user")])
        XCTAssertEqual(locator.conversation(of: .codex, in: process)?.id, "fresh")
    }

    // MARK: - 接回的指令

    func testResumeLaunchPassesIdThroughEnvironment() {
        let launch = AgentConversation(agent: .claude, id: "abc'; rm -rf ~; '").resumeLaunch
        XCTAssertTrue(launch.command!.contains(#"claude --resume "$SPLEX_RESUME_CONVERSATION""#))
        XCTAssertFalse(launch.command!.contains("rm -rf"), "對話 ID 不拼進指令字串")
        XCTAssertEqual(launch.environment[AgentConversation.resumeEnvironmentKey], "abc'; rm -rf ~; '")
        XCTAssertTrue(launch.command!.hasSuffix(#"exec "${SHELL:-/bin/zsh}" -l'"#), "AI CLI 結束後回到 Shell")

        XCTAssertTrue(AgentConversation(agent: .copilot, id: "x").resumeLaunch.command!.contains(#"copilot --resume "$SPLEX_RESUME_CONVERSATION""#))
        XCTAssertTrue(AgentConversation(agent: .codex, id: "x").resumeLaunch.command!.contains(#"codex resume "$SPLEX_RESUME_CONVERSATION""#))
        let picker = AgentConversation(agent: .codex, id: nil).resumeLaunch
        XCTAssertTrue(picker.command!.contains("'codex resume;"), "分不出對話時開 Codex 的選單")
        XCTAssertTrue(picker.environment.isEmpty)
    }

    /// 用跟 Ghostty 在 macOS 一樣的方式（`bash --noprofile --norc -c "exec -l <指令>"`）實際跑一次，
    /// 把 claude 換成印出參數的假指令，確認引號與環境變數正確展開。
    func testResumeCommandRunsInShell() throws {
        let bin = home.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let fake = bin.appendingPathComponent("claude")
        try "#!/bin/sh\nprintf 'ARGS:%s|%s\\n' \"$1\" \"$2\"\nexit 0\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        let launch = AgentConversation(agent: .claude, id: "id with space").resumeLaunch
        // 最後的 exec 會開互動 Shell，測試裡把 Shell 換成只印出環境變數就結束的腳本。
        let fakeShell = bin.appendingPathComponent("fakeshell")
        try """
            #!/bin/sh
            if [ "$1" = "-lic" ]; then PATH="\(bin.path):$PATH"; export PATH; exec /bin/sh -c "$2"; fi
            printf 'SHELL_ENV:%s\\n' "${SPLEX_RESUME_CONVERSATION-unset}"
            """.write(to: fakeShell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeShell.path)

        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/bash")
        shell.arguments = ["--noprofile", "--norc", "-c", "exec -l \(launch.command!)"]
        shell.environment = ["SHELL": fakeShell.path, "PATH": "/usr/bin:/bin"].merging(launch.environment) { $1 }
        let output = Pipe()
        shell.standardOutput = output
        try shell.run()
        shell.waitUntilExit()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(text.contains("ARGS:--resume|id with space"), text)
        XCTAssertTrue(text.contains("SHELL_ENV:unset"), "回到 Shell 時不留下對話 ID：\(text)")
    }
}
