# Tab Agent CLI（`splex tab`）實作計畫

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Splex 終端機裡的 agent 用 `splex tab new` 在同一個 Workspace 背景開一個 Tab，讓另一個 claude／codex 帶著描述啟動，之後用 `tab list/status/wait` 查狀態與等待；`task new` 照舊。

**Architecture:** Tab agent 是存在 `workspaces.json` 的 `TabAgentModel` 紀錄，以 PaneID 追蹤，由 `WorkspaceManager.commit` 對帳清除。`TabAgentLauncher` 負責 `tab.new` 的規則（上限、codex 同目錄、背景開 Tab）；`TaskAgentState`／`TaskWaitCoordinator` 改名並泛化成 `AgentStopState`／`AgentWaitCoordinator<Key, Summary>`，任務與 Tab agent 共用同一套停下來規則。協定只加 `tab.*` 四種請求與回應，CLI 依送出的指令解碼。任務 worktree 裡有 Tab agent 時，任務檢查、任務列、合併 sheet 與 `task status` 的 `reason` 會提示（spec 6.7）。

**Tech Stack:** Swift 6（嚴格並行）、AppKit、XCTest、Xcode synchronized groups（新檔放進資料夾就會編進 target）。

**Spec:** `Docs/specs/2026-11-17-tab-agent-cli-design.md`（以下以「spec 4.2」這種寫法引用章節，「Ruling N」指 spec 第 12 節）。

## Global Constraints

- 跑測試（下稱「跑測試 `<類別>`」；多個類別就重複 `-only-testing`）：

  ```bash
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Splex.xcodeproj -scheme Splex \
    -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' \
    -only-testing:SplexTests/<類別> test 2>&1 | grep -E "error:|failed|Executed|TEST (SUCCEEDED|FAILED)"
  ```

  通過時輸出含 `** TEST SUCCEEDED **`。
- `Shared/` 同時編進 App 與 `splex` CLI target：`Shared/` 裡不能用 `TabAgentID`、`PaneID` 等 App 端型別，ID 一律用 `String`。改到 `Shared/` 的 task 要另外跑一次 `xcodebuild … build`（同上參數，把 `test` 換成 `build`、拿掉 `-only-testing`）確認 CLI 也能編譯。
- 協定版本維持 `2`；`ControlProtocol.cliVersion` 改成 `"0.3.0"`（spec 4.5）。既有 `task.*` 請求與回應的 JSON 逐字不變。
- 使用者看得到的文字照 spec 原文（標點、空白、全形符號都一樣）；本計畫引號裡的字串也是逐字。agent 名稱用 `TaskAgent.rawValue`。
- 實際檔名與 spec 的差異：CLI 進入點是 `Tools/SplexCLI/main.swift`（小寫）；同步讀程序工作目錄的函式是 `AgentProcess.inspect(pid:)`（在 `Workspace/AgentConversationLocator.swift`），不是 spec 4.2 寫的 `AgentConversationLocator.inspect(pid:)`。
- 本計畫在 spec 之外做的兩個實作決定：
  1. `ControlCommandLine.render` 維持 `render(_:json:)`，不加 `for:`：`tab.new` 與 `tab.status` 已是不同的 `ControlResponse` case（`.tabCreated`／`.tabAgent`），輸出不必再看指令（Ruling 8 要解決的問題已由獨立 case 解決）。
  2. 新增 `Control/AgentSummaries.swift`：任務與 Tab agent 的摘要（含 6.7 的 `reason` 提示）由它組，handler 與兩個 `AgentWaitCoordinator` 的 `poll` 共用；取代 `ControlCommandHandler.summary(of:evaluation:)`。
- 測試不得執行真的 claude、codex 或任何呼叫 API 的指令；窗格裡的 agent 用 `FakeTerminalSession.codingAgent`／`foregroundProcessID` 模擬，程序工作目錄用注入的 `inspectProcess`。測試不得呼叫 `setenv`／`unsetenv`。
- 程式碼註解與使用者看到的文字用繁體中文（台灣用語）；簡單函式不寫註解；改名後檔案裡寫死「任務」的註解，若現在也適用 Tab agent，一併改寫。
- 每個 task 的 commit 只 `git add` 自己動到的檔案（不用 `git add -A`／`git add .`）；訊息格式 `Type(Scope): Subject`，body 條列，結尾 `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`。不 push。要在 main 還是 worktree 執行，開始前問使用者。
- 同一個 repo 可能有其他 splex session（例如 `splex-07`）：開始改程式前，以及每次 `xcodebuild` 與 commit 前，用 ListAgents 確認；有人在改同一批檔案就先 SendMessage 協調，對方沒回覆不當成同意。`UI/WorkspaceContentViewController.swift`（Task 10）動之前特別確認。

## Review Focus

1. **使用者在 Tab agent 窗格按「重新啟動終端機」**：新 Session 必須是一般 shell，不能再帶一次 `SPLEX_TASK_PROMPT` 重跑 agent（`SessionLaunch` 只套用第一次啟動）。→ Task 2 `testRestartingTabAgentPaneDoesNotReplayPrompt`。
2. **在路徑含空白與中文的目錄執行 `tab new`**（例如 `/w/我的 app`）：終端機開在原路徑、紀錄存標準化路徑，codex 同目錄與 `tabAgents(under:)` 照樣比對得到。→ Task 7 `testDirectoryWithSpacesAndCJKIsTrackedCanonically`。
3. **描述剛好 64 KiB**：不能因為 Splex 在後面附加的說明段落而被判超過上限；agent 拿到完整描述＋段落。→ Task 8 `testPromptOfExactly64KiBIsAccepted`。
4. **`tab wait` 等待期間使用者把那個 Tab 關掉**：下一輪刷新就返回，該 ID 列在 `gone`，結束碼 0，不會等到逾時。→ Task 8 `testClosingTabDuringWaitReportsGone`。
5. **`tab wait` 同一個 ID 給大小寫兩種拼法，或給已關閉的小寫 ID**：只算一個；`gone` 照呼叫端第一次的拼法回。→ Task 8 `testTabWaitKeepsCallerSpellingForGone`。

---

### Task 1: Tab agent 紀錄、說明段落與存檔對帳

**Files:**
- Create: `Workspace/TabAgentModel.swift`、`Workspace/TabAgentBrief.swift`
- Modify: `Workspace/WorkspaceModels.swift`（`WorkspaceDocument`）、`Workspace/WorkspaceManager.swift`（紀錄讀寫、`commit`、`normalizedForLaunch`）
- Test: `Tests/SplexTests/TabAgentModelTests.swift`（新）、`Tests/SplexTests/WorkspaceManagerTests.swift`、`Tests/SplexTests/WorkspaceIntegrationTests.swift`

**Interfaces:**
- Produces:
  - `enum TabAgentIDTag {}`、`typealias TabAgentID = TypedID<TabAgentIDTag>`。
  - `struct TabAgentModel: Codable, Equatable, Identifiable, Sendable { let id: TabAgentID; let paneID: PaneID; let name: String; let agentType: TaskAgent; let workingDirectory: String; let origin: TaskOrigin; let createdAt: Date }`。`workingDirectory` 是 `WorkspaceManager.canonicalPath` 之後的路徑；不存描述。`TaskAgent` 不是 `Codable`：手寫 `init(from:)`／`encode(to:)`，`agentType` 以 rawValue 讀寫，**不認得時 throw**（交給 `LossyArray` 整筆丟棄，spec 6.1；和 `TaskModel` 的「不認得當 claude」不同）。
  - `enum TabAgentBrief { static func launchPrompt(description: String, name: String) -> String }`：回傳 `description + "\n\n" + "（Splex）你是 Tab agent「\(name)」，由同一個目錄裡的另一個 agent 開啟；這個目錄可能同時有其他 agent 在改檔案。描述另有指示時以描述為準。"`。
  - `WorkspaceDocument.tabAgents: LossyArray<TabAgentModel>? = nil`（放在 `collapsedProjectIDs` 之後；不改 `schemaVersion`）。
  - `WorkspaceManager`：`var tabAgents: [TabAgentModel]`（`document.tabAgents?.elements ?? []`）、`func tabAgent(_ id: TabAgentID) -> TabAgentModel?`、`func addTabAgent(_ tab: TabAgentModel)`（附加後 `commit([])`）。
  - `private static func dropOrphanTabAgents(in document: inout WorkspaceDocument)`：移除 `paneID` 不在任何 Workspace 任何 Tab 的 `paneSessions` 裡的紀錄；清空時寫回 `nil`。`commit` 的**第一行**（`autosaver?.scheduleSave` 之前）與 `normalizedForLaunch` 都呼叫它（spec 6.6）。

- [ ] **Step 1: 寫失敗的測試**（`TabAgentModelTests`）
  - `testLaunchPromptAppendsParagraphWithName`：`TabAgentBrief.launchPrompt(description: "補測試", name: "write-tests")` 等於 `"補測試\n\n（Splex）你是 Tab agent「write-tests」，由同一個目錄裡的另一個 agent 開啟；這個目錄可能同時有其他 agent 在改檔案。描述另有指示時以描述為準。"`。
  - `testTabAgentRoundTrips`：`agentType: .codex` 的紀錄 encode 後含 `"agentType":"codex"`，解碼後 `==` 原值。
  - `testDocumentWithoutTabAgentsDecodes`：沒有 `tabAgents` 鍵的 `WorkspaceDocument` JSON 解碼成功、`tabAgents == nil`。
  - `testBrokenTabAgentDropsOnlyThatRecord`：文件有一個 Workspace 與兩筆紀錄，第二筆 `"agentType":"copilot"`；解碼後 Workspace 還在、`tabAgents?.elements.count == 1`。
- [ ] **Step 2: 寫失敗的測試**（`WorkspaceManagerTests`）：用 `newTab` 開出窗格，再 `addTabAgent` 一筆指向那個窗格的紀錄。
  - `testClosingTabDropsTabAgentRecord`、`testClosingPaneDropsTabAgentRecord`、`testDeletingWorkspaceDropsTabAgentRecord`：操作後 `tabAgents` 是空的。
  - `testTransferKeepsTabAgentRecord`：把窗格 `transfer` 到另一個 Workspace，紀錄還在。
  - `testLaunchDropsOrphanTabAgents`：用含一筆孤兒紀錄（PaneID 不存在）與一筆有效紀錄的文件建 `WorkspaceManager`，`tabAgents` 只剩有效的那筆。
- [ ] **Step 3: 寫失敗的測試**（`WorkspaceIntegrationTests`）`testClosedTabAgentIsNotSaved`：用真的 `WorkspaceAutosaver`（`delay: 0`，存到暫存目錄，比照同檔既有寫法等寫入完成），`closeTab` 後從 `WorkspaceRepository` 讀回的文件沒有那筆紀錄。
- [ ] **Step 4: 執行確認失敗**：跑測試 `TabAgentModelTests`、`WorkspaceManagerTests`、`WorkspaceIntegrationTests` → 編譯錯誤（`TabAgentModel` 不存在）。
- [ ] **Step 5: 實作** Interfaces 列的型別與方法。
- [ ] **Step 6: 執行確認通過**：同 Step 4 的三個類別，`** TEST SUCCEEDED **`。
- [ ] **Step 7: Commit** `Feat(Workspace): Store tab agent records with workspaces`。

### Task 2: `WorkspaceManager` 的背景 Tab 與 Tab agent 查詢

**Files:**
- Modify: `Workspace/WorkspaceManager.swift`
- Test: `Tests/SplexTests/WorkspaceManagerTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `TabAgentModel`、`tabAgents`、`addTabAgent`。
- Produces:
  - `enum TabLaunchFailure: Error, Equatable { case workspaceNotFound; case sessionFailed(String) }`（`sessionFailed` 帶 `SessionMetadata.failureReason`，沒有時空字串）。
  - `func openBackgroundTab(in workspaceID: WorkspaceID, workingDirectory: String, launch: SessionLaunch) -> Result<AgentPane, TabLaunchFailure>`：Tab 附加在最後；不改 `selectedTabID`（只有原本是 nil 時才選它），不改 `selectedWorkspaceID`；啟動後 `sessions.isLive` 為 false 就在內部移除該 Tab 與它的 `SessionMetadata`。成功與失敗都只 `commit([.content(workspaceID)])` 一次（spec 4.2、Ruling 15）。
  - 私有 `addTab(to:workingDirectory:launch:selects: Bool = true)`：`selects == false` 時照上一條的選取規則。
  - `struct TabAgentLocation: Equatable { let workspaceID: WorkspaceID; let workspaceName: String; let tabNumber: Int; let sessionID: SessionID }`；`func location(ofTabAgent tab: TabAgentModel) -> TabAgentLocation?`（`tabNumber` 是 Tab 在 `workspace.tabs` 的索引＋1）。
  - `func agentPane(ofTabAgent tab: TabAgentModel) -> AgentPane?`：位置存在、Session 活著而且 `codingAgent == tab.agentType.codingAgent` 才回傳（spec 4.3）。
  - `func tabAgents(under path: String) -> [TabAgentModel]`：兩邊都經 `canonicalPath`，相等或以 `canonical + "/"` 開頭。
  - `func status(ofWorkspaceExcludingTabAgents workspaceID: WorkspaceID) -> SessionStatus?`：和 `status(ofWorkspace:)` 相同，但略過 Tab agent 窗格（spec 4.3、Ruling 1）。
  - `func directoryExists(atPath path: String) -> Bool`：回傳注入的 `directoryExists(path)`（handler 檢查 `cwd` 用）。
  - `agentPane(running:in:)` 跳過 PaneID 屬於 Tab agent 紀錄的窗格。

- [ ] **Step 1: 寫失敗的測試**
  - `testBackgroundTabKeepsSelection`：Workspace A 選取中、A 的第一個 Tab 選取中；`openBackgroundTab(in: A, …)` 後 Tab 數 +1、新 Tab 在最後、`selectedTabID` 與 `selectedWorkspaceID` 都沒變；假引擎最後一個 Session 的設定 `command`／`environment` 等於傳入的 `SessionLaunch`。
  - `testBackgroundTabCommitsOnce`：記錄 `onChange`，呼叫後收到的 `.content(A)` 剛好一次（成功與 `failNextSession` 失敗兩種情況都驗）。
  - `testBackgroundTabRollsBackWhenSessionFails`：`engine.failNextSession = true` → `.failure(.sessionFailed(_))`，Tab 數與 `sessions` 數都和呼叫前相同。
  - `testBackgroundTabSelectsWhenNothingSelected`：`selectedTabID` 為 nil 的 Workspace，開完後選到新 Tab。
  - `testAgentPaneOfTabAgentNeedsSameAgentInForeground`：前景 `codingAgent` 為 nil → nil；設成 `.codex` 而紀錄是 claude → nil；設成 `.claude` → 回傳該窗格。
  - `testTabAgentSurvivesSessionRestart`：`restartSession(in: pane, …)` 後新 Session 設 `codingAgent = .claude`，`agentPane(ofTabAgent:)` 回傳新的 SessionID、PaneID 不變。
  - `testLocationFollowsTransfer`：位置是 A 的第 2 個 Tab；`transfer` 到 B 成為 B 的第 3 個 Tab 後，`location` 回報 B 的名稱與 3。
  - `testAgentPaneRunningSkipsTabAgentPanes`：同一 Workspace 兩個 claude 窗格，作用中的那個是 Tab agent → `agentPane(running: .claude, in:)` 回傳另一個；只剩 Tab agent 時回 nil。
  - `testWorkspaceStatusExcludingTabAgents`：Workspace 的一般窗格在 shell 閒置、Tab agent 窗格有前景程式 → `status(ofWorkspace:)` 是 `.running`、`status(ofWorkspaceExcludingTabAgents:)` 是 `.idle`。
  - `testTabAgentsUnderPath`：紀錄目錄為 `/w/app`、`/w/app/sub`、`/w/app-2` 時，`tabAgents(under: "/w/app")` 只回前兩筆；另用暫存目錄建一個 symlink 指向 worktree，用 symlink 路徑開的紀錄也算在 worktree 底下。
  - `testRestartingTabAgentPaneDoesNotReplayPrompt`（Review Focus 1）：`openBackgroundTab` 帶 `SPLEX_TASK_PROMPT` 的 launch，`restartSession` 後假引擎新 Session 的設定 `command` 是 nil、`environment["SPLEX_TASK_PROMPT"]` 是 nil。
- [ ] **Step 2: 執行確認失敗**：跑測試 `WorkspaceManagerTests` → 編譯錯誤。
- [ ] **Step 3: 實作** Interfaces 列的方法。Tab agent 窗格集合由 `Set(tabAgents.map(\.paneID))` 即時算，不另外快取。
- [ ] **Step 4: 執行確認通過**：跑測試 `WorkspaceManagerTests`、`ReviewFeedbackDeliveryTests`、`TaskCheckCoordinatorTests`（`agentPane(running:)` 的既有呼叫端不受影響）。
- [ ] **Step 5: Commit** `Feat(Workspace): Open background tabs and locate tab agent panes`。

### Task 3: 協定、依指令解碼與輸出

**Files:**
- Modify: `Shared/ControlProtocol.swift`、`Shared/ControlClient.swift`、`Shared/ControlCommandLine.swift`（只動輸出部分）、`Tools/SplexCLI/main.swift`、`Control/ControlCommandHandler.swift`（只加暫時分支）
- Test: `Tests/SplexTests/ControlProtocolTests.swift`、`Tests/SplexTests/ControlCommandLineTests.swift`，以及改用 `decode(_:for:)` 的 `ControlSocketTestSupport.swift`、`ControlServiceAssemblyTests.swift`、`SplexCLIEndToEndTests.swift`

**Interfaces:**
- Produces（全部在 `Shared/`）：
  - `struct TabNewArguments: Sendable, Equatable { var name: String; var prompt: String; var agentType: TaskAgent }`。
  - `ControlCommand` 新增 `case tabNew(TabNewArguments)`、`case tabList`、`case tabStatus(id: String)`、`case tabWait(ids: [String], timeout: Int)`；`wireName` 為 `tab.new`／`tab.list`／`tab.status`／`tab.wait`；參數鍵同 spec 4.5（`tab.new` 的 `agentType` 必填，缺少或不認得時解碼失敗）；`var isWait: Bool`（`.taskWait`、`.tabWait` 為 true）。
  - `struct ControlTabAgentSummary: Codable, Sendable, Equatable { var id: String; var name: String; var agentType: TaskAgent; var workingDirectory: String; var workspaceName: String; var tabNumber: Int?; var agent: String?; var reason: String?; var openedBy: OpenedBy?; var createdAt: Date }`：編碼規則同 `ControlTaskSummary`（nil 明確寫 `null`、`createdAt` 精確到秒的字串、`agentType` 不認得時解碼失敗）。時間的格式化與解析抽成 `ControlTaskSummary` 與它共用的 private helper。
  - `struct ControlTabCreated: Codable, Sendable, Equatable { var tab: ControlTabAgentSummary; var next: String?; var note: String }`（`next` 為 nil 時寫 `null`）。
  - `struct ControlTabWaitResult: Codable, Sendable, Equatable { var tabs: [ControlTabAgentSummary]; var gone: [String]; var timedOut: Bool }`。
  - `ControlResponse` 新增 `case tabCreated(ControlTabCreated)`、`case tabAgent(ControlTabAgentSummary)`、`case tabAgents([ControlTabAgentSummary])`（`{"tabs":[…]}`）、`case tabWait(ControlTabWaitResult)`；改成 `Encodable, Sendable, Equatable`，**移除** `init(from:)`；新增 `static func decode(_ line: Data, for command: ControlCommand) throws -> ControlResponse`：`ok == false` 一律解成 `.failure`（不認得的錯誤碼當 `.internal`，同現在），否則依指令：`taskNew`／`taskStatus` → `.task`、`taskList` → `.tasks`、`taskWait` → `.wait`、`tabNew` → `.tabCreated`、`tabStatus` → `.tabAgent`、`tabList` → `.tabAgents`、`tabWait` → `.tabWait`。
  - `ControlProtocol.cliVersion = "0.3.0"`。
  - `ControlClient.send` 以 `ControlResponse.decode(_:for: request.command)` 解碼。
  - `ControlCommandLine.render(_:json:)` 處理四個新 case（spec 4.4）：
    - `.tabCreated`／`.tabAgent`：一行一個 `key<TAB>value`，依序 `id`、`name`、`agentType`、`workingDirectory`、`workspace`、`tab`、`agent`、`reason`、`openedBy`、`createdAt`；`.tabCreated` 再加 `next`（非 nil 才印）與 `note`。
    - `.tabAgents`：表頭 `id name agent reason workspace tab openedBy agentType`（tab 分隔）。
    - `.tabWait`：同 `.tabAgents` 的表，加 `gone<TAB><ID><TAB>已不在（窗格已關閉，或 ID 有誤；用 splex tab list 查）`；逾時時 stderr 為 `splex: 等待逾時，上面是每個 Tab agent 當下的狀態；要繼續等就再執行一次同樣的 wait。\n`。
    - 結束碼：前三個 0；`.tabWait` 逾時 4、否則 0。
  - `static func userActionAdvice(_ noun: String) -> String`（原常數參數化，task 版傳 `"任務"`，文字和現在逐字相同）。
  - `static func tabAgentHints(id: String, agentType: TaskAgent, workspaceName: String, tabNumber: Int) -> (next: String?, note: String)`（App 的 handler 組 `tab.new` 回應時呼叫，Task 8）：claude 的 `next` 是 `splex tab wait \(id) --timeout 540`，`note` 依序串接（中間不加分隔）：
    1. `新 Tab 和你在同一個目錄、沒有隔離；要隔離請用 splex task new。`
    2. `它的回覆只顯示在它自己的 Tab，CLI 讀不到；需要結果時，請在描述裡指定 repo 外的結果檔（例如 $TMPDIR 底下），wait 返回後再讀。`
    3. `在 Claude Code 裡請用背景執行 wait，或讓 --timeout 小於 Bash 工具的逾時，逾時（結束碼 4）後再呼叫一次。前景執行時請把 Bash 工具的 timeout 設成 600000（10 分鐘），--timeout 用 540。` ＋ `userActionAdvice("Tab agent")`
    4. `回報時請告訴使用者是 \(workspaceName) 的第 \(tabNumber) 個 Tab；用完後請提醒使用者關掉那個 Tab，才會釋出名額。`

    codex 的 `next` 是 nil，`note` 是 1、2、4 再接 `codex 在等授權時 Splex 看不出來，wait 可能等到逾時；需要時用 splex tab status \(id) 查詢。`
- `Control/ControlCommandHandler.swift` 的 `handle` 對四個 `tab` 指令暫時回 `.failure(.unsupported, "這個版本的 Splex 還不支援 \(request.command.wireName)")`，Task 8 取代。

- [ ] **Step 1: 寫失敗的測試**（`ControlProtocolTests`）
  - `testTabRequestsRoundTrip`：四種 `tab` 指令 encode 再 decode 都相等；`tab.new` 的 `arguments` 是 `{"agentType":"claude","name":…,"prompt":…}`。
  - `testTabNewWithoutAgentTypeFailsToDecode`、`testUnknownTabCommandIsUnsupported`（`"tab.close"` → `ControlDecodingError.unsupportedCommand("tab.close")`）。
  - `testTabResultsRoundTripThroughDecodeForCommand`：四種新結果各自 encode 後，以對應指令 `decode(_:for:)` 得回原值。
  - `testTabSummaryWritesNullsAndSecondPrecision`：`agent`／`reason`／`openedBy`／`tabNumber` 為 nil 的摘要，JSON 這四個鍵都是 `NSNull`，`createdAt` 是 `"2026-11-17T10:00:00Z"`。
  - `testTabCreatedWritesNullNextForCodex`：`next == nil` 時 JSON 有 `"next":null`。
  - `testTaskResponsesAreByteForByteUnchanged`：`.task`、`.tasks`、`.wait`、`.failure` 的編碼字串和改動前（把目前輸出寫成測試裡的字面字串）完全相同。
  - `testFailureDecodesForAnyCommand`：同一行 `{"ok":false,…}` 用 `.taskList` 與 `.tabWait` 解都是同一個 `.failure`。
  - 既有 `testCreatedAtWithFractionalSecondsDecodes` 改用 `ControlResponse.decode(_:for: .taskStatus(id: "X"))`。
- [ ] **Step 2: 寫失敗的測試**（`ControlCommandLineTests`）
  - `testRenderTabCreatedForClaudePrintsNextAndNote`：欄位順序與 spec 4.4 範例相同（`tab` 列為 `3`），最後兩列是 `next` 與 `note`，`note` 含 `第 3 個 Tab`。
  - `testRenderTabCreatedForCodexHasNoNext`：沒有 `next` 列，`note` 以 `codex 在等授權時` 那句結尾。
  - `testRenderTabStatusHasNoNextOrNote`。
  - `testRenderTabWaitGoneAndTimeout`：`gone` 列文字逐字、逾時結束碼 4 且 stderr 含 `每個 Tab agent 當下的狀態`、不含 `任務`。
  - `testTabAgentHintsUseTabWording`：claude 版 `note` 含 `若 wait 返回時有 Tab agent 是 waiting` 而不含 `任務`；`userActionAdvice("任務")` 等於改動前的常數字串。
- [ ] **Step 3:** 把 `ControlSocketTestSupport.readResponse` 改成 `readResponse(for command: ControlCommand = .taskList, …)`，`ControlServiceAssemblyTests.send`、`SplexCLIEndToEndTests` 與 `ControlCommandLineTests` 裡的 `JSONDecoder().decode(ControlResponse.self, …)` 改成 `ControlResponse.decode(_:for:)`（指令用該測試送出的那個）。
- [ ] **Step 4: 執行確認失敗**：跑測試 `ControlProtocolTests`、`ControlCommandLineTests` → 編譯錯誤。
- [ ] **Step 5: 實作** Interfaces 列的型別與函式；`main.swift` 不必改呼叫（`ControlClient` 已拿得到 `request.command`），只確認 `.request` 分支照舊呼叫 `render(_:json:)`。
- [ ] **Step 6: 執行確認通過**：跑測試 `ControlProtocolTests`、`ControlCommandLineTests`、`ControlClientTests`、`ControlServerTests`、`ControlServiceAssemblyTests`、`SplexCLIEndToEndTests`；再跑一次 `xcodebuild … build` 確認 CLI target 編得過。
- [ ] **Step 7: Commit** `Feat(Control): Add tab agent requests and decode responses by command`。

### Task 4: CLI 的 `tab` 子指令與說明

**Files:**
- Modify: `Shared/ControlCommandLine.swift`（解析與說明部分）
- Test: `Tests/SplexTests/ControlCommandLineTests.swift`

**Interfaces:**
- Consumes: Task 3 的 `ControlCommand.tab*`、`TabNewArguments`、`userActionAdvice(_:)`。
- Produces:
  - 私有 `enum CommandGroup: String { case task, tab }`，帶 `noun`（`"任務"`／`"Tab agent"`）；`usage(_:group:command:)` 產生 `用法見 splex <group> <command> --help`。
  - `tab new` 允許 `--name`、`--prompt`、`--prompt-file`、`--agent`；`--base`／`--repo` 走既有的「`tab new 不接受 --base`」錯誤。`list`／`status`／`wait` 的規則同 `task`。
  - 名稱與描述規則同 `task`（共用驗證），但 tab 版的錯誤訊息不提英文與 branch：缺 `--name` 時 `必須用 --name 給 Tab agent 名稱（例如 --name write-tests）。`；缺描述時 `必須用 --prompt 或 --prompt-file 給 Tab agent 的描述。`；描述空白時 `描述是空白。`；三者都接 tab 版 heredoc 範例（`splex tab new --name write-tests --prompt-file - <<'EOF'` / `幫 LoginViewModel 補單元測試；只改 Tests/ 底下的檔案，不要 commit。` / `EOF`）。數量錯誤訊息用 `Tab agent ID`（例：`tab wait 至少要給一個 Tab agent ID`）。
  - `helpTopic` 接受 `task`／`tab` 開頭；`commandHelp("tab new"|"tab list"|"tab status"|"tab wait")` 回 tab 版說明。
  - `helpText` 開頭改成同時介紹兩種分工並各附一行「什麼時候用」；`usageLines` 加四行 tab 用法；新增 tab 的四個說明段落；`allowlistSection` 加 `Bash(splex tab list:*)`、`Bash(splex tab status:*)`、`Bash(splex tab wait:*)` 與「`tab new` 保留詢問」。tab 段落必須涵蓋 spec 4.7 每一條（同目錄沒有隔離、分工、不要 commit／`git stash`／`checkout`／`reset`／全專案格式化、避免同時 build、repo 外結果檔、回覆 CLI 讀不到、背景 wait、回報「<Workspace> 第 N 個 Tab」、Tab 由使用者關閉才釋出名額、任務 worktree 裡的 Tab agent 會讓任務檢查等它、任務 ID 與 Tab agent ID 不能混用、`tab new` 中途被中斷先 `splex tab list` 再決定）。

- [ ] **Step 1: 寫失敗的測試**
  - `testParsesTabCommands`：`tab new --name n --prompt p` → `.tabNew(TabNewArguments(name: "n", prompt: "p", agentType: .claude))`；`--agent codex`；`tab list`；`tab status X`；`tab wait A B A --timeout 0` → `.tabWait(ids: ["A","B"], timeout: 0)`。
  - `testTabNewRejectsBaseAndRepo`：訊息含 `tab new 不接受 --base` 與 `用法見 splex tab new --help`。
  - `testTabNewNameErrorDoesNotSuggestEnglish`：缺 `--name` 的訊息逐字等於 Interfaces 的句子＋範例，不含 `英文`、`branch`。
  - `testTabErrorsSayTabAgent`：`tab wait`（沒有 ID）、`tab status`（兩個 ID）、超過 32 個 ID 的訊息含 `Tab agent ID`、不含 `任務`。
  - `testTabAgentAndTimeoutValidation`：`tab new --agent copilot` 是參數錯誤、訊息含 `--agent 只能是 claude、codex` 與 `用法見 splex tab new --help`；`tab wait X --timeout 86401` 的訊息含 `用法見 splex tab wait --help`。
  - `testTabHelpTopics`：`splex tab new --help` 回 tab new 段落；`tab wait --help` 含 `run_in_background`。
  - `testTabNewHelpCoversSpec47`：`commandHelp("tab new")` 同時含 `沒有隔離`、`git stash`、`$TMPDIR`、`CLI 讀不到`、`第 N 個 Tab`、`釋出名額`、`splex tab list`；`helpText` 含 `Bash(splex tab wait:*)`、`不能混用`。
  - `testTaskMessagesUnchanged`：抽三個既有 task 錯誤訊息（缺 `--name`、`task wait` 沒有 ID、`--timeout` 超出範圍）逐字比對改動前的字串。
- [ ] **Step 2: 執行確認失敗**：跑測試 `ControlCommandLineTests`。
- [ ] **Step 3: 實作** 上面的解析與說明。
- [ ] **Step 4: 執行確認通過**：跑測試 `ControlCommandLineTests`、`SplexCLIEndToEndTests`；`xcodebuild … build`。
- [ ] **Step 5: Commit** `Feat(Control): Parse splex tab commands and document them`。

### Task 5: `AgentStopState`（由 `TaskAgentState` 改名，加 Tab agent）

**Files:**
- Rename: `Control/TaskAgentState.swift` → `Control/AgentStopState.swift`、`Tests/SplexTests/TaskAgentStateTests.swift` → `Tests/SplexTests/AgentStopStateTests.swift`（`git mv`）
- Modify: `Control/ControlCommandHandler.swift`、`Control/TaskWaitCoordinator.swift`、`Control/ControlServiceAssembly.swift`、`Tests/SplexTests/ControlCommandHandlerTests.swift`（型別名稱）

**Interfaces:**
- Consumes: Task 1 的 `TabAgentModel`。
- Produces:
  - `@MainActor final class AgentStopState`，`Evaluation` 不變。
  - `init(agentPaneStatus: @escaping (TaskModel) -> AgentPaneStatus, workspaceStatus: @escaping (WorkspaceID) -> SessionStatus?, tabPaneStatus: @escaping (TabAgentModel) -> AgentPaneStatus = { _ in .none }, tabSessionStatus: @escaping (TabAgentModel) -> SessionStatus? = { _ in nil }, now: @escaping () -> Date = Date.init)`（前兩個標籤不變，既有呼叫端只改型別名稱）。
  - `func evaluate(_ task: TaskModel) -> Evaluation`（行為不變）、`func evaluate(_ tab: TabAgentModel) -> Evaluation`：
    - 時間規則與任務相同，`createdAt` 用 `tab.createdAt`；
    - `.none` 時 `tabSessionStatus(tab) == .running` → `starting`，reason `前景不是 \(tab.agentType.rawValue)（還在啟動，或已改跑別的程式）`；否則 `exited`，reason 和任務的 exited 相同；
    - `hasStopped` 只看 agent（沒有 `task.state` 那一項）。
  - 三份記憶改以 `private enum Key: Hashable { case task(TaskID), tab(TabAgentID) }` 為鍵；兩個 overload 共用一個 private 的規則函式（輸入：Key、`AgentPaneStatus`、agent 種類、`createdAt`、「啟動指令還在跑」、starting 的 reason）。

- [ ] **Step 1: `git mv` 兩個檔案**，把類別與測試類別改名，其餘測試內容不動。
- [ ] **Step 2: 寫失敗的測試**（`AgentStopStateTests`，用可變的 `tabPane`／`tabSession` 注入）
  - `testTabStartingWhileSessionRuns`：`tabPane = .none`、`tabSession = .running` → `agent == "starting"`、reason 逐字為 `前景不是 claude（還在啟動，或已改跑別的程式）`、`hasStopped == false`；推進 60 秒後 `hasStopped == true`。
  - `testTabExitedAtShell`：`tabSession = .idle` → `exited`、立即 `hasStopped`。
  - `testTabIdleAndWaitingFollowTaskRules`：`.idle` 建立未滿 15 秒且沒看過忙 → 未停；`.waiting("等你授權")` → 停、reason 為該文字；`.unknown` 30 秒後才停。
  - `testTaskAndTabMemoriesAreSeparate`：同一個 UUID 做出 `TaskID` 與 `TabAgentID`；任務先被評估成 busy（記成看過忙），Tab 隨後 `.idle`（建立 5 秒）→ Tab 仍未停。
  - `testTaskStartingIgnoresTabAgentPanes`（Ruling 1；`workspaceStatus` 改由 `WorkspaceManager.status(ofWorkspaceExcludingTabAgents:)` 提供，用 Task 2 的真 `WorkspaceManager` 組）：任務 Workspace 的任務窗格回到 shell、同 Workspace 有前景程式在跑的 Tab agent 窗格 → 任務是 `exited`；任務窗格仍在跑、Tab agent 窗格在 shell → 任務是 `starting`。
- [ ] **Step 3: 執行確認失敗**：跑測試 `AgentStopStateTests`。
- [ ] **Step 4: 實作** 上面的 overload 與 Key；`ControlServiceAssembly` 建 `AgentStopState` 時把 `workspaceStatus` 換成 `status(ofWorkspaceExcludingTabAgents:)`（Tab 的兩個 closure 留到 Task 8 接）。
- [ ] **Step 5: 執行確認通過**：跑測試 `AgentStopStateTests`、`ControlCommandHandlerTests`、`TaskWaitCoordinatorTests`、`ControlServiceAssemblyTests`。
- [ ] **Step 6: Commit** `Refactor(Control): Rename TaskAgentState to AgentStopState and evaluate tab agents`。

### Task 6: `AgentWaitCoordinator`（由 `TaskWaitCoordinator` 泛型化）

**Files:**
- Rename: `Control/TaskWaitCoordinator.swift` → `Control/AgentWaitCoordinator.swift`、`Tests/SplexTests/TaskWaitCoordinatorTests.swift` → `Tests/SplexTests/AgentWaitCoordinatorTests.swift`（`git mv`）
- Modify: `Control/ControlCommandHandler.swift`、`Control/ControlServiceAssembly.swift`、`Tests/SplexTests/ControlCommandHandlerTests.swift`

**Interfaces:**
- Produces:
  - `struct WaitOutcome<Summary: Sendable>: Sendable { var summaries: [Summary]; var gone: [String]; var timedOut: Bool }`。
  - `@MainActor final class AgentWaitCoordinator<Key: Hashable & Sendable & CustomStringConvertible, Summary: Sendable>`：
    - `typealias WaiterID = UUID`
    - `init(poll: @escaping (Key) -> (summary: Summary, hasStopped: Bool)?, now: @escaping () -> Date = Date.init, scheduleDeadline: @escaping (Date, @escaping @MainActor () -> Void) -> Void, activity: ActivityHolding)`（`poll` 回 nil 表示已不在，列入 `gone`，字串用 `Key.description`）
    - `func register(ids: [Key], timeout: TimeInterval) -> (WaiterID, Task<WaitOutcome<Summary>, Never>)`、`func check(now: Date)`、`func cancel(_ id: WaiterID)`（不存在的 ID 什麼都不做）
  - `ActivityHolding`、`ProcessActivityHolder` 搬到同一個檔案；activity 的 reason 改成 `"等待 splex wait"`。
  - 逾時排程移到 `enum WaitDeadline { nonisolated static func scheduleOnMainRunLoop(_ deadline: Date, _ fire: @escaping @MainActor () -> Void) }`（泛型型別上的 static 呼叫時要寫型別參數，所以獨立出來）。
  - handler 的 `waits` 改名 `taskWaits: AgentWaitCoordinator<TaskID, ControlTaskSummary>`；`startWait` 把 `WaitOutcome` 轉回 `ControlWaitResult(tasks: outcome.summaries, gone:, timedOut:)`。Assembly 的 `poll`：`{ id in tasks.task(id).map { task in let evaluation = agentState.evaluate(task); return (ControlCommandHandler.summary(of: task, evaluation: evaluation), evaluation.hasStopped) } }`（Task 8 換成 `AgentSummaries`）。

- [ ] **Step 1: `git mv` 兩個檔案**；既有 10 個測試改用 `poll`（`evaluated` 記錄改在 `poll` 裡記），斷言改看 `WaitOutcome.summaries`，測試意義不變。
- [ ] **Step 2: 寫失敗的測試** `testWorksWithTabAgentKeys`：`AgentWaitCoordinator<TabAgentID, String>`，一個已停、一個不存在 → 立即完成，`summaries == ["A"]`、`gone == [missing.description]`、`timedOut == false`；全部不存在 → 立即完成、`summaries` 為空、`timedOut == false`。逾時與取消的路徑和 Key 種類無關，由既有測試涵蓋。
- [ ] **Step 3: 執行確認失敗**：跑測試 `AgentWaitCoordinatorTests`。
- [ ] **Step 4: 實作** 泛型化；邏輯照搬（四條完成路徑都先從 `waiters` 移除）。
- [ ] **Step 5: 執行確認通過**：跑測試 `AgentWaitCoordinatorTests`、`ControlCommandHandlerTests`、`ControlServiceAssemblyTests`、`ControlServerTests`。
- [ ] **Step 6: Commit** `Refactor(Control): Generalize the wait coordinator over task and tab keys`。

### Task 7: `TabAgentLauncher`

**Files:**
- Create: `Control/TabAgentLauncher.swift`
- Test: `Tests/SplexTests/TabAgentLauncherTests.swift`（新）

**Interfaces:**
- Consumes: Task 1 的 `TabAgentModel`、`TabAgentBrief`、`addTabAgent`、`tabAgents`；Task 2 的 `openBackgroundTab`、`location(ofTabAgent:)`、`agentPane(ofTabAgent:)`；`TaskManager.launchCommand(for:)`、`TaskManager.promptEnvironmentKey`。
- Produces:
  - `struct TabAgentRequest: Equatable { let name: String; let prompt: String; let agentType: TaskAgent; let workingDirectory: String }`（名稱已驗證、目錄已確認存在，由 handler 負責）。
  - `enum TabAgentLaunchError: Error, Equatable { case limitReached([TabAgentModel]); case codexAlreadyRunning(directory: String); case launchFailed(String); case requesterWorkspaceMissing }`。
  - `@MainActor final class TabAgentLauncher { static let limit = 5; init(workspaces: WorkspaceManager, inspectProcess: @escaping (Int32) -> AgentProcess? = AgentProcess.inspect, now: @escaping () -> Date = Date.init); func launch(_ request: TabAgentRequest, by origin: TaskOrigin) throws(TabAgentLaunchError) -> TabAgentModel }`。
  - `launch` 依序（spec 6.3 第 4 步；整段不得有 `await`，spec 5）：
    1. `tabAgents.count >= limit` → `.limitReached(tabAgents 依 createdAt 排序)`。
    2. `agentType == .codex` 時，`canonicalPath(workingDirectory)` 符合下面任一 → `.codexAlreadyRunning(directory: 標準化路徑)`：(a) 任何 Workspace 裡活著、`codingAgent == .codex` 的 Session，`inspectProcess(foregroundProcessID)` 的工作目錄標準化後相同；(b) `agentType == .codex`、目錄相同的紀錄，`agentPane(ofTabAgent:) != nil` 或它的 Session 狀態（`status(of:in:)`）是 `.running`。
    3. `openBackgroundTab(in: origin.workspaceID, workingDirectory: request.workingDirectory, launch: SessionLaunch(command: TaskManager.launchCommand(for: agentType), environment: [TaskManager.promptEnvironmentKey: TabAgentBrief.launchPrompt(description: prompt, name: name)]))`；`.workspaceNotFound` → `.requesterWorkspaceMissing`，`.sessionFailed(r)` → `.launchFailed(r)`。
    4. 建 `TabAgentModel`（新 ID、`paneID` 取回傳的窗格、目錄存標準化路徑、`origin`、`createdAt: now()`），`addTabAgent`，回傳。

- [ ] **Step 1: 寫失敗的測試**（真的 `WorkspaceManager`＋`FakeTerminalEngine`，`directoryExists` 用集合；`inspectProcess` 用字典 pid → `AgentProcess`）
  - `testLaunchOpensTabWithPromptAndRecords`：回傳紀錄的 `paneID` 在請求者 Workspace 的最後一個 Tab；假引擎設定的 `command == TaskManager.launchCommand(for: .claude)`，`environment["SPLEX_TASK_PROMPT"] == TabAgentBrief.launchPrompt(description:name:)`；`tabAgents` 有這筆。
  - `testSixthLaunchIsRejected`：連開 5 個成功，第 6 個 `.limitReached` 帶 5 筆；手動 `newTab` 開的 Tab 不影響計數；關掉其中一個 Tab 後第 6 個成功。
  - `testNestedLaunchCountsTowardLimit`：以第一個 Tab agent 的窗格當 `origin` 再開，`tabAgents.count == 2`。
  - `testCodexRejectedWhenCodexRunsInSameDirectory`：別的 Workspace 有前景 codex（`foregroundProcessID = 42`，`inspectProcess[42]` 的目錄是同一路徑）→ `.codexAlreadyRunning`；目錄不同 → 成功；請求是 claude → 不檢查、成功。
  - `testCodexRejectedWhileEarlierCodexTabStillStarting`：先開一個 codex Tab agent（前景還不是 codex、Session 狀態 `.running`）→ 同目錄第二個 codex 被拒；把那個 Session 設成回到 shell（`isAtShellPrompt = true`、`codingAgent = nil`）後 → 成功。
  - `testFailedLaunchLeavesNoRecord`：`engine.failNextSession = true` → `.launchFailed(_)`，`tabAgents` 為空、Tab 數不變，之後還能開 5 個。
  - `testDirectoryWithSpacesAndCJKIsTrackedCanonically`（Review Focus 2）：在暫存目錄建 `我的 app` 子資料夾，以它開 claude → 假引擎設定的工作目錄是原路徑、紀錄 `workingDirectory == WorkspaceManager.canonicalPath(原路徑)`、`tabAgents(under: 原路徑)` 含這筆；再對同一目錄開 codex 兩次，第二次被拒。
- [ ] **Step 2: 執行確認失敗**：跑測試 `TabAgentLauncherTests`。
- [ ] **Step 3: 實作** `TabAgentLauncher`。
- [ ] **Step 4: 執行確認通過**：跑測試 `TabAgentLauncherTests`。
- [ ] **Step 5: Commit** `Feat(Control): Launch tab agents with limit and codex directory checks`。

### Task 8: handler 的 `tab` 指令、ID 種類檢查、等待路由與組裝

**Files:**
- Create: `Control/AgentSummaries.swift`
- Modify: `Control/ControlCommandHandler.swift`、`Control/ControlServer.swift`、`Control/ControlServiceAssembly.swift`、`Workspace/AgentMonitor.swift`、`UI/MainWindowController.swift`
- Test: `Tests/SplexTests/ControlCommandHandlerTests.swift`、`Tests/SplexTests/ControlServerTests.swift`、`Tests/SplexTests/ControlServiceAssemblyTests.swift`、`Tests/SplexTests/AgentMonitorTests.swift`

**Interfaces:**
- Consumes: Task 2 的 `location(ofTabAgent:)`、`tabAgents(under:)`、`directoryExists(atPath:)`；Task 3 的協定型別與 `tabAgentHints`；Task 5 的 `AgentStopState`；Task 6 的 `AgentWaitCoordinator`；Task 7 的 `TabAgentLauncher`。
- Produces:
  - `AgentMonitor.paneStatus(of task: TaskModel) -> AgentPaneStatus`（搬自 `MainWindowController.agentPaneStatus(of:)`，後者改成呼叫它）與 `AgentMonitor.paneStatus(ofTabAgent tab: TabAgentModel) -> AgentPaneStatus`（`AgentPaneStatus.resolve(pane: manager.agentPane(ofTabAgent:), activity:)`）；`MainWindowController.tabAgentPaneStatus(of:)` 轉呼叫後者。
  - `@MainActor final class AgentSummaries`：
    - `init(workspaces: WorkspaceManager, agentState: AgentStopState, tabPaneStatus: @escaping (TabAgentModel) -> AgentPaneStatus)`
    - `nonisolated static func taskSummary(of task: TaskModel, evaluation: AgentStopState.Evaluation?) -> ControlTaskSummary`（搬自 `ControlCommandHandler.summary(of:evaluation:)`，呼叫處跟著改）
    - `func task(_ task: TaskModel) -> (summary: ControlTaskSummary, hasStopped: Bool)`：`reason` 依 spec 6.7 加提示——`tabAgents(under: task.worktreePath)` 裡 `tabPaneStatus != .none` 的紀錄有 N 個時，接上 `這個 worktree 還有 N 個 Tab agent：` ＋ 每個 `\(workspaceName) 第 \(tabNumber) 個 Tab（\(agent)）` 以 `、` 串接（`agent` 是該 Tab agent 的評估結果）；原本有 reason 時用 `；` 接在後面。`hasStopped` 不受影響（Ruling 3）。
    - `func tab(_ tab: TabAgentModel) -> (summary: ControlTabAgentSummary, hasStopped: Bool)?`：位置不存在時 nil。
    - `func limitLine(_ tab: TabAgentModel) -> String`：`\(name)：\(workspaceName) 第 \(tabNumber) 個 Tab（\(agent)）`。
  - `ControlCommandHandler.init(registry:workspaces:tasks:summaries:taskWaits:tabWaits:launcher:refreshAgents:log:activity:)`（`agentState` 改由 `summaries` 持有）。
  - `ControlAuditEntry` 改為：`enum Kind: String { case task, tab }`；欄位依序 `kind`、`requester`、`openerWorkspaceName`、`peerPID`、`name`、`prompt`、`agentType`、`branch`、`outcome`、`var paneID: PaneID? = nil`。`LoggerControlAuditLog`：`task` 照現在的格式；`tab` 是 `tab.new requester=… opener=… peer=… name=… agentType=… pane=<PaneID 或 -> outcome=… prompt=<private>`。
  - `tab.new`（`openTab`，沒有 `await`）：名稱（共用 `validatedName`）→ 描述 > 64 KiB 回 `too_large`「描述超過 64 KiB。」→ `directoryExists(atPath: cwd)` 否則 `bad_request`「工作目錄不存在或不是資料夾：\(cwd)」→ `launcher.launch`；錯誤對應：
    - `.limitReached(tabs)` → `limit_reached`：`已有 5 個由 CLI 開啟的 Tab agent：` 換行接每筆 `limitLine`，最後一行 `請使用者關掉不用的 Tab 後再開`
    - `.codexAlreadyRunning(d)` → `invalid_draft`：`這個目錄已經有 codex 在跑（\(d)），Splex 分不出同一個目錄裡兩個 codex 的狀態；請改用 splex task new（另開 worktree）或 --agent claude。`
    - `.launchFailed(r)` → `internal`：`新 Tab 的終端機啟動失敗，已關閉這個 Tab：\(r)`
    - `.requesterWorkspaceMissing` → `internal`：`找不到請求者所在的 Workspace`

    成功回 `.tabCreated(ControlTabCreated(tab:, next:, note:))`（`next`／`note` 來自 `ControlCommandLine.tabAgentHints`）。每次通過授權都記一筆 `kind: .tab` 的稽核，成功時帶 `paneID`。
  - `tab.list` → `.tabAgents`（依 `createdAt` 排序）；`tab.status`：不是 UUID → `bad_request`「Tab agent ID 必須是完整的 UUID：\(id)」；是任務 ID → `bad_request`；找不到 → `not_found`「找不到 Tab agent \(id)（窗格可能已關閉）；用 splex tab list 查」。
  - ID 種類檢查（spec 4.6、Ruling 9）：`tab.status`／`tab.wait` 收到任務 ID → `\(IDs) 是任務 ID，請用 splex task status／wait`；`task.status`／`task.wait` 收到 Tab agent ID → `\(IDs) 是 Tab agent ID，請用 splex tab status／wait`。`IDs` 是全部用錯的 ID 依呼叫端拼法以 `、` 串接；`wait` 只要有一個用錯就整批拒絕。`tab.wait` 的數量錯誤是「tab.wait 需要 1–32 個 Tab agent ID。」。
  - `startWait`：`.taskWait` 交給 `taskWaits`、`.tabWait` 交給 `tabWaits`（回 `.tabWait(ControlTabWaitResult)`），兩者都先 `refreshAgents`、`gone` 照呼叫端拼法。`cancelWait(_:)` 對兩個 coordinator 都呼叫 `cancel`。
  - `ControlServer.dispatch` 以 `received.command.isWait` 決定走「登記＋斷線偵測」路徑。
  - `ControlServiceAssembly.start`：建 `AgentStopState`（Tab 的兩個 closure：`window.tabAgentPaneStatus(of:)`、`workspaces.location(ofTabAgent:).map { workspaces.status(of: $0.sessionID, in: $0.workspaceID) }`）、`AgentSummaries`、`taskWaits`（`poll: { tasks.task($0).map(summaries.task) }`）、`tabWaits`（`poll: { workspaces.tabAgent($0).flatMap(summaries.tab) }`）、`TabAgentLauncher`；`afterStatusRefresh` 兩個 coordinator 都 `check`。

- [ ] **Step 1: 改測試 setUp**：用新的 init 組 handler。`tabPaneStatus` 用可變屬性注入（預設 `.none`）；`AgentStopState` 的 `tabSessionStatus` 和 Assembly 一樣從 `workspaces.location(ofTabAgent:)` 取 `status(of:in:)`，所以假 Session 前景有程式時 Tab agent 是 `starting`。測試持有 `taskWaits`／`tabWaits` 以便直接呼叫 `check(now:)`。既有 22 個測試照舊通過的前提下再加以下測試。
- [ ] **Step 2: 寫失敗的測試**（`ControlCommandHandlerTests`）
  - `testTabNewOpensTabInRequesterWorkspace`：回 `.tabCreated`，`tab.workspaceName == "主控"`、`tabNumber == 2`、`agent == "starting"`，`next == "splex tab wait <ID> --timeout 540"`；使用者選取的 Tab 沒變；稽核一筆 `kind == .tab`、`paneID` 等於新窗格、`branch == nil`。
  - `testTabNewValidationCodes`：空白名稱 `invalid_draft`、超過 64 KiB `too_large`、不存在的 `cwd` `bad_request`；三種都有稽核。
  - `testPromptOfExactly64KiBIsAccepted`（Review Focus 3）：65,536 bytes 的描述 → 成功；假引擎環境變數是描述＋說明段落。
  - `testTabLimitMessageListsLocations`：先開 5 個，第 6 個的訊息逐字為 `已有 5 個由 CLI 開啟的 Tab agent：\n<name>：主控 第 2 個 Tab（starting）\n…\n請使用者關掉不用的 Tab 後再開`。
  - `testCodexSameDirectoryMessage`：訊息逐字同 Interfaces。
  - `testTabStatusAndList`：`tab.status` 回 `.tabAgent`；`tab.list` 依建立時間排序；關掉 Tab 後 `tab.status` 是 `not_found`、訊息含 `用 splex tab list 查`。
  - `testIDKindIsCheckedBothWays`：`tab.status <任務 ID>` 與 `task.status <Tab agent ID>` 都是 `bad_request` 並提示另一組指令；`tab.wait [Tab ID, 任務 ID1, 任務 ID2]` 整批拒絕、訊息同時列出兩個任務 ID。
  - `testTabWaitRoutesToTabCoordinator`：Tab agent `.waiting("等你授權")` → `startWait` 立即回 `.tabWait`，`tabs[0].agent == "waiting"`；`refreshCount` 增加 1。
  - `testCancelWaitReachesTabCoordinator`：Tab agent 忙碌中 `startWait(.tabWait)` 拿到 WaiterID，`cancelWait(id)` 後結果 `timedOut == true`。
  - `testClosingTabDuringWaitReportsGone`（Review Focus 4）：忙碌中開始等，`closeTab` 後呼叫 `tabWaits.check(now:)`（測試持有 coordinator）→ 結果 `gone == [ID]`、`timedOut == false`。
  - `testTabWaitKeepsCallerSpellingForGone`（Review Focus 5）：`ids: [lower, upper]`（同一個已關閉的 ID）→ `gone == [lower]`。
  - `testTaskReasonMentionsWorktreeTabAgents`：任務 worktree 底下有一個 `tabPaneStatus == .busy` 的 Tab agent → `task.status` 的 `reason` 含 `這個 worktree 還有 1 個 Tab agent：`；不在 worktree 的 Tab agent、或 `tabPaneStatus == .none` 時沒有這段；任務的 `agent` 與 `wait` 是否停下不受影響。
- [ ] **Step 3: 寫失敗的測試**
  - `ControlServerTests.testTabWaitIsCancelledWhenPeerDisconnects`：`.tabWait` 請求送出後 client 關閉，FakeHandler 收到 `cancelWait`（比照既有 task 版的測試）。
  - `ControlServiceAssemblyTests.testTabListOverSocket`：透過 socket 送 `tab.list` → `.tabAgents([])`。
  - `AgentMonitorTests.testTabAgentPaneStatusFollowsItsPane`：前景不是該 agent → `.none`；是而且 activity 為 busy → `.busy`。
- [ ] **Step 4: 執行確認失敗**：跑測試 `ControlCommandHandlerTests`、`ControlServerTests`、`ControlServiceAssemblyTests`、`AgentMonitorTests`。
- [ ] **Step 5: 實作** Interfaces 列的內容，並移除 Task 3 的暫時分支。
- [ ] **Step 6: 執行確認通過**：同 Step 4，加上 `AgentWaitCoordinatorTests`、`AgentStopStateTests`、`InspectorViewControllerTests`。
- [ ] **Step 7: Commit** `Feat(Control): Serve splex tab commands and route waits by kind`。

### Task 9: 任務檢查的 worktree 保護

**Files:**
- Modify: `Workspace/TaskCheckCoordinator.swift`、`UI/MainWindowController.swift`（建構時傳入兩個 closure）
- Test: `Tests/SplexTests/TaskCheckCoordinatorTests.swift`

**Interfaces:**
- Consumes: Task 2 的 `tabAgents(under:)`、`agentPane(ofTabAgent:)`；Task 8 的 `AgentMonitor.paneStatus(of:)`／`paneStatus(ofTabAgent:)`。
- Produces:
  - `TaskCheckCoordinator.init` 加 `agentPaneStatus: @escaping (TaskModel) -> AgentPaneStatus = { _ in .none }`、`tabAgentPaneStatus: @escaping (TabAgentModel) -> AgentPaneStatus = { _ in .none }`（放在 `makeRunner` 之後、`now` 之前）。`MainWindowController` 傳 `agentMonitor.paneStatus(of:)` 與 `paneStatus(ofTabAgent:)`。
  - 私有 `signaledTasks(session:agent:workspace:) -> [TaskModel]`：既有的任務 agent 訊號，加上「任務 worktree 底下有 Tab agent 紀錄的 `agentPane(ofTabAgent:)?.sessionID == session` 而且 `agentType.codingAgent == agent`」的任務。
  - `agentStartedTurn`：對每個 `signaledTasks` 記 `lastTurnSeenAt` 並照現在的規則標過期。
  - `agentAnswered`：對每個 `signaledTasks`，除了既有條件，還要 `!worktreeHasBusyAgent(task)` 才 `enqueue`；`worktreeHasBusyAgent` = `agentPaneStatus(task) == .busy` 或 `tabAgents(under: task.worktreePath)` 有任一個 `tabAgentPaneStatus == .busy`。

- [ ] **Step 1: 寫失敗的測試**（用既有的建構方式，`tabAgentPaneStatus` 以字典注入）
  - `testTabAgentTurnInWorktreeMarksResultStale`：任務有已完成的檢查結果；worktree 裡的 Tab agent 窗格送 `agentStartedTurn` → `status(of:)` 標成過期。
  - `testTaskAnswerWaitsForBusyTabAgent`：自動執行開著；任務 agent 回答完成時 worktree 裡的 Tab agent `.busy` → 沒有排入。
  - `testLastTabAgentAnswerStartsCheck`：接上一個情境，Tab agent 改成 `.idle` 並送 `agentAnswered` → 排入並開始檢查。
  - `testTabAgentOutsideWorktreeIsIgnored`：工作目錄不在 worktree 的 Tab agent `.busy`、送訊號 → 任務照現在的規則（回答完成就排入，不標過期）。
- [ ] **Step 2: 執行確認失敗**：跑測試 `TaskCheckCoordinatorTests`。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 執行確認通過**：跑測試 `TaskCheckCoordinatorTests`、`TaskCheckRunnerTests`。
- [ ] **Step 5: Commit** `Feat(Workspace): Hold task checks while tab agents work in the worktree`。

### Task 10: 任務列與合併 sheet 的提示

**Files:**
- Modify: `UI/TaskBarView.swift`、`UI/TaskMergeSheet.swift`、`UI/WorkspaceContentViewController.swift`、`UI/MainWindowController.swift`
- Test: `Tests/SplexTests/TaskBarTests.swift`、`Tests/SplexTests/TaskMergeSheetTests.swift`

**Interfaces:**
- Consumes: Task 8 的 `AgentMonitor.paneStatus(ofTabAgent:)`；Task 2 的 `tabAgents(under:)`。
- Produces:
  - `MainWindowController.activeTabAgentCount(inWorktreeOf task: TaskModel) -> Int`：`tabAgents(under: task.worktreePath)` 裡 `paneStatus(ofTabAgent:) != .none` 的數量（和 Task 8 `reason` 提示同一個條件）。
  - `TaskBarContext` 加 `var worktreeTabAgents: Int = 0`（既有建構呼叫不必改）；`WorkspaceContentViewController` 加 `var taskWorktreeTabAgents: (TaskModel) -> Int = { _ in 0 }`，`reloadTaskBar` 帶入；`MainWindowController` 設定它。
  - `TaskBarView.nextStep(for:status:worktreeTabAgents: Int = 0)`：任務 `.working`、`worktreeTabAgents > 0`、而且原本會是 `下一步：審閱（⌥⌘R）`（`.idle`）或 `沒有執行中的 …，可以審閱`（`.none`）時，改回 `Tab agent 還在這個 worktree 工作`；其他組合不變。
  - `TaskMergeSheet.tabAgentWarning(count: Int) -> String?`：0 回 nil，否則 `這個 worktree 還有 \(count) 個 Tab agent 開著；合併後 worktree 會被刪除，它們還沒存到合併內容裡的改動會遺失。`；`present` 加參數 `tabAgentWarning: String? = nil`，有值時在 `note` 之後多一行（樣式同 `checkLine`）；合併按鈕照常可按。`MainWindowController` 開 sheet 時傳 `tabAgentWarning(count: activeTabAgentCount(inWorktreeOf: task))`。

- [ ] **Step 1: 寫失敗的測試**
  - `TaskBarTests.testWorktreeTabAgentReplacesReviewHint`：`.working` 配 `.idle`／`.none`，`worktreeTabAgents: 1` → `Tab agent 還在這個 worktree 工作`；`worktreeTabAgents: 0` → 原句子；`.busy` 配 1 → 仍是 `claude 在做，等它做完再審閱`。
  - `TaskMergeSheetTests.testTabAgentWarningText`：`tabAgentWarning(count: 0) == nil`、`count: 2` 的字串逐字。
- [ ] **Step 2: 執行確認失敗**：跑測試 `TaskBarTests`、`TaskMergeSheetTests`。
- [ ] **Step 3: 實作**（改 `WorkspaceContentViewController.swift` 前依 Global Constraints 先確認其他 session）。
- [ ] **Step 4: 執行確認通過**：跑測試 `TaskBarTests`、`TaskMergeSheetTests`、`TerminologyTests`；再跑 `xcodebuild … build` 確認 `WorkspaceContentViewController` 的接線編得過。
- [ ] **Step 5: Commit** `Feat(UI): Warn about tab agents still working in a task worktree`。

### Task 11: README、全套測試與實機驗收

**Files:**
- Modify: `README.md`（CLI 用法一節）

- [ ] **Step 1: 寫 README**：在 `splex task` 表格後加 `splex tab` 四個指令的表格、一段 heredoc 範例（同 spec 4.4），以及「任務還是 Tab」：要隔離、之後審閱合併用 `task new`；要在同一份檔案上分頭做事用 `tab new`，並提醒結果檔放 repo 外、用完關 Tab。
- [ ] **Step 2: 跑全套**：`xcodebuild … test`（不加 `-only-testing`）→ `** TEST SUCCEEDED **`，XCTest 與 Swift Testing 0 失敗。若出現記憶裡記過的偶發失敗（`TaskCheckRunner`、SSH 狀態列），單獨重跑該類別確認。
- [ ] **Step 3: Commit** `Docs: Document splex tab commands in the README`。
- [ ] **Step 4: 實機驗收**：照 spec 第 9 節 11 步，用 Debug 版（依 `splex-ui-verification` 記憶：離屏截圖、Debug CLI 帶 `SPLEX_SOCKET`）。每一步記下指令、輸出與截圖路徑；失敗的步驟回報使用者，不在驗收中順手改程式。
