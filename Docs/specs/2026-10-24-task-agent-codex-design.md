# 任務指定 agent（codex）設計

日期：2026-10-24
狀態：設計已確認，待使用者審閱 spec

## 1. 目的

任務目前固定由 claude 執行：`TaskManager.launchCommand` 只會啟動 claude，審閱意見只能貼給 claude，`splex task wait` 也只看 claude 的狀態。這份設計讓任務可以指定由 codex 執行，Splex 終端機裡的 claude 就能用 `splex task new --agent codex` 把一件事交給 codex，使用者也能在建任務表單選 codex。交出去之後，審閱、貼意見、合併、丟棄的流程都跟 claude 任務一樣。

做法參考 Orca 的「完整交接」（handoff）：發派的 agent 開完任務、回報任務 ID 就結束，不監督也不等結果。結果由使用者在 Splex 審閱。Orca 另外有一套有監督的協作（信箱、`worker_done` 回報、在發派者閒置時把「有新訊息」打字進它的終端機），範圍很大，這份設計不做。

**成功標準**

- 在 Splex 的 claude 裡說「用 splex 把這件事交給 codex」，claude 讀 `splex task new --help` 後執行 `splex task new --agent codex …`；Sidebar 多一個任務，任務列顯示 `· codex`，codex 在新的 worktree 裡帶著任務描述開始工作。
- 建任務表單（⇧⌘N）可以選 claude 或 codex，預設 claude。
- codex 任務的審閱意見可以按「貼到 codex」貼進 codex 的輸入框，只貼上、不送出。
- `splex task list`／`status`／`wait` 的輸出看得出任務由哪個 agent 執行（`agentType`）。
- 不加 `--agent` 的用法、既有的 claude 任務、舊的 `tasks.json`，行為完全不變。

## 2. 範圍

**包含**

- `TaskAgent`（claude、codex）與 `TaskModel.agent`，舊紀錄讀成 claude。
- `splex task new --agent claude|codex`、協定版本升到 2、輸出新增 `agentType`、`--help` 說明。
- 各 agent 的啟動指令。
- 找窗格、任務狀態、`wait` 判斷、審閱貼上從「claude」泛化成「這個任務的 agent」，相關型別改名。
- 建任務表單的 Agent 選單；任務列、Sidebar、審閱畫面、選單、提示訊息改用 agent 名稱。

**不包含**

- skill、修改使用者的 Claude Code 或 Codex 設定（CLAUDE.md、AGENTS.md、skill 目錄）。沿用 Agent CLI 的決定：使用者要交給 codex 時自己說「用 splex」，claude 讀 `--help` 就會用。
- 讓 `wait` 可靠判斷 codex 在等授權。codex 的紀錄沒有等授權事件（見 6.3），這份設計接受這個限制。
- 監督式協作：信箱、完成回報、做完時叫醒發派者、任務 DAG。
- 同一個 prompt 派給多個 agent 並排比較（2026-10-24 已決定不做，太耗 token）。
- copilot 或其他 agent。`TaskAgent` 之後要加新的 agent 時，只要多一個 case 和一條啟動指令。
- codex 的權限參數（`-a`、`-s`）。照使用者自己的 codex 設定，跟 claude 任務不帶權限參數一致。
- 建任務前檢查 agent 有沒有安裝（見 9 節）。

## 3. 已拍板的決定

| # | 決定 | 理由 |
|---|---|---|
| 1 | 交出去就好，不需要等 codex 做完 | 使用者選擇；`wait` 仍可用，但 codex 等授權時可能等到逾時 |
| 2 | 建任務表單也能選 codex，每次預設 claude，不記住上次的選擇 | 使用者選擇；表單與 CLI 走同一個 `TaskManager.create` |
| 3 | 不做 skill | 使用者會自己說「用 splex」；維持 Agent CLI「不修改使用者的 Claude Code 設定」的決定 |
| 4 | codex 照使用者自己的設定啟動，不加 `-a`／`-s` | 使用者選擇；跟 claude 任務一致 |
| 5 | 任務記錄自己的 agent，把「找 claude」泛化成「找這個任務的 agent」（做法 A） | 一個概念貫穿表單、CLI、審閱與 Sidebar；不採「只記啟動指令」（使用者在窗格裡換 agent 時判斷會亂）或「只改啟動指令」（不能貼意見給 codex） |
| 6 | 輸出新增 `agentType`，既有的 `agent`（agent 狀態）意思不變 | 不改動既有輸出格式 |
| 7 | 協定版本從 1 升到 2 | App 會忽略看不懂的 JSON 欄位；不升版時，新版 CLI 送 `agent: codex` 給還沒重開的舊版 App，會默默開出 claude 任務 |
| 8 | 型別改名（`ClaudePane` → `AgentPane` 等） | diff 較大，但名稱和行為一致 |
| 9 | 任務列一律顯示 agent 名稱，claude 任務也顯示 `· claude` | 不靠「沒寫」表示 claude |
| 10 | 降版風險只寫進第 13 節，不處理 | 只影響裝回舊版的情況 |

## 4. 資料模型

### 4.1 `TaskAgent`（新檔 `Shared/TaskAgent.swift`）

```swift
/// 任務由哪個 AI CLI 執行。App 與 `splex` CLI 共用，CLI 才能在本機檢查 `--agent`。
enum TaskAgent: String, Codable, CaseIterable, Sendable {
    case claude, codex

    /// UI 與訊息裡的名稱（`claude`、`codex`），與既有文字的寫法一致。
    var displayName: String { rawValue }
}
```

- 放在 `Shared/`，App 與 CLI target 都會編譯。
- 不直接用 `CodingAgent`：它還有任務不支援的 `copilot`，而且在 Terminal 層、CLI 不會編譯。App 端以 extension 提供 `TaskAgent.codingAgent`（`.claude` → `.claude`、`.codex` → `.codex`），找窗格時使用。

### 4.2 `TaskModel`

- 新增 `let agent: TaskAgent`。
- 自己實作 `init(from:)`：`agent` 用 `decodeIfPresent`，沒有這個鍵時是 `.claude`；其他欄位照現在的解碼方式。Swift 自動合成的 decoder 遇到缺少非 Optional 欄位的鍵會丟錯，舊的 `tasks.json` 就讀不進來。
- `TaskDocument.currentSchemaVersion` 維持 1：只新增欄位，跟加 `origin` 時相同。

### 4.3 `TaskManager.Draft`

新增 `agent: TaskAgent`。表單與 CLI 都透過 Draft 把 agent 交給 `create`，`performCreate` 把它寫進 `TaskModel`。

## 5. CLI 與協定

### 5.1 指令

```
splex task new --name <名稱> (--prompt <文字> | --prompt-file <路徑|->) [--agent claude|codex] [--base <branch>] [--repo <路徑>]
```

- 不給 `--agent` 時是 claude。
- 本機檢查：值不在 `TaskAgent.allCases` 裡、值是空字串、`--agent` 出現兩次，都回結束碼 2（`usage_error`），訊息列出可用的值 `claude`、`codex`。

### 5.2 請求

- `ControlCommand.taskNew` 原本有 4 個關聯值（name、prompt、base、repo），加上 agent 會有 5 個一起傳遞。改成打包成 `TaskNewArguments`：

```swift
struct TaskNewArguments: Codable, Sendable, Equatable {
    var name: String
    var prompt: String
    var base: String?
    var repo: String?
    var agent: TaskAgent
}
```

- `ControlCommand.taskNew(TaskNewArguments)`。JSON 的 `arguments` 多一個 `agent` 鍵（`"claude"`／`"codex"`）。解碼時沒有 `agent` 鍵視為 claude；值不認得時解碼失敗，App 回 `bad_request`。
- `ControlCommandHandler` 把 `TaskNewArguments` 轉成 `TaskManager.Draft`。

### 5.3 協定版本

`ControlProtocol.version` 從 1 改成 2，`cliVersion` 改成 `0.2.0`。版本檢查沿用現有規則（`ControlServer` 先讀 `version`，不相等就回 `unsupported`，訊息附雙方版本與「請重開 Splex」），所以新版 CLI 遇到舊版 App、舊版 CLI 遇到新版 App 都會明確失敗，不會默默開錯 agent。CLI 與 App 打包在一起，只有重新建置或安裝新版、但執行中的 App 還沒重開時才會遇到。

### 5.4 輸出

- `ControlTaskSummary` 新增 `agentType: TaskAgent`（JSON 是 `"claude"`／`"codex"`），一律輸出。CLI 與 App 協定版本相同時才會交換資料，所以 CLI 一定認得這個值。
- 既有的 `agent` 欄位（`running`、`idle`、`waiting`、`unknown`、`starting`、`exited`）意思不變。
- 文字輸出的欄位順序改成 `id`、`name`、`agentType`、`branch`、`worktree`、`state`、`agent`、`reason`、`openedBy`、`createdAt`（任務進行中時再加 `next`、`note`）；`list` 與 `wait` 的第一列欄名跟著加上 `agentType`。

### 5.5 `--help`

- `task new` 的說明加上 `--agent`，附一個交給 codex 的範例：

  ```
  splex task new --name fix-login --agent codex --prompt-file - <<'EOF'
  修正登入頁在 Safari 的排版問題，完成後執行測試。
  EOF
  ```

- 補一段說明：codex 卡在授權畫面時，Splex 看到的是忙碌中，`wait` 不會把它當成停下來，可能等到逾時（結束碼 4）。交給 codex 之後，建議回報任務 ID 就好，結果由使用者在 Splex 審閱。

## 6. 啟動與狀態判斷

### 6.1 啟動指令

`TaskManager.launchCommand` 改成 `static func launchCommand(for agent: TaskAgent) -> String`。外層包裝不變（使用者的登入互動 shell、`--` 擋住以 `-` 開頭的描述、結束後回到 shell、開頭不能寫 `exec`），只換中間的 agent 指令：

| agent | 指令 |
|---|---|
| claude | `"${SHELL:-/bin/zsh}" -lic 'claude -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'`（與現在相同） |
| codex | `"${SHELL:-/bin/zsh}" -lic 'codex -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'` |

描述一樣只經 `SPLEX_TASK_PROMPT` 傳遞。

### 6.2 型別改名與泛化

| 現在 | 改成 | 說明 |
|---|---|---|
| `ClaudePane`（`Workspace/TaskClaudeState.swift`） | `AgentPane` | 欄位不變（`pane`、`sessionID`） |
| `TaskClaudeState` | `TaskAgentStatus`（檔案改名為 `Workspace/TaskAgentStatus.swift`） | case 不變（`none`、`unknown`、`idle`、`busy`、`waiting`）；codex 永遠不會是 `waiting` |
| `WorkspaceManager.claudePane(in:)` | `agentPane(running: CodingAgent, in:)` | 搜尋順序不變（目前 Tab 的作用中窗格 → 同 Tab 其他窗格 → 其他 Tab），只換比對的 agent |
| `MainWindowController.claudeState(ofWorkspace:)` | `agentStatus(of task: TaskModel)` | 從任務本身拿 agent 種類 |
| `taskClaudeState: (WorkspaceID) -> TaskClaudeState`（Sidebar、內容區） | `taskAgentStatus: (TaskModel) -> TaskAgentStatus` | 同上 |

`AgentMonitor` 不用改：它本來就會讀 codex 窗格的狀態，`activity(for:)` 對 codex 也有效。

### 6.3 `splex task wait`（`TaskAgentState`）

- 判斷規則不變；建構子的 `claudeState: (WorkspaceID) -> TaskClaudeState` 改成 `agentStatus: (TaskModel) -> TaskAgentStatus`（`ControlServiceAssembly` 接 `MainWindowController.agentStatus(of:)`）。
- `reason` 文字改用 `task.agent.displayName`：

| 狀態 | 文字 |
|---|---|
| unknown | 讀不到 {agent} 的狀態，可能在等你確認（例如信任資料夾），請到 Splex 查看 |
| starting | {agent} 尚未啟動（沒有安裝或啟動失敗時，請到 Splex 查看終端機） |
| exited | {agent} 已結束，終端機回到 shell |

- codex 的狀態只有 busy、idle、nil。codex 卡在授權畫面時讀到的是 busy，`wait` 會等到逾時；這是決定 1 接受的限制。
- 讀不到 codex 狀態（剛啟動還沒寫出對話，或使用者在同一個 worktree 又開了一個 codex，`CodexActivityReader` 分不出是哪一個）時沿用 unknown 的 30 秒寬限。

### 6.4 重開 App

沿用一般窗格的對話接回（`AgentConversationLocator`）：重開後 codex 任務的終端機以 `codex resume <對話 ID>` 接回原本的對話（對不上唯一一段時開 `codex resume` 的選單），不會再帶任務描述重新啟動。`TaskModel.agent` 從 `tasks.json` 讀回，所以任務仍是 codex 任務。

## 7. 審閱貼上

### 7.1 `ReviewFeedbackDelivery`

- 用 `agentPane(running: task.agent.codingAgent, in:)` 找窗格：codex 任務只貼進 codex 窗格，不會貼進同一個 Workspace 裡的 claude 窗格，反過來也一樣。
- `Outcome.noClaude` 改名為 `.noAgent`。
- 規則不變：idle 才貼；busy 擋下；waiting 擋下；讀不到狀態時先詢問；只貼上，不送 Return。
- 意見的 prompt 格式（`ReviewFeedbackPrompt`）沒有寫到 claude，不改。
- 貼上用 `ghostty_surface_text`，Ghostty 會走 `completeClipboardPaste`；agent 開了 bracketed paste 時，多行意見會被當成一次貼上，不會在換行處送出。codex 的行為在實機驗收第 7 步確認。

### 7.2 擋下時的訊息（`MainWindowController`）

| 情況 | claude（不變） | codex |
|---|---|---|
| busy | claude 正在工作，等這一輪結束再貼 | codex 正在工作，或在等你授權（Splex 分不出來），先到終端機看一下 |
| 讀不到狀態 | 無法確認 claude 是否閒置，仍要貼上？ | 無法確認 codex 是否閒置，仍要貼上？ |
| 沒有窗格 | 這個任務沒有執行中的 claude | 這個任務沒有執行中的 codex |

其他提到 claude 的文字（「意見會保留，之後再按『貼到 claude』」、「如果 claude 正在等你授權或回覆…」、「意見還沒貼到 claude，合併完成後不會保留」）一律改用任務的 agent 名稱。

## 8. UI

| 位置 | 改動 |
|---|---|
| 建任務表單（`NewTaskSheet`） | 「基底 branch」與「名稱」之間加一列「Agent」下拉選單（claude、codex），每次開表單預設 claude；描述下方的提示改成「描述會成為 {agent} 的第一個 prompt。Return 換行，⌘Return 建立。」，跟著選項更新 |
| `TaskManager` 驗證訊息 | 「請輸入任務描述，它會成為 {agent} 的第一個 prompt。」 |
| 任務列（`TaskBarView`） | `task/<slug> ← <基底>` 後面加 `· {agent}`，claude 任務也顯示 |
| 任務列下一步（`TaskBarView.nextStep`） | 參數加上任務的 agent；「claude 在做…」「claude 在等你授權」「claude 啟動中…」「沒有執行中的 claude，可以審閱」等文字改用 agent 名稱；codex 忙碌時是「codex 在做或在等你授權，等它停下來再審閱」（進行中）與「codex 在做或在等你授權，等它停下來再貼意見」（審閱中） |
| Sidebar 第二行（`TaskState.title`） | `isClaudeIdle: Bool` 改成 `idleAgent: TaskAgent?`，顯示「{agent} 閒置」 |
| 審閱畫面（`TaskReviewViewController`） | 「貼到 claude」按鈕與 tooltip 依任務顯示「貼到 {agent}」 |
| 選單（`MainMenu`） | 「貼到 claude」選單項目在 `validateMenuItem` 依目前審閱中的任務改成「貼到 {agent}」；沒有審閱中的任務時維持「貼到 claude」並停用（與現在相同） |
| 合併被擋下的提示 | 「請 {agent} 在任務終端機 rebase 到最新的基底後再合併。」 |
| Quick Access「新任務」按鈕 tooltip | 「建立任務：新的 worktree 與 branch，並在其中啟動 claude 或 codex（⇧⌘N）」 |

**不改：** 「需要注意」選單、狀態說明視窗、設定視窗裡提到 claude 的文字。它們說的是一般窗格，不是任務。

## 9. 錯誤處理與邊界情況

| 情況 | 處理 |
|---|---|
| 沒裝 codex，或登入 shell 的 PATH 找不到 | 不事先檢查。終端機印出 `command not found` 後回到 shell；`wait` 先回報 `starting`，60 秒後判定停下來，`reason` 見 6.3。不檢查的理由：從 Finder 開啟的 App 的 PATH 與使用者的 shell 不同，要準確就得先跑一次登入 shell，建任務多 1 到 2 秒，而且仍可能誤判 |
| codex 在新 worktree 詢問是否信任資料夾 | 看起來是 unknown，30 秒後 `wait` 返回並附原因。使用者的 codex 設定已把 `/Users/stalicji` 標為 trusted，worktree 在它底下；實機驗收第 3 步確認 |
| 描述以 `-` 開頭 | 靠 `--` 擋下（已驗證，見 12 節） |
| 任務 Workspace 裡同時有 claude 與 codex 窗格 | 只看任務指定的 agent；另一個 agent 的窗格不影響狀態、`wait` 與貼上 |
| 使用者在 codex 任務的窗格裡結束 codex、改開 claude | 任務仍是 codex 任務；狀態變成 none（沒有 codex 窗格），貼上回「這個任務沒有執行中的 codex」 |
| 新版 CLI 對上還沒重開的舊版 App（或反過來） | `unsupported`，提示請重開 Splex（5.3） |
| `arguments.agent` 值不認得（繞過 CLI 直接送請求） | 解碼失敗，回 `bad_request` |

## 10. 架構與影響的檔案

相依方向不變：`UI → Workspace`，Workspace 層不 import AppKit；`Shared/` 是 App 與 CLI 共用的純型別。

| 檔案 | 改動 |
|---|---|
| `Shared/TaskAgent.swift`（新） | `TaskAgent` |
| `Shared/ControlProtocol.swift` | 版本 2、`cliVersion` 0.2.0、`TaskNewArguments`、`ControlCommand.taskNew(TaskNewArguments)`、`ControlTaskSummary.agentType` |
| `Shared/ControlCommandLine.swift` | `--agent` 解析與檢查、`--help`、文字輸出欄位 |
| `Workspace/TaskModel.swift` | `TaskModel.agent`、自訂 `init(from:)`；`TaskAgent.codingAgent` extension |
| `Workspace/TaskManager.swift` | `Draft.agent`、`launchCommand(for:)`、驗證訊息 |
| `Workspace/TaskClaudeState.swift` → `Workspace/TaskAgentStatus.swift` | `AgentPane`、`TaskAgentStatus` |
| `Workspace/WorkspaceManager.swift` | `agentPane(running:in:)` |
| `Workspace/ReviewFeedbackDelivery.swift` | 依任務的 agent 找窗格、`.noAgent` |
| `Control/TaskAgentState.swift` | `agentStatus` closure、`reason` 文字 |
| `Control/ControlCommandHandler.swift` | `TaskNewArguments` → `Draft`；摘要填 `agentType` |
| `Control/ControlServiceAssembly.swift` | 接 `agentStatus(of:)` |
| `UI/MainWindowController.swift` | `agentStatus(of:)`、貼上訊息 |
| `UI/NewTaskSheet.swift` | Agent 選單與提示 |
| `UI/TaskBarView.swift` | agent 名稱、`nextStep`、`TaskState.title` |
| `UI/TaskReviewViewController.swift`、`UI/MainMenu.swift` | 「貼到 {agent}」 |
| `UI/WorkspaceSidebarViewController.swift`、`UI/WorkspaceContentViewController.swift` | `taskAgentStatus`、tooltip |
| `README.md` | CLI 用法加上 `--agent` |

實作前確認 `Shared/` 的 synchronized group 同時屬於 Splex 與 `splex-cli` 兩個 target，新檔才會被兩邊編譯。

## 11. 測試

### 11.1 單元測試

| 測試類別 | 案例 |
|---|---|
| `ControlProtocolTests` | `task.new` 帶 `agent: codex` 來回編解碼；沒有 `agent` 鍵時解成 claude；不認得的值解碼失敗；`ControlTaskSummary.agentType` 來回編解碼；`ControlProtocol.version == 2` |
| `ControlCommandLineTests` | `--agent codex` 解析成功；`--agent copilot`、空值、重複 `--agent` 回結束碼 2，訊息列出 claude、codex；文字輸出欄位順序含 `agentType`；`--help` 有 `--agent` 範例與 codex 等授權的說明 |
| `ControlServerTests` | 版本 1 的請求回 `unsupported`，訊息含「請重開 Splex」 |
| `ControlCommandHandlerTests` | `task.new` 帶 codex 建出 `agent == .codex` 的任務；`list`、`status` 的 `agentType` 正確 |
| `TaskRepositoryTests` | 沒有 `agent` 鍵的舊 `tasks.json` 讀成 claude；codex 任務存檔再讀回仍是 codex |
| `TaskManagerTests` | codex 的 Draft 使用 `launchCommand(for: .codex)`；兩種指令都含 `-- "$SPLEX_TASK_PROMPT"` 與回到 shell 的部分、開頭不是 `exec`；驗證訊息依 agent |
| `TaskAgentStateTests` | codex 任務的 busy、idle、unknown、none（starting 與 exited）四種情況，`reason` 文字都用 codex |
| `ReviewFeedbackDeliveryTests` | codex 任務只找 codex 窗格，不貼進同 Workspace 的 claude 窗格（反過來也一樣）；`.noAgent` |
| `ReviewFeedbackFlowTests` | codex 忙碌時的訊息是「codex 正在工作，或在等你授權…」，意見保留 |
| `NewTaskSheetTests` | 預設 claude；選 codex 後提示文字改變；送出的 Draft 帶 codex |
| `TaskBarTests` | 任務列顯示 `· claude`、`· codex`；`nextStep` 依 agent 顯示文字；`TaskState.title` 的「{agent} 閒置」 |
| `TaskReviewViewTests`、`TaskMenuTests` | 按鈕與選單標題依任務顯示「貼到 claude」或「貼到 codex」 |

測試替身用 `FakeTerminalEngine` 的 `codingAgent` 把窗格設成 codex。

### 11.2 回歸

- 全套測試 0 失敗（上次紀錄是 885 個）。
- 改名不改變 claude 任務的行為：既有 claude 案例的預期值不修改，只跟著改型別與函式名稱。

### 11.3 實機驗收（Debug 版）

先備份 Debug 版的資料，用暫存的 git repo 驗收，結束後還原並以 shasum 比對。這台機器沒有輔助使用權限，標「使用者」的步驟由使用者操作。步驟 2 到 9 會真的跑 codex 與 claude，任務描述用最小的內容（例如「建立 hello.txt，內容是 hi」）。

| # | 步驟 | 確認 |
|---|---|---|
| 1 | 建置後在 Debug 版的終端機執行 `splex --version`、`splex task new --help` | 協定版本 2；說明有 `--agent` |
| 2 | （使用者）在 Debug 版的 claude 裡說「用 splex 把『建立 hello.txt』交給 codex」 | claude 讀 `--help` 後執行 `splex task new --agent codex`；Sidebar 多一個任務，任務列顯示 `· codex` |
| 3 | 看新任務的終端機 | codex 帶著 prompt 啟動；有沒有出現信任資料夾的詢問 |
| 4 | 用 `--prompt-file -` 開一個以 `- ` 開頭的描述 | codex 收到完整描述，沒有參數錯誤 |
| 5 | （使用者）⇧⌘N 選 codex 開任務 | 提示文字與建出來的 agent 正確 |
| 6 | `splex task wait --timeout 60` 等 codex 任務 | idle 時返回、`agentType` 是 codex；卡在授權畫面時等到逾時，結束碼 4 |
| 7 | （使用者）審閱 codex 任務、留 2 則意見、按「貼到 codex」 | 多行意見一次出現在 codex 的輸入框，沒有被自動送出 |
| 8 | codex 忙碌時按「貼到 codex」 | 被擋下，訊息正確，意見保留 |
| 9 | （使用者）合併一個 codex 任務、丟棄另一個 | 流程與 claude 任務相同 |
| 10 | 重開 Debug 版 | codex 任務仍是 codex（任務列 `· codex`、`agentType` codex）；終端機以 `codex resume` 接回對話，不會再帶描述重新啟動 |
| 11 | 執行中的舊版 App 搭配新建置的 CLI | 回 `unsupported`，提示請重開 Splex |
| 12 | 開一個 claude 任務走完整流程 | 行為與改動前相同 |

## 12. 已驗證事項

2026-10-24 以 codex-cli 0.164.0 驗證，全程使用空的 `CODEX_HOME`（沒有 `auth.json`）、stdin 不接終端機、每個指令 10 秒上限，沒有呼叫 API：

| 測試 | 結果 | 判讀 |
|---|---|---|
| `codex "hello"`、`codex -- "hello"` | 都停在 `Error: stdin is not a terminal` | codex 接受 `--`，參數解析通過 |
| `codex "-x item"` | `error: unexpected argument '-x' found` | 以 `-` 開頭的描述沒有 `--` 會失敗，`--` 是必要的 |
| `codex -- "-x item"`、`codex -- "--help"` | 停在 `stdin is not a terminal`，沒有印出說明 | 加了 `--` 後都被當成 prompt |
| 實際的啟動包裝（`zsh -lic`＋`SPLEX_TASK_PROMPT`），以只印參數的替身程式接收 | 收到 `--` 與一個完整參數，含換行、雙引號、單引號、`$HOME`、反引號，逐字相同 | 啟動路徑能原樣傳遞描述 |

## 13. 風險與待驗證事項

- **codex 互動畫面是否顯示並送出 prompt**：在 pty 裡啟動時，codex 停在查詢終端機顏色的步驟，需要真的終端機模擬器回應才看得到輸入框。實機驗收第 3 步確認。
- **貼上不會被送出**：依賴 codex 開啟 bracketed paste。實機驗收第 7 步確認；若 codex 會在換行處送出，要改成貼上前把換行轉成 codex 輸入框接受的換行方式，或 codex 任務暫不支援多行意見。
- **codex 等授權看不到**：讀到的是 busy；`wait` 等到逾時，貼上被擋下並提示「或在等你授權」。Sidebar 是否顯示 WAIT 取決於 codex 自己送的終端機通知。
- **降版**：裝回不認得 `agent` 欄位的舊版 Splex 時，舊版會忽略它，codex 任務被當成 claude 任務（找不到 claude 窗格，不能貼意見）。只影響降版，不處理。
- **codex 版本差異**：驗證只涵蓋 0.164.0；之後 codex 若改變位置參數或 `--` 的處理，啟動會失敗並在終端機顯示錯誤。
