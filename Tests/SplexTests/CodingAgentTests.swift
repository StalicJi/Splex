import XCTest
@testable import Splex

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
        XCTAssertEqual(CodingAgent.codex.headerTitle(from: "test123 | splex"), "test123 | splex", "沒有符號時不變")
    }

    func testStatusGlyphIsNonASCIISymbolOnly() {
        for glyph: Character in ["✳", "✶", "◐", "◑", "·", "⠋"] {
            XCTAssertTrue(CodingAgent.isStatusGlyph(glyph), "「\(glyph)」是狀態符號")
        }
        for ordinary: Character in ["a", "Z", "3", "中", "３", "Ⅳ", "*", "-", " "] {
            XCTAssertFalse(CodingAgent.isStatusGlyph(ordinary), "「\(ordinary)」不是狀態符號")
        }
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

    /// 前景是 Shell 本身才算停在提示字元；Shell 以 `-c` 執行指令、或前景是其他程式都不算。
    func testRecognizesInteractiveShell() {
        XCTAssertTrue(ProcessArguments.isInteractiveShell(["-zsh"]), "登入 Shell 的 argv[0] 開頭是 -")
        XCTAssertTrue(ProcessArguments.isInteractiveShell(["-/bin/zsh"]), "Ghostty 以 exec -l 啟動的登入 Shell")
        XCTAssertTrue(ProcessArguments.isInteractiveShell(["/bin/zsh", "-l"]))
        XCTAssertTrue(ProcessArguments.isInteractiveShell(["/bin/bash", "--login"]))
        XCTAssertTrue(ProcessArguments.isInteractiveShell(["/opt/homebrew/bin/fish"]))
        XCTAssertFalse(ProcessArguments.isInteractiveShell(["/bin/sh", "-c", "npm run dev"]), "用 Shell 執行指令")
        XCTAssertFalse(ProcessArguments.isInteractiveShell(["-/bin/zsh", "-lic", "claude --resume x"]), "合併寫法的 -c")
        XCTAssertFalse(ProcessArguments.isInteractiveShell(["vim", "README.md"]))
        XCTAssertFalse(ProcessArguments.isInteractiveShell(["node", "/usr/local/bin/claude"]))
        XCTAssertFalse(ProcessArguments.isInteractiveShell([]))
    }

    /// 前景在跑腳本時 argv 是 Shell 加腳本路徑；當成提示字元的話，點 SSH 項目會結束執行中的腳本。
    func testRunningScriptIsNotInteractiveShell() {
        let runningScript: [[String]] = [
            ["/bin/bash", "deploy.sh"],
            ["/bin/zsh", "./x.sh"],
            ["bash", "-x", "deploy.sh"],
            ["-/bin/zsh", "-l", "x.sh"],
            ["bash", "+x", "deploy.sh"],
            ["bash", "-o", "pipefail", "deploy.sh"],
            ["bash", "--rcfile", "/x", "deploy.sh"],
            ["bash", "--", "deploy.sh"],
            ["bash", "-", "deploy.sh"],
        ]
        for arguments in runningScript {
            XCTAssertFalse(ProcessArguments.isInteractiveShell(arguments), "\(arguments)")
        }
    }

    /// 只有 bash 的 `-O`、`+O` 帶 shopt 名稱；zsh 的 `-O` 是不帶值的單字母選項（實測 `zsh -f -O x.sh` 會執行腳本），
    /// 把後面的腳本當成值的話，執行中的腳本會被當成提示字元。
    func testCapitalOTakesValueOnlyInBash() {
        XCTAssertFalse(ProcessArguments.isInteractiveShell(["zsh", "-O", "x.sh"]))
        XCTAssertFalse(ProcessArguments.isInteractiveShell(["/bin/zsh", "-f", "-O", "x.sh"]))
        XCTAssertFalse(ProcessArguments.isInteractiveShell(["-/bin/zsh", "+O", "x.sh"]))
        XCTAssertTrue(ProcessArguments.isInteractiveShell(["bash", "-O", "extglob"]))
        XCTAssertTrue(ProcessArguments.isInteractiveShell(["-/opt/homebrew/bin/bash", "+O", "extglob"]))
        XCTAssertTrue(ProcessArguments.isInteractiveShell(["zsh", "-O"]), "zsh 的 -O 本身仍是一般 Shell")
    }

    /// 帶值的選項，下一個參數是選項的值，不是腳本；誤判的話 bash 使用者的一般 Shell 會一直顯示 RUN。
    /// `-/opt/homebrew/bin/bash --posix` 是 Ghostty 的 shell integration 啟動 bash 時實際的 argv。
    func testPlainShellWithOptionsIsInteractiveShell() {
        let plainShells: [[String]] = [
            ["-zsh"],
            ["/bin/zsh", "-l"],
            ["/bin/zsh", "-f"],
            ["bash", "--rcfile", "/x"],
            ["bash", "--init-file", "/x"],
            ["bash", "--posix"],
            ["-/opt/homebrew/bin/bash", "--posix"],
            ["/bin/bash", "--noprofile", "--norc"],
            ["/bin/zsh", "-o", "vi"],
            ["bash", "+o", "vi"],
            ["bash", "-O", "extglob"],
            ["bash", "+O", "extglob"],
            ["bash", "+x"],
            ["bash", "--"],
            ["bash", "-"],
        ]
        for arguments in plainShells {
            XCTAssertTrue(ProcessArguments.isInteractiveShell(arguments), "\(arguments)")
        }
    }
}
