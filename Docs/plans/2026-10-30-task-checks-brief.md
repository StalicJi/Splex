# 任務自動檢查與任務簡報實作計畫

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** agent 回答完成且 worktree 有新變更時，Splex 在任務 worktree 依序跑 Project 設定的檢查，結果顯示在任務列、Sidebar、審閱簡報面板與合併 sheet；任務多了驗收條件，連同檢查清單送給 agent，失敗輸出可併入審閱意見一鍵貼回。

**Architecture:** 資料放在既有的 `workspaces.json`（`ProjectModel.checkSettings`）與 `tasks.json`（`TaskModel` 三個新欄位）。`TaskCheckRunner` 只負責跑程序；`TaskCheckCoordinator`（`@MainActor`）負責觸發、每個 Project 一條佇列、過期與「檢查改了檔案」判斷，是畫面讀取檢查狀態的唯一來源（`status(of:)`），只在步驟邊界透過 `TaskManager` 寫入 `lastCheck`。`AgentMonitor` 把「回答完成」與「正在工作」連同 SessionID 與 CodingAgent 轉給 coordinator；UI 一律經 `TaskCheckSummary` 呈現。

**Tech Stack:** Swift 6（嚴格並行）、AppKit、XCTest、Xcode synchronized groups（新檔不必改 `project.pbxproj`）。

**Spec:** `Docs/specs/2026-10-30-task-checks-brief-design.md`（以下以「spec 5.2」這種寫法引用章節）；互動畫面 https://claude.ai/artifact/3AYPrQLZhzknnAcKnmQGcV

## Global Constraints

- 測試指令（`<類別>` 換成測試類別；多個就重複 `-only-testing`）：
  `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer && xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' test -only-testing:SplexTests/<類別>`，通過時輸出含 `** TEST SUCCEEDED **`。
- spec 拍板的數值：尾段 40 行、上限 8 KB；log 單檔上限 20 MB；逾時 1～120 分鐘、預設 15；停止時 SIGTERM 後 5 秒 SIGKILL；主程序結束後最多再讀 1 秒輸出；名稱在短句裡最多 12 字（中段截斷）；簡報面板寬 320pt；面板輸出尾段最高 150pt；被訊號結束記 128＋訊號編號。
- 執行檢查的 Shell 與 agent 終端機相同：`"${SHELL:-/bin/zsh}" -lic <command>`（spec 6）。測試以注入的 `ShellInvocation` 改用 `/bin/sh -c`，不得執行使用者的 `.zshrc`。
- 環境變數合併完之後最後一步移除 `InheritedSessionEnvironment` 的 `splexNames`（spec 6）。
- 使用者看到的文字照 spec 原文（標點、空白、全形符號都一樣）；agent 名稱用 `TaskAgent.rawValue`。檢查狀態只用 SF Symbols 與彩色文字，不加色塊（One Plate Rule）；文字一律 `Typography`（12pt，資料與輸出 Data 11pt）。
- 每個畫面上的動作都要有選單項目（spec 8.7）。快捷鍵建議：執行／停止檢查 ⌥⌘K、顯示／隱藏簡報 ⌥⌘B；先以 `MainMenuShortcutTests`、`MenuKeyEquivalentHarnessTests` 確認不衝突，衝突時另選並寫進該 task 的 commit body。
- 測試不得執行真的 claude、codex 或會呼叫 API 的指令；不得呼叫 `setenv`／`unsetenv`；用到 git 的測試在暫存資料夾建 repo。
- 程式碼註解與使用者看到的文字用繁體中文（台灣用語）；簡單函式不寫註解，商業規則（例如過期判斷）要寫為什麼。
- 每個 task 的 commit 只 `git add` 自己的檔案；訊息格式 `Type(Scope): Subject`（Header ≤72 字元），body 編號條列、每行句號結尾，結尾 `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`。在 main 上 commit，不開分支、不 push。
- 開始改程式前、每次 xcodebuild 與 commit 前，用 ListAgents 確認沒有其他 splex session 在改同一批檔案；有的話先 SendMessage 協調，對方沒回覆不當成同意。

## Review Focus

1. **檢查會產生沒被忽略的檔案（例如 `swift package resolve` 改 `Package.resolved`）**：不能每次回答完成都重跑，也不能永遠顯示過期，要記成「檢查改了檔案」。→ Task 7 `testCheckThatWritesFilesRecordsModifiedPathsAndIsNotRerun`。
2. **使用者在檢查執行中就對 agent 輸入、開始新的一輪**：檢查結束後要標成過期，不能因為沒有「閒置→工作」的轉變而漏標。→ Task 7 `testTurnStartedDuringRunMarksStale`。
3. **檢查指令啟動用 `setsid` 脫離群組、握著 stdout 的背景 daemon**：步驟要在主程序結束後約 1 秒內完成，不能拖到逾時。→ Task 6 `testDetachedDaemonDoesNotHoldStep`。
4. **使用者在 Workspace 環境變數裡填了 `SPLEX_SESSION_TOKEN`**：檢查程序拿不到它。→ Task 2 `testCheckEnvironmentDropsForgedControlVariables`。
5. **只有檢查失敗、沒有程式碼意見時按 ⌘↩**：要能貼，而且開頭不是「請依照以下 code review 意見」。→ Task 5 `testOnlyCheckFailureUsesFixHeader`、Task 12 `testPasteWithOnlyCheckFailure`。

---

### Task 1: 檢查設定與任務欄位的資料模型

**Files:**
- Create: `Workspace/TaskCheck.swift`
- Modify: `Workspace/WorkspaceModels.swift`（`ProjectModel`）、`Workspace/TaskModel.swift`（欄位、`CodingKeys`、`init(from:)`、`encode(to:)`）
- Test: `Tests/SplexTests/WorkspaceRepositoryTests.swift`、`Tests/SplexTests/TaskRepositoryTests.swift`、Create `Tests/SplexTests/ProjectCheckSettingsTests.swift`

**Interfaces:**
- Produces（全部在 `Workspace/TaskCheck.swift`，型別照 spec 4.1、4.2 原文）：`CheckIDTag`／`CheckID`、`ProjectCheck`、`ProjectCheckSettings`、`TaskCheckRun`（含 `startFingerprint`、`endFingerprint`、`startedAt`、`finishedAt`、`steps`、`outcome`、`modifiedPaths`）、`TaskCheckOutcome`、`TaskCheckStep`（含 `StepState`）。
- Produces：`ProjectCheckSettings.validated() -> Result<ProjectCheckSettings, ProjectCheckSettings.Problem>`，`enum Problem: Equatable { case emptyCommand(row: Int), invalidTimeout }`；成功時把空白名稱改成「檢查 N」（N 從 1 起算）、名稱與指令去掉前後空白。
- Produces：`var hasChecks: Bool`（`checks` 非空）於 `ProjectCheckSettings`；`ProjectModel.checkSettings: ProjectCheckSettings?`；`TaskModel.acceptanceCriteria: [String]`、`confirmedCriteria: Set<Int>`、`lastCheck: TaskCheckRun?`。

- [ ] **Step 1: 寫失敗的測試**
  - `WorkspaceRepositoryTests.testProjectWithoutCheckSettingsLoads`：沒有 `checkSettings` 鍵的 project JSON 載入後為 nil。
  - `WorkspaceRepositoryTests.testCorruptCheckSettingsKeepsDocument`：`"checkSettings": 42` 時文件照常載入（不是 `.recovered`），該 project 的 `checkSettings == nil`、`environment` 照讀。
  - `WorkspaceRepositoryTests.testProjectCheckSettingsRoundTrip`：三項檢查、`runsAutomatically: false`、`timeoutMinutes: 30` 存讀一致。
  - `TaskRepositoryTests.testTaskWithoutCheckFieldsLoads`、`testCorruptLastCheckKeepsOtherFields`、`testCheckFieldsRoundTrip`（三個欄位與 `TaskCheckRun` 的每個 outcome、`StepState.failed(exitCode: 137)` encode 後再 decode 相等）、`testConfirmedCriteriaOutOfRangeAreDropped`（`acceptanceCriteria` 兩條、`confirmedCriteria` `[0, 5]` → `[0]`）。
  - `ProjectCheckSettingsTests`：`testEmptyCommandIsRejectedWithRow`（第 2 列空白指令 → `.emptyCommand(row: 2)`）、`testBlankNameBecomesNumbered`（第 3 列空白名稱 → `"檢查 3"`）、`testTimeoutBounds`（0、121 → `.invalidTimeout`；1、120 通過）。
- [ ] **Step 2: 執行確認失敗**（上述三個類別）：編譯錯誤，型別不存在。
- [ ] **Step 3: 實作** Interfaces 列出的型別與欄位。`ProjectModel` 的 `init(from:)` 寫在 `extension ProjectModel`（保留 memberwise init）；`checkSettings` 以 `try? container.decodeIfPresent` 讀。`TaskModel` 三個欄位同樣 `try?`，並加進 `CodingKeys` 與 `encode(to:)`。
- [ ] **Step 4: 執行確認通過**（上述三個類別，加 `TaskManagerTests` 回歸）。
- [ ] **Step 5: Commit** `Feat(Function): Add data models for task checks and acceptance criteria`。

### Task 2: repository 找 Project、任務 Workspace 帶 Project 環境變數

**Files:**
- Modify: `Workspace/WorkspaceManager.swift`、`Workspace/TaskManager.swift`（`performCreate`）、`App/InheritedSessionEnvironment.swift`
- Test: `Tests/SplexTests/WorkspaceManagerTests.swift`、`Tests/SplexTests/TaskManagerTests.swift`、`Tests/SplexTests/InheritedSessionEnvironmentTests.swift`

**Interfaces:**
- Produces（`WorkspaceManager`）：
  - `func project(forRepository root: String) -> ProjectModel?`：兩邊都 `standardizingPath` 再 `resolvingSymlinksInPath` 後比對 `rootDirectory`。
  - `func saveCheckSettings(_ settings: ProjectCheckSettings, forRepository root: String) -> ProjectID`：有 Project 就更新，沒有就以 `root` 建立後寫入；回傳 ID 並 commit `.list`。
  - `func linkWorkspace(_ id: WorkspaceID, toProject projectID: ProjectID)`。
  - `createWorkspace(...)` 新增參數 `projectID: ProjectID? = nil`；不為 nil 時直接用它、忽略 `linkToProject`。
  - `func checkEnvironment(forWorkspace id: WorkspaceID) -> [String: String]`：Project → Workspace 合併（與 `startSession` 同順序，不含 Session 層），最後套 `InheritedSessionEnvironment.removingControlVariables(from:)`。
- Produces：`static func removingControlVariables(from environment: [String: String]) -> [String: String]`（`InheritedSessionEnvironment`，移除 `splexNames`）。
- Produces（`TaskManager`）：`performCreate` 以 `projectID: workspaces.project(forRepository: draft.repositoryRoot)?.id` 建立任務 Workspace；`func linkTaskWorkspaces(ofRepository root: String, toProject projectID: ProjectID)`。

- [ ] **Step 1: 寫失敗的測試**
  - `WorkspaceManagerTests.testProjectForRepositoryMatchesSymlinkedPath`：在暫存資料夾建真實目錄與指向它的 symlink；Project 用 symlink 路徑建立，以真實路徑查得到。
  - `testSaveCheckSettingsCreatesProjectOnlyOnSave`：查詢不建立 Project（`projects.count` 不變）；`saveCheckSettings` 後多一個 `rootDirectory == root` 的 Project。
  - `testCheckEnvironmentDropsForgedControlVariables`（Review Focus 4）：Project `A=1`、Workspace `A=2, SPLEX_SESSION_TOKEN=x, SPLEX_SOCKET=y` → 結果 `["A": "2"]`。
  - `TaskManagerTests.testTaskWorkspaceLinksRepositoryProject`：先建 `rootDirectory == repositoryRoot` 且環境變數 `P=1` 的 Project，建任務後任務 Workspace 的 `projectID` 是它，假引擎第一個 Session 的環境含 `P=1`。
  - `testTaskWorkspaceWithoutProjectStaysUnlinked`：沒有 Project 時 `projectID == nil`。
  - `testLinkTaskWorkspacesOfRepository`：兩個任務（同 repo）＋一個他 repo 任務，只有前兩個被關聯。
  - `InheritedSessionEnvironmentTests.testRemovingControlVariables`。
- [ ] **Step 2: 執行確認失敗**。
- [ ] **Step 3: 實作** Interfaces。
- [ ] **Step 4: 執行確認通過**（`WorkspaceManagerTests`、`TaskManagerTests`、`InheritedSessionEnvironmentTests`、`WorkspaceRepositoryTests`）。
- [ ] **Step 5: Commit** `Feat(Function): Give task terminals the environment of their repository Project`。

### Task 3: 任務簡報的 prompt、驗收條件與啟動時改 interrupted

**Files:**
- Create: `Workspace/TaskBrief.swift`
- Modify: `Workspace/TaskManager.swift`（`Draft`、`performCreate`、`init`）
- Test: Create `Tests/SplexTests/TaskBriefTests.swift`、`Tests/SplexTests/TaskManagerTests.swift`

**Interfaces:**
- Produces：`enum TaskBrief { static func launchPrompt(description: String, criteria: [String], checks: [ProjectCheck]) -> String; static func normalizedCriteria(_ text: String) -> [String] }`，格式照 spec 7.2 逐字（段落之間一個空行，結尾沒有換行）。
- Produces：`TaskManager.Draft.acceptanceCriteria: [String] = []`；`performCreate` 把 `TaskBrief.launchPrompt(...)` 放進 `SPLEX_TASK_PROMPT`（檢查取 `workspaces.project(forRepository:)?.checkSettings?.checks ?? []`），`TaskModel.prompt` 仍存描述原文、`acceptanceCriteria` 存 draft 的值。
- Produces：`TaskManager.init` 同步把每個任務 `lastCheck?.outcome == .running` 改成 `.interrupted`（有改才 `save`）。

- [ ] **Step 1: 寫失敗的測試**
  - `TaskBriefTests`：`testDescriptionOnly`（無條件無檢查 → 只有描述）、`testCriteriaNumbered`（`"驗收條件：\n1. A\n2. B"`）、`testChecksListed`（`"完成後 Splex 會在 worktree 依序執行這些檢查，請先自己確認會通過：\n- 建置：make"`）、`testBoth`（三段順序與空行）、`testNormalizedCriteriaDropsBlankLines`（`" A \n\n B\n"` → `["A", "B"]`）。
  - `TaskManagerTests.testLaunchPromptIncludesCriteriaAndChecks`：假引擎第一個 launch 的 `SPLEX_TASK_PROMPT` 等於 `TaskBrief.launchPrompt` 的結果；任務 `prompt` 等於描述原文、`acceptanceCriteria` 等於 draft。
  - `testRunningCheckBecomesInterruptedAtInit`：document 裡一個 `outcome: .running`、一個 `.passed`，建立 `TaskManager` 後前者 `.interrupted`、後者不變，`save` 被呼叫一次。
- [ ] **Step 2: 執行確認失敗**。
- [ ] **Step 3: 實作** Interfaces。
- [ ] **Step 4: 執行確認通過**（`TaskBriefTests`、`TaskManagerTests`）。
- [ ] **Step 5: Commit** `Feat(Function): Send acceptance criteria and checks with the task prompt`。

### Task 4: worktree 指紋與兩個 tree 之間的變更路徑

**Files:**
- Modify: `Workspace/GitCommandRunner.swift`（`run` 新增 `environment: [String: String] = [:]`）、`Workspace/TaskGit.swift`（協定與 `TaskGitCLI`）、`Tests/SplexTests/FakeTaskGit.swift`
- Test: `Tests/SplexTests/TaskGitTests.swift`

**Interfaces:**
- Produces（`TaskGit` 協定）：`func worktreeFingerprint(worktree: String) async throws -> String`、`func changedPaths(from: String, to: String, worktree: String) async throws -> [String]`（`git diff-tree -r --name-only <from> <to>`，依路徑排序）。
- Produces（`FakeTaskGit`）：`var fingerprints: [String]`（依序回傳，用完後一直回傳最後一個）、`var changedPathsValue: [String]`，可用既有的 failures 機制讓它們拋錯。
- 實作照 spec 6.2：`rev-parse --path-format=absolute --git-path index` → `FileManager.copyItem` 到 `NSTemporaryDirectory()` 下的唯一檔名 → 以絕對路徑 `GIT_INDEX_FILE` 跑 `add -A`（`isReadOnly: false`）與 `write-tree` → `defer` 刪暫存檔。worktree 還沒有 index 時跳過複製。

- [ ] **Step 1: 寫失敗的測試**（在暫存 repo＋`git worktree add` 出來的 worktree 上）
  - `testFingerprintChangesWithTrackedAndUntrackedFiles`、`testFingerprintIgnoresGitignoredFiles`。
  - `testFingerprintSeesSameSecondSameSizeEdit`：寫入 `"aaaa"`、取指紋、同一秒內改成 `"bbbb"`、再取指紋，兩者不同。
  - `testFingerprintLeavesTaskIndexUntouched`：前後 `.git/worktrees/<名稱>/index` 的內容與 mtime 相同、`git diff --cached --name-only` 相同；worktree 內沒有新的未追蹤檔。
  - `testChangedPathsBetweenTrees`：兩次指紋之間新增 `a.txt`、修改 `b.txt` → `["a.txt", "b.txt"]`。
- [ ] **Step 2: 執行確認失敗**（`TaskGitTests`）。
- [ ] **Step 3: 實作** Interfaces。
- [ ] **Step 4: 執行確認通過**（`TaskGitTests`、`TaskManagerTests`、`GitRepositoryTests`）。
- [ ] **Step 5: Commit** `Feat(Function): Fingerprint task worktree content without touching its index`。

### Task 5: 檢查失敗併入貼回內容

**Files:**
- Modify: `Workspace/ReviewFeedbackPrompt.swift`
- Test: `Tests/SplexTests/ReviewFeedbackPromptTests.swift`

**Interfaces:**
- Produces：`struct CheckFailureFeedback: Equatable { let name: String; let command: String; let exitCode: Int32?; let timeoutMinutes: Int?; let outputTail: String }`（`exitCode` 與 `timeoutMinutes` 二擇一）。
- Produces：`static func make(_ comments: [ReviewComment], checkFailure: CheckFailureFeedback? = nil) -> String`；只有意見時與現在完全相同；有失敗時開頭換成「請修正以下問題。」，失敗段落照 spec 8.5 的格式放在意見前面。
- Produces：`static func sanitizedOutput(_ text: String) -> String`（現有 `sanitized` 的對外版本，去掉所有 C0 控制字元與 ANSI 序列，保留 `\n` 與 `\t`），Task 6 用它產生尾段。

- [ ] **Step 1: 寫失敗的測試**：`testOnlyCheckFailureUsesFixHeader`（Review Focus 5）、`testFailureBeforeComments`、`testTimeoutLine`（`結束碼：逾時（15 分鐘）`）、`testCommentsOnlyUnchanged`（與改動前輸出相同字串）、`testSanitizedOutputStripsEscapes`（`"\u{1B}[31mfail\u{1B}[0m\u{7}"` → `"fail"`）。
- [ ] **Step 2: 執行確認失敗**。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 執行確認通過**（`ReviewFeedbackPromptTests`、`ReviewFeedbackFlowTests`）。
- [ ] **Step 5: Commit** `Feat(Function): Include a failed check in the feedback pasted to the agent`。

### Task 6: `TaskCheckRunner`

**Files:**
- Create: `Workspace/TaskCheckRunner.swift`；`Workspace/TaskCheck.swift` 加 `TaskCheckPlan`、`ShellInvocation`
- Test: Create `Tests/SplexTests/TaskCheckRunnerTests.swift`

**Interfaces:**
- Consumes：Task 1 的 `TaskCheckRun`／`TaskCheckStep`；Task 5 的 `ReviewFeedbackPrompt.sanitizedOutput`。
- Produces：
  - `struct ShellInvocation: Sendable { let executable: String; let argumentsBeforeCommand: [String]; static let login: ShellInvocation }`（`login` 用 `ProcessInfo` 的 `SHELL`，沒有時 `/bin/zsh`，參數 `["-lic"]`）。
  - `struct TaskCheckPlan: Sendable { let worktree: String; let steps: [(checkID: CheckID, name: String, command: String)]（以小型 struct 實作）; let timeout: TimeInterval; let environment: [String: String]; let logDirectory: URL; var shell: ShellInvocation = .login; var maxLogBytes = 20 * 1024 * 1024; var terminateGrace: TimeInterval = 5; var outputDrain: TimeInterval = 1 }`。
  - `protocol TaskCheckRunning: AnyObject, Sendable { func run(_ plan: TaskCheckPlan, startFingerprint: String?, onProgress: @escaping @MainActor @Sendable (TaskCheckRun) -> Void) async -> TaskCheckRun; func cancel(force: Bool) }`，`final class TaskCheckRunner: TaskCheckRunning`。`force == false` 是 SIGTERM 後 `terminateGrace` 秒 SIGKILL（使用者停止、逾時）；`force == true` 直接 SIGKILL（App 結束）。回傳的 run `endFingerprint` 為 nil、`modifiedPaths` 為空（由 coordinator 補）。Shell 無法啟動時 outcome 為 `.couldNotStart(reason:)`，不跑任何步驟。
- 規則照 spec 5.1、6：每步新程序群組（實測 Foundation `Process` 已會，以測試鎖定；做不到就改 `posix_spawn` + `POSIX_SPAWN_SETPGROUP`）；以主程序結束為步驟結束，再最多讀 `outputDrain` 秒；主程序結束後對群組送一次 SIGTERM；逾時與 `cancel()` 對群組送 SIGTERM、`terminateGrace` 秒後 SIGKILL（在回收主程序之前送）；被訊號結束記 `128 + 訊號`；log 寫到 `logDirectory/<index>-<checkID>.log`，開始前清空資料夾；`onProgress` 只在步驟開始與結束時呼叫。阻塞等待放在 `DispatchQueue`，不放在 cooperative pool；`cancel()` 與「開始下一步」之間用鎖保護（參考 `GitCommandRunner.ProcessHandle`）。

- [ ] **Step 1: 寫失敗的測試**（`shell` 一律 `ShellInvocation(executable: "/bin/sh", argumentsBeforeCommand: ["-c"])`，暫存資料夾當 worktree）
  - `testAllStepsPass`、`testFailureSkipsRemainingSteps`（`exit 3` → `.failed(exitCode: 3)`、後面 `.skipped`、outcome `.failed(step: 1)`）。
  - `testSignalExitIsRecordedAs128Plus`（`kill -9 $$` → 137）。
  - `testTimeoutKillsChildren`（timeout 0.5 秒、`sleep 30 & echo $! > pid; wait` → `.timedOut`，結束後 `kill -0 <pid>` 失敗）。
  - `testCancelStopsGroup`（執行中呼叫 `cancel(force: false)` → outcome `.cancelled`，子程序不在）、`testForceCancelKillsWithoutGrace`（`trap '' TERM; sleep 30`，`cancel(force: true)` 後 1 秒內結束）。
  - `testMissingShellIsCouldNotStart`（`executable: "/nonexistent/sh"` → `.couldNotStart`，steps 全部 `.pending`）。
  - `testDetachedDaemonDoesNotHoldStep`（Review Focus 3：`perl -e 'use POSIX; setsid(); sleep 4' &` 後立即 `exit 0`，步驟在 2 秒內完成且 `.passed`）。
  - `testEachStepHasOwnProcessGroup`（指令印出 `ps -o pgid= -p $$` 與 `ps -o pid= -p $$`，兩者相等）。
  - `testTailIsLast40LinesWithin8KB`、`testTailIsSanitized`、`testLogIsCappedAndMarked`（`maxLogBytes` 注入 1024）、`testUnwritableLogDirectoryStillRuns`。
  - `testEnvironmentIsPassedAsGiven`（`echo $A` → 尾段 `1`）。
  - `testProgressReportedAtStepBoundaries`（兩步 → `onProgress` 共 4 次）。
  - `testLoginShellInvocation`：`ShellInvocation.login.argumentsBeforeCommand == ["-lic"]`。
- [ ] **Step 2: 執行確認失敗**。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 執行確認通過**（`TaskCheckRunnerTests` 連跑三次都過）。
- [ ] **Step 5: Commit** `Feat(Function): Run task checks in their own process group`。

### Task 7: `TaskCheckCoordinator`

**Files:**
- Create: `Workspace/TaskCheckCoordinator.swift`；`Workspace/TaskCheck.swift` 加 `TaskCheckStatus`（照 spec 5.1）
- Modify: `Workspace/TaskManager.swift`（`func recordCheck(_ run: TaskCheckRun, for id: TaskID)`、`var onWillBeginMerge: ((TaskID) -> Void)?`，在 `beginMerge` 的 busy 標記之後、`commitAll` 之前呼叫）
- Test: Create `Tests/SplexTests/TaskCheckCoordinatorTests.swift`（含 `FakeTaskCheckRunner`：記錄 plan、由測試決定何時以什麼結果完成）、`Tests/SplexTests/TaskManagerTests.swift`

**Interfaces:**
- Consumes：Task 1–6 的型別；`WorkspaceManager.agentPane(running:in:)`、`project(forRepository:)`、`checkEnvironment(forWorkspace:)`；`TaskGit.worktreeFingerprint`／`changedPaths`；`TaskManager.task(forWorkspace:)`、`isBusy`、`recordCheck`。
- Produces（`@MainActor final class TaskCheckCoordinator`）：
  - `init(tasks: TaskManager, workspaces: WorkspaceManager, git: TaskGit, logRoot: URL, makeRunner: @escaping () -> TaskCheckRunning = { TaskCheckRunner() }, now: @escaping () -> Date = Date.init)`。
  - `func agentAnswered(session: SessionID, agent: CodingAgent, workspace: WorkspaceID)`
  - `func agentStartedTurn(session: SessionID, agent: CodingAgent, workspace: WorkspaceID)`（每一輪看到 `isWorking` 都會呼叫）
  - `func toggleRun(_ id: TaskID)`、`func canToggleRun(_ id: TaskID) -> Bool`、`func isRunningOrQueued(_ id: TaskID) -> Bool`
  - `func status(of id: TaskID) -> TaskCheckStatus`
  - `func refreshStaleness(of id: TaskID) async`（進審閱與 ⌘R 時呼叫：重算指紋與 `endFingerprint` 比對）
  - `func attachesFailure(_ id: TaskID) -> Bool`、`func setAttachesFailure(_ attaches: Bool, for id: TaskID)`、`func failureFeedback(for id: TaskID) -> CheckFailureFeedback?`（附上旗標開啟且結果是失敗時才非 nil）、`func didPasteFeedback(for id: TaskID)`
  - `func stop(_ id: TaskID)`（`cancel(force: false)`）、`func stopAll()`（同步：對執行中的 runner `cancel(force: true)`、把 `running` 記成 `.interrupted`，供 App 結束用）
  - `func logURL(for id: TaskID, step: Int) -> URL?`（檔案存在才回傳，供「完整輸出…」）
  - `func tasksDidChange()`（任務消失時取消並刪 `logRoot/<任務 ID>`）
  - `var onChange: (() -> Void)?`
- 規則照 spec 5.2–5.5。過期判斷的實作方式：記下每個任務 agent Session 最後一次 `agentStartedTurn` 的時間。檢查結束時，若這個時間 ≥ `startedAt` → 過期（涵蓋 spec 5.5 第 1、2 條在檢查期間發生的情況）；否則若開始與結束指紋不同 → 以 `changedPaths` 寫入 `modifiedPaths`、不過期。結束後再收到 `agentStartedTurn` → 過期。只接受 `agentPane(running: task.agentType.codingAgent, in:)` 那個 Session 的訊號。
- 失敗附上旗標：檢查失敗時開啟；過期時關閉；`didPasteFeedback` 與新的檢查開始時重設為 false。

- [ ] **Step 1: 寫失敗的測試**（假 runner、`FakeTaskGit.fingerprints`、注入時鐘、假引擎的 `codingAgent`）
  - 觸發：`testAnsweredRunsChecks`、`testMissingWorktreeIsCouldNotStart`（worktree 資料夾不存在 → 不呼叫 runner、outcome `.couldNotStart`）、`testIgnoresOtherPanesAndAgents`（同 Workspace 另一個 claude 窗格、非任務 Workspace 都不觸發）、`testReviewingTriggersMissingDoesNot`、`testBusyTaskDoesNotStart`、`testAutoRunOffDoesNotTrigger`、`testNoChecksStatusIsNone`。
  - 略過：`testSameEndFingerprintIsSkipped`、`testCancelledOrInterruptedIsRerun`、`testNilFingerprintIsRerun`。
  - 佇列：`testOneTaskPerProject`、`testDifferentProjectsRunTogether`、`testQueueDeduplicates`、`testAnsweredWhileRunningQueuesOnceAfter`、`testAutoRunTurnedOffWhileQueuedIsDropped`、`testManualRunIgnoresFingerprintAndAutoRun`。
  - 停止：`testToggleRunStopsRunningAndDequeues`（outcome `.cancelled`）、`testStopAllMarksInterrupted`、`testWillBeginMergeStopsChecks`（經 `TaskManager.onWillBeginMerge`）。
  - 過期：`testTurnStartedDuringRunMarksStale`（Review Focus 2）、`testTurnAfterFinishMarksStale`、`testRefreshStalenessComparesEndFingerprint`、`testNewRunClearsStale`。
  - 檢查改了檔案：`testCheckThatWritesFilesRecordsModifiedPathsAndIsNotRerun`（Review Focus 1：開始 `t1`、結束 `t2`、期間 agent 沒工作 → `modifiedPaths == changedPathsValue`、不過期；下一次回答完成時指紋 `t2` → 略過）。
  - 寫入：`testLastCheckWrittenOnlyAtStepBoundaries`（兩步 → `recordCheck` 呼叫次數 = 1 開始 + 4 步驟邊界 + 1 結束）、`testStatusCarriesStepsWhileRunning`。
  - 附上旗標：`testFailureAttachedByDefault`、`testStaleDetachesFailure`、`testPasteResetsAttach`、`testFailureFeedbackUsesStepTail`。
  - 清理：`testRemovedTaskCancelsAndDeletesLogs`。
  - `TaskManagerTests.testBeginMergeCallsHookBeforeCommitAll`（`FakeTaskGit` 的呼叫順序在 hook 之後才有 `commitAll`）。
- [ ] **Step 2: 執行確認失敗**。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 執行確認通過**（`TaskCheckCoordinatorTests`、`TaskManagerTests`）。
- [ ] **Step 5: Commit** `Feat(Function): Queue task checks per Project and track stale results`。

### Task 8: 接上 `AgentMonitor`、主視窗與 App 結束

**Files:**
- Modify: `Workspace/AgentMonitor.swift`、`UI/MainWindowController.swift`（建立 coordinator、接 `onChange` → `reloadAll`、`tasks.onChange` 時呼叫 `tasksDidChange`）、`App/AppDelegate.swift`（`applicationWillTerminate` 在 `taskManager?.flush()` 之前呼叫 `windowController?.taskChecks.stopAll()`）
- Test: `Tests/SplexTests/AgentMonitorTests.swift`、`Tests/SplexTests/MainWindowLayoutTests.swift`

**Interfaces:**
- Produces（`AgentMonitor`）：`var onAgentAnswered: ((SessionID, CodingAgent, WorkspaceID) -> Void)?`、`var onAgentWorking: ((SessionID, CodingAgent, WorkspaceID) -> Void)?`。前者在 `alerts.subtracting(known)` 裡遇到 `.answered` 時呼叫（不看 `raiseAgentAlert` 的回傳值）；後者在每一輪 `activity.status?.isWorking == true` 時呼叫。Workspace 用既有的 Session → Workspace 對應取得。
- Produces（`MainWindowController`）：`let taskChecks: TaskCheckCoordinator`（`logRoot` 為 `Application Support/<bundle id>/check-logs`；`init` 新增參數 `makeCheckRunner: @escaping () -> TaskCheckRunning = { TaskCheckRunner() }` 供測試注入）。

- [ ] **Step 1: 寫失敗的測試**
  - `AgentMonitorTests.testAnsweredIsForwardedWithSessionAndAgent`、`testAnsweredForwardedEvenWhileUserIsViewing`（使用者正在看、`raiseAgentAlert` 回 false 時仍轉發）、`testWorkingForwardedEveryPoll`（連續兩輪 working → 兩次）。
  - `MainWindowLayoutTests.testTaskCheckRunsAfterAgentAnswers`：任務＋Project 檢查＋假 runner；模擬 claude 回答完成後 `taskChecks.status(of:)` 不是 `.neverRun`。
- [ ] **Step 2: 執行確認失敗**。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 執行確認通過**（`AgentMonitorTests`、`MainWindowLayoutTests`、`QuitConfirmationTests`）。
- [ ] **Step 5: Commit** `Feat(Function): Start task checks when the task agent answers`。

### Task 9: `TaskCheckSummary` 與狀態說明面板

**Files:**
- Create: `UI/TaskCheckSummary.swift`
- Modify: `UI/StatusLegendWindowController.swift`
- Test: Create `Tests/SplexTests/TaskCheckSummaryTests.swift`、`Tests/SplexTests/StatusLegendTests.swift`

**Interfaces:**
- Consumes：Task 7 的 `TaskCheckStatus`。
- Produces：`struct TaskCheckSummary: Equatable { enum Category { case running, passed, failed, incomplete }; let category: Category; let symbolName: String; let text: String; let tooltip: String; let isStale: Bool; var showsInSidebar: Bool; static func make(_ status: TaskCheckStatus, taskNamed: (TaskID) -> String?, autoRun: Bool, now: Date) -> TaskCheckSummary? }`（`none`、`neverRun` 回 nil）；`func symbolImage() -> NSImage`、`var color: NSColor`（綠＝RUN 色、紅＝FAIL 色、灰＝EXIT 色，取 `StatusBadge.palette`，過期一律灰）。
- 類別、符號、短句、tooltip 照 spec 8.2 的表逐字；名稱超過 12 字以 `…` 中段截斷；`showsInSidebar` 只有 running、passed、failed 且不過期時為 true。

- [ ] **Step 1: 寫失敗的測試**：每個 Phase 一個測試，斷言 `symbolName`、`text`、`tooltip`（例如 queued → `hourglass`、`檢查排隊`、`同一個 repository 正在檢查 {任務}`；failed 逾時 → tooltip `逾時（15 分鐘）`；incomplete 且 `autoRun == false` → tooltip 含「從 任務 › 執行檢查 重跑」）；`testStaleSuffixAndGray`；`testLongNameIsTruncatedMiddle`；`StatusLegendTests.testLegendListsCheckSymbols`（說明面板有「檢查」段落與四個符號）。
- [ ] **Step 2–4: 執行失敗 → 實作 → 執行通過**（`TaskCheckSummaryTests`、`StatusLegendTests`）。
- [ ] **Step 5: Commit** `Feat(Views): Describe task check status with one shared summary`。

### Task 10: 任務列、Sidebar 與合併 sheet 顯示檢查狀態

**Files:**
- Modify: `UI/TaskBarView.swift`（`TaskBarContext` 加 `checkSummary: TaskCheckSummary?`；狀態字後接符號與短句）、`UI/WorkspaceSidebarViewController.swift`（`Detail.task` 加檢查片段；`Detail.notice` 加尾端符號；新增 `var taskCheckSummary: ((TaskID) -> TaskCheckSummary?)?`）、`UI/WorkspaceContentViewController.swift`、`UI/MainWindowController.swift`（提供 summary）、`UI/TaskMergeSheet.swift`（`present` 多一個 `checkLine: String?` 參數）
- Test: `Tests/SplexTests/TaskBarTests.swift`、`Tests/SplexTests/SidebarTaskTooltipTests.swift`、`Tests/SplexTests/TaskMergeSheetTests.swift`

**Interfaces:**
- Consumes：Task 9 的 `TaskCheckSummary`。
- 規則照 spec 8.3、8.6：任務列短句不可點、tooltip 用 `summary.tooltip`；檢查片段的壓縮優先度高於名稱、低於狀態字與按鈕；Sidebar 在任務那一層接 `· 符號 短句`（`showsInSidebar` 為 false 時不接），在提示那一層只在尾端放不壓縮的符號、語音名稱與 tooltip 加上短句；「意見 N」仍只算程式碼意見。合併 sheet 在說明下一行顯示「檢查：符號 短句」，`modifiedPaths` 非空時接「檢查改了 N 個檔案，會一起合併」。

- [ ] **Step 1: 寫失敗的測試**：`TaskBarTests.testCheckSummaryFollowsState`（`審閱中 · 測試失敗`、圖示 `xmark.circle.fill`）、`testNoChecksShowsNothing`、`testCheckSegmentCompressesBeforeName`（640pt 寬）；`SidebarTaskTooltipTests.testTaskLayerShowsCheckSummary`、`testNoticeLayerKeepsTrailingCheckSymbol`（WAIT 時第二行尾端有符號、accessibility label 含 `測試失敗`）、`testStaleNotShownInSidebar`；`TaskMergeSheetTests.testCheckLine`、`testModifiedFilesLine`。
- [ ] **Step 2–4: 執行失敗 → 實作 → 執行通過**（上述三類加 `MainWindowLayoutTests`）。
- [ ] **Step 5: Commit** `Feat(Views): Show task check status in the task bar, Sidebar and merge sheet`。

### Task 11: 檢查編輯 sheet、新任務表單與「編輯檢查…」

**Files:**
- Create: `UI/ProjectChecksSheet.swift`
- Modify: `UI/NewTaskSheet.swift`、`UI/MainMenu.swift`、`UI/MainWindowController.swift`
- Test: Create `Tests/SplexTests/ProjectChecksSheetTests.swift`、`Tests/SplexTests/NewTaskSheetTests.swift`、`Tests/SplexTests/TaskMenuTests.swift`

**Interfaces:**
- Consumes：Task 1 的 `ProjectCheckSettings.validated()`；Task 2 的 `project(forRepository:)`、`saveCheckSettings`、`TaskManager.linkTaskWorkspaces`；Task 3 的 `TaskBrief.normalizedCriteria`。
- Produces：`@MainActor final class ProjectChecksSheet { static func present(repositoryRoot: String, on window: NSWindow, workspaces: WorkspaceManager, tasks: TaskManager, onSave: (() -> Void)? = nil) }`。內容照 spec 8.1：標題「{repository 名稱} 的檢查」、`NSTableView` 兩欄（名稱、指令〔等寬〕）可直接編輯、底部 ＋／－、拖曳排序與右鍵選單「上移」「下移」、「回答完成時自動執行」、「逾時：[ ] 分鐘」（tooltip「超過算失敗」）、spec 原文的一行提示。儲存時 `validated()`，失敗時選取並標出該列；成功才 `saveCheckSettings`，新建 Project 時呼叫 `linkTaskWorkspaces`。
- Produces：選單「任務 › 編輯檢查…」（`MainWindowController.editTaskChecks(_:)`）：任務 Workspace 用任務的 `repositoryRoot`；已關聯 Project 的一般 Workspace 用該 Project 的 `rootDirectory`；其他情況停用。
- 新任務表單照 spec 7.1：「驗收條件：」多行欄、一行提示（原描述提示併入）、「檢查：」列（`建置 → 測試 → lint　編輯檢查…`／`未設定　編輯檢查…`，repository 改變時更新）；`Draft.acceptanceCriteria = TaskBrief.normalizedCriteria(...)`。

- [ ] **Step 1: 寫失敗的測試**
  - `ProjectChecksSheetTests`：`testAddRemoveAndReorderRows`、`testContextMenuMovesRow`、`testCancelDoesNotCreateProject`、`testSaveCreatesProjectAndLinksTaskWorkspaces`、`testEmptyCommandBlocksSaveAndSelectsRow`、`testTimeoutOutOfRangeBlocksSave`。
  - `NewTaskSheetTests`：`testCriteriaPassedToDraft`、`testChecksLineListsNames`、`testChecksLineWhenNotConfigured`、`testHintMentionsAgent`（切成 codex 時提示寫 codex）。
  - `TaskMenuTests.testEditChecksEnabledForTaskAndLinkedWorkspace`。
- [ ] **Step 2–4: 執行失敗 → 實作 → 執行通過**（上述三類加 `MenuCoverageTests`、`MainMenuShortcutTests`）。
- [ ] **Step 5: Commit** `Feat(Views): Edit Project checks and add acceptance criteria to new tasks`。

### Task 12: 審閱簡報面板、意見數與執行／停止選單

**Files:**
- Create: `UI/TaskBriefPanel.swift`
- Modify: `UI/TaskReviewViewController.swift`（右欄可收合，`NSSplitView` 或固定寬度容器皆可，收合狀態存在記憶體）、`UI/ReviewCommentList.swift`（檢查失敗列）、`UI/MainWindowController.swift`（`pendingFeedbackCount`、`pasteFeedback`、選單驗證）、`UI/MainMenu.swift`
- Test: Create `Tests/SplexTests/TaskBriefPanelTests.swift`、`Tests/SplexTests/TaskReviewViewTests.swift`、`Tests/SplexTests/ReviewFeedbackFlowTests.swift`、`Tests/SplexTests/TaskMenuTests.swift`

**Interfaces:**
- Consumes：Task 7 的 coordinator（`status`、`toggleRun`、`attachesFailure`／`setAttachesFailure`、`failureFeedback`、`didPasteFeedback`、`refreshStaleness`）；Task 9 的 summary；Task 5 的 `make(_:checkFailure:)`；Task 11 的 `ProjectChecksSheet`。
- Produces：
  - `@MainActor final class TaskBriefPanel: NSView { func update(task: TaskModel, status: TaskCheckStatus, attachesFailure: Bool, hasChecks: Bool); var onToggleCriterion: ((Int) -> Void)?; var onToggleRun: (() -> Void)?; var onSetAttachesFailure: ((Bool) -> Void)?; var onShowFullOutput: ((URL) -> Void)?; var onEditChecks: (() -> Void)? }`，內容照 spec 8.4（無標題、三個 Subsection Title、失敗步驟預設展開、`skipped` 寫 `略過`、`pending` 名稱轉灰、127 的提示行、`modifiedPaths` 最多 5 個）。
  - `TaskManager.setConfirmedCriteria(_ indexes: Set<Int>, for id: TaskID)`。
  - `MainWindowController.pendingFeedbackCount(for id: TaskID) -> Int`＝程式碼意見數＋（`taskChecks.failureFeedback(for:) != nil ? 1 : 0`）；只用在審閱畫面的「意見 (N)」、貼上按鈕與選單的啟用條件、`pasteFeedback` 的 guard。`pasteFeedback` 以 `ReviewFeedbackPrompt.make(comments, checkFailure: taskChecks.failureFeedback(for:))` 組字串，貼上成功後呼叫 `taskChecks.didPasteFeedback`。
  - 選單「任務 › 執行檢查／停止檢查」（`toggleTaskCheck(_:)`，標題依 `isRunningOrQueued` 切換，啟用看 `canToggleRun`）與「顯示方式 › 顯示／隱藏簡報」（`toggleTaskBrief(_:)`，只在審閱中啟用）；進審閱與 ⌘R 時呼叫 `refreshStaleness`。

- [ ] **Step 1: 寫失敗的測試**
  - `TaskBriefPanelTests`：`testNoTitleAndThreeSections`、`testCriteriaHiddenWhenEmpty`、`testFailedStepExpandedWithAttachCheckbox`、`testSkippedAndPendingRows`、`testExitCode127Hint`、`testModifiedPathsListedUpToFive`、`testNoChecksShowsEditButtonOnly`、`testRunButtonTitleFollowsStatus`、`testFullOutputDisabledWithoutLog`（`logURL` 為 nil 時「完整輸出…」停用、tooltip 寫原因）、`testFontsAreTypography`（所有文字字級 12 或 11）。
  - `TaskReviewViewTests.testBriefPanelCollapsesFromMenu`、`testCommentCountIncludesAttachedFailure`。
  - `ReviewFeedbackFlowTests.testPasteWithOnlyCheckFailure`（Review Focus 5：沒有程式碼意見、只有失敗時可以貼，送出的字串以「請修正以下問題。」開頭）、`testDetachedFailureNotPasted`、`testMergeConfirmationCountsCodeCommentsOnly`。
  - `TaskMenuTests.testToggleCheckTitleAndEnablement`、`testToggleBriefOnlyWhileReviewing`。
- [ ] **Step 2–4: 執行失敗 → 實作 → 執行通過**（上述四類加 `ReviewCommentsViewTests`、`MenuCoverageTests`、`MainMenuShortcutTests`、`MainWindowLayoutTests`）。
- [ ] **Step 5: Commit** `Feat(Views): Add the review brief panel with check results`。

### Task 13: DESIGN.md、全套回歸與實機驗收準備

**Files:**
- Modify: `DESIGN.md`（任務列與審閱畫面段落、Status Column 的檢查符號、Behavior Rules 加一條檢查狀態的單一來源）、`Docs/specs/2026-10-30-task-checks-brief-design.md`（開頭註明「已實作，見 commit …」）

- [ ] **Step 1: 更新 DESIGN.md**：照 spec 8.2–8.4、12 補上檢查符號表、任務列短句、Sidebar 尾端符號、簡報面板。
- [ ] **Step 2: 全套測試**：`xcodebuild ... test`（不加 `-only-testing`），預期 `** TEST SUCCEEDED **`；已知偶發的不穩定測試單獨重跑，照實記錄跑了幾次、哪次失敗。
- [ ] **Step 3: 實機驗收清單**：把 spec 11.4 的 9 步照抄成待辦，交給使用者在 Debug 版操作（不自行宣稱驗收完成）。
- [ ] **Step 4: Commit** `Docs(Project): Describe task checks in the design guide`。
