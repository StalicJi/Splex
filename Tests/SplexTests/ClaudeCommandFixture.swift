import XCTest
@testable import Splex

/// 用假執行檔跑 Ghostty 在 macOS 交給登入 shell 的實際指令，逐個保留 argv 的邊界。
struct ClaudeCommandFixture {
    let directory: URL
    static let prompt = "- 單引號 '、雙引號 \"、$HOME、`echo bad`\n第二行"

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("SplexClaudeCommand-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try write("shell", #"""
            #!/bin/sh
            if [ "$1" = "-lic" ]; then exec /bin/sh -c "$2"; fi
            [ "$1" = "-l" ] || exit 99
            printf 'shell\0' >> "$CALLS"
            """#)
        try write("claude", #"""
            #!/bin/sh
            printf '%s\0' "$@" >> "$CALLS"
            case "$1" in
                --bg) printf '%s\n' "$BG_OUTPUT" 'try claude attach another1'; exit "$BG_STATUS" ;;
                attach) exit "$ATTACH_STATUS" ;;
            esac
            """#)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    func execute(
        _ configuration: TerminalSessionConfiguration,
        backgroundOutput: String = "backgrounded · abc12345 · 名稱",
        backgroundStatus: String = "0", attachStatus: String = "0"
    ) async throws -> [String] {
        let calls = directory.appendingPathComponent("calls")
        try Data().write(to: calls)
        let environment = configuration.environment.merging([
            "SHELL": directory.appendingPathComponent("shell").path,
            "PATH": directory.path + ":/usr/bin:/bin", "HOME": directory.path, "CALLS": calls.path,
            "BG_OUTPUT": backgroundOutput, "BG_STATUS": backgroundStatus, "ATTACH_STATUS": attachStatus,
        ]) { _, testValue in testValue }
        let command = try XCTUnwrap(configuration.command)
        let result = try await ProcessRunner().run(
            URL(fileURLWithPath: "/bin/bash"), ["--noprofile", "--norc", "-c", "exec -l \(command)"],
            environment: environment, timeout: .seconds(5))
        XCTAssertEqual(result.exitCode, 0, result.standardError)
        return try Data(contentsOf: calls).split(separator: 0, omittingEmptySubsequences: false)
            .dropLast().map { String(decoding: $0, as: UTF8.self) }
    }

    private func write(_ name: String, _ code: String) throws {
        let file = directory.appendingPathComponent(name)
        try code.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }
}
