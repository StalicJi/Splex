# Claude 用量一鍵接上 statusline 實作計畫

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal：** 沒設定過 statusline 的新使用者，按一次「啟用用量」並同意後，Splex 自動接上 Claude Code 的 statusline，狀態列就有 Claude 的 5h／7d 用量。

**Architecture：** 用量解析與合併規則搬到 `Shared/`，App 與 `splex` CLI 共用。CLI 新增本機子指令 `splex usage record-claude` 寫快照。App 端的 `ClaudeUsageConnection` 負責改寫、還原 `~/.claude/settings.json` 與產生轉接腳本 `~/.claude/splex-statusline.sh`。狀態列與設定頁依 `ClaudeUsageConnection.State` 顯示提示與按鈕，兩處共用 `ClaudeUsageConnectionPrompt` 確認視窗。

**Tech Stack：** Swift 6、AppKit、XCTest、POSIX `sh`；`Foundation.JSONSerialization`。

**Spec：** `Docs/specs/2026-11-16-claude-usage-statusline-design.md`（以下稱 spec，節號照 spec）

## Global Constraints

- 程式碼註解、文件、UI 文字一律繁體中文（台灣用語）；技術名詞與識別字保留原文。
- 測試只能碰暫存目錄的假 HOME，不能讀寫真正的 `~/.claude`。測試裡不要用 `setenv` 改測試程序的環境，子程序的環境要明確給定。
- Splex 的 statusLine 指令字串固定為 `sh "$HOME/.claude/splex-statusline.sh"`（spec 5.1）。
- 檔名固定：`~/.claude/splex-statusline.sh`、`~/.claude/splex-statusline-original.json`、`~/.claude/settings.json.splex-backup`、`~/.claude/splex-usage.json`。
- 「不要」的 UserDefaults key：`SplexClaudeUsagePromptDismissed`。CLI 快照路徑的覆寫環境變數：`SPLEX_CLAUDE_USAGE_FILE`。
- 寫回 `settings.json` 一律用 `JSONSerialization` 的 `[.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]`，先寫暫存檔再換名。
- 這個 repo 有其他 session（`splex-6b`）同時在改。跑 `xcodebuild` 與 commit 前先用 SendMessage 通知它；`git add` 只能列出本計畫的檔案，不能用 `git add -A`／`git add .`。`DESIGN.md`、`UI/WorkspaceContentViewController.swift` 正在被它修改，本計畫不碰 `WorkspaceContentViewController.swift`。
- commit 前要先取得使用者同意。工作目錄裡 `Workspace/AgentUsage.swift`、`UI/AgentUsageStatusView.swift`、`Tests/SplexTests/AgentUsageTests.swift` 已有未 commit 的「不退回舊數字」修改（`AgentUsageWindow.fresher`、`AgentUsage.keepingFresher`），Task 1 從這個狀態開始，第一次 commit 會一起帶進去。
- 單一測試類別的指令（下稱「跑測試」）：

  ```bash
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Splex.xcodeproj -scheme Splex \
    -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' \
    -only-testing:SplexTests/<類別名稱> test 2>&1 | grep -E "error:|failed|Executed|TEST (SUCCEEDED|FAILED)"
  ```

## Review Focus

1. `settings.json` 是 symlink（dotfiles 管理）：接上與中斷連接都要寫到 symlink 指向的檔案，symlink 本身要保留 → Task 3 `testConnectWritesThroughSymlink`。
2. 原本的 statusLine 指令含單引號、雙引號、`$`、換行：轉接腳本執行結果要和直接執行原指令一樣 → Task 3 `testScriptPreservesOriginalCommandWithQuotes`。
3. HOME 路徑含空白（例如使用者名稱有空白）：`sh "$HOME/.claude/splex-statusline.sh"` 照樣能跑 → Task 3 `testScriptRunsWhenHomeHasSpaces`。
4. `settings.json` 其他設定含中文、URL、巢狀物件與陣列：重寫後解析出來的內容完全相同 → Task 3 `testConnectKeepsOtherSettingsContent`。
5. statusline 傳來的 stdin 不是 JSON、是空的或很大：CLI 不寫檔、結束碼 0、不拖住 → Task 2 `testRecordIgnoresInvalidInput`。

---

### Task 1: 用量合併規則與 Claude 快照格式搬到 `Shared/`

**Files：**
- Create: `Shared/AgentUsageSnapshot.swift`
- Modify: `Workspace/AgentUsage.swift`（移出 `AgentUsageWindow`；`AgentUsage.keepingFresher` 與 `AgentUsageParser.claude` 改用 Shared 的實作）
- Test: `Tests/SplexTests/AgentUsageSnapshotTests.swift`（新）、`Tests/SplexTests/AgentUsageTests.swift`（既有測試要全過）

**Interfaces：**
- Produces（全部在 `Shared/AgentUsageSnapshot.swift`）：
  - `struct AgentUsageWindow: Equatable, Sendable`（原樣搬移：`usedPercent`、`resetsAt`、`isReset(at:)`、`sameWindowTolerance`、`fresher(_:than:)`）
  - `struct AgentUsageWindows: Equatable, Sendable { var fiveHour: AgentUsageWindow?; var weekly: AgentUsageWindow?; var updatedAt: Date }`
  - `func AgentUsageWindows.keepingFresher(than kept: AgentUsageWindows?) -> AgentUsageWindows`（規則與現在的 `AgentUsage.keepingFresher` 相同：各區間用 `fresher`；至少一個區間採用傳入的才把 `updatedAt` 設為兩者較晚的，否則沿用 `kept.updatedAt`）
  - `enum ClaudeUsageSnapshot`：
    - `static func decode(_ data: Data, fileDate: Date) -> AgentUsageWindows?`：讀 `rate_limits.five_hour／seven_day` 的 `used_percentage`、`resets_at`（秒）與最外層 `updated_at`；沒有 `updated_at` 用 `fileDate`；兩個區間都沒有回傳 nil。快照檔與 statusline 的 stdin 都用它解析（stdin 沒有 `updated_at`）。
    - `static func encode(_ windows: AgentUsageWindows) -> Data`：`{"rate_limits":{"five_hour":{"resets_at":…,"used_percentage":…},"seven_day":{…}},"updated_at":<整數秒>}`，`.sortedKeys`；沒有的區間不寫；沒有 `resetsAt` 不寫 `resets_at`。
- 原本 `AgentUsage.keepingFresher(than:)` 的簽章不變，內部轉成 `AgentUsageWindows` 呼叫。

- [ ] **Step 1：寫失敗的測試** `AgentUsageSnapshotTests`：
  - `testDecodeReadsSnapshotAndStatusLineInput`：快照字串 `{"updated_at":1792230970,"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1792240000}}}` → `fiveHour.usedPercent == 23.5`、`weekly == nil`、`updatedAt == 1792230970`；statusline 輸入 `{"session_id":"x","rate_limits":{"seven_day":{"used_percentage":41,"resets_at":1792800000}}}` 搭配 `fileDate: Date(timeIntervalSince1970: 5)` → `updatedAt == 5`；`{"rate_limits":{}}` 與 `not json` → nil。
  - `testEncodeRoundTrips`：`decode(encode(w), fileDate: .distantPast) == w`（`updatedAt` 用整數秒）；編碼結果不含 `weekly` 為 nil 時的 `seven_day` 字串。
  - `testWindowsKeepingFresher`：把現有 `testUsageKeepsDisplayedNumbersWhenReadingOlderSession` 的三個情境改寫成 `AgentUsageWindows` 版本（數值相同）。
- [ ] **Step 2：跑測試確認失敗**（跑測試，類別 `AgentUsageSnapshotTests`）。預期：編譯失敗，找不到 `AgentUsageWindows`。
- [ ] **Step 3：實作**。建立 `Shared/AgentUsageSnapshot.swift`，從 `Workspace/AgentUsage.swift` 移出 `AgentUsageWindow`；`AgentUsageParser.claude(from:fileDate:)` 改成 `ClaudeUsageSnapshot.decode` 再包成 `AgentUsage`；`AgentUsage.keepingFresher` 委派給 `AgentUsageWindows.keepingFresher`。檔案開頭寫一段註解說明「App 與 `splex` CLI 共用，CLI 只編譯 `Shared/`」。
- [ ] **Step 4：跑測試確認通過**：`AgentUsageSnapshotTests` 與 `AgentUsageTests` 都是 0 失敗。另外跑 `xcodebuild … build -scheme Splex` 確認 `splex-cli` target 也能編譯（`Shared/` 不能引用 App 端型別）。
- [ ] **Step 5：commit**（取得使用者同意後）

  ```bash
  git add Shared/AgentUsageSnapshot.swift Workspace/AgentUsage.swift UI/AgentUsageStatusView.swift \
    Tests/SplexTests/AgentUsageSnapshotTests.swift Tests/SplexTests/AgentUsageTests.swift
  git commit -m "Refactor(Workspace): Share usage merge rules with the CLI"
  ```

### Task 2: `splex usage record-claude`

**Files：**
- Create: `Shared/ClaudeUsageRecorder.swift`
- Modify: `Shared/ControlCommandLine.swift`（`ParseOutcome` 新增 case、`makeCommand` 前先認 `usage`、說明文字）、`Tools/SplexCLI/main.swift`
- Test: `Tests/SplexTests/ClaudeUsageRecorderTests.swift`（新）、`Tests/SplexTests/ControlCommandLineTests.swift`、`Tests/SplexTests/SplexCLIEndToEndTests.swift`

**Interfaces：**
- Consumes：Task 1 的 `ClaudeUsageSnapshot.decode／encode`、`AgentUsageWindows.keepingFresher`。
- Produces：
  - `ParseOutcome.recordClaudeUsage`（argv 是 `usage record-claude`；`usage` 其他子指令回 `.usageError("不認得的子指令：usage <x>。用法見 splex --help", json:)`）
  - `enum ClaudeUsageRecorder { @discardableResult static func record(statusLineInput: Data, snapshotURL: URL, now: Date) -> Bool }`：回傳是否寫了檔。
  - `static func ClaudeUsageRecorder.snapshotURL(environment: [String: String]) -> URL`：`SPLEX_CLAUDE_USAGE_FILE` 有值就用它，否則 `environment["HOME"]`（沒有就 `NSHomeDirectory()`）`/.claude/splex-usage.json`。

- [ ] **Step 1：寫失敗的測試**
  - `ClaudeUsageRecorderTests.testRecordWritesSnapshot`：空目錄、輸入含 `five_hour 6%`、`seven_day 28%` → 回傳 true，檔案 `decode` 後兩區間數值正確、`updatedAt == now`。
  - `testRecordKeepsFresherNumbers`：先有快照（5h 6%、7d 28%，`updated_at` 100），輸入只有 `seven_day 19%`（同一個 `resets_at`）→ 回傳 false，檔案 bytes 不變。
  - `testRecordIgnoresInvalidInput`：輸入分別是 `Data()`、`not json`、`{"rate_limits":{}}`、1 MB 的 `x` → 都回傳 false、不建立檔案。
  - `testRecordCreatesParentFolder`：`snapshotURL` 的上層資料夾不存在 → 自動建立並寫入。
  - `ControlCommandLineTests.testParsesUsageRecordClaude`：`["usage","record-claude"]` → `.recordClaudeUsage`；`["usage","x"]` → `.usageError` 含「usage x」；`--help` 的文字含 `splex usage record-claude` 與「給 Claude Code statusline 用」。
  - `SplexCLIEndToEndTests.testUsageRecordClaudeRunsWithoutService`：環境只給 `["PATH": "/usr/bin:/bin", "SPLEX_CLAUDE_USAGE_FILE": <暫存路徑>]`、stdin 是含 `rate_limits` 的 JSON → 結束碼 0、stdout 空、檔案存在。
- [ ] **Step 2：跑測試確認失敗**（`ClaudeUsageRecorderTests`、`ControlCommandLineTests`）。預期：編譯失敗。
- [ ] **Step 3：實作**。`record`：用 `ClaudeUsageSnapshot.decode(input, fileDate: now)` 取傳入的數字（nil 就回傳 false）、讀現有快照、`keepingFresher`、`encode`，和現有 bytes 一樣就不寫，否則寫同資料夾的暫存檔再 `replaceItemAt`／`rename`。`main.swift` 遇到 `.recordClaudeUsage`：用既有 `readLimited` 讀 stdin，超過上限就不記錄，結束碼一律 0、不輸出（statusline 的 stdout 會顯示在 claude 畫面上）。說明文字加一行用法與一小段說明。
- [ ] **Step 4：跑測試確認通過**：上述三個類別 0 失敗。
- [ ] **Step 5：commit**（取得使用者同意後）

  ```bash
  git add Shared/ClaudeUsageRecorder.swift Shared/ControlCommandLine.swift Tools/SplexCLI/main.swift \
    Tests/SplexTests/ClaudeUsageRecorderTests.swift Tests/SplexTests/ControlCommandLineTests.swift Tests/SplexTests/SplexCLIEndToEndTests.swift
  git commit -m "Feat(CLI): Record Claude usage from the statusline"
  ```

### Task 3: `ClaudeUsageConnection`（`settings.json` 與轉接腳本）

**Files：**
- Create: `Workspace/ClaudeUsageConnection.swift`
- Test: `Tests/SplexTests/ClaudeUsageConnectionTests.swift`（新）

**Interfaces：**
- Consumes：Task 2 的 CLI（只在 `testScriptRecordsUsageWithRealCLI` 用到 `Bundle.main.bundleURL.appending(path: "Contents/Helpers/splex")`）。
- Produces：

  ```swift
  struct ClaudeUsageConnection: Sendable {
      enum State: Equatable, Sendable {
          case claudeMissing            // spec 第 4 節狀態 1
          case connected(hasData: Bool) // 狀態 2、3
          case overridden               // 狀態 4
          case ownStatusLine            // 狀態 5
          case notConnected             // 狀態 6
      }
      static let statusLineCommand = #"sh "$HOME/.claude/splex-statusline.sh""#
      static let standard: ClaudeUsageConnection   // 真正的 HOME 與 App bundle 的 CLI
      init(home: URL, cliPath: String)
      func state(hasUsageData: Bool) -> State
      /// 接上前用來決定確認視窗要不要加「你原本的狀態列會照常顯示」。
      func currentStatusLineCommand() -> String?
      func connect() throws(ClaudeUsageConnectionError)
      func disconnect() throws(ClaudeUsageConnectionError)
      func repairScriptIfNeeded()
      static func script(cliPath: String, originalCommand: String?) -> String
  }
  enum ClaudeUsageConnectionError: Error, Equatable, Sendable {
      case unreadableSettings   // 不是合法 JSON 或最外層不是物件
      case writeFailed(String)  // 附系統錯誤說明
      var message: String       // 給錯誤視窗用的繁中說明（spec 4.1 的範例句）
  }
  ```

- [ ] **Step 1：寫失敗的測試**（每個測試在 `temporaryDirectory/ClaudeUsage-<UUID>/home` 建假 HOME；`cliPath` 給假路徑，除非另外註明）
  - `testConnectWithoutStatusLine`：`settings.json` 是 `{"model":"opus"}` → `connect()` 後 `statusLine == {"type":"command","command":statusLineCommand}`、`model` 不變；原始設定檔是 `{"statusLine":null}`；腳本存在且 `original_command=''`。`disconnect()` 後 `settings.json` 解析結果等於 `{"model":"opus"}`；原始設定檔、腳本、`splex-usage.json` 都不存在。
  - `testConnectKeepsExistingStatusLineFields`：原本 `statusLine` 是 `{"type":"command","command":"sh ~/a.sh","padding":2,"refreshInterval":10}` → 接上後 `padding`、`refreshInterval` 保留、`command` 換掉；`disconnect()` 後 `statusLine` 與原本完全相同。
  - `testConnectKeepsOtherSettingsContent`：其他設定含 `"env":{"URL":"https://a.b/c","名稱":"中文"}`、`"permissions":{"allow":["Bash(ls:*)"]}` → 接上、中斷連接後，解析出來的物件都等於原本的（Review Focus 4）。
  - `testConnectTwiceIsNoOp`：接上兩次，第二次後 `settings.json`、原始設定檔與腳本的 bytes 都不變。
  - `testConnectCreatesSettingsWhenMissing`：沒有 `settings.json`、有 `~/.claude` → 接上後檔案只有 `statusLine`；不產生備份檔。
  - `testConnectRefusesInvalidJSON`：`settings.json` 內容是 `{ "a": ` → `connect()` 丟 `.unreadableSettings`；檔案 bytes 不變；腳本、原始設定檔、備份檔都不存在。`[1,2]`（最外層不是物件）也一樣。
  - `testBackupEqualsOriginalSettings`：接上後 `settings.json.splex-backup` 的 bytes 等於接上前。
  - `testDisconnectLeavesForeignStatusLine`：接上後把 `statusLine.command` 改成 `other` → `state(hasUsageData: true) == .overridden`；`disconnect()` 後 `settings.json` 的 bytes 不變，Splex 的三個檔案都不存在。
  - `testReconnectAfterOverride`：接著上一個情境再 `connect()` → 原始設定檔存的是 `command: "other"` 那份，腳本的 `original_command='other'`。
  - `testStates`：六種狀態各一：沒有 `~/.claude` → `.claudeMissing`；接上且 `hasUsageData` true／false → `.connected(hasData:)`；被改掉 → `.overridden`；沒接上但 `hasUsageData` true → `.ownStatusLine`；其他 → `.notConnected`。
  - `testConnectWritesThroughSymlink`：`settings.json` 是指向 `dotfiles/claude-settings.json` 的 symlink → 接上後 symlink 仍是 symlink，目標檔內容已更新；中斷連接也一樣（Review Focus 1）。
  - `testRepairScriptReplacesMissingCLIOnly`：用 `cliPath: "/nonexistent/splex"` 接上；換成 `cliPath` 指向一個可執行的暫存檔後呼叫 `repairScriptIfNeeded()` → 腳本含新路徑。再呼叫一次 → 修改時間不變。沒接上時呼叫不產生腳本。
  - 腳本實際執行（用 `Process` 跑 `/bin/sh -c ClaudeUsageConnection.statusLineCommand`，環境 `["HOME": 假 HOME, "PATH": "/usr/bin:/bin"]`，stdin 給 statusline JSON）：
    - `testScriptPassesThroughOriginalOutput`：原指令 `printf hello; exit 3` → stdout `hello`、結束碼 3。
    - `testScriptSilentWithoutOriginal`：沒有原指令 → stdout 空、結束碼 0。
    - `testScriptPreservesOriginalCommandWithQuotes`：原指令 `printf '%s|%s' "it's" "$HOME"` → stdout 等於 `it's|<假 HOME>`（Review Focus 2）。
    - `testScriptRunsWhenHomeHasSpaces`：假 HOME 路徑含 `with space` → 上一個情境照樣成立（Review Focus 3）。
    - `testScriptRecordsUsageWithRealCLI`：`cliPath` 用 App bundle 裡的真 CLI、原指令 `printf ok` → stdout `ok`；最多等 5 秒，`<假 HOME>/.claude/splex-usage.json` 出現且 5h 數值正確。
- [ ] **Step 2：跑測試確認失敗**（`ClaudeUsageConnectionTests`）。預期：編譯失敗。
- [ ] **Step 3：實作**。重點：
  - 讀寫前先 `resolvingSymlinksInPath()` 取得真正的檔案，暫存檔放在真正的檔案旁邊再換名。
  - 單引號跳脫：`'` → `'\''`，前後加 `'`。
  - 腳本內容照 spec 第 6 節範例（含開頭兩行註解），權限 0755。
  - `state` 只讀 `settings.json` 與原始設定檔是否存在，不讀快照（由呼叫端傳 `hasUsageData`）。
  - `disconnect` 的步驟照 spec 5.2；`connect` 照 5.1，`overridden` 時照 5.3（先刪舊紀錄再接上）。
- [ ] **Step 4：跑測試確認通過**：`ClaudeUsageConnectionTests` 0 失敗。
- [ ] **Step 5：commit**（取得使用者同意後）

  ```bash
  git add Workspace/ClaudeUsageConnection.swift Tests/SplexTests/ClaudeUsageConnectionTests.swift
  git commit -m "Feat(Workspace): Connect Claude Code statusline for usage"
  ```

### Task 4: 查證 Claude Code 的 statusline 行為（spec 第 9 節）

**Files：**
- Modify: `Docs/specs/2026-11-16-claude-usage-statusline-design.md` 第 9 節（寫下結果）；結果要求時改 `Workspace/ClaudeUsageConnection.swift` 的 `script`

不能動使用者真正的 `~/.claude/settings.json`。用 `CLAUDE_CONFIG_DIR` 指向暫存資料夾開一個 claude；如果那個資料夾需要重新登入，停下來問使用者要不要在自己的 settings.json 上驗證（先備份）。

- [ ] **Step 1：查已開著的 claude 會不會即時套用新 statusLine**。開 claude，之後再寫入 `statusLine`（指令是 `date >> <暫存>/ran.log; echo X`），送一句話，看 `ran.log` 有沒有出現。記錄結果：「即時套用」或「要重開」。
- [ ] **Step 2：查背景 CLI 會不會被一起結束**。statusLine 指令改成轉接腳本、CLI 換成一個會 `sleep 1` 後寫檔的測試腳本，送一句話，等 3 秒看檔案有沒有寫出來。
- [ ] **Step 3：依結果調整並記錄**。spec 第 9 節每一條後面寫「結果：…（2026-11-16 查證，Claude Code 版本 x）」。Step 2 的檔案沒寫出來 → `script(cliPath:originalCommand:)` 改成前景執行 CLI（拿掉 `&`），重跑 `ClaudeUsageConnectionTests`。Step 1 是「要重開」→ 在 Task 5 的確認視窗與狀態 3 tooltip 加上那句話（`needsRestart` 傳 true）。
- [ ] **Step 4：commit**（取得使用者同意後，只加有改的檔案）。

### Task 5: 確認視窗與狀態列提示

**Files：**
- Create: `UI/ClaudeUsageConnectionPrompt.swift`
- Modify: `UI/AgentUsageStatusView.swift`
- Test: `Tests/SplexTests/AgentUsageTests.swift`

**Interfaces：**
- Consumes：Task 3 的 `ClaudeUsageConnection`、`State`、`ClaudeUsageConnectionError.message`。
- Produces：

  ```swift
  @MainActor enum ClaudeUsageConnectionPrompt {
      enum Outcome: Equatable { case connected, declined, failed }
      /// Task 4 的查證結果；要重開才生效時為 true。
      static let needsRestart: Bool
      static func makeConfirmAlert(hasOriginalStatusLine: Bool) -> NSAlert
      /// 跳確認視窗，按「啟用」就接上；失敗時跳錯誤視窗。`present` 可注入，測試不實際跳窗。
      static func run(connection: ClaudeUsageConnection,
                      present: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }) -> Outcome
  }
  // AgentUsagePreferences 新增
  static var isClaudePromptDismissed: Bool   // UserDefaults key SplexClaudeUsagePromptDismissed
  // AgentUsageStatusView.init 新增參數（放在既有參數之後，都有預設值）
  connection: ClaudeUsageConnection = .standard,
  prompt: @escaping (ClaudeUsageConnection) -> ClaudeUsageConnectionPrompt.Outcome = { ClaudeUsageConnectionPrompt.run(connection: $0) }
  private(set) var claudeState: ClaudeUsageConnection.State?   // 給測試讀
  ```

- 文案（spec 4、4.1，照抄）：
  - 狀態列按鈕「啟用用量」；tooltip「讓 Splex 接上 Claude Code 的 statusline，就能在這裡看到 5 小時與每週用量」
  - 狀態 3 tooltip「已接上，claude 下一次回應後就會出現用量。只有 Pro／Max 訂閱有用量。」
  - 狀態 4 在原本 tooltip 後加「statusline 已被改掉，到設定頁重新接上」
  - 確認視窗標題「讓 Splex 接上 Claude Code 的狀態列？」；內文依序為 spec 4.1 的三句，`hasOriginalStatusLine` 為 true 才加第二句，`needsRestart` 為 true 才加最後一句；按鈕「啟用」（第一個）、「不要」

- [ ] **Step 1：寫失敗的測試**（`AgentUsageTests`，在 `setUp`／`tearDown` 一併保存、還原 `SplexClaudeUsagePromptDismissed`；`connection` 用暫存假 HOME）
  - `testStatusViewOffersConnectWhenNotConnected`：假 HOME 有 `~/.claude` 但沒有快照與 statusLine、Codex 停用 → 狀態列可見，有一個標題「啟用用量」的按鈕，tooltip 等於上面的字串。
  - `testDeclineHidesConnectOffer`：`prompt` 注入成只回傳 `.declined` → 按下後 `AgentUsagePreferences.isClaudePromptDismissed == true`；`refresh` 後沒有「啟用用量」按鈕、整段隱藏。
  - `testAcceptConnectsAndShowsPlaceholder`：`prompt` 注入成實際呼叫 `ClaudeUsageConnectionPrompt.run(connection:present: { _ in .alertFirstButtonReturn })` → 按下後 `settings.json` 的 `statusLine.command == statusLineCommand`；`refresh` 後 Claude 段文字是 `5h —  7d —`、tooltip 含「已接上」。
  - `testOverriddenStatusLineAddsHint`：接上、有快照、再把 `statusLine.command` 改掉 → Claude 段 tooltip 含「statusline 已被改掉」。
  - `testConfirmAlertText`：`makeConfirmAlert(hasOriginalStatusLine: true)` 的 `messageText`、`informativeText` 含 spec 4.1 三句、按鈕標題依序 `["啟用","不要"]`；`false` 時不含「你原本的狀態列會照常顯示」。
  - `testRunShowsErrorWhenSettingsInvalid`：`settings.json` 壞掉，`present` 記錄收到的 alert 並回 `.alertFirstButtonReturn` → 回傳 `.failed`；第二個 alert 的內文等於 `ClaudeUsageConnectionError.unreadableSettings.message`。
  - 既有的 `AgentUsageTests` 全部仍通過（`makeReader` 的假 HOME 要讓 `connection` 判成 `.ownStatusLine`，不出現提示）。
- [ ] **Step 2：跑測試確認失敗**（`AgentUsageTests`）。
- [ ] **Step 3：實作**。`refresh` 的背景讀取一併算 `connection.state(hasUsageData: 讀到 Claude 用量)`。`render`：Claude 有勾選且沒有 Claude 用量時，依狀態放「啟用用量」按鈕（`.notConnected` 且沒按過「不要」）或 `5h —  7d —` 佔位段（`.connected(hasData: false)`）；`.claudeMissing`、`.ownStatusLine` 沒資料時維持現狀（不顯示）。按鈕動作呼叫 `prompt(connection)` 後 `refresh()`；回傳 `.declined` 時由 View 設定 `isClaudePromptDismissed = true`。整段隱藏的條件改成「沒有任何區段」。佔位段的寬度與字型沿用現有 `segment(for:now:)` 的寫法。
- [ ] **Step 4：跑測試確認通過**：`AgentUsageTests` 0 失敗。
- [ ] **Step 5：commit**（取得使用者同意後）

  ```bash
  git add UI/ClaudeUsageConnectionPrompt.swift UI/AgentUsageStatusView.swift Tests/SplexTests/AgentUsageTests.swift
  git commit -m "Feat(Views): Offer to connect Claude usage from the status bar"
  ```

### Task 6: 設定頁的狀態說明與按鈕

**Files：**
- Modify: `UI/SettingsWindowController.swift`（第 66–67 行說明、`reloadUsageEmptyNote`）
- Test: `Tests/SplexTests/AgentUsageTests.swift`（`testSettingsExplainsProviderWithoutData` 更新，加新測試）

**Interfaces：**
- Consumes：Task 3 `ClaudeUsageConnection`；Task 5 `ClaudeUsageConnectionPrompt.run`、`Outcome`。
- Produces：`SettingsWindowController.init` 新增參數 `claudeConnection: ClaudeUsageConnection = .standard`、`claudePrompt: @escaping (ClaudeUsageConnection) -> ClaudeUsageConnectionPrompt.Outcome = { ClaudeUsageConnectionPrompt.run(connection: $0) }`（放在 `usageReader` 之後）。

- 文案（spec 第 4 節設定頁欄）：
  - 固定說明改為「顯示 5 小時與每週用量。Claude Code 用量由 Splex 接上的 statusline 提供；Codex 讀 ~/.codex/sessions 的紀錄。」
  - Claude 那一行依狀態：`.claudeMissing`「沒有偵測到 Claude Code」；`.notConnected`「還沒接上 Claude Code，按右邊的按鈕讓 Splex 設定 statusline」＋按鈕「接上 Claude Code」；`.connected(hasData: false)` 狀態 3 的 tooltip 字串＋按鈕「中斷連接」；`.connected(hasData: true)`「已接上」＋按鈕「中斷連接」；`.overridden`「statusline 已被改掉，用量不會再更新」＋按鈕「重新接上」；`.ownStatusLine`「目前由你自己的 statusline 提供」＋按鈕「接上 Claude Code」。
  - 只有勾選 Claude Code 時顯示這一行與按鈕。Codex 讀不到時的說明維持原樣。

- [ ] **Step 1：寫失敗的測試**
  - 更新 `testSettingsExplainsProviderWithoutData`：`claudeConnection` 用 `.notConnected` 的假 HOME → 可見文字含「還沒接上 Claude Code」，不再含「需要 statusline 寫出」。
  - `testSettingsShowsConnectionStates`：依序布置 `.claudeMissing`、`.connected(hasData: true)`、`.overridden`、`.ownStatusLine`，每次 `showWindow` 後檢查對應文字與按鈕標題。
  - `testSettingsConnectAndDisconnect`：`.notConnected` 狀態按「接上 Claude Code」（`claudePrompt` 注入成 `run(present: 回第一個按鈕)`）→ 文字變成狀態 3、按鈕變「中斷連接」；按「中斷連接」→ `settings.json` 沒有 `statusLine`、按鈕回到「接上 Claude Code」。中斷連接不跳確認視窗；失敗時用 `ClaudeUsageConnectionError.message` 跳錯誤視窗（這個測試不涵蓋）。
- [ ] **Step 2：跑測試確認失敗**（`AgentUsageTests`）。
- [ ] **Step 3：實作**。把 Claude 那一行從 `usageEmptyNote` 拆出來，成為「說明文字＋按鈕」的水平 stack，放在 `usageNote` 下一列，用 `NSGridRow.isHidden` 控制；Codex 的說明留在 `usageEmptyNote`。`showWindow`、勾選改變、按完按鈕後都重新計算。
- [ ] **Step 4：跑測試確認通過**：`AgentUsageTests` 0 失敗。
- [ ] **Step 5：commit**（取得使用者同意後）

  ```bash
  git add UI/SettingsWindowController.swift Tests/SplexTests/AgentUsageTests.swift
  git commit -m "Feat(Views): Manage the Claude usage connection in settings"
  ```

### Task 7: 啟動時修復腳本、文案與文件

**Files：**
- Modify: `App/AppDelegate.swift`（`applicationDidFinishLaunching` 裡在背景呼叫 `ClaudeUsageConnection.standard.repairScriptIfNeeded()`）
- Modify: `UI/StatusLegendWindowController.swift:126`、`Tests/SplexTests/StatusLegendTests.swift:27`
- Modify: `Workspace/AgentUsage.swift` 開頭註解、`UI/AgentUsageStatusView.swift` 的 `staleInterval` 註解
- Modify: `README.md`、`DESIGN.md`（第 281 行附近）

**Interfaces：** Consumes Task 3 `repairScriptIfNeeded()`。

- [ ] **Step 1：改測試**：`StatusLegendTests` 第 27 行的期待改成說明面板含「設定裡接上 Claude Code」。跑 `StatusLegendTests` 確認失敗。
- [ ] **Step 2：改文案**：說明面板那列改為 `dataRow("5h 34%", "AI 用量；Claude 要先在狀態列或設定裡接上 Claude Code")`。`AgentUsage.swift` 開頭改寫 Claude 的資料來源：由 Splex 接上的 statusline 轉接腳本經 `splex usage record-claude` 寫入，或使用者自己的 statusline 寫入。`staleInterval` 註解改成「statusline 在 claude 回應時更新」。
- [ ] **Step 3：`AppDelegate`**：`Task.detached(priority: .utility) { ClaudeUsageConnection.standard.repairScriptIfNeeded() }`。
- [ ] **Step 4：文件**：`README.md` 的功能說明加一節「Claude 用量」：怎麼接上、會改哪四個檔案、怎麼中斷連接、第 11 節的限制。`DESIGN.md` 第 281 行附近的用量提示改成第 4 節的設定頁說明；**改 DESIGN.md 前先 SendMessage 問 `splex-6b`**，對方正在改同一個檔案時等它 commit 後再改。
- [ ] **Step 5：跑 `StatusLegendTests`、`AgentUsageTests` 確認通過**。
- [ ] **Step 6：commit**（取得使用者同意後）

  ```bash
  git add App/AppDelegate.swift UI/StatusLegendWindowController.swift Tests/SplexTests/StatusLegendTests.swift \
    Workspace/AgentUsage.swift UI/AgentUsageStatusView.swift README.md DESIGN.md
  git commit -m "Docs: Explain connecting Claude usage"
  ```

### Task 8: 全套測試與實機驗收

- [ ] **Step 1：全套測試**（先通知 `splex-6b`）：README 的 `xcodebuild … test` 指令，預期 0 失敗。失敗的測試若與本計畫無關，記下名稱回報，不要順手修。
- [ ] **Step 2：`./Scripts/dev.sh run` 啟動 Debug 版**，請使用者照 spec 第 12 節「實機驗收」兩項操作：
  1. 備份 `~/.claude/settings.json` 後拿掉 `statusLine` → 狀態列出現「啟用用量」→ 確認 → 開 claude 問一句 → 出現數字。
  2. 還原備份（有自訂 statusline）→ 設定頁「接上 Claude Code」→ claude 狀態列外觀不變 → 「中斷連接」→ `diff` 備份與現在的 `statusLine` 相同。
- [ ] **Step 3：回報結果**：測試數字、驗收結果，以及第 11 節以外新發現的限制。
