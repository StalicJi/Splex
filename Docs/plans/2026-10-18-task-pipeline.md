# 任務一條龍 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 Splex 裡完成「建任務 → worktree＋branch → Workspace 跑 claude → 審 diff → squash 合併或丟棄 → 清理」整條流程。

**Architecture:** Workspace 層新增獨立的任務模組（`TaskModel`、`TaskRepository`、`TaskGit`、`TaskManager`），透過 `WorkspaceManager` 的公開介面建立與刪除 Workspace，`WorkspaceModel` 不知道任務存在。UI 層新增表單、任務列、審閱畫面與合併 sheet；審閱沿用 Git 歷史的 `GitChangesPane`，為此先把它對 commit 的依賴抽成 `GitChangeSource` 協定。

**Tech Stack:** Swift、AppKit、XCTest、`/usr/bin/git`（經由 `GitCommandRunner`）。

**Spec:** `Docs/specs/2026-10-18-task-pipeline-design.md`

## Global Constraints

- Workspace 層（`Workspace/`）不 import AppKit；相依方向 `UI → Workspace`。
- 程式碼註解、UI 文字、錯誤說明一律繁體中文（台灣用語）；git 的 stderr 原文照顯示，不翻譯。
- branch 前綴 `task/`；worktree 位置 `<repo 上一層>/<repo 資料夾名稱>.worktrees/<slug>`；slug 上限 40 字元。
- 啟動指令固定為 `exec "${SHELL:-/bin/zsh}" -lic 'claude "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'`，任務描述只經環境變數 `SPLEX_TASK_PROMPT` 傳遞。
- 合併一律本機 `git merge --squash` 後 commit；不 push、不開 PR。
- 寫入型 git 指令不設 `GIT_OPTIONAL_LOCKS=0`；唯讀指令維持現狀。
- 快捷鍵：新任務 ⇧⌘N；審閱畫面 ⌘R 重新整理、Esc 繼續修改。
- 測試指令（以下簡稱 `$TEST`）：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' test`，單一測試類別加 `-only-testing:SplexTests/<類別>`。
- 在 `main` 上 commit，不開分支；commit 格式 `Type(Scope): Subject`，內文為編號句子，結尾附上 session 指定的 `Co-Authored-By` 與 `Claude-Session` 兩行。
- 新的 Swift 檔放進既有資料夾即可（專案使用 synchronized folder，不必改 `project.pbxproj`）。

## Review Focus

1. 任務描述含引號、`$`、反引號、換行、中文 → claude 拿到的 prompt 與輸入完全相同（Task 5 `testFirstLaunchPassesPromptOnlyThroughEnvironment`）。
2. 主工作目錄有未暫存修改、且和任務改到同一個檔案 → 合併前就擋下並列出檔案，使用者的修改不被碰（Task 4 `testPreflightReportsOverlappingUnstagedAndUntrackedPaths`）。
3. squash 衝突 → 主工作目錄回到合併前的樣子，原本未暫存的修改仍在（Task 4 `testConflictingSquashRestoresMainWorkingTree`）。
4. 建立到一半失敗（例如 Workspace 建不起來）→ 已建的 worktree 與 branch 被倒序移除，不留紀錄（Task 6 `testCreateRollsBackWhenWorkspaceCannotBeCreated`）。
5. repo 上一層沒有 `<repo>.worktrees` 資料夾、或名稱全是中文 → 仍能建立（Task 3 `testAddWorktreeCreatesMissingParentFolder`、Task 2 `testChineseOnlyNameFallsBackToDateSequence`）。

---

### Task 0: 驗證 spec 的兩個風險（手動，不留程式碼）

**Files:** 無

- [x] **Step 1:** 以 `env -i HOME=$HOME SHELL=/bin/zsh PATH=/usr/bin:/bin SPLEX_TASK_PROMPT=<含引號、$、反引號、換行的文字> /bin/sh -c '<啟動指令>'` 模擬 Finder 啟動的 App，確認找得到 claude、prompt 逐字相同；`claude --help` 確認位置參數 prompt 會進入互動模式。
  預期：（原手動步驟）claude 進入互動模式，第一則訊息就是那兩行原文（`$HOME` 未展開）；`/exit` 後回到 shell 提示字元，不出現「按任意鍵」畫面。
- [x] **Step 2:** 把結果記在 spec 第 11 節對應兩行的末尾（「已驗證，2026-10-18」或實際差異）。行為不符時停下來回報，不繼續後面的任務。
- [x] **Step 3:** Commit：`Docs(Project): Record task launch command verification`。

### Task 1: `GitChangeSource` 協定，讓變更分頁不綁 commit

**Files:**
- Create: `Workspace/GitChangeSource.swift`
- Modify: `UI/GitChangesPane.swift`（`show(_:repository:)`、`loadDiff(for:)`）、`UI/GitExpandedChangesList.swift`（`show(_:repository:)`、section 的 `load(from:)`）、`UI/GitHistoryViewController.swift`（呼叫端）
- Test: `Tests/SplexTests/GitHistoryViewTests.swift`、`Tests/SplexTests/GitDiffViewTests.swift`（回歸）

**Interfaces:**
- Produces:
  ```swift
  /// 一組可以逐檔讀 diff 的變更：commit 的變更或任務的審閱範圍。
  protocol GitChangeSource: Sendable {
      var changes: [GitFileChange] { get }
      /// 沒有任何變更時顯示的說明。
      var emptyMessage: String { get }
      func diff(of change: GitFileChange) async throws -> GitDiff
  }
  struct GitCommitChanges: GitChangeSource  // init(detail: GitCommitDetail, repository: GitRepository)；emptyMessage = "這個 commit 沒有檔案變更。"
  ```
  `GitChangesPane.show(_ source: GitChangeSource?)`、`GitExpandedChangesList.show(_ source: GitChangeSource)`。

- [ ] **Step 1:** 在 `GitHistoryViewTests` 加 `testChangesPaneShowsAnyChangeSource`：建立假 `GitChangeSource`（兩個 `.modified` 檔、`diff` 回傳一行新增），`GitChangesPane().show(fake)` 後斷言檔案樹有 2 列、第一個檔的 diff 檢視顯示那一行；`show(空來源)` 時 diff 區顯示 `fake.emptyMessage`。
- [ ] **Step 2:** `$TEST -only-testing:SplexTests/GitHistoryViewTests`，預期編譯失敗（`GitChangeSource` 未定義）。
- [ ] **Step 3:** 實作協定與 `GitCommitChanges`（內部呼叫 `repository.diff(of:in: detail.commit)`），把 `GitChangesPane`、`GitExpandedChangesList` 的 `detail`／`repository` 欄位換成 `source`；`GitHistoryViewController` 改傳 `GitCommitChanges(detail:repository:)`。
- [ ] **Step 4:** `$TEST -only-testing:SplexTests/GitHistoryViewTests -only-testing:SplexTests/GitDiffViewTests`，全部通過。
- [ ] **Step 5:** Commit：`Refactor(Views): Let the changes pane show any change source`。

### Task 2: 任務資料模型、slug 與 `tasks.json`

**Files:**
- Create: `Workspace/TaskModel.swift`、`Workspace/TaskSlug.swift`、`Workspace/TaskRepository.swift`
- Test: `Tests/SplexTests/TaskSlugTests.swift`、`Tests/SplexTests/TaskRepositoryTests.swift`

**Interfaces:**
- Produces:
  ```swift
  struct TaskID: Hashable, Codable, Sendable, CustomStringConvertible  // 比照 WorkspaceID 的寫法
  enum TaskState: Codable, Equatable, Sendable {
      case working, reviewing, missing
      case cleanupFailed(step: CleanupStep, message: String)
  }
  enum CleanupStep: String, Codable, Sendable { case deleteWorkspace, removeWorktree, deleteBranch }
  struct TaskModel: Codable, Equatable, Sendable, Identifiable {
      let id: TaskID; var name: String; var prompt: String
      let repositoryRoot: String; var baseBranch: String; let baseCommit: String
      let branch: String; let worktreePath: String; let workspaceID: WorkspaceID
      var state: TaskState; let createdAt: Date
  }
  struct TaskDocument: Codable, Equatable { static let currentSchemaVersion = 1; var schemaVersion: Int; var tasks: [TaskModel] }
  enum TaskSlug {
      /// 名稱轉 slug；結果為空時回傳 nil。
      static func slug(from name: String) -> String?
      /// slug 為 nil 時用 `yyyyMMdd-N`，N 從 1 起跳、跳過 `existing` 裡已用過的。
      static func resolve(name: String, date: Date, existing: Set<String>) -> String
      static func branch(for slug: String) -> String          // "task/<slug>"
      static func worktreePath(for slug: String, repositoryRoot: String) -> String
  }
  final class TaskRepository: Sendable  // init(fileURL:)、static defaultFileURL()、load() -> TaskLoadResult、save(_:)
  enum TaskLoadResult: Equatable { case empty, loaded(TaskDocument), recovered(reason: String, backupURL: URL?) }
  ```

- [ ] **Step 1: slug 測試**（`TaskSlugTests`）
  - `testSlugLowercasesAndJoinsWithHyphens`：`slug(from: "Fix Login  Bug!")` == `"fix-login-bug"`。
  - `testSlugTrimsHyphensAndLimitsLength`：`slug(from: "--a/b--")` == `"a-b"`；60 個 `x` 的結果長度 40。
  - `testChineseOnlyNameFallsBackToDateSequence`：`resolve(name: "修登入", date: 2026-10-18, existing: ["20261018-1"])` == `"20261018-2"`。
  - `testBranchAndWorktreePath`：`branch(for: "a")` == `"task/a"`；`worktreePath(for: "a", repositoryRoot: "/w/splex")` == `"/w/splex.worktrees/a"`。
- [ ] **Step 2: repository 測試**（`TaskRepositoryTests`，比照 `WorkspaceRepositoryTests`）：存讀來回相等（含 `cleanupFailed(step: .removeWorktree, message: "x")`）、檔案不存在回 `.empty`、壞 JSON 回 `.recovered` 且原檔改名為 `tasks.unreadable-*.json`、`schemaVersion` 比目前新時 `.recovered`。
- [ ] **Step 3:** `$TEST -only-testing:SplexTests/TaskSlugTests -only-testing:SplexTests/TaskRepositoryTests`，預期編譯失敗。
- [ ] **Step 4:** 實作。`TaskRepository` 結構照 `WorkspaceRepository`（原子寫入、備份、`VersionProbe`），檔名 `tasks.json`，與 `workspaces.json` 同資料夾；slug 規則見 spec 4.2。
- [ ] **Step 5:** 同 Step 3 的指令，全部通過。
- [ ] **Step 6:** Commit：`Feat(Function): Add task model, slug rules and tasks.json storage`。

### Task 3: `TaskGit`：建立、檢查與清理 worktree

**Files:**
- Create: `Workspace/TaskGit.swift`
- Modify: `Workspace/GitCommandRunner.swift`（`run` 加參數）
- Test: `Tests/SplexTests/TaskGitTests.swift`（暫存資料夾裡的真 repo，輔助函式照 `GitRepositoryTests` 的 `git(_:)`、`write(_:_:)`）

**Interfaces:**
- Consumes: `GitCommandRunner`、`GitError`。
- Produces:
  ```swift
  // GitCommandRunner.run 新增兩個有預設值的參數，既有呼叫端不必改：
  func run(_ arguments: [String], in directory: String, maxOutputBytes: Int = .max,
           isReadOnly: Bool = true, acceptedExitCodes: Set<Int32> = [0]) async throws -> GitCommandOutput
  // isReadOnly == false 時不設 GIT_OPTIONAL_LOCKS；exit code 在 acceptedExitCodes 內視為成功。

  protocol TaskGit: Sendable {
      func currentBranch(repository: String) async throws -> String?          // detached 時 nil
      func localBranches(repository: String) async throws -> [String]
      func commit(of ref: String, repository: String) async throws -> String  // rev-parse
      func branchExists(_ branch: String, repository: String) async throws -> Bool
      func addWorktree(repository: String, path: String, branch: String, baseCommit: String) async throws
      func headBranch(worktree: String) async throws -> String?
      /// 目錄已不存在時改做 `git worktree prune`。
      func removeWorktree(repository: String, path: String) async throws
      /// branch 不存在時不報錯。
      func deleteBranch(_ branch: String, repository: String) async throws
  }
  struct TaskGitCLI: TaskGit  // init(runner: GitCommandRunner = GitCommandRunner())
  ```

- [ ] **Step 1: 測試**
  - `testAddWorktreeCreatesBranchAtBaseCommit`：repo 有兩個 commit，`addWorktree(..., baseCommit: 第一個)` 後 `headBranch(worktree:)` == `"task/a"`，worktree 的 HEAD 等於第一個 commit。
  - `testAddWorktreeCreatesMissingParentFolder`：worktree 路徑的上一層 `<repo>.worktrees` 事先不存在，仍成功。
  - `testRemoveWorktreeAndDeleteBranch`：移除後目錄不在、`git worktree list` 不含它、`branchExists` 為 false；再呼叫一次兩個方法都不拋錯。
  - `testRemoveWorktreePrunesWhenFolderIsGone`：先手動刪資料夾，`removeWorktree` 成功且 `git worktree list` 不再列出。
  - `testBranchQueries`：`currentBranch` == `"main"`；`localBranches` 含 `main`；`commit(of: "main")` 為 40 字元。
- [ ] **Step 2:** `$TEST -only-testing:SplexTests/TaskGitTests`，預期編譯失敗。
- [ ] **Step 3:** 實作 runner 參數與 `TaskGitCLI`。`addWorktree` 用 `git worktree add -b <branch> <path> <baseCommit>`（`isReadOnly: false`）；`removeWorktree` 用 `git worktree remove --force <path>`。
- [ ] **Step 4:** `$TEST -only-testing:SplexTests/TaskGitTests -only-testing:SplexTests/GitRepositoryTests`，全部通過。
- [ ] **Step 5:** Commit：`Feat(Function): Create and remove task worktrees through git`。

### Task 4: `TaskGit`：審閱範圍、合併前檢查與 squash

**Files:**
- Modify: `Workspace/TaskGit.swift`
- Test: `Tests/SplexTests/TaskGitTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `GitChangeSource`、Task 3 的 `TaskGit`、`GitOutputParser.fileChanges(fromNameStatus:)`、`GitOutputParser.diff(from:isTruncated:)`。
- Produces（加到 `TaskGit` 協定）：
  ```swift
  struct TaskReview: Equatable, Sendable {
      let mergeBase: String
      let changes: [GitFileChange]   // 含未追蹤檔（status .added）
      let insertions: Int; let deletions: Int
      let baseAheadCount: Int        // 基底在 mergeBase 之後多了幾個 commit
  }
  struct MainTreeStatus: Equatable, Sendable {
      let branch: String?
      let stagedPaths: [String]
      let unstagedOrUntrackedPaths: [String]
  }
  enum TaskGitError: Error, Equatable { case conflicts([String]) }

  func review(worktree: String, baseBranch: String) async throws -> TaskReview
  func reviewDiff(of change: GitFileChange, worktree: String, mergeBase: String) async throws -> GitDiff
  func mainTreeStatus(repository: String) async throws -> MainTreeStatus     // git status --porcelain=v1 -z
  func commitCount(from base: String, to branch: String, repository: String) async throws -> Int
  func uncommittedCount(worktree: String) async throws -> Int
  /// 有未 commit 或未追蹤檔案時 `add -A` 並 commit；沒有時回傳 false。
  func commitAll(worktree: String, message: String) async throws -> Bool
  /// 衝突時先 `git reset --merge` 再拋 `TaskGitError.conflicts(衝突路徑)`。
  func squashMerge(branch: String, repository: String) async throws
  func resetMerge(repository: String) async throws
  func commit(repository: String, message: String) async throws             // git commit -F <暫存檔>
  ```
  另在 `Workspace/TaskGit.swift` 提供 `struct TaskReviewChanges: GitChangeSource`（`init(review:worktree:git:)`，`emptyMessage = "這個任務還沒有修改。"`），給審閱畫面用。

- [ ] **Step 1: 測試**（共用情境：main 有 `a.txt`、`b.txt`；從 main 建 worktree；worktree 裡 commit 修改 `a.txt`、未 commit 修改 `b.txt`、新增未追蹤 `c.txt`；之後 main 再多一個只改 `z.txt` 的 commit）
  - `testReviewIncludesCommittedUncommittedAndUntrackedChanges`：`changes` 路徑為 `[a.txt, b.txt, c.txt]`，`c.txt` 為 `.added`；`baseAheadCount` == 1；`z.txt` 不在清單裡。
  - `testReviewDiffShowsUntrackedFileAsAdded`：`c.txt` 的 diff 全部是新增行。
  - `testPreflightReportsOverlappingUnstagedAndUntrackedPaths`：main 上未暫存修改 `a.txt`、新增未追蹤 `c.txt`、暫存 `z2.txt`，`mainTreeStatus` 的 `stagedPaths` == `["z2.txt"]`，`unstagedOrUntrackedPaths` 含 `a.txt`、`c.txt`。
  - `testSquashMergeKeepsUnrelatedUnstagedChanges`：main 上未暫存修改 `z.txt`；`commitAll` 後 `squashMerge`、`commit(message: "任務")`；main 最新 commit 訊息為 `任務`、包含 a/b/c 的修改；`z.txt` 仍是未暫存修改。
  - `testConflictingSquashRestoresMainWorkingTree`：main 另外 commit 修改 `a.txt` 同一行，main 上再未暫存修改 `z.txt`；`squashMerge` 拋 `.conflicts(["a.txt"])`；之後 `git status --porcelain` 只剩 ` M z.txt`。
  - `testCommitAllReturnsFalseWhenClean`、`testCommitCountAndUncommittedCount`。
- [ ] **Step 2:** `$TEST -only-testing:SplexTests/TaskGitTests`，新測試失敗。
- [ ] **Step 3:** 實作。`review`：`mergeBase = git merge-base <base> HEAD`；已追蹤變更 `git diff --name-status -M <mergeBase>`；未追蹤 `git ls-files --others --exclude-standard -z`；行數 `git diff --numstat <mergeBase>` 加上未追蹤檔的行數；`baseAheadCount = git rev-list --count <mergeBase>..<base>`。`reviewDiff`：未追蹤檔用 `git diff --no-index --no-color -- /dev/null <path>`（`acceptedExitCodes: [0, 1]`），其他用 `git diff --no-color <mergeBase> -- <paths>`，沿用 `GitCLIRepository` 的輸出上限。衝突路徑取自 `git diff --name-only --diff-filter=U`。
- [ ] **Step 4:** `$TEST -only-testing:SplexTests/TaskGitTests`，全部通過。
- [ ] **Step 5:** Commit：`Feat(Function): Review, check and squash merge task branches`。

### Task 5: Workspace 第一個終端機的一次性啟動設定

**Files:**
- Modify: `Workspace/WorkspaceManager.swift`（`createWorkspace`、`addTab`、`startSession`）
- Test: `Tests/SplexTests/WorkspaceManagerTests.swift`

**Interfaces:**
- Produces:
  ```swift
  /// 只套用在第一次啟動、不寫進 SessionMetadata：重新啟動時回到一般 shell。
  struct SessionLaunch: Equatable, Sendable { var command: String; var environment: [String: String] }
  func createWorkspace(name: String, workingDirectory: String, linkToProject: Bool,
                       firstLaunch: SessionLaunch? = nil) throws -> WorkspaceID
  ```

- [ ] **Step 1: 測試**
  - `testFirstLaunchPassesPromptOnlyThroughEnvironment`：prompt 為 `"第一行 \"引號\" $HOME `ls`\n第二行"`，以 `SessionLaunch(command: #"exec "${SHELL:-/bin/zsh}" -lic 'claude "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'"#, environment: ["SPLEX_TASK_PROMPT": prompt])` 建立；假引擎收到的 configuration：`command` 等於上面字串、`environment["SPLEX_TASK_PROMPT"]` 逐字等於 prompt、`command` 不含 `第一行`。
  - `testFirstLaunchIsNotPersisted`：同上建立後，Workspace 的 session metadata `configuration.command` 為 nil、`environment` 不含 `SPLEX_TASK_PROMPT`；結束 session 後 `restartStoppedSessions` 啟動的 configuration `command` 為 nil。
- [ ] **Step 2:** `$TEST -only-testing:SplexTests/WorkspaceManagerTests`，預期編譯失敗。
- [ ] **Step 3:** 實作：`createWorkspace` 把 `firstLaunch` 傳給 `addTab`，再傳給 `startSession(_:in:launch:)`；有 `launch` 時覆蓋 `configuration.command` 並把 `launch.environment` 最後合併，只用於這次 `sessions.start`。
- [ ] **Step 4:** `$TEST -only-testing:SplexTests/WorkspaceManagerTests`，全部通過。
- [ ] **Step 5:** Commit：`Feat(Function): Launch a new workspace's first terminal with a one-off command`。

### Task 6: `TaskManager`：建立、狀態轉換與啟動時檢查

**Files:**
- Create: `Workspace/TaskManager.swift`
- Test: `Tests/SplexTests/TaskManagerTests.swift`（`FakeTaskGit` 放同檔，記錄呼叫並可指定某個方法拋錯；`WorkspaceManager` 用 `FakeTerminalEngine`，寫法照 `WorkspaceManagerTests.makeManager`）

**Interfaces:**
- Consumes: Task 2 的型別與 `TaskRepository`、Task 3/4 的 `TaskGit`、Task 5 的 `createWorkspace(...firstLaunch:)`、`WorkspaceManager.deleteWorkspace(_:)`。
- Produces:
  ```swift
  @MainActor final class TaskManager {
      init(workspaces: WorkspaceManager, git: TaskGit, document: TaskDocument, save: @escaping (TaskDocument) -> Void)
      private(set) var tasks: [TaskModel]
      var onChange: (() -> Void)?
      func task(forWorkspace id: WorkspaceID) -> TaskModel?
      struct Draft: Equatable { var repositoryRoot: String; var baseBranch: String; var name: String; var prompt: String }
      /// 表單即時預覽與檢查用。
      func preview(_ draft: Draft) async -> TaskPreview   // slug、branch、worktreePath、問題說明（nil 表示可送出）
      func create(_ draft: Draft) async throws -> TaskID
      func startReview(_ id: TaskID)
      func resumeWork(_ id: TaskID)
      /// App 啟動時呼叫一次。
      func reconcileOnLaunch() async
  }
  struct TaskPreview: Equatable { let slug: String; let branch: String; let worktreePath: String; let problem: String? }
  ```

- [ ] **Step 1: 測試**
  - `testCreateAddsWorktreeWorkspaceAndRecord`：`create` 後 `FakeTaskGit` 收到 `addWorktree(branch: "task/fix-login", baseCommit: <commit(of: base)>)`；新 Workspace 的工作目錄等於 worktree 路徑、被選取、沒有關聯 Project；假引擎第一個 session 的 `environment["SPLEX_TASK_PROMPT"]` 等於描述；`tasks.first?.state == .working`；`save` 被呼叫。
  - `testPreviewReportsExistingBranchOrFolder`：`branchExists` 回 true 時 `problem` 非 nil；名稱或描述空白時 `problem` 非 nil。
  - `testCreateRollsBackWhenWorkspaceCannotBeCreated`：worktree 路徑不在 `directoryExists` 清單內，讓 `createWorkspace` 拋錯；`create` 拋錯，`FakeTaskGit` 依序收到 `removeWorktree`、`deleteBranch`，`tasks` 為空、`save` 沒被呼叫。
  - `testReviewAndResumeToggleState`：`startReview` → `.reviewing`；`resumeWork` → `.working`；每次都呼叫 `onChange` 與 `save`。
  - `testReconcileMarksMissingAndResetsReviewing`：三筆紀錄：Workspace 已刪、worktree 目錄不存在、`reviewing` 且一切正常；之後狀態分別為 `.missing`、`.missing`、`.working`；`cleanupFailed` 的紀錄不變。
- [ ] **Step 2:** `$TEST -only-testing:SplexTests/TaskManagerTests`，預期編譯失敗。
- [ ] **Step 3:** 實作。目錄存在檢查用可注入的 `directoryExists: (String) -> Bool`（預設 `FileManager`），與 `WorkspaceManager` 同樣做法。
- [ ] **Step 4:** `$TEST -only-testing:SplexTests/TaskManagerTests`，全部通過。
- [ ] **Step 5:** Commit：`Feat(Function): Create tasks with a worktree, workspace and claude`。

### Task 7: `TaskManager`：合併、丟棄與清理

**Files:**
- Modify: `Workspace/TaskManager.swift`
- Test: `Tests/SplexTests/TaskManagerTests.swift`

**Interfaces:**
- Produces:
  ```swift
  enum MergeCheck: Equatable {
      case ready
      case blocked(String)   // 給使用者看的原因，含重疊檔案清單
      /// 基底 branch 已被刪除；列出可改選的本機 branch。
      case baseBranchMissing(candidates: [String])
  }
  func checkMerge(_ id: TaskID) async throws -> MergeCheck
  /// 基底 branch 不見時改選要合進的 branch，存回紀錄。
  func changeBaseBranch(_ id: TaskID, to branch: String)
  /// spec 5.1 步驟 3、4：收齊修改並 squash，回傳預填的 commit 訊息（名稱、空行、描述）。
  func beginMerge(_ id: TaskID) async throws -> String
  func cancelMerge(_ id: TaskID) async throws          // reset --merge，任務留在 reviewing
  func finishMerge(_ id: TaskID, message: String) async throws   // commit 後清理
  func discardSummary(_ id: TaskID) async throws -> DiscardSummary  // commit 數、未 commit 檔案數、worktree 路徑
  func discard(_ id: TaskID) async
  func retryCleanup(_ id: TaskID) async
  struct DiscardSummary: Equatable { let commitCount: Int; let uncommittedCount: Int; let worktreePath: String }
  ```

- [ ] **Step 1: 測試**
  - `testCheckMergeBlocksWrongBranchStagedAndOverlap`：`mainTreeStatus` 分別回 branch `dev`、`stagedPaths ["x"]`、未暫存含任務檔 `a.txt` 時，回 `.blocked`，訊息依序包含 `main`、`x`、`a.txt`；三者皆無時 `.ready`。
  - `testCheckMergeBlocksWhenWorktreeLeftTaskBranch`：`headBranch` 不是任務 branch 時 `.blocked`。
  - `testMissingBaseBranchOffersCandidates`：`branchExists(main)` 為 false 時回 `.baseBranchMissing(candidates: localBranches 去掉任務 branch)`；`changeBaseBranch(id, to: "dev")` 後紀錄的 `baseBranch` 為 `dev` 並存檔，再檢查時以 `dev` 為準。
  - `testBeginMergeCommitsLeftoversThenSquashes`：呼叫順序為 `commitAll(message: "Splex: 合併前收齊 修登入 的修改")` → `squashMerge`；回傳訊息 == `"修登入\n\n<描述>"`。
  - `testConflictKeepsTaskInReview`：`squashMerge` 拋 `.conflicts(["a.txt"])` 時 `beginMerge` 拋同樣錯誤，任務仍是 `.reviewing`。
  - `testFinishMergeCommitsAndCleansUp`：`commit(message:)` 後 Workspace 被刪、`removeWorktree`、`deleteBranch` 依序呼叫，紀錄移除。
  - `testCommitFailureResetsMerge`：`commit` 拋錯時呼叫 `resetMerge`，任務仍是 `.reviewing`。
  - `testCleanupFailureIsRetryableFromFailedStep`：`removeWorktree` 第一次拋錯 → 狀態 `.cleanupFailed(step: .removeWorktree, message:)`，Workspace 已刪、`deleteBranch` 未呼叫；`retryCleanup` 從 `removeWorktree` 開始、不再刪 Workspace，成功後紀錄移除。
  - `testDiscardSkipsMergeAndCleansUp`：不呼叫 `squashMerge`／`commit`，清理三步都執行。
- [ ] **Step 2:** `$TEST -only-testing:SplexTests/TaskManagerTests`，新測試失敗。
- [ ] **Step 3:** 實作，清理步驟順序見 spec 5.3。
- [ ] **Step 4:** `$TEST -only-testing:SplexTests/TaskManagerTests`，全部通過。
- [ ] **Step 5:** Commit：`Feat(Function): Merge, discard and clean up tasks`。

### Task 8: 建任務表單與入口，接上 App

**Files:**
- Create: `UI/NewTaskSheet.swift`
- Modify: `UI/MainMenu.swift`（Workspace 選單「新任務…」⇧⌘N）、`UI/MainWindowController.swift`（`@objc func newTask(_:)`、持有 `TaskManager`）、`UI/WorkspaceSidebarViewController.swift`（Quick Access「新任務」按鈕；Worktrees 選單最後一行改為「新任務…」）、`App/AppDelegate.swift`（載入 `TaskRepository`、建立 `TaskManager`、呼叫 `reconcileOnLaunch`、存檔在背景佇列）
- Test: `Tests/SplexTests/NewTaskSheetTests.swift`、`Tests/SplexTests/MainWindowLayoutTests.swift`

**Interfaces:**
- Consumes: Task 6 的 `TaskManager.preview`、`create`、`Draft`。
- Produces: `NewTaskSheet.present(manager: TaskManager, workspaces: WorkspaceManager, window: NSWindow)`；`MainWindowController.init` 新增參數 `tasks: TaskManager`。

- [ ] **Step 1: 測試**
  - `testSheetPrefillsRepositoryAndBaseBranch`：作用中終端機目錄在假 repo 內時，Repository 欄為 repo 根目錄、基底為 `currentBranch` 的結果。
  - `testSheetShowsPreviewAndBlocksSubmitOnProblem`：輸入名稱 `Fix Login` 後預覽文字含 `task/fix-login` 與 worktree 路徑；`preview` 回 `problem` 時送出按鈕停用、問題文字可見。
  - `testReturnInsertsNewlineAndCommandReturnSubmits`：描述欄按 Return 只換行；⌘Return 呼叫 `create`。
  - `testCreateFailureKeepsSheetOpenWithGitError`：`create` 拋 `GitError.commandFailed(stderr: "fatal: x")` 時 sheet 仍開著並顯示 `fatal: x`，欄位內容保留。
  - `MainWindowLayoutTests.testNewTaskMenuItemAndQuickAccessButton`：Workspace 選單有「新任務…」且快捷鍵為 ⇧⌘N；Quick Access 有「新任務」按鈕；Worktrees 選單不再出現「建立新的 worktree 尚未支援」。
- [ ] **Step 2:** `$TEST -only-testing:SplexTests/NewTaskSheetTests -only-testing:SplexTests/MainWindowLayoutTests`，新測試失敗。
- [ ] **Step 3:** 實作。sheet 寫法照 `WorkspaceSettingsSheet`（Return 換行的處理沿用它的環境變數欄位做法）；名稱或 repo 改變時重新呼叫 `preview`（取消前一次）；送出期間按鈕停用並顯示進度。
- [ ] **Step 4:** 同 Step 2 的指令，全部通過。
- [ ] **Step 5:** Commit：`Feat(Views): Add the new task sheet and its entry points`。

### Task 9: 任務列與 Sidebar 的任務狀態

**Files:**
- Create: `UI/TaskBarView.swift`
- Modify: `UI/WorkspaceContentViewController.swift`（Tab 列上方放任務列；Focus Mode 隱藏）、`UI/WorkspaceSidebarViewController.swift`（第二行顯示「任務 · 進行中」等；任務 Workspace 的「刪除 Workspace…」改呼叫丟棄流程；有 Workspace 已刪的 `cleanupFailed` 任務時在底部顯示任務區）、`UI/MainWindowController.swift`（`TaskManager.onChange` → 重新整理）
- Test: `Tests/SplexTests/MainWindowLayoutTests.swift`

**Interfaces:**
- Consumes: Task 6/7 的 `TaskManager`。
- Produces: `TaskBarView.update(_ task: TaskModel)`；`var onAction: ((TaskBarAction) -> Void)?`，`enum TaskBarAction { case review, resume, discard, retryCleanup }`。狀態文字：`working` → 「進行中」、`reviewing` → 「審閱中」、`missing` → 「worktree 遺失」、`cleanupFailed` → 「清理未完成」。

- [ ] **Step 1: 測試**
  - `testTaskBarShowsBranchStateAndPrimaryAction`：任務 Workspace 的任務列可見、高度 28、文字含 `task/fix-login ← main`；`working` 時主要按鈕是「審閱」，改 `reviewing` 後是「繼續修改」；`missing` 時只有「丟棄…」；`cleanupFailed` 時顯示錯誤訊息與「重試清理」。
  - `testNonTaskWorkspaceHasNoTaskBar`、`testFocusModeHidesTaskBar`。
  - `testSidebarSecondLineShowsTaskState`：任務 Workspace 的第二行是「任務 · 進行中」；有 WAIT 通知時仍顯示通知摘要。
  - `testDeletingTaskWorkspaceGoesThroughDiscard`：對任務 Workspace 執行「刪除 Workspace…」時開的是丟棄確認，不是一般刪除警告。
  - `testDiscardConfirmationListsWhatWillBeDeleted`：確認文字含 `discardSummary` 的 commit 數、未 commit 檔案數與 worktree 路徑；確認後呼叫 `discard`，取消時不呼叫。
  - `testCleanupFailedTaskWithoutWorkspaceAppearsInSidebarTaskArea`：Workspace 已刪的 `cleanupFailed` 任務出現在 Sidebar 底部任務區，有「重試清理」；沒有這類任務時任務區不存在。
- [ ] **Step 2:** `$TEST -only-testing:SplexTests/MainWindowLayoutTests`，新測試失敗。
- [ ] **Step 3:** 實作。任務列與 Tab 列同層，隱藏規則與 Tab 列一致；丟棄確認做成 `MainWindowController.discardTask(_ id: TaskID)`（NSAlert sheet，按鈕「丟棄」為 destructive），任務列、Sidebar 刪除與審閱畫面都呼叫它。
- [ ] **Step 4:** `$TEST -only-testing:SplexTests/MainWindowLayoutTests`，全部通過。
- [ ] **Step 5:** Commit：`Feat(Views): Show task state in a task bar and the sidebar`。

### Task 10: 審閱畫面

**Files:**
- Create: `UI/TaskReviewViewController.swift`
- Modify: `UI/WorkspaceContentViewController.swift`（審閱覆蓋層，與 Git 歷史互斥，沿用 `terminalChrome` 隱藏方式）
- Test: `Tests/SplexTests/TaskReviewViewTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `GitChangesPane.show(_:)`、Task 4 的 `TaskGit.review`、`TaskReviewChanges`、Task 6 的 `startReview`／`resumeWork`。
- Produces: `TaskReviewViewController(git: TaskGit)`、`func load(_ task: TaskModel)`、`var onAction: ((TaskReviewAction) -> Void)?`，`enum TaskReviewAction { case resume, discard, merge }`。

- [ ] **Step 1: 測試**
  - `testSummaryShowsCountsAndBaseAhead`：假 `TaskGit.review` 回 12 個檔、+340、−58、`baseAheadCount` 3，摘要列文字為 `修改 12 個檔案  +340 −58  ·  main 已前進 3 個 commit`；`baseAheadCount` 0 時不顯示「已前進」那段。
  - `testReviewHidesTerminalsWithoutResizing`：進入審閱後終端機區隱藏、frame 不變（寫法照 `testTerminalAreaIsHiddenWithoutResizingWhileGitHistoryShows`）。
  - `testReviewAndGitHistoryAreExclusive`：審閱中開 Git 歷史 → 審閱關閉、任務回 `working`；Git 歷史開著時按「審閱」→ Git 歷史關閉。
  - `testRefreshAndEscape`：⌘R 再呼叫一次 `review`；Esc 觸發 `.resume`。
  - `testEmptyReviewShowsMessage`：沒有變更時 diff 區顯示「這個任務還沒有修改。」。
- [ ] **Step 2:** `$TEST -only-testing:SplexTests/TaskReviewViewTests`，預期編譯失敗。
- [ ] **Step 3:** 實作；讀取期間顯示「讀取中…」，錯誤顯示 `GitStyle.message(for:)` 的結果。
- [ ] **Step 4:** `$TEST -only-testing:SplexTests/TaskReviewViewTests -only-testing:SplexTests/GitHistoryViewTests`，全部通過。
- [ ] **Step 5:** Commit：`Feat(Views): Review a task's changes against its base branch`。

### Task 11: 合併 sheet 與文件

**Files:**
- Create: `UI/TaskMergeSheet.swift`
- Modify: `UI/MainWindowController.swift`（`mergeTask`、`retryTaskCleanup`）、`README.md`（功能清單加一行）、`Docs/KNOWN_ISSUES.md`（Worktrees「不能建立或刪除」一行改寫；刪除「Splex 不發送 macOS 系統通知」的過時敘述）、`Docs/WORKSPACE_ROADMAP.md`（「Git Worktree 建立」標為完成）、`Docs/specs/2026-10-18-task-pipeline-design.md`（狀態改為「已實作」）
- Test: `Tests/SplexTests/TaskMergeSheetTests.swift`

**Interfaces:**
- Consumes: Task 7 的 `checkMerge`、`changeBaseBranch`、`beginMerge`、`cancelMerge`、`finishMerge`、`retryCleanup`；Task 9 的 `discardTask(_:)`。

- [ ] **Step 1: 測試**（`TaskManager` 用 Task 6 的 `FakeTaskGit` 建立）
  - `testBlockedMergeShowsReasonWithoutWriting`：`checkMerge` 回 `.blocked("…a.txt")` 時顯示含 `a.txt` 的提示，`beginMerge` 未被呼叫。
  - `testMergeSheetPrefillsMessageAndCommits`：訊息欄預填 `beginMerge` 的回傳；改成 `修登入（調整）` 後按「合併」，`finishMerge` 收到改過的訊息。
  - `testCancellingMergeSheetResetsMerge`：按取消呼叫 `cancelMerge`。
  - `testConflictAlertListsFilesAndSuggestsRebase`：`beginMerge` 拋 `.conflicts(["a.txt", "b.txt"])` 時提示含兩個檔名與「請 claude 在任務終端機 rebase 到最新的基底」。
  - `testMergeWarnsThatTaskTerminalsWillClose`：確認文字含「會結束這個任務的終端機」。
  - `testMissingBaseBranchLetsUserPickTarget`：`checkMerge` 回 `.baseBranchMissing(candidates: ["dev"])` 時 sheet 顯示 branch 下拉選單；選 `dev` 後呼叫 `changeBaseBranch(id, to: "dev")` 並重新檢查。
- [ ] **Step 2:** `$TEST -only-testing:SplexTests/TaskMergeSheetTests`，預期編譯失敗。
- [ ] **Step 3:** 實作 sheet 與合併確認；更新上列文件。
- [ ] **Step 4:** 跑完整 `$TEST`（不加 `-only-testing`），全部通過；`GhosttyTerminalIntegrationTests.testNarrowSplitPaneKeepsTerminalWithinPaneBounds` 偶發逾時時重跑一次並在回報中註明。
- [ ] **Step 5:** 手動驗收：建一個真任務 → claude 帶著描述啟動 → 改檔 → 審閱看到 diff → 合併後 main 多一個 commit、worktree 與 branch 消失；另建一個任務 → 丟棄後不留痕跡。
- [ ] **Step 6:** Commit：`Feat(Views): Merge or discard a task from Splex`。
