# 任務指定 agent（codex）設計

日期：2026-10-24
狀態：已實作（實作計畫 `Docs/plans/2026-10-24-task-agent-codex.md`）；2026-10-27 實機驗收完成（11.4），6.5 依驗收結果修訂，修訂後重跑步驟 9 通過

## 1. 目的

任務目前固定由 claude 執行：`TaskManager.launchCommand` 只會啟動 claude，審閱意見只能貼給 claude，`splex task wait` 也只看 claude 的狀態。這份設計讓任務可以指定由 codex 執行，Splex 終端機裡的 claude 就能用 `splex task new --agent codex` 把一件事交給 codex，使用者也能在建任務表單選 codex。交出去之後，審閱、貼意見、合併、丟棄的流程都跟 claude 任務一樣。

做法參考 Orca 的「完整交接」（handoff）：發派的 agent 開完任務、回報任務 ID 就結束，不監督也不等結果。結果由使用者在 Splex 審閱。Orca 另外有一套有監督的協作（信箱、`worker_done` 回報、在發派者閒置時把「有新訊息」打字進它的終端機），範圍很大，這份設計不做。

**成功標準**

- 在 Splex 的 claude 裡說「用 splex 把這件事交給 codex」，claude 讀 `splex task new --help` 後執行 `splex task new --agent codex …`，再回報任務 ID；Sidebar 多一個任務，任務列顯示 `· codex`，codex 在新的 worktree 裡帶著任務描述開始工作。
- 建任務表單（⇧⌘N）可以選 claude 或 codex，預設 claude。
- codex 任務的審閱意見可以按「貼到 codex」貼進 codex 的輸入框，只貼上、不送出。
- `splex task list`／`status`／`wait` 的輸出看得出任務由哪個 agent 執行（`agentType`）。
- 不加 `--agent` 的用法、既有的 claude 任務、舊的 `tasks.json`，流程不變；有改動的 claude 文字與輸出列在 11.2。

## 2. 範圍

**包含**

- `TaskAgent`（claude、codex）與 `TaskModel.agentType`，舊紀錄讀成 claude。
- `splex task new --agent claude|codex`、協定版本升到 2、輸出新增 `agentType`、codex 任務的 `task new` 輸出不引導去 `wait`、`--help` 把「任務的執行者」從 claude 改成任務的 agent。
- 各 agent 的啟動指令。
- 找窗格、任務狀態、`wait` 判斷、審閱貼上從「claude」泛化成「這個任務的 agent」，相關型別改名。
- codex 主對話在 `codex resume` 後的狀態修正（6.5）。
- 建任務表單的 Agent 選單；任務列、Sidebar、審閱畫面、選單、提示訊息與 tooltip 改用 agent 名稱。

**不包含**

- skill、修改使用者的 Claude Code 或 Codex 設定（CLAUDE.md、AGENTS.md、skill 目錄）。沿用 Agent CLI 的決定：使用者要交給 codex 時自己說「用 splex」，claude 讀 `--help` 就會用。
- 讓 `wait` 可靠判斷 codex 在等授權。codex 的紀錄沒有等授權事件（見 6.3），這份設計接受這個限制。
- 監督式協作：信箱、完成回報、做完時叫醒發派者、任務 DAG。
- 同一個 prompt 派給多個 agent 並排比較（2026-10-24 已決定不做，太耗 token）。
- copilot 或其他 agent。之後要加新的 agent 時：`TaskAgent` 多一個 case、設定 `reportsWaitingForApproval`、寫一條實測過的啟動指令（6.1）。
- codex 的權限參數（`-a`、`-s`）。照使用者自己的 codex 設定，跟 claude 任務不帶權限參數一致。
- 建任務前檢查 agent 有沒有安裝（見第 9 節）。
- 記錄任務的初始窗格、在多個同種 agent 窗格之間選擇貼上目標（第 9 節已知限制）。

## 3. 已拍板的決定

| # | 決定 | 理由 |
|---|---|---|
| 1 | 交出去就好，不需要等 codex 做完 | 使用者選擇；`wait` 仍可用，但 codex 等授權時可能等到逾時 |
| 2 | 建任務表單也能選 codex，每次預設 claude，不記住上次的選擇 | 使用者選擇；表單與 CLI 走同一個 `TaskManager.create` |
| 3 | 不做 skill | 使用者會自己說「用 splex」；維持 Agent CLI「不修改使用者的 Claude Code 設定」的決定 |
| 4 | codex 照使用者自己的設定啟動，不加 `-a`／`-s` | 使用者選擇；跟 claude 任務一致 |
| 5 | 任務記錄自己的 agent，把「找 claude」泛化成「找這個任務的 agent」（做法 A） | 一個概念貫穿表單、CLI、審閱與 Sidebar；不採「只記啟動指令」（使用者在窗格裡換 agent 時判斷會亂）或「只改啟動指令」（不能貼意見給 codex） |
| 6 | agent 種類一律叫 `agentType`（請求、`tasks.json`、輸出），既有的 `agent`（agent 狀態）意思不變 | 使用者選擇輸出叫 `agentType`；審查後擴大到所有層，同一個鍵不會在請求與回應中代表不同意思（14 節 B4） |
| 7 | 協定版本從 1 升到 2 | App 會忽略看不懂的 JSON 欄位；不升版時，新版 CLI 送 codex 給還沒重開的舊版 App，會默默開出 claude 任務 |
| 8 | 型別改名（`ClaudePane` → `AgentPane` 等） | diff 較大，但名稱和行為一致 |
| 9 | 任務列一律顯示 agent 名稱，claude 任務也顯示 `· claude` | 不靠「沒寫」表示 claude |
| 10 | 降版風險只寫進第 13 節，不處理 | 只影響裝回舊版的情況 |

## 4. 資料模型

### 4.1 `TaskAgent`（新檔 `Shared/TaskAgent.swift`）

```swift
/// 任務由哪個 AI CLI 執行。App 與 `splex` CLI 共用，CLI 才能在本機檢查 `--agent`。
/// UI 與訊息裡的名稱直接用 `rawValue`（`claude`、`codex`），與既有文字的寫法一致。
enum TaskAgent: String, CaseIterable, Sendable {
    case claude, codex

    /// Splex 讀得到這個 agent「在等你授權」的狀態嗎？讀不到時，忙碌可能其實是在等授權，
    /// 任務列、貼上提示與 `task new` 的輸出要換成提醒使用者的說法。
    var reportsWaitingForApproval: Bool {
        switch self {
        case .claude: true
        case .codex: false
        }
    }
}
```

- 放在 `Shared/`（synchronized group 同時屬於 Splex 與 `splex-cli`，`Splex.xcodeproj/project.pbxproj:179,219`），App 與 CLI 都會編譯。
- 不加 `displayName`：`CodingAgent.displayName` 是產品名（「Claude Code」「Codex」），兩個同名屬性意思不同會混淆。
- 不直接用 `CodingAgent`：它含任務不支援的 `copilot`，會讓「copilot 任務」成為合法狀態；搬進 `Shared/` 也會把終端機偵測邏輯編進 CLI。App 端以 extension 提供 `TaskAgent.codingAgent`（`.claude` → `.claude`、`.codex` → `.codex`），找窗格時使用。
- 不宣告 `Codable`：請求與 `tasks.json` 都由手寫的編解碼以 `rawValue` 讀寫（5.2、4.2）。

### 4.2 `TaskModel`

- 新增 `var agentType: TaskAgent = .claude`（跟 `origin` 同一種寫法），memberwise init 不多必填參數，既有 29 個 `TaskModel(` 呼叫點不必改。
- `init(from:)` 寫在 `extension TaskModel`（寫在 struct 本體會讓 memberwise init 消失）：其他欄位照現在的方式解碼；`agentType` 先讀成 `String?`，沒有這個鍵或值不認得（例如之後加了新 agent 再降版）都當成 `.claude`。不能讓單一欄位的錯誤使整份解碼失敗：`VersionedJSONFile` 解碼失敗時會把整個 `tasks.json` 移去備份，所有任務都會從 App 消失。
- `encode(to:)` 寫出 `agentType` 的 `rawValue`。
- `TaskDocument.currentSchemaVersion` 維持 1：只新增欄位，跟加 `origin` 時相同。

### 4.3 `TaskManager.Draft`

新增 `agentType: TaskAgent`。表單與 CLI 都透過 Draft 把 agent 交給 `create`，`performCreate` 把它寫進 `TaskModel`。

## 5. CLI 與協定

### 5.1 指令

```
splex task new --name <名稱> (--prompt <文字> | --prompt-file <路徑|->) [--agent claude|codex] [--base <branch>] [--repo <路徑>]
```

- 不給 `--agent` 時是 claude。
- 本機檢查：值不在 `TaskAgent.allCases` 裡或是空字串時，回結束碼 2（`usage_error`），訊息列出可用的值 `claude`、`codex`。`--agent` 出現兩次時沿用所有選項共用的訊息「--agent 只能給一次」，結束碼 2。

### 5.2 請求

- `ControlCommand.taskNew` 原本有 4 個關聯值（name、prompt、base、repo），加上 agent 會有 5 個一起傳遞。改成打包成 `TaskNewArguments`：

```swift
struct TaskNewArguments: Sendable, Equatable {
    var name: String
    var prompt: String
    var base: String?
    var repo: String?
    var agentType: TaskAgent
}
```

- `ControlCommand.taskNew(TaskNewArguments)`。`TaskNewArguments` 不宣告 `Codable`，沿用 `ControlCommand` 現有的手寫編解碼：`arguments` 多一個 `agentType` 鍵（`"claude"`／`"codex"`），**必填**；缺少或值不認得時解碼失敗，App 回 `bad_request`。協定已升版，走到這裡的請求一定來自新版 CLI，不需要「沒有鍵就當 claude」的備援。`base`／`repo` 為 nil 時照舊寫明確的 `null`（Agent CLI spec 4.5）。
- `ControlCommandHandler` 內部的 private `NewTaskArguments`（name、prompt、base、repo、cwd、peerPID）改成包住新型別：`struct NewTaskRequest { let arguments: TaskNewArguments; let cwd: String; let peerPID: Int32? }`，不留兩個意思重疊的型別。`makeDraft` 把 `arguments.agentType` 放進 Draft。
- 稽核紀錄（`ControlAuditEntry` 與 log）加 `agentType=`。

### 5.3 協定版本

`ControlProtocol.version` 從 1 改成 2，`cliVersion` 改成 `0.2.0`。版本檢查沿用現有規則（`ControlServer` 先讀 `version`，`ControlCommandHandler` 再檢查一次，不相等就回 `unsupported`，訊息附雙方版本與「請重開 Splex」），所以新版 CLI 遇到舊版 App、舊版 CLI 遇到新版 App 都會明確失敗，不會默默開錯 agent。CLI 與 App 打包在一起，只有重新建置或安裝新版、但執行中的 App 還沒重開時才會遇到。兩處檢查直接比對 `ControlProtocol.version`，程式不用另外改，只有測試要改（11.2）。

### 5.4 輸出

- `ControlTaskSummary` 新增 `agentType: TaskAgent`（JSON 是 `"claude"`／`"codex"`），一律輸出。它的編解碼是手寫的，`CodingKeys`、`init`、`init(from:)`、`encode(to:)` 四處都要加；漏改時 CLI 會顯示「看不懂 Splex 的回應…請重開 Splex」，被誤認成版本問題，所以測試要用固定的 JSON 字面值（11.1）。
- 既有的 `agent` 欄位（`running`、`idle`、`waiting`、`unknown`、`starting`、`exited`）意思不變。
- 單一任務的 key-value 輸出（`new`、`status`）順序：`id`、`name`、`agentType`、`branch`、`worktree`、`state`、`agent`、`reason`、`openedBy`、`createdAt`，任務進行中時再加 `next`、`note`（見下一點）。
- `list`／`wait` 的表格把 `agentType` 加在**最後一欄**：`id`、`name`、`state`、`agent`、`reason`、`openedBy`、`agentType`。插在中間會讓既有欄位往後移，以欄位位置讀取的人會讀錯欄。`--help` 裡列出欄名順序的說明同步更新。
- **codex 任務不引導去 `wait`**：`next`／`note` 依 `agentType.reportsWaitingForApproval` 決定。
  - claude（`true`）：照現在，`next` 是可直接複製的 `splex task wait <ID> --timeout 540`，`note` 是背景執行與逾時的說明。
  - codex（`false`）：~~不印 `next`；`note` 改成「已交給 codex。codex 在等授權時 Splex 看不出來，wait 可能等到逾時。請回報任務 ID，結果由使用者在 Splex 審閱；需要時用 splex task status <ID> 查詢。」~~
    **2026-12-14 改**（使用者要求 `splex task new` 開的任務照 Tab agent 的做法回報結果）：claude 與 codex 都印 `next`（`splex task wait <ID> --timeout 540`）；`note` 是「審閱與合併由使用者在 Splex 操作。」＋「它停下來時，wait 與 status 的輸出會附上它最後的回覆…」＋背景 wait 提醒＋使用者處理提醒，codex 再加「codex 在等授權時 Splex 看不出來，wait 可能等到逾時（結束碼 4）；需要時用 splex task status <ID> 查詢。」agent 閒置時 `task status`／`task wait` 附上最後的回覆（格式與 `lastReply` 欄位同 Tab agent spec 4.4）。

### 5.5 `--help`

- `task new` 的用法列（`usageLines`、`newSection`）加上 `[--agent claude|codex]`，說明「不給時是 claude」，附一個交給 codex 的範例：

  ```
  splex task new --name fix-login --agent codex --prompt-file - <<'EOF'
  修正登入頁在 Safari 的排版問題，完成後執行測試。
  EOF
  ```

- 補一段說明：codex 卡在授權畫面時，Splex 看到的是忙碌中，`wait` 不會把它當成停下來，可能等到逾時（結束碼 4）。交給 codex 之後回報任務 ID 就好，結果由使用者在 Splex 審閱。
- 說明裡指「任務的執行者」的句子改成任務的 agent；指「讀說明、發派任務的 Claude Code」的句子保留：

| 位置（`Shared/ControlCommandLine.swift`） | 現在 | 改成 |
|---|---|---|
| `helpText` 開頭 | 「…並等待任務的 claude 停下來。每個任務有自己的 worktree、task/ branch、Workspace 與 claude。」 | 「…並等待任務的 agent 停下來。每個任務有自己的 worktree、task/ branch、Workspace 與 agent（claude 或 codex）。」；「讓 Splex 終端機裡的 claude 開任務」保留 |
| `newSection` | 「內容照原樣交給新任務的 claude」 | 「內容照原樣交給新任務的 agent」 |
| `statusSection` | 「unknown（讀不到 claude 的狀態）、starting（claude 尚未啟動）、exited（claude 已結束）」 | 改成「agent」，exited 的說法對齊 6.3 |
| `waitSection` | 「等到每個任務的 claude 停下來」 | 「等到每個任務的 agent 停下來」 |
| `allowlistSection` | 「新任務會把描述交給一個新的 claude 執行」 | 「新任務會把描述交給一個新的 agent（claude 或 codex）執行」 |

README 的 CLI 段落照同一張表修改。

## 6. 啟動與狀態判斷

### 6.1 啟動指令

`TaskManager.launchCommand` 改成 `static func launchCommand(for agent: TaskAgent) -> String`。每個 agent 寫一條完整的字串，不用樣板代入 `rawValue`：各 agent 是否接受 `--` 加位置參數的 prompt 要逐一實測（第 12 節），之後加 agent 時不能跳過這一步。外層包裝相同（使用者的登入互動 shell、`--` 擋住以 `-` 開頭的描述、結束後回到 shell、開頭不能寫 `exec`）：

| agent | 指令 |
|---|---|
| claude | `"${SHELL:-/bin/zsh}" -lic 'claude -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'`（與現在相同） |
| codex | `"${SHELL:-/bin/zsh}" -lic 'codex -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'` |

描述一樣只經 `SPLEX_TASK_PROMPT` 傳遞。

### 6.2 型別改名與泛化

| 現在 | 改成 | 說明 |
|---|---|---|
| `ClaudePane`（`Workspace/TaskClaudeState.swift`） | `AgentPane`（檔案改名為 `Workspace/AgentPaneStatus.swift`） | 欄位不變（`pane`、`sessionID`） |
| `TaskClaudeState` | `AgentPaneStatus` | case 不變（`none`、`unknown`、`idle`、`busy`、`waiting`）；codex 永遠不會是 `waiting`。不叫 `TaskAgentStatus`，避免和 `Control/TaskAgentState`（`wait` 的判斷器）幾乎同名 |
| `WorkspaceManager.claudePane(in:)` | `agentPane(running: CodingAgent, in:)` | 搜尋順序不變（目前 Tab 的作用中窗格 → 同 Tab 其他窗格 → 其他 Tab），只換比對的 agent |
| `MainWindowController.claudeState(ofWorkspace:)` | `agentPaneStatus(of task: TaskModel)` | 從任務本身拿 agent 種類 |
| `taskClaudeState: (WorkspaceID) -> TaskClaudeState`（Sidebar、內容區） | `taskAgentPaneStatus: (TaskModel) -> AgentPaneStatus` | 同上 |

`TaskAgentState.evaluate` 裡存狀態字串的區域變數 `agent` 改名為 `stateName`，不跟 `task.agentType` 混淆。上述檔案裡把任務的 agent 寫成 claude 的註解一併改成 agent。

### 6.3 `splex task wait`（`TaskAgentState`）

- 判斷規則不變；建構子的 `claudeState: (WorkspaceID) -> TaskClaudeState` 改成 `agentPaneStatus: (TaskModel) -> AgentPaneStatus`（`ControlServiceAssembly` 接 `MainWindowController.agentPaneStatus(of:)`）。
- `reason` 文字：

| 狀態 | claude | codex |
|---|---|---|
| unknown | 讀不到 claude 的狀態，可能在等你確認（例如信任資料夾），請到 Splex 查看（不變） | 讀不到 codex 的狀態（剛啟動、在等你確認，或同一個目錄有多段 codex 對話），請到 Splex 查看 |
| starting | claude 尚未啟動（不變） | codex 尚未啟動 |
| exited | 沒有執行中的 claude，終端機回到 shell（可能沒有安裝、啟動失敗或已結束） | 沒有執行中的 codex，終端機回到 shell（可能沒有安裝、啟動失敗或已結束） |

  exited 的舊文字「claude 已結束」在 agent 根本沒啟動時（例如沒有安裝）不正確，所以兩種 agent 都改。

- codex 的狀態只有 busy、idle、nil。codex 卡在授權畫面時讀到的是 busy，`wait` 會等到逾時；這是決定 1 接受的限制，codex 任務的 `task new` 輸出也不再引導去 `wait`（5.4）。
- 讀不到 codex 狀態時沿用 unknown 的 30 秒寬限。會讀不到的情況比 claude 多，見第 9 節。

### 6.4 重開 App

沿用一般窗格的對話接回（`AgentConversationLocator`）：重開後 codex 任務的終端機以 `codex resume <對話 ID>` 接回原本的對話（對不上唯一一段時開 `codex resume` 的選單），不會再帶任務描述重新啟動。`TaskModel.agentType` 從 `tasks.json` 讀回，所以任務仍是 codex 任務。

### 6.5 codex 主對話在 resume 後的狀態（`CodexActivityReader`）

App 結束時 codex 若正在工作，rollout 最後一個狀態事件停在 `task_started`。重開後以 `codex resume` 接回，主對話的狀態直接取最後一個事件，會一直是 busy，直到使用者在 codex 裡再送一次訊息：任務列顯示「codex 在做…」、貼意見一直被擋下、`wait` 等到逾時，但畫面上 codex 其實閒著。子代理已經有「最後紀錄早於這次程序啟動，就不可能還在這個程序裡跑」的規則（`Workspace/CodexActivityReader.swift:58-64`），主對話沒有（`:32-34`）。

修正：主對話的狀態是 busy、而且最後一個狀態事件早於這次程序啟動時，當成 idle。這也修正了一般窗格（不是任務）裡 resume 的 codex。

**2026-10-27 依實機驗收（11.4 步驟 9）修訂：** codex 0.164 的對話跑在背景的 `codex app-server` daemon 裡，結束 App 時那一輪不會中斷，`codex resume` 接回的可能是仍在進行的一輪，上面的規則會把它誤判成 idle。改成：

- 程序啟動後 rollout 有新的進度事件 → 那一輪仍在 daemon 裡跑，維持 busy。`codex resume` 接回閒置的對話時，啟動當下會寫 `thread_settings_applied`，這一行不算進度。
- 程序啟動後還不到 90 秒（`CodexActivityReader.resumedTurnGrace`）→ 維持 busy。工具呼叫最多等將近一分鐘才寫下一筆，不能先判成 idle。
- 超過 90 秒都沒有進度 → 那一輪已經中斷（例如 daemon 也結束了），當成 idle。

代價：真的中斷時，重開後要等 90 秒才會變成 idle。daemon 也結束時 `codex resume` 會寫哪些事件沒有實測，以測試資料模擬。

**2026-10-28 子代理套用同一條規則：** 上面提到子代理原本的規則（最後紀錄早於程序啟動就算停止）有同樣的空窗：子代理也跑在 daemon 裡，resume 接回時可能仍在進行，Inspector 卡片卻立刻顯示停止。改成和主對話共用 `wasInterruptedBeforeResume`：最後的進度早於程序啟動、而且啟動後超過 90 秒都沒有新進度，才算停止；啟動後有進度或還在寬限期內都算執行中。被中斷（`turn_aborted`）與做完一輪的判斷不變。子代理狀態影響 Inspector 卡片、窗格標題的子代理數，以及有子代理在跑時 Sidebar 不顯示 IDLE（`AgentActivity.isIdle`）；貼意見與 `wait` 只看主對話的狀態（`AgentPaneStatus.resolve`），不受影響。

## 7. 審閱貼上

### 7.1 `ReviewFeedbackDelivery`

- 用 `agentPane(running: task.agentType.codingAgent, in:)` 找窗格：codex 任務只貼進 codex 窗格，不會貼進同一個 Workspace 裡的 claude 窗格，反過來也一樣。
- `Outcome.noClaude` 改名為 `.noAgent`。
- 規則不變：idle 才貼；busy 擋下；waiting 擋下；讀不到狀態時先詢問；只貼上，不送 Return。
- 意見的 prompt 格式（`ReviewFeedbackPrompt`）沒有寫到 claude，不改。
- 貼上用 `ghostty_surface_text`，Ghostty 會走 `completeClipboardPaste`；agent 開了 bracketed paste 時，多行意見會被當成一次貼上，不會在換行處送出。codex 的行為在實機驗收第 6 步確認。

### 7.2 擋下時的訊息（`MainWindowController`）

| 情況 | `reportsWaitingForApproval == true`（claude，不變） | `false`（codex） |
|---|---|---|
| busy | claude 正在工作，等這一輪結束再貼 | codex 正在工作，或在等你授權（Splex 分不出來），先到終端機看一下 |
| 讀不到狀態 | 無法確認 claude 是否閒置，仍要貼上？ | 無法確認 codex 是否閒置，仍要貼上？ |
| 沒有窗格 | 這個任務沒有執行中的 claude | 這個任務沒有執行中的 codex |

依 `reportsWaitingForApproval` 選句子，不比對 `.codex`。其他提到 claude 的文字（「意見會保留，之後再按『貼到 claude』」、「如果 claude 正在等你授權或回覆…」、「意見還沒貼到 claude，合併完成後不會保留」）一律改用任務的 agent 名稱。

## 8. UI

| 位置 | 改動 |
|---|---|
| 建任務表單（`NewTaskSheet`） | 「基底 branch」與「名稱」之間加一列「Agent」下拉選單（claude、codex），每次開表單預設 claude；描述下方的提示改成「描述會成為 {agent} 的第一個 prompt。Return 換行，⌘Return 建立。」。選項改變時觸發和其他欄位相同的 `inputChanged`（重新預覽），提示與驗證訊息才不會一個寫 codex、一個寫 claude。初始焦點維持在「名稱」；Agent 選單跟基底 branch 選單一樣不另外處理 Tab 順序（沒開「完整鍵盤控制」時要用滑鼠選，接受這個限制） |
| `TaskManager` 驗證訊息 | 「請輸入任務描述，它會成為 {agent} 的第一個 prompt。」 |
| 任務列（`TaskBarView`） | `branchLabel` 的字串改成 `task/<slug> ← <基底> · {agent}`，claude 任務也顯示。放在同一個標籤的最後，從中間截斷時 `· codex` 保得住 |
| 任務列下一步（`TaskBarView.nextStep`） | 參數加上任務的 agent。claude 的文字只把「claude」換成 agent 名稱，內容不變。`reportsWaitingForApproval == false` 時：busy 進行中「codex 在做或等授權，等它停下來再審閱」、busy 審閱中「codex 在做或等授權，等它停下來再貼意見」（關鍵詞放前面，下一步是最先被截斷的欄位）；codex 的 unknown 寫「讀不到 codex 的狀態」，不寫「啟動中…」（codex 讀不到狀態的原因不只剛啟動） |
| Sidebar 第二行（`TaskState.title`） | `isClaudeIdle: Bool` 改成 `idleAgent: TaskAgent?`，顯示「{agent} 閒置」 |
| Sidebar 任務列與任務列名稱的 tooltip（`tooltip(addingOriginTo:)`） | 加上「由 {agent} 執行」。CLI 開的任務只出現在 Sidebar，不開 tooltip 就看不出是誰在做 |
| 審閱畫面（`TaskReviewViewController`） | 「貼到 claude」按鈕與 tooltip 依任務顯示「貼到 {agent}」 |
| 選單（`MainMenu`） | 「貼到 claude」改成固定的中性標題「貼上審閱意見」（⌘↩ 不變）。「任務」選單作用在目前選取的 Workspace 的任務，標題跟著狀態變會在停用時顯示不對應的 agent，固定標題不必在 `validateMenuItem` 改字 |
| 合併被擋下的提示 | 「請 {agent} 在任務終端機 rebase 到最新的基底後再合併。」 |
| Quick Access「新任務」按鈕 tooltip | 「建立任務：新的 worktree 與 branch，並在其中啟動 claude 或 codex（⇧⌘N）」 |
| `DESIGN.md` | 任務列截斷順序的說明加上 `· {agent}`；「貼到 claude（⌘↩）」改成審閱畫面的「貼到 {agent}」與選單的「貼上審閱意見」 |

**不改：** 「需要注意」選單、狀態說明視窗、設定視窗裡提到 claude 的文字。它們說的是一般窗格，不是任務。

## 9. 錯誤處理、邊界情況與已知限制

| 情況 | 處理 |
|---|---|
| 沒裝 codex，或登入 shell 的 PATH 找不到 | 不事先檢查。終端機印出 `command not found` 後回到 shell 提示字元，Workspace 是 idle，`wait` 立刻判定 `exited`，`reason` 見 6.3（「可能沒有安裝…」）。不檢查的理由：從 Finder 開啟的 App 的 PATH 與使用者的 shell 不同，要準確就得先跑一次登入 shell，建任務多 1 到 2 秒，而且仍可能誤判 |
| codex 在新 worktree 詢問是否信任資料夾 | 看起來是 unknown，30 秒後 `wait` 返回並附原因。使用者的 codex 設定已把 `/Users/stalicji` 標為 trusted，worktree 在它底下；實機驗收第 3 步確認 |
| 描述以 `-` 開頭 | 靠 `--` 擋下（已驗證，見第 12 節） |
| 任務 Workspace 裡同時有 claude 與 codex 窗格 | 只看任務指定的 agent；另一個 agent 的窗格不影響狀態、`wait` 與貼上 |
| 使用者在 codex 任務的窗格裡結束 codex、改開 claude | 任務仍是 codex 任務；沒有 codex 窗格，狀態是 none，貼上回「這個任務沒有執行中的 codex」 |
| **已知限制：** codex 狀態持續讀不到 | `CodexActivityReader` 只在「同一個目錄只有一個 codex 程序、程序啟動後只有一段對話更新」時才對得上。以下情況會持續是 unknown：在任務的 codex 裡用 `/new`、`/resume`、`/fork` 開了另一段對話；Codex 桌面版或 VS Code 開了同一個 worktree；任何 Splex 窗格（包括其他 Workspace）在這個 worktree 也跑 codex。這時任務列顯示「讀不到 codex 的狀態」，貼上前會先詢問，`wait` 30 秒後返回並附原因。不在這次處理 |
| **已知限制：** 任務 Workspace 有兩個以上的 codex 窗格 | 貼上目標照 `agentPane` 的搜尋順序選（作用中窗格優先），可能不是任務一開始的那個窗格。跟 Agent CLI 列過的「多個 claude」（Y3）相同，不記錄初始窗格 |
| 新版 CLI 對上還沒重開的舊版 App（或反過來） | `unsupported`，提示請重開 Splex（5.3） |
| `arguments.agentType` 缺少或值不認得（繞過 CLI 直接送請求） | 解碼失敗，回 `bad_request` |

## 10. 架構與影響的檔案

相依方向不變：`UI → Workspace`，Workspace 層不 import AppKit；`Shared/` 是 App 與 CLI 共用的純型別。

| 檔案 | 改動 |
|---|---|
| `Shared/TaskAgent.swift`（新） | `TaskAgent`、`reportsWaitingForApproval` |
| `Shared/ControlProtocol.swift` | 版本 2、`cliVersion` 0.2.0、`TaskNewArguments`、`ControlCommand.taskNew(TaskNewArguments)` 的手寫編解碼、`ControlTaskSummary.agentType`（四處） |
| `Shared/ControlCommandLine.swift` | `--agent` 解析與檢查、`--help`（5.5 的表）、key-value 與表格的 `agentType`、codex 任務的 `next`／`note` |
| `Workspace/TaskModel.swift` | `TaskModel.agentType`、extension 裡的 `init(from:)`／`encode(to:)`；`TaskAgent.codingAgent` extension |
| `Workspace/TaskManager.swift` | `Draft.agentType`、`launchCommand(for:)`、驗證訊息 |
| `Workspace/TaskClaudeState.swift` → `Workspace/AgentPaneStatus.swift` | `AgentPane`、`AgentPaneStatus` |
| `Workspace/WorkspaceManager.swift` | `agentPane(running:in:)` |
| `Workspace/ReviewFeedbackDelivery.swift` | 依任務的 agent 找窗格、`.noAgent` |
| `Workspace/CodexActivityReader.swift` | 主對話在 resume 後的狀態（6.5） |
| `Control/TaskAgentState.swift` | `agentPaneStatus` closure、`reason` 文字、`stateName` |
| `Control/ControlCommandHandler.swift` | `NewTaskRequest` 包住 `TaskNewArguments` → `Draft`；摘要填 `agentType`；稽核紀錄加 `agentType` |
| `Control/ControlServiceAssembly.swift` | 接 `agentPaneStatus(of:)` |
| `UI/MainWindowController.swift` | `agentPaneStatus(of:)`、貼上訊息 |
| `UI/NewTaskSheet.swift` | Agent 選單與提示 |
| `UI/TaskBarView.swift` | `branchLabel`、`nextStep`、`TaskState.title`、tooltip |
| `UI/TaskReviewViewController.swift` | 「貼到 {agent}」 |
| `UI/MainMenu.swift` | 「貼上審閱意見」 |
| `UI/WorkspaceSidebarViewController.swift`、`UI/WorkspaceContentViewController.swift` | `taskAgentPaneStatus`、tooltip |
| `README.md` | CLI 段落照 5.5 的表修改、加上 `--agent` |
| `DESIGN.md` | 第 8 節最後一列 |

上列檔案中把任務的 agent 寫成 claude 的註解一併改成 agent。

## 11. 測試

### 11.1 單元測試

| 測試類別 | 案例 |
|---|---|
| `ControlProtocolTests` | 用**固定的 JSON 字面值**解碼 `task.new`（含 `agentType: "codex"`）與 `ControlTaskSummary`（含 `agentType`），不只同型別來回編解碼；`base`／`repo` 為 nil 時仍寫明確 `null`；缺少 `agentType`、值不認得時解碼失敗；`ControlProtocol.version == 2` |
| `ControlCommandLineTests` | `--agent codex` 解析成功；`--agent copilot`、空值回結束碼 2，訊息列出 claude、codex；重複 `--agent` 回通用訊息；key-value 輸出含 `agentType`、表格的 `agentType` 在最後一欄；**codex 任務的 `task new` 文字輸出沒有 `next`，`note` 是 codex 版**，claude 任務照舊；`--help` 的用法列有 `--agent`、範例與 codex 等授權的說明，5.5 表中的句子已改成 agent |
| `ControlServerTests` | 版本 `ControlProtocol.version - 1` 與 `+ 1` 的請求都回 `unsupported`，訊息含「請重開 Splex」；不認得的指令用目前版本送，斷言訊息含「App 不支援指令」 |
| `ControlCommandHandlerTests` | `task.new` 帶 codex 建出 `agentType == .codex` 的任務；`list`、`status` 的 `agentType` 正確；`testTaskNewRecordsAudit` 多斷言 `agentType` |
| `SplexCLIEndToEndTests` | 以 `Contents/Helpers/splex` 實際執行 `task new --agent codex`（參考 `testPromptFromStandardInputReachesServer`），伺服器收到的請求 `agentType` 是 codex：確認新檔進了 CLI target，argv 到 JSON 這段是通的 |
| `TaskRepositoryTests` | 沒有 `agentType` 鍵的舊 `tasks.json` 讀成 claude；codex 任務存檔再讀回仍是 codex；**一筆任務的 `agentType` 是 `"copilot"` 時，所有任務都讀得進來（那一筆當成 claude），檔案沒有被移去備份** |
| `TaskManagerTests` | codex 的 Draft 使用 `launchCommand(for: .codex)`；兩條指令都含 `-- "$SPLEX_TASK_PROMPT"` 與回到 shell 的部分、開頭不是 `exec`；驗證訊息依 agent |
| `TaskAgentStateTests` | 判斷規則跟 agent 無關，只加一個參數化案例：codex 任務的 unknown、starting、exited 三種 `reason` 文字；claude 的 exited 文字改成新版 |
| `CodexActivityReaderTests` | 主對話 rollout 最後是 `task_started`、時間早於程序啟動 → idle；時間晚於程序啟動 → busy（原本行為） |
| `ReviewFeedbackDeliveryTests` | codex 任務只找 codex 窗格，不貼進同 Workspace 的 claude 窗格（反過來也一樣）；`.noAgent` |
| `ReviewFeedbackFlowTests` | codex 忙碌時的訊息是「codex 正在工作，或在等你授權…」，意見保留 |
| `NewTaskSheetTests` | 預設 claude；初始焦點是 `nameField`；選 codex 後提示文字改變並重新預覽；送出的 Draft 帶 codex |
| `TaskBarTests` | `branchLabel` 是 `task/fix-login ← main · claude`／`· codex`；**640pt 時 codex 任務的 `branchLabel` 截斷後仍以 `· codex` 結尾**；`nextStep` 依 `reportsWaitingForApproval` 與 agent 顯示文字；`TaskState.title` 的「{agent} 閒置」；tooltip 含「由 codex 執行」 |
| `TaskReviewViewTests` | 按鈕與 tooltip 依任務顯示「貼到 claude」或「貼到 codex」 |

測試替身用 `FakeTerminalEngine` 的 `codingAgent` 把窗格設成 codex。

### 11.2 回歸

- 全套測試 0 失敗（上次紀錄是 885 個）。
- claude 的判斷規則與流程不變。以下既有測試的預期值依本 spec 修改，其他 claude 案例只跟著改型別與函式名稱：

| 測試 | 原因 |
|---|---|
| `ControlServerTests.testOtherVersionIsUnsupportedBeforeDecodingTheRest`、`testMissingFieldIsBadRequest`、`testUnknownCommandIsUnsupported`；`ControlCommandHandlerTests.testUnsupportedVersion`；`ControlProtocolTests.swift:34`；`ControlCommandLineTests.swift:163`（`splex 0.1.0（協定 1）`）；測試裡其他寫死版本 1 的 JSON | 協定升版。改用 `ControlProtocol.version` 與 `± 1` 組 JSON，不寫死數字。`testUnknownCommandIsUnsupported` 升版後若不改仍會通過，但走的是版本檢查，「不認得的指令」那條路默默失去覆蓋 |
| `ControlCommandLineTests.swift:194`（表頭）、`:224-229`（key-value 前四行） | 新增 `agentType` |
| `ControlCommandLineTests.swift:235-237`（`next`／`note` 一定存在） | 只對 claude 任務成立 |
| `TaskAgentStateTests` 的 exited 案例 | exited 文字改成「沒有執行中的 claude…」 |
| `TaskBarTests.swift:52、249`（`"task/fix-login ← main"`） | 決定 9 |
| `MainMenuShortcutTests.swift:78`、`TaskMenuTests` 以「貼到 claude」找選單項目 | 選單改成「貼上審閱意見」 |

### 11.3 實機驗收（Debug 版）

先備份 Debug 版的資料。驗收用的暫存 git repo 建在 `/Users/stalicji` 底下（codex 設定把它標為 trusted），不放 `/tmp`，否則 codex 會跳出信任詢問，步驟 3、5 會失真。結束後還原資料並以 shasum 比對。這台機器沒有輔助使用權限，標「使用者」的步驟由使用者操作。步驟 2 到 8 會真的跑 codex 與 claude，任務描述用最小的內容（例如「建立 hello.txt，內容是 hi」）。

| # | 步驟 | 確認 | 共用的任務 |
|---|---|---|---|
| 1 | 建置後在 Debug 版的終端機執行 `splex --version`、`splex task new --help` | 協定版本 2；說明有 `--agent`，5.5 表中的句子已改 | |
| 2 | （使用者）在 Debug 版的 claude 裡說「用 splex 把『建立 hello.txt』交給 codex」 | claude 讀 `--help` 後執行 `splex task new --agent codex`；輸出沒有 `next`、`note` 是 codex 版；claude 回報任務 ID 後沒有去 `wait`；Sidebar 多一個任務，任務列顯示 `· codex`，tooltip 有「由 codex 執行」 | 任務 X |
| 3 | 看任務 X 的終端機，記錄從建任務到 Splex 第一次讀到 busy 的秒數 | codex 帶著 prompt 啟動；有沒有出現信任資料夾的詢問；啟動秒數是否接近 unknown 的 30 秒寬限 | X |
| 4 | `splex task wait <X> --timeout 60`；把視窗縮到 640pt 寬 | idle 時返回、`agentType` 是 codex（卡在授權畫面時等到逾時，結束碼 4）；640pt 時任務列仍看得到 `· codex` | X |
| 5 | （使用者）⇧⌘N 先開一個 claude 任務（確認預設值與提示），再選 codex 開一個描述以 `- ` 開頭的任務 | 提示文字、建出來的 agent 正確；codex 收到完整描述，沒有參數錯誤 | 任務 Y（claude）、Z（codex） |
| 6 | （使用者）審閱任務 X、留 2 則意見、按「貼到 codex」 | 多行意見一次出現在 codex 的輸入框，沒有被自動送出 | X |
| 7 | codex 忙碌時按「貼到 codex」 | 被擋下，訊息是「codex 正在工作，或在等你授權…」，意見保留 | X |
| 8 | （使用者）合併任務 X，丟棄任務 Z，並讓任務 Y（claude）走完審閱與合併 | codex 與 claude 任務的流程都與改動前相同 | X、Y、Z |
| 9 | 另開一個 codex 任務，在它忙碌時結束 App 再重開 | 任務仍是 codex（任務列 `· codex`、`agentType` codex）；終端機以 `codex resume` 接回對話、不會再帶描述重新啟動；codex 停在輸入框時狀態是 idle（6.5），可以貼意見 | 任務 W |
| 10 | 重開後不跟 codex 互動，再結束 App、重開一次；兩次都記錄 `~/.codex/state_N.sqlite` 中那段 thread 的 `updated_at_ms` | 第二次重開仍以 `codex resume <ID>` 接回；若變成一般 shell，記錄成第 13 節的待處理問題 | W |

### 11.4 實機驗收結果（2026-10-27，Debug 版 b01c974，codex 0.164.0）

這台機器沒有螢幕與輔助使用權限：步驟 2 由使用者操作；其餘「使用者」步驟改用 lldb 附加 Debug 版，呼叫 App 自己的 action（`newTask:`、`toggleReview:`、`pasteReviewFeedback:`、`mergeSelectedTask:`、`discardSelectedTask:`），以 field editor 與 `GhosttySurfaceView` 的 `insertText:`、`keyDown:` 輸入，並用 `cacheDisplayInRect:` 截圖檢查畫面。CLI 用發派者 claude 程序環境裡的 `SPLEX_*` 執行。驗收用的 repo 是 `/Users/stalicji/splex-codex-accept`。

| # | 結果 | 觀察 |
|---|---|---|
| 1 | 通過 | `splex 0.2.0（協定 2）`；`--help` 有 `--agent`，5.5 表中的句子都已改 |
| 2 | 通過 | claude 執行 `splex task new --agent codex`；輸出沒有 `next`、`note` 是 codex 版；claude 沒有 `wait`；任務列 `· codex`、tooltip「由 codex 執行」 |
| 3 | 通過 | 建任務後 1 秒啟動 `codex -- <描述>`，2.8 秒後 `task_started`，沒有信任詢問，離 30 秒寬限很遠。codex 套用使用者的 superpowers 流程，第一輪先停下來問確認 |
| 4 | 通過 | `wait --timeout 60` 立刻返回（結束碼 0、`agentType` codex、idle）；640pt 時任務列是 `task/create-he…← main · codex` |
| 5 | 通過 | 表單預設 claude、提示寫 claude；選 codex 後提示改成 codex；描述空白時驗證訊息寫 claude；`- ` 開頭的描述原樣成為 codex 的第一則訊息，沒有參數錯誤 |
| 6 | 通過 | 2 則意見（其中一則兩行）一次出現在 codex 輸入框，沒有送出（rollout 沒有新事件）；貼上後自動回到終端機 |
| 7 | 通過 | codex 執行 `sleep 40` 時被擋下：「codex 正在工作，或在等你授權（Splex 分不出來），先到終端機看一下」／「意見會保留，之後再按「貼到 codex」。」，意見數不變。codex 一輪只要 5–13 秒時來不及在忙碌中按貼上，要給它長時間的工作才測得到 |
| 8 | 通過 | 合併 X 時先問「1 則意見還沒貼」，detail「意見還沒貼到 codex，合併完成後不會保留。」；X、Y 合併成 commit，Z 丟棄，branch 與 worktree 都清掉。Y 的審閱按鈕是「貼到 claude」 |
| 9 | **部分不符**（5a210e0 重跑通過） | 任務仍是 codex、以 `codex resume <ID>` 接回、沒有重新帶描述。但 6.5 的判斷在這個環境不成立，見下方；6.5 修訂後重跑的結果也在下方 |
| 10 | 通過 | 第二次重開仍以 `codex resume 01a17938-…` 接回、idle。`updated_at_ms`：第一次結束後 1793035309566、重開後 1793035339800；第二次結束前後都是 1793035431301、重開後 1793035482432 |

**步驟 9 的發現（已依 6.5 修訂處理）：** codex 0.164 的 TUI 透過背景的 `codex app-server` daemon 執行對話。Splex 結束時 TUI 被終止，但那一輪還在 daemon 裡跑完（`sleep 120` 從 17:21:49 跑到 17:23:51，App 在 17:21:54 結束）。重開後 `codex resume` 接回的是仍在進行的一輪，畫面顯示 Working 與「tab to queue message」；Splex 卻依 6.5「busy 且最後狀態事件早於程序啟動」判成 idle，意見在 codex 忙碌時被貼進輸入框（沒有送出），`wait` 也會回報 idle。6.5 假設「App 結束時那一輪跟著停」在這個環境不成立。已依 6.5 的修訂處理（程序啟動後有進度或未滿 90 秒都維持 busy）。查 rollout 得知：`codex resume` 接回閒置的對話時，啟動當下會寫 `thread_settings_applied`；接回進行中的一輪時，啟動當下不寫任何事件，之後才陸續出現那一輪的進度。

**步驟 9 重跑（2026-10-27，Debug 版 5a210e0，codex 0.164.0）：** 以 `splex task new --agent codex` 建任務 resume-w3，請 codex 執行 `sleep 180`（codex 拆成數次 `sleep 60`／`sleep 30`，每次工具呼叫回來才寫事件）。22:48:52 以 `terminate:` 結束 App，sleep 仍在 daemon 裡跑；22:49:04 重開，22:49:10 `codex resume 01a17dd3-…` 接回，之後每 5 秒以 `splex task status` 讀狀態：

| 時間 | Splex 的 `agent` | rollout | 判讀 |
|---|---|---|---|
| 22:49:12 | unknown | 最後狀態事件是 22:46:25 的 `task_started`，啟動後還沒有新事件 | 程序剛啟動，threads 表還沒更新，對不上對話，落在 unknown 的寬限內，與一般啟動相同 |
| 22:49:18–22:50:53 | running（busy） | 22:49:16、22:49:50、22:50:23、22:50:53 陸續寫入進度 | 啟動後有進度，維持 busy；22:50:40 已超過 90 秒寬限，22:50:42、22:50:47 仍是 busy（靠進度事件，不是寬限期） |
| 22:50:58 起 | idle | 22:50:55 `task_complete` | 那一輪結束後才轉成 idle，worktree 裡出現 `w3.txt` |

結論：修訂後的 6.5 在 codex 0.164 的 daemon 環境成立，接回仍在進行的一輪時維持 busy。貼意見與 `wait` 用的是同一個狀態，所以忙碌中會被擋下、不會提早回報 idle（這次沒有實際按貼上）。重開後進度事件之間最長隔約 33 秒，在 90 秒寬限內。這次沒有實測「daemon 也結束」時超過寬限轉成 idle 的路徑，維持以測試資料模擬（6.5）。

其他觀察：`codex resume` 接回時，被中斷前貼在輸入框、尚未送出的文字不會保留。把視窗縮到 640pt 再放大後，審閱畫面的檔案清單一度佔滿寬度、diff 區很窄，重新進審閱後恢復（與本功能無關，未追查）。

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
- **貼上不會被送出**：依賴 codex 開啟 bracketed paste。實機驗收第 6 步確認；若 codex 會在換行處送出，要改成貼上前把換行轉成 codex 輸入框接受的換行方式，或 codex 任務暫不支援多行意見。
- **codex 等授權看不到**：讀到的是 busy；`wait` 等到逾時，貼上被擋下並提示「或在等你授權」。Sidebar 是否顯示 WAIT 取決於 codex 自己送的終端機通知。
- **codex 啟動較慢（推測）**：codex 要送出第一則訊息才寫進狀態資料庫，使用者的設定有多個 MCP server 與 plugin，初始化可能接近 30 秒的 unknown 寬限，`wait` 會提早返回。這次不改寬限，實機驗收第 3 步量測；codex 任務的 `task new` 輸出已不引導去 `wait`，影響較小。
- **第二次重開可能接不回對話（推測）**：codex 若 `resume` 後不更新 thread 的 `updated_at_ms`，重開後對不上對話，而 `prepareForTermination` 與標題變更時的 `updateAgentConversation` 會把已知的對話覆寫成 nil，再重開一次就變成一般 shell。這是一般窗格共用的接回邏輯，實機驗收第 10 步確認後另外處理。
- **降版**：裝回不認得 `agentType` 欄位的舊版 Splex 時，舊版會忽略它，codex 任務被當成 claude 任務（找不到 claude 窗格，不能貼意見）。舊版只要存一次檔，`agentType` 欄位就會被丟掉，之後再升回新版，這些 codex 任務也會永久變成 claude 任務。不處理。
- **codex 版本差異**：驗證只涵蓋 0.164.0；之後 codex 若改變位置參數或 `--` 的處理，啟動會失敗並在終端機顯示錯誤。
- **daemon 在一輪中途死掉（已知限制，2026-10-28 決定不處理）**：rollout 不會留下 `task_complete` 或 `turn_aborted`，只讀 rollout 看不出 daemon 已經不在，子代理會一直是執行中、主對話會一直是 busy。這跟 resume 無關，一般執行中也一樣；6.5 的 90 秒寬限只處理「resume 後完全沒有進度」的情況，resume 後寫過一筆進度就不再適用。不採用「安靜太久就算停止」：codex 的紀錄沒有等授權事件，模型長時間生成也可能很久不寫，會把仍在跑的一輪誤判成停止，套在主對話上會讓忙碌中的 codex 被貼進意見。影響：子代理留在 Inspector 卡片與窗格標題的子代理數、Sidebar 不顯示 IDLE；主對話擋下貼意見、`wait` 等到逾時。codex TUI 是否會跟著 daemon 結束（結束的話 Splex 不再讀這個窗格的狀態，問題就不會出現）沒有實測。可靠的做法是向 daemon 查詢執行中的一輪，但那是 codex 的內部介面，留待之後評估。

## 14. 審查裁決（2026-10-24 兩隊對抗審查）

A 隊（安全與穩健，A1–A11、交叉質詢新增 X1）與 B 隊（精簡與可用，B1–B15、交叉質詢新增 Y1–Y2）各自審查 67e09e3 的版本後交叉質詢，雙方都沒有「反對」對方的項目，分歧只在做法輕重。採用的修正已寫進上面各節；以下記錄裁決，標「使用者可改」的是改動了先前討論過的內容。

| 項目 | 裁決 |
|---|---|
| codex 任務的 `task new` 輸出仍叫 claude 去 `wait`（B1、A5，critical） | 採用：`reportsWaitingForApproval == false` 時不印 `next`，`note` 改成 codex 版（5.4） |
| 重開後主對話卡在 busy（A1，critical） | 採用 B 隊的範圍：主對話也套用「早於程序啟動」的規則（6.5）並加測試；「第二次重開覆寫成 nil」是推測且屬於一般窗格，列入第 13 節，驗收第 10 步確認。**使用者可改**：這會動到原本說不用改的 `CodexActivityReader`，也影響一般窗格的 codex |
| `--help` 寫死 claude（B2、A5） | 採用 A 隊的修正：只改「任務的執行者」的句子，「發派者」的句子保留；不採「全文只能在幾處出現 claude」的測試（5.5） |
| 既有測試必改與失去覆蓋（A2、B5） | 採用：11.2 列出必改清單，版本測試改用 `ControlProtocol.version ± 1`，修正 `testUnknownCommandIsUnsupported` |
| `TaskNewArguments` 的編解碼（A3、B6、X1） | 採用：不宣告 Codable、沿用手寫編解碼；`agentType` 必填、缺少回 `bad_request`；`base`／`repo` 照舊明確 `null`；用固定 JSON 字面值與 CLI 端對端測試（5.2、11.1） |
| 不認得的 agent 值讓整份 `tasks.json` 被移走（A4） | 採用 B 隊的做法：不認得就當成 claude，只影響那一筆；不採「保留原字串加不能貼的狀態」。第 13 節補上舊版存檔後永久變成 claude |
| 讀不到 codex 狀態的情況比 spec 多（A6） | 採用 B 隊的範圍：只改文字（任務列不寫「啟動中」、`reason` 不只講信任資料夾），第 9 節列為已知限制；不記初始 PaneID、不新增選窗格的流程 |
| 沒裝 codex 的描述與文字不對（A7） | 採用：第 9 節改成立即 `exited`；exited 文字改成「沒有執行中的 {agent}…（可能沒有安裝…）」；starting 不加新的半句，claude 原文不變 |
| `TaskModel.agent` 的宣告陷阱（A8、B7） | 採用：`var agentType: TaskAgent = .claude`，`init(from:)` 放 extension，29 個呼叫點不必改 |
| 表格欄位位置（A9、B15） | 採用 A 隊：`agentType` 放 `list`／`wait` 表格最後一欄；B 隊在交叉質詢中撤回「放在 state 之前」 |
| 稽核與 handler 內部型別（A10、B6） | 採用：`NewTaskRequest` 包住 `TaskNewArguments`；稽核紀錄加 `agentType`，在既有測試多斷言一個欄位 |
| unknown 寬限 30 秒（A11） | 不改寬限，列入第 13 節，驗收第 3 步量測 |
| `TaskAgent` 與 `CodingAgent` 重複（B3） | 採用雙方同意的選項 (b)：保留 `TaskAgent`、拿掉 `displayName`、直接用 `rawValue`；不把 `CodingAgent` 搬進 `Shared/`（會讓 copilot 任務合法，也會把偵測邏輯編進 CLI） |
| 命名混亂（B4） | 採用：種類在請求、`Draft`、`TaskModel`、`tasks.json`、輸出一律叫 `agentType`；`TaskClaudeState` 改名為 `AgentPaneStatus`，不叫 `TaskAgentStatus`；區域變數改成 `stateName`。**使用者可改**：第 1 段原本只把輸出命名為 `agentType`，請求鍵原本是 `agent` |
| 任務列 agent 名稱的位置與截斷（B8） | 採用：`· {agent}` 放在 `branchLabel` 字串最後；codex 的忙碌句縮短、關鍵詞前置；加 640pt 測試；DESIGN.md 列入影響檔案 |
| 選單標題（B9） | 採用：固定的「貼上審閱意見」，審閱畫面的按鈕才顯示「貼到 {agent}」。**使用者可改**：第 3 段原本是選單也依任務變標題 |
| 表單鍵盤操作（B10） | 採用，並採 A 隊補充：換 agent 時重新預覽；初始焦點維持「名稱」，不處理 Tab 順序 |
| 重複 `--agent` 的訊息（B11） | 採用：沿用通用訊息 |
| 測試計畫（B12） | 採用：`TaskAgentStateTests` 只留參數化案例；補 codex `task new` 輸出、`--help`、CLI 端對端、`CodexActivityReaderTests`。採 A 隊的更正：版本要測 `- 1` 與 `+ 1` 兩個方向 |
| 「codex 看不到等授權」分散 4 處（B13） | 採用 `reportsWaitingForApproval` 屬性；不採「啟動指令用同一個樣板代入 rawValue」，每個 agent 寫一條實測過的字串（A 隊的修正，6.1） |
| 實機驗收步驟（B14） | 採用：原步驟 4 併入步驟 5、原步驟 12 併入步驟 5 與 8、刪掉原步驟 11（版本機制已由 Agent CLI 驗過，單元測試涵蓋）；採 A 隊的修正：重開拆成步驟 9、10，步驟 3 量測啟動秒數。共 10 步，標出共用的任務 |
| 影響檔案與註解（B15） | 採用：DESIGN.md 與註解列入第 10 節 |
| CLI 任務在 Sidebar 看不出 agent（Y1） | 採用：tooltip 加上「由 {agent} 執行」 |
| 驗收 repo 的位置（Y2） | 採用：建在 `/Users/stalicji` 底下 |
