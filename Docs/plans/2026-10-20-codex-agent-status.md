# Codex Agent 狀態 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 讓跑 Codex 的窗格也有 Agent 狀態：標題列 `●N`、Inspector 的 RUN／IDLE、子代理清單與「回答完成」提示，資料只讀 Codex 自己寫的檔案。

**Architecture:** 新增 `CodexActivityReader`（actor），用窗格前景程序的啟動時間與目錄，在 `~/.codex/state_N.sqlite` 找出它的對話（thread），再用 `TranscriptFollower` 逐次讀對話紀錄（rollout JSONL），組成既有的 `AgentActivity`。`AgentMonitor` 同時監看 Claude Code 與 Codex 窗格；`AgentSectionView` 的標頭改成依 CLI 顯示名稱。Codex 的紀錄裡沒有「等授權」事件，所以不做 WAIT，繼續靠 Codex 自己送的終端機通知（OSC 9）。

**Tech Stack:** Swift、AppKit、XCTest、SQLite3（唯讀）。

**Spec:** 本文件第 0 節（2026-10-20 與使用者討論的 Codex 可行性結論）。

## 0. 範圍

| 功能 | 資料來源（codex-cli 0.163.0 實測） | 這份計畫 |
|---|---|---|
| RUN／IDLE | rollout 的 `event_msg` `task_started`／`task_complete`，最後一個是哪個就是哪個狀態 | 做 |
| 回答完成與預覽 | `task_complete.payload.last_agent_message` | 做（沿用 busy → idle 規則） |
| 子代理清單 | `thread_spawn_edges`（parent → child）加上 `threads.agent_nickname`／`agent_role`／`rollout_path`；完成與否看子代理自己的 rollout 有沒有 `task_complete`（edge 的 `status` 一律是 `open`，不可靠） | 做（只有 RUN／DONE，沒有失敗訊號） |
| 子代理目前動作 | 子代理 rollout 最後一個 `response_item` 的 `function_call`／`custom_tool_call` 的 `name` | 做 |
| WAIT | rollout 沒有任何授權事件 | 不做，維持 Codex 自己的 OSC 9 通知 |
| 窗格 → 對話 | 沒有以 pid 命名的狀態檔；用「同目錄、程序啟動後有更新、不是 exec 或子代理」的 thread，只有一筆時才算對上 | 做；有好幾筆時顯示讀不到，不猜 |

## Global Constraints

- 前置條件：方案 B（Inspector 分組卡片，commit 175c9e3）已完成；Task 1 開始前工作目錄乾淨。
- 分支：執行前詢問使用者（依使用者規則不自動開分支）。
- 只讀 `~/.codex`：SQLite 一律 `SQLITE_OPEN_READONLY`，不改 `config.toml`，不送任何東西給 Codex。
- `Workspace/` 不 import AppKit；讀不到、格式不符、資料庫被鎖住一律當作沒有資訊，不丟錯、不當機。
- Codex 內部格式（codex-cli 0.163.0）：
  - 資料庫：`~/.codex/state_N.sqlite`，取 N 最大的；表 `threads`（`id`、`cwd`、`source`、`thread_source`、`archived`、`created_at_ms`、`updated_at_ms`、`updated_at`、`rollout_path`、`agent_nickname`、`agent_role`）與 `thread_spawn_edges`（`parent_thread_id`、`child_thread_id`、`status`）。
  - rollout 每行：頂層 `timestamp`（ISO 8601 含小數秒）、`type`、`payload`；`payload.type` 用到 `task_started`、`task_complete`（`last_agent_message`）、`function_call`／`custom_tool_call`（`name`）。
- 對應窗格的條件沿用 `AgentConversationLocator` 的 Codex 查詢：`cwd` 相同、`archived = 0`、`COALESCE(updated_at_ms, updated_at * 1000) >= 程序啟動時間 − 2 秒`、`source <> 'exec'`、`source NOT LIKE '{%'`、`COALESCE(thread_source, '') <> 'subagent'`。
- 子代理名稱：`<agent_nickname>（<agent_role>）`；沒有 role 時只有 nickname；都沒有時是「子代理」。
- 狀態、預覽、提醒規則與 Claude Code 相同：`AgentActivity.preview`、`alerts(after:)`、`AgentMonitor` 的第一次看到不提醒、正在看的窗格不提醒；Codex 的 `AgentActivity.status` 只會是 `.busy`、`.idle` 或 nil。
- UI 文字：卡片標題列沿用方案 B（AI icon＋清理後的窗格標題，不寫 CLI 名稱）；不是 AI CLI 的窗格寫「這個窗格沒有執行 Claude Code 或 Codex。」；讀不到時寫「讀不到 <displayName> 的狀態。」。
- 測試指令（`$TEST`）：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' -test-timeouts-enabled YES -maximum-test-execution-time-allowance 120 test`，單一類別加 `-only-testing:SplexTests/<類別>`。已知與本計畫無關的失敗：`GitHistoryViewTests.testLogColumnCollapsesAndRestores`（計畫前就有）、`GhosttyColorSchemeTests.testConditionalThemeFollowsSplexAppearance`（偶發）。
- commit 格式：`Type(Scope): Subject`，內文為編號英文句子，最後一行 `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`。

## Review Focus

1. 同一個目錄開兩個 Codex → 兩個窗格都顯示「讀不到 Codex 的狀態」，不會顯示別人的 RUN 或回答（Task 2 `testSeveralCandidateThreadsMatchNothing`）。
2. `codex resume` 接回舊對話：thread 建立早於程序啟動、但啟動後有更新 → 仍然對得上（Task 2 `testResumedThreadUpdatedAfterStartMatches`）。
3. Codex 升級後資料庫變成 `state_6.sqlite` 或欄位改名 → 用最新的檔案；查詢失敗時讀不到、不當機（Task 2 `testNewestDatabaseAndBrokenSchema`）。
4. 一輪回答中途被中斷（沒有 `task_complete`，接著就是下一個 `task_started`）→ 狀態依最後一個事件，不會卡在上一輪（Task 1 `testInterruptedTurnFollowsLatestEvent`）。
5. Codex 窗格同時收到自己的 OSC 9 通知與 Splex 的「回答完成」→ 只跳一次系統通知（Task 3 `testCodexNotificationAndAnsweredMergeIntoOne`）。

---

### Task 0: 實測終端機裡的 Codex（使用者操作，不留程式碼）

這台機器最近的 Codex 對話都來自 VS Code 與 `codex exec`，還沒看過終端機互動版寫出的資料。這一步確認上面的格式假設；結果寫進 ledger，和假設不同時先回報使用者再調整計畫。

- [ ] **Step 1:** 在 Splex Debug 版窗格執行 `codex`，問一個需要幾秒才答完的問題。回答途中由 agent 執行：
  `sqlite3 -readonly ~/.codex/state_5.sqlite "select id, source, thread_source, cwd, rollout_path from threads order by updated_at_ms desc limit 1;"`
  Expected：有一筆新的 thread，`cwd` 是窗格目錄，`source` 不是 `exec`；`rollout_path` 檔案存在，而且在回答結束前就已經有 `task_started`（確認是即時寫入）。
- [ ] **Step 2:** 回答結束後檢查 rollout 最後幾行。Expected：有 `task_complete`，`last_agent_message` 是回答內容。
- [ ] **Step 3:** 請 Codex 派一個子代理。Expected：`thread_spawn_edges` 多一筆 parent 是這個 thread 的紀錄，子代理 thread 有 `agent_nickname` 與 `rollout_path`，子代理做完時它的 rollout 有 `task_complete`。
- [ ] **Step 4:** 請 Codex 執行一個需要授權的指令。Expected：rollout 沒有授權相關事件；記下 Splex 有沒有因為 Codex 的 OSC 9 通知出現提示（使用者看畫面）。

---

**Task 0 結果（2026-10-20，codex-cli 0.163.0 終端機版，使用者實測）：**

| 項目 | 結果 |
|---|---|
| 對話何時建立 | 送出第一則訊息時才寫進 `threads`（`created_at_ms` 沿用開啟時間）；送出前 Splex 顯示「讀不到 Codex 的狀態」 |
| `cwd` | 窗格目錄（不是背景 app-server daemon 的目錄） |
| `source` | **`vscode`**（終端機版也是；只有 rollout `session_meta.originator` 是 `codex-tui`）→ 不能收緊成 `source = 'cli'` |
| 即時寫入 | 是：送出即寫 `task_started` 並更新 `updated_at_ms`，答完才寫 `task_complete` |
| 子代理 | `thread_spawn_edges` 即時多一筆（`status = open`）；子代理 `source` 是 `{"subagent":…}` JSON、`thread_source = subagent`、有 `agent_nickname`／`agent_role`；自己的 rollout 有 `task_started`／`task_complete`（開頭的 `session_meta`、`task_started` 會重複寫兩次，不影響） |
| 工具名稱 | 終端機版多為 `exec` |
| 前景程序 | npm 安裝的是 node 包裝層，程序群組 leader 是 node，啟動時間與目錄和原生 codex 相同 |
| 等授權 | 沒觸發到：`approval_mode = on-request`、沙箱可寫專案與 `/tmp`、網路受限，但 `rm /tmp/…` 在範圍內、`curl` 直接在沙箱失敗，模型都沒有申請權限；rollout 也沒有任何授權請求事件 |

### Task 1: CodexRollout（解析單一 rollout）

**Files:**
- Create: `Workspace/CodexRollout.swift`
- Create: `Tests/SplexTests/CodexHomeFixture.swift`（Task 2、3 共用）
- Test: `Tests/SplexTests/CodexRolloutTests.swift`

**Interfaces:**
- Consumes: `TranscriptFollower`、`AgentActivity.preview(_:)`
- Produces:
  ```swift
  /// 一份 Codex rollout 累積下來的內容；每次 `readNewLines()` 只讀新增的行。
  struct CodexRollout: Sendable {
      init(url: URL)
      mutating func readNewLines()
      private(set) var status: AgentActivity.Status?      // 最後一個 task_started → .busy，task_complete → .idle；都沒有時 nil
      private(set) var statusChangedAt: Date?             // 那個事件的頂層 timestamp
      private(set) var lastAnswer: String?                // 最後一個 task_complete 的 last_agent_message 預覽
      private(set) var activity: String?                  // 最後一個 function_call／custom_tool_call 的 name
      private(set) var startedAt: Date?                   // 第一行的 timestamp
      private(set) var lastActivityAt: Date?              // 最後一行的 timestamp
      var isFinished: Bool { status == .idle }            // 子代理用：做完一輪就算完成
  }
  ```
- `CodexHomeFixture`（建立暫存家目錄）：
  ```swift
  struct CodexHomeFixture {
      let home: URL
      init(databaseVersion: Int = 5) throws                  // 建立 .codex/state_N.sqlite 與兩個表（欄位見 Global Constraints）
      func addThread(id: String, cwd: String, source: String = "cli", threadSource: String? = "user",
                     createdAt: Date, updatedAt: Date, nickname: String? = nil, role: String? = nil) throws -> URL  // 回傳 rollout 路徑
      func addSpawnEdge(parent: String, child: String) throws
      func appendRollout(_ url: URL, _ lines: [String]) throws
      func remove()
      static func taskStarted(at: String) -> String
      static func taskComplete(at: String, lastMessage: String?) -> String
      static func toolCall(_ name: String, at: String) -> String  // response_item function_call
  }
  ```
  建立資料庫沿用 `AgentConversationLocatorTests` 建 `state_N.sqlite` 的做法。

- [ ] **Step 1: 寫失敗的測試**

```swift
func testStatusFollowsTaskEvents() {
    // started 10:00:00 → busy、statusChangedAt 10:00:00；再 append complete 10:00:05 "好了" → idle、10:00:05、lastAnswer "好了"
}
func testInterruptedTurnFollowsLatestEvent() {
    // started 10:00:00、started 10:00:10（沒有 complete）→ busy、statusChangedAt 10:00:10
}
func testActivityAndTimesFromToolCalls() {
    // started 10:00:00、toolCall("exec_command", 10:00:03) → activity "exec_command"、startedAt 10:00:00、lastActivityAt 10:00:03
}
func testEmptyOrBrokenLinesMeanNoInformation() {
    // 空檔 → status nil；"{broken" 夾在中間 → 其他行照常解析
}
```

- [ ] **Step 2: 跑測試確認失敗** Run: `$TEST -only-testing:SplexTests/CodexRolloutTests`。Expected：編譯失敗，找不到 `CodexRollout`。
- [ ] **Step 3: 實作 `CodexRollout`**（JSON 解析沿用 `ClaudeActivityReader` 的 `JSONSerialization` 與 `Date.ISO8601FormatStyle` 寫法）。
- [ ] **Step 4: 跑測試確認通過** Expected：4 個測試通過。
- [ ] **Step 5: Commit** `Feat(Function): Read Codex rollouts for turn status and last answer`

---

### Task 2: CodexActivityReader（窗格 → 對話 → AgentActivity）

**Files:**
- Create: `Workspace/CodexStateDatabase.swift`（從 `AgentConversationLocator.swift` 搬出 `codexStateDatabase()` 與 `SQLiteReader`，兩邊共用）
- Modify: `Workspace/AgentConversationLocator.swift`（改用 `CodexStateDatabase`，行為不變）
- Create: `Workspace/CodexActivityReader.swift`
- Test: `Tests/SplexTests/CodexActivityReaderTests.swift`；`Tests/SplexTests/AgentConversationLocatorTests.swift` 不改、要照樣通過

**Interfaces:**
- Consumes: `CodexRollout`（Task 1）、`AgentProcess`（`startedAt`、`workingDirectory`）
- Produces:
  ```swift
  /// `~/.codex/state_N.sqlite` 的唯讀查詢。
  struct CodexStateDatabase: Sendable {
      init(home: URL)
      /// 同目錄、程序啟動後有更新、不是 exec 或子代理的 thread（rollout 檔案存在的才算）。
      func candidateThreads(for process: AgentProcess) -> [CodexThread]
      func childThreads(of parentID: String) -> [CodexThread]
  }
  struct CodexThread: Equatable, Sendable { let id: String; let rolloutPath: String; let nickname: String?; let role: String? }

  actor CodexActivityReader {
      init(home: URL = FileManager.default.homeDirectoryForCurrentUser)
      /// 候選 thread 剛好一筆時才回傳；沒有或好幾筆時不放進結果。這一輪沒問到的 pid 從快取移除。
      func activities(for processes: [AgentProcess]) -> [Int32: AgentActivity]
  }
  ```
- `AgentActivity` 內容：`sessionId` = thread id；`status`／`statusChangedAt`／`lastAnswer` 來自主 thread 的 `CodexRollout`；`subagents` 來自 `childThreads(of:)`，每個子代理 `state` = `isFinished ? .completed : .running`，`name` 依 Global Constraints，`activity` 沒有時是「思考中」。

- [ ] **Step 1: 寫失敗的測試**

```swift
func testSingleCandidateThreadBecomesActivity()        // 一個 thread、rollout 有 started → busy、sessionId 是 thread id
func testSeveralCandidateThreadsMatchNothing()          // 同目錄兩個 thread 都在啟動後更新 → 結果沒有這個 pid
func testResumedThreadUpdatedAfterStartMatches()        // createdAt 早於程序啟動、updatedAt 晚於 → 對得上
func testExecAndSubagentThreadsAreIgnored()             // source "exec"、thread_source "subagent" 的不算候選
func testSubagentsFromSpawnEdges()                      // 兩個 child：一個 rollout 有 complete → [.running, .completed]；名稱「Rawls（explorer）」
func testNewestDatabaseAndBrokenSchema()                // 同時有 state_5、state_6 → 讀 state_6；state_6 缺 threads 表 → 結果為空、不當機
```

- [ ] **Step 2: 跑測試確認失敗** Run: `$TEST -only-testing:SplexTests/CodexActivityReaderTests`。Expected：編譯失敗。
- [ ] **Step 3: 實作** 先搬 `CodexStateDatabase` 並跑 `AgentConversationLocatorTests` 確認不變，再寫 `CodexActivityReader`（快取：thread id → `CodexRollout`，子代理同樣快取）。
- [ ] **Step 4: 跑測試確認通過** Run: `$TEST -only-testing:SplexTests/CodexActivityReaderTests -only-testing:SplexTests/AgentConversationLocatorTests`。Expected：全部通過。
- [ ] **Step 5: Commit** `Feat(Function): Match Codex panes to their threads and read their activity`

---

### Task 3: AgentMonitor 監看 Codex 窗格

**Files:**
- Modify: `Workspace/AgentMonitor.swift`（`init` 加 `codexReader: CodexActivityReader = CodexActivityReader()`；`Target` 帶 `agent`；Codex 窗格用 `AgentProcess.inspect(pid:)` 取啟動時間與目錄）
- Modify: `UI/MainWindowController.swift`（傳入 `codexReader`）、`UI/WorkspaceContentViewController.swift:502`（`.codex` 也顯示標題列計數）
- Test: `Tests/SplexTests/AgentMonitorTests.swift`

**Interfaces:**
- Consumes: `CodexActivityReader.activities(for:)`（Task 2）
- Produces: `AgentMonitor.badge(for:)`、`activity(for:)` 對 Codex 窗格也有值；測試可注入 `inspectProcess: (Int32) -> AgentProcess?`（預設 `AgentProcess.inspect`），因為假終端機的 pid 不是真的程序。

- [ ] **Step 1: 寫失敗的測試**

```swift
func testCodexPaneShowsRunningSubagentsBadge()          // Codex 窗格、主 thread busy、一個 child 沒完成 → badge AgentBadge(running: 1, isWaitingForUser: false)
func testCodexAnsweredRaisedWhenTurnCompletes()         // busy → 下一輪 append task_complete "好了" → 提示「回答完成：好了」
func testCodexNotificationAndAnsweredMergeIntoOne()     // 先 simulateAttention(.notification(title: "Codex", body: "好了"))，再讀到 task_complete → onAttentionRaised 只呼叫 1 次
func testAmbiguousCodexPaneHasNoActivity()              // 同目錄兩個候選 thread → activity(for:) 為 nil、沒有 badge
```

- [ ] **Step 2: 跑測試確認失敗** Expected：編譯失敗（沒有 `codexReader`／`inspectProcess`）。
- [ ] **Step 3: 實作**
- [ ] **Step 4: 跑測試確認通過** Run: `$TEST -only-testing:SplexTests/AgentMonitorTests -only-testing:SplexTests/MainWindowLayoutTests`。
- [ ] **Step 5: Commit** `Feat(Function): Show badges and answered alerts for Codex panes`

---

### Task 4: Inspector 顯示 Codex（配合方案 B 分組卡片）

方案 B（commit 175c9e3）之後，作用中窗格卡片的標題列已經用 `PaneContext.codingAgent` 的圖示與清理後的窗格標題，不再寫「CLAUDE CODE」，所以 Codex 窗格會自動顯示 Codex 圖示。這個 Task 只處理空白狀態文字與 Inspector 的窗格判斷。

**Files:**
- Modify: `UI/AgentSectionView.swift`（`Content.notClaude` 改名 `.notAgent`；`.noActivity` 的文字依 `PaneContext.codingAgent` 顯示）
- Modify: `UI/InspectorViewController.swift:192`（`codingAgent == .claude` 改成 `.claude` 或 `.codex`）
- Test: `Tests/SplexTests/AgentSectionViewTests.swift`

**Interfaces:**
- Consumes: `AgentMonitor.activity(for:)`（Task 3）、方案 B 的 `AgentSectionView.PaneContext(tabNumber:title:codingAgent:)`
- Produces: `AgentSectionView.Content` 為 `.notAgent`、`.noActivity`、`.activity(AgentActivity)`（`.noActivity` 不帶參數，CLI 名稱從 `PaneContext` 取）

**固定文字:**
- `.notAgent`：「這個窗格沒有執行 Claude Code 或 Codex。」
- `.noActivity`：「讀不到 <CodingAgent.displayName> 的狀態。」（Claude Code／Codex）

- [ ] **Step 1: 寫失敗的測試**

```swift
func testCodexPaneCardUsesCodexWording() {
    // PaneContext(codingAgent: .codex) + .noActivity → 「讀不到 Codex 的狀態。」
    // PaneContext(codingAgent: .claude) + .noActivity → 「讀不到 Claude Code 的狀態。」
    // .notAgent → 「這個窗格沒有執行 Claude Code 或 Codex。」
}
func testInspectorShowsCodexPaneActivity() {
    // 作用中窗格 codingAgent = .codex、agentActivity 閉包回傳 busy 加一個 running 子代理
    // → 卡片含「1 執行中/1」，不是「這個窗格沒有執行…」
}
```
既有測試裡的 `.notClaude` 改成 `.notAgent`、空白文字改成新字串，其餘斷言不變。

- [ ] **Step 2: 跑測試確認失敗** Expected：編譯失敗（沒有 `.notAgent`）。
- [ ] **Step 3: 實作**
- [ ] **Step 4: 跑測試確認通過**，再跑完整測試。Expected：只有 Global Constraints 列的已知失敗。
- [ ] **Step 5: 離屏截圖**（`Tests/SplexTests/ZZ*Temp.swift`，Codex 窗格卡片深淺色各一張，看完刪掉）
- [ ] **Step 6: Commit** `Feat(Views): Show Codex activity in the Inspector`

---

### Task 5: 文件與實機驗證

**Files:** `Docs/ROADMAP.md`（Agent 狀態那一行補上 Codex：RUN／IDLE、子代理、回答完成；WAIT 靠 Codex 自己的通知）

- [ ] **Step 1:** 更新 ROADMAP，commit `Docs(Project): Note Codex support in agent status`
- [ ] **Step 2（使用者操作）:** 重建 Debug 版（從穩定版 Splex 執行 `./Scripts/dev.sh run Debug`），在窗格執行 `codex`：
  - 問問題時作用中窗格卡片是 Codex 圖示加 `RUN`，答完變 `IDLE`；切到別的窗格時出現一次「回答完成：…」。
  - 請它派子代理：標題列 `●N`，SUBAGENTS 先 RUN 再 DONE。
  - 同一個目錄再開第二個 `codex`：兩個窗格都顯示「讀不到 Codex 的狀態。」。
- [ ] **Step 3:** 更新記憶（Codex 狀態訊號與限制）。
