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
    private func runStatusLine() throws -> Run {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", ClaudeUsageConnection.statusLineCommand]
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        try stdin.fileHandleForWriting.write(contentsOf: Data(Self.statusLineInput.utf8))
        try stdin.fileHandleForWriting.close()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Run(stdout: String(decoding: output, as: UTF8.self), exitCode: process.terminationStatus)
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
