import XCTest
@testable import Splex

/// `~/.claude/settings.json` 的接上／中斷連接與轉接腳本（spec 第 4、5、6 節）。
/// 全部在暫存目錄的假 HOME 裡跑，不碰真正的 `~/.claude`；子程序的環境一律明確給定。
final class ClaudeUsageConnectionTests: XCTestCase {
    private struct Run {
        var stdout: String
        var exitCode: Int32
    }

    private static let fakeCLIPath = "/nonexistent/splex"
    private static let statusLineInput =
        #"{"rate_limits":{"five_hour":{"used_percentage":42,"resets_at":1800010000}}}"#

    private var root: URL!
    private var home: URL!

    private var claudeFolder: URL { home.appending(path: ".claude") }
    private var settingsURL: URL { claudeFolder.appending(path: "settings.json") }
    private var originalURL: URL { claudeFolder.appending(path: "splex-statusline-original.json") }
    private var scriptURL: URL { claudeFolder.appending(path: "splex-statusline.sh") }
    private var backupURL: URL { claudeFolder.appending(path: "settings.json.splex-backup") }
    private var snapshotURL: URL { claudeFolder.appending(path: "splex-usage.json") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "ClaudeUsage-\(UUID().uuidString)")
        home = root.appending(path: "home")
        try FileManager.default.createDirectory(at: claudeFolder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: - 輔助

    private func connection(cliPath: String = fakeCLIPath) -> ClaudeUsageConnection {
        ClaudeUsageConnection(home: home, cliPath: cliPath)
    }

    private func writeSettings(_ text: String) throws {
        try Data(text.utf8).write(to: settingsURL)
    }

    private func writeSettings(_ object: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: settingsURL)
    }

    private func parsedObject(at url: URL) throws -> NSDictionary {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        return try XCTUnwrap(object as? NSDictionary)
    }

    private func settingsObject() throws -> NSDictionary { try parsedObject(at: settingsURL) }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func splexStatusLine() -> NSDictionary {
        ["type": "command", "command": ClaudeUsageConnection.statusLineCommand]
    }

    private func makeExecutable(named name: String) throws -> String {
        let url = root.appending(path: name)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    /// 照 Claude Code 的方式執行 Splex 的 statusLine 指令。
    /// 超過 `timeout` 秒還沒結束就終止它並讓測試失敗，腳本出錯（例如無限遞迴）也不會卡住整套測試。
    private func runStatusLine(
        input: String = statusLineInput, timeout: TimeInterval = 10,
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> Run {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", ClaudeUsageConnection.statusLineCommand]
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try stdin.fileHandleForWriting.close()
        guard exited.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            XCTFail("statusLine 指令 \(timeout) 秒內沒有結束", file: file, line: line)
            return Run(stdout: "", exitCode: -1)
        }
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        return Run(stdout: String(decoding: output, as: UTF8.self), exitCode: process.terminationStatus)
    }

    private func permissions(of url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    private func scriptText() throws -> String {
        String(decoding: try Data(contentsOf: scriptURL), as: UTF8.self)
    }

    // MARK: - 接上與中斷連接

    func testConnectWithoutStatusLine() throws {
        try writeSettings(["model": "opus"])
        try Data("{}".utf8).write(to: snapshotURL)

        try connection().connect()

        let settings = try settingsObject()
        XCTAssertEqual(settings["statusLine"] as? NSDictionary, splexStatusLine())
        XCTAssertEqual(settings["model"] as? String, "opus")
        XCTAssertEqual(try parsedObject(at: originalURL), ["statusLine": NSNull()])
        XCTAssertTrue(try scriptText().contains("\noriginal_command=''\n"))
        let permissions = try FileManager.default.attributesOfItem(atPath: scriptURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o755)

        try connection().disconnect()

        XCTAssertEqual(try settingsObject(), ["model": "opus"])
        XCTAssertFalse(exists(originalURL))
        XCTAssertFalse(exists(scriptURL))
        XCTAssertFalse(exists(snapshotURL))
    }

    func testConnectKeepsExistingStatusLineFields() throws {
        let original: NSDictionary = ["type": "command", "command": "sh ~/a.sh", "padding": 2, "refreshInterval": 10]
        try writeSettings(["statusLine": original])

        try connection().connect()

        let connected = try XCTUnwrap(try settingsObject()["statusLine"] as? NSDictionary)
        XCTAssertEqual(connected, [
            "type": "command", "command": ClaudeUsageConnection.statusLineCommand, "padding": 2, "refreshInterval": 10,
        ])

        try connection().disconnect()

        XCTAssertEqual(try settingsObject()["statusLine"] as? NSDictionary, original)
    }

    func testConnectKeepsOtherSettingsContent() throws {
        let original: [String: Any] = [
            "env": ["URL": "https://a.b/c", "名稱": "中文"],
            "permissions": ["allow": ["Bash(ls:*)"]],
            "model": "opus",
        ]
        try writeSettings(original)

        try connection().connect()
        let connected = try settingsObject().mutableCopy() as! NSMutableDictionary
        connected.removeObject(forKey: "statusLine")
        XCTAssertEqual(connected, original as NSDictionary)

        try connection().disconnect()
        XCTAssertEqual(try settingsObject(), original as NSDictionary)
    }

    func testConnectTwiceIsNoOp() throws {
        try writeSettings(["statusLine": ["type": "command", "command": "sh ~/a.sh"]])
        try connection().connect()
        let settings = try Data(contentsOf: settingsURL)
        let original = try Data(contentsOf: originalURL)
        let script = try Data(contentsOf: scriptURL)

        try connection().connect()

        XCTAssertEqual(try Data(contentsOf: settingsURL), settings)
        XCTAssertEqual(try Data(contentsOf: originalURL), original)
        XCTAssertEqual(try Data(contentsOf: scriptURL), script)
    }

    func testConnectCreatesSettingsWhenMissing() throws {
        try connection().connect()

        XCTAssertEqual(try settingsObject(), ["statusLine": splexStatusLine()])
        XCTAssertFalse(exists(backupURL))
    }

    func testConnectRefusesInvalidJSON() throws {
        for invalid in [#"{ "a": "#, "[1,2]"] {
            try writeSettings(invalid)

            XCTAssertThrowsError(try connection().connect()) { error in
                XCTAssertEqual(error as? ClaudeUsageConnectionError, .unreadableSettings, invalid)
            }

            XCTAssertEqual(try Data(contentsOf: settingsURL), Data(invalid.utf8), invalid)
            XCTAssertFalse(exists(scriptURL), invalid)
            XCTAssertFalse(exists(originalURL), invalid)
            XCTAssertFalse(exists(backupURL), invalid)
        }
    }

    func testBackupEqualsOriginalSettings() throws {
        let original = "{\n    \"model\" : \"opus\",\n    \"env\": {\"A\": \"b/c\"}\n}\n"
        try writeSettings(original)

        try connection().connect()

        XCTAssertEqual(try Data(contentsOf: backupURL), Data(original.utf8))
    }

    func testDisconnectLeavesForeignStatusLine() throws {
        try writeSettings(["model": "opus"])
        try connection().connect()
        try writeSettings(["model": "opus", "statusLine": ["type": "command", "command": "other"]])
        let foreign = try Data(contentsOf: settingsURL)

        XCTAssertEqual(connection().state(hasUsageData: true), .overridden)

        try Data("{}".utf8).write(to: snapshotURL)
        try connection().disconnect()

        XCTAssertEqual(try Data(contentsOf: settingsURL), foreign)
        XCTAssertFalse(exists(originalURL))
        XCTAssertFalse(exists(scriptURL))
        XCTAssertFalse(exists(snapshotURL))
    }

    func testReconnectAfterOverride() throws {
        try writeSettings(["model": "opus"])
        try connection().connect()
        try writeSettings(["model": "opus", "statusLine": ["type": "command", "command": "other"]])

        try connection().connect()

        XCTAssertEqual(try parsedObject(at: originalURL), ["statusLine": ["type": "command", "command": "other"]])
        XCTAssertTrue(try scriptText().contains("\noriginal_command='other'\n"))
        XCTAssertEqual(try settingsObject()["statusLine"] as? NSDictionary, splexStatusLine())
    }

    // MARK: - 原始設定檔讀不到時的中斷連接（I1）

    func testDisconnectFallsBackToScriptWhenOriginalRecordUnreadable() throws {
        let commands = ["sh ~/a.sh", "printf '%s' \"it's\"\necho two"]
        for unreadable in ["{ bad", "[1]", "{}"] {
            for command in commands {
                let original: NSDictionary = ["type": "command", "command": command, "padding": 2]
                try writeSettings(["model": "opus", "statusLine": original])
                try connection().connect()
                try Data(unreadable.utf8).write(to: originalURL)

                try connection().disconnect()

                let settings = try settingsObject()
                XCTAssertEqual(settings["statusLine"] as? NSDictionary, original, "\(unreadable) \(command)")
                XCTAssertEqual(settings["model"] as? String, "opus")
                XCTAssertFalse(exists(originalURL))
                XCTAssertFalse(exists(scriptURL))
            }
        }
    }

    func testDisconnectFallbackRemovesStatusLineWhenScriptHadNoOriginal() throws {
        try writeSettings(["model": "opus"])
        try connection().connect()
        try Data("{ bad".utf8).write(to: originalURL)

        try connection().disconnect()

        XCTAssertEqual(try settingsObject(), ["model": "opus"])
    }

    func testDisconnectRefusesWhenOriginalRecordAndScriptUnreadable() throws {
        for brokenScript in [nil, "echo hi\n"] {
            try writeSettings(["statusLine": ["type": "command", "command": "sh ~/a.sh"]])
            try connection().connect()
            try Data("{ bad".utf8).write(to: originalURL)
            try FileManager.default.removeItem(at: scriptURL)
            if let brokenScript { try Data(brokenScript.utf8).write(to: scriptURL) }
            try Data("{}".utf8).write(to: snapshotURL)
            let settings = try Data(contentsOf: settingsURL)

            XCTAssertThrowsError(try connection().disconnect()) { error in
                XCTAssertEqual(error as? ClaudeUsageConnectionError, .unreadableOriginalRecord)
            }

            XCTAssertEqual(try Data(contentsOf: settingsURL), settings)
            XCTAssertEqual(try Data(contentsOf: originalURL), Data("{ bad".utf8))
            XCTAssertEqual(try? Data(contentsOf: scriptURL), brokenScript.map { Data($0.utf8) })
            XCTAssertEqual(try Data(contentsOf: snapshotURL), Data("{}".utf8))
        }
    }

    func testDisconnectRemovesStatusLineWhenOriginalRecordMissing() throws {
        try writeSettings(["model": "opus", "statusLine": ["type": "command", "command": "sh ~/a.sh"]])
        try connection().connect()
        try FileManager.default.removeItem(at: originalURL)

        try connection().disconnect()

        XCTAssertEqual(try settingsObject(), ["model": "opus"])
        XCTAssertFalse(exists(scriptURL))
    }

    // MARK: - 轉接腳本被刪掉（I2）

    func testMissingScriptIsOverriddenAndConnectRestoresIt() throws {
        try writeSettings(["statusLine": ["type": "command", "command": "sh ~/a.sh"]])
        try connection().connect()
        let settings = try Data(contentsOf: settingsURL)
        let original = try Data(contentsOf: originalURL)
        try FileManager.default.removeItem(at: scriptURL)

        XCTAssertEqual(connection().state(hasUsageData: true), .overridden)

        try connection().connect()

        let script = try scriptText()
        XCTAssertTrue(script.contains("\noriginal_command='sh ~/a.sh'\n"), script)
        XCTAssertTrue(script.contains("\nsplex_cli='\(Self.fakeCLIPath)'\n"), script)
        XCTAssertEqual(try permissions(of: scriptURL), 0o755)
        XCTAssertEqual(try Data(contentsOf: settingsURL), settings)
        XCTAssertEqual(try Data(contentsOf: originalURL), original)
        XCTAssertEqual(connection().state(hasUsageData: true), .connected(hasData: true))
    }

    func testConnectRestoresMissingScriptWithoutOriginalRecord() throws {
        // 例如 settings.json 從別台電腦同步過來，只有 Splex 的指令。
        try writeSettings(["statusLine": splexStatusLine()])
        let settings = try Data(contentsOf: settingsURL)

        try connection().connect()

        XCTAssertTrue(try scriptText().contains("\noriginal_command=''\n"))
        XCTAssertEqual(try parsedObject(at: originalURL), ["statusLine": NSNull()])
        XCTAssertEqual(try Data(contentsOf: settingsURL), settings)
    }

    func testConnectRefusesToRestoreScriptWhenOriginalRecordUnreadable() throws {
        try writeSettings(["statusLine": splexStatusLine()])
        try Data("{ bad".utf8).write(to: originalURL)
        let settings = try Data(contentsOf: settingsURL)

        XCTAssertThrowsError(try connection().connect()) { error in
            XCTAssertEqual(error as? ClaudeUsageConnectionError, .unreadableOriginalRecord)
        }

        XCTAssertFalse(exists(scriptURL))
        XCTAssertEqual(try Data(contentsOf: originalURL), Data("{ bad".utf8))
        XCTAssertEqual(try Data(contentsOf: settingsURL), settings)
    }

    func testRepairRestoresMissingScript() throws {
        try writeSettings(["statusLine": ["type": "command", "command": "sh ~/a.sh"]])
        try connection().connect()
        let settings = try Data(contentsOf: settingsURL)
        try FileManager.default.removeItem(at: scriptURL)

        connection(cliPath: "/nonexistent/other").repairScriptIfNeeded()
        XCTAssertFalse(exists(scriptURL), "CLI 不能執行時不補")

        let workingCLI = try makeExecutable(named: "splex")
        connection(cliPath: workingCLI).repairScriptIfNeeded()

        let repaired = try scriptText()
        XCTAssertTrue(repaired.contains("\nsplex_cli='\(workingCLI)'\n"), repaired)
        XCTAssertTrue(repaired.contains("\noriginal_command='sh ~/a.sh'\n"), repaired)
        XCTAssertEqual(try Data(contentsOf: settingsURL), settings)
    }

    // MARK: - 指令本身就是執行 Splex 腳本（I3）

    func testStatusLineRunningSplexScriptCountsAsConnected() throws {
        try writeSettings(["statusLine": ["type": "command", "command": "sh ~/a.sh"]])
        try connection().connect()
        try writeSettings(["statusLine": ["type": "command", "command": "sh ~/.claude/splex-statusline.sh"]])

        XCTAssertEqual(connection().state(hasUsageData: false), .connected(hasData: false))

        try FileManager.default.removeItem(at: scriptURL)
        try connection().connect()

        let script = try scriptText()
        XCTAssertTrue(script.contains("\noriginal_command='sh ~/a.sh'\n"), script)
    }

    func testConnectNeverRecordsSplexScriptAsOriginal() throws {
        try writeSettings(["statusLine": ["type": "command", "command": "sh ~/.claude/splex-statusline.sh", "padding": 1]])

        try connection().connect()

        let script = try scriptText()
        XCTAssertFalse(script.contains("\noriginal_command='sh ~/.claude/splex-statusline.sh'"), script)
        XCTAssertTrue(script.contains("\noriginal_command=''\n"), script)
        XCTAssertEqual(try parsedObject(at: originalURL), ["statusLine": NSNull()])

        try connection().disconnect()
        XCTAssertNil(try settingsObject()["statusLine"])
    }

    // MARK: - 權限與 settings.json 是否存在（M2、M4）

    func testRecordAndBackupFollowSettingsPermissions() throws {
        try writeSettings(["model": "opus"])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settingsURL.path)
        // 舊的備份檔權限比較寬，覆蓋後也要跟著收緊。
        try Data("old".utf8).write(to: backupURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: backupURL.path)

        try connection().connect()

        XCTAssertEqual(try permissions(of: backupURL), 0o600)
        XCTAssertEqual(try permissions(of: originalURL), 0o600)
        XCTAssertEqual(try permissions(of: settingsURL), 0o600)
    }

    func testRecordIsOwnerOnlyWithoutSettings() throws {
        try connection().connect()

        XCTAssertEqual(try permissions(of: originalURL), 0o600)
    }

    /// 確認視窗依 `connectPreview()` 說明接上時實際會做的事。
    func testConnectPreview() throws {
        XCTAssertEqual(connection().connectPreview(), .modifySettings(hasOriginalStatusLine: false, backsUpSettings: false),
                       "沒有 settings.json 就沒有東西可備份")

        try writeSettings(["model": "opus"])
        XCTAssertEqual(connection().connectPreview(), .modifySettings(hasOriginalStatusLine: false, backsUpSettings: true))

        try writeSettings(["statusLine": ["type": "command", "command": "sh ~/a.sh"]])
        XCTAssertEqual(connection().connectPreview(), .modifySettings(hasOriginalStatusLine: true, backsUpSettings: true))

        try connection().connect()
        try FileManager.default.removeItem(at: scriptURL)
        XCTAssertEqual(connection().connectPreview(), .restoreScript, "腳本不見時接上只補腳本，不改 settings.json")

        try writeSettings(["statusLine": ["type": "command", "command": "sh ~/.claude/splex-statusline.sh"]])
        XCTAssertEqual(connection().connectPreview(), .restoreScript, "波浪號版本也是 Splex 的指令，不算原本的 statusline")
    }

    func testErrorMessagesPointToTheRealCause() {
        let writeFailed = ClaudeUsageConnectionError.writeFailed("No space left on device").message
        XCTAssertFalse(writeFailed.contains("權限"), "不是每種寫入失敗都是權限問題")
        XCTAssertTrue(writeFailed.contains("No space left on device"))

        let unreadable = ClaudeUsageConnectionError.unreadableOriginalRecord.message
        XCTAssertTrue(unreadable.contains("splex-statusline-original.json"))
        XCTAssertTrue(unreadable.contains("settings.json.splex-backup"), "告訴使用者去哪裡找回原本的設定")
        XCTAssertFalse(unreadable.contains("權限"))
    }

    // MARK: - 狀態

    func testStates() throws {
        XCTAssertEqual(connection().state(hasUsageData: false), .notConnected)
        XCTAssertEqual(connection().state(hasUsageData: true), .ownStatusLine)

        try writeSettings(["model": "opus"])
        try connection().connect()
        XCTAssertEqual(connection().state(hasUsageData: true), .connected(hasData: true))
        XCTAssertEqual(connection().state(hasUsageData: false), .connected(hasData: false))

        try writeSettings(["statusLine": ["type": "command", "command": "other"]])
        XCTAssertEqual(connection().state(hasUsageData: false), .overridden)

        try FileManager.default.removeItem(at: claudeFolder)
        XCTAssertEqual(connection().state(hasUsageData: true), .claudeMissing)
    }

    func testCurrentStatusLineCommand() throws {
        XCTAssertNil(connection().currentStatusLineCommand())

        try writeSettings(["statusLine": ["type": "command", "command": "sh ~/a.sh"]])
        XCTAssertEqual(connection().currentStatusLineCommand(), "sh ~/a.sh")

        try writeSettings("not json")
        XCTAssertNil(connection().currentStatusLineCommand())
    }

    func testConnectWritesThroughSymlink() throws {
        let dotfiles = home.appending(path: "dotfiles")
        try FileManager.default.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        let target = dotfiles.appending(path: "claude-settings.json")
        let original = Data(#"{"model":"opus"}"#.utf8)
        try original.write(to: target)
        try FileManager.default.createSymbolicLink(at: settingsURL, withDestinationURL: target)

        try connection().connect()

        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: settingsURL.path), target.path)
        XCTAssertEqual(try parsedObject(at: target)["statusLine"] as? NSDictionary, splexStatusLine())
        XCTAssertEqual(try Data(contentsOf: backupURL), original)

        try connection().disconnect()

        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: settingsURL.path), target.path)
        XCTAssertEqual(try parsedObject(at: target), ["model": "opus"])
    }

    // MARK: - 修復腳本

    func testRepairScriptReplacesMissingCLIOnly() throws {
        let workingCLI = try makeExecutable(named: "splex")
        connection(cliPath: workingCLI).repairScriptIfNeeded()
        XCTAssertFalse(exists(scriptURL))

        try connection(cliPath: "/nonexistent/splex").connect()
        connection(cliPath: workingCLI).repairScriptIfNeeded()

        let repaired = try scriptText()
        XCTAssertTrue(repaired.contains("\nsplex_cli='\(workingCLI)'\n"), repaired)
        XCTAssertTrue(repaired.contains("\noriginal_command=''\n"), repaired)

        let modified = try FileManager.default.attributesOfItem(atPath: scriptURL.path)[.modificationDate] as? Date
        let anotherCLI = try makeExecutable(named: "splex-other")
        connection(cliPath: anotherCLI).repairScriptIfNeeded()

        XCTAssertEqual(try scriptText(), repaired)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: scriptURL.path)[.modificationDate] as? Date, modified)
    }

    // MARK: - 腳本實際執行

    func testScriptPassesThroughOriginalOutput() throws {
        try writeSettings(["statusLine": ["type": "command", "command": "printf hello; exit 3"]])
        try connection().connect()

        let run = try runStatusLine()

        XCTAssertEqual(run.stdout, "hello")
        XCTAssertEqual(run.exitCode, 3)
    }

    func testScriptSilentWithoutOriginal() throws {
        try connection().connect()

        let run = try runStatusLine()

        XCTAssertEqual(run.stdout, "")
        XCTAssertEqual(run.exitCode, 0)
    }

    func testScriptPreservesOriginalCommandWithQuotes() throws {
        try assertQuotedOriginalCommandRuns()
    }

    func testScriptRunsWhenHomeHasSpaces() throws {
        home = root.appending(path: "with space/home")
        try FileManager.default.createDirectory(at: claudeFolder, withIntermediateDirectories: true)

        try assertQuotedOriginalCommandRuns()
    }

    private func assertQuotedOriginalCommandRuns(file: StaticString = #filePath, line: UInt = #line) throws {
        try writeSettings(["statusLine": ["type": "command", "command": #"printf '%s|%s' "it's" "$HOME""#]])
        try connection().connect()

        let run = try runStatusLine()

        XCTAssertEqual(run.stdout, "it's|\(home.path)", file: file, line: line)
        XCTAssertEqual(run.exitCode, 0, file: file, line: line)
    }

    func testScriptKeepsTrailingNewlineOfInput() throws {
        try writeSettings(["statusLine": ["type": "command", "command": "wc -c"]])
        try connection().connect()

        let run = try runStatusLine(input: "{\"a\":1}\n")

        XCTAssertEqual(run.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "8")
    }

    /// 遞迴防護：原本的指令又執行 Splex 腳本時要立刻結束，不能一層層叫下去。
    func testScriptStopsWhenOriginalCommandRunsItself() throws {
        let script = ClaudeUsageConnection.script(
            cliPath: Self.fakeCLIPath, originalCommand: ClaudeUsageConnection.statusLineCommand)
        try Data(script.utf8).write(to: scriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        // 沿用預設的 10 秒上限：真的無限遞迴時永遠不會結束，上限多長都抓得到。原本的 2 秒太緊：
        // 這段要啟動約 7 個程序，負載高時單一個 sh 啟動實測最慢 0.78 秒，整段實測最慢 2.7 秒，會被誤判成遞迴。
        let run = try runStatusLine()

        XCTAssertEqual(run.exitCode, 0)
        XCTAssertEqual(run.stdout, "")
    }

    func testScriptRecordsUsageWithRealCLI() throws {
        let cliPath = Bundle.main.bundleURL.appending(path: "Contents/Helpers/splex").path
        try writeSettings(["statusLine": ["type": "command", "command": "printf ok"]])
        try connection(cliPath: cliPath).connect()

        let run = try runStatusLine()

        XCTAssertEqual(run.stdout, "ok")
        XCTAssertEqual(run.exitCode, 0)
        let deadline = Date().addingTimeInterval(5)
        while !exists(snapshotURL), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        let snapshot = try ClaudeUsageSnapshot.decode(Data(contentsOf: snapshotURL), fileDate: .distantPast)
        XCTAssertEqual(snapshot?.fiveHour?.usedPercent, 42)
    }
}
