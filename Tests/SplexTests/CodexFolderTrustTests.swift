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
