import XCTest
@testable import Splex

@MainActor
final class CodexFolderTrustTests: XCTestCase {
    func testOverrideEscapesQuotesAndBackslashes() {
        XCTAssertEqual(
            CodexFolderTrust.override(for: #"/work/(公司) a "b"\c"#),
            #"projects={"/work/(公司) a \"b\"\\c"={trust_level="trusted"}}"#)
    }

    /// /tmp 是 /private/tmp 的 symlink：兩種寫法都要列上。
    func testOverrideListsSymlinkResolvedPath() {
        XCTAssertEqual(
            CodexFolderTrust.override(for: "/tmp"),
            #"projects={"/tmp"={trust_level="trusted"},"/private/tmp"={trust_level="trusted"}}"#)
    }

    /// 照 Ghostty 的包法實際執行，確認 codex 收到 `-c <設定> -- <描述>`，結束後回到 Shell。
    func testLaunchCommandPassesTrustOverrideToCodex() throws {
        let override = CodexFolderTrust.override(for: #"/work/a "b""#)

        let text = try runInGhosttyShell(CodexFolderTrust.launchCommand, override: override)

        XCTAssertTrue(text.contains("ARGS:-c|\(override)|--|- 修好登入|\n"), text)
        XCTAssertTrue(text.contains("BACK_TO_SHELL"), text)
    }

    /// `--full-access`：旗標放在 `-c` 前面，描述仍在 `--` 之後。
    func testFullAccessLaunchCommandBypassesApprovalsAndSandbox() throws {
        let override = CodexFolderTrust.override(for: "/work/a")

        let text = try runInGhosttyShell(CodexFolderTrust.fullAccessLaunchCommand, override: override)

        XCTAssertTrue(
            text.contains("ARGS:--dangerously-bypass-approvals-and-sandbox|-c|\(override)|--|- 修好登入|\n"), text)
        XCTAssertTrue(text.contains("BACK_TO_SHELL"), text)
    }

    /// 用假的 codex（把每個參數印成 `ARGS:a|b|…|`）與假的登入 Shell 跑啟動指令，回傳輸出。
    private func runInGhosttyShell(_ command: String, override: String) throws -> String {
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("CodexFolderTrustTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: bin) }
        let fakeCodex = bin.appendingPathComponent("codex")
        try "#!/bin/sh\nprintf 'ARGS:'\nfor a in \"$@\"; do printf '%s|' \"$a\"; done\nprintf '\\n'\nexit 0\n"
            .write(to: fakeCodex, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeCodex.path)
        let fakeShell = bin.appendingPathComponent("fakeshell")
        try """
            #!/bin/sh
            if [ "$1" = "-lic" ]; then PATH="\(bin.path):$PATH"; export PATH; exec /bin/sh -c "$2"; fi
            printf 'BACK_TO_SHELL\\n'
            """.write(to: fakeShell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeShell.path)

        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/bash")
        shell.arguments = ["--noprofile", "--norc", "-c", "exec -l \(command)"]
        shell.environment = [
            "SHELL": fakeShell.path, "PATH": "/usr/bin:/bin",
            TaskManager.promptEnvironmentKey: "- 修好登入", CodexFolderTrust.environmentKey: override,
        ]
        let output = Pipe()
        shell.standardOutput = output
        try shell.run()
        shell.waitUntilExit()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(shell.terminationStatus, 0, text)
        return text
    }
}

extension CodexFolderTrustTests {
    func testManualWorkspaceOverridePreservesUntrustedProjectsAndAmbiguousConfig() throws {
        let fixture = try TrustFolderFixture()
        let directory = try fixture.directory("parent/proj '雙\" 引號")
        let parent = directory.deletingLastPathComponent()
        let config = try fixture.directory(".codex").appendingPathComponent("config.toml")
        let alias = fixture.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: directory)
        let quoted = directory.path.replacingOccurrences(of: "\"", with: "\\\"")
        let direct = "[projects.\"\(quoted)\"]\ntrust_level = \"untrusted\""
        XCTAssertTrue(CodexFolderTrust.allowsWorkspaceOverride(for: directory.path, config: config))
        let cases: [(String, Bool)] = [
            (direct, false),
            ("[projects.\"\(quoted)/\"]\ntrust_level = \"untrusted\"", false),
            ("[projects.\"\(parent.path)\"]\ntrust_level = \"untrusted\"", false),
            ("[projects.\"\(quoted)2\"]\ntrust_level = \"untrusted\"", true),
            ("projects = {test = { trust_level = \"untrusted\" }}", false),
            ("[projects.'\(parent.path)']\ntrust_level = \"untrusted\"", false),
            ("something = 1 # untrusted", false),
            ("# trust_level = \"untrusted\" " + #"\u \U \x """ '''"#, true),
            ("approval_policy = \"untrusted\"", true),
            (#"trust_level="\u0075ntrusted""#, false),
            (#"trust_level="\U00000075ntrusted""#, false),
            (#"trust_level="\x75ntrusted""#, false),
            ("trust_level = \"\"\"\\\n untrusted\"\"\"", false),
            ("notes = \"\"\"\n[projects.\"\(quoted)2\"]\n\"\"\"\n" + direct, false),
            (direct + "\nnotes = '''\n[projects.\"\(quoted)2\"]\n'''", false),
            ("notes = \"\"\"only plain words\"\"\"", false),
            ("notes = '''only plain words'''", false),
        ]
        let agents = NewWorkspaceAgents(home: fixture.root, defaults: nil)
        for (content, allowed) in cases {
            try content.write(to: config, atomically: true, encoding: .utf8)
            XCTAssertEqual(CodexFolderTrust.allowsWorkspaceOverride(for: directory.path, config: config), allowed, content)
            let launch = try XCTUnwrap(agents.launch(.init(agent: .codex, model: nil), directory: directory.path))
            XCTAssertEqual(launch.environment[CodexFolderTrust.environmentKey],
                           allowed ? CodexFolderTrust.override(for: directory.path) : nil)
            XCTAssertEqual(try XCTUnwrap(launch.command).contains(#"-c "$SPLEX_CODEX_TRUST""#), allowed)
            XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), content)
        }
        try direct.write(to: config, atomically: true, encoding: .utf8)
        XCTAssertFalse(CodexFolderTrust.allowsWorkspaceOverride(for: alias.path, config: config))
        try "[projects.\"\(alias.path)\"]\ntrust_level = \"untrusted\""
            .write(to: config, atomically: true, encoding: .utf8)
        XCTAssertFalse(CodexFolderTrust.allowsWorkspaceOverride(for: alias.path, config: config))
        try FileManager.default.removeItem(at: config)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: false)
        XCTAssertFalse(CodexFolderTrust.allowsWorkspaceOverride(for: directory.path, config: config))
    }
}
