# 任務指定 agent（codex）實作計畫

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 讓任務可以指定由 codex 執行：`splex task new --agent codex`、表單選 agent、審閱意見貼給 codex，claude 任務的流程不變。

**Architecture:** `Shared/TaskAgent` 是 App 與 CLI 共用的 agent 種類；`TaskModel.agentType` 記在任務上，`TaskManager.launchCommand(for:)` 依它啟動。原本寫死 claude 的找窗格（`claudePane`）與狀態（`TaskClaudeState`）泛化成 `agentPane(running:in:)` 與 `AgentPaneStatus`，`wait`、任務列、Sidebar、審閱貼上都從任務本身取得 agent。協定升到版本 2，請求與輸出新增 `agentType`；`reportsWaitingForApproval` 集中決定「codex 可能在等授權」的說法。

**Tech Stack:** Swift 6（嚴格並行）、AppKit、XCTest、Xcode synchronized groups。

**Spec:** `Docs/specs/2026-10-24-task-agent-codex-design.md`（以下以「spec 5.4」這種寫法引用章節）

## Global Constraints

- 測試指令（`<類別>` 換成測試類別名稱；多個就重複 `-only-testing`）：
  `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer && xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' test -only-testing:SplexTests/<類別>`，通過時輸出含 `** TEST SUCCEEDED **`。
- 協定版本 `2`、`cliVersion` `"0.2.0"`（spec 5.3）。JSON 的鍵：請求 `arguments.agentType`、`tasks.json` 的 `agentType`、輸出 `agentType`，值是 `"claude"`／`"codex"`；既有的輸出鍵 `agent`（狀態）意思不變（spec 3 決定 6）。
- 測試不得執行真的 codex、claude 或任何會呼叫 API 的指令；窗格的 agent 用 `FakeTerminalEngine` 的 `codingAgent` 模擬。測試不得呼叫 `setenv`／`unsetenv`。
- 使用者看到的文字照 spec 原文（標點、空白、全形符號都一樣）；UI 裡的 agent 名稱一律用 `TaskAgent.rawValue`（小寫 `claude`、`codex`），不用 `CodingAgent.displayName`。
- 依 agent 選說法時看 `TaskAgent.reportsWaitingForApproval`，不比對 `.codex`（spec 7.2、8）。
- 程式碼註解與使用者看到的文字用繁體中文（台灣用語）；簡單函式不寫註解；改到的檔案裡把「任務的 claude」寫死的註解一併改成 agent（spec 10）。
- 每個 task 的 commit 只 `git add` 自己的檔案；訊息格式 `Type(Scope): Subject`，body 編號條列、每行句號結尾，結尾 `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`。在 main 上 commit，不開分支、不 push。
- 同一個工作目錄可能有其他 session：開始改程式前，以及每次 xcodebuild 與 commit 前，用 ListAgents 確認沒有其他 splex session 在改同一批檔案；有的話先 SendMessage 協調，對方沒回覆不當成同意。

## Review Focus

1. **`tasks.json` 裡有一筆不認得的 `agentType`**（例如裝過更新的版本再降回來）：其他任務必須照常出現，檔案不能被移去備份。→ Task 1 `testUnknownAgentTypeKeepsEveryTask`。
2. **任務 Workspace 同時開著 claude 與 codex，作用中窗格是 claude**：codex 任務的意見必須貼進 codex 窗格。→ Task 7 `testCodexTaskPastesIntoCodexPaneEvenWhenClaudeIsActive`。
3. **claude 對進行中的 codex 任務執行 `splex task status`**：輸出同樣不能出現 `next` 的 wait 指令（`keyValueLines` 也用在 status）。→ Task 3 `testCodexTaskStatusHasNoWaitHint`。
4. **App 結束時 codex 正在工作，重開後 codex 停在輸入框**：狀態要是 idle，不能一直擋住貼上。→ Task 6 `testResumedMainThreadLeftBusyBeforeStartIsIdle`。
5. **640pt 窄視窗裡的 codex 任務**：`branchLabel` 截斷後仍以 `· codex` 結尾。→ Task 8 `testCodexBranchLabelKeepsAgentAt640`。

---

### Task 1: `TaskAgent`、`TaskModel.agentType` 與啟動指令

**Files:**
- Create: `Shared/TaskAgent.swift`
- Modify: `Workspace/TaskModel.swift`、`Workspace/TaskManager.swift`（`launchCommand`、`Draft`、`performCreate`）
- Test: `Tests/SplexTests/TaskRepositoryTests.swift`、`Tests/SplexTests/TaskManagerTests.swift`

**Interfaces:**
- Produces:
  - `enum TaskAgent: String, CaseIterable, Sendable { case claude, codex; var reportsWaitingForApproval: Bool }`（claude `true`、codex `false`；不加 `displayName`、不宣告 `Codable`，spec 4.1）。
  - `TaskModel.agentType: TaskAgent`，宣告為 `var agentType: TaskAgent = .claude`，放在 `origin` 之後；`init(from:)` 與 `encode(to:)` 寫在 `extension TaskModel`，memberwise init 保留。
  - `TaskManager.Draft.agentType: TaskAgent`，宣告為 `var agentType: TaskAgent = .claude`（既有建構呼叫不必改）。
  - `static func launchCommand(for agent: TaskAgent) -> String`，取代 `static let launchCommand`；兩條字串照 spec 6.1 的表逐字。

- [ ] **Step 1: 寫失敗的測試**（`TaskRepositoryTests`）
  - `testRecordWithoutAgentTypeReadsAsClaude`：不含 `agentType` 鍵的 `tasks.json` 樣本，解碼後 `agentType == .claude`。
  - `testCodexAgentTypeRoundTrips`：`agentType: .codex` 的任務 encode 後 JSON 含 `"agentType":"codex"`，再解碼仍是 `.codex`。
  - `testUnknownAgentTypeKeepsEveryTask`（Review Focus 1）：兩筆任務，第二筆 `"agentType":"copilot"`，經 `TaskRepository` 載入後兩筆都在、第二筆是 `.claude`，載入結果不是 `.recovered`、資料夾裡沒有 `unreadable-*.json`。
- [ ] **Step 2: 寫失敗的測試**（`TaskManagerTests`）
  - `testCodexDraftLaunchesCodex`：`Draft(agentType: .codex)` 建立後，假引擎收到的第一個 `SessionLaunch.command == TaskManager.launchCommand(for: .codex)`，任務的 `agentType == .codex`。
  - `testLaunchCommandsPassPromptAfterDoubleDash`：兩個 agent 的指令都含 `-- "$SPLEX_TASK_PROMPT"` 與 `exec "${SHELL:-/bin/zsh}" -l`，都不以 `exec` 開頭；claude 的字串與改動前的 `launchCommand` 完全相同。
- [ ] **Step 3: 執行確認失敗**（`TaskRepositoryTests`、`TaskManagerTests`）：編譯錯誤 `TaskAgent` 不存在。
- [ ] **Step 4: 實作** 上面 Interfaces 的型別與屬性。`init(from:)`：`agentType` 以 `try container.decodeIfPresent(String.self, forKey: .agentType)` 讀出，再 `TaskAgent(rawValue:) ?? .claude`；其他欄位照合成時的寫法逐一解碼。`performCreate` 用 `Self.launchCommand(for: draft.agentType)` 並把 `draft.agentType` 寫進 `TaskModel`。
- [ ] **Step 5: 執行確認通過**（`TaskRepositoryTests`、`TaskManagerTests`、`TerminologyTests`）。
- [ ] **Step 6: Commit** `Feat(Function): Record which agent runs a task`。

### Task 2: 協定版本 2、`TaskNewArguments` 與 handler

**Files:**
- Modify: `Shared/ControlProtocol.swift`、`Control/ControlCommandHandler.swift`、`Shared/ControlCommandLine.swift`（只改 `makeTaskNew` 的回傳，讓它編譯；`--agent` 在 Task 3）
- Test: `Tests/SplexTests/ControlProtocolTests.swift`、`Tests/SplexTests/ControlServerTests.swift`、`Tests/SplexTests/ControlCommandHandlerTests.swift`；跟著改建構呼叫：`ControlCommandLineTests.swift`、`SplexCLIEndToEndTests.swift`、`TaskWaitCoordinatorTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `TaskAgent`、`Draft.agentType`、`TaskModel.agentType`。
- Produces:
  - `struct TaskNewArguments: Sendable, Equatable { var name: String; var prompt: String; var base: String?; var repo: String?; var agentType: TaskAgent = .claude }`（放在 `Shared/ControlProtocol.swift`，不宣告 Codable）。
  - `ControlCommand.taskNew(TaskNewArguments)`；`ArgumentKeys` 加 `agentType`。
  - `ControlTaskSummary.agentType: TaskAgent`，`init` 多一個**必填**參數 `agentType:`（放在 `name:` 之後）。
  - `ControlProtocol.version == 2`、`ControlProtocol.cliVersion == "0.2.0"`。
  - `ControlAuditEntry.agentType: TaskAgent`；log 多 `agentType=<rawValue>`。

- [ ] **Step 1: 寫失敗的測試**（`ControlProtocolTests`）
  - `testTaskNewDecodesAgentTypeFromLiteralJSON`：固定字串 `{"version":2,"token":"t","cwd":"/r","command":"task.new","arguments":{"name":"n","prompt":"p","base":null,"repo":null,"agentType":"codex"}}` 解碼成 `.taskNew(TaskNewArguments(name: "n", prompt: "p", base: nil, repo: nil, agentType: .codex))`。
  - `testTaskNewWithoutAgentTypeFailsToDecode`、`testTaskNewWithUnknownAgentTypeFailsToDecode`（`"copilot"`）：都丟錯。
  - 既有的 `testTaskNewEncodesSpecShapeWithExplicitNulls` 加斷言 `arguments["agentType"] as? String == "claude"`，`base`／`repo` 仍是 `NSNull`。
  - `testSummaryDecodesAgentTypeFromLiteralJSON`：固定字串的摘要（含 `"agentType":"codex"`、`"agent":"running"`）解碼後 `agentType == .codex`、`agent == "running"`；encode 後 JSON 也含這兩個鍵。
  - `ControlProtocolTests.swift:34` 改成 `XCTAssertEqual(ControlProtocol.version, 2)`。
- [ ] **Step 2: 改寫既有的版本測試**，一律用 `ControlProtocol.version` 組 JSON（spec 11.2）：
  - `ControlServerTests.testOtherVersionIsUnsupportedBeforeDecodingTheRest` 改成對 `version - 1` 與 `version + 1` 各送一次，訊息都含「請重開 Splex」與雙方版本。
  - `ControlServerTests.testMissingFieldIsBadRequest` 改用目前版本。
  - `ControlServerTests.testUnknownCommandIsUnsupported` 改用目前版本，加斷言訊息含 `App 不支援指令 task.merge`。
  - `ControlCommandHandlerTests.testUnsupportedVersion` 改用 `ControlProtocol.version + 1`。
  - 測試裡其他寫死 `"version":1` 的 JSON 改用常數。
- [ ] **Step 3: 寫失敗的測試**（`ControlCommandHandlerTests`）
  - `testTaskNewCreatesCodexTask`：`.taskNew(... agentType: .codex)` → 回應的 `agentType == .codex`，`TaskManager` 裡的任務 `agentType == .codex`。
  - `testListAndStatusReportAgentType`：一筆 claude、一筆 codex 任務，`list` 與 `status` 的 `agentType` 各自正確。
  - 既有的 `testTaskNewRecordsAudit` 加斷言稽核紀錄的 `agentType`。
- [ ] **Step 4: 執行確認失敗**（`ControlProtocolTests`、`ControlServerTests`、`ControlCommandHandlerTests`）。
- [ ] **Step 5: 實作**：`ControlCommand` 的手寫 `init(from:)` 用 `arguments.decode(String.self, forKey: .agentType)` 再轉 `TaskAgent`，不認得時丟 `DecodingError.dataCorruptedError`；`encode(to:)` 照舊明確寫出 `base`、`repo`（nil 是 `null`），加寫 `agentType`。`ControlTaskSummary` 的 `CodingKeys`、`init`、`init(from:)`、`encode(to:)` 四處都加 `agentType`。handler 的 `NewTaskArguments` 改成 `private struct NewTaskRequest { let arguments: TaskNewArguments; let cwd: String; let peerPID: Int32? }`，`makeDraft` 帶入 `agentType`；`summary(of:evaluation:)` 填 `task.agentType`。`ControlCommandLine.makeTaskNew` 暫時回傳 `.taskNew(TaskNewArguments(..., agentType: .claude))`。其他建構呼叫跟著改。
- [ ] **Step 6: 執行確認通過**（`ControlProtocolTests`、`ControlServerTests`、`ControlCommandHandlerTests`、`ControlCommandLineTests`、`SplexCLIEndToEndTests`、`TaskWaitCoordinatorTests`）；`ControlCommandLineTests.swift:163` 的 `"splex 0.1.0（協定 1）"` 改成 `"splex 0.2.0（協定 2）"`。
- [ ] **Step 7: Commit** `Feat(Function): Carry the task agent type in control protocol version 2`。

### Task 3: CLI 的 `--agent`、輸出與 `--help`

**Files:**
- Modify: `Shared/ControlCommandLine.swift`、`README.md`（CLI 段落）
- Test: `Tests/SplexTests/ControlCommandLineTests.swift`、`Tests/SplexTests/SplexCLIEndToEndTests.swift`

**Interfaces:**
- Consumes: Task 2 的 `TaskNewArguments`、`ControlTaskSummary.agentType`；Task 1 的 `reportsWaitingForApproval`。
- Produces: `valueOptions` 與 `newOptions` 加 `--agent`；`listHeader == ["id", "name", "state", "agent", "reason", "openedBy", "agentType"]`。

- [ ] **Step 1: 寫失敗的測試**（`ControlCommandLineTests`）
  - `testAgentOptionSelectsCodex`：`task new --name n --prompt p --agent codex` → `.taskNew` 的 `agentType == .codex`；不給 `--agent` → `.claude`。
  - `testUnknownOrEmptyAgentIsUsageError`：`--agent copilot`、`--agent ""` → `usageError`、結束碼 2，訊息含 `claude` 與 `codex`。
  - `testRepeatedAgentUsesGenericMessage`：兩次 `--agent` → 訊息是 `--agent 只能給一次`。
  - `testKeyValueOutputPutsAgentTypeAfterName`：key-value 前四行是 `id`、`name`、`agentType`、`branch`。
  - `testTableAddsAgentTypeAsLastColumn`：表頭是 `id\tname\tstate\tagent\treason\topenedBy\tagentType`，資料列最後一欄是 `codex`。
  - `testCodexTaskNewHasNoWaitHint`：codex、進行中的摘要 → 沒有 `next` 行；`note` 行等於 spec 5.4 的 codex 原文「已交給 codex。codex 在等授權時 Splex 看不出來，wait 可能等到逾時。請回報任務 ID，結果由使用者在 Splex 審閱；需要時用 splex task status <ID> 查詢。」（`<ID>` 代入任務 ID）。
  - `testCodexTaskStatusHasNoWaitHint`（Review Focus 3）：同一份摘要以 `status` 的回應渲染，同樣沒有 `next`。
  - 既有 `ControlCommandLineTests.swift:235-237`（`next`／`note` 一定存在）改成只對 claude 摘要斷言；`:194`、`:224-229` 依新順序更新。
  - `testHelpCoversAgentOption`：`helpText` 與 `commandHelp("task new")` 的用法列含 `[--agent claude|codex]` 與 spec 5.5 的範例；含「不給時是 claude」與 codex 等授權的說明；spec 5.5 表中「現在」那一欄的句子都不再出現，「改成」那一欄的句子都出現。
- [ ] **Step 2: 寫失敗的測試**（`SplexCLIEndToEndTests`）`testAgentCodexReachesServer`：照 `testPromptFromStandardInputReachesServer` 執行 `Contents/Helpers/splex task new --name n --prompt p --agent codex`，替身 handler 收到的請求 `agentType == .codex`。
- [ ] **Step 3: 執行確認失敗**（`ControlCommandLineTests`、`SplexCLIEndToEndTests`）。
- [ ] **Step 4: 實作**：`makeTaskNew` 讀 `options["--agent"]`；`keyValueLines` 只在 `task.state == "working" && task.agentType.reportsWaitingForApproval` 時加 `next` 與現有的 `newTaskNote`，否則 `working` 時只加 codex 版 `note`；說明文字照 spec 5.5 修改（「讓 Splex 終端機裡的 claude 開任務」保留）。README 的 CLI 段落照同一張表修改並加上 `--agent`。
- [ ] **Step 5: 執行確認通過**（`ControlCommandLineTests`、`SplexCLIEndToEndTests`）。
- [ ] **Step 6: Commit** `Feat(Function): Let splex task new hand a task to codex`。

### Task 4: 找窗格與窗格狀態泛化成任務的 agent

**Files:**
- Rename: `Workspace/TaskClaudeState.swift` → `Workspace/AgentPaneStatus.swift`（`git mv`）
- Modify: `Workspace/WorkspaceManager.swift:658-674`、`Workspace/TaskModel.swift`（`TaskAgent.codingAgent` extension）、`UI/MainWindowController.swift:153-155,268-272`、`UI/WorkspaceSidebarViewController.swift:68,393`、`UI/WorkspaceContentViewController.swift:77,475-476`、`UI/TaskBarView.swift:66-69,178`（只換型別名稱）、`Control/TaskAgentState.swift`（只換 closure 型別）、`Control/ControlServiceAssembly.swift:52`、`Workspace/ReviewFeedbackDelivery.swift`（只換呼叫的函式名，行為在 Task 7）
- Test: `Tests/SplexTests/WorkspaceManagerTests.swift`（`claudePane` 目前沒有直接的單元測試）；其他引用舊型別名的測試跟著改名

**Interfaces:**
- Consumes: Task 1 的 `TaskModel.agentType`。
- Produces:
  - `struct AgentPane: Equatable { let pane: PaneID; let sessionID: SessionID }`；`enum AgentPaneStatus: Equatable { case none, unknown, idle, busy, waiting(String) }`，`static func resolve(pane: AgentPane?, activity: AgentActivity?) -> AgentPaneStatus`（規則與 `TaskClaudeState.resolve` 相同）。
  - `extension TaskAgent { var codingAgent: CodingAgent }`（App 端，放在 `Workspace/TaskModel.swift`）。
  - `WorkspaceManager.agentPane(running agent: CodingAgent, in workspaceID: WorkspaceID) -> AgentPane?`，取代 `claudePane(in:)`。
  - `MainWindowController.agentPaneStatus(of task: TaskModel) -> AgentPaneStatus`，取代 `claudeState(ofWorkspace:)`。
  - Sidebar 與內容區的 `var taskAgentPaneStatus: (TaskModel) -> AgentPaneStatus`；`TaskAgentState.init(agentPaneStatus: @escaping (TaskModel) -> AgentPaneStatus, workspaceStatus:now:)`；`TaskBarContext.agentStatus: AgentPaneStatus`。

- [ ] **Step 1: 寫失敗的測試** `testAgentPaneFindsOnlyTheRequestedAgent`：同一個 Tab 兩個窗格，作用中的是 claude、另一個是 codex；`agentPane(running: .codex, in:)` 回 codex 那格，`agentPane(running: .claude, in:)` 回 claude 那格；沒有 copilot 時 `agentPane(running: .copilot, in:)` 是 nil。
- [ ] **Step 2: 執行確認失敗**：編譯錯誤 `agentPane` 不存在。
- [ ] **Step 3: 實作改名與泛化**：搜尋順序不變，只把 `== .claude` 換成 `== agent`；`agentPaneStatus(of:)` 用 `manager.agentPane(running: task.agentType.codingAgent, in: task.workspaceID)`。`ReviewFeedbackDelivery` 在這個 task 先寫 `agentPane(running: .claude, in:)`，維持只貼給 claude（Task 7 才改成任務的 agent）。所有呼叫端與測試跟著改名；行為不變。
- [ ] **Step 4: 執行確認通過**：全套測試（`-only-testing:SplexTests`），0 失敗。
- [ ] **Step 5: Commit** `Refactor(Function): Look up a task's own agent pane instead of claude's`。

### Task 5: `wait` 的原因文字依 agent

**Files:**
- Modify: `Control/TaskAgentState.swift`
- Test: `Tests/SplexTests/TaskAgentStateTests.swift`

**Interfaces:**
- Consumes: Task 4 的 `TaskAgentState.init(agentPaneStatus:...)`、Task 1 的 `TaskModel.agentType`。

- [ ] **Step 1: 寫失敗的測試**
  - `testCodexReasonsNameCodex`：codex 任務在 unknown、starting、exited 時的 `reason` 分別等於 spec 6.3 表中 codex 欄的原文：「讀不到 codex 的狀態（剛啟動、在等你確認，或同一個目錄有多段 codex 對話），請到 Splex 查看」、「codex 尚未啟動」、「沒有執行中的 codex，終端機回到 shell（可能沒有安裝、啟動失敗或已結束）」。
  - 既有 `testExitedWhenBackAtShell` 的預期改成「沒有執行中的 claude，終端機回到 shell（可能沒有安裝、啟動失敗或已結束）」；claude 的 unknown、starting 原文不變。
- [ ] **Step 2: 執行確認失敗**（`TaskAgentStateTests`）。
- [ ] **Step 3: 實作**：`reason` 依 `task.agentType` 選句；`evaluate` 裡存狀態字串的區域變數 `agent` 改名為 `stateName`。
- [ ] **Step 4: 執行確認通過**（`TaskAgentStateTests`、`TaskWaitCoordinatorTests`）。
- [ ] **Step 5: Commit** `Feat(Function): Name the task's agent in wait reasons`。

### Task 6: resume 後的 codex 主對話不再卡在 busy

**Files:**
- Modify: `Workspace/CodexActivityReader.swift:32-34`
- Test: `Tests/SplexTests/CodexActivityReaderTests.swift`

**Interfaces:** 不改對外介面；`AgentActivity.status` 的判斷多一條規則（spec 6.5）。

- [ ] **Step 1: 寫失敗的測試**（照 `testResumedThreadUpdatedAfterStartMatches` 的 fixture 寫法）
  - `testResumedMainThreadLeftBusyBeforeStartIsIdle`（Review Focus 4）：主對話 rollout 最後一個狀態事件是 `task_started`、時間早於程序啟動，thread 在程序啟動後有更新 → `status == .idle`。
  - `testMainThreadBusyAfterStartStaysBusy`：同上但 `task_started` 晚於程序啟動 → `.busy`。
- [ ] **Step 2: 執行確認失敗**（`CodexActivityReaderTests`）。
- [ ] **Step 3: 實作**：組 `AgentActivity` 時，`main.status == .busy` 且 `main.statusChangedAt` 早於 `process.startedAt` 就用 `.idle`；其他情況照舊。
- [ ] **Step 4: 執行確認通過**（`CodexActivityReaderTests`、`AgentMonitorTests`）。
- [ ] **Step 5: Commit** `Fix(Function): Treat a resumed codex conversation left busy as idle`。

### Task 7: 審閱意見貼給任務的 agent

**Files:**
- Modify: `Workspace/ReviewFeedbackDelivery.swift`、`UI/MainWindowController.swift`（`confirmMergingWithComments`、`deliverFeedback`、`commentsKeptDetail`、合併衝突訊息）、`UI/TaskReviewViewController.swift:23,88-90,121-127`、`UI/MainMenu.swift:100`
- Test: `Tests/SplexTests/ReviewFeedbackDeliveryTests.swift`、`Tests/SplexTests/ReviewFeedbackFlowTests.swift`、`Tests/SplexTests/ReviewCommentsViewTests.swift`、`Tests/SplexTests/MainMenuShortcutTests.swift`、`Tests/SplexTests/TaskMenuTests.swift`

**Interfaces:**
- Consumes: Task 4 的 `agentPane(running:in:)`、`TaskAgent.codingAgent`；Task 1 的 `reportsWaitingForApproval`。
- Produces: `ReviewFeedbackDelivery.Outcome.noAgent`（取代 `.noClaude`）。

- [ ] **Step 1: 寫失敗的測試**（`ReviewFeedbackDeliveryTests`）
  - `testCodexTaskPastesIntoCodexPaneEvenWhenClaudeIsActive`（Review Focus 2）：codex 任務的 Workspace 有 claude（作用中）與 codex 兩個窗格，都 idle → 文字只送進 codex 的 session，回 `.pasted`。
  - `testClaudeTaskIgnoresCodexPane`：claude 任務的 Workspace 只有 codex 窗格 → `.noAgent`，沒有送出任何文字。
- [ ] **Step 2: 寫失敗的測試**（`ReviewFeedbackFlowTests`）
  - `testCodexBusyMessageMentionsApproval`：codex 任務、codex busy → 訊息是「codex 正在工作，或在等你授權（Splex 分不出來），先到終端機看一下」，detail 是「意見會保留，之後再按「貼到 codex」。」，意見數不變。
  - `testNoCodexPaneMessage`：codex 任務沒有 codex 窗格 → 訊息「這個任務沒有執行中的 codex」、detail「可以複製意見，自己貼到 codex。」。
  - claude 的既有訊息測試不改預期。
- [ ] **Step 3: 寫失敗的測試**（`ReviewCommentsViewTests`、`MainMenuShortcutTests`）
  - `testPasteButtonNamesTaskAgent`：載入 codex 任務 → 按鈕標題「貼到 codex」、tooltip「把意見貼到任務的 codex（⌘↩）」；載入 claude 任務 → 「貼到 claude」。
  - `MainMenuShortcutTests.swift:78` 的標題改成「貼上審閱意見」，快捷鍵不變。`TaskMenuTests` 以舊標題找項目的地方一併改。
- [ ] **Step 4: 執行確認失敗**（上述類別）。
- [ ] **Step 5: 實作**：`paste` 用 `agentPane(running: task.agentType.codingAgent, in:)`；`deliverFeedback` 的訊息依 spec 7.2 的表，busy 依 `reportsWaitingForApproval` 選句，其餘把 claude 換成 `task.agentType.rawValue`（含 `commentsKeptDetail`、未知狀態的詢問、合併前丟棄意見的 detail、合併衝突的「請 {agent} 在任務終端機 rebase…」）。`TaskReviewViewController.load` 依任務設定按鈕標題與 tooltip。選單標題改成「貼上審閱意見」，不在 `validateMenuItem` 改字。
- [ ] **Step 6: 執行確認通過**（上述類別與 `ReviewCommentsKeptTests`、`ReviewKeyboardPathTests`、`CommandReturnButtonTests`）。
- [ ] **Step 7: Commit** `Feat(Views): Paste review comments into the task's own agent`。

### Task 8: 任務列、Sidebar 與 tooltip 顯示 agent

**Files:**
- Modify: `UI/TaskBarView.swift`（`TaskState.title`、`tooltip(addingOriginTo:)`、`nextStep`、`update`）、`UI/WorkspaceSidebarViewController.swift:238,393-394`、`UI/WorkspaceContentViewController.swift:475-476`、`DESIGN.md`（任務列截斷順序與「貼到 claude（⌘↩）」）
- Test: `Tests/SplexTests/TaskBarTests.swift`、`Tests/SplexTests/SidebarTaskTooltipTests.swift`

**Interfaces:**
- Consumes: Task 4 的 `AgentPaneStatus`、`TaskBarContext.agentStatus`。
- Produces:
  - `TaskState.title(unpastedComments: Int, idleAgent: TaskAgent? = nil) -> String`（取代 `isClaudeIdle:`）。
  - `static func nextStep(for task: TaskModel, status: AgentPaneStatus) -> String?`（取代 `nextStep(for:claude:)`）。
  - `TaskModel.tooltip(addingAgentAndOriginTo tooltip: String?) -> String`（取代 `tooltip(addingOriginTo:)`）：依序是傳入的文字、「由 {agent} 執行」、有開啟者時再加「由「{Workspace}」的終端機以 splex 開啟」，以換行連接；每個任務都有 agent 那一行，所以回傳值不再是 Optional。

- [ ] **Step 1: 寫失敗的測試**（`TaskBarTests`）
  - `testBranchLabelEndsWithAgent`：claude 任務 `"task/fix-login ← main · claude"`、codex 任務 `"… · codex"`；既有 `TaskBarTests.swift:52、249` 的字串跟著改。
  - `testCodexBranchLabelKeepsAgentAt640`（Review Focus 5）：照 `testReviewTaskBarFitsAt640` 的寫法，codex 任務、視窗 640pt → `branchLabel` 顯示的字串（截斷後）以 `· codex` 結尾。
  - `testCodexNextSteps`：codex 任務進行中 busy →「codex 在做或等授權，等它停下來再審閱」；審閱中 busy →「codex 在做或等授權，等它停下來再貼意見」；進行中 unknown →「讀不到 codex 的狀態」；進行中 none →「沒有執行中的 codex，可以審閱」。claude 的既有句子不變。
  - `testIdleAgentTitle`：`title(unpastedComments: 0, idleAgent: .codex)` 含「codex 閒置」。
- [ ] **Step 2: 寫失敗的測試**（`SidebarTaskTooltipTests`）
  - 既有 `testOriginShowsInTaskTooltip` 的預期改成：手動建立的 claude 任務 `"任務 · 進行中\n由 claude 執行"`；CLI 開的任務 `"任務 · 進行中\n由 claude 執行\n由「主控」的終端機以 splex 開啟"`。
  - `testTooltipNamesCodex`：CLI 開的 codex 任務 → `"任務 · 進行中\n由 codex 執行\n由「主控」的終端機以 splex 開啟"`；任務列名稱的 tooltip（傳入 nil）是 `"由 codex 執行\n由「主控」的終端機以 splex 開啟"`。
- [ ] **Step 3: 執行確認失敗**（`TaskBarTests`、`SidebarTaskTooltipTests`）。
- [ ] **Step 4: 實作**：`branchLabel` 字串照 spec 8；`nextStep` 依 `task.agentType` 與 `reportsWaitingForApproval` 選句；Sidebar 傳 `idleAgent: status == .idle ? task.agentType : nil`；Quick Access 按鈕 tooltip 改成「建立任務：新的 worktree 與 branch，並在其中啟動 claude 或 codex（⇧⌘N）」。`DESIGN.md` 照 spec 8 最後一列修改。
- [ ] **Step 5: 執行確認通過**（`TaskBarTests`、`SidebarTaskTooltipTests`、`MainWindowLayoutTests`、`StatusConsistencyTests`）。
- [ ] **Step 6: Commit** `Feat(Views): Show which agent runs each task`。

### Task 9: 建任務表單的 Agent 選單

**Files:**
- Modify: `UI/NewTaskSheet.swift`、`Workspace/TaskManager.swift:153`（驗證訊息）
- Test: `Tests/SplexTests/NewTaskSheetTests.swift`、`Tests/SplexTests/TaskManagerTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `Draft.agentType`。

- [ ] **Step 1: 寫失敗的測試**（`NewTaskSheetTests`）
  - `testAgentDefaultsToClaudeAndFocusStaysOnName`：表單打開後 Agent 選單選的是 `claude`、first responder 是 `nameField`。
  - `testChoosingCodexUpdatesHintAndDraft`：選 `codex` → 提示是「描述會成為 codex 的第一個 prompt。Return 換行，⌘Return 建立。」，觸發重新預覽；送出的 Draft `agentType == .codex`。
- [ ] **Step 2: 寫失敗的測試**（`TaskManagerTests`）`testEmptyPromptProblemNamesAgent`：codex Draft、描述空白 → 預覽問題是「請輸入任務描述，它會成為 codex 的第一個 prompt。」。
- [ ] **Step 3: 執行確認失敗**（`NewTaskSheetTests`、`TaskManagerTests`）。
- [ ] **Step 4: 實作**：grid 在「基底 branch」與「名稱」之間加「Agent：」列（`NSPopUpButton`，項目依 `TaskAgent.allCases` 的 `rawValue`），action 是既有的 `inputChanged`；提示 label 改成可更新的屬性；組 Draft 時帶 `agentType`。不處理 Tab 順序（spec 8）。
- [ ] **Step 5: 執行確認通過**（`NewTaskSheetTests`、`TaskManagerTests`）。
- [ ] **Step 6: Commit** `Feat(Views): Choose claude or codex in the new task sheet`。

### Task 10: 全套回歸與 spec 狀態

**Files:**
- Modify: `Docs/specs/2026-10-24-task-agent-codex-design.md`（開頭的「狀態」行）

- [ ] **Step 1: 全套測試**（`-only-testing:SplexTests`）：0 失敗；記下測試總數（上次 885）。
- [ ] **Step 2: 建置檢查**：`Build/Products/Debug/Splex.app/Contents/Helpers/splex --version` 印出 `splex 0.2.0（協定 2）`。
- [ ] **Step 3: spec 狀態** 改成「已實作（實作計畫 `Docs/plans/2026-10-24-task-agent-codex.md`），待實機驗收」。
- [ ] **Step 4: Commit** `Docs(Project): Mark the codex task design as implemented`。
- [ ] **Step 5: 實機驗收** 照 spec 11.3 的 10 步，和使用者一起進行（標「使用者」的步驟由使用者操作）；結果寫進 spec 新增的 11.4 節後另外 commit。
