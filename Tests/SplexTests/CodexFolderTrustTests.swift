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
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("CodexFolderTrustTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: bin) }
        let fakeCodex = bin.appendingPathComponent("codex")
        try "#!/bin/sh\nprintf 'ARGS:%s|%s|%s|%s\\n' \"$1\" \"$2\" \"$3\" \"$4\"\nexit 0\n"
            .write(to: fakeCodex, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeCodex.path)
        let fakeShell = bin.appendingPathComponent("fakeshell")
        try """
            #!/bin/sh
            if [ "$1" = "-lic" ]; then PATH="\(bin.path):$PATH"; export PATH; exec /bin/sh -c "$2"; fi
            printf 'BACK_TO_SHELL\\n'
            """.write(to: fakeShell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeShell.path)
        let override = CodexFolderTrust.override(for: #"/work/a "b""#)

        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/bash")
        shell.arguments = ["--noprofile", "--norc", "-c", "exec -l \(CodexFolderTrust.launchCommand)"]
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
        XCTAssertTrue(text.contains("ARGS:-c|\(override)|--|- 修好登入"), text)
        XCTAssertTrue(text.contains("BACK_TO_SHELL"), text)
    }
}
