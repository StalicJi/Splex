import AppKit
import XCTest
@testable import Splex

extension XCTestCase {
    /// 美式鍵盤字母鍵的 virtual key code：選單比對快捷鍵時會參考鍵位，事件要帶真的 keyCode 才像實際按鍵。
    private static let letterKeyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40,
        "n": 45, "m": 46,
    ]

    /// 模擬按下選單快捷鍵：組出 keyDown 交給 `NSApp.mainMenu`，回傳選單有沒有接手。
    /// 和實際 App 一樣，⌘ 組合鍵先由主選單比對，選單項目的 action 再沿 responder chain 送出。
    @MainActor
    func pressMenuKey(_ key: String, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow) -> Bool {
        let characters = modifiers.contains(.shift) ? key.uppercased() : key
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: Self.letterKeyCodes[key.lowercased()] ?? 0)
        else { return false }
        return NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
    }
}

/// 選單快捷鍵支架：確認測試環境裡能不能用 `pressMenuKey` 驗證快捷鍵。
/// 測試主程式不一定在前景，App 在背景時 AppKit 可能停用部分快捷鍵；這裡用既有的 ⌥⌘G（Git 歷史）試水溫。
@MainActor
final class MenuKeyEquivalentHarnessTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private var controller: MainWindowController?

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        try await super.tearDown()
    }

    func testOptionCommandGTogglesGitHistoryThroughMenu() throws {
        // 2026-10-23 實測：單獨 5 次、完整測試 1 次都失敗。測試主程式在背景（`NSApp.isActive` 為 false、
        // 沒有 key window），主選單仍回傳 true，但 action 沿 responder chain 找不到 target 就被丟掉。
        // 之後的快捷鍵改測選單結構＋`NSApp.sendAction`，實際按鍵列入實機驗收。
        try XCTSkipIf(true, "選單快捷鍵在測試環境不穩定，改由實機驗收")
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { $0 == "/work/app" }, locateConversation: { _ in nil })
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            makeGitRepository: { _ in NotARepository() },
            logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        let window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        installMainMenuRestoringAppState()
        window.makeKeyAndOrderFront(nil)

        XCTAssertTrue(pressMenuKey("g", [.command, .option], in: window), "主選單接手 ⌥⌘G")
        XCTAssertTrue(controller.isGitHistoryVisible)
    }
}

/// 每個操作都回報「不是 repo」：只需要 Git 歷史畫面打開，不需要內容，也不執行 git。
private struct NotARepository: GitRepository {
    func refs() async throws -> GitRefs { throw GitError.notARepository }
    func fetch() async throws { throw GitError.notARepository }
    func log(ref: String, skip: Int, limit: Int) async throws -> [GitCommit] { throw GitError.notARepository }
    func commits(matching abbreviatedSHA: String) async throws -> [GitCommitMatch] { throw GitError.notARepository }
    func commitDetail(sha: String) async throws -> GitCommitDetail { throw GitError.notARepository }
    func diff(of change: GitFileChange, in commit: GitCommit) async throws -> GitDiff { throw GitError.notARepository }
    func tree(sha: String, directory: String) async throws -> [GitTreeEntry] { throw GitError.notARepository }
    func fileContent(sha: String, path: String) async throws -> GitFileContent { throw GitError.notARepository }
}
