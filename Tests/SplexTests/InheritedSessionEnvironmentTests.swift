import XCTest
@testable import Splex

/// 啟動時清除繼承自 Claude Code session 與上層 Splex 的環境變數。
final class InheritedSessionEnvironmentTests: XCTestCase {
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

        XCTAssertEqual(InheritedSessionEnvironment.names(in: environment), [
            "CLAUDECODE",
            "CLAUDE_CODE_CHILD_SESSION",
            "CLAUDE_CODE_MESSAGING_SOCKET",
            "CLAUDE_EFFORT",
            "CLAUDE_PID",
            "CLAUDE_PLUGIN_DATA",
        ])
    }

    func testRemoveFromProcessUnsetsMatchingVariablesAndKeepsOthers() {
        let environment = ["CLAUDE_CODE_SPLEX_TEST": "1", "SPLEX_TEST_KEEP": "1", "CLAUDECODE": "1"]
        var unsetNames: [String] = []

        InheritedSessionEnvironment.removeFromProcess(environment: environment, unset: { unsetNames.append($0) })

        XCTAssertEqual(unsetNames, ["CLAUDECODE", "CLAUDE_CODE_SPLEX_TEST"])
    }

    func testListsInheritedSplexVariables() {
        let environment = [
            "SPLEX_SESSION_TOKEN": "token",
            "SPLEX_SOCKET": "/tmp/splex.sock",
            "SPLEX_CLI": "/Applications/Splex.app/Contents/Helpers/splex",
            "SPLEX_TASK_PROMPT": "prompt",
            "SPLEX_TEST_KEEP": "1",
            "PATH": "/usr/bin",
        ]

        XCTAssertEqual(InheritedSessionEnvironment.names(in: environment), [
            "SPLEX_CLI",
            "SPLEX_SESSION_TOKEN",
            "SPLEX_SOCKET",
            "SPLEX_TASK_PROMPT",
        ])
    }

    func testRemovingControlVariables() {
        let environment = [
            "A": "1", "SPLEX_SESSION_TOKEN": "x", "SPLEX_SOCKET": "y", "SPLEX_CLI": "z", "SPLEX_TASK_PROMPT": "p",
            "CLAUDECODE": "1",
        ]

        XCTAssertEqual(
            InheritedSessionEnvironment.removingControlVariables(from: environment), ["A": "1", "CLAUDECODE": "1"])
    }
}
