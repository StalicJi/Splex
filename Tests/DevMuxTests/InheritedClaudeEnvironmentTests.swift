import XCTest
@testable import DevMux

/// 啟動時清除繼承自 Claude Code session 的環境變數。
final class InheritedClaudeEnvironmentTests: XCTestCase {
    func testSelectsClaudeSessionVariablesOnly() {
        let environment = [
            "CLAUDECODE": "1",
            "CLAUDE_PID": "2079",
            "CLAUDE_EFFORT": "medium",
            "CLAUDE_PLUGIN_DATA": "/tmp/plugin",
            "CLAUDE_CODE_CHILD_SESSION": "1",
            "CLAUDE_CODE_MESSAGING_SOCKET": "/tmp/cc-socks/2079.sock",
            "PATH": "/usr/bin",
            "ANTHROPIC_API_KEY": "key",
            "CLAUDE_CONFIG_DIR": "/Users/me/.claude",
            "MY_CLAUDE_CODE_FLAG": "1",
        ]

        XCTAssertEqual(InheritedClaudeEnvironment.names(in: environment), [
            "CLAUDECODE",
            "CLAUDE_CODE_CHILD_SESSION",
            "CLAUDE_CODE_MESSAGING_SOCKET",
            "CLAUDE_EFFORT",
            "CLAUDE_PID",
            "CLAUDE_PLUGIN_DATA",
        ])
    }

    func testRemoveFromProcessUnsetsMatchingVariablesAndKeepsOthers() {
        let removedName = "CLAUDE_CODE_DEVMUX_TEST"
        let keptName = "DEVMUX_TEST_KEEP"
        setenv(removedName, "1", 1)
        setenv(keptName, "1", 1)
        defer { unsetenv(keptName) }

        InheritedClaudeEnvironment.removeFromProcess()

        XCTAssertNil(getenv(removedName))
        XCTAssertNotNil(getenv(keptName))
    }
}
