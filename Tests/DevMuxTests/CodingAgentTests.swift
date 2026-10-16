import XCTest
@testable import DevMux

/// 從窗格前景程序的啟動參數判斷正在使用哪個 AI CLI。
/// 參數形式取自實際安裝方式：原生執行檔、經由 node 執行的 npm 套件。
final class CodingAgentTests: XCTestCase {
    func testDetectsNativeExecutablesByCommandName() {
        XCTAssertEqual(CodingAgent.detect(arguments: ["claude"]), .claude)
        XCTAssertEqual(CodingAgent.detect(arguments: ["/Users/me/.local/bin/claude", "--resume"]), .claude)
        XCTAssertEqual(CodingAgent.detect(arguments: ["copilot"]), .copilot)
        XCTAssertEqual(
            CodingAgent.detect(arguments: ["/opt/codex/bin/codex", "--model", "gpt-5"]), .codex)
    }

    func testDetectsNodeWrappedCommands() {
        XCTAssertEqual(
            CodingAgent.detect(arguments: ["node", "/Users/me/.nvm/versions/node/v20.19.6/bin/codex"]), .codex,
            "npm 安裝的 codex 是 node 執行 bin/codex")
        XCTAssertEqual(
            CodingAgent.detect(arguments: ["/usr/local/bin/node", "--no-warnings", "/usr/local/bin/copilot"]), .copilot,
            "略過 node 的選項，找到要執行的腳本")
        XCTAssertEqual(
            CodingAgent.detect(arguments: [
                "node", "/usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js",
            ]), .claude,
            "腳本名稱不是指令名稱時，看 npm 套件名稱")
        XCTAssertEqual(
            CodingAgent.detect(arguments: ["bun", "/x/node_modules/@openai/codex/bin/codex.js"]), .codex)
    }

    func testIgnoresShellsAndUnrelatedCommands() {
        XCTAssertNil(CodingAgent.detect(arguments: []))
        XCTAssertNil(CodingAgent.detect(arguments: ["-zsh"]))
        XCTAssertNil(CodingAgent.detect(arguments: ["vim", "claude.md"]), "參數裡出現名稱不算，看的是執行的指令")
        XCTAssertNil(CodingAgent.detect(arguments: ["node", "server.js"]))
        XCTAssertNil(CodingAgent.detect(arguments: ["node"]))
        XCTAssertNil(CodingAgent.detect(arguments: ["claude-monitor"]), "名稱要完全相同")
    }

    func testHeaderTitleDropsAgentStatusGlyphShownByIcon() {
        XCTAssertEqual(CodingAgent.claude.headerTitle(from: "✳ supervisor"), "supervisor", "閒置時的符號")
        XCTAssertEqual(CodingAgent.claude.headerTitle(from: "✶ Fix login bug"), "Fix login bug", "工作中的轉圈符號")
        XCTAssertEqual(CodingAgent.claude.headerTitle(from: "· Claude Code"), "Claude Code")
        XCTAssertEqual(CodingAgent.codex.headerTitle(from: "test123 | dev-mux"), "test123 | dev-mux", "沒有符號時不變")
    }

    func testHeaderTitleKeepsOrdinaryTitles() {
        XCTAssertEqual(CodingAgent.claude.headerTitle(from: "✳"), "✳", "只有符號時保留，不顯示空白標題")
        XCTAssertEqual(CodingAgent.claude.headerTitle(from: "* notes"), "* notes", "ASCII 符號可能是標題的一部分")
        XCTAssertEqual(CodingAgent.claude.headerTitle(from: "中文 標題"), "中文 標題", "文字不是狀態符號")
        XCTAssertEqual(CodingAgent.claude.headerTitle(from: "✳supervisor"), "✳supervisor", "後面沒有空白就不是狀態符號")
    }

    func testReadsArgumentsOfRunningProcess() throws {
        let arguments = try XCTUnwrap(ProcessArguments.read(pid: getpid()))
        XCTAssertEqual(arguments, CommandLine.arguments, "讀到的參數與程序自己看到的一致")
        XCTAssertNil(ProcessArguments.read(pid: 0))
    }
}
