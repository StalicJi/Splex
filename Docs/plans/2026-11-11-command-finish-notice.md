# 長指令完成提示實作計畫

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 背景窗格的指令跑超過門檻、結束時標成「需要注意」：成功 WAIT、失敗 FAIL，Sidebar 第二行寫出指令、結束碼與耗時，沿用既有的 Sidebar、Dock、`⇧⌘U` 與系統通知。

**Architecture:** Ghostty 層只把 `GHOSTTY_ACTION_COMMAND_FINISHED` 翻成 `CommandResult` 交給 delegate，並提供前景程序的原始 argv。所有判斷集中在 Workspace 層的純值型別 `CommandFinishTracker`：`refreshStatuses()` 每一輪餵它 argv，事件到達時它決定要不要提示、顯示什麼。`WorkspaceManager` 只負責「是不是正在看」與把結果送進既有的 `raiseAttention`。偏好設定在 UI 層，由 AppDelegate 注入。

**Tech Stack:** Swift 6（嚴格並行）、AppKit、XCTest、libghostty、Xcode synchronized groups（新檔不必改 `project.pbxproj`）。

**Spec:** `Docs/specs/2026-11-11-command-finish-notice-design.md`（commit `dd067ed`；以下以「spec 4.1」引用章節）。

## Global Constraints

- 測試指令（`<類別>` 換成測試類別；多個就重複 `-only-testing`）：
  `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer && xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' test -only-testing:SplexTests/<類別>`
- spec 拍板的數值：門檻預設開啟、10 秒，範圍 5–3600 秒，箭頭每次 ±1；不提示的結束碼 130、143、145、146；時間窗容許 0.5 秒；指令文字上限 80 個 Character（超過時取前 79 個加「…」）；UserDefaults key `SplexCommandFinishNotices`（Bool，預設 true）、`SplexCommandFinishMinimumSeconds`（Int，預設 10）。
- 只排除互動式 `ssh`（`SSHCommand.detect(arguments:)` 不是 nil）；AI CLI 不排除（spec 3 #2）。
- 文字格式照 spec 4.4 原文：`指令失敗（結束碼 65，45 秒）：xcodebuild -scheme Splex test`、`指令完成（3 分 2 秒）：./Scripts/dev.sh install`；沒名稱時去掉「：」與後面。其他使用者看到的文字照 spec 第 5、10 節與本計畫。程式碼註解與使用者看到的文字用繁體中文（台灣用語）；簡單函式不寫註解，商業規則要寫為什麼。
- 不新增狀態顏色或狀態字，沿用 WAIT、FAIL（DESIGN.md The One Plate Rule）。
- Workspace 層與 Terminal 層不碰 UserDefaults；只有 `UI/CommandFinishPreferences.swift` 讀寫。
- **測試不執行真的 `ssh`、`claude`、`codex`，不連任何主機；** 不呼叫 `setenv`／`unsetenv`。動到 UserDefaults 的測試在 setUp 存下原值、tearDown 還原（測試與 Debug App 共用 UserDefaults）。
- 每個 task 的 commit 只 `git add` 自己的檔案（`.superpowers/` 不要加）；訊息格式 `Type(Scope): Subject`（Header ≤72 字元），body 編號條列、每行句號結尾，結尾兩行：
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`
  `Claude-Session: https://claude.ai/code/session_017bJ3kqzP1chxZkQkcZo2zA`
  在 main 上 commit，不開分支、不 push。
- 開始改程式前、每次 xcodebuild 與 commit 前，用 ListAgents 確認沒有其他 splex session 在改同一批檔案；有的話先 SendMessage 協調，對方沒回覆不當成同意。

## Review Focus

1. **上千個參數或整份多行腳本的 argv**（`xargs`、`bash -c "$(curl …)"`）：整理後一行、不超過 80 個 Character，不卡主執行緒。→ Task 3 `testHugeArgumentListBecomesOneShortLine`。
2. **中文與 emoji 參數被截斷：** 截在 Character 邊界，不產生壞掉的字。→ Task 3 `testTruncationKeepsWholeCharacters`。
3. **UserDefaults 裡的秒數被改成範圍外或錯的型別**（`defaults write` 寫了 0、99999 或字串）：讀出時夾回 5–3600，型別不對用預設 10。→ Task 6 `testStoredThresholdIsClampedOrDefaulted`。
4. **同一個窗格連跑兩個長指令、第一個提示還沒看：** 第二個取代第一個，提示總數不變。→ Task 5 `testSecondCommandInSamePaneReplacesFirstNotice`。
5. **指令跑到一半時改了設定：** 以指令結束當下的設定判斷。→ Task 5 `testRuleIsReadWhenCommandFinishes`。

---

## 階段一：Ghostty 翻譯層（風險閘門）

### Task 1: `CommandResult`、delegate 與前景 argv，加上整合測試

**Files:**
- Modify: `Terminal/TerminalSession.swift`（`CommandResult`、delegate 方法與預設實作、協定的 `foregroundArguments` 與預設值）
- Create: `Terminal/Ghostty/GhosttyCommandResult.swift`
- Modify: `Terminal/Ghostty/GhosttyTerminalSession.swift:102`（`foregroundArguments` 去掉 `private`）、`handle(action:)`（約 `:228` 響鈴旁）
- Modify: `Tests/SplexTests/FakeTerminalEngine.swift`（`FakeTerminalSession`）
- Test: `Tests/SplexTests/CommandResultTests.swift`（新增）、`Tests/SplexTests/GhosttyTerminalIntegrationTests.swift`

**Interfaces:**
- Produces:
  - `struct CommandResult: Equatable, Sendable { let exitCode: Int?; let duration: TimeInterval }`（`exitCode` 為 nil 表示沒有結束碼）
  - `extension CommandResult { init(_ raw: ghostty_action_command_finished_s) }`：`exit_code` 小於 0 轉 nil，`duration` 奈秒除以 1_000_000_000
  - `TerminalSessionDelegate.terminalSession(_ session: TerminalSession, didFinishCommand result: CommandResult)`，extension 預設空實作
  - `TerminalSession.foregroundArguments: [String]? { get }`（協定要求，extension 預設 nil；文件註解：前景程序的原始 argv，讀不到時 nil，每次讀取都重新判斷）
  - `FakeTerminalSession.foregroundArguments: [String]?`（可寫）與 `func simulateCommandFinished(exitCode: Int?, duration: TimeInterval)`

- [ ] **Step 1: 寫失敗的測試**

`CommandResultTests`（檔案開頭 `import GhosttyKit`，照 `GhosttyInputTests` 的寫法）：

```swift
func testConvertsGhosttyCommandFinished() {
    XCTAssertEqual(CommandResult(ghostty_action_command_finished_s(exit_code: 3, duration: 1_500_000_000)),
                   CommandResult(exitCode: 3, duration: 1.5))
    XCTAssertEqual(CommandResult(ghostty_action_command_finished_s(exit_code: -1, duration: 0)).exitCode, nil)
    XCTAssertEqual(CommandResult(ghostty_action_command_finished_s(exit_code: 255, duration: 0)).exitCode, 255)
}
```

`GhosttyTerminalIntegrationTests` 新增兩個測試與檔案底部的 `CommandRecordingDelegate`（`private(set) var results: [CommandResult]`，照 `AttentionRecordingDelegate` 的寫法）：

```swift
/// 需要 shell integration：`isolatedShell`（zsh -f）不讀啟動檔，沒有 integration，所以用預設登入 Shell。
func testCommandFinishedReachesDelegate() throws {
    let session = try startSession(TerminalSessionConfiguration(initialInput: "echo ready\n"))
    let delegate = CommandRecordingDelegate()
    session.delegate = delegate
    waitForLine(in: session, timeout: 15, description: "Shell 就緒") { $0 == "ready" }

    run("sh -c 'sleep 1; exit 3'", in: session)
    waitUntil("收到結束碼 3", timeout: 15, condition: { delegate.results.contains { $0.exitCode == 3 } },
              onTimeout: { "收到的事件：\(delegate.results)" })
    let failed = try XCTUnwrap(delegate.results.last { $0.exitCode == 3 })
    XCTAssertGreaterThanOrEqual(failed.duration, 1)

    let countAfterFailure = delegate.results.count
    run("true", in: session)
    waitUntil("再收到結束碼 0", timeout: 15, condition: {
        delegate.results.dropFirst(countAfterFailure).contains { $0.exitCode == 0 }
    }, onTimeout: { "收到的事件：\(delegate.results)" })
}

func testForegroundArgumentsWhileRunning() throws {
    let session = try startSession(Self.isolatedShell)
    run("echo ready", in: session)
    waitForLine(in: session, description: "Shell 就緒") { $0 == "ready" }
    run("sleep 5", in: session)
    waitUntil("讀到 sleep 的 argv", condition: { session.foregroundArguments == ["sleep", "5"] })
    waitUntil("回到提示字元後是互動式 Shell", timeout: 15, condition: {
        session.foregroundArguments.map(ProcessArguments.isInteractiveShell) == true
    })
}
```

- [ ] **Step 2: 執行，確認失敗**

Run: 測試指令，`-only-testing:SplexTests/CommandResultTests -only-testing:SplexTests/GhosttyTerminalIntegrationTests`
Expected: 編譯失敗（`CommandResult`、`foregroundArguments` 不存在）。

- [ ] **Step 3: 實作**

照 Interfaces 新增型別、delegate 方法與協定屬性。`GhosttyTerminalSession.handle(action:)` 新增：收到 `GHOSTTY_ACTION_COMMAND_FINISHED` 時呼叫 `delegate?.terminalSession(self, didFinishCommand: CommandResult(action.action.command_finished))`，一律 `return true`。既有的 private `foregroundArguments`（`:102`）改成 internal 來滿足協定，內容不變。`FakeTerminalSession.simulateCommandFinished` 轉呼叫 delegate。

- [ ] **Step 4: 執行，確認通過（風險閘門）**

Run: 同 Step 2
Expected: 全部 PASS。

**閘門：** `testCommandFinishedReachesDelegate` 或 `testForegroundArgumentsWhileRunning` 失敗（逾時、收不到事件、argv 不符）時，**停下來回報失敗訊息與收到的事件，不要繼續 Task 2，也不要改測試去遷就結果**。

- [ ] **Step 5: 跑既有測試確認沒有回歸**

Run: 測試指令，`-only-testing:SplexTests/WorkspaceAttentionTests -only-testing:SplexTests/CodingAgentTests`
Expected: PASS。

- [ ] **Step 6: Commit**

```bash
git add Terminal/TerminalSession.swift Terminal/Ghostty/GhosttyCommandResult.swift Terminal/Ghostty/GhosttyTerminalSession.swift Tests/SplexTests/FakeTerminalEngine.swift Tests/SplexTests/CommandResultTests.swift Tests/SplexTests/GhosttyTerminalIntegrationTests.swift
git commit   # Feat(Terminal): Report finished commands and foreground arguments
```

---

## 階段二：規則核心

### Task 2: `ElapsedText` 與 `ProcessArguments.isInterpreter`

**Files:**
- Create: `Workspace/ElapsedText.swift`
- Modify: `Workspace/AgentPaneSummary.swift:76-81`（`elapsed(from:to:)` 改成呼叫 `ElapsedText`）
- Modify: `Terminal/ProcessArguments.swift`（`interactiveShells` 旁新增）
- Test: `Tests/SplexTests/ElapsedTextTests.swift`（新增）、`Tests/SplexTests/ProcessArgumentsTests.swift`（新增）

**Interfaces:**
- Produces:
  - `enum ElapsedText { static func format(seconds: TimeInterval) -> String }`：負數當 0；秒數無條件捨去；未滿 60「N 秒」、未滿 3600「N 分 M 秒」、其餘「N 小時 M 分」
  - `extension ProcessArguments { static func isInterpreter(_ program: String) -> Bool }`：比對檔名（去掉開頭的 `-`）、不分大小寫；成立的是既有 `interactiveShells` 的任一個，或 `env`、`node`、`bun`、`deno`、`ruby`、`perl`，或符合 `python` 加上可選版本號（`python`、`python3`、`python3.12`，大小寫不拘所以含 `Python`）

- [ ] **Step 1: 寫失敗的測試**

```swift
func testFormatsBoundaries() {
    XCTAssertEqual([-5, 0, 59, 59.9, 60, 3599, 3600, 3725].map { ElapsedText.format(seconds: $0) },
                   ["0 秒", "0 秒", "59 秒", "59 秒", "1 分 0 秒", "59 分 59 秒", "1 小時 0 分", "1 小時 2 分"])
}

func testRecognizesInterpreters() {
    for program in ["zsh", "-zsh", "/bin/bash", "sh", "env", "/usr/bin/env", "node", "bun", "deno", "ruby", "perl",
                    "python", "python3", "python3.12", "/Library/Developer/CommandLineTools/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python"] {
        XCTAssertTrue(ProcessArguments.isInterpreter(program), program)
    }
    for program in ["make", "xcodebuild", "npm", "./Scripts/dev.sh", "pythonista", "claude"] {
        XCTAssertFalse(ProcessArguments.isInterpreter(program), program)
    }
}
```

- [ ] **Step 2: 執行，確認失敗**

Run: 測試指令，`-only-testing:SplexTests/ElapsedTextTests -only-testing:SplexTests/ProcessArgumentsTests`
Expected: 編譯失敗。

- [ ] **Step 3: 實作** 兩個函式；`AgentPaneSummary.elapsed(from:to:)` 改成 `ElapsedText.format(seconds: end.timeIntervalSince(start))`，行為不變。

- [ ] **Step 4: 執行，確認通過**

Run: 測試指令，`-only-testing:SplexTests/ElapsedTextTests -only-testing:SplexTests/ProcessArgumentsTests -only-testing:SplexTests/AgentPaneSummaryTests -only-testing:SplexTests/InspectorViewControllerTests -only-testing:SplexTests/CodingAgentTests`
Expected: PASS（後三個是既有測試，確認重構沒有改變行為）。

- [ ] **Step 5: Commit**（`Refactor(Workspace): Share elapsed text and recognize interpreters`）

### Task 3: `CommandFinishRule`、`CommandOutcome`、`CommandCompletion`

**Files:**
- Create: `Workspace/CommandFinishTracker.swift`（本 task 先放三個型別，Task 4 加 tracker）
- Test: `Tests/SplexTests/CommandCompletionTests.swift`（新增）

**Interfaces:**
- Consumes: `CommandResult`（Task 1）、`ElapsedText.format(seconds:)`、`ProcessArguments.isInterpreter(_:)`（Task 2）
- Produces:
  - `struct CommandFinishRule: Equatable, Sendable { var isEnabled: Bool; var minimumDuration: TimeInterval; static let secondsRange = 5...3600; static let default = CommandFinishRule(isEnabled: true, minimumDuration: 10) }`
  - `enum CommandOutcome: Equatable { case succeeded, failed, stoppedByUser; init(exitCode: Int?) }`：nil 與 0 是 `succeeded`；130、143、145、146 是 `stoppedByUser`；其他是 `failed`（註解寫明為什麼：使用者自己停的、暫停不是結束，見 spec 3 #9）
  - `struct CommandCompletion: Equatable { let result: CommandResult; let commandText: String? }`
    - `var outcome: CommandOutcome`、`var status: SessionStatus`（`failed` 是 `.failed`，其餘 `.waiting`）、`var summary: String`
    - `static func commandText(from arguments: [String]) -> String?`：spec 4.4 的五個步驟；整理後是空字串回傳 nil

- [ ] **Step 1: 寫失敗的測試**

```swift
func testOutcomeFromExitCode() {
    XCTAssertEqual([nil, 0].map(CommandOutcome.init(exitCode:)), [.succeeded, .succeeded])
    XCTAssertEqual([130, 143, 145, 146].map(CommandOutcome.init(exitCode:)), Array(repeating: .stoppedByUser, count: 4))
    XCTAssertEqual([1, 2, 65, 137, 255].map(CommandOutcome.init(exitCode:)), Array(repeating: .failed, count: 5))
}

func testSummaryAndStatus() {
    let failed = CommandCompletion(result: CommandResult(exitCode: 65, duration: 45.7), commandText: "xcodebuild -scheme Splex test")
    XCTAssertEqual(failed.summary, "指令失敗（結束碼 65，45 秒）：xcodebuild -scheme Splex test")
    XCTAssertEqual(failed.status, .failed)
    let done = CommandCompletion(result: CommandResult(exitCode: 0, duration: 182), commandText: "./Scripts/dev.sh install")
    XCTAssertEqual(done.summary, "指令完成（3 分 2 秒）：./Scripts/dev.sh install")
    XCTAssertEqual(done.status, .waiting)
    XCTAssertEqual(CommandCompletion(result: CommandResult(exitCode: nil, duration: 25), commandText: nil).summary, "指令完成（25 秒）")
    XCTAssertEqual(CommandCompletion(result: CommandResult(exitCode: 1, duration: 25), commandText: nil).summary, "指令失敗（結束碼 1，25 秒）")
}

func testCommandTextNormalization() {
    let cases: [([String], String?)] = [
        (["npm run wait", "", "", ""], "npm run wait"),
        (["/bin/bash", "./Scripts/dev.sh", "install"], "./Scripts/dev.sh install"),
        (["/usr/bin/env", "bash", "./long.sh", "install"], "./long.sh install"),
        (["/Library/Developer/CommandLineTools/usr/bin/../Python.app/Contents/MacOS/Python", "nap.py"], "nap.py"),
        (["python3", "-m", "pytest"], "python3 -m pytest"),
        (["sh", "-c", "sleep 12; exit 2"], "sh -c sleep 12; exit 2"),
        (["/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild", "-scheme", "Splex", "test"], "xcodebuild -scheme Splex test"),
        (["./Scripts/dev.sh", "test"], "./Scripts/dev.sh test"),
        (["/bin/bash", "-c", "sleep 3\necho done\u{1B}[0m\tok"], "bash -c sleep 3 echo done [0m ok"),
        (["", ""], nil),
    ]
    for (arguments, expected) in cases { XCTAssertEqual(CommandCompletion.commandText(from: arguments), expected, "\(arguments)") }
}

func testHugeArgumentListBecomesOneShortLine() {
    let text = CommandCompletion.commandText(from: ["xargs", "rm"] + (0..<10_000).map { "file-\($0)\nnext" })
    XCTAssertEqual(text?.count, 80)
    XCTAssertEqual(text?.last, "…")
    XCTAssertFalse(text?.contains("\n") ?? true)
}

func testTruncationKeepsWholeCharacters() {
    let text = CommandCompletion.commandText(from: ["echo", String(repeating: "測試🙂", count: 60)])
    XCTAssertEqual(text?.count, 80)
    XCTAssertEqual(text?.hasSuffix("…"), true)
    XCTAssertEqual(text?.dropLast().allSatisfy { "echo 測試🙂".contains($0) }, true)
}
```

- [ ] **Step 2: 執行，確認失敗**（`-only-testing:SplexTests/CommandCompletionTests`；Expected: 編譯失敗）

- [ ] **Step 3: 實作** 三個型別。`commandText(from:)` 依 spec 4.4 的順序：去空字串元素 → 開頭直譯器重複剝除（後面還有元素、下一個不以 `-` 開頭才剝）→ 第一個是絕對路徑時只留檔名 → 以空白串起，空白與控制字元（`Character.isWhitespace` 或 Unicode 控制字元）換成空白並合併、去頭尾 → 超過 80 個 Character 時取前 79 個加「…」。`summary` 用 `ElapsedText.format(seconds: result.duration)`。

- [ ] **Step 4: 執行，確認通過**

- [ ] **Step 5: Commit**（`Feat(Workspace): Classify finished commands and describe them`）

### Task 4: `CommandFinishTracker`

**Files:**
- Modify: `Workspace/CommandFinishTracker.swift`
- Test: `Tests/SplexTests/CommandFinishTrackerTests.swift`（新增）

**Interfaces:**
- Consumes: Task 3 的型別、`ProcessArguments.isInteractiveShell`、`SSHCommand.detect(arguments:)`
- Produces:
  - `struct CommandFinishTracker { init(uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) }`
  - `mutating func observe(_ sessionID: SessionID, arguments: [String]?)`：nil、空陣列或互動式 Shell 不覆蓋；其餘連同 `uptime()` 記下
  - `mutating func finish(_ sessionID: SessionID, result: CommandResult, foreground: [String]?, rule: CommandFinishRule) -> CommandCompletion?`
  - `mutating func retain(where isKept: (SessionID) -> Bool)`

`finish` 的判斷順序（spec 4.1 第 0～6 條，順序要照這個，尤其第 0 條不動紀錄）：

```
0. foreground 不是 nil、而且不是互動式 Shell → 回傳 nil，紀錄留著
1. 取出並移除這個窗格的紀錄
2. !rule.isEnabled 或 result.duration < rule.minimumDuration → nil
3. CommandOutcome(exitCode:) 是 stoppedByUser → nil
4. 紀錄的取樣時間早於 uptime() − result.duration − 0.5 → 當成沒有紀錄
5. 紀錄是互動式 ssh（SSHCommand.detect 不是 nil）→ nil
6. 回傳 CommandCompletion(result:, commandText: 紀錄的 argv 經 commandText(from:) 整理，沒有就 nil)
```

- [ ] **Step 1: 寫失敗的測試**

測試用可控的時鐘（`var now: TimeInterval = 1000`，`CommandFinishTracker(uptime: { now })`），`let id = SessionID()`，`let shell = ["-zsh"]`。測試名稱與重點：

```swift
func testThreshold() {                // rule 門檻 5：4.9 秒 nil，5 秒有結果；rule.isEnabled = false 時 nil
func testStoppedByUserIsSkipped() {   // 130、143、145、146 都是 nil；137 有結果且 status == .failed
func testInteractiveSSHIsSkippedButOtherSSHAndAICLIAreNot() {
    // observe ["ssh","host"] → nil
    // observe ["ssh","build-host","make","test"]、["ssh","-N","-L","5432:db:5432","bastion"]、["claude"]、
    //   ["claude","-p","補測試"]、["codex","exec","x"] → 各自有結果，commandText 是整理後的 argv
}
func testEventFromInsideForegroundProgramIsDroppedAndKeepsRecord() {
    // observe ["ssh","host"]；finish(foreground: ["ssh","host"]) → nil
    // 接著 finish(foreground: shell) → nil（互動式 ssh），證明第一次沒有清掉紀錄
}
func testLastObservedCommandWinsAndShellDoesNotOverwrite() {
    // observe ["make","build"]、["make","test"]、shell、nil → finish 的 commandText == "make test"
}
func testStaleRecordOutsideCommandWindowIsIgnored() {
    // now = 1000 observe ["ssh","host"]；now = 1100；finish(duration: 30) → 有結果、commandText == nil
}
func testRecordIsClearedAfterFinish() {
    // observe ["sleep","12"]；第一次 finish 有名稱；第二次 finish（沒有新的 observe）commandText == nil
}
func testUnobservedCommandStillNotifiesWithoutName() { // 從沒 observe，finish(duration: 25, exit 0) → summary == "指令完成（25 秒）"
func testRetainDropsClosedSessions() {
    // 兩個 id 各 observe；retain { $0 == keep }；被丟掉的那個 finish 時 commandText == nil
}
```

- [ ] **Step 2: 執行，確認失敗**（`-only-testing:SplexTests/CommandFinishTrackerTests`）

- [ ] **Step 3: 實作** `CommandFinishTracker`（紀錄存成 `[SessionID: (arguments: [String], sampledAt: TimeInterval)]` 或等價的私有 struct）。

- [ ] **Step 4: 執行，確認通過**（連同 `CommandCompletionTests`）

- [ ] **Step 5: Commit**（`Feat(Workspace): Track foreground commands to judge finished ones`）

---

## 階段三：接進「需要注意」

### Task 5: `AttentionReason.command` 與 `WorkspaceManager`

**Files:**
- Modify: `Workspace/WorkspaceAttention.swift`（新 case；`:3`、`:28`、`:35` 的註解補上長指令）
- Modify: `Workspace/WorkspaceManager.swift`：init（`:112-120`）、`refreshStatuses()`（`:1053`）、`reconcileAttention()`（`:1302`，`lastVisitedAt` 那行旁）、delegate 區（`:1538` 附近）；`:92` 與 `:1031` 的註解
- Modify: `Workspace/SessionStatus.swift:5-6,14,16`（註解）
- Test: `Tests/SplexTests/CommandFinishAttentionTests.swift`（新增；setUp 照 `WorkspaceAttentionTests` 的 `makeManager`／`makeBackgroundSession`，另外注入 `commandFinishRule`）

**Interfaces:**
- Consumes: `CommandFinishTracker`、`CommandFinishRule`、`CommandCompletion`（Task 3、4）、`FakeTerminalSession.foregroundArguments`／`simulateCommandFinished`（Task 1）
- Produces:
  - `AttentionReason.command(CommandCompletion)`：`summary` 回傳 `completion.summary`；`status` 回傳 `completion.status`；`clearsWhenSeen` 為 true、`isAgent` 為 false（既有實作自然成立，不用改）
  - `WorkspaceManager.init(…, commandFinishRule: @escaping () -> CommandFinishRule = { .default }, …)`（放在 `isAppActive` 之後；既有呼叫點不用改）

- [ ] **Step 1: 寫失敗的測試**

輔助：`finishLongCommand(_ session: FakeTerminalSession, arguments: [String], exitCode: Int?, duration: TimeInterval = 12, in manager:)` ＝ 設 `session.foregroundArguments = arguments` → `manager.refreshStatuses()` → 設回 `["-zsh"]` → `session.simulateCommandFinished(exitCode:duration:)`。排除規則一律用 argv 模擬，不要只設 `sshCommand`。

```swift
func testBackgroundFailureRaisesFailNoticeWithCommandName() {
    // makeBackgroundSession → finishLongCommand(["sh","-c","sleep 12; exit 2"], exitCode: 2)
    // manager.latestAttention(in: a)?.reason.summary == "指令失敗（結束碼 2，12 秒）：sh -c sleep 12; exit 2"
    // manager.status(of: sessionID, in: a) == .failed；manager.status(ofWorkspace: a) == .failed
}
func testBackgroundSuccessRaisesWait()               // exit 0 → .waiting，summary 以「指令完成（12 秒）」開頭
func testViewedPaneDoesNotRaise()                    // 選取的 Workspace 的作用中窗格 → attentionCount == 0
func testViewedPaneRaisesWhenAppInactive() {         // appIsActive = false → 有提示，onAttentionRaised 收到一次
func testCoveredActivePaneRaises()                   // manager.isTerminalCovered = { true } → 正在看的窗格也有提示
func testSeeingPaneClearsNotice()                    // 背景提示後 manager.selectWorkspace(a) → 提示清掉
func testTypingInPaneClearsNotice()                  // simulateUserInput → 提示清掉
func testCommandNoticeReplacesBellInSamePane()       // 先 simulateAttention(.bell) 再長指令 → 只剩一筆，reason 是 .command
func testAnsweredAgentKeepsRowWaitWhileNewestNoticeIsFailure() {
    // 背景 Workspace a 用 manager.newTab(in: a) 開第二個窗格（取 engine.createdSessions.last），再 selectWorkspace 回 b；
    // 第一個窗格 raiseAgentAlert(.answered("好了", at: Date()))
    // 第二個窗格長指令失敗 → status(ofWorkspace:) == .waiting，latestAttention(in:)?.reason.summary 以「指令失敗」開頭
}
func testEventAfterPaneClosedIsIgnored()             // 關掉窗格後 simulateCommandFinished → 不當掉、attentionCount 不變
func testDisabledRuleDoesNotRaise()                  // commandFinishRule 回傳 isEnabled false → 沒有提示
func testSecondCommandInSamePaneReplacesFirstNotice() // 同窗格連兩次長指令（成功再失敗）→ attentionCount == 1，摘要是第二個
func testRuleIsReadWhenCommandFinishes() {
    // refreshStatuses 時 rule 關閉，simulateCommandFinished 前改成開啟 → 有提示
}
```

- [ ] **Step 2: 執行，確認失敗**（`-only-testing:SplexTests/CommandFinishAttentionTests`）

- [ ] **Step 3: 實作**
  - `AttentionReason` 新增 case，`summary` 的 switch 加一行，`status` 加上 `.command` 的分支。
  - `WorkspaceManager`：`private var commandTracker = CommandFinishTracker()`、`private let commandFinishRule`；`refreshStatuses()` 對每個 `statuses` 的 key 呼叫 `commandTracker.observe(sessionID, arguments: liveSession(sessionID)?.foregroundArguments)`；`reconcileAttention()` 呼叫 `commandTracker.retain { sessions.isLive($0) }`。
  - 新增 delegate 實作：`location(of:)` 找不到就 return；`commandTracker.finish(sessionID, result:, foreground: session.foregroundArguments, rule: commandFinishRule())` 是 nil 就 return；`sessionID == viewedSessionID` 就 return（正在看的窗格仍要先呼叫 `finish` 清紀錄）；否則 `raiseAttention(AttentionNotice(sessionID:, workspaceID:, reason: .command(completion), receivedAt: now()))`。
  - 註解：`WorkspaceManager.swift:92` 改成「前景指令開始沒有事件，結束時有 shell integration 才有事件；狀態靠 `refreshStatuses()` 定期比對」；`SessionStatus.swift`、`WorkspaceAttention.swift`、`WorkspaceManager.swift:1031` 列舉提示來源的地方補上長指令。

- [ ] **Step 4: 執行，確認通過**（連同 `WorkspaceAttentionTests`、`AttentionWhileCoveredTests`、`AgentMonitorTests`）

- [ ] **Step 5: Commit**（`Feat(Workspace): Raise attention when long commands finish`）

---

## 階段四：設定與說明

### Task 6: 偏好設定、AppDelegate 注入與設定視窗

**Files:**
- Create: `UI/CommandFinishPreferences.swift`
- Modify: `App/AppDelegate.swift:152`、`:170`（兩個 `WorkspaceManager(` 都傳 `commandFinishRule: { CommandFinishPreferences.rule }`）
- Modify: `UI/SettingsWindowController.swift`（新的一組、依 view 找列、寫入時機、說明文字、`:3-4` 註解）
- Test: `Tests/SplexTests/CommandFinishSettingsTests.swift`（新增）

**Interfaces:**
- Consumes: `CommandFinishRule`（Task 3）
- Produces:
  - `enum CommandFinishPreferences { static var isEnabled: Bool { get set }; static var minimumSeconds: Int { get set }; static var rule: CommandFinishRule { get } }`：key 照 Global Constraints；`minimumSeconds` 讀到 Int 時夾進 `CommandFinishRule.secondsRange`，沒有值或型別不對時是 10；沒有變更通知。

**設定視窗的規格（spec 第 5 節）：**
- 在「狀態列用量」與「系統通知」之間插入一組，標籤「長指令：」；控制列由左到右：勾選框「長指令結束時提示」、「跑超過」、秒數欄位（`NSTextField`，不掛 `NumberFormatter`）、`NSStepper`（min 5、max 3600、increment 1、`valueWraps = false`）、「秒」。秒數欄位與 stepper 的 accessibilityLabel 都是「提示門檻（秒）」；勾選框的 `nextKeyView` 是秒數欄位。
- 下一列說明（`Typography.text`、`secondaryLabelColor`、寬度上限 300）：「背景窗格的指令跑超過設定秒數、結束時標成需要注意：成功 WAIT、失敗 FAIL。不含互動式 ssh；需要 shell integration；不讀 Ghostty 的 notify-on-command-finish 設定。」
- 新的一組上方 `topPadding = Spacing.gutter`，和其他組一樣。
- `usageEmptyNoteRow`、`permissionWarningRow` 與各組的 `topPadding` 改成依 view 找列（`grid.cell(for:)?.row`），不再用 `grid.row(at:)` 的寫死列號。
- 秒數寫入時機：欄位按 Enter（action）、結束編輯（`NSTextFieldDelegate.controlTextDidEndEditing`）、關閉視窗（`NSWindowDelegate.windowWillClose` 裡先 `makeFirstResponder(nil)`）。解析 `Int(去頭尾空白)`，在範圍內就寫入並同步 stepper；否則欄位退回 `CommandFinishPreferences.minimumSeconds`，不寫入。stepper 按了立刻寫入並更新欄位。
- 取消勾選時秒數欄位與 stepper `isEnabled = false`；`showWindow` 時從偏好設定重新載入。
- 系統通知說明改成：「終端機需要注意時（例如 Claude Code 等你授權或回覆、回答完成、子代理失敗、長指令結束、響鈴）跳出 macOS 通知，點通知切到那個終端機。」

- [ ] **Step 1: 寫失敗的測試**（setUp 存下兩個 key 的原值並移除，tearDown 還原；用 `descendants(of:in:)` 找控制項，照 `AgentUsageTests` 的寫法）

```swift
func testDefaultsAreOnAndTenSeconds()                  // CommandFinishPreferences.rule == .default；視窗勾選框 on、欄位 "10"
func testStoredThresholdIsClampedOrDefaulted() {       // 存 0 → 5；99999 → 3600；"x" → 10
func testCheckboxWritesPreferenceAndDisablesThreshold() // 取消勾選 → isEnabled false、欄位與 stepper 停用
func testEnterWritesThreshold()                        // 欄位設 "30"、送出 action → minimumSeconds == 30、stepper.integerValue == 30
func testEndEditingWritesThreshold()                   // 欄位設 "45"、post NSControl.textDidEndEditingNotification → 45
func testClosingWindowCommitsEditing()                 // 欄位成為 first responder、編輯成 "60"、performClose → 60
func testInvalidThresholdReverts() {                   // "abc"、"4"、"3601" 各自送出 → 欄位退回 "10"，偏好設定仍是 10
func testStepperChangesByOneAndWritesImmediately()     // stepper +1 → 11 並寫入；欄位顯示 "11"
func testControlsDescribeThemselves()                  // 勾選框標題「長指令結束時提示」；欄位與 stepper 的 accessibilityLabel「提示門檻（秒）」；勾選框的 nextKeyView 是秒數欄位
func testNewGroupKeepsConditionalRowsWorking() {
    // authorization 用回傳未授權的測試替身、usageReader 回 nil、兩家用量都勾選
    // → 「macOS 尚未允許 Splex 發出通知」與「目前讀不到 Claude Code 用量…」所在的列都可見；
    //   通知開關關閉後權限警告列隱藏
}
func testNotificationNoteMentionsLongCommands()        // 說明文字包含「長指令結束」
```

- [ ] **Step 2: 執行，確認失敗**（`-only-testing:SplexTests/CommandFinishSettingsTests`）

- [ ] **Step 3: 實作** 照上面的規格；AppDelegate 兩個建構點傳入 `commandFinishRule`。

- [ ] **Step 4: 執行，確認通過**（連同 `AgentUsageTests`、`AttentionNotifierTests`）

- [ ] **Step 5: Commit**（`Feat(Views): Add the long command notice settings`）

### Task 7: 說明面板與相關文案

**Files:**
- Modify: `UI/StatusLegendWindowController.swift:59-60`
- Modify: `UI/AttentionMenu.swift:35`
- Modify: `UI/AttentionNotifier.swift:55`（註解）、`:197-198`（通知權限提醒）
- Test: `Tests/SplexTests/StatusLegendTests.swift`、`Tests/SplexTests/AttentionMenuTests.swift`

**文案（照抄）：**
- 說明面板 WAIT：「輪到你：claude 等你授權或回覆、回答完成、長指令結束、響鈴或送出通知」；FAIL：「啟動失敗、子代理失敗或長指令失敗」
- 「需要注意」選單空白提示第二行：「claude 在等你、回答完成、子代理失敗、長指令結束、響鈴或送出通知時會列在這裡」
- 通知權限提醒：「Claude Code 等你授權或回覆、回答完成、子代理失敗、長指令結束，或終端機響鈴時，」＋原本後半句不變

- [ ] **Step 1: 寫失敗的測試**
  - `StatusLegendTests.testLegendMentionsLongCommands`：說明面板的文字裡，WAIT 那行包含「長指令結束」、FAIL 那行包含「長指令失敗」。
  - `AttentionMenuTests.testEmptyMenuExplainsWhatAppearsHere`：第二行改成新文案。
  - `AttentionMenuTests.testCommandNoticeIsListed`：背景 Workspace「App」的 `FakeTerminalSession` 設 argv、`refreshStatuses()`、`simulateCommandFinished(exitCode: 1, duration: 12)` → 選單第一段「新的（1）」，項目的第二行包含「指令失敗（結束碼 1，12 秒）：」。

- [ ] **Step 2: 執行，確認失敗**（`-only-testing:SplexTests/StatusLegendTests -only-testing:SplexTests/AttentionMenuTests`）
- [ ] **Step 3: 實作** 三處文案與註解。
- [ ] **Step 4: 執行，確認通過**（連同 `AttentionNotifierTests`）
- [ ] **Step 5: Commit**（`Docs(Views): Mention long commands in attention copy`）

---

## 階段五：文件與驗收

### Task 8: 文件

**Files:**
- Modify: `README.md`（「需要注意」提示那段補一句：背景窗格的指令跑超過門檻（預設 10 秒，可在設定調整）結束時也會標示，成功 WAIT、失敗 FAIL，需要 shell integration）
- Modify: `PRODUCT.md`（Capabilities 的「已有」補上長指令完成提示）
- Modify: `Docs/KNOWN_ISSUES.md`（「Workspace 系統的限制」補上 spec 第 11 節的每一條，各一行）
- Modify: `DESIGN.md`：`:142` FAIL 補「長指令失敗」；`:300` 改成「前景指令開始沒有事件、結束時有 shell integration 才有事件」；`:306` The Answered Rule 最後一句的「看到就清」列舉補上長指令；Sidebar 規格（`:189` 那段）補一句「列上狀態取彙總，第二行是最新一筆提示，兩者可能不同級（例如 WAIT 色塊配上指令失敗的說明）」

- [ ] **Step 1: 改文件**
- [ ] **Step 2: 檢查** `grep -n "長指令" README.md PRODUCT.md DESIGN.md Docs/KNOWN_ISSUES.md` 每個檔案都有命中；KNOWN_ISSUES 的「最後更新」改成 2026-11-11。
- [ ] **Step 3: Commit**（`Docs(Project): Describe long command notices and their limits`）

### Task 9: 全套測試與實機驗收（主線執行，不派子代理）

- [ ] **Step 1: 全套測試**

Run: `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer && xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' test`
Expected: 0 失敗（既有的 `MenuKeyEquivalentHarnessTests` 略過 1 個屬正常）。有失敗只列出，不自行修正，回報使用者。

- [ ] **Step 2: 實機驗收** 照 spec 第 9 節「實機驗收」表的 14 項，用驗收版（改名、透明、拍完就關，見記憶 `splex-ui-verification`）；第 11 項需要可連線的主機，請使用者操作。每一步用 `time` 記下實際耗時，結果逐項回報。

- [ ] **Step 3:** 驗收通過後回報使用者，push 等使用者指示。
