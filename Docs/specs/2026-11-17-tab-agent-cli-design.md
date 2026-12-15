# Tab Agent CLI（`splex tab` 指令）設計

日期：2026-11-17
狀態：2026-11-17 經兩隊對抗審查修訂（裁決見第 12 節），2026-11-18 完成；2026-12-11 加上 `tab close`（4.8）

## 1. 目的

Agent CLI（`Docs/specs/2026-10-23-agent-cli-design.md`）讓 Splex 終端機裡的 claude 能用 `splex task new` 開任務：每個任務有自己的 worktree、`task/` branch、Workspace 與 agent。這份設計補上另一種分工方式：**在同一個 Workspace、同一個目錄再開一個 Tab，讓另一個 claude 或 codex 帶著描述啟動**。這種方式不開 worktree、不開 branch，發起者之後一樣能查狀態、等它停下來。

`task new` 完全保留，兩種方式並存：要隔離（各改各的、之後審閱合併）用 `task new`；要在同一份檔案上分頭做事（例如一個寫程式、一個寫測試，或讓另一個 agent 檢查目前的改動）用 `tab new`。

**成功標準**

- 在 Splex 的 claude 裡執行 `splex tab new --name review --prompt-file - <<'EOF' … EOF`，同一個 Workspace 多出一個 Tab，裡面的 claude 收到描述開始工作；使用者正在看的 Tab 與 Workspace 不切換。
- 發起者在背景執行 `splex tab wait <ID>`，等子 agent 停下來（閒置、在等使用者、已結束）才返回，並印出最後的狀態與它在第幾個 Tab。
- 在任務 Workspace 裡開 Tab agent，`splex task status` 的 `agent` 與 Sidebar 讀到的仍是任務自己的 agent，不會讀成 Tab agent。
- 有 Tab agent 在改某個任務的 worktree 時，那個任務的檢查結果會被標成過期、不會自動開始檢查，合併 sheet 會警告。
- 結束 Splex 再重開後，`splex tab status <ID>` 仍查得到（窗格還在時）。
- 由 CLI 開、窗格還在的 Tab agent 最多 5 個；第 6 個被拒絕，訊息列出目前每個 Tab agent 在哪個 Workspace 的第幾個 Tab。

## 2. 範圍

**包含**

- `splex tab new`、`splex tab list`、`splex tab status`、`splex tab wait` 四個指令與各自的 `--help`；`splex --help` 加上 tab 的說明。
- 協定新增 `tab.new`、`tab.list`、`tab.status`、`tab.wait` 四種請求與對應回應；CLI 改成依送出的指令解碼與輸出。
- `TabAgentModel` 紀錄（以 `LossyArray` 存進 `workspaces.json`）、紀錄與窗格的對帳清除。
- `TaskAgentState` 改名為 `AgentStopState`，同時評估任務與 Tab agent；`TaskWaitCoordinator` 改成泛型的 `AgentWaitCoordinator`。
- `WorkspaceManager.agentPane(running:in:)` 排除 Tab agent 的窗格；任務判斷「啟動指令還在跑」時也排除 Tab agent 的窗格。
- 背景開 Tab（不改選取的 Tab、不切換 Workspace）；Splex 在描述後面附上一段固定的說明。
- 任務與 Tab agent 的 ID 互相誤用時拒絕（`task.*` 收到 Tab agent ID、`tab.*` 收到任務 ID）。
- 任務 worktree 的保護（6.7）：檢查過期、暫緩自動檢查、任務列與合併 sheet 的提示、`task status`／`wait` 的 `reason` 提示。
- README 的 CLI 用法補上 `tab`。

**不包含**

- 在 Tab 上顯示 `--name`（Tab 標題照終端機標題）；Tab 自訂名稱另案處理。
- 分割窗格（`--split`）、指定工作目錄（`--dir`）、跑任意指令（`--command`）。
- 送文字或按鍵到已存在的窗格、讀取終端機畫面內容；回傳子 agent 的回覆內容（例如 `lastAnswer`）。結果由描述指定的結果檔交回（4.7）。
- 用同一個 `wait` 混等任務 ID 與 Tab agent ID（需要時開兩個 wait 在背景跑）。
- 改變 `task wait` 的「停下來」規則：worktree 裡還有 Tab agent 在跑時，任務照樣依自己的 agent 判斷停下來，只在 `reason` 提示（第 12 節 Ruling 3）。

## 3. 已拍板的決定

| # | 決定 | 理由 |
|---|---|---|
| 1 | 保留 `task new`，另加 `tab new`，兩者並存 | 使用者確認：隔離與不隔離的分工都要有 |
| 2 | Tab 的用途是開另一個 agent（claude／codex）並帶描述，不跑任意指令 | 使用者選擇 |
| 3 | 發起者要能查狀態與等待 | 使用者選擇；分頭做事後要匯整 |
| 4 | 背景開，不切換 Tab 與 Workspace | 使用者選擇；和 `task new` 一致，不打斷使用者正在看的對話 |
| 5 | 做法 A：Tab agent 有自己的紀錄與 ID，以 PaneID 追蹤，指令與 `task` 對稱 | 使用者選擇；不動已驗收的 `task` 介面，拖動窗格不影響 ID |
| 6 | 名稱不顯示在 Tab 上 | 使用者確認；Tab 自訂名稱還沒做。改以「第幾個 Tab」與描述後的說明段落讓人辨認（Ruling 10、13） |
| 7 | 上限 5 個，和任務分開算；窗格還在就算；巢狀共用名額 | 使用者確認；agent 結束後名額也不會自動釋出，避免無限開新的 |
| 8 | 同一個目錄已經有 codex 在跑時，拒絕再開 codex Tab agent | 使用者確認；codex 狀態只在同目錄剛好一個程序時讀得到，否則 `wait` 30 秒後會誤回 |
| 9 | 新 Tab 的終端機一啟動就失敗時回滾（關掉 Tab、不留紀錄） | 使用者確認；避免死紀錄佔名額 |

## 4. 指令與協定

### 4.1 指令

| 指令 | 參數 | 成功時輸出 |
|---|---|---|
| `splex tab new --name <名稱> (--prompt <文字> \| --prompt-file <路徑\|->) [--agent claude\|codex]` | 描述規則與 `task new` 相同：`--prompt` 與 `--prompt-file` 擇一，只有 `--prompt-file -` 讀 stdin；`--agent` 預設 `claude` | Tab agent 的 ID、名稱、工作目錄、所在 Workspace 與第幾個 Tab，以及 `next`（`wait` 指令）與 `note` |
| `splex tab list` | | 每個 Tab agent 一列 |
| `splex tab status <ID>` | 一個 Tab agent ID（完整 UUID） | 一個 Tab agent 的詳細狀態（不印 `next`／`note`） |
| `splex tab wait <ID>… [--timeout <秒>]` | 1～32 個 ID（重複的去掉）；`--timeout` 預設 1800，範圍 0–86400，0 表示立刻檢查一次 | 每個 Tab agent 最後的狀態 |
| `splex tab close <ID>` | 一個 Tab agent ID（完整 UUID） | `closed`（ID）、`name`、`workspace`（4.8） |

所有指令都接受 `--json`。`tab new` 不接受 `--base`、`--repo`；`tab` 的其他子指令不接受任何選項（`wait` 的 `--timeout` 除外），規則和 `task` 的解析相同。

**名稱與描述**：規則和 `task new` 相同（名稱去掉前後空白後 1–100 個字元、不含 Unicode Cc 控制字元；描述 UTF-8 最多 64 KiB）。CLI 先在本機檢查（結束碼 2），App 再檢查一次。名稱不變成 branch，所以 `tab new` 的錯誤訊息與說明**不**建議用英文名稱（4.4 的參數化字串）。

### 4.2 預設值與檢查

- **開在哪**：請求者（token 對應的終端機）目前所在的 Workspace。請求者在任務 Workspace 裡時，就開在那個任務 Workspace。
- **工作目錄**：CLI 送來的 `cwd`（執行 `splex` 時的目錄）。App 確認它存在而且是資料夾，否則回 `bad_request`。不限制必須在 Workspace 目錄底下（有 Bash 的 claude 本來就能 `cd` 到任何地方）。紀錄存 `WorkspaceManager.canonicalPath(cwd)`。
- **新增位置**：附加在 Workspace 的 Tab 列最後，單一窗格。不改 `selectedTabID`，也不改 `selectedWorkspaceID`；只有 Workspace 沒有選取中的 Tab 時才選取它（防呆）。
- **啟動指令**：沿用 `TaskManager.launchCommand(for:)`，描述經環境變數 `SPLEX_TASK_PROMPT` 傳給 agent，不經 shell 跳脫；agent 結束後留在原目錄的登入 shell。只套用在這個窗格的第一次啟動（`SessionLaunch`），不寫進 `SessionMetadata`。
- **描述後的說明段落**：傳給 agent 的文字是「發起者的描述」＋空一行＋固定段落（`TabAgentBrief.launchPrompt(description:name:)`，比照 `TaskBrief.launchPrompt` 接在描述後面）：

  > （Splex）你是 Tab agent「<名稱>」，由同一個目錄裡的另一個 agent 開啟；這個目錄可能同時有其他 agent 在改檔案。描述另有指示時以描述為準。

  這段只陳述事實，不加硬性規則；分工與 commit 規則由發起者寫進描述（4.7）。名稱因此出現在子 Tab 的第一則訊息，人也比較好認。64 KiB 上限只算發起者的描述。
- **codex 同目錄檢查**（只在 `--agent codex` 時）：下面任一成立就回 `invalid_draft`：
  1. 有活著、前景是 codex 的窗格（`liveSession(_:)?.codingAgent == .codex`），其前景程序（`foregroundProcessID`）以 `AgentConversationLocator.inspect(pid:)` 讀到的工作目錄，經 `canonicalPath` 後和這次的工作目錄相同。這是 `tab.new` 當下的同步系統呼叫，和 `AgentMonitor.agentSessions` 同一套來源，不必等下一輪、也不必另存狀態。
  2. 已有 codex 的 Tab agent 紀錄，工作目錄相同，而且它的窗格前景仍是 codex 或還在啟動（`AgentPaneStatus` 不是 `.none`，或窗格狀態是 `.running`）。剛開、codex 還沒成為前景的也擋得到。

### 4.3 agent 狀態與「停下來」

`status` 與 `wait` 回報的 `agent` 由 `AgentStopState`（原 `TaskAgentState`）計算，名稱、條件與時間規則和任務完全相同（Agent CLI spec 4.3），差別只在輸入從哪裡來：

| 輸入 | 任務 | Tab agent |
|---|---|---|
| agent 窗格 | `agentPane(running:in:)` 在任務 Workspace 裡找（排除 Tab agent 窗格） | `WorkspaceManager.agentPane(ofTabAgent:)`：紀錄的 PaneID 目前對應的 Session，活著而且前景程式是同種 agent 才算有 |
| 窗格狀態 | `AgentPaneStatus.resolve(pane:activity:)`（`MainWindowController` 提供 activity） | 同左 |
| 「啟動指令還在跑」 | 任務 Workspace **排除 Tab agent 窗格後**的合併狀態是 `.running` | 那個窗格的 `status(of:in:)` 是 `.running` |
| 已結束 | `TaskModel.state != .working` | 一律 false（窗格關掉時紀錄就被清掉，改列入 `gone`） |

| `agent` | 算停下來？ |
|---|---|
| `running` | 否 |
| `idle` | 是，但「這次 App 執行期間看過它是 running 或 waiting」或「建立時間與最後一次看到 `starting` 兩者較晚者已超過 30 秒」才算（2026-11-18 實機驗收修正：原本只從建立算 15 秒，登入 shell 初始化花了 10～24 秒，claude 出現後、送出描述前寫出的 idle 被當成做完；任務同一條規則） |
| `waiting` | 是 |
| `unknown` | 持續 30 秒才算 |
| `starting` | 這次 App 執行期間持續 60 秒才算 |
| `exited` | 是 |

**Tab agent 的 `starting` 說明文字**：窗格前景不是該 agent、但有程式在跑時，可能是剛啟動，也可能是使用者結束 agent 後改跑別的程式（`npm run dev`、vim）。Tab agent 的 `reason` 寫「前景不是 <agent>（還在啟動，或已改跑別的程式）」，60 秒後算停下來。任務的文字不變。

Session 重啟（例如使用者在窗格裡重新啟動終端機）會換新的 `SessionID`，但 PaneID 不變，所以紀錄繼續追得到。

### 4.4 輸出與結束碼

格式規則（tab 分隔、一行一個 `key<TAB>value`、欄位跳脫、`--json`）和 `task` 相同。CLI 依送出的指令決定輸出（`render(_:for:json:)`）。

`tab new` 與 `tab status` 的欄位依序為 `id`、`name`、`agentType`、`workingDirectory`、`workspace`、`tab`、`agent`、`reason`、`openedBy`、`createdAt`；只有 `tab new` 再加 `next`、`note`。`tab` 是查詢當下的 Tab 編號（1 起算，和 Inspector 卡片的「Tab N」、⌃N 捷徑同一套編號），之後關 Tab 或拖動 Tab 都會改變。

- claude：`next` 是 `splex tab wait <ID> --timeout 540`；`note` 依序是：
  1. 「新 Tab 和你在同一個目錄、沒有隔離；要隔離請用 splex task new。」
  2. ~~「它的回覆只顯示在它自己的 Tab，CLI 讀不到；需要結果時，請在描述裡指定 repo 外的結果檔（例如 $TMPDIR 底下），wait 返回後再讀。」~~
     2026-12-14 改成「它停下來時，wait 與 status 的輸出會附上它最後的回覆…（超過 4000 字截斷，結果很長時仍請指定結果檔）」，claude 與 codex 同一句。
  3. 背景執行 `wait` 的提醒（與 `task` 相同的內容，把「任務」換成「Tab agent」）。
  4. 「回報時請告訴使用者是 <Workspace> 的第 <N> 個 Tab；驗收完、不會再要它修改時，請執行 splex tab close <ID> 關掉它，才會釋出名額。」
- codex：~~沒有 `next`；`note` 是上面 1、2、4，加上「codex 在等授權時 Splex 看不出來，wait 可能等到逾時；需要時用 splex tab status <ID> 查詢。」~~
  **2026-12-14 改**（使用者決定：Claude 開給 codex 的 Tab 做完要自動回報）：`next` 和 claude 一樣是 `splex tab wait <ID> --timeout 540`；`note` 依序是 1、「codex 停下來時，wait 與 status 的輸出會附上它最後的回覆…（超過 4000 字截斷，結果很長時仍請指定結果檔）」、3、4，加上「codex 在等授權時 Splex 看不出來，wait 可能等到逾時（結束碼 4）；需要時用 splex tab status <ID> 查詢。」背景執行的 `wait` 一結束，Claude Code 就會叫醒開 Tab 的 agent，回覆隨輸出一起回來。

```
$ splex tab new --name write-tests --prompt-file - <<'EOF'
幫 LoginViewModel 補單元測試；只改 Tests/ 底下的檔案，不要 commit。
完成後把摘要寫到 $TMPDIR/write-tests.md
EOF
id	8B0E3C4A-1F2D-4E5B-9A6C-7D8E9F0A1B2C
name	write-tests
agentType	claude
workingDirectory	/Users/me/Projects/app
workspace	app
tab	3
agent	starting
reason	前景不是 claude（還在啟動，或已改跑別的程式）
openedBy	app
createdAt	2026-11-17T10:00:00Z
next	splex tab wait 8B0E3C4A-1F2D-4E5B-9A6C-7D8E9F0A1B2C --timeout 540
note	新 Tab 和你在同一個目錄、沒有隔離；要隔離請用 splex task new。…

$ splex tab list
id	name	agent	reason	workspace	tab	openedBy	agentType
8B0E3C4A-1F2D-4E5B-9A6C-7D8E9F0A1B2C	write-tests	running		app	3	app	claude
```

`tab wait` 的文字輸出和 `tab list` 同欄位；已不在的 ID 另起一列 `gone<TAB><ID><TAB>已不在（窗格已關閉，或 ID 有誤；用 splex tab list 查）`。結束碼和 `task` 相同：0 成功（含全部 `gone`）、1 Splex 拒絕、2 參數錯誤、3 連不到 Splex、4 `wait` 逾時。

**`--full-access`（2026-12-15 新增）**：`tab new --agent codex --full-access` 讓 codex 以 `--dangerously-bypass-approvals-and-sandbox` 啟動，給「Claude 監督、Codex 實作」工作流在任務 worktree 開的退回重做 Tab 用；規則與 `task new` 相同，見 Agent CLI spec 第 14 節。任務 worktree 裡還有 Tab agent 時，`splex task discard` 會拒絕，要先 `tab close`。

**最後的回覆（2026-12-14 新增）**：codex 閒置（`agent` 是 `idle`）且最近一輪做完時，`tab status` 與 `tab wait` 在原本的輸出後面空一行，逐一附上「`--- <名稱>（<ID>）最後的回覆 ---`」、回覆原文（保留換行）、「`--- 回覆結束 ---`」；`tab list` 不附。回覆取自 codex 紀錄 `task_complete` 的 `last_agent_message`（`CodexRollout.lastReply`），新的一輪開始或被中斷就清掉，所以不會拿上一輪的回覆。超過 4000 字截斷並註明（`AgentSummaries.maxReplyLength`）。同日 claude 的 Tab agent 也附上：取自主對話 transcript **最後一筆 `user`（工具結果或新的提問）之後所有 assistant 的文字區塊**，區塊之間空一行（Claude Code 每個內容區塊各寫一行；工具呼叫前的過程文字遇到工具結果就清掉，新的提問送出後就沒有）。兩種 agent 都只在 `agent` 是 `idle` 時附上（`AgentMonitor.lastReply(ofTabAgent:)`）。

**依 `task`／`tab` 參數化的字串**（`Shared/ControlCommandLine.swift` 與 `Control/ControlCommandHandler.swift` 現在寫死 task 的部分）：`usage()` 的「用法見 splex task <指令> --help」、`--name` 錯誤訊息的「建議用英文」（tab 不加）、`newTaskNote` 開頭的「審閱與合併由使用者在 Splex 操作」（tab 不用）、`userActionAdvice` 的「任務」、逾時訊息「每個任務當下的狀態」、handler 的「任務 ID 必須是完整的 UUID」與「task.wait 需要 1–32 個任務 ID」、`gone` 的說明文字。

### 4.5 傳輸格式

- 請求：`command` 為 `tab.new`、`tab.list`、`tab.status`、`tab.wait`、`tab.close`。`arguments`：
  - `tab.new`：`{"name":"…","prompt":"…","agentType":"claude"}`（`agentType` 必填，缺少或不認得時整個請求解碼失敗，和 `task.new` 相同）
  - `tab.list`：`{}`
  - `tab.status`、`tab.close`：`{"id":"…"}`
  - `tab.wait`：`{"ids":["…"],"timeout":1800}`
- Tab agent 的 JSON（`agent`、`reason`、`openedBy`、`tabNumber` 沒有值時明確寫 `null`；`createdAt` 精確到秒）：

  ```json
  {"id":"…","name":"write-tests","agentType":"claude","workingDirectory":"/…",
   "workspaceName":"app","tabNumber":3,"agent":"running","reason":null,
   "openedBy":{"workspaceName":"app"},"createdAt":"2026-11-17T10:00:00Z"}
  ```

  `workspaceName`／`tabNumber` 是窗格**目前**的位置（窗格被拖走會跟著變）；`openedBy.workspaceName` 是開啟當下請求者的 Workspace 名稱（不變）。
- `tab.new` 的結果是 `{"tab":{…},"next":"…"|null,"note":"…"}`，`--json` 時 claude 也拿得到 `note`。`tab.status` 的結果是單一 Tab agent 物件；`tab.list` 是 `{"tabs":[…]}`；`tab.wait` 是 `{"tabs":[…],"gone":["<ID>"],"timedOut":false}`；Tab agent 物件在有回覆時多一個 `lastReply`（字串，沒有時不寫出這個鍵，舊版 CLI 會忽略）；`tab.close` 是 `{"id":"…","name":"…","workspaceName":"…"}`。
- **回應一律依送出的指令解碼**：`ControlClient` 以 `ControlResponse.decode(_:for:)` 依指令種類選擇解碼方式。現有 `ControlResponse.init(from:)` 靠猜鍵名決定種類（`Shared/ControlProtocol.swift:296-313`），遇到 tab 回應會解錯，所以移除，只留一條解碼路徑；測試輔助（例如 `ControlSocketTestSupport`）跟著改用 `decode(_:for:)`。既有 `task` 回應的 JSON 不變。
- **版本**：既有請求與回應的 JSON 都沒有變，`ControlProtocol.version` 維持 2；`cliVersion` 升到 `0.3.0`。新版 CLI 對舊版 App 送 `tab.*`，舊版 App 回 `unsupported`（現有機制），訊息附雙方協定版本與「請重開 Splex」。

### 4.6 錯誤碼

沿用既有錯誤碼；`tab close`（4.8）另外新增 `forbidden` 與 `agent_not_stopped`：

| code | 情況 |
|---|---|
| `bad_request` | JSON 錯誤、ID 不是 UUID、`ids` 超過 32 個、工作目錄不存在或不是資料夾；**ID 種類用錯**：`tab.status`／`tab.wait` 收到任務 ID →「<ID> 是任務 ID，請用 splex task status／wait」；`task.status`／`task.wait` 收到 Tab agent ID →「<ID> 是 Tab agent ID，請用 splex tab status／wait」。`wait` 只要有一個 ID 用錯就整個拒絕，訊息列出全部用錯的 ID |
| `unsupported` | 舊版 App 不認得 `tab.*`（現有機制） |
| `unauthorized` | token 查不到或終端機已不在（現有機制） |
| `too_large` | 描述超過 64 KiB |
| `limit_reached` | 已有 5 個由 CLI 開、窗格還在的 Tab agent。訊息：「已有 5 個由 CLI 開啟的 Tab agent：」後面每個一行「<name>：<workspace> 第 <N> 個 Tab（<agent>）」，最後一行「請先用 splex tab close <ID> 關掉你開的、已經用完的 Tab，其他的請使用者關掉後再開」 |
| `invalid_draft` | 名稱不合規則；codex 同目錄（4.2）：「這個目錄已經有 codex 在跑（<路徑>），Splex 分不出同一個目錄裡兩個 codex 的狀態；請改用 splex task new（另開 worktree）或 --agent claude。」 |
| `forbidden` | `tab.close` 的 Tab agent 不是發出請求的終端機開的 |
| `agent_not_stopped` | `tab.close` 的 agent 還在工作、在等使用者、讀不到狀態，或終端機裡還有別的程式；訊息附目前狀態與原因 |
| `not_found` | `tab.status`／`tab.close` 的 ID 不存在（含窗格已關閉），訊息附「用 splex tab list 查」 |
| `internal` | 新 Tab 的終端機啟動失敗（訊息帶 `failureReason`，已回滾）；請求者的 Workspace 已不存在；其他未預期的錯誤 |

ID 種類檢查對 `task.*` 是新增的拒絕，但只影響「拿 Tab agent ID 問 task」這種過去不存在的情況，既有用法不受影響。

### 4.7 `--help` 必須說明的事

- `tab new` 開的 agent 和發起者在**同一個目錄**、沒有隔離；要隔離請用 `task new`。描述裡應該寫清楚：
  - 分工：哪些檔案歸誰改。
  - 建議由發起者統一 commit；子 agent 不要 commit、`git stash`、`checkout`、`reset`、全專案格式化，以免吃進或弄掉對方的改動。
  - 會 build 或跑測試時，避免兩邊同時跑（會搶 DerivedData 等鎖）。
  - 需要結果時，指定 repo 外的結果檔（例如 `$TMPDIR/<名稱>.md`），不要放在 repo 裡，以免被 `git add -A` 一起 commit。
- 子 agent 的回覆只顯示在它的 Tab，CLI 讀不到。
- `wait` 的背景執行與前景 `--timeout` 寫法、`waiting`／`unknown`／`starting` 時要告訴使用者原因，和 `task wait` 的說明相同；回報時說出「<Workspace> 第 N 個 Tab」。
- 關掉 Tab agent 才會釋出名額；驗收完、不會再要它修改時，由開它的 agent 執行 `splex tab close <ID>`，使用者也可以在畫面上關。
- 在任務的 worktree 裡開 Tab agent 時，任務的檢查會等它停下來才自動跑；合併前請確認它已經做完。
- 任務 ID 與 Tab agent ID 不能混用。
- 建議只把 `Bash(splex tab list:*)`、`Bash(splex tab status:*)`、`Bash(splex tab wait:*)`、`Bash(splex tab close:*)` 加進允許清單；`tab new` 保留詢問，因為它會把描述交給一個新的 agent 執行。
- `splex --help` 的開頭改成同時說明任務與 Tab agent 兩種分工，並各附一行「什麼時候用哪一種」。

### 4.8 關閉 Tab agent（2026-12-11 新增）

`splex tab close <ID>` 讓開 Tab 的 agent 驗收完自己關，不必每次請使用者動手。原本的設計把關閉留給使用者，沒有記錄理由。**不做**「agent 停下來就自動關」：停下來不等於做完，可能在等使用者，也可能馬上要下一輪修正，只有派工的 agent 知道驗收過了沒。

規則（`TabAgentCloser`）：

1. **只能關自己開的**：請求者窗格的 PaneID 要等於紀錄的 `origin.paneID`，否則回 `forbidden`。看 PaneID 而不是 Workspace，所以同一個 Workspace 的別的 agent、Tab agent 自己都關不了；Session 重啟或 App 重開後 PaneID 不變，仍然關得了。
2. **agent 要確定停下來**，否則回 `agent_not_stopped`，沒有強制關閉的選項。關閉會直接結束窗格裡的程式，所以比 `wait` 的「停下來」嚴格：

   | `agent` | 可以關？ |
   |---|---|
   | `idle` | 可以；剛啟動的 30 秒寬限內（4.3）不行，描述可能還沒送出 |
   | `exited` | 終端機停在提示字元、PTY 上沒有別的程序（例如 `npm run dev &`）才可以。要另外檢查，是因為響鈴或通知會讓終端機狀態變成 WAIT／FAIL，`AgentStopState` 就看不出前景還有程式在跑 |
   | `running`、`waiting`、`unknown`、`starting` | 不行 |

3. **只關 agent 那一格**（`WorkspaceManager.closePane`）：Tab 裡有使用者另外分割的窗格時 Tab 留著，沒有時 Tab 一併關閉。

處理順序：檢查 ID → 讓 `AgentMonitor` 重讀一次（不用上一輪的狀態，以免關掉剛開始工作的 agent）→ 重新找一次紀錄（重讀期間使用者可能已經關掉）→ 檢查規則並關閉。最後一步整段沒有 `await`。

稽核：找得到 Tab agent 的 `tab.close`（成功或被拒）記一行 `tab.close requester=<SessionID> opener=<Workspace 名稱> peer=<pid> name=<名稱> agentType=<…> pane=<PaneID> outcome=<…>`。

實機驗收（2026-12-11，Debug 版複製成 `dev.splex.Splex.acceptance`）：別的終端機開的、還有背景工作的、前景是別的程式的、剛啟動的 claude、工作中的 codex 都被拒；停下來的 claude、codex 與回到 shell 的 Tab 都能關，程序沒有殘留；滿 5 個時關掉一個後 `tab list` 少一筆、可以再開；App 重開後還原的 Tab agent 也關得了。

## 5. 身分、安全與上限

**威脅模型**沿用 Agent CLI spec 第 5 節：防的是 Splex 以外的程序不小心呼叫，以及事後查得到是誰開的。有 Bash 的 claude 本來就能直接跑 `claude -p`，`tab new` 不會讓它多出能力；多出的是「使用者看得到的新 Tab」與「同目錄同時被兩個 agent 修改」，由 4.7 的說明、描述後的說明段落與允許清單建議處理。

- **授權**：沿用 token 與 `ControlCommandHandler.authorize`，五個 `tab.*` 指令都需要 token。新 Tab 的終端機和其他終端機一樣在 `startSession` 拿到自己的 token，所以 Tab agent 也能再開 Tab agent 或任務。
- **上限**：`tabAgents` 裡的紀錄數（窗格還在才有紀錄，見 6.6）。滿 5 個時拒絕；手動開的 Tab 沒有紀錄，不算。`tab.new` 從檢查到新增紀錄之間沒有 `await`，整段在 MainActor 上一次做完，不會有別的請求插進來，不需要另外排隊。實作不得在這段加入 `await`（例如等 `refreshAgents`），否則要改成排隊。
- **稽核**：每次通過授權的 `tab.new`（成功或被拒）以 `Logger`（category `Control`）記一行：`tab.new requester=<SessionID> opener=<Workspace 名稱> peer=<pid> name=<名稱> agentType=<…> pane=<PaneID 或 -> outcome=<…> prompt=<private>`。`ControlAuditEntry` 加 `kind`（task／tab）與選填的 `paneID`，`branch` 本來就是選填；`LoggerControlAuditLog` 依 `kind` 決定前綴。
- **環境變數**：不新增。`SPLEX_TASK_PROMPT` 已在「繼承來的 `SPLEX_*`」清除清單裡（`App/InheritedSessionEnvironment.swift`）。

## 6. 架構

### 6.1 新增與改名的單元

| 單元 | 位置 | 職責 |
|---|---|---|
| `TabAgentID`、`TabAgentModel` | `Workspace/TabAgentModel.swift` | `id`、`paneID`、`name`、`agentType`、`workingDirectory`（已標準化）、`origin: TaskOrigin`、`createdAt`。不存描述。`agentType` 解不出來時整筆丟棄（由 `LossyArray` 處理） |
| `TabAgentBrief` | `Workspace/TabAgentBrief.swift` | 純函式 `launchPrompt(description:name:)`，組出 4.2 的描述＋說明段落 |
| `TabAgentCloser` | `Control/TabAgentCloser.swift`（`@MainActor`） | `tab.close` 的商業規則（4.8），對外只有 `close(_ tab: TabAgentModel, by requesterPane: PaneID)` |
| `TabAgentLauncher` | `Control/TabAgentLauncher.swift`（`@MainActor`） | `tab.new` 的商業規則，對外只有 `launch(_ request: TabAgentRequest, by origin: TaskOrigin) throws -> TabAgentModel`：上限、codex 同目錄檢查、呼叫 `WorkspaceManager.openBackgroundTab`、新增紀錄 |
| `AgentStopState`（由 `TaskAgentState` 改名） | `Control/AgentStopState.swift` | 原本的時間規則抽成 private 方法；對外 `evaluate(_ task: TaskModel)` 與 `evaluate(_ tab: TabAgentModel)` 兩個 overload；三份記憶（看過忙碌、unknown 起算、starting 起算）改以 private 的 `enum Key { case task(TaskID), tab(TabAgentID) }` 為鍵。建構時多注入兩個 closure：Tab 的 `AgentPaneStatus`、依 PaneID 取得的窗格狀態 |
| `AgentWaitCoordinator<Key, Summary>`（由 `TaskWaitCoordinator` 泛型化） | `Control/AgentWaitCoordinator.swift` | 只注入一個 `poll: (Key) -> (summary: Summary, hasStopped: Bool)?`（同一次評估同時產生摘要與是否停下，`nil` 表示已不在），回傳 `WaitOutcome<Summary>`（`summaries`、`gone`、`timedOut`）；由 handler 轉成 `ControlWaitResult` 或 `ControlTabWaitResult`。任務與 Tab 各一個實例 |
| `ControlTabAgentSummary`、`ControlTabCreated`、`ControlTabWaitResult`、`TabNewArguments` | `Shared/ControlProtocol.swift` | 4.5 的 JSON |

### 6.2 既有程式的改動

| 檔案 | 改動 |
|---|---|
| `Workspace/WorkspaceModels.swift` | `WorkspaceDocument` 加 `tabAgents: LossyArray<TabAgentModel>?`（舊文件沒有這個欄位時解碼成 nil；壞掉的紀錄只丟該筆。不改 schema 版本） |
| `Workspace/WorkspaceManager.swift` | ① `addTab` 加「是否選取」參數；② `openBackgroundTab(in:workingDirectory:launch:) -> Result<AgentPane, TabLaunchFailure>`：內部背景 `addTab`、檢查 `sessions.isLive`、失敗就在內部移除該 Tab，整個操作只 `commit` 一次；③ 讀寫 `tabAgents`、`agentPane(ofTabAgent:)`、依 PaneID 找目前的 Workspace 與 Tab 編號；④ `commit` 與 `normalizedForLaunch` 的對帳（6.6）；⑤ `agentPane(running:in:)` 跳過 Tab agent 窗格；⑥ 給任務評估用的「排除 Tab agent 窗格後」的 Workspace 合併狀態；⑦ `tabAgents(under path:)`：工作目錄等於 `path` 或在其底下（都以 `canonicalPath` 比對）的紀錄，給 6.7 用 |
| `UI/MainWindowController.swift` | 提供 Tab 的 `AgentPaneStatus`（`agentPane(ofTabAgent:)` 加上 `agentMonitor` 的 activity 交給 `resolve`）；6.7 的任務列與合併 sheet 提示所需的查詢 |
| `Control/ControlCommandHandler.swift` | 分派 `tab.*`；`tab.new` 先驗證名稱、描述、工作目錄，再交給 `TabAgentLauncher`；`list`／`status` 組摘要；ID 種類檢查；`startWait` 依指令種類交給對應的 coordinator；`cancelWait` 對兩個 coordinator 都呼叫 `cancel`（不存在的 ID 是 no-op）；任務摘要的 `reason` 加 6.7 的提示；稽核 |
| `Control/ControlServer.swift` | 目前只對 `.taskWait` 走「登記等待＋斷線偵測」的路徑（第 238 行），改成 `.taskWait` 與 `.tabWait` 都走 |
| `Control/ControlServiceAssembly.swift` | 建立 `AgentStopState`（任務的 `workspaceStatus` 換成排除 Tab agent 窗格的版本）、兩個 `AgentWaitCoordinator`、`TabAgentLauncher`；`afterStatusRefresh` 改成兩個 coordinator 都 `check` |
| `Workspace/TaskCheckCoordinator.swift` | 6.7 的檢查過期與暫緩自動檢查 |
| `UI/TaskBarView.swift`、`UI/TaskMergeSheet.swift` | 6.7 的提示文字 |
| `Shared/ControlProtocol.swift` | 新指令與回應；`decode(_:for:)`；移除猜鍵名的 `init(from:)`；`cliVersion` |
| `Shared/ControlCommandLine.swift` | 解析 `tab` 子指令；`render(_:for:json:)`；4.4 的參數化字串與說明文字 |
| `Tools/SplexCLI/Main.swift`、`Shared/ControlClient.swift` | 依送出的指令解碼與輸出 |

### 6.3 `tab.new` 的資料流

1. CLI 在本機檢查參數（名稱、描述、選項），送出 `tab.new`。
2. `ControlServer` 收到後交給 `ControlCommandHandler.handle`；`authorize` 找出請求者的 SessionID、Workspace、PaneID。
3. handler 驗證名稱、描述大小、`cwd` 是資料夾（失敗即回錯並記稽核）。
4. `TabAgentLauncher.launch`：
   1. `tabAgents` 已有 5 筆 → `limit_reached`。
   2. `agentType == .codex` 時做 4.2 的同目錄檢查 → `invalid_draft`。
   3. 呼叫 `openBackgroundTab`：工作目錄為 `cwd`，`SessionLaunch(command: launchCommand(for:), environment: [SPLEX_TASK_PROMPT: TabAgentBrief.launchPrompt(…)])`。失敗 → `internal`（帶 `failureReason`），Tab 已在內部移除，不新增紀錄。
   4. 新增 `TabAgentModel`（`origin` 是請求者的 Workspace、PaneID、Workspace 名稱），`commit` 存檔。
5. handler 用 `AgentStopState` 算出目前的 `agent`（通常是 `starting`），回傳 `{"tab":…,"next":…,"note":…}`，記稽核。

### 6.4 `list`／`status`

- `list`：依 `createdAt` 排序，逐一組摘要（每次呼叫都重新評估，`tabNumber` 依當下位置計算）。
- `status`：ID 不是 UUID → `bad_request`；是任務 ID → `bad_request`（4.6）；找不到紀錄，或紀錄的窗格已不存在（對帳之前的瞬間）→ `not_found`。

### 6.5 `tab.wait`

和 `task.wait` 相同：檢查 ID（格式、數量、種類），先讓 `AgentMonitor` 立刻讀一次（`refreshAgents`），再交給 Tab 的 `AgentWaitCoordinator` 登記；每輪狀態刷新（`afterStatusRefresh`）兩個 coordinator 都檢查；全部停下來、逾時或斷線取消時回應一次。找不到的 ID 列入 `gone`；全部 `gone` 也是成功、結束碼 0。

### 6.6 紀錄清除（對帳）

- `WorkspaceManager.commit` 一開始、在 `autosaver?.scheduleSave(document)` **之前**，移除 PaneID 已不在任何 Workspace 的紀錄，讓存檔的複本已經是清過的。所有版面變動（關窗格、關 Tab、刪 Workspace、終端機要求關閉、丟棄或合併任務刪掉任務 Workspace、拖曳搬移）最後都經過 `commit`。
- 拖曳搬移（`transfer`、`move`）是同一個函式裡「拿出、放入」再 `commit` 一次，搬移中的窗格不會被誤刪。
- App 啟動時 `WorkspaceManager.init` 不經過 `commit`，所以在 `normalizedForLaunch` 裡也對帳一次，清掉上次執行留下的孤兒紀錄。
- 對帳只看「窗格在不在」，不看 agent 有沒有在跑：agent 結束、回到 shell 的窗格仍保留紀錄並佔名額（決定 #7）。

### 6.7 任務 worktree 的保護

Tab agent 不在任務的 worktree 裡時，這一節完全不影響任務。「在 worktree 裡」的判斷是 `tabAgents(under: task.worktreePath)`：看 Tab agent 紀錄的**工作目錄**，不看它在哪個 Workspace（被拖進任務 Workspace 的無關 Tab agent 不算；從主 Workspace `cd` 到 worktree 再開的算）。

| 地方 | 規則 |
|---|---|
| 任務檢查（`TaskCheckCoordinator`） | worktree 裡的 Tab agent 開始一輪工作時，和任務 agent 一樣記進 `lastTurnSeenAt`，已完成的檢查結果標成過期。自動檢查只在「任務 agent 不在忙，而且 worktree 裡沒有忙碌（`AgentPaneStatus.busy`）的 Tab agent」時開始；任務 agent 回答完成時若還有 Tab agent 在忙就先不跑，等最後一個停下來的回答完成訊號再判斷一次 |
| `task status`／`task wait` | `agent` 仍是任務自己的 agent，「停下來」規則不變。worktree 裡還有前景是 agent 的 Tab agent（`AgentPaneStatus` 不是 `.none`）時，`reason` 加上「這個 worktree 還有 N 個 Tab agent：<Workspace> 第 N 個 Tab（<agent>）…」，原本有 reason 時以「；」接在後面 |
| 任務列（`TaskBarView`） | 同上條件時不顯示「可以審閱」：其中有忙碌（`AgentPaneStatus.busy`）的 Tab agent 時，下一步提示改成「Tab agent 還在這個 worktree 工作」；都沒有在忙時改成「worktree 還有 Tab agent 開著」（2026-11-18 使用者決定） |
| 合併 sheet（`TaskMergeSheet`） | 同上條件時加一行警告：「這個 worktree 還有 N 個 Tab agent 開著；合併後 worktree 會被刪除，它們還沒存到合併內容裡的改動會遺失。」前面加 `exclamationmark.triangle.fill` 圖示，文字與圖示用警示色（系統橘，對視窗背景不足 4.5:1 時調深；2026-11-18 使用者決定）。不阻擋合併 |

這幾處共用 `WorkspaceManager.tabAgents(under:)` 與 Tab 的 `AgentPaneStatus`，不需要 Control 層的時間規則。

## 7. 錯誤處理與邊界情況

| 情況 | 處理 |
|---|---|
| 請求者的 Workspace 在 `tab.new` 處理中消失 | 實際上不會發生（整段沒有 `await`）；防呆回 `internal`「找不到請求者所在的 Workspace」 |
| CLI 在 `tab.new` 送出後被中斷 | App 照樣完成；`--help` 提醒先 `splex tab list` 確認再重開 |
| 使用者把 Tab agent 窗格拖到別的 Workspace | 紀錄保留，`workspaceName`／`tabNumber` 回報新位置；狀態照樣讀得到 |
| Tab agent 窗格被拖進任務 Workspace | 仍是 Tab agent（`agentPane` 排除它）。只有工作目錄在任務 worktree 底下時才觸發 6.7 |
| 使用者在 Tab agent 窗格裡結束 agent、改跑別的程式 | `agent` 回報 `starting`，`reason` 為「前景不是 <agent>（還在啟動，或已改跑別的程式）」，60 秒後算停下來，`wait` 返回；紀錄留到窗格關閉 |
| 使用者在 Tab agent 窗格裡結束 agent、回到 shell | `exited`，`wait` 立刻返回 |
| 使用者在 Tab agent 窗格裡又手動啟動同種 agent | 前景程式又是同種 agent，狀態照常讀（視為同一個 Tab agent） |
| Session 重啟（PaneID 不變、SessionID 換新） | 紀錄照常追蹤 |
| App 重開 | 紀錄從 `workspaces.json` 讀回（先在 `normalizedForLaunch` 對帳）；窗格照現有規則還原並接回 AI 對話；「看過 running」的記憶清空，`idle` 因建立已超過 30 秒立即算停下來（重開後若先看到 `starting`，從最後一次看到 `starting` 起再等 30 秒） |
| 窗格已關、紀錄已清 | `status` → `not_found`；`wait` → `gone` |
| 拿任務 ID 問 `tab`，或拿 Tab agent ID 問 `task` | `bad_request`，提示改用另一組指令 |
| 同一個目錄兩個 claude | 狀態以 pid 對應，互不干擾；改同一批檔案的衝突由描述分工處理（4.7） |
| codex Tab agent 已開、使用者又在同目錄手動開 codex | 兩者都可能變 `unknown`，`wait` 30 秒後返回並回報原因（已知限制） |
| 舊版 App | `unsupported`，提示重開 Splex |

## 8. 測試策略

新程式先寫測試（TDD），依現有測試的寫法注入假的依賴與時鐘；啟動失敗用 `FakeTerminalEngine.failNextSession`。

| 範圍 | 測試重點 |
|---|---|
| `ControlCommandLineTests` | `tab new/list/status/wait` 的解析；`--name` 必填；`--prompt`／`--prompt-file` 擇一；`tab new` 拒絕 `--base`／`--repo`；`--agent` 預設與錯誤值；`--timeout` 範圍；`splex tab <子指令> --help` 主題；`render(_:for:json:)`：`tab new` 印 `next`／`note`（依 agent 種類）、`tab status` 不印；`tab` 欄位；參數化字串（`usage`、名稱建議、逾時訊息）在 tab 版沒有 task 字樣 |
| `ControlProtocolTests` | 四種請求、四種新結果的編碼解碼來回一致；`decode(_:for:)` 依指令選擇；既有 `task` 回應的 JSON 逐字不變；不認得的 `tab` 指令回 `unsupportedCommand` |
| `TabAgentBriefTests` | 說明段落接在描述後、帶名稱 |
| `TabAgentLauncherTests` | 上限第 6 個被拒、訊息含 Workspace 與 Tab 編號、關掉一個後可再開、手動 Tab 不算、巢狀算在內；codex 同目錄兩種來源都擋得到（注入假的程序檢查）、已回到 shell 的不擋、claude 不檢查；啟動失敗不留紀錄、名額沒被佔 |
| `ControlCommandHandlerTests` | `tab.*` 分派；名稱、描述、工作目錄的錯誤碼；ID 種類雙向拒絕（`wait` 混一個就整個拒絕）；稽核欄位；`status` 的 `not_found`；`startWait` 依指令分到對應 coordinator；`cancelWait` 讓 Tab 的 coordinator 收到取消；任務 `reason` 的 6.7 提示 |
| `TabAgentCloserTests` | 只能關自己開的（別的終端機、Tab agent 自己都不行）；`idle`／`exited` 能關，其他狀態、剛啟動的 `idle`、終端機裡還有別的程式都拒絕；使用者分割的窗格留著 |
| `AgentStopStateTests`（由 `TaskAgentStateTests` 改名延伸） | 既有任務情境全部通過；Tab 的 `starting`／`exited` 依窗格狀態分辨、Tab 的 `starting` reason 文字；任務與 Tab 的記憶互不影響；任務的「啟動指令還在跑」不受 Tab agent 窗格影響（Tab agent RUN 時任務是 `exited`；Tab agent WAIT 時任務仍是 `starting`） |
| `AgentWaitCoordinatorTests`（由 `TaskWaitCoordinatorTests` 延伸） | 既有等待情境全部通過；Tab 的 `gone`、逾時、取消、全部 `gone` 回成功 |
| `WorkspaceManagerTests` | 背景 `openBackgroundTab` 不改選取、只 commit 一次、啟動失敗時 Tab 被移除；Session 重啟換 SessionID 後 `agentPane(ofTabAgent:)` 仍找得到；關窗格、關 Tab、刪 Workspace 後紀錄被清，而且存檔複本已清；`normalizedForLaunch` 清孤兒紀錄；拖到別的 Workspace 紀錄保留、位置更新；舊文件沒有 `tabAgents` 能解碼；一筆壞紀錄只丟該筆、其他 Workspace 完好；`agentPane(running:in:)` 跳過 Tab agent 窗格；`tabAgents(under:)` 的路徑規則（相同、子目錄、symlink、只是名稱前綴相同的兄弟目錄不算） |
| `TaskCheckCoordinatorTests` | worktree 裡的 Tab agent 開始工作 → 結果標成過期；任務 agent 回答完成但 Tab agent 在忙 → 不自動檢查；Tab agent 最後回答完成 → 自動檢查開始；不在 worktree 的 Tab agent 不影響 |
| `ControlServerTests` | `tab.wait` 走登記與斷線偵測路徑（FakeHandler 收到 `cancelWait`） |
| 全套 | `xcodebuild test`：XCTest 與 Swift Testing 0 失敗 |

## 9. 實機驗收（Debug 版）

依 `splex-ui-verification` 記憶的做法（離屏截圖、Debug CLI 帶 `SPLEX_SOCKET`）。描述一律用不需要工具的短句（例如「只回答 OK」），避免子 agent 先要授權、或一次開很多個真的做事。

1. 在 Debug 版 Splex 的 claude 裡用 heredoc 跑 `splex tab new`（描述：「只回答 OK」）→ 驗證：同一個 Workspace 多一個 Tab、畫面沒切換、新 Tab 的第一則訊息含描述與說明段落、`tab` 編號正確
2. 背景執行 `splex tab wait <ID>` → 驗證：子 claude 回答後返回，`agent` 為 `idle`，結束碼 0
3. `tab new` 一個需要工具的描述（例如「列出目前目錄的檔案」，權限設定為會詢問時）→ 驗證：`wait` 返回 `waiting`，`reason` 為等授權
4. 連開到第 6 個 → 驗證：回 `limit_reached`，訊息列出 5 個的 Workspace 與 Tab 編號；關掉一個 Tab 後可以再開
5. `splex tab wait <任務 ID>`、`splex task status <Tab agent ID>` → 驗證：都回 `bad_request` 並提示另一組指令
6. 在任務 Workspace 的 claude 裡開 Tab agent（工作目錄是 worktree）→ 驗證：`splex task status <任務 ID>` 的 `agent` 是任務自己的 claude、`reason` 有 Tab agent 提示；任務列不顯示「可以審閱」；合併 sheet 出現警告；在任務 Workspace 貼審閱意見仍貼到任務自己的 claude
7. 第 6 步的 Tab agent 工作中時，原有的檢查結果標成過期；它停下來後自動檢查才開始（專案有開自動檢查時）
8. 把 Tab agent 窗格拖到別的 Workspace → 驗證：`tab status` 的 `workspace`／`tab` 改成新位置，狀態照常
9. 結束並重開 App → 驗證：`tab status <ID>` 仍查得到；關掉那個 Tab 後回 `not_found`
10. 開一個 codex Tab agent → 驗證：開啟成功、`status` 正常；同一個目錄再開第二個 codex → 回 `invalid_draft`
11. `splex task new`、`task list/status/wait` 照舊可用（回歸）

### 9.1 實機驗收結果（2026-11-18，Debug 版 3dc6184＋1800639，claude 2.1.326、codex 0.164.0）

驗收版複製成 `Splex 驗收.app`（bundle id `dev.splex.Splex.acceptance`，資料與 socket 和 Debug／正式版分開），以 `env -i` 乾淨環境啟動（從 claude 裡用 `open` 啟動會繼承 `CLAUDECODE`、`CLAUDE_CODE_SESSION_ID` 等變數），啟動後隱藏並設成透明。呼叫者的 token 由 Workspace 的啟動指令寫出；任務 claude 的 token 從它的程序環境讀取。驗收資料結束後以 shasum 還原。

| # | 結果 |
|---|---|
| 1 | 通過：heredoc（`--prompt-file -`）開在主控第 2 個 Tab；主控仍選第 1 個 Tab、前景 App 不變；子 claude 第一則訊息是描述加說明段落，回答「OK」 |
| 2 | 第一次不符 → 已修（1800639）：wait 在 claude 還沒收到描述前就以 idle 返回（見 D1）。修正後重驗：建立 03:15:30、claude 03:16:18 才收到描述、03:16:29 回答，wait 03:16:36 返回 `idle`、結束碼 0 |
| 3 | 通過（修正後重驗）：寫檔描述在權限模式 `default` 的 repo 裡，wait 返回 `waiting`、`reason`「等你授權」，檔案沒有建立 |
| 4 | 通過：第 6 個回 `limit_reached`，列出 5 個的 Workspace 與 Tab 編號；關掉一個後可再開，編號重排；任務 Workspace 裡開也共用同一個上限 |
| 5 | 通過：`task status <Tab agent ID>`、`tab wait <任務 ID>`、`tab status <任務 ID>` 都回 `bad_request` 並提示另一組指令；混一個 ID 也整個拒絕 |
| 6 | 通過：任務 claude 在 worktree 開 Tab agent 後，`task status` 的 `agent` 仍是任務自己的 claude，`reason` 列出 worktree 裡的 Tab agent；任務列在 Tab agent 忙碌時是「Tab agent 還在這個 worktree 工作」、閒置時是「worktree 還有 Tab agent 開著」；合併 sheet 出現警示色＋圖示的警告，取消後主 repo 還原。「貼審閱意見仍貼到任務 claude」未在實機操作，由單元測試與 `task status` 的 `agent`（同一個 `agentPane(running:)` 判斷）佐證 |
| 7 | 通過：worktree 的 Tab agent 開始工作時，檢查結果標成「（過期）」；它 11:26:57 回答完成後，11:27 自動檢查開始並通過 |
| 8 | 部分：用 lldb 呼叫 Swift 的 `transfer(_:to:)` 卡住，改在 App 結束時把 Tab 寫進另一個 Workspace 的存檔後重開；`tab status` 的 `workspace`／`tab` 跟著窗格變成「其他」第 2 個 Tab，`openedBy` 不變。拖曳當下 shell 不中斷沿用拖曳分割功能既有的驗收 |
| 9 | 通過：正常結束再重開後 `tab status` 仍查得到；關掉那個 Tab 後回 `not_found`（另外 App 被強制結束兩次，重開後紀錄也都在） |
| 10 | 通過：codex Tab agent 開啟成功，`status` 從 running 變 idle；第一個還在啟動時，同目錄第二個就回 `invalid_draft`。這台機器負載高，codex 從開啟到開始工作約 4 分半，前 30 秒後 wait 依 unknown 規則返回並提示到 Splex 查看 |
| 11 | 通過：`task new/list/status/wait` 照舊；`task list`／`status` 的 `reason` 帶 Tab agent 提示 |

**D1（已修，1800639）**：`idle` 的寬限只從建立時間算 15 秒，但登入 shell（`zsh -lic`）初始化在這台機器上要 10～48 秒，claude 出現後、送出描述前會先寫出 idle，於是 `tab wait`／`task wait` 在 agent 還沒開始工作前就返回。改成從「建立時間」與「最後一次看到 `starting`」兩者較晚者起算，並放寬為 30 秒（4.3 表格已更新）。

## 10. 風險、已知限制與待驗證事項

- **同目錄同時修改**：沒有鎖或隔離，兩個 agent 可能改到同一個檔案、同時 build、或一邊 commit 吃進另一邊的改動；靠描述分工、說明段落與 `--help` 提醒，需要隔離時用 `task new`。
- **結果交回**：CLI 不回傳子 agent 的回覆；要靠描述指定的結果檔。發起者忘了指定時，只能請使用者到那個 Tab 看。
- **codex 狀態**：只擋得到 Splex 看得到的 codex。Splex 以外的終端機、背景或 tmux 裡的 codex 擋不到；codex 中途結束後那一輪可能還在 app-server daemon 裡寫（`CodexActivityReader.swift:66-67`），之後同目錄新開的 codex 可能讀成 `unknown`。
- **名額不會因 agent 結束而釋出**：要開它的 agent 執行 `tab close`，或使用者關 Tab；`limit_reached` 與 `note` 會說明。
- **Tab 編號會變**：`tab` 是查詢當下的值，關 Tab 或拖動後會變，輸出一定附 Workspace 名稱。
- **發起者在背景等待時是閒置的**：發起的 claude 用背景 `wait` 等 Tab agent 時，Splex 看到的是它閒置（現有 `task wait` 巢狀時也一樣）；6.7 已讓任務檢查等 worktree 裡的 Tab agent，但其他依閒置判斷的提示仍可能提早出現。待確認：Claude Code 有背景 Bash 時 `sessions/<pid>.json` 寫的是 idle 還是 busy。
- **合併仍可能遺失 Tab agent 的改動**：合併 sheet 只警告、不阻擋；`git worktree remove --force`（`Workspace/TaskGit.swift:136`）會刪掉 worktree。
- **重構風險**：`AgentStopState`／`AgentWaitCoordinator` 動到已驗收的任務等待邏輯；以既有測試原樣通過與實機驗收第 11 步保護。
- **已結案的待驗證**：背景 Tab 的終端機會真的啟動（`GhosttyTerminalSession.init` 一建立就 `ghostty_surface_new`，`task new` 的背景 Workspace 已是同一條路徑）；`sessions.isLive` 只在 `sessions.start` 拋錯時為 false，回滾只涵蓋 surface 建立失敗，之後才失敗的照一般結束處理。

## 11. 文件

- README 的 CLI 用法加 `splex tab` 一節與「任務還是 Tab」的選擇說明。
- Agent CLI spec 不改，只在本 spec 引用。

## 12. 審查裁決（2026-11-17 兩隊對抗審查）

A 隊（正確性與穩健，A1–A11）與 B 隊（精簡與可用性，B1–B14）各自查證後交叉質詢。採用的修正已寫進上面各節；以下記錄裁決與不採用的部分。

| # | 項目 | 裁決 |
|---|---|---|
| 1 | 任務的「啟動指令還在跑」被 Tab agent 窗格影響（A1、B7，major） | 採用：任務評估改用排除 Tab agent 窗格後的 Workspace 合併狀態（4.3、6.2） |
| 2 | `tabAgents` 沒用 `LossyArray`，一筆壞紀錄會讓整份 `workspaces.json` 被當成損毀（A2、B5，major） | 採用：`LossyArray<TabAgentModel>?`，壞紀錄整筆丟棄 |
| 3 | worktree 裡的 Tab agent 對任務的「做完了」訊號不可見，可能合併到寫一半的檔案（A3、B4，major） | 採用 B 的做法加上 A 的判斷依據：以 Tab agent 的**工作目錄**是否在 worktree 底下判斷（不看 Workspace）；檢查過期、暫緩自動檢查、任務列與合併 sheet 提示、task `reason` 提示（6.7）。**不採用**「task 的 `hasStopped` 維持 false」：會讓 `task status` 顯示 idle 但 `task wait` 不返回、codex 卡授權時一路等到逾時，而且只修到 CLI |
| 4 | Tab agent 窗格改跑別的程式時回報 `starting` 60 秒，不是 spec 原本寫的 `exited`（A4） | 只修正描述與 Tab 的 `reason` 文字（4.3、第 7 節）。**不採用**「看過 agent 後再出現 `.none` 就算 exited」：Session 重啟後到 agent 成為前景前、claude 暫時把前景交給外部編輯器時都會誤判立刻返回 |
| 5 | codex 中途結束後那一輪仍在 daemon 裡寫（A5） | 列為已知限制（第 10 節）。不採用 exited 後再擋 90 秒：只認得 Tab agent 紀錄，擋不到手動 codex，還要多存計時狀態 |
| 6 | codex 程序清單沒有存下來（A6） | 採用 B 的替代做法：`tab.new` 當下以 `AgentConversationLocator.inspect(pid:)` 同步計算，路徑用 `WorkspaceManager.canonicalPath`（4.2） |
| 7 | 泛型化後斷線取消與結果型別漏了（A7、B9） | 採用：`AgentWaitCoordinator<Key, Summary>` 只注入一個 `poll`，回傳 `WaitOutcome` 由 handler 轉成各自的結果；`cancelWait` 兩個 coordinator 都呼叫（6.1、6.2） |
| 8 | 猜鍵名解碼會把 tab 回應解錯、`render` 分不出 `new` 與 `status`（A8、B11） | 採用：只留 `decode(_:for:)` 一條解碼路徑、`render(_:for:json:)`；`tab.new` 用獨立結果 `{"tab","next","note"}`（4.4、4.5） |
| 9 | 任務 ID 與 Tab agent ID 拿錯時 `wait` 立刻回成功（A9、B6） | 採用，而且雙向檢查：只影響過去不存在的誤用（4.6） |
| 10 | 人找不到是哪個 Tab、額滿時不知道該關哪個（A10、B3） | 採用：輸出加 `tab`（查詢當下的 Tab 編號），`limit_reached` 列出位置，`note` 要求 claude 回報位置並提醒關 Tab（4.4、4.6） |
| 11 | 對帳的位置（A11） | 採用：`commit` 裡放在 `scheduleSave` 之前；啟動時放進 `normalizedForLaunch`（6.6） |
| 12 | 發起者拿不到子 agent 的結果（B1） | 採用「描述指定 repo 外的結果檔」，寫進 `--help` 與 `note`。**不採用** `lastAnswer`／`lastAnswerPreview` 欄位：截到 200 字、去掉格式，agent 結束後與 codex 對不上對話時是 nil，剛好是 `wait` 最常返回的時候 |
| 13 | 同目錄並行的風險不只檔案衝突（B2） | 採用：`--help`／`note` 的具體建議、`tab.new` 的 JSON 也帶 `note`；說明段落照 A 的修正縮小為只陳述事實並「以描述為準」，接在描述**後面**（比照 `TaskBrief`），不加硬性規則 |
| 14 | 狀態判斷抽象層太多（B8） | 採用：不新增 `AgentStopEvaluator`／`Subject`／`TabAgentState`，`TaskAgentState` 改名為 `AgentStopState` 並加 overload，內部以 private 鍵區分任務與 Tab |
| 15 | `WorkspaceManager` 新增的方法太細、回滾會閃一下（B10） | 採用：`openBackgroundTab` 內部處理回滾、只 commit 一次；不另外公開「關掉指定 Tab」 |
| 16 | 沿用 task 的文字會誤導（B12） | 採用：列出參數化字串（4.4） |
| 17 | 測試放錯地方、漏測（B13） | 採用：Session 重啟追蹤移到 `WorkspaceManagerTests`、`agentPane(ofTabAgent:)` 放進 `WorkspaceManager` 才測得到、取消路由在 handler 測試驗證；補孤兒清除、壞紀錄、ID 誤用、任務 starting／exited、`status` 不印 `next`／`note` |
| 18 | 實機驗收與真實情況有落差（B14） | 採用：短描述、另加 `waiting` 步驟、codex 成功開啟的步驟、審閱意見仍貼到任務 claude |
