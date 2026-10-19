# Agent 狀態改用 Claude Code 內建訊號 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 拿掉 Splex 對 agent-supervisor mod 與 `~/.claude/settings.json` Stop hook 的依賴，改讀 Claude Code 自己寫的檔案，保留「哪個 agent 在等我」的核心功能。

**Architecture:** Workspace 層新增 `ClaudeActivityReader`（actor），用窗格前景 pid 讀 `~/.claude/sessions/<pid>.json` 的狀態，用 `TranscriptFollower` 逐次讀對話紀錄與子代理紀錄，組成 `AgentActivity`。`AgentMonitor` 取代 `SupervisorMonitor`，每 2 秒替所有 Claude 窗格產生標題列計數與「需要注意」提示；Inspector 不再自己讀檔，改向 `AgentMonitor` 取作用中窗格的 `AgentActivity`。先寫好新的讀取器、在同一個 commit 換掉舊的接線，最後才刪舊檔與 Stop hook，中間不斷功能。

**Tech Stack:** Swift、AppKit、XCTest、Swift Concurrency（actor）。

**Spec:** 本文件第 0 節（保留／移除清單，2026-10-19 與使用者確認）。

## 0. 保留／移除清單

| # | 保留（資料改讀內建檔案） | 負責的 Task |
|---|---|---|
| K1 | 窗格標題列 `●N`（執行中子代理數）與 `WAIT` | 5 |
| K2 | 需要注意：主對話在等你（WAIT）、子代理失敗（FAIL）、不再等待時撤回 | 5 |
| K3 | 每 2 秒監看所有 Claude 窗格、第一次看到不提醒、正在看的窗格不提醒 | 5 |
| K4 | Inspector 標頭：RUN／IDLE／WAIT ＋ 閒置時間 | 6 |
| K5 | Inspector 子代理清單（狀態、名稱、目前動作、經過時間） | 4、6 |
| K6 | Inspector EVENTS（開始、完成、失敗、停止） | 4、6 |
| K7 | Inspector 名冊與區塊各自捲動（`VerticalScrollView`） | 6（不改，只換型別名稱） |
| — | 回答完成通知改用 `status` busy → idle（取代 Stop hook） | 5 |

| # | 移除 | 負責的 Task |
|---|---|---|
| R1～R4 | Inspector 的 TASKS／進度條、ATTENTION、SUGGESTED ACTION、子代理 BLOCK 與推測 `?` | 6 |
| R5 | 標題列 `!N` | 5 |
| R6 | 「需要 agent-supervisor mod」提示 | 6 |
| R7 | `SupervisorSnapshot`／`SupervisorSnapshotStore`／`SupervisorMonitor` 與目錄比對 | 5、6 |
| R8 | `~/.claude/settings.json` 的 Stop hook 與 `~/.claude/hooks/splex-notify.py` | 8 |

不動：agent-supervisor mod 本身、`AgentConversationLocator`、`TerminalSession.foregroundProcessID`、任務一條龍、終端機 OSC 9／777 通知處理。

## Global Constraints

- 前置條件：開始 Task 2 前，工作目錄裡其他未 commit 的改動（Inspector 捲動、Session Restore）要先由使用者決定 commit 或保留；Task 5、6 會改到相同檔案。
- 分支：依使用者規則不自動開分支，執行前先問要在 `main` 還是新分支。
- `Workspace/` 不 import AppKit；相依方向 `UI → Workspace`。
- 只讀 `~/.claude/` 底下的檔案，絕不寫入；不需要 mod、hook 或任何設定變更。
- 只監看 `codingAgent == .claude` 且 `foregroundProcessID != nil` 的窗格；Codex、Copilot 不在範圍內。
- 讀不到、JSON 壞掉、欄位缺少一律當作「沒有資訊」，不丟錯、不當機。
- Claude Code 內部格式（2.1.303 實測）：
  - `~/.claude/sessions/<pid>.json`：`sessionId`、`status`（`busy`／`idle`／`waiting`）、`waitingFor`、`statusUpdatedAt`（毫秒）。
  - 主對話紀錄：`~/.claude/projects/<資料夾>/<sessionId>.jsonl`，資料夾用掃描 `projects/*/<sessionId>.jsonl` 找到。
  - 子代理：`~/.claude/projects/<資料夾>/<sessionId>/subagents/agent-<id>.meta.json`（`description`、`agentType`、`toolUseId`、`finished`）與 `agent-<id>.jsonl`。
  - 背景子代理結束：主對話紀錄某一行含 `<task-notification>`，內有 `<tool-use-id>…</tool-use-id>`、`<status>completed|failed|killed</status>`、`<summary>…</summary>`（用 regex 讀整行原文）。
  - 每一行都有 ISO 8601 `timestamp`（含小數秒）。
- 常數：`AgentMonitor.refreshInterval = 2`、`WorkspaceManager.attentionMergeWindow = 5`、`AgentActivity.answerPreviewLength = 200`、`AgentSectionView.maximumEvents = 3`。
- 回答預覽規則同 `splex-notify.py`：連續空白（含換行）合併成一個空格、去掉控制字元、去頭尾空白，超過 200 字截斷加「…」。
- 提醒規則沿用：第一次對應到不提醒、正在看的窗格不提醒、不再等待時撤回 WAIT、看過的失敗不再冒出。
- 命名：`AgentActivity`、`AgentBadge`、`AgentAlert`、`AgentMonitor`、`ClaudeActivityReader`、`TranscriptFollower`、`AgentBadgeView`、`AgentSectionView`。UI 標題 `AGENTS`／`SUBAGENTS`／`EVENTS`；狀態字 `RUN`／`IDLE`／`WAIT`／`DONE`／`FAIL`／`STOP`。
- 註解與 UI 文字用繁體中文（台灣用語）。
- 測試指令（以下簡稱 `$TEST`）：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' -test-timeouts-enabled YES -maximum-test-execution-time-allowance 120 test`，單一類別加 `-only-testing:SplexTests/<類別>`。
- 新檔放進既有資料夾即可（synchronized folder，不改 `project.pbxproj`）；改名用 `git mv` 保留歷史。
- commit 格式：`Type(Scope): Subject`，內文為編號英文句子，最後一行 `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`。

## Review Focus

1. Claude Code 升級後登記檔沒有 `status` 或不是合法 JSON → 標頭沒有狀態字、不顯示 WAIT、App 不當機（Task 3 `testMissingOrMalformedRegistration`）。
2. Claude 自己送的終端機通知（OSC 777）和新的 WAIT／回答完成在幾秒內先後到 → 只跳一次系統通知（Task 5 `testSecondAlertWithinMergeWindowDoesNotNotifyAgain`）。
3. Claude 結束、登記檔被刪掉 → 標題列計數消失、WAIT 提示撤回（Task 5 `testRegistrationRemovedClearsBadgeAndWaiting`）。
4. 對話紀錄中間有一行壞掉、或最後一行還沒寫完 → 其他行照常解析，沒寫完的那行留到下一輪（Task 2 `testReturnsOnlyAppendedCompleteLines`、Task 3 `testSkipsMalformedTranscriptLines`）。
5. 子代理剛開始、紀錄還是空的 → 顯示 RUN 與「思考中」，不是消失或 DONE（Task 4 `testSubagentWithoutToolUseShowsThinking`）。

---

### Task 1: 先 commit 今天的比對修正（留紀錄）

**Files:**
- Commit: `Workspace/SupervisorSnapshot.swift`、`Workspace/SupervisorMonitor.swift`、`Tests/SplexTests/SupervisorSnapshotTests.swift`、`Tests/SplexTests/SupervisorMonitorTests.swift`

- [ ] **Step 1: 確認這 4 個檔案只有今天的修正**

Run: `git diff --stat -- Workspace/SupervisorSnapshot.swift Workspace/SupervisorMonitor.swift Tests/SplexTests/SupervisorSnapshotTests.swift Tests/SplexTests/SupervisorMonitorTests.swift`
Expected：只有這 4 個檔案，內容是 `assign`、`snapshots(keeping:)`、`SupervisorPane` 與 6 個新測試。

- [ ] **Step 2: 跑測試**

Run: `$TEST -only-testing:SplexTests/SupervisorSnapshotTests -only-testing:SplexTests/SupervisorMonitorTests`
Expected：`** TEST SUCCEEDED **`，19 個測試。

- [ ] **Step 3: Commit**

```bash
git add Workspace/SupervisorSnapshot.swift Workspace/SupervisorMonitor.swift Tests/SplexTests/SupervisorSnapshotTests.swift Tests/SplexTests/SupervisorMonitorTests.swift
git commit -m "Fix(Function): Stop panes from borrowing another Claude's supervisor snapshot" # 內文照 Global Constraints
```

驗證：`git show --stat HEAD` 只列出這 4 個檔案。

---

### Task 2: TranscriptFollower（逐次讀取變長的 JSONL）

**Files:**
- Create: `Workspace/TranscriptFollower.swift`
- Test: `Tests/SplexTests/TranscriptFollowerTests.swift`

**Interfaces:**
- Produces:
  ```swift
  /// 逐次讀取持續變長的 JSONL 檔，只回傳上次之後新增的完整行。
  struct TranscriptFollower: Sendable {
      init(url: URL)
      /// 檔案變短（被重寫）時從頭讀；最後一行沒有換行時留到下次。讀不到時回傳空陣列。
      mutating func newLines() -> [Data]
  }
  ```

- [ ] **Step 1: 寫失敗的測試**

```swift
func testReturnsOnlyAppendedCompleteLines() throws {
    try write("a\nb\n")
    var follower = TranscriptFollower(url: file)
    XCTAssertEqual(follower.newLines().map(text), ["a", "b"])
    try append("c")
    XCTAssertEqual(follower.newLines(), [], "沒有換行的最後一行留到下次")
    try append("\nd\n")
    XCTAssertEqual(follower.newLines().map(text), ["c", "d"])
}

func testRestartsWhenFileShrinks() throws {
    try write("a\nb\n")
    var follower = TranscriptFollower(url: file)
    _ = follower.newLines()
    try write("x\n")
    XCTAssertEqual(follower.newLines().map(text), ["x"])
}

func testMissingFileReturnsNothing() {
    var follower = TranscriptFollower(url: directory.appendingPathComponent("none.jsonl"))
    XCTAssertEqual(follower.newLines(), [])
}
```

`write`／`append`／`text` 是測試檔內的小工具（暫存目錄、UTF-8）。

- [ ] **Step 2: 跑測試確認失敗**

Run: `$TEST -only-testing:SplexTests/TranscriptFollowerTests`
Expected：編譯失敗，`cannot find 'TranscriptFollower' in scope`。

- [ ] **Step 3: 實作 `TranscriptFollower`**

用 `FileHandle` 從記住的 offset `seek` 後讀到檔尾；檔案大小小於 offset 時 offset 歸零、清掉暫存的半行。

- [ ] **Step 4: 跑測試確認通過**

Run: 同 Step 2。Expected：3 個測試通過。

- [ ] **Step 5: Commit** `Feat(Function): Add a reader that follows growing JSONL transcripts`

---

### Task 3: AgentActivity 與 ClaudeActivityReader（主對話狀態與最後回答）

**Files:**
- Create: `Workspace/AgentActivity.swift`、`Workspace/ClaudeActivityReader.swift`
- Create: `Tests/SplexTests/ClaudeHomeFixture.swift`（Task 4、5 共用）
- Test: `Tests/SplexTests/ClaudeActivityReaderTests.swift`

**Interfaces:**
- Consumes: `TranscriptFollower`（Task 2）
- Produces:
  ```swift
  /// 一個 Claude Code 窗格目前的狀態，全部來自 Claude Code 自己寫的檔案。
  struct AgentActivity: Equatable, Sendable {
      enum Status: Equatable, Sendable { case busy, idle, waiting(String) }  // waiting 帶 waitingFor 原文
      static let answerPreviewLength = 200
      let sessionId: String
      let status: Status?            // 舊版 Claude Code 沒有 status 欄位時為 nil
      let statusChangedAt: Date?
      let lastAnswer: String?        // 主對話最後一則有文字的 assistant 訊息，已整理成預覽
      let subagents: [Subagent]      // Task 3 一律是空陣列，Task 4 補上
  }
  struct Subagent: Equatable, Sendable { /* Task 4 定義 */ }

  actor ClaudeActivityReader {
      init(home: URL = FileManager.default.homeDirectoryForCurrentUser)
      /// 只回傳讀得到登記檔的 pid。這一輪沒問到的 session 從快取移除。
      func activities(forPids pids: [Int32]) -> [Int32: AgentActivity]
  }
  ```
- `ClaudeHomeFixture`（測試用，建立暫存家目錄）：
  ```swift
  struct ClaudeHomeFixture {
      let home: URL
      init() throws
      func register(pid: Int32, sessionId: String, status: String?, waitingFor: String? = nil,
                    statusUpdatedAt: Double = 1_792_000_000_000) throws
      func unregister(pid: Int32) throws
      func appendTranscript(sessionId: String, _ lines: [String]) throws          // projects/-w/<id>.jsonl
      func addSubagent(sessionId: String, id: String, description: String, toolUseId: String,
                       finished: Bool, lines: [String]) throws                   // 寫 meta.json 與 jsonl
      func remove()
      static func assistantText(_ text: String, at: String = "2026-10-19T10:00:00.000Z") -> String
      static func toolUse(_ name: String, input: [String: String], id: String = "t0",
                          at: String = "2026-10-19T10:00:00.000Z") -> String
      static func toolResult(for toolUseId: String, isError: Bool, text: String) -> String
      static func taskNotification(toolUseId: String, status: String, summary: String) -> String
  }
  ```

- [ ] **Step 1: 寫失敗的測試**

```swift
func testReadsStatusFromRegistration() async throws {
    try fixture.register(pid: 4242, sessionId: "s1", status: "waiting", waitingFor: "permission prompt")
    try fixture.appendTranscript(sessionId: "s1", [])
    let activity = try XCTUnwrap(await reader.activities(forPids: [4242])[4242])
    XCTAssertEqual(activity.sessionId, "s1")
    XCTAssertEqual(activity.status, .waiting("permission prompt"))
    XCTAssertEqual(activity.statusChangedAt, Date(timeIntervalSince1970: 1_792_000_000))
}

func testMissingOrMalformedRegistration() async throws {
    let missing = await reader.activities(forPids: [1])
    XCTAssertNil(missing[1])
    try fixture.register(pid: 2, sessionId: "old", status: nil)
    let old = await reader.activities(forPids: [2])
    XCTAssertNil(old[2]?.status, "舊版沒有 status 欄位")
    try "not json".write(to: fixture.home.appendingPathComponent(".claude/sessions/3.json"), atomically: true, encoding: .utf8)
    let broken = await reader.activities(forPids: [3])
    XCTAssertNil(broken[3])
}

func testLastAnswerIsLatestAssistantTextPreview() async throws {
    try fixture.register(pid: 4242, sessionId: "s1", status: "idle")
    try fixture.appendTranscript(sessionId: "s1", [
        ClaudeHomeFixture.assistantText("第一則"),
        ClaudeHomeFixture.assistantText("  第二\n\n則  "),
        ClaudeHomeFixture.toolUse("Read", input: ["file_path": "/w/a.swift"]),
    ])
    let first = await reader.activities(forPids: [4242])
    XCTAssertEqual(first[4242]?.lastAnswer, "第二 則")
    try fixture.appendTranscript(sessionId: "s1", [ClaudeHomeFixture.assistantText(String(repeating: "長", count: 250))])
    let second = await reader.activities(forPids: [4242])
    XCTAssertEqual(second[4242]?.lastAnswer, String(repeating: "長", count: 200) + "…", "第二輪只讀新增的行")
}

func testSkipsMalformedTranscriptLines() async throws {
    try fixture.register(pid: 4242, sessionId: "s1", status: "idle")
    try fixture.appendTranscript(sessionId: "s1", [ClaudeHomeFixture.assistantText("好了"), "{broken"])
    let activities = await reader.activities(forPids: [4242])
    XCTAssertEqual(activities[4242]?.lastAnswer, "好了")
}
```

- [ ] **Step 2: 跑測試確認失敗**

Run: `$TEST -only-testing:SplexTests/ClaudeActivityReaderTests`
Expected：編譯失敗，找不到 `ClaudeActivityReader`。

- [ ] **Step 3: 實作**

`AgentActivity`、`Subagent`（先只宣告型別，Task 4 補欄位）、`ClaudeActivityReader`。reader 內部快取：`sessionId → 對話紀錄資料夾`、`檔案路徑 → TranscriptFollower`、`sessionId → 已累積的解析結果`（最後回答，Task 4 再加工具結果）。登記檔每輪重讀（檔案很小）。

- [ ] **Step 4: 跑測試確認通過**

Run: 同 Step 2。Expected：4 個測試通過。

- [ ] **Step 5: Commit** `Feat(Function): Read Claude Code status and last answer from its own files`

---

### Task 4: 子代理與事件

**Files:**
- Modify: `Workspace/AgentActivity.swift`、`Workspace/ClaudeActivityReader.swift`
- Test: `Tests/SplexTests/ClaudeActivityReaderTests.swift`

**Interfaces:**
- Produces:
  ```swift
  struct Subagent: Equatable, Sendable {
      enum State: Equatable, Sendable { case running, completed, failed(String?), stopped }
      let id: String
      let name: String              // meta 的 description；沒有時是「子代理」
      let state: State
      let activity: String          // 最後一個工具呼叫的摘要；還沒有工具呼叫時是「思考中」
      let startedAt: Date?          // 子代理紀錄第一行的 timestamp
      let lastActivityAt: Date?     // 子代理紀錄最後一行的 timestamp
  }
  extension AgentActivity {
      struct Event: Equatable, Sendable { let at: Date; let text: String }
      /// 依時間由舊到新：「<name> 開始」，結束的再加「<name> 完成／失敗／停止」（時間用 lastActivityAt）。
      /// 時間相同時「開始」排在結束前面，其餘依 subagents 的順序。
      var events: [Event] { get }
  }
  ```
- 狀態判斷順序（第一個成立的為準）：
  1. 主對話紀錄有這個 `toolUseId` 的 `<task-notification>`：`failed` → `.failed(summary)`、`killed` → `.stopped`、`completed` → `.completed`。
  2. 主對話紀錄有這個 `toolUseId` 的 `tool_result` 且 `is_error == true` → `.failed(結果文字前 120 字)`。
  3. meta 的 `finished == true` → `.completed`。
  4. 其他 → `.running`。
- `activity` 格式：`"<工具名稱> <細節>"`，細節取第一個有值的 `description`、`file_path` 的檔名、`pattern`、`command`，超過 60 字截斷加「…」；沒有細節時只有工具名稱。
- `subagents` 依 `startedAt` 由舊到新排序。

- [ ] **Step 1: 寫失敗的測試**

```swift
func testSubagentStatesFromMetaAndMainTranscript() async throws {
    try fixture.register(pid: 4242, sessionId: "s1", status: "busy")
    try fixture.addSubagent(sessionId: "s1", id: "a1", description: "讀程式", toolUseId: "t1", finished: false,
                            lines: [ClaudeHomeFixture.toolUse("Read", input: ["file_path": "/w/Sources/App.swift"],
                                                              at: "2026-10-19T10:00:01.000Z")])
    try fixture.addSubagent(sessionId: "s1", id: "a2", description: "寫測試", toolUseId: "t2", finished: true,
                            lines: [ClaudeHomeFixture.assistantText("完成", at: "2026-10-19T10:00:02.000Z")])
    try fixture.addSubagent(sessionId: "s1", id: "a3", description: "建置", toolUseId: "t3", finished: false,
                            lines: [ClaudeHomeFixture.assistantText("建置中", at: "2026-10-19T10:00:03.000Z")])
    try fixture.addSubagent(sessionId: "s1", id: "a4", description: "部署", toolUseId: "t4", finished: true,
                            lines: [ClaudeHomeFixture.assistantText("x", at: "2026-10-19T10:00:04.000Z")])
    try fixture.addSubagent(sessionId: "s1", id: "a5", description: "掃描", toolUseId: "t5", finished: false,
                            lines: [ClaudeHomeFixture.assistantText("x", at: "2026-10-19T10:00:05.000Z")])
    try fixture.appendTranscript(sessionId: "s1", [
        ClaudeHomeFixture.taskNotification(toolUseId: "t3", status: "failed", summary: "建置失敗"),
        ClaudeHomeFixture.toolResult(for: "t4", isError: true, text: "工具連續失敗"),
        ClaudeHomeFixture.taskNotification(toolUseId: "t5", status: "killed", summary: "已停止"),
    ])
    let subagents = try XCTUnwrap(await reader.activities(forPids: [4242])[4242]).subagents
    XCTAssertEqual(subagents.map(\.id), ["a1", "a2", "a3", "a4", "a5"])
    XCTAssertEqual(subagents.map(\.state), [.running, .completed, .failed("建置失敗"), .failed("工具連續失敗"), .stopped])
    XCTAssertEqual(subagents[0].activity, "Read App.swift")
}

func testSubagentWithoutToolUseShowsThinking() async throws {
    try fixture.register(pid: 4242, sessionId: "s1", status: "busy")
    try fixture.appendTranscript(sessionId: "s1", [])
    try fixture.addSubagent(sessionId: "s1", id: "a1", description: "讀程式", toolUseId: "t1", finished: false, lines: [])
    let subagent = try XCTUnwrap(await reader.activities(forPids: [4242])[4242]?.subagents.first)
    XCTAssertEqual(subagent.state, .running)
    XCTAssertEqual(subagent.activity, "思考中")
}

func testEventsListStartAndEndOfSubagents() async throws {
    try fixture.register(pid: 4242, sessionId: "s1", status: "busy")
    try fixture.addSubagent(sessionId: "s1", id: "a2", description: "寫測試", toolUseId: "t2", finished: true,
                            lines: [ClaudeHomeFixture.assistantText("開始", at: "2026-10-19T10:00:02.000Z"),
                                    ClaudeHomeFixture.assistantText("完成", at: "2026-10-19T10:00:06.000Z")])
    try fixture.addSubagent(sessionId: "s1", id: "a3", description: "建置", toolUseId: "t3", finished: false,
                            lines: [ClaudeHomeFixture.assistantText("建置中", at: "2026-10-19T10:00:03.000Z")])
    try fixture.appendTranscript(sessionId: "s1", [
        ClaudeHomeFixture.taskNotification(toolUseId: "t3", status: "failed", summary: "建置失敗")])
    let activity = try XCTUnwrap(await reader.activities(forPids: [4242])[4242])
    XCTAssertEqual(activity.events.map(\.text), ["寫測試 開始", "建置 開始", "建置 失敗", "寫測試 完成"],
                   "同一時間時「開始」排在結束前面")
}
```

- [ ] **Step 2: 跑測試確認失敗**

Run: `$TEST -only-testing:SplexTests/ClaudeActivityReaderTests`
Expected：新的 3 個測試失敗（`subagents` 是空陣列）或編譯失敗。

- [ ] **Step 3: 實作** 子代理讀取（meta 每輪重讀，紀錄用 `TranscriptFollower`）、主對話紀錄累積 `toolUseId → 結果`、`events`。

- [ ] **Step 4: 跑測試確認通過**

Run: 同 Step 2。Expected：7 個測試全部通過。

- [ ] **Step 5: Commit** `Feat(Function): Read Claude Code subagents and their outcomes from transcripts`

---

### Task 5: AgentMonitor 接上標題列與需要注意（取代 SupervisorMonitor）

**Files:**
- Modify: `Workspace/AgentActivity.swift`（加 `AgentBadge`、`AgentAlert`、`badge`、`alerts`）
- Create: `Workspace/AgentMonitor.swift`
- Delete: `Workspace/SupervisorMonitor.swift`
- Modify: `Workspace/WorkspaceAttention.swift:3-23`（`.supervisor(SupervisorAlert)` → `.agent(AgentAlert)`）
- Modify: `Workspace/WorkspaceManager.swift:605-622, 657-664`（改名、合併視窗）
- Rename: `UI/SupervisorBadgeView.swift` → `UI/AgentBadgeView.swift`
- Modify: `UI/PaneHeaderView.swift:9-10,58,108,163,169`、`UI/WorkspaceContentViewController.swift:48-49,502`、`UI/MainWindowController.swift:29-30,55-59,126-128`
- Rename + rewrite: `Tests/SplexTests/SupervisorMonitorTests.swift` → `Tests/SplexTests/AgentMonitorTests.swift`

**Interfaces:**
- Consumes: `ClaudeActivityReader.activities(forPids:)`、`AgentActivity`（Task 3、4）
- Produces:
  ```swift
  struct AgentBadge: Equatable, Sendable {
      let running: Int               // 執行中的子代理數
      let isWaitingForUser: Bool     // 主對話 status == waiting
      var isEmpty: Bool { get }
  }
  enum AgentAlert: Hashable, Sendable {
      case waiting(String)                                   // 顯示用文字
      case failed(agentID: String, name: String, reason: String?)
      case answered(String, at: Date)                        // 回答預覽、status 變成 idle 的時間
      var summary: String { get }
  }
  extension AgentActivity {
      var badge: AgentBadge? { get }          // isEmpty 時 nil
      var alerts: Set<AgentAlert> { get }
  }
  @MainActor final class AgentMonitor {
      static let refreshInterval: TimeInterval = 2
      var onBadgesChange: (() -> Void)?
      var onRefresh: (() -> Void)?            // 每一輪讀完都呼叫（Inspector 用，Task 6）
      init(manager: WorkspaceManager, reader: ClaudeActivityReader = ClaudeActivityReader())
      func badge(for sessionID: SessionID) -> AgentBadge?
      func activity(for sessionID: SessionID) -> AgentActivity?
      func start()
      func stop()
      func refresh(completion: (() -> Void)? = nil)
  }
  // WorkspaceManager
  static let attentionMergeWindow: TimeInterval = 5
  func raiseAgentAlert(_ alert: AgentAlert, for sessionID: SessionID) -> Bool
  func withdrawAgentWaiting(for sessionID: SessionID)
  // PaneHeader：欄位 `supervisor` 改名 `agentBadge: AgentBadge?`
  // WorkspaceContentViewController：`supervisorBadge` 改名 `agentBadge: (SessionID) -> AgentBadge?`
  ```
- 規則（固定值）：
  - `waiting` 文字：`"permission prompt"` → `等你授權`、`"input needed"` → `等你回覆`，其他 → `等你處理（<原文>）`。
  - `summary`：waiting 是 `在等你：<文字>`；failed 沿用 `子代理失敗：<名稱>（<原因>）`／`子代理失敗：<名稱>`；answered 是 `回答完成：<預覽>`。
  - `alerts`：status 為 waiting 時有 `.waiting`；每個 `.failed` 子代理一個 `.failed`；status 為 idle、`lastAnswer` 與 `statusChangedAt` 都有值時有 `.answered`。
  - `AttentionReason.status`：`.agent(.failed)` → `.failed`，其餘 `.waiting`。
  - 合併規則：`raiseAttention` 判斷 `isNew` 時，同一個 session 已有提示、且新提示時間距離它不到 `attentionMergeWindow`，就只更新內容、不呼叫 `onAttentionRaised`。
  - 撤回：這一輪的 alerts 沒有 `.waiting` 時呼叫 `withdrawAgentWaiting`；這一輪讀不到登記檔（Claude 已結束）時，badge 移除並撤回 waiting。
  - 標題列：`AgentBadgeView` 等你時顯示黃色色塊 `WAIT`（不帶數字），否則綠字 `●N`；`spokenText` 是 `Claude Code 在等你` 或 `子代理：N 個執行中`。

- [ ] **Step 1: 寫失敗的測試**（`AgentMonitorTests`，用 `ClaudeHomeFixture` 與 `FakeTerminalEngine`，窗格 pid 4242）

```swift
func testBadgeAndAlertsFromActivity() {
    let waiting = activity(status: .waiting("permission prompt"), subagents: [running("a1")])
    XCTAssertEqual(waiting.badge, AgentBadge(running: 1, isWaitingForUser: true))
    XCTAssertEqual(waiting.alerts, [.waiting("等你授權")])
    XCTAssertEqual(activity(status: .waiting("input needed")).alerts, [.waiting("等你回覆")])
    XCTAssertEqual(activity(status: .waiting("dialog open")).alerts, [.waiting("等你處理（dialog open）")])
    XCTAssertNil(activity(status: .idle).badge)
    let failed = activity(status: .busy, subagents: [failedAgent("a3", name: "建置", reason: "建置失敗")])
    XCTAssertEqual(failed.alerts, [.failed(agentID: "a3", name: "建置", reason: "建置失敗")])
    let answered = activity(status: .idle, changedAt: Date(timeIntervalSince1970: 100), lastAnswer: "好了")
    XCTAssertEqual(answered.alerts, [.answered("好了", at: Date(timeIntervalSince1970: 100))])
    XCTAssertEqual(AgentAlert.answered("好了", at: .distantPast).summary, "回答完成：好了")
    XCTAssertEqual(AttentionReason.agent(.failed(agentID: "a", name: "n", reason: nil)).status, .failed)
}

func testMainWaitingRaisesAttentionOnceAndWithdrawsWhenResolved() // 沿用舊測試的流程：busy → waiting（提示 1 筆、狀態 .waiting）→ 再讀一次不重複 → busy（撤回、.running）
func testFailureShowsFailAndStaysClearedAfterJump()                // 沿用：子代理失敗 → .failed，⌘⇧U 跳過去後不再冒出
func testExistingAlertsOnFirstSightAreNotRaised()                  // 沿用：第一次就看到失敗不提示
func testAlertForViewedPaneIsNotRaised()                           // 沿用：正在看的窗格不提示
func testNonClaudeSessionsAreIgnored()                             // 沿用：codingAgent 改成 nil 後 badge 為 nil
func testAnsweredRaisedOnceWhenTurnEnds()                          // busy → idle＋最後回答「好了」：summary「回答完成：好了」；再讀一次 receivedAt 不變
func testSecondAlertWithinMergeWindowDoesNotNotifyAgain() {
    // engine 的 session 先 simulateAttention(.notification(title: "Claude Code", body: "好了"))，
    // 接著 monitor 讀到 idle＋回答 → manager.onAttentionRaised 只被呼叫 1 次，attentionCount == 1
}
func testRegistrationRemovedClearsBadgeAndWaiting() {
    // waiting → 提示 1 筆、有 badge；fixture.unregister(pid: 4242) 後 refresh → badge 為 nil、attentionCount == 0
}
func testPaneHeaderShowsAgentBadge() {
    // show(nil) 不含「●」「WAIT」；show(AgentBadge(running: 2, isWaitingForUser: false)) 含「●2」；
    // show(AgentBadge(running: 2, isWaitingForUser: true)) 含「WAIT」不含「●2」；accessibilityLabel 含「Claude Code 在等你」
}
```

- [ ] **Step 2: 跑測試確認失敗**

Run: `$TEST -only-testing:SplexTests/AgentMonitorTests`
Expected：編譯失敗，找不到 `AgentMonitor`、`AgentBadge`。

- [ ] **Step 3: 實作** 上面 Interfaces 的型別與規則；`git mv UI/SupervisorBadgeView.swift UI/AgentBadgeView.swift` 後拿掉 `blocked`；`git rm Workspace/SupervisorMonitor.swift`。`MainWindowController` 改建立 `AgentMonitor`（init 參數新增 `agentReader: ClaudeActivityReader = ClaudeActivityReader()`），`supervisorStore` 參數保留到 Task 6（Inspector 還在用）。`SupervisorSnapshot.swift` 裡的 `SupervisorBadge`、`SupervisorAlert` 保留到 Task 6 一起刪。

- [ ] **Step 4: 跑測試確認通過**

Run: `$TEST -only-testing:SplexTests/AgentMonitorTests -only-testing:SplexTests/MainWindowLayoutTests -only-testing:SplexTests/SupervisorSnapshotTests`
Expected：全部通過（`SupervisorSnapshotTests` 這時還在，確認 Inspector 沒壞）。

- [ ] **Step 5: Commit** `Feat(Function): Drive pane badges and attention from Claude Code's own status`

---

### Task 6: Inspector 改用 AgentActivity，刪除快照模型

**Files:**
- Rename: `UI/SupervisorSectionView.swift` → `UI/AgentSectionView.swift`
- Modify: `UI/InspectorViewController.swift:5-35, 69-77, 137-181`
- Modify: `UI/MainWindowController.swift`（拿掉 `supervisorStore`，接 `onRefresh`）
- Delete: `Workspace/SupervisorSnapshot.swift`、`Tests/SplexTests/SupervisorSnapshotTests.swift`
- Test: Create `Tests/SplexTests/AgentSectionViewTests.swift`；Modify `Tests/SplexTests/MainWindowLayoutTests.swift:141-144`

**Interfaces:**
- Consumes: `AgentMonitor.activity(for:)`、`onRefresh`（Task 5）、`AgentActivity.events`（Task 4）
- Produces:
  ```swift
  @MainActor final class AgentSectionView: NSView {
      enum Content: Equatable { case notClaude, noActivity, activity(AgentActivity) }
      static let maximumEvents = 3
      func show(_ content: Content, now: Date)
      static func idleText(since: Date, now: Date) -> String   // 沿用原本的實作與文字
      static func elapsed(from: Date, to: Date) -> String       // 沿用
  }
  // InspectorViewController
  init(manager: WorkspaceManager, agentActivity: @escaping (SessionID) -> AgentActivity? = { _ in nil })
  func refreshAgents()    // 同步：取作用中窗格的 activity 並顯示；不是 Claude 窗格時 .notClaude
  ```
- 版面（固定文字）：
  - 標頭 `AGENTS` ＋ 狀態字：waiting → `WAIT`（waiting 色）；busy 或有 running 子代理 → `RUN`；idle → `IDLE`；status nil → 不顯示狀態字。右側是 `idleText(since:)`，時間取 `statusChangedAt` 與所有子代理 `lastActivityAt` 中最新的。
  - 有子代理時：`SUBAGENTS` 標題，每列狀態字 `RUN`／`DONE`／`FAIL`／`STOP`（STOP 用 exited 色），標題是名稱，第二行是失敗原因或 `activity`，右側是經過時間。
  - 沒有子代理：`沒有子代理。`
  - `EVENTS`：最後 `maximumEvents` 筆。
  - `.notClaude`：`這個窗格沒有執行 Claude Code。`；`.noActivity`：`讀不到 Claude Code 的狀態。`
  - 拿掉 TASKS、進度條（`ProgressBarView`）、ATTENTION、SUGGESTED ACTION、BLOCK、推測 `?`、mod 安裝提示。
  - Inspector 拿掉自己的 Timer 與讀檔 Task；`MainWindowController` 設 `agentMonitor.onRefresh = { [weak self] in self?.inspector.refreshAgents() }`，Inspector 的 `reload()` 也呼叫 `refreshAgents()`。

- [ ] **Step 1: 寫失敗的測試**

```swift
func testSectionShowsMainStatusSubagentsAndEvents() {
    section.show(.activity(sample), now: now)   // sample：waiting、子代理 a1 running「Read App.swift」、a3 failed「建置失敗」
    for expected in ["AGENTS", "WAIT", "SUBAGENTS", "RUN", "FAIL", "Read App.swift", "建置失敗", "EVENTS"] {
        XCTAssertTrue(texts.contains(expected), "缺少「\(expected)」")
    }
    for removed in ["TASKS", "ATTENTION", "SUGGESTED ACTION", "BLOCK"] {
        XCTAssertFalse(texts.contains(removed))
    }
}

func testSectionEmptyStates() {
    section.show(.notClaude, now: now)
    XCTAssertTrue(texts.contains("這個窗格沒有執行 Claude Code。"))
    section.show(.noActivity, now: now)
    XCTAssertTrue(texts.contains("讀不到 Claude Code 的狀態。"))
    XCTAssertFalse(texts.contains { $0.contains("agent-supervisor") })
    section.show(.activity(idleWithoutSubagents), now: now)
    XCTAssertTrue(texts.contains("沒有子代理。"))
    XCTAssertTrue(texts.contains("IDLE"))
}

func testIdleTextUsesLatestActivity()            // 從 SupervisorSnapshotTests.testIdleTimeUsesLatestActivity 移過來：「剛剛有動作」「閒置 30 秒」

func testInspectorShowsActivePaneActivity() {
    // InspectorViewController(manager:, agentActivity: { _ in sample })，作用中窗格 codingAgent = .claude
    // refreshAgents() 後 Inspector 內的 AgentSectionView 文字含「SUBAGENTS」
}
```

`MainWindowLayoutTests.testInspectorRosterScrollsInsteadOfGrowingWindow` 的 `SupervisorSectionView` 改成 `AgentSectionView`，斷言不變。

- [ ] **Step 2: 跑測試確認失敗**

Run: `$TEST -only-testing:SplexTests/AgentSectionViewTests`
Expected：編譯失敗，找不到 `AgentSectionView`。

- [ ] **Step 3: 實作** `git mv` 後改寫內容；`git rm Workspace/SupervisorSnapshot.swift Tests/SplexTests/SupervisorSnapshotTests.swift`。

- [ ] **Step 4: 跑測試確認通過**

Run: `$TEST -only-testing:SplexTests/AgentSectionViewTests -only-testing:SplexTests/AgentMonitorTests -only-testing:SplexTests/MainWindowLayoutTests`
Expected：全部通過。

- [ ] **Step 5: 離屏截圖檢查版面**（照記憶 splex-ui-verification 的做法：暫時測試 `ZZAgentScreenshotTemp.swift`，深淺色各一張，存到 scratchpad，看完刪掉測試檔）

Expected：標頭固定、內容在區塊內捲動、狀態字顏色正確，沒有 TASKS／ATTENTION。

- [ ] **Step 6: Commit** `Refactor(Views): Show Claude Code activity in the Inspector without the supervisor mod`

---

### Task 7: 文字、註解與文件清理，跑完整測試

**Files:**
- Modify: `UI/AttentionNotifier.swift:55,189`、`UI/SettingsWindowController.swift:55`、`Terminal/TerminalSession.swift:110`、`Tests/SplexTests/FakeTerminalEngine.swift:40`、`Workspace/SessionStatus.swift:5,12,14`、`Workspace/WorkspaceAttention.swift`（註解）、`UI/InspectorViewController.swift:5-9`（註解）
- Modify: `Docs/ROADMAP.md:41`、`Docs/specs/2026-10-18-task-pipeline-design.md:10,62`

**固定文字:**
- `AttentionNotifier.swift:189`：`Claude Code 等你授權或回覆、回答完成、子代理失敗，或終端機響鈴時，`（後半句照原文）
- `SettingsWindowController.swift:55`：`終端機需要注意時（例如 Claude Code 等你授權或回覆、回答完成、子代理失敗、響鈴）跳出 macOS 通知，點通知切到那個終端機。`
- `ROADMAP.md:41`：`- Agent 狀態：讀 Claude Code 內建的狀態檔與對話紀錄，顯示忙碌／等你／子代理，不需要 mod 或 hook`
- 任務一條龍 spec 兩處的「Supervisor」改成「Agent 狀態」。

- [ ] **Step 1: 改文字與註解**

- [ ] **Step 2: 確認程式與測試裡沒有殘留**

Run: `grep -rni supervisor App Terminal UI Workspace Tests`
Expected：沒有輸出。

- [ ] **Step 3: 跑完整測試**

Run: `$TEST`
Expected：`** TEST SUCCEEDED **`。遇到記憶裡記錄的偶發失敗（`GhosttyColorSchemeTests`、`WorkspaceIntegrationTests` 真的 Shell 逾時）時單獨重跑，回報時寫明跑了幾次、哪次失敗。

- [ ] **Step 4: Commit** `Docs(Project): Describe agent status without the supervisor mod`

---

### Task 8: 實機驗證，再拿掉 Stop hook（R8）

這台機器沒有螢幕錄製與輔助使用權限，畫面上的確認由使用者操作；agent 負責讀檔佐證。

**Files（repo 外，只影響這台機器）:** `~/.claude/settings.json`、`~/.claude/hooks/splex-notify.py`

- [ ] **Step 1: 啟動 Debug 版** `./Scripts/dev.sh run Debug`

- [ ] **Step 2: WAIT** 在 Debug 版窗格執行 `claude`，請它跑一個需要授權的 Bash 指令，切到別的 Workspace。
  驗證：2 秒內 Sidebar 出現 WAIT、通知內容是「在等你：等你授權」；`cat ~/.claude/sessions/<pid>.json` 的 `status` 是 `waiting`。授權後 WAIT 消失。

- [ ] **Step 3: 回答完成（Stop hook 還在）** 問一個問題後切走。
  驗證：出現「回答完成：…」，系統通知只跳一次（OSC 777 和新提示被合併）。

- [ ] **Step 4: 子代理** 請 Claude 派兩個子代理。
  驗證：標題列 `●2`，Inspector 的 SUBAGENTS 先顯示 RUN 再變 DONE，EVENTS 有開始與完成。

- [ ] **Step 5: 拿掉 Stop hook（先問使用者）** 給使用者看要刪的 `Stop` 區塊，同意後：
  ```bash
  cp ~/.claude/settings.json ~/.claude/settings.json.bak-20261019-splex-notify
  mv ~/.claude/hooks/splex-notify.py ~/.claude/hooks/splex-notify.py.bak-20261019
  ```
  再從 `settings.json` 移除 `hooks.Stop` 裡執行 `splex-notify.py` 的那一筆（其他 hook 不動）。
  驗證：`python3 -I -c "import json; json.load(open('$HOME/.claude/settings.json'))"` 沒有錯誤；`grep -c splex-notify ~/.claude/settings.json` 是 0。

- [ ] **Step 6: 回答完成（沒有 Stop hook）** 開新的 claude，重做 Step 3。
  驗證：仍然出現「回答完成：…」且只跳一次。

- [ ] **Step 7: 更新記憶** `splex-supervisor-integration.md`：Splex 不再讀 mod 快照、Stop hook 已移除、備份檔位置。
