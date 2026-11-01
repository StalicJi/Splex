# 任務自動檢查與任務簡報設計

> 已實作，見 commit e7cb1a1..0c95f5e。

2026-10-30。互動畫面：https://claude.ai/artifact/3AYPrQLZhzknnAcKnmQGcV（四個畫面：檢查編輯 sheet、新任務表單、任務列與 Sidebar 的檢查狀態、審閱畫面的簡報面板）。本版已納入兩隊 agent 對抗檢視（攻方 A 正確性、攻方 B 介面化簡、守方查證）的結論與使用者後續拍板。

## 1. 目的

同時跑好幾個 agent 時，使用者逐一確認「這個任務到底有沒有做壞」的成本會隨任務數成倍增加。這份設計補上多 Agent 流程的後半段：

- **自動檢查**：agent 回答完成、而且 worktree 有新變更時，Splex 在任務 worktree 依序跑 Project 設定的檢查（建置、測試、lint…），結果顯示在任務列、Sidebar 與審閱畫面；失敗的輸出可以和審閱意見一起貼回 agent。
- **任務簡報**：任務描述加上「驗收條件」，送給 agent 時一併附上；審閱時和檢查結果並列在 diff 右側。

成功的樣子：打開審閱時，一眼就知道檢查過了沒、有沒有過、當初要它做什麼，不必自己切去終端機跑測試。

**介面原則（使用者要求）：** 功能盡量保留，介面越簡單明瞭越好。正常狀態不說話，細節放 tooltip 與簡報面板。

## 2. 範圍

**包含**

- Project 層級的檢查設定（多條具名檢查、自動執行開關、每項逾時）與編輯 sheet。
- 新任務表單的「驗收條件」欄，以及送給 agent 的內容組成。
- 任務的 agent 終端機帶入 repository 對應 Project 的環境變數（與檢查一致）。
- 背景執行檢查、每個 Project 一次一個任務的排隊、停止、結果保存。
- 任務列、Sidebar、審閱畫面簡報面板、合併 sheet 的檢查狀態顯示。
- 檢查失敗併入審閱意見，經「貼到 {agent}」一起送出。
- 選單：「任務 › 執行檢查／停止檢查」「任務 › 編輯檢查…」「顯示方式 › 顯示／隱藏簡報」。

**不包含**

- `splex task` CLI 的輸出不加檢查結果。
- 檢查結果、驗收條件勾選都不擋合併。
- 失敗時不自動送回 agent、不另外發「需要注意」或系統通知。
- 檢查設定不放在 repo 裡。
- 「準備指令」欄位（安裝或連結依賴寫成第一項檢查，見第 9 節）。
- 新任務表單的「送給 agent 的內容」預覽。
- 任務進行中編輯簡報。

## 3. 已拍板的決定

| 項目 | 決定 | 理由 |
|---|---|---|
| 做法 | Splex 自己管檢查設定與執行 | 設定在 worktree 外，agent 改不到；claude 與 codex 一視同仁 |
| 設定層級 | Project 層級，同一個 repository 的任務共用 | 使用者指定 |
| 觸發 | agent 回答完成，且 worktree 內容與上次檢查結束時不同 | 只問問題沒改檔時不跑 |
| 失敗處理 | 顯示失敗與輸出尾段，自動併入審閱畫面的「意見 (N)」，按「貼到 {agent}」才送 | 貼回只有一條路；不自己燒 token |
| 執行位置 | 背景程序，用結束碼判斷成敗 | 不佔窗格，判斷可靠 |
| 執行的 Shell | 與 agent 終端機相同：`"${SHELL:-/bin/zsh}" -lic` | `-l -c` 不讀 `.zshrc`，實測找不到 pnpm、codex，node 版本也不同 |
| 檢查條數 | 多條具名檢查，依序執行，遇到失敗就停 | 結果能指出哪一步壞 |
| 環境變數 | 檢查與任務 agent 終端機都帶 Project 環境變數 | 兩邊一致；agent 自己確認會過，Splex 跑也會過 |
| 缺依賴 | 不加欄位；需要時把安裝或連結依賴寫成第一項檢查 | 依序執行、遇失敗即停已涵蓋，介面最少 |
| 簡報內容 | 描述＋驗收條件清單（選填、一行一條） | 附在 prompt 後送給 agent，審閱時可勾選 |
| 送給 agent 的內容 | 附上檢查清單，請 agent 先自己確認會通過；表單不提供預覽 | 減少來回；內容在 agent 終端機的第一個 prompt 看得到 |
| 簡報位置 | 審閱畫面右欄，可收合（不放 Inspector） | Inspector 專門顯示 AI 窗格 |
| 失敗通知 | 不另外通知 | 回答完成時已有 WAIT；Sidebar 第二行尾端有檢查符號（第 8.3 節） |
| 停止 | 不放在任務列；從選單與簡報面板操作 | 任務列只放生命週期動作 |
| 合併 sheet | 一行參考用的檢查狀態，不擋合併 | 與驗收條件不擋合併一致 |

## 4. 資料模型

### 4.1 Project 的檢查設定（`workspaces.json`）

```swift
enum CheckIDTag {}
typealias CheckID = TypedID<CheckIDTag>

/// Project 的一項檢查。
struct ProjectCheck: Codable, Equatable, Sendable, Identifiable {
    let id: CheckID
    var name: String
    var command: String
}

/// 三個欄位總是一起出現、一起編輯，包成一個型別。
struct ProjectCheckSettings: Codable, Equatable, Sendable {
    var checks: [ProjectCheck] = []
    /// 「回答完成時自動執行」。關掉時仍可手動執行。
    var runsAutomatically = true
    /// 每項最多執行幾分鐘，1～120。
    var timeoutMinutes = 15
}
```

`ProjectModel` 新增 `var checkSettings: ProjectCheckSettings? = nil`；nil 或 `checks` 為空都代表「沒有設定檢查」。

**舊檔與損毀：** `ProjectModel` 的自訂 `init(from:)` 寫在 extension 裡（保留 memberwise init，`WorkspaceManager.projectID(forDirectory:)` 用到）。`checkSettings` 用 `try? decodeIfPresent`，讀不懂時當成 nil；其他欄位維持原本的必填規則。`schemaVersion` 不變。

**repository 找 Project：** 以 `task.repositoryRoot` 與 `ProjectModel.rootDirectory` 比對，兩邊都先 `standardizingPath` 再 `resolvingSymlinksInPath`。找不到時視為「沒有設定檢查」。

### 4.2 任務的簡報與檢查結果（`tasks.json`）

`TaskModel` 新增：

```swift
/// 驗收條件，一行一條，建立後不變。
var acceptanceCriteria: [String] = []
/// 審閱時勾選了哪幾條（`acceptanceCriteria` 的索引），離開審閱也保留。
var confirmedCriteria: Set<Int> = []
/// 最近一次檢查；從沒跑過時為 nil。
var lastCheck: TaskCheckRun? = nil
```

`TaskModel.prompt` 仍是使用者輸入的任務描述原文；送給 agent 的內容在啟動時組成（第 7.2 節），不存檔。

```swift
struct TaskCheckRun: Codable, Equatable, Sendable {
    /// 開始與結束時 worktree 內容的指紋；算不出來時為 nil。
    let startFingerprint: String?
    var endFingerprint: String?
    let startedAt: Date
    var finishedAt: Date?
    /// 開始時從 Project 設定複製名稱與指令，之後改設定不影響這筆紀錄。
    var steps: [TaskCheckStep]
    var outcome: TaskCheckOutcome
    /// 檢查自己改到或新增、且沒被 .gitignore 忽略的檔案（第 5.5 節）；空陣列表示沒有。
    var modifiedPaths: [String] = []
}

enum TaskCheckOutcome: Codable, Equatable, Sendable {
    case running
    case passed
    /// 第一個失敗或逾時的步驟索引。
    case failed(step: Int)
    /// 使用者按了停止。
    case cancelled
    /// 執行中 App 結束或當掉。
    case interrupted
    /// 沒有跑任何步驟（Shell 無法啟動、worktree 不見）。
    case couldNotStart(reason: String)
}

struct TaskCheckStep: Codable, Equatable, Sendable {
    let checkID: CheckID
    let name: String
    let command: String
    var state: StepState
    var duration: TimeInterval?
    /// 輸出最後 40 行，上限 8 KB，已經過 `ReviewFeedbackPrompt` 的 `sanitized`（去掉所有 C0 控制字元與 ANSI）。
    var outputTail: String = ""

    enum StepState: Codable, Equatable, Sendable {
        case pending, running, passed
        /// 被訊號結束時記為 128＋訊號編號（與 Shell 慣例相同）。
        case failed(exitCode: Int32)
        case timedOut
        /// 前面的步驟失敗或逾時，沒有執行。
        case skipped
    }
}
```

**舊檔與損毀：** 三個新欄位在 `TaskModel.init(from:)` 用 `try? decodeIfPresent`，失敗時取預設值；`encode(to:)` 與 `CodingKeys` 也要加上（`TaskModel` 是自訂編碼，漏加會靜默不存）。`confirmedCriteria` 讀進來後去掉超出範圍的索引。

**寫入時機：** `lastCheck` 只在檢查開始、每個步驟開始與結束、整體結束時透過 `TaskManager` 寫入（每次寫入會存整份 `tasks.json` 並重繪 Sidebar 與內容區）。經過時間不存檔，由畫面從 `startedAt` 計算。

### 4.3 完整輸出

每個步驟的完整輸出寫在 `~/Library/Application Support/<bundle id>/check-logs/<任務 ID>/<步驟索引>-<CheckID>.log`。每次開始檢查時先清空該任務的資料夾；任務清理（合併、丟棄、只移除紀錄）時刪除整個資料夾。單一 log 最多寫 20 MB，超過不寫，結尾加一行說明被截斷。

### 4.4 只存在記憶體的狀態

由 `TaskCheckCoordinator` 持有，不存檔：

- 排隊中的任務（每個 Project 一條佇列）與執行中的進度。
- 「結果過期」的任務集合（第 5.5 節）。
- 每個任務「貼到 {agent} 時附上檢查失敗」的旗標：檢查失敗時預設開啟；結果過期時改為關閉（避免貼出舊的失敗）；使用者可在簡報面板的勾選框或意見清單切換；貼出後或下一次檢查開始時重設。

## 5. 觸發、排隊與過期

### 5.1 元件

| 元件 | 職責 | 對外介面 |
|---|---|---|
| `TaskCheckRunner`（新） | 在 worktree 依序執行一組步驟：開程序、計時、逾時、停止、寫 log、取尾段 | `func run(_ plan: TaskCheckPlan, onProgress: @escaping @MainActor @Sendable (TaskCheckRun) -> Void) async -> TaskCheckRun`、`func cancel()` |
| `TaskCheckCoordinator`（新，`@MainActor`） | 決定要不要跑、每個 Project 的佇列、過期與「檢查改了檔案」判斷、失敗附上旗標；在步驟邊界透過 `TaskManager` 寫入 `lastCheck` | `agentAnswered(session:agent:workspace:)`、`agentStartedTurn(session:agent:workspace:)`、`toggleRun(_ task:)`、`status(of:) -> TaskCheckStatus`、`stopAll()`、`onChange` |
| `TaskGit`（改） | 新增 `worktreeFingerprint(worktree:)` 與 `changedPaths(from:to:worktree:)` | — |
| `GitCommandRunner`（改） | 允許注入額外環境變數（指紋需要 `GIT_INDEX_FILE`） | — |
| `AgentMonitor`（改） | 在偵測到新提示的地方（`alerts.subtracting(known)`），把「回答完成」與「新的一輪」連同 SessionID 與 CodingAgent 轉給 coordinator；不看 `raiseAgentAlert` 的結果 | — |

`TaskCheckPlan`：worktree 路徑、步驟（名稱、指令）、逾時、環境變數、log 資料夾，由 coordinator 在開始執行那一刻組成。

`TaskCheckStatus` 是畫面讀的唯一答案（Single Source of State）：

```swift
struct TaskCheckStatus: Equatable {
    enum Phase: Equatable {
        case none                 // 沒有設定檢查
        case neverRun
        case queued
        case running(step: Int, of: Int)
        case passed
        case failed(step: Int)    // 含逾時
        case couldNotStart(String)
        case incomplete           // cancelled、interrupted
    }
    let phase: Phase
    let isStale: Bool
    let modifiedPaths: [String]
    /// 簡報面板顯示的步驟清單（執行中時含記憶體裡的進度）。
    let steps: [TaskCheckStep]
    let startedAt: Date?
    let finishedAt: Date?
}
```

任務列、Sidebar、簡報面板、合併 sheet 都讀它，不直接讀 `TaskModel.lastCheck`，也不自己推算。

**程序執行（交給實作計畫決定 `Process` 或 `posix_spawn`）：** 每個步驟必須是新的程序群組（實測 macOS 的 Foundation `Process` 已會讓子程序自成群組，計畫要以單元測試鎖定這個行為）。步驟以**主程序結束**為準，之後最多再花 1 秒讀完剩下的輸出就關閉讀端；不以 pipe EOF 判斷結束（用 `setsid` 脫離群組的背景程序會一直握著 pipe）。停止與逾時要在回收主程序之前對群組送訊號，避免 pgid 被重用。

### 5.2 自動觸發

`AgentMonitor` 回報 `.answered` 時，以下全部成立才排入佇列：

1. 那個 Session 所在的 Workspace 是某個任務的 Workspace，而且它就是該任務的 agent 窗格。「任務的 agent 窗格」的定義與貼回相同：`WorkspaceManager.agentPane(running: task.agentType.codingAgent, in:)` 找到的那個。
2. 任務狀態是 `working` 或 `reviewing`，而且 `TaskManager.isBusy` 為 false（合併進行中不開始）。
3. 任務對應的 Project 有至少一項檢查，且 `runsAutomatically` 為 true。

輪到它執行時才算 worktree 指紋。指紋等於 `lastCheck.endFingerprint`，且 `lastCheck.outcome` 是 `passed` 或 `failed` 時略過；其他結果（`cancelled`、`interrupted`、`couldNotStart`、指紋為 nil）一律重跑。

`AgentMonitor` 對每個 Session 第一次讀到狀態時不發出提示，所以 App 重開後不會因為舊的回答觸發檢查。

### 5.3 佇列

| 情況 | 處理 |
|---|---|
| 同一個 Project | 一次只跑一個任務，其他依先後排隊；不同 Project 可同時執行 |
| 同一個任務已在排隊 | 不重複排，只留一筆 |
| 同一個任務正在執行時又回答完成 | 不中斷，執行完後再排一次；輪到時指紋沒變就略過 |
| 排隊期間改了 Project 設定 | 用開始執行那一刻的設定 |
| 排隊期間 Project 的檢查被清空或關掉自動執行 | 輪到時重新判斷第 5.2 節第 3 條，不成立就移出（手動排入的除外） |
| 開始合併（`beginMerge`） | 先停掉該任務的檢查並移出佇列，再執行 `commitAll` |
| 任務合併完成、丟棄或只移除紀錄 | 移出佇列；正在執行就停止，並刪除 log 資料夾 |

### 5.4 手動執行與停止

- **任務 › 執行檢查／停止檢查**：同一個選單項目，標題依狀態切換（與「審閱變更／回到終端機」相同的做法）。正在執行或排隊中時是「停止檢查」，其餘是「執行檢查」。任務沒有對應的檢查或合併進行中時停用。簡報面板檢查區右上的按鈕是同一個動作。
- 執行：不看指紋、不看 `runsAutomatically`，直接排入。
- 停止：正在執行時對程序群組送 SIGTERM，5 秒後仍在就送 SIGKILL；排隊中時移出佇列。結果記為 `cancelled`，之後等下一次回答完成或手動執行才會再跑。
- 任務列不放停止按鈕。

### 5.5 結果過期與「檢查改了檔案」

**結果過期**：以下任一成立時標記（只作用在結果是通過或失敗時）：

1. 檢查的 `finishedAt` 之後，任務 agent 窗格的 Session 在任何一輪輪詢被看到 `isWorking`（level 規則，不是狀態轉變；只看第 5.2 節第 1 條定義的那個 Session）。
2. 檢查結束當下，任務的 agent 不是閒置。
3. 進入審閱或按 ⌘R 時重算指紋，與 `lastCheck.endFingerprint` 不同。

開始新的檢查時清掉標記。過期不會自動重跑，等下一次回答完成時依第 5.2 節判斷。

**檢查改了檔案**：檢查結束時，`startFingerprint` 與 `endFingerprint` 不同，而且期間任務的 agent 沒有被看到 `isWorking`，代表是檢查自己改了檔案（例如 lockfile、formatter 結果）。這時**不**標記過期，改用 `git diff-tree --name-only <start> <end>` 列出路徑存進 `modifiedPaths`；簡報面板與合併 sheet 提示「檢查改了這些檔案，合併時會一起帶入；不需要的話加進 .gitignore」。

## 6. 執行環境

- 指令：`"${SHELL:-/bin/zsh}" -lic <command>`，與任務 agent 終端機的啟動方式相同。工作目錄是任務 worktree。`.zshrc` 印出的內容會出現在 log，可以接受。
- stdin 接 `/dev/null`；stdout 與 stderr 合併寫入 log 與尾段。
- 環境變數：與任務 agent 終端機用同一套合併（`WorkspaceManager` 的 Project → Workspace → Session 順序），合併完之後最後一步刪掉 `InheritedSessionEnvironment.splexNames` 列出的控制用變數，防止使用者在 Project 或 Workspace 環境變數裡填入的 `SPLEX_SESSION_TOKEN`、`SPLEX_SOCKET` 被帶進去。
- 依序執行；結束碼 0 是通過，非 0 是失敗，被訊號結束記為 128＋訊號編號；逾時算失敗。第一個失敗或逾時之後的步驟標為 `skipped`。
- 步驟的主程序結束後，對同一群組送一次 SIGTERM，清掉留下來的子程序。
- 輸出用寬鬆的 UTF-8 解碼；尾段經過 `sanitized`，log 保留原樣。

### 6.1 任務 agent 終端機的 Project 環境變數

`TaskManager` 建立任務 Workspace 時，把它的 `projectID` 設成 repository 對應的 Project（第 4.1 節的比對），不再用 `linkToProject: false` 留空；repository 沒有 Project 時維持 nil。終端機因此經由既有的合併規則拿到 Project 環境變數。

在「{repository} 的檢查」sheet 按儲存而新建 Project 時，同一個 repository 已開著的任務 Workspace 一併關聯到它（新開的終端機才會帶入，已在執行的不變）。

### 6.2 worktree 指紋

1. 用 `git rev-parse --path-format=absolute --git-path index` 取得 worktree 的 index 絕對路徑。
2. 用 `FileManager.copyItem` 複製到暫存檔（保留 mtime，否則 racy-git 會讓同一秒、同大小的修改不進指紋）。
3. 以**絕對路徑**的 `GIT_INDEX_FILE` 執行 `git add -A` 與 `git write-tree`；用完刪除暫存檔。

結果是整個 worktree 內容（含未追蹤、遵守 `.gitignore`）的 tree hash，不動任務的 index，也不會和 agent 的 `index.lock` 衝突。失敗時指紋為 nil，照常執行檢查。

## 7. 任務簡報

### 7.1 新任務表單（`NewTaskSheet`）

- 「任務描述」下方新增「驗收條件」多行欄位，選填，一行一條；空白行與前後空白去掉。
- 驗收條件下方一行提示：「描述、驗收條件與檢查清單會一起送給 {agent}。驗收條件選填，一行一條。」原本描述下方的提示併進這一行。
- 「檢查：」一列：`建置 → 測試 → lint　編輯檢查…`；沒有時 `未設定　編輯檢查…`。「編輯檢查…」打開第 8.1 節的 sheet。
- 不提供送出內容預覽。
- `TaskManager.Draft` 新增 `acceptanceCriteria: [String]`；CLI 建立的任務沒有驗收條件。

### 7.2 送給 agent 的內容

`TaskBrief.launchPrompt(description:criteria:checks:)`（純函式）：

```
{任務描述}

驗收條件：
1. {條件}
2. {條件}

完成後 Splex 會在 worktree 依序執行這些檢查，請先自己確認會通過：
- {名稱}：{指令}
```

沒有驗收條件時省略那一段；沒有檢查時省略最後一段。結果放進既有的 `SPLEX_TASK_PROMPT`，claude 與 codex 的啟動指令不變。檢查清單取建立任務當下的 Project 設定。

## 8. UI

文字一律使用 `Typography`（12pt；資料與輸出用 Data 11pt 等寬），不照抄既有 sheet 的 13pt 標題與 11pt 提示。

### 8.1 檢查編輯 sheet（`ProjectChecksSheet`，新）

唯一的編輯入口，標題「{repository 名稱} 的檢查」。從「任務 › 編輯檢查…」、新任務表單與簡報面板的「編輯檢查…」打開。選單在任務 Workspace 編輯該任務 repository 的 Project；在已關聯 Project 的一般 Workspace 編輯那個 Project。Workspace 設定 sheet 不嵌入檢查編輯。

內容：

- 原生兩欄表格（名稱、指令〔等寬〕），直接在表格裡編輯；底部 ＋／－ 新增與刪除；拖曳排序，右鍵選單有「上移」「下移」（鍵盤可用）。
- 「回答完成時自動執行」勾選框。
- 「逾時：[15] 分鐘」，tooltip「超過算失敗」。
- 一行提示：「依序執行，遇到失敗就停。任務 worktree 沒有被忽略的依賴時，把安裝或連結寫成第一項。」

repository 沒有 Project 時，**按儲存才建立 Project**（並依第 6.1 節關聯已開著的任務 Workspace）；取消不會留下空的 Project。

儲存時驗證：指令空白的列不能存（標出該列）；名稱空白改成「檢查 N」；逾時必須是 1～120 的整數。

### 8.2 檢查狀態的呈現（`TaskCheckSummary`，新）

一個 formatter 把 `TaskCheckStatus` 轉成「符號＋短句＋tooltip」，任務列、Sidebar、合併 sheet 共用。符號用 SF Symbols，畫法沿用 `StatusBadge` 的只有符號樣式；顏色遵守 Legible Text Rule，**不加任何色塊**（One Plate Rule）。

| 類別 | 併入的 Phase | 短句 | 符號／顏色 | tooltip |
|---|---|---|---|---|
| 不顯示 | `none`、`neverRun` | — | — | — |
| 進行中 | `queued`、`running` | `檢查排隊`／`檢查中 i/N` | `hourglass`，灰 | 排隊：「同一個 repository 正在檢查 {任務}」；執行：「正在執行 {名稱}（i/N）· m:ss」 |
| 通過 | `passed` | `檢查通過` | `checkmark.circle`，綠 | 「{名稱}、{名稱} 都通過（共 m:ss）· HH:mm」 |
| 失敗 | `failed`、`couldNotStart` | `{名稱}失敗`／`檢查無法開始` | `xmark.circle.fill`，紅（與 FAIL 相同） | 「第 i/N 項，結束碼 n」／「逾時（N 分鐘）」／「無法開始：{原因}」 |
| 未完成 | `incomplete` | `檢查未完成` | `minus.circle`，灰 | 「已停止」或「App 結束時中斷」＋「下次回答完成會重跑」（自動執行關閉時改成「從 任務 › 執行檢查 重跑」） |
| 修飾：過期 | `isStale`（只套在通過、失敗） | 後綴 `（過期）` | 原符號改灰 | 「HH:mm 之後又有變更」 |

使用者自訂的檢查名稱在短句裡最多顯示 12 個字，超過中段截斷，完整名稱在 tooltip。

### 8.3 任務列與 Sidebar

- **任務列**：短句直接接在任務狀態字後面，例如 `審閱中 · ✕ 測試失敗`；不另加分隔線，不能點擊（細節看 tooltip，要看輸出就進審閱）。窄視窗時檢查短句的壓縮優先度高於任務名稱，狀態字與按鈕不壓縮。任務列的「意見 N」只算程式碼意見。
- **Sidebar**：任務 Workspace 第二行在任務那一層時，依序是「前段文字（任務狀態＋與任務列相同的短句，例如 `任務 · 審閱中 · 測試失敗`）→ 檢查符號 → 終端機數量」：前段文字可以結尾截斷，符號**不壓縮**。符號不像任務列放在短句前面，而是比照提示層放在文字後面，220pt 的 Sidebar 截掉的只會是前段文字、一定看得到符號；完整短句寫進 tooltip 與語音名稱。第二行在提示那一層時（例如 WAIT 的「回答完成」），畫面上不寫短句，只放一個**不壓縮**的檢查符號；提示層不顯示數量，符號就在第二行的最尾端，短句寫進 tooltip 與語音名稱。這樣 WAIT 期間也看得到檢查結果。只顯示進行中、通過、失敗三類；未完成與過期不上 Sidebar。Sidebar 的「意見 N」只算程式碼意見。
- 「說明 › 狀態與數字說明…」加一段「檢查」，列出四類符號的意思。

### 8.4 審閱畫面的簡報面板（`TaskBriefPanel`，新）

審閱畫面右欄，寬 320pt，是可收合的 split item；「顯示方式 › 顯示／隱藏簡報」切換（同一次 App 執行期間記住）。沒有標題，三個區段用 Subsection Title：

1. **任務描述**：原文。
2. **驗收條件**（沒有時整段隱藏）：勾選框清單，右側 `k/N`；勾選寫入 `confirmedCriteria`。
3. **檢查**：右側是摘要（`k/N 通過`、`檢查中`，過期時加 `（過期）`）與「執行檢查／停止檢查」按鈕。Project 沒有檢查時只有標題與右側「編輯檢查…」。每個步驟一列：符號、名稱、右側耗時（執行中顯示經過時間，沿用 Inspector 子代理的寫法）；`skipped` 寫 `略過`；`pending` 留白、名稱轉灰。
   - **失敗或逾時的步驟預設展開**：指令與結束碼（被訊號結束時寫訊號名稱）、輸出尾段（Data 字型、可捲動、最高 150pt）、勾選框「貼到 {agent} 時附上這段」（對應第 4.4 節的旗標）、「完整輸出…」（用系統預設 App 打開 log；log 寫不進去時停用並在 tooltip 說明）。結束碼 127 時在尾段上方加一行「找不到指令，請確認 PATH 或檢查設定」。
   - **檢查改了檔案**時，在步驟清單下方列出 `modifiedPaths`（Data 字型，最多 5 個，其餘寫「等 N 個」）與一行「合併時會一起帶入；不需要的話加進 .gitignore」。

面板正常狀態不顯示說明行。面板不放生命週期動作（Task Actions Live in the Task Bar Rule）。

### 8.5 意見數與貼回

- 新增單一查詢 `pendingFeedbackCount(for:)`＝程式碼意見數＋（附上檢查失敗旗標開啟時 1）。只有審閱畫面的「意見 (N)」、「貼到 {agent}」的啟用條件（含選單 `MainWindowController` 的驗證）、`pasteReviewFeedback` 的 guard 使用它；合併前的未貼意見確認、任務列與 Sidebar 的「意見 N」仍只算程式碼意見。
- 意見清單 popover 最上面多一列「✕ 檢查失敗：{名稱}」，附「移除」（與簡報面板的勾選框是同一個旗標）。
- `ReviewFeedbackPrompt.make(_:checkFailure:)`：開頭依內容切換——只有程式碼意見時沿用現在的開頭；有檢查失敗時開頭改成「請修正以下問題。」；程式碼意見段落之前加：

```
檢查失敗：{名稱}
指令：{command}
結束碼：{exitCode}（逾時時寫「逾時（N 分鐘）」）
輸出最後 40 行：
{outputTail，每行縮排}
```

- 貼出後，附上旗標重設；agent 開始新的一輪後依第 5.5 節標記過期。

### 8.6 合併 sheet（`TaskMergeSheet`）

有設定檢查時，在既有說明下一行用 `TaskCheckSummary` 顯示參考狀態，例如「檢查：✕ 測試失敗（過期）」。只有「檢查改了檔案」時，再接一句「檢查改了 N 個檔案，會一起合併」。不擋合併。

### 8.7 選單

- 任務：在「合併…」之前新增「執行檢查／停止檢查」（標題會切換）與「編輯檢查…」。
- 顯示方式：新增「顯示／隱藏簡報」，只在審閱中啟用。
- 快捷鍵在實作計畫中對照 `MainMenuShortcutTests` 挑選不衝突的組合。

## 9. 錯誤處理、邊界情況與已知限制

| 情況 | 處理 | 畫面 |
|---|---|---|
| repository 沒有 Project，或 Project 沒有檢查 | 不跑 | 表單「檢查：未設定」；任務列不顯示檢查狀態 |
| 設定不完整 | 儲存時驗證（第 8.1 節） | sheet 標出該列 |
| 算不出指紋 | 照常執行，指紋記為 nil | 同一般檢查 |
| Shell 無法啟動、worktree 不見（含執行中被刪） | `couldNotStart(reason)` | 失敗類「檢查無法開始」，tooltip 寫原因 |
| 結束碼 127 | 該步驟失敗 | 尾段上方「找不到指令，請確認 PATH 或檢查設定」 |
| 被訊號結束 | 記為 128＋訊號編號，算失敗 | 展開處寫訊號名稱 |
| 逾時 | 停掉程序群組，算失敗，後面略過 | tooltip 與展開處寫「逾時（N 分鐘）」；貼回時也寫逾時 |
| 步驟結束後留下子程序 | 對程序群組送 SIGTERM | — |
| 背景程序用 setsid 脫離群組並握著輸出 | 主程序結束後最多再讀 1 秒就關閉讀端 | — |
| 輸出超過 20 MB | log 截斷；尾段照常 | 「完整輸出…」開頭註明截斷 |
| log 寫不進去 | 照常執行，尾段照存 | 「完整輸出…」停用，tooltip 寫原因 |
| 檢查改了檔案 | 不算過期；記錄 `modifiedPaths` | 面板與合併 sheet 提示 |
| 執行中 agent 改了 worktree | 跑完並標記過期 | 後綴（過期） |
| 開始合併時檢查在跑 | 先停掉再 `commitAll` | — |
| App 正常結束 | 在 `taskManager.flush()` **之前**停止所有檢查：直接對群組送 SIGKILL，`running` 記為 `interrupted` | 下次開啟顯示「檢查未完成」，tooltip「App 結束時中斷」 |
| App 當掉 | `TaskManager.init` 同步把所有 `running` 改成 `interrupted`（不放在 async 的 `reconcileOnLaunch`，避免和剛開始的檢查競態） | 同上 |

**已知限制**

- App 當掉時，檢查程序可能繼續執行直到自己結束；用 `setsid` 脫離群組的背景程序（gradle、bazel 等 daemon）不會被停止。
- 「回答完成」可能漏掉：一輪在 2 秒輪詢之間做完、codex 的一輪被中斷、同一目錄有兩個 codex、讀不到登記檔時。補救方式是「任務 › 執行檢查」。
- 指紋只看檔案內容，不看 git 歷史；agent 只做 commit 時不會重跑。每算一次指紋會把變更與未追蹤檔寫成 loose object 進共用的 `.git/objects`，未追蹤的大檔案每次都要重新 hash。
- `git worktree add` 不帶被 `.gitignore` 忽略的依賴、不初始化 submodule（例如 Splex 自己的 `Vendor/GhosttyKit.xcframework` 與 `Vendor/ghostty`），需要時把安裝或連結寫成第一項檢查。
- 檢查跑在與 agent 相同的 worktree，執行中 agent 若同時改檔，結果會標成過期但不會中斷。

## 10. 架構與影響的檔案

| 檔案 | 變更 |
|---|---|
| `Workspace/TaskCheck.swift`（新） | `CheckID`、`ProjectCheck`、`ProjectCheckSettings`、`TaskCheckRun`、`TaskCheckStep`、`TaskCheckOutcome`、`TaskCheckStatus`、`TaskCheckPlan` |
| `Workspace/TaskCheckRunner.swift`（新） | 程序執行、逾時、停止、log、尾段 |
| `Workspace/TaskCheckCoordinator.swift`（新） | 觸發、佇列、過期與檢查改了檔案、附上旗標 |
| `Workspace/TaskBrief.swift`（新） | `launchPrompt` |
| `Workspace/WorkspaceModels.swift` | `ProjectModel.checkSettings` 與 extension 中的自訂解碼 |
| `Workspace/WorkspaceManager.swift` | 讀寫檢查設定、依 repository 找 Project（symlink 正規化）、建立任務 Workspace 時可指定 `projectID`、`pendingFeedbackCount` 所需的查詢 |
| `Workspace/TaskModel.swift` | 三個新欄位的解碼與編碼 |
| `Workspace/TaskManager.swift` | `Draft.acceptanceCriteria`、啟動時組 prompt、任務 Workspace 關聯 Project、`beginMerge` 前停檢查、清理時刪 log、`init` 同步改 `interrupted`、寫入 `lastCheck` |
| `Workspace/TaskGit.swift`、`Workspace/GitCommandRunner.swift` | 指紋、`changedPaths`、可注入環境變數 |
| `Workspace/AgentMonitor.swift` | 轉發回答完成與新的一輪（含 SessionID、CodingAgent） |
| `Workspace/ReviewFeedbackPrompt.swift`、`ReviewFeedbackDelivery.swift` | 檢查失敗段落、開頭切換、只有失敗時也能貼 |
| `App/AppDelegate.swift` | 結束時先停檢查再 flush |
| `UI/ProjectChecksSheet.swift`（新） | 第 8.1 節 |
| `UI/TaskCheckSummary.swift`（新） | 第 8.2 節的 formatter |
| `UI/NewTaskSheet.swift` | 驗收條件、檢查列 |
| `UI/TaskBarView.swift`、`UI/WorkspaceSidebarViewController.swift`、`UI/WorkspaceContentViewController.swift` | 檢查短句與尾端符號 |
| `UI/TaskBriefPanel.swift`（新）、`UI/TaskReviewViewController.swift`、`UI/ReviewCommentList.swift` | 簡報面板、可收合 split item、意見清單 |
| `UI/TaskMergeSheet.swift` | 參考用檢查狀態 |
| `UI/MainMenu.swift`、`UI/MainWindowController.swift` | 選單項目、切換標題、`pendingFeedbackCount` 取代審閱與貼上處的各自計算 |
| 狀態說明面板（`StatusLegendWindowController`） | 「檢查」一段 |
| `DESIGN.md` | 任務列、Sidebar、審閱畫面段落補上檢查狀態與簡報面板 |

## 11. 測試

### 11.1 單元測試

- **編碼相容**：舊 `workspaces.json`、`tasks.json` 能讀；`checkSettings`、`lastCheck` 損毀時取預設值、其他欄位照常；超出範圍的 `confirmedCriteria` 被去掉；`TaskModel`、`ProjectModel` 的 encode／decode round-trip 保留所有新欄位。
- **repository 找 Project**：路徑相同、經 symlink 的路徑都找得到；找不到時視為沒有檢查。
- **任務 Workspace 關聯 Project**：建立任務時設定 `projectID`，新終端機的環境變數含 Project 變數；新建 Project 時一併關聯已開著的任務 Workspace。
- **`TaskBrief.launchPrompt`**：有無驗收條件、有無檢查的四種組合；空白行去掉。
- **`TaskCheckRunner`**（用真實程序與暫存資料夾）：全部通過；第二步失敗時第三步 `skipped`；結束碼 127；被訊號結束記 128＋n；注入短逾時驗證逾時並結束子程序；`cancel()` 結束整個群組；每個步驟是新的程序群組；`setsid` 背景程序握著輸出時，步驟在主程序結束後約 1 秒內完成；尾段 40 行與 8 KB 上限且經過 `sanitized`；log 上限與截斷說明；log 資料夾不可寫時仍完成；用 `-lic` 執行；環境變數含 Project 與 Workspace 變數（Workspace 優先）、不含 `splexNames`（即使 Workspace 環境變數裡偽造了 `SPLEX_SESSION_TOKEN`）。
- **指紋**（暫存 git repo 與 worktree）：改已追蹤檔、新增未追蹤檔都改變指紋；被忽略的檔案不影響；同一秒內同大小的修改也會改變指紋；任務 index 檔與 `git diff --cached` 前後不變；worktree 裡不留下暫存 index；`changedPaths` 列出兩個 tree 之間的路徑。
- **`TaskCheckCoordinator`**（假的 runner、指紋、時鐘）：回答完成觸發；非任務 Workspace、非任務 agent 窗格、同 Workspace 另開的 claude 都不觸發；指紋等於 `endFingerprint` 時略過；`cancelled`／`interrupted`／指紋 nil 時重跑；同 Project 一次一個、不同 Project 並行；排隊去重；執行中再回答完成時跑完再排一次；排隊期間關掉自動執行時移出；`isBusy` 時不開始；`beginMerge` 前停止；手動執行無視指紋與開關；`toggleRun` 在執行或排隊中時停止；第 5.5 節三種過期（level 規則：檢查期間開始的新一輪也會在結束後標記）；檢查自己改了檔案時不標過期、記錄 `modifiedPaths`；過期時附上旗標關閉；合併／丟棄時取消並刪 log；`reviewing` 會觸發、`missing` 不會；`lastCheck` 只在步驟邊界寫入。
- **`TaskCheckSummary`**：每個 Phase 與過期修飾的符號、短句、tooltip；名稱截斷。
- **`ReviewFeedbackPrompt`**：只有失敗、只有意見、兩者皆有的開頭與段落；逾時寫法；尾段沒有控制字元。
- **`pendingFeedbackCount`**：附上旗標開關時的數字；合併確認、任務列與 Sidebar 仍只算程式碼意見。
- **檢查設定驗證**：空指令、空名稱、逾時範圍。
- **啟動**：`TaskManager.init` 把 `running` 改成 `interrupted`。

### 11.2 UI 測試（`MainWindowLayoutTests` 等，假引擎）

- 任務列與 Sidebar 各類別的短句、符號與 accessibility label；WAIT 時 Sidebar 尾端仍有檢查符號；沒有設定檢查時都不顯示。
- 簡報面板：描述、驗收條件勾選寫入模型、失敗步驟預設展開、勾選框切換讓「意見 (N)」變化、只有失敗時「貼到 {agent}」可按、檢查改了檔案的提示、可收合與選單切換。
- 新任務表單：驗收條件欄與「檢查：」列（有、沒有檢查）。
- 選單：執行／停止標題切換與啟用條件；顯示／隱藏簡報只在審閱中啟用。
- 合併 sheet 的參考狀態列與「檢查改了檔案」句子。
- 檢查編輯 sheet：表格新增、刪除、排序；取消不建立 Project、儲存才建立。

### 11.3 回歸

- 既有完整測試全部通過。
- 沒有設定檢查時，任務建立、審閱、貼回、合併的行為與目前相同（送給 agent 的內容只有描述）。唯一刻意的改變是任務 Workspace 會關聯 repository 的 Project。

### 11.4 實機驗收（Debug 版）

前置條件：

- 用 Debug 版 Splex 驗收，不動使用者正在用的正式版。
- 在終端機用 Debug 版的 `splex` CLI 時，一定要帶 Debug 版的 `SPLEX_SOCKET`；沒帶的話 CLI 會連到正式版，任務會開在正式版裡。
- 驗收期間螢幕保持亮著（不要闔上螢幕或進入睡眠）；畫面相關的行為與截圖需要顯示器。

1. 為一個測試 repository 設定三項檢查（其中一項故意失敗）。
2. 建立有驗收條件的任務，在 agent 終端機確認收到的 prompt 含驗收條件與檢查清單。
3. agent 回答完成後，任務列依序出現檢查排隊／檢查中／失敗；WAIT 期間 Sidebar 尾端有失敗符號。
4. 進入審閱：簡報面板內容正確、失敗步驟已展開；「貼到 claude」送出失敗段落與意見；agent 開始新的一輪後顯示（過期）。
5. 同一 Project 開兩個任務，確認一次只跑一個。
6. 執行中從選單停止（tooltip「已停止」）；執行中結束 App 再開啟：任務列顯示「檢查未完成」、tooltip 是「App 結束時中斷」，不顯示為執行中，被中斷那一步的耗時不再累加。
7. agent 只問問題、沒改檔時不重跑。
8. 檢查會產生未忽略的檔案時，面板與合併 sheet 出現「檢查改了檔案」提示，且不會每次都重跑。
9. 檢查用到只在 `.zshrc` 設定的 PATH（例如 nvm 的 node）時能找到。
10. 從 Terminal 直接執行 Debug 版的 binary（`Splex.app/Contents/MacOS/Splex`）跑一次檢查：檢查正常完成、停止仍能結束整串子程序，Terminal 那個 shell 沒有被搶走前景或停住（每個步驟自成新 session，沒有控制終端機）。

## 12. 對既有規則的影響

- **Single Source of State**：檢查狀態只來自 `TaskCheckCoordinator.status(of:)`，畫面經 `TaskCheckSummary` 呈現。
- **One Plate Rule**：檢查狀態只用 SF Symbols 與彩色文字，不加色塊。
- **Task Actions Live in the Task Bar**：任務列不放執行或停止檢查；簡報面板只放內容動作。
- **Every Action Has a Menu Item**：執行／停止檢查、編輯檢查、顯示／隱藏簡報都有選單項目；面板內的附上勾選框與意見清單的「移除」比照既有意見的編輯／刪除。
- **The Answered Rule**：不變；檢查失敗不新增提示，WAIT 期間由 Sidebar 尾端符號呈現。

## 13. 對抗檢視紀錄

2026-10-30 兩隊 agent 對抗檢視：攻方 A（正確性）15 條、攻方 B（介面化簡）15 條，守方逐條回到程式碼查證，全部成立或部分成立，沒有駁回。主要修正：檢查改用 `-lic`（A1）、結束指紋與「檢查改了檔案」（A2）、合併前停檢查（A3）、以主程序結束判定步驟（A4）、訊號結束碼（A5）、環境變數最後去掉控制用變數（A6）、指紋保留 mtime 與絕對路徑（A7）、觸發帶 SessionID 與 agent（A8）、意見數單一查詢（A9）、步驟邊界寫入（A11）、結束與啟動順序（A12）；介面從 8 種狀態減為 4 類加過期修飾、共用 formatter、SF Symbols、單一編輯入口與兩欄表格、失敗預設展開、執行／停止合一、可收合簡報與選單（B1–B15）。守方實測修正了攻方的一個前提：Foundation `Process` 在 macOS 上已會讓子程序自成程序群組。
