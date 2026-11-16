# Repo 主管 agent 實作計畫

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 讓每個 repo 可以一鍵設定一個主管 claude：輪詢 GitLab、分類需求、派任務、驗收通過後開 MR、merge 後清理；Splex 負責守門與定時敲門。

**Architecture:** 判斷全在主管 claude（照 `RULES.md`），Splex 只做確定性的部分：worktree 初始化與 port、CLI 擴充（`submit`／`send`／`close`）與 `awaitingMerge` 狀態、並行上限與呼叫者授權、主管資料夾產生、定時敲門。三期依序做，每期結束都能單獨上線。

**Tech Stack:** Swift 6、AppKit、XCTest、libghostty（`GhosttySurfaceView`）、GitLab REST v4、Unix socket 控制協定。

**Spec:** `Docs/specs/2026-11-16-repo-supervisor-design.md`（c9892be）。每個 task 實作前先讀 spec 對應章節。

## Global Constraints

- 程式碼註解、文件、UI 文字一律繁體中文（台灣用語）；識別字英文。
- 新檔案放進既有資料夾即可（Xcode 用 synchronized folder，不改 `project.pbxproj`）。
- 單一測試類別：`export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer && xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' test -only-testing:SplexTests/<類別>`，通過時輸出含 `** TEST SUCCEEDED **`。下文寫成 `TEST <類別>`。
- 全套：`./Scripts/dev.sh test`。每期最後一個 task 必跑全套。
- 測試不得用 `setenv`（會讓之後的 libghostty 整合測試當掉）；不得碰真的 `glab`、GitLab、`git push`（比照 `IssueListTestIsolationTests`）。
- `tasks.json`、`workspaces.json` 新欄位一律可選、讀不懂取預設值（`(try? container.decodeIfPresent(...)) ?? 預設`，`encodeIfPresent`），單一欄位錯誤不得讓整份檔案解碼失敗。
- commit 訊息格式 `Type(Scope): 英文祈使句`，結尾加 `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`；`git add` 只加本 task 的檔案，不用 `git add -A`。
- build、commit 前先用 SendMessage 問其他命名 session（`ListAgents`）有沒有在改同樣檔案或正在 build／commit。
- 不 push、不開分支，除非使用者明確要求。
- spec 固定的數值：port 從 4100 起每任務間隔 10（`SPLEX_TASK_PORT`）；初始化逾時預設 5 分鐘；輪詢間隔預設 5（1～60）分鐘；並行上限預設 2（1～5）；檢查失敗重試預設 2；狀態 label `needs-info`／`queued`／`review`／`blocked`；協定版本 2 → 3；主管資料夾 `~/SplexSupervisors/<repo 目錄名>/`，撞名加 `-2`。

## Review Focus

1. **注音輸入法組字中按 Return**：Return 只是確認組字、沒有送出；不得清掉「未送出輸入」旗標，否則下一次敲門會把草稿送出。→ Task 15 `testReturnWhileComposingCountsAsText`。
2. **路徑含空白或單引號**（`~/SplexSupervisors/my repo/`、worktree 路徑）：工作 agent 的 `--settings` 與初始化指令的工作目錄都要正確。→ Task 2 `testRunsInWorktreeWithSpaceAndQuote`、Task 14 `testWorkerSettingsPathWithSpaceAndQuoteIsPassedIntact`。
3. **子群組專案路徑**（`group/sub/project`）：查 MR 時路徑要整段 URL 編碼成 `group%2Fsub%2Fproject`，不能被二次編碼。→ Task 7 `testMergeRequestsEncodesSubgroupPathOnce`。
4. **Splex 重開後**：已持久化任務的 port 不能被重複分配；`awaitingMerge` 任務的 worktree 不見時要變 `missing`。→ Task 3 `testPortSkipsPortsOfPersistedTasks`、Task 5 `testReconcileMarksMissingAwaitingMergeTask`。
5. **兩個 repo 各有主管**：並行上限各算各的，不互相占名額，也不受原本 CLI 上限 5 影響。→ Task 8 `testSupervisorLimitsAreCountedPerOwnerWorkspace`。

---

## 第 1 期：worktree 初始化與 port

### Task 1: `WorktreeSetup` 設定與 port 分配

**Files:**
- Create: `Workspace/WorktreeSetup.swift`
- Modify: `Workspace/WorkspaceModels.swift:7-40`（`ProjectModel` 加欄位與 Codable）
- Modify: `Workspace/TaskModel.swift:32-109`（`TaskModel.port`）
- Modify: `Workspace/WorkspaceManager.swift:265` 附近（新增儲存方法）
- Test: `Tests/SplexTests/WorktreeSetupTests.swift`

**Interfaces:**
- Produces:
  - `struct WorktreeSetup: Codable, Equatable, Sendable { var command: String; var timeoutMinutes: Int = 5; static let timeoutRange = 1...30; func validated() -> Result<WorktreeSetup, WorktreeSetup.Problem> }`，`enum Problem: Error, Equatable { case emptyCommand, invalidTimeout }`
  - `ProjectModel.worktreeSetup: WorktreeSetup? = nil`
  - `TaskModel.port: Int? = nil`
  - `enum TaskPort { static let first = 4100; static let stride = 10; static let last = 4990; static func next(excluding used: Set<Int>) -> Int? }`
  - `WorkspaceManager.saveWorktreeSetup(_ setup: WorktreeSetup?, forRepository root: String) -> ProjectID`（`nil` 清除；沒有 Project 時比照 `saveCheckSettings` 建立）

- [ ] **Step 1: 寫失敗測試**：`testNextPortStartsAt4100`（`next(excluding: [])==4100`）、`testNextPortSkipsUsed`（`[4100,4110]`→`4120`）、`testNextPortReturnsNilWhenExhausted`（4100…4990 全占→`nil`）、`testSetupValidation`（空白指令→`.emptyCommand`；0 與 31 分鐘→`.invalidTimeout`）、`testProjectWithoutSetupDecodes`（舊 JSON 無欄位→`nil`）、`testBrokenSetupDoesNotBreakProject`（`worktreeSetup` 為字串→`nil`，其他欄位照讀）、`testTaskPortRoundTrips`、`testOldTaskRecordHasNoPort`、`testSaveWorktreeSetupCreatesProject`。
- [ ] **Step 2: `TEST WorktreeSetupTests`**，預期編譯失敗（型別不存在）。
- [ ] **Step 3: 實作上述介面**；Codable 照 Global Constraints 的可選欄位寫法。
- [ ] **Step 4: `TEST WorktreeSetupTests`** 與 `TEST TaskManagerTests` 通過。
- [ ] **Step 5: Commit** `Feat(Workspace): Add worktree setup settings and task ports`

### Task 2: `WorktreeSetupRunner`

**Files:**
- Create: `Workspace/WorktreeSetupRunner.swift`
- Modify: `Workspace/TaskCheckRunner.swift:449`（`OutputTail` 若為 private 改 internal，共用）
- Test: `Tests/SplexTests/WorktreeSetupRunnerTests.swift`

**Interfaces:**
- Consumes: `WorktreeSetup`、`ShellInvocation`（`Workspace/TaskCheck.swift:104`）、`InheritedSessionEnvironment.removingControlVariables`
- Produces:
  - `enum WorktreeSetupOutcome: Equatable, Sendable { case succeeded; case failed(exitCode: Int32, outputTail: String); case timedOut(outputTail: String); case couldNotStart(String) }`
  - `protocol WorktreeSetupRunning: Sendable { func run(_ setup: WorktreeSetup, worktree: String, environment: [String: String]) async -> WorktreeSetupOutcome }`
  - `struct WorktreeSetupRunner: WorktreeSetupRunning { init(shell: ShellInvocation = .login, timeoutOverride: Duration? = nil) }`（`timeoutOverride` 只給測試用，非 nil 時取代 `setup.timeoutMinutes`）

- [ ] **Step 1: 寫失敗測試**（真程序，`shell` 用 `ShellInvocation(executable: "/bin/sh", argumentsBeforeCommand: ["-c"])`）：`testRunsInWorktreeWithSpaceAndQuote`（暫存目錄名 `a b'c`，指令 `pwd > out.txt`，讀檔等於該路徑）、`testPassesEnvironment`（`echo $SPLEX_TASK_PORT > p` → `4100`）、`testNonZeroExitReturnsFailedWithTail`（`echo boom; exit 3` → `.failed(exitCode: 3, outputTail: "boom")`）、`testTimeoutKillsProcess`（`init(shell:timeoutOverride: .milliseconds(300))`，指令 `sleep 5` → `.timedOut`，總耗時 < 3 秒）、`testMissingWorktreeCouldNotStart`。
- [ ] **Step 2: `TEST WorktreeSetupRunnerTests`**，預期失敗。
- [ ] **Step 3: 實作**：`Foundation.Process`，`currentDirectoryURL` 設 worktree，stdout/stderr 併同一 pipe，環境＝繼承環境疊上 `environment` 再 `removingControlVariables`；逾時先 `terminate()`、2 秒後 `kill(SIGKILL)`；尾端用 `OutputTail`（40 行／8 KB）。
- [ ] **Step 4: `TEST WorktreeSetupRunnerTests`** 通過。
- [ ] **Step 5: Commit** `Feat(Workspace): Run project worktree setup commands`

### Task 3: 建立任務時跑初始化並分配 port

**Files:**
- Modify: `Workspace/TaskManager.swift:3-14`（錯誤）、`:63-71`（常數）、`:99-103`（init）、`:217-262`（`performCreate`）、`describe(_:)`
- Modify: `App/AppDelegate.swift:182-200`、`UI/MainWindowController.swift:118`（建構處用預設值即可，確認可編譯）
- Test: `Tests/SplexTests/TaskManagerTests.swift`

**Interfaces:**
- Consumes: Task 1、Task 2
- Produces:
  - `TaskManager.init(..., setupRunner: WorktreeSetupRunning = WorktreeSetupRunner())`（加在 `flush` 之後）
  - `static let portEnvironmentKey = "SPLEX_TASK_PORT"`
  - `TaskManagerError.setupFailed(String)`（訊息含指令輸出尾端）

- [ ] **Step 1: 寫失敗測試**（`FakeWorktreeSetupRunner` 放在測試檔內，記錄 `calls: [(WorktreeSetup, String, [String: String])]`、可設定回傳）：
  - `testCreateAssignsPortAndPassesItToAgent`：`task.port == 4100`、`engine.createdSessions.last?.configuration.environment["SPLEX_TASK_PORT"] == "4100"`。
  - `testPortSkipsPortsOfPersistedTasks`：document 已有 `port: 4100` 的任務 → 新任務 4110。
  - `testCreateRunsSetupBeforeCreatingWorkspace`：runner 收到 worktree 路徑、`environment` 含 Project `environment` 與 `SPLEX_TASK_PORT`；呼叫時 `workspaces.workspaces` 尚未多出任務 Workspace。
  - `testSetupFailureRollsBack`：runner 回 `.failed(exitCode: 1, outputTail: "npm ERR")` → 丟 `.setupFailed`（訊息含 `npm ERR`），`git.calls.suffix(2) == ["removeWorktree <path>", "deleteBranch task/<slug>"]`，沒有任務紀錄。
  - `testNoSetupSkipsRunner`：Project 沒設 → runner 未被呼叫。
  - `testPortsExhaustedFailsBeforeAddingWorktree`：既有 90 個任務占滿 4100…4990 → `.invalidDraft`，`git.calls` 沒有 `addWorktree`。
- [ ] **Step 2: `TEST TaskManagerTests`**，預期失敗。
- [ ] **Step 3: 實作**：`performCreate` 在上限檢查後先算 port（失敗丟 `.invalidDraft("沒有可用的 port")`），`addWorktree` 之後、`createWorkspace` 之前跑 setup，失敗 `rollBack` 後丟 `.setupFailed`；launch environment 加 `SPLEX_TASK_PORT`；`TaskModel` 帶 `port`。
- [ ] **Step 4: `TEST TaskManagerTests`** 通過。
- [ ] **Step 5: Commit** `Feat(Workspace): Run worktree setup and assign ports when creating tasks`

### Task 4: 在檢查表單設定初始化指令

**Files:**
- Modify: `UI/ProjectChecksSheet.swift`（`makeContentView`、`save()`）
- Modify: `DESIGN.md`（Components「任務列與審閱畫面」段補一句初始化指令的位置）
- Test: `Tests/SplexTests/ProjectChecksSheetTests.swift`

**Interfaces:**
- Consumes: `WorktreeSetup`、`WorkspaceManager.saveWorktreeSetup`

- [ ] **Step 1: 寫失敗測試**：`testShowsExistingSetupCommand`、`testSavingBlankSetupClearsIt`（`project.worktreeSetup == nil`）、`testSavingSetupStoresCommandAndTimeout`、`testInvalidSetupTimeoutShowsErrorAndDoesNotSave`。
- [ ] **Step 2: `TEST ProjectChecksSheetTests`**，預期失敗。
- [ ] **Step 3: 實作**：在檢查清單下方加一區「建立 worktree 後先執行」：多行指令欄（`NSTextView` 包在 scroll view，3 行高）、逾時欄（分鐘）、提示「可用 `$SPLEX_TASK_PORT`（起始 port，可用到 +9）」。`save()` 先驗證兩份設定，都通過才一起寫入。
- [ ] **Step 4: `TEST ProjectChecksSheetTests`** 通過，`./Scripts/dev.sh test` 全套通過。
- [ ] **Step 5: Commit** `Feat(Views): Edit the worktree setup command in project checks`

---

## 第 2 期：CLI 擴充與 `awaitingMerge`

### Task 5: `TaskState.awaitingMerge` 與 `submittedCommit`

**Files:**
- Modify: `Workspace/TaskModel.swift:12-21, 32-109`
- Modify（窮舉 switch，全部要處理）：`UI/TaskBarView.swift:17, 42, 201, 228, 286`、`UI/MainWindowController.swift:1007, 1020`、`Control/ControlCommandHandler.swift:270`、`Workspace/TaskManager.swift:428`
- Review（`== .reviewing`／`.working` 比較，逐處判斷語意）：`UI/MainWindowController.swift` 714、966、992、1013、1015、1056、1296、1510、1520；`UI/TaskBarView.swift:34, 246`；`UI/WorkspaceContentViewController.swift` 379、412、536、561；`Workspace/TaskCheckCoordinator.swift:389`；`Workspace/TaskManager.swift:286-302`；`Control/TaskAgentState.swift:86`
- Test: `Tests/SplexTests/TaskManagerTests.swift`、`TaskBarTests.swift`、`TaskMenuTests.swift`、`TerminologyTests.swift`

**Interfaces:**
- Produces: `TaskState.awaitingMerge`；`TaskModel.submittedCommit: String? = nil`；CLI 狀態字串 `"awaitingMerge"`；`TaskState.title` 為「等待 merge」。

語意決定：`awaitingMerge` 不能進審閱（`toggleReview` 停用）、不能合併（合併按鈕隱藏）、可以丟棄（⋯ 選單）、不跑自動檢查、`reconcileOnLaunch` 比照 `working`（worktree 或 Workspace 不見 → `missing`）、Sidebar 第二行顯示「任務 · 等待 merge」。

- [ ] **Step 1: 寫失敗測試**：`testAwaitingMergeRoundTrips`、`testOldRecordHasNoSubmittedCommit`、`testReconcileMarksMissingAwaitingMergeTask`、`TaskBarTests.testAwaitingMergeHidesMergeAndKeepsDiscard`、`TaskMenuTests.testReviewMenuDisabledWhileAwaitingMerge`、`TerminologyTests` 新增「等待 merge」。
- [ ] **Step 2: 執行上述四個測試類別**，預期失敗。
- [ ] **Step 3: 實作**，逐一處理 Files 列出的每一處。
- [ ] **Step 4: 四個測試類別通過**。
- [ ] **Step 5: Commit** `Feat(Workspace): Add the awaiting-merge task state`

### Task 6: 貼上後送出 Return、`push`

**Files:**
- Modify: `Terminal/TerminalSession.swift:113-170`（協定加 `sendReturnKey()`）、`Terminal/Ghostty/GhosttyTerminalSession.swift:153`（已實作，標為協定實作）
- Modify: `Workspace/ReviewFeedbackDelivery.swift`
- Modify: `Workspace/TaskGit.swift`（協定與 `TaskGitCLI`）
- Modify: `Tests/SplexTests/FakeTerminalEngine.swift`（記錄 `sentReturnKeys: Int`）、`Tests/SplexTests/FakeTaskGit.swift`
- Test: `Tests/SplexTests/ReviewFeedbackDeliveryTests.swift`、`Tests/SplexTests/TaskGitTests.swift`

**Interfaces:**
- Produces:
  - `TerminalSession.sendReturnKey()`
  - `ReviewFeedbackDelivery.paste(_ prompt: String, intoTask task: TaskModel, allowUnknownStatus: Bool, submit: Bool = false) async -> Outcome`
  - `ReviewFeedbackDelivery.paste(_ text: String, intoWorkspace workspaceID: WorkspaceID, agent: CodingAgent, allowUnknownStatus: Bool, submit: Bool) async -> Outcome`（任務版改為呼叫這個）
  - `TaskGit.push(branch: String, worktree: String) async throws`（`git push -u origin HEAD:refs/heads/<branch>`，失敗丟 `GitError`）

- [ ] **Step 1: 寫失敗測試**：`testSubmitSendsReturnAfterPaste`（`sentTexts == [text]`、`sentReturnKeys == 1`）、`testDefaultDoesNotSendReturn`、`testBusyDoesNotSendAnything`、`testPasteIntoWorkspaceFindsAgentPane`；`TaskGitTests.testPushSetsUpstreamToTaskBranch`（暫存 bare repo 當 origin，push 後 `git -C bare rev-parse refs/heads/task/x` 等於 worktree HEAD）。
- [ ] **Step 2: 執行兩個測試類別**，預期失敗。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 兩個測試類別通過**。
- [ ] **Step 5: Commit** `Feat(Workspace): Submit pasted text and push task branches`

### Task 7: 查 MR 是否已 merge

**Files:**
- Create: `Workspace/MergeRequestCheck.swift`
- Modify: `Workspace/GitLabClient.swift`（新增查詢與已編碼路徑的 fetch）、`Workspace/GitLabModels.swift`（解碼）
- Test: `Tests/SplexTests/MergeRequestCheckTests.swift`、`Tests/SplexTests/GitLabClientTests.swift`

**Interfaces:**
- Consumes: `GitLabTransport`、`GitLabTokenReading`、`IssueScopeResolver.scope(for:settings:)`、GitLab 設定的 base URL
- Produces:
  - `struct GitLabMergeRequestState: Equatable, Sendable { let iid: Int; let state: String; let sha: String? }`
  - `GitLabClient.mergeRequests(projectPath: String, sourceBranch: String) async throws(GitLabError) -> [GitLabMergeRequestState]`（`GET projects/<整段編碼的 path>/merge_requests?source_branch=<b>&state=all`）
  - `enum MergeCheck: Equatable, Sendable { case merged, open, closedUnmerged, mergedOtherCommit, notFound }`
  - `enum MergeCheck` 的純函式 `static func evaluate(_ requests: [GitLabMergeRequestState], commit: String) -> MergeCheck`，優先序：有 merged 且 `sha == commit` → `.merged`；有 opened → `.open`；有 merged → `.mergedOtherCommit`；有 closed → `.closedUnmerged`；否則 `.notFound`
  - `protocol MergeRequestChecking: Sendable { func check(branch: String, commit: String, repositoryRoot: String) async throws -> MergeCheck }`
  - `struct GitLabMergeChecker: MergeRequestChecking`（組合 resolver、token reader、transport；repo 不是設定的 GitLab 專案時丟 `MergeCheckError.notGitLabProject`，連線錯誤轉 `MergeCheckError.unavailable(String)`）

- [ ] **Step 1: 寫失敗測試**：`evaluate` 每個分支各一（含 `testOldMergedRequestWithDifferentShaIsNotMerged`）；`GitLabClientTests.testMergeRequestsEncodesSubgroupPathOnce`（`lastURL` 的 percentEncodedPath 含 `projects/group%2Fsub%2Fproject/merge_requests`，不含 `%252F`）、`testMergeRequestsDecodesSha`；`MergeRequestCheckTests.testNonGitLabRepositoryThrows`（`ScopeFakeProbe` 回 GitHub origin）。
- [ ] **Step 2: 執行兩個測試類別**，預期失敗。
- [ ] **Step 3: 實作**：已編碼路徑用 `URLComponents.percentEncodedPath` 組，不走 `appendPathComponent`（參考 `GitLabMarkdown.swift:76-80`）。
- [ ] **Step 4: 兩個測試類別通過**。
- [ ] **Step 5: Commit** `Feat(Workspace): Check whether a task branch was merged on GitLab`

### Task 8: `TaskManager` 的送出、重開、關閉與主管上限

**Files:**
- Modify: `Workspace/TaskManager.swift`
- Test: `Tests/SplexTests/TaskManagerSupervisedTests.swift`（新檔，`makeManager` 比照 `TaskManagerTests:21-31`）

**Interfaces:**
- Consumes: Task 5、6、7；`TaskCheckRun`、`TaskGit.worktreeFingerprint`、`commitAll`、`commit(of:repository:)`
- Produces:
  - `struct SupervisedTaskPolicy: Equatable { let maxWorking: Int; let workerSettingsPath: String? }`
  - `var supervisorPolicy: (WorkspaceID) -> SupervisedTaskPolicy? = { _ in nil }`（依 `origin.workspaceID` 查；第 3 期接上）
  - `TaskManager.init(..., mergeChecker: MergeRequestChecking? = nil)`
  - `func submit(_ id: TaskID) async throws -> TaskModel`
  - `func sendFeedback(_ id: TaskID, deliver: @MainActor () async -> ReviewFeedbackDelivery.Outcome) async throws -> ReviewFeedbackDelivery.Outcome`
  - `func close(_ id: TaskID) async throws`
  - `TaskManagerError` 新增：`wrongState(String)`、`checksNotPassed(String)`、`notMerged(MergeCheck)`、`gitLabUnavailable(String)`

規則：
- 上限：`origin` 有 policy 時，只數同一 `origin.workspaceID` 且 `state == .working` 的任務，`>= maxWorking` 丟 `.limitReached(那些任務)`；有 policy 的任務不計入 `cliTaskLimit`。
- `submit`：必須 `.working`；`lastCheck?.outcome == .passed` 且 `lastCheck?.endFingerprint == 目前 worktreeFingerprint`，否則 `.checksNotPassed`（訊息分「沒有檢查」「檢查未通過」「程式碼在檢查後改過」）；接著 `commitAll(message: "Task: <name>")`、`submittedCommit = commit(of: "HEAD", repository: worktreePath)`、`push`，成功才改 `.awaitingMerge` 並存檔；push 失敗維持 `.working`、`submittedCommit` 不變。
- `sendFeedback`：`.working` 直接 `deliver`；`.awaitingMerge` 先檢查名額（滿了丟 `.limitReached`、不呼叫 `deliver`），`deliver` 回 `.pasted` 才改 `.working`；其他狀態丟 `.wrongState`。
- `close`：必須 `.awaitingMerge` 且有 `submittedCommit`；`mergeChecker` 回 `.merged` 才 `runCleanUp(id, from: .deleteWorkspace)`，其他結果丟 `.notMerged(結果)`，checker 丟錯轉 `.gitLabUnavailable`。

- [ ] **Step 1: 寫失敗測試**：`testSupervisorLimitCountsOnlyWorkingTasks`、`testSupervisorLimitsAreCountedPerOwnerWorkspace`（兩個 owner 各 2 個，第五個屬 A → 拒絕，屬 B 但 B 已滿也拒絕，另有 5 個一般 CLI 任務不影響）、`testSupervisedTasksDoNotCountTowardCliLimit`、`testSubmitRequiresPassedCheck`、`testSubmitRejectsStaleFingerprint`、`testSubmitCommitsRecordsHeadAndPushes`（`git.calls` 依序含 `commitAll`、`push task/<slug>`，`submittedCommit` 等於 fake HEAD，狀態 `.awaitingMerge`）、`testSubmitKeepsWorkingWhenPushFails`、`testSendFeedbackReopensWhenPasted`、`testSendFeedbackRejectsWhenLimitFullWithoutDelivering`、`testSendFeedbackKeepsAwaitingMergeWhenBusy`、`testCloseCleansUpOnlyWhenMerged`、`testCloseRejectsOldMergedRequest`（checker 回 `.mergedOtherCommit` → 丟錯、`git.calls` 無 `removeWorktree`）、`testCloseRejectsWorkingTask`。
- [ ] **Step 2: `TEST TaskManagerSupervisedTests`**，預期失敗。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: `TEST TaskManagerSupervisedTests` 與 `TEST TaskManagerTests`** 通過。
- [ ] **Step 5: Commit** `Feat(Workspace): Submit, reopen and close supervised tasks`

### Task 9: 控制協定第 3 版

**Files:**
- Modify: `Shared/ControlProtocol.swift`
- Test: `Tests/SplexTests/ControlProtocolTests.swift`

**Interfaces:**
- Produces:
  - `ControlProtocol.version = 3`、`cliVersion = "0.3.0"`
  - `ControlCommand.taskSubmit(id: String)`、`.taskSend(id: String, message: String)`、`.taskClose(id: String)`；wire 名稱 `task.submit`、`task.send`、`task.close`；ArgumentKeys 加 `message`
  - `ControlErrorCode` 新增 `wrongState = "wrong_state"`、`checksNotPassed = "checks_not_passed"`、`notMerged = "not_merged"`、`setupFailed = "setup_failed"`、`gitLabFailed = "gitlab_failed"`
  - `struct ControlCheckSummary: Codable, Sendable, Equatable { var outcome: String; var stale: Bool; var failedStep: String?; var outputTail: String? }`（outcome 為 `none`／`neverRun`／`queued`／`running`／`passed`／`failed`／`couldNotStart`／`incomplete`）
  - `ControlTaskSummary` 新增 `check: ControlCheckSummary?`、`submittedCommit: String?`、`port: Int?`（init 參數放最後、預設 `nil`；nil 照既有慣例明確 encode 成 null）
  - `ControlResponse.closed(ControlCloseResult)`，`struct ControlCloseResult: Codable, Sendable, Equatable { var id: String; var branch: String }`；JSON `{"ok":true,"result":{"closed":true,"id":…,"branch":…}}`，解碼以 `closed` 鍵區分

- [ ] **Step 1: 寫失敗測試**：`testConstantsMatchSpec` 改 3／`0.3.0`、`testErrorCodeRawValuesMatchSpec` 加五個、三個新指令的 round trip 與 wire JSON、`testTaskSendRequiresMessage`、`testSummaryEncodesNewFieldsAsNull`、`testClosedResultRoundTrips`、`testVersion2SummaryStillDecodes`。
- [ ] **Step 2: `TEST ControlProtocolTests`**，預期失敗。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: `TEST ControlProtocolTests`** 通過。
- [ ] **Step 5: Commit** `Feat(CLI): Add submit, send and close to control protocol 3`

### Task 10: `splex task submit／send／close` 指令列

**Files:**
- Modify: `Shared/ControlCommandLine.swift`（`valueOptions`、`subcommands`、`makeCommand`、`render`、help 各段）
- Test: `Tests/SplexTests/ControlCommandLineTests.swift`

**Interfaces:**
- Consumes: Task 9
- Produces：
  - `splex task submit <id>`、`splex task close <id>`
  - `splex task send <id> (--message <文字> | --message-file <路徑|->)`，沿用 `PromptSource` 與大小上限 `maxPromptBytes`
  - 文字輸出：submit／send 用既有 `keyValueLines`（加 `check`、`submittedCommit`、`port` 列）；close 輸出 `closed\t<id>` 與 `branch\t<branch>`
  - 結束碼：新錯誤碼都是 1；`busy` 維持 3

- [ ] **Step 1: 寫失敗測試**：三個子指令的解析（含 `--message-file -` 讀 stdin、缺 id → `usageError`、send 同時給兩種訊息來源 → `usageError`）、`testRenderClosed`、`testStatusShowsCheckLines`、`testHelpListsNewSubcommands`、`testVersionShowsProtocol3`。
- [ ] **Step 2: `TEST ControlCommandLineTests`**，預期失敗。
- [ ] **Step 3: 實作**；help 寫明「只有開這個任務的主管 Workspace 能用 submit／send／close」與各錯誤碼的意思。
- [ ] **Step 4: `TEST ControlCommandLineTests`** 通過。
- [ ] **Step 5: Commit** `Feat(CLI): Parse task submit, send and close`

### Task 11: 控制端處理新指令、授權與稽核

**Files:**
- Modify: `Control/ControlCommandHandler.swift`
- Modify: `Control/ControlServiceAssembly.swift:48-68`（注入 `checks`、`deliverText`）與其呼叫端（`MainWindowController` 內有 `AgentMonitor` 與 `TaskCheckCoordinator` 的地方）
- Test: `Tests/SplexTests/ControlCommandHandlerTests.swift`、`Tests/SplexTests/SplexCLIEndToEndTests.swift`

**Interfaces:**
- Consumes: Task 6、8、9
- Produces：
  - handler init 新增 `checks: TaskCheckCoordinator` 與 `deliverText: @MainActor (String, TaskModel) async -> ReviewFeedbackDelivery.Outcome`（正式環境＝`ReviewFeedbackDelivery(...).paste(text, intoTask:, allowUnknownStatus: false, submit: true)`）
  - `nonisolated static func summary(of task: TaskModel, evaluation: TaskAgentState.Evaluation? = nil, check: TaskCheckStatus? = nil) -> ControlTaskSummary`
  - `ControlAuditEntry` 新增 `command: String`（`task.new` 照舊；其他指令 `name` 用任務名稱、`prompt` 用訊息或空字串）

規則：
- `taskStatus` 先 `await checks.refreshStaleness(of:)` 再讀 `checks.status(of:)`；`taskList` 不刷新，直接讀 `status(of:)`。
- `submit`／`send`／`close`：任務 `origin?.workspaceID == requester.workspaceID`，否則回 `unauthorized`（訊息「只有開這個任務的主管 Workspace 能操作」），且記稽核 `outcome: "unauthorized"`。
- 錯誤對應：`.wrongState`→`wrong_state`、`.checksNotPassed`→`checks_not_passed`、`.notMerged`→`not_merged`（訊息依 `MergeCheck` 說明，例如「MR 已 merge，但不是目前送出的那一版」）、`.gitLabUnavailable`→`gitlab_failed`、`.setupFailed`→`setup_failed`、push 的 `GitError`→`git_failed`；`send` 的 `Outcome`：`.busy`／`.waiting`／`.statusUnknown`→`busy`、`.noAgent`→`wrong_state`。

- [ ] **Step 1: 寫失敗測試**：`testStatusIncludesCheckAndStaleness`、`testSubmitFromOwnerWorkspaceSucceeds`、`testSubmitFromOtherPaneOfSameWorkspaceSucceeds`、`testSubmitFromOtherWorkspaceIsUnauthorizedAndAudited`、`testManualTaskCannotBeSubmitted`、`testSendDeliversAndReturnsSummary`、`testSendBusyReturnsBusy`、`testSendLimitFullReturnsLimitReached`、`testCloseReturnsClosedResult`、`testCloseNotMergedExplainsWhy`；`SplexCLIEndToEndTests` 加一條 `splex task close` 被拒（not_merged）的端到端案例。
- [ ] **Step 2: 執行兩個測試類別**，預期失敗。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 兩個測試類別通過，`./Scripts/dev.sh test` 全套通過**。
- [ ] **Step 5: Commit** `Feat(CLI): Handle supervised task commands with owner checks`

---

## 第 3 期：主管設定、資料夾、敲門、預設規則

### Task 12: `SupervisorConfig` 與預設值

**Files:**
- Create: `Workspace/SupervisorConfig.swift`、`Workspace/SupervisorDefaults.swift`
- Modify: `Workspace/WorkspaceModels.swift`（`ProjectModel.supervisor`）
- Test: `Tests/SplexTests/SupervisorConfigTests.swift`

**Interfaces:**
- Produces:
  - `struct SupervisorLabels: Codable, Equatable, Sendable { var needsInfo = "needs-info"; var queued = "queued"; var review = "review"; var blocked = "blocked" }`
  - `struct SupervisorConfig: Codable, Equatable, Sendable { var schemaVersion = 1; var gitLabProject: String; var allowedAuthors: [String]; var labelFilter: String = ""; var pollMinutes = 5; var maxConcurrent = 2; var labels = SupervisorLabels(); var checkRetries = 2; var supervisorAllow: [String]; var workerAllow: [String] }`
  - `SupervisorConfig.validated() -> Result<SupervisorConfig, SupervisorConfig.Problem>`，`Problem`：`noAuthors`、`pollOutOfRange`（1…60）、`concurrencyOutOfRange`（1…5）、`retriesOutOfRange`（0…5）、`emptyLabel`、`duplicateLabels`；驗證前把作者與允許清單去空白、去空行、去重
  - `struct SupervisorBinding: Codable, Equatable, Sendable { var directory: String; var workspaceID: WorkspaceID?; var isPaused = false }`，`ProjectModel.supervisor: SupervisorBinding? = nil`
  - `enum SupervisorDefaults { static let rules: String; static let supervisorAllow: [String]; static func workerAllow(checkCommands: [String]) -> [String]; static func config(gitLabProject: String, author: String?, checkCommands: [String]) -> SupervisorConfig }`

預設允許清單：
- 主管：`Bash(glab:*)`、`Bash(splex task:*)`、`Read`、`Edit(needs/**)`、`Write(needs/**)`、`Edit(state.json)`、`Write(state.json)`
- 工作 agent：`Read`、`Edit`、`Write`、`Bash(git status:*)`、`Bash(git diff:*)`、`Bash(git add:*)`、`Bash(git commit:*)`，再加上每個 Project 檢查指令 `Bash(<指令>)`（不含 `git push`，push 只由 `splex task submit` 做）

`rules` 依 spec 第 3 節寫完整規則，必須包含這些小標與內容：`## 每輪流程`（6 步，順序同 spec 3 節表格，第 4 步先投遞待送訊息）、`## 收新東西`（`glab api` 抓 issue 與 task、`updated_after` 減 5 分鐘、白名單與 label 過濾都讀 `supervisor.json`）、`## 分類`（四類加「MR 已 merge 後的留言當新需求」）、`## 防重複`（`<!-- splex-supervisor reply-to:<留言id> -->` 標記與回覆前查重）、`## 派工`（並行上限、模組重疊延後、`splex task new --repo` 帶需求單內容）、`## 驗收與送出`（`splex task status` 讀 check、失敗 `splex task send` 錯誤、重試次數用完加 blocked 並留言、通過後 `splex task submit` 再 `glab mr create --source-branch`、改 review label、回留言附 MR 連結）、`## 收尾`（`splex task close`，被拒就略過）、`## 第一次執行`（建立缺少的 label）。

- [ ] **Step 1: 寫失敗測試**：預設值等於 spec 數值、每個 `Problem`、正規化（`" alice \n\nalice"` → `["alice"]`）、`testWorkerAllowIncludesCheckCommandsAndNoPush`、`testRulesMentionsEveryRequiredSection`（逐一斷言上列小標與 `supervisor.json`、`reply-to:`、`splex task submit`、`splex task send`、`splex task close`、`glab mr create`）、`testProjectSupervisorBindingIsOptional`（舊 JSON 與壞欄位都讀成 nil）。
- [ ] **Step 2: `TEST SupervisorConfigTests`**，預期失敗。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: `TEST SupervisorConfigTests`** 通過。
- [ ] **Step 5: Commit** `Feat(Workspace): Add supervisor configuration and defaults`

### Task 13: 主管資料夾產生器

**Files:**
- Create: `Workspace/SupervisorFolder.swift`
- Test: `Tests/SplexTests/SupervisorFolderTests.swift`（用暫存目錄）

**Interfaces:**
- Consumes: Task 12
- Produces:
  - `struct SupervisorFolder { let url: URL; static func choose(in root: URL, repositoryName: String, exists: (URL) -> Bool) -> SupervisorFolder; var isPresent: Bool; func write(config: SupervisorConfig, rules: String) throws; func readConfig() throws -> SupervisorConfig; func readRules() throws -> String; func supervisorAllowChanged(from old: SupervisorConfig, to new: SupervisorConfig) -> Bool; var workerSettingsPath: String }`
  - `static let defaultRoot = ~/SplexSupervisors`

`write` 產生：`CLAUDE.md`（固定內容，見下）、`RULES.md`、`supervisor.json`（`makeEncoder` 同款排序）、`.claude/settings.json`（`{"permissions":{"allow":[...supervisorAllow]}}`）、`worker-settings.json`（同格式，`workerAllow`）；`needs/` 不存在才建立；`state.json` 不存在才寫 `{"schemaVersion":1}`。所有檔案原子寫入。

`CLAUDE.md` 固定內容：

```markdown
# Splex 主管

這個資料夾由 Splex 管理。每次收到「執行一輪」時：

1. 先用 Read 重新讀 `RULES.md`（工作規則）與 `supervisor.json`（設定值），以最新內容為準。
2. 照 `RULES.md` 的「每輪流程」做完一輪，最後簡短說明這輪做了什麼。

不要修改 `CLAUDE.md`、`RULES.md`、`supervisor.json` 與 `.claude/`；這些由 Splex 的「編輯主管」維護。
```

- [ ] **Step 1: 寫失敗測試**：`testChooseAppendsSuffixWhenTaken`（`repo`、`repo-2` 都有 → `repo-3`）、`testWriteCreatesAllFiles`、`testWriteKeepsExistingNeedsAndState`、`testSettingsJsonHasAllowList`、`testReadConfigRoundTrips`、`testSupervisorAllowChangedDetectsOnlyThatList`、`testClaudeMdIsFixedText`。
- [ ] **Step 2: `TEST SupervisorFolderTests`**，預期失敗。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: `TEST SupervisorFolderTests`** 通過。
- [ ] **Step 5: Commit** `Feat(Workspace): Generate supervisor folders`

### Task 14: 工作 agent 帶 `--settings` 啟動

**Files:**
- Modify: `Workspace/TaskManager.swift:63-67, 241-251`
- Test: `Tests/SplexTests/TaskManagerSupervisedTests.swift`、`Tests/SplexTests/TaskManagerTests.swift`（`launchCommand` 逐字比對的測試要更新）

**Interfaces:**
- Consumes: `SupervisedTaskPolicy.workerSettingsPath`（Task 8）
- Produces：`static let settingsEnvironmentKey = "SPLEX_TASK_SETTINGS"`；claude 的啟動指令改為

```
"${SHELL:-/bin/zsh}" -lic 'claude ${SPLEX_TASK_SETTINGS:+--settings "$SPLEX_TASK_SETTINGS"} -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'
```

（路徑經環境變數傳入，不拼進指令字串；codex 不變。）

- [ ] **Step 1: 寫失敗測試**：`testSupervisedTaskGetsWorkerSettingsEnvironment`、`testManualTaskHasNoSettingsEnvironment`、`testWorkerSettingsPathWithSpaceAndQuoteIsPassedIntact`（policy 路徑 `/tmp/my repo/it's/worker-settings.json`，環境變數值逐字相等）、`testClaudeLaunchCommandText`（逐字比對上面的指令）。
- [ ] **Step 2: 執行兩個測試類別**，預期失敗。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 兩個測試類別通過**。
- [ ] **Step 5: Commit** `Feat(Workspace): Launch supervised workers with their settings file`

### Task 15: 追蹤窗格的未送出輸入

**Files:**
- Modify: `Terminal/Ghostty/GhosttySurfaceView.swift:27, 318-323, 468, 478-480, 512`
- Modify: `Terminal/Ghostty/GhosttyTerminalSession.swift:49`、`Terminal/TerminalSession.swift:68, 89`
- Modify: `Workspace/WorkspaceManager.swift:1594`
- Test: `Tests/SplexTests/TerminalUserInputTests.swift`、`Tests/SplexTests/WorkspaceManagerTests.swift`（或既有 attention 測試檔）

**Interfaces:**
- Produces:
  - `enum TerminalUserInput: Equatable, Sendable { case text, submit, interrupt, other }`
  - `GhosttySurfaceView.classify(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String?, isComposing: Bool) -> TerminalUserInput`（static，純函式）
  - `onUserInput: ((TerminalUserInput) -> Void)?`；協定方法改為 `terminalSessionDidReceiveUserInput(_ session: TerminalSession, kind: TerminalUserInput)`
  - `WorkspaceManager.hasUnsentInput(_ sessionID: SessionID) -> Bool`

分類：Return／keypad Enter 且非組字中 → `.submit`；Ctrl-C → `.interrupt`；組字中任何鍵、可見字元 → `.text`；方向鍵、功能鍵等 → `.other`。貼上、拖放 → `.text`；`insertText` 不是由 `keyDown` 觸發時（輸入法選單、聽寫）→ `.text`。`WorkspaceManager`：`.text` 設旗標、`.submit`／`.interrupt` 清旗標、`.other` 不變；四種都照舊清 `pendingAttention`（Answered Rule 不變）。Splex 自己 `sendText` 不經過這條路徑，不影響旗標。

- [ ] **Step 1: 寫失敗測試**：`testReturnIsSubmit`、`testReturnWhileComposingCountsAsText`、`testControlCIsInterrupt`、`testLetterIsText`、`testArrowIsOther`；manager：`testTextSetsUnsentInput`、`testSubmitClearsUnsentInput`、`testOtherKeepsUnsentInput`、`testSendTextDoesNotSetUnsentInput`、`testAnyInputStillClearsAnsweredAttention`。
- [ ] **Step 2: 執行兩個測試類別**，預期失敗。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 兩個測試類別通過**。
- [ ] **Step 5: Commit** `Feat(Terminal): Track unsent input per pane`

### Task 16: `SupervisorManager`

**Files:**
- Create: `Workspace/SupervisorManager.swift`
- Modify: `Workspace/WorkspaceManager.swift`（`saveSupervisorBinding(_:forRepository:)`、刪除 Workspace 時通知）
- Modify: `App/AppDelegate.swift`／`UI/MainWindowController.swift`（建構、接上 `tasks.supervisorPolicy`）
- Test: `Tests/SplexTests/SupervisorManagerTests.swift`

**Interfaces:**
- Consumes: Task 12、13、14；`WorkspaceManager.createWorkspace(name:workingDirectory:linkToProject:firstLaunch:select:projectID:)`、`deleteWorkspace`
- Produces:
  - `protocol SupervisorGitLabLookup: Sendable { func projectPath(forRepository root: String) async -> String?; func currentUsername() async -> String? }`（正式實作用 `IssueScopeResolver` 與 `GitLabClient.currentUser()`）
  - `struct SupervisorDraft: Equatable { var config: SupervisorConfig; var rules: String }`
  - `enum SupervisorSaveResult: Equatable { case saved, needsRestart }`
  - `@MainActor final class SupervisorManager`：
    - `init(workspaces: WorkspaceManager, tasks: TaskManager, gitLab: SupervisorGitLabLookup, folderRoot: URL = SupervisorFolder.defaultRoot, fileExists: @escaping (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) })`
    - `func binding(forRepository root: String) -> SupervisorBinding?`
    - `func makeDraft(forRepository root: String) async throws -> SupervisorDraft`（已有主管讀資料夾；沒有則用 `SupervisorDefaults.config`，GitLab 專案解析不到丟 `SupervisorError.notGitLabProject`）
    - `func create(_ draft: SupervisorDraft, forRepository root: String) throws -> WorkspaceID`
    - `func save(_ draft: SupervisorDraft, forRepository root: String) throws -> SupervisorSaveResult`
    - `func restart(forRepository root: String) throws`、`func remove(forRepository root: String) -> String`（回傳保留的資料夾路徑）、`func setPaused(_ paused: Bool, forRepository root: String)`、`func regenerate(forRepository root: String) throws`
    - `func policy(forWorkspace id: WorkspaceID) -> SupervisedTaskPolicy?`、`func supervisor(forWorkspace id: WorkspaceID) -> (root: String, binding: SupervisorBinding, config: SupervisorConfig)?`

規則：建立的 Workspace 名稱「主管 · <repo 目錄名>」，`projectID` 為該 Project，`firstLaunch` 指令 `"${SHELL:-/bin/zsh}" -lic 'claude; exec "${SHELL:-/bin/zsh}" -l'`；使用者從 Sidebar 關閉主管 Workspace 等同 `remove`（binding 清除、資料夾保留）。`save` 時主管允許清單有變回 `.needsRestart`。

- [ ] **Step 1: 寫失敗測試**（fake lookup、暫存 folderRoot、`FakeTerminalEngine`）：`testMakeDraftUsesDefaultsAndCurrentUser`、`testMakeDraftThrowsForNonGitLabRepository`、`testCreateWritesFolderAndOpensWorkspaceInProjectGroup`、`testCreateRejectsInvalidConfig`、`testSaveReportsRestartOnlyWhenSupervisorAllowChanged`、`testPolicyUsesConfiguredLimitAndWorkerSettings`、`testRemoveKeepsFolderAndClearsBinding`、`testDeletingSupervisorWorkspaceRemovesBinding`、`testRegenerateRecreatesMissingFolder`。
- [ ] **Step 2: `TEST SupervisorManagerTests`**，預期失敗。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: `TEST SupervisorManagerTests`** 通過。
- [ ] **Step 5: Commit** `Feat(Workspace): Manage repo supervisors`

### Task 17: 敲門判斷與 `SupervisorTicker`

**Files:**
- Create: `Workspace/SupervisorKnock.swift`、`Workspace/SupervisorTicker.swift`
- Modify: `UI/MainWindowController.swift`（比照 `issueRefresher` 建構與 `start()`）
- Test: `Tests/SplexTests/SupervisorKnockTests.swift`、`Tests/SplexTests/SupervisorTickerTests.swift`

**Interfaces:**
- Consumes: Task 6（`paste(_:intoWorkspace:agent:allowUnknownStatus:submit:)`）、Task 15、Task 16；`WorkspaceManager.agentPane(running:in:)`、`AgentPaneStatus.resolve`
- Produces:
  - `enum KnockSkipReason: Equatable { case paused, folderMissing, notRunning, busy, waiting, unknown, unsentInput, userWatching, notDue }`
  - `enum KnockDecision: Equatable { case knock; case skip(KnockSkipReason) }`
  - `struct KnockInput: Equatable { var isPaused: Bool; var folderExists: Bool; var agent: AgentPaneStatus; var hasUnsentInput: Bool; var isUserWatching: Bool; var isDue: Bool; var isManual: Bool }`
  - `enum SupervisorKnock { static func decide(_ input: KnockInput) -> KnockDecision; static func message(at date: Date) -> String }`（`"執行一輪（Splex 排程 HH:mm）"`，24 小時制、本地時區）
  - `@MainActor final class SupervisorTicker`：`init(supervisors: SupervisorManager, workspaces: WorkspaceManager, deliver: @escaping @MainActor (String, WorkspaceID) async -> ReviewFeedbackDelivery.Outcome, isUserWatching: @escaping @MainActor (WorkspaceID) -> Bool, interval: Duration = .seconds(30), sleep: ... , now: @escaping () -> Date = Date.init)`；`start()`、`stop()`、`tick() async`（測試直接呼叫）、`runNow(_ workspaceID: WorkspaceID) async -> KnockDecision`、`nextRunAt(_:) -> Date?`、`lastSkip(_:) -> KnockSkipReason?`；`var onChange: (() -> Void)?`

判斷順序（第一個成立的就回傳）：paused → folderMissing → notRunning（`.none`）→ waiting → busy → unknown → （非 manual 才看）unsentInput → userWatching → notDue → knock。manual 不看 unsentInput、userWatching、notDue。`isDue`：上次敲門時間＋`pollMinutes` ≤ now；第一次為 ticker 啟動 30 秒後。敲門成功（`.pasted`）才更新上次時間。`isUserWatching`＝主視窗是 key window、選取的是該 Workspace 且主管窗格是作用中窗格。

- [ ] **Step 1: 寫失敗測試**：`decide` 每個原因一條、`testManualIgnoresUnsentInputWatchingAndDue`、`testManualStillSkipsBusy`、`testMessageFormat`；ticker：`testTickKnocksWhenIdleAndDue`（deliver 收到訊息與 workspaceID）、`testTickSkipsWhenNotDue`、`testFailedDeliveryDoesNotAdvanceSchedule`、`testRunNowKnocksImmediately`、`testPausedSupervisorIsSkipped`。
- [ ] **Step 2: 執行兩個測試類別**，預期失敗。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 兩個測試類別通過**。
- [ ] **Step 5: Commit** `Feat(Workspace): Knock on idle supervisors on a schedule`

### Task 18: 主管 Workspace 不套用回答完成 WAIT

**Files:**
- Modify: `Workspace/WorkspaceManager.swift:1171`（`raiseAgentAlert`）
- Modify: 接線處（Task 16 建構 `SupervisorManager` 的地方）
- Test: `Tests/SplexTests/WorkspaceAttentionTests.swift`（或既有 attention 測試檔）

**Interfaces:**
- Produces：`WorkspaceManager.suppressesAnsweredAlert: (WorkspaceID) -> Bool = { _ in false }`；接上 `{ supervisors.supervisor(forWorkspace: $0) != nil }`

- [ ] **Step 1: 寫失敗測試**：`testAnsweredAlertSuppressedForSupervisorWorkspace`（`raiseAgentAlert(.answered…)` 回 false、無 pending attention、`onAttentionRaised` 未被呼叫）、`testWaitingAlertStillRaisedForSupervisorWorkspace`、`testOtherWorkspacesUnaffected`。
- [ ] **Step 2: 執行測試類別**，預期失敗。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 通過**。
- [ ] **Step 5: Commit** `Feat(Workspace): Keep supervisor rounds out of the answered rule`

### Task 19: 主管設定表單與選單入口

**Files:**
- Create: `UI/SupervisorSheet.swift`
- Modify: `UI/MainMenu.swift:96-110`（任務選單）、`UI/MainWindowController.swift`（action 與選單驗證，比照 `editTaskChecks:980`、`:1513`）、`UI/WorkspaceSidebarViewController.swift:686-700`（群組右鍵）
- Test: `Tests/SplexTests/SupervisorSheetTests.swift`、`Tests/SplexTests/TaskMenuTests.swift`

**Interfaces:**
- Consumes: Task 16
- Produces：`SupervisorSheet.present(repositoryRoot: String, on window: NSWindow, supervisors: SupervisorManager, workspaces: WorkspaceManager, tasks: TaskManager)`；選單項目「設定主管…」／「編輯主管…」「移除主管…」（依 `binding(forRepository:)` 切換）

表單：spec 第 5 節欄位表全部欄位；GitLab 專案唯讀；作者與兩份允許清單、規則用多行文字框；規則旁「還原預設」只還原規則文字，允許清單旁各有「還原預設」；Project 沒有檢查時顯示警告列與「編輯檢查」按鈕（開 `ProjectChecksSheet`）；按鈕「建立」（新）或「儲存」，`save` 回 `.needsRestart` 時按鈕文字改「儲存並重新啟動主管」並在儲存後呼叫 `restart`；驗證錯誤顯示在表單底部、不關閉；`makeDraft` 丟 `notGitLabProject` 時顯示「這個 repo 的 origin 不是設定的 GitLab，不能設定主管」並只留「關閉」。移除主管前用 sheet 確認，完成後告知保留的資料夾路徑。

- [ ] **Step 1: 寫失敗測試**：`testPrefillsDefaults`、`testRestoreDefaultRulesOnlyResetsRules`、`testShowsChecksWarningWhenProjectHasNoChecks`、`testCreateCallsManagerAndCloses`、`testInvalidConfigShowsErrorAndStaysOpen`、`testSaveButtonSaysRestartWhenSupervisorAllowEdited`、`testNonGitLabRepositoryShowsMessage`；`TaskMenuTests.testSupervisorMenuTitleDependsOnBinding`。
- [ ] **Step 2: 執行兩個測試類別**，預期失敗。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 兩個測試類別通過**。
- [ ] **Step 5: Commit** `Feat(Views): Set up and edit repo supervisors`

### Task 20: 主管列、Sidebar 標示與「開啟 MR」

**Files:**
- Create: `UI/SupervisorBarView.swift`
- Modify: `UI/WorkspaceContentViewController.swift:82, 214-218, 559-574`（主管 Workspace 顯示 `SupervisorBarView`，比照 `taskBar`）
- Modify: `UI/WorkspaceSidebarViewController.swift:567`（主管 Workspace 第二行「主管 · 下一輪 HH:mm」或略過原因）
- Modify: `UI/TaskBarView.swift`（`awaitingMerge` 顯示「開啟 MR」）
- Modify: `DESIGN.md`（Components 新增「主管列」段，Behavior Rules 補「主管 Workspace 不套用回答完成 WAIT」）
- Test: `Tests/SplexTests/SupervisorBarTests.swift`、`Tests/SplexTests/TaskBarTests.swift`

**Interfaces:**
- Consumes: Task 16、17
- Produces：`enum SupervisorBarAction { case pause, resume, runNow, edit, openFolder, restart, regenerate }`；`SupervisorBarView.update(status: SupervisorBarStatus)`，`struct SupervisorBarStatus: Equatable { var isPaused: Bool; var nextRunAt: Date?; var lastSkip: KnockSkipReason?; var folderMissing: Bool; var isRunning: Bool }`

顯示：暫停／繼續、立即執行、編輯主管、開啟資料夾；狀態文字依序「資料夾不見了」＋「重新產生」、「主管沒在執行」＋「重新啟動」、「已暫停」、「主管窗格有未送出的輸入」（`lastSkip == .unsentInput`）、「下一輪 HH:mm」。「開啟 MR」開 `<GitLab base>/<config.gitLabProject>/-/merge_requests?scope=all&state=all&source_branch=<branch>`（branch URL 編碼）；任務的主管查不到時按鈕隱藏。

- [ ] **Step 1: 寫失敗測試**：每種狀態文字一條、`testRunNowSendsAction`、`TaskBarTests.testAwaitingMergeShowsOpenMergeRequest`（URL 逐字比對，branch 含 `/` 要編碼）、`testOpenMergeRequestHiddenWithoutSupervisor`。
- [ ] **Step 2: 執行兩個測試類別**，預期失敗。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 兩個測試類別通過，`./Scripts/dev.sh test` 全套通過**。
- [ ] **Step 5: Commit** `Feat(Views): Show supervisor controls and open task merge requests`

### Task 21: 文件與實機驗收

**Files:**
- Modify: `README.md`（CLI 段落：`submit`／`send`／`close`、協定 3、主管功能簡介）
- Modify: `Docs/specs/2026-11-16-repo-supervisor-design.md`（新增「實作備註」與「實機驗收結果」章節）

- [ ] **Step 1: 請使用者審閱 `SupervisorDefaults.rules` 全文**（spec 9 節待定事項），依意見修改並重跑 `TEST SupervisorConfigTests`。
- [ ] **Step 2: 請使用者指定沙盒 GitLab 專案**（spec 9 節），之後照 spec 第 7 節「實機驗收」情境逐步走：開 issue → `needs-info` → 回覆後 `queued` → 派任務（確認 `SPLEX_TASK_PORT` 與初始化指令有跑）→ 檢查失敗丟回 → 通過、`submit`、MR、`review` → MR 留言 → 修正重送 → 使用者 merge → `close` 清理；再驗並行上限（滿額時 MR 意見被延後、下一輪優先）與相同模組依序。每步結果寫進 spec。
- [ ] **Step 3: 驗兩個 Review Focus 項目的實機行為**：主管窗格用注音打字到一半停 6 分鐘不送出 → 沒有被敲門；從其他 Workspace 的 claude 執行 `splex task close <主管任務>` → `unauthorized`。
- [ ] **Step 4: Commit** `Docs: Record repo supervisor implementation notes and acceptance`
