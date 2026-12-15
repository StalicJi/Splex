# Agent CLI（`splex` 指令與 Unix Socket）設計

日期：2026-10-23
狀態：已實作（實作計畫 `Docs/plans/2026-10-23-agent-cli.md`）；2026-10-24 Debug 版實機驗收完成（見 9.1；第 11 步由單元測試涵蓋）。2026-10-23 經兩隊對抗審查修訂（裁決見第 12 節），實作期間的調整見第 13 節

## 1. 目的

Roadmap Phase 3 列了「CLI / Unix Socket API」。這份設計只做其中一段：讓 Splex 終端機裡的 claude 能自己呼叫 `splex`，把工作拆成好幾個任務（各自一個 worktree、`task/` branch、Workspace 與 claude），再查詢或等待它們停下來。審閱、合併、丟棄仍然只能由使用者在畫面上操作。

**成功標準**

- 在 Splex 的 claude 裡說「把這三件事拆成三個任務」，claude 執行三次 `splex task new`，Sidebar 多出三個任務、各自跑 claude；畫面不切換、焦點不被搶走。
- 母 claude 以背景執行 `splex task wait <ID>…`，等到每個子任務的 claude 都停下來（閒置、在等使用者、已結束，或任務離開進行中）才返回，並印出每個任務最後的狀態。
- 結束 Splex 再重開後，還原的終端機（包括以 `--resume` 接回的母 claude）照樣能用 `splex`。
- 在 Splex 以外的終端機 App（或沒有 Splex 注入憑證的程序）執行 `splex`，一律被拒絕。
- 由 CLI 開、還沒合併也還沒丟棄的任務最多 5 個；第 6 個被拒絕，並列出目前的任務。

## 2. 範圍

**包含**

- `splex task new`、`splex task list`、`splex task status`、`splex task wait` 四個指令，以及 `splex --help`、`splex <指令> --help`、`splex --version`。
- App 端的 Unix socket 端點與伺服器、每個終端機一把的 token、注入終端機的環境變數、清除繼承來的 `SPLEX_*`。
- `TaskManager.create` 內部排隊（表單與 CLI 共用）、CLI 任務上限、基底 branch 檢查、日期編號 slug 避開既有 branch、建立失敗的回滾規則、`tasks.json` 結束時寫完。
- `TaskModel.origin`：記錄任務由哪個窗格開啟；Sidebar 任務列與任務列名稱的 tooltip 顯示開啟者。
- 新的 command-line tool target `splex-cli`（產物 `splex`），複製到 `Splex.app/Contents/Helpers/splex`。
- 文件：README 的 CLI 用法、Roadmap 與架構文件的 Phase 3 範圍。

**不包含**

- 送文字或按鍵到任意終端機、讀取終端機畫面內容（Roadmap 原本列的「送出指令、讀取輸出」）。
- 審閱、合併、丟棄、改基底 branch、切換畫面、建立一般 Workspace。
- 巢狀任務（從母任務 branch 分出、合併回母任務）。子任務一律以主工作目錄的本機 branch 為基底。
- 從 Splex 以外的程序呼叫（Raycast、Git hook、其他終端機 App）。
- `--mine` 過濾、以 ID 前綴查任務、文字輸出依顯示寬度對齊。
- 修改使用者的 Claude Code 設定、CLAUDE.md 或允許清單。
- Inspector 的任何改動（另一個工作正在改寫它）。

## 3. 已拍板的決定

| # | 決定 | 理由 |
|---|---|---|
| 1 | 主要情境是 Splex 終端機裡的 claude 自己開任務 | 使用者選擇；Orca 證明「agent 自己開 worktree」有人用 |
| 2 | 權限只到「開任務、列出、查狀態、等待」 | 審閱與合併是使用者把關的地方，CLI 不能繞過 |
| 3 | CLI 開任務不跳確認 | Claude Code 執行 Bash 指令前本來就會問授權，Splex 不重複確認；改以 token、上限與「開啟者」標示把關 |
| 4 | 基底 branch 跟一般任務一樣 | 合併流程要求主工作目錄在基底 branch 上（`TaskManager.checkMerge`），巢狀任務要重新設計合併與清理 |
| 5 | 傳輸用 App 端 Unix socket ＋ 獨立的小 CLI（做法 A） | 毫秒級回應、`wait` 可長連線；CLI 不載入 AppKit 與 GhosttyKit；規則全部在 App |
| 6 | `--name` 必填；`wait` 預設 30 分鐘 | 使用者確認 |
| 7 | CLI 任務上限 5 個；子任務的 claude 也能開任務，共用名額 | 使用者確認；避免遞迴開任務失控 |
| 8 | CLI 開任務不切換畫面、不搶焦點 | 母 claude 連開數個任務時，使用者正在看的畫面不該一直跳 |

## 4. 指令與協定

### 4.1 指令

| 指令 | 參數 | 成功時輸出 |
|---|---|---|
| `splex task new --name <名稱> (--prompt <文字> \| --prompt-file <路徑\|->) [--base <branch>] [--repo <路徑>]` | 描述必須明確給：`--prompt` 或 `--prompt-file`；只有 `--prompt-file -` 才讀 stdin。兩者都沒給、兩者都給、描述是空白，CLI 在本機回結束碼 2 並附 heredoc 範例 | 任務 ID、名稱、branch、worktree，以及可以直接複製的 `wait` 指令 |
| `splex task list` | | 每個任務一列 |
| `splex task status <ID>` | 一個任務 ID（完整 UUID） | 一個任務的詳細狀態 |
| `splex task wait <ID>… [--timeout <秒>]` | 1～32 個任務 ID（重複的去掉）；`--timeout` 預設 1800，範圍 0–86400，0 表示立刻檢查一次 | 每個任務最後的狀態 |
| `splex --help`、`splex <指令> --help` | | 用法與範例（給 claude 看的說明，見 4.6） |
| `splex --version` | | CLI 版本與協定版本 |

所有指令都接受 `--json`，改輸出 JSON。

**名稱**：去掉前後空白後 1–100 個字元，不得含控制字元（Unicode Cc 類，含換行與 tab）；CLI 先在本機檢查（結束碼 2），App 再檢查一次（`invalid_draft`）。只有英數字的部分會變成 branch（`TaskSlug`），名稱全是中文時 branch 是日期編號（例如 `task/20261023-1`）；`--help` 建議用英文名稱。

**描述**：UTF-8 最多 64 KiB。CLI 讀檔或 stdin 時最多讀 64 KiB＋1 bytes，超過就在本機回結束碼 2，不送出請求；路徑讀不到也回 2。描述照原樣交給 `TaskManager`，經 `SPLEX_TASK_PROMPT` 傳給 claude，不經 shell 跳脫。

### 4.2 預設值與檢查

- **Repository**：沒有 `--repo` 時用 CLI 的目前目錄；有 `--repo` 時用該路徑（相對路徑以目前目錄解析）。App 以 `TaskManager.formDefaults(forDirectory:)` 找出所屬的主工作目錄（`git.mainWorktreeRoot(containing:)`），所以從任務的 worktree 裡呼叫也會落在同一個主 repo。不限制是哪個 repo：和表單相同，限制 `--repo` 不會減少一個本來就有 Bash 的 claude 的能力（見第 5 節）。
- **基底 branch**：沒有 `--base` 時用 `formDefaults` 的 `baseBranch`（主工作目錄目前的 branch；detached HEAD 時是第一個本機 branch，和表單相同）。有 `--base` 時必須是 `formDefaults.branches` 裡的本機 branch，而且不是任何任務的 branch（`tasks` 裡有人用它，或以 `task/` 開頭）；否則回 `invalid_draft`：「基底必須是主工作目錄的本機 branch，不能用任務 branch；子任務一律從主工作目錄的 branch 分出。」tag、SHA、`origin/main`、以 `-` 開頭的字串都在這裡被擋下。

### 4.3 claude 狀態與「停下來」

`status` 與 `wait` 回報的 claude 狀態（JSON 的 `agent`）由 App 的 `TaskAgentState` 計算，來源和 Sidebar 第二行、任務列的下一步相同（`TaskClaudeState`，由 `claudePane` 與 `AgentMonitor` 的 activity 組成），不使用 `status(of:)`，因此響鈴、終端機通知、子代理失敗不影響它。

| `agent` | 條件 | 算停下來？ |
|---|---|---|
| `running` | `TaskClaudeState.busy` | 否 |
| `idle` | `TaskClaudeState.idle`（含回答完成） | 是，但見下方「太早返回」 |
| `waiting` | `TaskClaudeState.waiting(text)`；`reason` 是 text（例如「等你授權」） | 是 |
| `unknown` | `TaskClaudeState.unknown`：claude 在前景，但讀不到狀態（登記檔還沒寫、舊版 Claude Code、可能卡在信任資料夾的對話框） | 持續超過 30 秒才算（從第一次看到 `unknown` 起算，期間看到其他狀態就重新計時），回報時 `reason` 為「讀不到 claude 的狀態，可能在等你確認（例如信任資料夾），請到 Splex 查看」 |
| `starting` | `TaskClaudeState.none`，而且任務 Workspace 的狀態是 RUN（Workspace 狀態為 nil 時不算 RUN；啟動指令 `zsh -lic …` 還在跑 `.zshrc`，claude 還沒成為前景） | 這次 App 執行期間第一次看到 `starting` 起超過 60 秒才算（看到其他狀態就重新計時；不從 `createdAt` 起算，App 重啟後還原的任務才不會立刻被當成停下來），`reason` 為「claude 尚未啟動」 |
| `exited` | `TaskClaudeState.none`，而且任務 Workspace 不是 RUN（含狀態為 nil；claude 已結束，終端機回到 shell；或全部終端機都已結束） | 是，`reason` 為「claude 已結束，終端機回到 shell」 |

**任務本身的狀態**：`TaskModel.state` 不是 `working`（進入審閱、`missing`、`cleanupFailed`）也算停下來；任務已不在清單裡（合併、丟棄完成後被移除）列入 `gone`，算停下來。

**太早返回**：claude 剛啟動時可能短暫寫出 idle。`idle` 只有在「這次 App 執行期間看過這個任務是 `running` 或 `waiting`」，或「任務建立已超過 15 秒」時才算停下來。這個記錄只在記憶體裡。

**同一個 Workspace 有多個 claude**：以 `claudePane` 找到的為準（目前 Tab 的作用中窗格優先），和 Sidebar 一致；列為已知限制（第 10 節）。

### 4.4 輸出與結束碼

預設輸出給 claude 解析的固定欄位文字：`list` 是 tab 分隔，第一列是欄名；單一任務與 `new` 的結果是一行一個 `key<TAB>value`，欄位依序為 `id`、`name`、`branch`、`worktree`、`state`、`agent`、`reason`、`openedBy`、`createdAt`（`createdAt` 精確到秒，例如 `2026-10-23T14:00:00Z`），任務進行中時再加 `next`、`note`；沒有值的欄位印空字串。`wait` 的文字輸出和 `list` 同欄位，已不在清單的 ID 另起一列 `gone<TAB><ID><TAB>已不在清單（可能已合併或丟棄，或 ID 有誤）`。欄位值裡的 `\`、tab、換行、CR 與其他控制字元跳脫成 `\\`、`\t`、`\n`、`\r`、`\u{XX}` 這種字面字串，不做顯示寬度對齊。`--help` 建議 claude 需要程式化處理時用 `--json`。

```
$ splex task new --name fix-login --prompt-file - <<'EOF'
修正登入頁在 Safari 上按 Enter 沒反應的問題
EOF
id	5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33
name	fix-login
branch	task/fix-login
worktree	/Users/me/Projects/app.worktrees/fix-login
state	working
agent	starting
reason	claude 尚未啟動
openedBy	app
createdAt	2026-10-23T14:00:00Z
next	splex task wait 5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33 --timeout 540
note	審閱與合併由使用者在 Splex 操作。在 Claude Code 裡請用背景執行 wait，或讓 --timeout 小於 Bash 工具的逾時，逾時（結束碼 4）後再呼叫一次。前景執行時請把 Bash 工具的 timeout 設成 600000（10 分鐘），--timeout 用 540。若 wait 返回時有任務是 waiting、unknown 或 starting，代表它在等使用者到 Splex 處理：請告訴使用者是哪個任務、原因（reason 欄），不要馬上對這些任務再呼叫 wait（會立刻返回）。

$ splex task list
id	name	state	agent	reason	openedBy
5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33	fix-login	working	running		app
```

| 結束碼 | 意義 |
|---|---|
| 0 | 成功（`wait` 全部停下來，包括全部 `gone`） |
| 1 | Splex 拒絕請求（`invalid_draft`、`limit_reached`、`not_found`、`unauthorized` 等） |
| 2 | 參數錯誤（CLI 自己判斷，不送出請求） |
| 3 | 連不到 Splex：沒有 `SPLEX_SOCKET`／`SPLEX_SESSION_TOKEN`、socket 不存在、連線被拒、`busy`、中途斷線、App 結束、回應解析失敗（提示重開 Splex） |
| 4 | `wait` 逾時（仍印出每個任務當下的狀態；文字模式另在 stderr 印一行「splex: 等待逾時，上面是每個任務當下的狀態；要繼續等就再執行一次同樣的 wait。」） |

錯誤訊息寫到 stderr，第一行是 `splex: <訊息>`；`--json` 時錯誤也以 JSON 寫到 stdout，stderr 不另外輸出。CLI 自己產生的錯誤（參數錯誤、連線錯誤）在 `--json` 時輸出 `{"ok":false,"error":{"code":"usage_error"|"connection_failed",…}}`（見 4.6）。連線錯誤依 errno 給不同說明：`ENOENT`／`ECONNREFUSED`（「Splex 沒有在執行，或這個終端機屬於已經結束的 Splex（<socket 路徑>）」）、`EPERM`／`EACCES`（「無法連線到 <socket 路徑>：權限被拒；若在 Claude Code 沙箱中，請允許這個 Unix socket」）。

### 4.5 傳輸格式

- 每次呼叫一條連線：CLI 送一行 JSON（以 `\n` 結尾），App 回一行 JSON 後關閉連線。CLI 送出後**不得半關閉**（不呼叫 `shutdown(SHUT_WR)`），App 在等待期間持續監看這條連線，讀到 EOF 或錯誤就當成對方已離開（見 6.5）。
- 請求：

  ```json
  {"version":1,"token":"<64 個十六進位字元>","cwd":"/path","command":"task.new",
   "arguments":{"name":"fix-login","prompt":"…","base":null,"repo":null}}
  ```

  `command` 是 `task.new`、`task.list`、`task.status`、`task.wait`；`arguments`：`task.list` 為 `{}`，`task.status` 為 `{"id":"…"}`，`task.wait` 為 `{"ids":["…"],"timeout":1800}`。
- 回應：成功是 `{"ok":true,"result":{…}}`，失敗是 `{"ok":false,"error":{"code":"…","message":"…"}}`。
- 任務的 JSON（`agent`、`reason`、`openedBy` 沒有值時明確寫 `null`；`createdAt` 精確到秒的 ISO 8601）：

  ```json
  {"id":"…","name":"fix-login","branch":"task/fix-login","worktreePath":"/…",
   "state":"working","agent":"running","reason":null,
   "openedBy":{"workspaceName":"app"},"createdAt":"2026-10-23T14:00:00Z"}
  ```

  `state` 為 `working`／`reviewing`／`missing`／`cleanupFailed`；`agent` 見 4.3；手動建立的任務 `openedBy` 為 `null`。
- `task.list` 的結果是 `{"tasks":[…]}`。
- `task.wait` 的結果：`{"tasks":[…],"gone":["<ID>"],"timedOut":false}`。逾時時 `ok` 仍為 `true`、`timedOut` 為 `true`，CLI 以結束碼 4 結束。全部 ID 都不在時也是 `ok`，全部列入 `gone`；文字輸出說明「已不在清單（可能已合併或丟棄，或 ID 有誤）」。
- 協定版本目前是 1，CLI 與 App 共用 `Shared/ControlProtocol.swift` 裡的常數。App 遇到看不懂的 `version` 或 `command` 回 `unsupported`，訊息附 App 支援的協定版本與請求的版本，並寫「請重開 Splex」（Debug 版重新建置會換掉 Helpers 裡的 CLI，執行中的 App 仍是舊版）。JSON 中多出的欄位忽略。CLI 解析回應時，不認得的錯誤碼當成 `internal`（保留訊息）。回應沒有大小上限，`connect` 遇到 `EINTR` 不重試。
- 一行請求最多 256 KiB，超過回 `too_large` 並關閉連線。

### 4.6 錯誤碼

| code | 情況 | message 來源 |
|---|---|---|
| `bad_request` | JSON 解析失敗、缺欄位、ID 格式錯誤、`ids` 超過 32 個 | 固定訊息 |
| `unsupported` | 不支援的 `version` 或 `command` | 附雙方協定版本與「請重開 Splex」 |
| `unauthorized` | token 查不到，或對應的終端機已經不在 | 「這個終端機沒有 Splex 的授權，請在 Splex 開啟的終端機裡執行。」 |
| `too_large` | 請求超過 256 KiB 或描述超過 64 KiB | 固定訊息 |
| `busy` | 同時連線超過 16 條；server 先寫這一行再關閉 | 「Splex 忙碌中，稍後再試」 |
| `limit_reached` | CLI 任務已有 5 個 | 「已有 5 個由 CLI 開啟的任務：」後面每個任務一行「<name>（<state>）」 |
| `not_a_repository` | `formDefaults` 回 nil（不在 git repo 裡，或 repo 沒有任何本機 branch） | 附上解析後的路徑 |
| `invalid_draft` | 名稱不合規則、基底不合規則、`TaskManager.preview` 的問題、branch 或路徑被外部搶先建立 | 沿用 `TaskManager` 的中文訊息 |
| `git_failed` | 建立 worktree、讀基底 commit 等其他 git 失敗 | `TaskManager.describe(error)` |
| `not_found` | `status` 的 ID 不存在 | 附上 ID |
| `internal` | 其他未預期的錯誤 | 錯誤描述 |
| `usage_error` | **只由 CLI 產生，App 不會回**：本機參數錯誤（結束碼 2） | 說明哪裡錯，並附 `splex task <指令> --help` 或 heredoc 範例 |
| `connection_failed` | **只由 CLI 產生，App 不會回**：連不到 Splex、缺少環境變數、中途斷線、回應解析失敗（結束碼 3） | 依 errno 的說明（4.4） |

`--json` 模式下這兩個錯誤也輸出到 stdout，讓 claude 只需解析一種格式。

### 4.7 `--help` 必須說明的事

- 審閱、合併、丟棄由使用者在 Splex 操作，CLI 做不到。
- `wait` 在 Claude Code 裡請用背景執行（`run_in_background`）；在前景執行時 `--timeout` 要小於 Bash 工具的逾時（例如 540），並把 Bash 工具的 `timeout` 設成 600000（10 分鐘，Bash 工具預設 120 秒就會逾時），結束碼 4 時再呼叫一次。兩種寫法各附範例。`wait` 返回時若有任務是 `waiting`、`unknown` 或 `starting`，`--help` 要 claude 告訴使用者是哪個任務與原因（`reason`），且不要馬上對這些任務再呼叫 `wait`（會立刻返回）。`task new` 的 `note` 也有同樣的前景執行提醒與這句。
- CLI 在 `task new` 中途被中斷時，任務可能已經建立；請先 `splex task list` 確認，再決定要不要重開。
- 描述用 `--prompt-file - <<'EOF' … EOF`；名稱建議用英文。
- 建議只把 `Bash(splex task list:*)`、`Bash(splex task status:*)`、`Bash(splex task wait:*)` 加進 Claude Code 的允許清單；`task new` 保留詢問，因為新任務會把描述交給一個新的 claude 執行。
- 不要印出或寫下 `SPLEX_SESSION_TOKEN`。

## 5. 身分與安全

**威脅模型**：防的是「Splex 以外的程序不小心呼叫」以及「事後查得到是誰開的任務」，不是對抗同一個使用者帳號下的惡意程式。同帳號的程式可以用 sysctl 讀其他程序的環境變數（Splex 自己判斷前景程式就用這個方法），能偷到 token；但這類程式本來就能直接執行 `git` 與 `claude`，token 不會讓它多出能力。同理，被 prompt injection 影響、而且有 Bash 的 claude 本來就能 `git worktree add` 再跑 `claude -p`，所以不限制 `--repo`；真正多出的風險是允許清單讓 `task new` 免問，由 4.7 的建議處理。

**socket 端點（`ControlEndpoint`）**

- 目錄 `~/Library/Application Support/<bundle id>/control/`，socket 是其中的 `control.sock`，鎖是 `control.lock`。Debug 版 `dev.splex.Splex.debug`、正式版 `dev.splex.Splex`，互不干擾。上層的 bundle 目錄（放 `workspaces.json`、`tasks.json`）是 0755，不動它。
- `control/` 不存在時用 `mkdir(path, 0700)` 建立。已存在時先 `lstat`：是 symlink 或擁有者不是自己就拒絕服務；是自己的但權限不是 0700，就 `chmod 0700` 後繼續。不使用 `umask`（整個行程共用，會影響背景寫檔）。
- 在 `control.lock` 上 `flock(LOCK_EX | LOCK_NB)`，整個 App 生命週期持有。拿不到鎖表示同一個 bundle id 的另一個 Splex 正在服務，這次不服務，也不碰既有檔案。
- 拿到鎖後，若 `control.sock` 已存在：`lstat` 確認是 socket（`S_ISSOCK`）才 `unlink`，不是 socket 就拒絕服務。接著 `bind`、`chmod 0600`、`listen`，記下 socket 的 `(st_dev, st_ino)`；App 結束時比對一致才 `unlink`。
- 路徑超過 `sockaddr_un.sun_path`（104 bytes，含結尾 NUL）就拒絕服務。以目前帳號計算 Debug 版約 86 bytes；帳號名稱超過約 33 個字元才會超過，不另做替代路徑。
- 拒絕服務時原因寫進 `Logger`（subsystem 為 bundle id，category `Control`），而且**不注入** `SPLEX_SOCKET` 與 `SPLEX_SESSION_TOKEN`；CLI 看到缺少它們時說明「這個終端機沒有可用的 Splex 服務（不是 Splex 終端機，或同一版本的另一個 Splex 正在服務）」。
- 每條連線以 `getpeereid` 檢查對方 uid 與 App 相同，不同就直接關閉；每個 accept 進來的 fd 設 `SO_NOSIGPIPE` 與 non-blocking。

**token（`SessionTokenRegistry`）**

- 每次 `WorkspaceManager.startSession`（第一次啟動、restart、App 重開後的還原）都產生新的 32 bytes 隨機 token（`SecRandomCopyBytes`），以 64 個十六進位字元表示；restart 一律換新的 `SessionID`，舊的 token 跟著失效。`SecRandomCopyBytes` 失敗時不發 token、不注入，不改用較弱的亂數。
- token 與 `SessionID` 的對應只存在記憶體。驗證時除了查表，也要求該 `SessionID` 目前有存活的終端機（`WorkspaceManager.liveSession`），所以終端機結束後 token 立即失效。每次發 token 時順便移除已經沒有存活終端機的舊項目，表的大小跟著存活的終端機數量。
- 比對 token 用固定時間比較。所有指令（含 `list`、`status`、`wait`）都需要 token。
- token 只進入傳給 `sessions.start` 的區域 `configuration`，**不寫回 `SessionMetadata`**，所以不會被存進 `workspaces.json`。App 端不把 token 寫進磁碟；但它是環境變數，會存在這個終端機的所有子程序（Claude Code 的 Bash、MCP server、hook）中，直到終端機結束。

**注入終端機的環境變數（`ControlEnvironment`）**

在 `startSession` 把 Project、Workspace、session 與 `launch` 的環境變數全部合併**之後**，再套用：

| 變數 | 值 | 能否被設定覆蓋 |
|---|---|---|
| `SPLEX_SESSION_TOKEN` | 這個終端機的 token（服務中才有） | 否 |
| `SPLEX_SOCKET` | socket 的絕對路徑（服務中才有） | 否 |
| `SPLEX_CLI` | `Splex.app/Contents/Helpers/splex` 的絕對路徑（PATH 被 shell 設定蓋掉時的備援） | 否 |
| `PATH` | `<Helpers 目錄>:` 加上合併結果裡的 PATH（沒有時用 App 行程的 PATH），並移除其中其他 `…/Splex.app/Contents/Helpers` 項目 | 使用者設定的 PATH 保留，只前置 Helpers |

login shell 的 `path_helper` 會把系統目錄排到前面，Helpers 目錄仍在 PATH 裡；`splex` 這個名稱不會和系統指令衝突。使用者的 shell 設定若整個重設 PATH，`$SPLEX_CLI` 仍可用。

**繼承來的 `SPLEX_*`**：從 Splex 終端機啟動另一個 Splex（例如在正式版裡跑 `./Scripts/dev.sh run`）時，新 App 會繼承上層的 `SPLEX_SESSION_TOKEN`、`SPLEX_SOCKET`、`SPLEX_CLI`、`SPLEX_TASK_PROMPT`。`App/main.swift` 在建立 Ghostty engine 前，用和 `InheritedClaudeEnvironment` 相同的可注入寫法（擴充成 `InheritedSessionEnvironment`，名稱清單包含 Claude 與 Splex 兩組）清掉它們，所以 App 自己執行的 git（及其 hook）也拿不到上層的 token。

**上限與開啟者**

- `TaskModel` 新增選填欄位 `origin: TaskOrigin?`，內容是 `workspaceID`、`paneID`（restart 時不變）與 `workspaceName`（建立當下的名稱）。舊的 `tasks.json` 沒有這個欄位時解碼成 nil，視為手動建立，不改 schema 版本。
- 上限：`tasks.filter { $0.origin != nil }.count`，包含 `missing` 與 `cleanupFailed`（丟棄或清理完成後才釋出名額）。手動建立的任務不計入。在 `TaskManager.create` 的佇列裡檢查（6.3），不會有兩個請求同時通過。
- 子任務裡的 claude 也有自己的 token，可以開任務，與其他 CLI 任務共用 5 個名額。
- 稽核：每次已通過授權的 `task.new` 成功或被拒（`ControlCommandHandler` 記錄），以 `Logger`（category `Control`）記一行：請求者 `SessionID`、開啟者 Workspace、peer pid（`LOCAL_PEERPID`）、任務名稱、branch、結果；描述以 `privacy: .private` 記錄。未通過授權（`unauthorized`）與版本或指令不支援（`unsupported`）的請求不會進到 handler 的稽核，改由 `ControlServer` 在寫回應時以 `Logger`（category `Control`）記一行 `拒絕請求 code=… command=… peer=<pid>`。peer pid 由 `ControlServer` 以 `getsockopt(SOL_LOCAL, LOCAL_PEERPID)` 取得，補進 `ControlRequest.peerPID`（不屬於 JSON，不信任請求內容）。任務合併或丟棄後，紀錄仍可在系統記錄中查到。

## 6. 架構

### 6.1 新增的單元

| 單元 | 位置（target） | 職責 | 依賴 |
|---|---|---|---|
| `ControlProtocol` | `Shared/ControlProtocol.swift`（App、CLI） | 請求、回應、任務摘要的 Codable 型別、錯誤碼、協定版本與 CLI 版本常數 | Foundation |
| `ControlCommandLine` | `Shared/ControlCommandLine.swift`（App、CLI） | 純函式：argv＋描述內容＋cwd → 請求或參數錯誤；回應 → 輸出文字與結束碼；欄位跳脫。放在共用資料夾，SplexTests 才能經 `@testable import Splex` 測試 | `ControlProtocol` |
| `ControlClient` | `Shared/ControlClient.swift`（App、CLI） | 連 socket（`SO_NOSIGPIPE`）、送一行、讀一行；寫入失敗後仍嘗試讀回應；errno 轉成 4.4 的說明與結束碼 3 | `ControlProtocol` |
| `splex` 主程式 | `Tools/SplexCLI/main.swift`（CLI） | 讀環境變數、讀描述（上限 64 KiB＋1）、串起 `ControlCommandLine` 與 `ControlClient`、印出結果、設定結束碼 | 以上三者 |
| `ControlEndpoint` | `Control/ControlEndpoint.swift`（App） | 啟動時一次做完：計算路徑、長度檢查、建立／檢查 `control/`、取得 flock、處理殘留 socket、bind、listen；回傳 `.ready(listeningSocket, path)` 或 `.unavailable(原因)`；結束時只 unlink 自己的 socket。路徑計算是純函式，測試只測它與暫存目錄裡的行為 | Darwin |
| `ControlServer` | `Control/ControlServer.swift`（App） | 對 `.ready` 的 socket accept、檢查 uid、限制同時連線數（16）與讀取逾時（5 秒）、背景讀到換行或 256 KiB、解碼成 `Sendable` 的請求後交給 handler；`task.wait` 期間持續監看 fd，EOF 或錯誤時取消該筆請求；寫回應 | `ControlProtocol`、handler |
| `ControlCommandHandler` | `Control/ControlCommandHandler.swift`（App，`@MainActor`） | 轉換層：先檢查版本，再 token → `SessionID` → 請求者的 `PaneID` 與 Workspace；請求 → 呼叫 `TaskManager`／`TaskWaitCoordinator` → 回應；名稱與基底檢查；稽核記錄。對外 `handle(_ request:) async -> ControlResponse` | `SessionTokenRegistry`、`TaskManager`、`WorkspaceManager`、`TaskAgentState`、`TaskWaitCoordinator` |
| `TaskAgentState` | `Control/TaskAgentState.swift`（App，`@MainActor`） | 依 4.3 算出每個任務的 `agent`、`reason`、是否停下來；持有「看過 running／waiting」的記錄；時間可注入 | `TaskClaudeState` 閉包、`WorkspaceManager`、`TaskManager` |
| `TaskWaitCoordinator` | `Control/TaskWaitCoordinator.swift`（App，`@MainActor`） | 登記等待（waiter ID → ids、截止時間、continuation）；`check(now:)` 在每輪狀態刷新後判斷；逾時、完成、取消三條路徑都先從字典 `removeValue` 再回應，保證只回應一次；有等待中或建立中的請求時持有 App Nap 的 activity | `TaskAgentState` |
| `SessionTokenRegistry` | `Control/SessionTokenRegistry.swift`（App，`@MainActor`） | `issue(for:) -> String?`、`sessionID(for token:) -> SessionID?`；只在記憶體 | Security |
| `ControlEnvironment` | `Control/ControlEnvironment.swift`（App） | 純函式：合併好的環境、token、socket 路徑、Helpers 路徑、行程 PATH → 最終要套用的變數 | 無 |
| `InheritedSessionEnvironment` | `App/InheritedClaudeEnvironment.swift` 改名擴充 | 啟動時清掉繼承來的 Claude 與 Splex 變數；environment 與 unset 可注入 | 無 |

新資料夾 `Control/`、`Shared/`、`Tools/SplexCLI/` 以 Xcode 的 synchronized group 加入：`Control/` 只屬於 Splex，`Shared/` 同時屬於 Splex 與 `splex-cli`，`Tools/SplexCLI/` 只屬於 `splex-cli`。

### 6.2 既有程式的改動

| 檔案 | 改動 |
|---|---|
| `App/main.swift` | 改呼叫 `InheritedSessionEnvironment.removeFromProcess()` |
| `App/AppDelegate.swift` | 啟動順序改成三步：(1) `applicationDidFinishLaunching` 一開始呼叫 `ControlEndpoint.prepare`；(2) 建 `SessionTokenRegistry`，把 `sessionEnvironment` 傳進 `WorkspaceManager.init`（`.unavailable` 時只注入 `SPLEX_CLI` 與 PATH），然後才 `restoreSessionsFromLastRun()`／`createDefaultWorkspace`；(3) `TaskManager` 與 `MainWindowController` 組好之後，建 handler 與 server 並開始 accept（空窗期的連線在 backlog 排隊）。`applicationWillTerminate` 依序：`stop()`（停止 accept、關閉所有連線）、`TaskManager.flush()`、`prepareForTermination()`、`closeSocket()`（`ControlEndpoint.close()`：unlink 自己的 socket、釋放 flock）。`sessionEnvironment` 為 `@MainActor` |
| `Workspace/WorkspaceManager.swift` | `init` 新增 `sessionEnvironment: ((SessionID, [String: String]) -> [String: String])? = nil`：輸入合併好的環境，回傳最終環境；`startSession` 在合併 `launch.environment` 之後呼叫，只影響傳給 `sessions.start` 的區域 configuration。`createWorkspace` 新增 `select: Bool = true`。新增 `afterStatusRefresh: (() -> Void)?`，在 `refreshStatuses()` 尾端每輪呼叫（不論有沒有變），給 `TaskWaitCoordinator` 用，不和 `onChange` 搶 |
| `Workspace/TaskModel.swift` | 新增 `TaskOrigin`（`workspaceID`、`paneID`、`workspaceName`）與 `TaskModel.origin` |
| `Workspace/TaskManager.swift` | `create(_ draft:, origin: TaskOrigin? = nil)`：內部以序列化（前一個建立完成才開始下一個）涵蓋從 `preview` 到 `append` 的整段，表單與 CLI 共用；`origin != nil` 時在佇列裡檢查上限（拋 `TaskManagerError.limitReached([TaskModel])`），並以 `select: false` 建 Workspace。回滾規則見 6.3。`preview` 的 existing slug 加上 `git.localBranches` 中 `task/` 開頭的名稱，並在 `TaskSlug.resolve` 的日期編號迴圈中跳過已存在的資料夾。新增 `flush()`：同步等背景寫入完成 |
| `App/AppDelegate.swift` 的 `makeTaskManager` | 存檔佇列提供給 `flush()` 等待 |
| `UI/MainWindowController.swift` | 對外提供 `claudeState(ofWorkspace:) -> TaskClaudeState`（現有 `taskClaudeState` 閉包的同一個實作）與 `refreshAgents(completion:)`（轉呼叫 `AgentMonitor.refresh(completion:)`），給 handler 與 `TaskAgentState` 用；`AgentMonitor` 仍是私有 |
| `UI/WorkspaceSidebarViewController.swift` | 任務列「任務 · 狀態」那一行的 tooltip 加一行「由「<workspaceName>」的終端機以 splex 開啟」；通知列與無 Workspace 的區塊不加 |
| `UI/TaskBarView.swift` | 名稱標籤的 tooltip 加同樣一行；列上的文字不變（28pt 一列放不下） |
| `Splex.xcodeproj/project.pbxproj` | 新 target `splex-cli`（`com.apple.product-type.tool`）：`PRODUCT_NAME = splex`、`PRODUCT_MODULE_NAME = SplexCLI`、`SKIP_INSTALL = YES`，其他沿用專案層級設定；三個 synchronized group；Splex 對 `splex-cli` 的 target dependency；Copy Files 建置階段（Wrapper、`Contents/Helpers`、`CodeSignOnCopy`） |

### 6.3 `task.new` 的資料流

```
claude：splex task new --name fix-login --prompt-file - <<'EOF' … EOF
 → CLI：本機檢查名稱與描述 → 組請求（token、cwd、name、prompt、base、repo）→ 連 $SPLEX_SOCKET
 → ControlServer：getpeereid → 背景讀一行、解碼 → 交給 handler（主執行緒）
 → ControlCommandHandler：
     1. registry 以 token 查 SessionID，且 liveSession 存在；否則 unauthorized
     2. 名稱規則；formDefaults(forDirectory: repo ?? cwd) → nil 則 not_a_repository；基底規則（4.2）
     3. TaskManager.create(draft, origin: TaskOrigin(請求者的 workspaceID、paneID、workspaceName))
        ── 在 TaskManager 的佇列裡：上限檢查 → preview → addWorktree → createWorkspace(select: false) → append → 存檔
 → 回應 {任務摘要} → CLI 印出，結束碼 0
```

- **不受斷線影響**：`task.new` 一旦交給 handler，就以獨立的 `Task` 跑完，不把連線的取消傳進 `TaskManager.create`（否則 `CancellationError` 的清理會刪掉建到一半的任務）。回應寫不出去就丟掉，結果仍寫進稽核記錄。
- **回滾規則**：以 `TaskManager` 內的序列化為前提，preview 確認過的 branch 與路徑在建立前不會被 Splex 自己的另一個建立搶走。`addWorktree` 的錯誤若是「branch 已存在」（git 以 `LC_ALL=C` 執行，訊息可判斷），表示被外部程序搶先，Splex 什麼都沒建，不回滾，回 `invalid_draft`；若是「路徑已存在」，真 git 會先建好 branch 再檢查路徑，所以 `TaskGit.addWorktree` 先刪掉這次剛建的 branch（資料夾是別人的，不動）再拋出 `alreadyExists`；`TaskManager` 一律不回滾。其他錯誤與取消才 `removeWorktree` 與 `deleteBranch`，而且回滾在另開的、不繼承取消的 `Task` 裡跑完（否則已取消的 Task 裡 git 指令一啟動就被中止，回滾無效，會留下 worktree 與 branch）。`createWorkspace` 失敗照現有流程回滾。
- **App 結束時正在建立**：不延後結束；可能留下 worktree 與 branch，列為已知限制（第 10 節）。`tasks.json` 由 `flush()` 保證已完成的任務會寫完。

### 6.4 `list`／`status`

- 任務狀態：`TaskModel.state`。
- `agent`、`reason`：`TaskAgentState`（4.3）。
- `openedBy`：`origin?.workspaceName`。

### 6.5 `task.wait`

- handler 收到請求時，先呼叫 `refreshAgents(completion:)` 讓 `AgentMonitor` 立刻讀一次，在 completion 裡做第一次判斷；全部停下來或 `timeout` 是 0 就立刻回應。
- 否則交給 `TaskWaitCoordinator` 登記。之後每輪 `AgentMonitor` 刷新（約 2 秒）時，`WorkspaceManager.afterStatusRefresh` 觸發 `check(now:)`：把所有等待中的 ID 去除重複後各算一次 `TaskAgentState`，再分發給各筆等待；`TaskManager.onChange` 不另外接（任務被移除、進入審閱時，下一輪就會看到）。
- 逾時：每筆 waiter 各排一個計時器（`RunLoop.main`、`.common` 模式，`runModal` 期間也會觸發）；已完成或已取消的 waiter，計時器觸發時什麼都不做。同時等待多筆時會有多個計時器，最長殘留到原截止時間。
- 取消：取消的那筆等待以當下快照、`timedOut: true` 完成（連線已斷，不會寫出）。`ControlServer` 在等待期間持續監看 fd，讀到 EOF、`ECONNRESET` 或 `EPIPE` 時通知 handler 取消那筆 waiter ID；只有 `task.wait` 會被取消。
- 只回應一次：逾時、完成、取消三條路徑都先 `waiters.removeValue(forKey:)`，取到值的那條路徑才能 resume continuation 或寫回應。
- App Nap：有等待中或建立中的請求時，以 `ProcessInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason:)` 持有 activity，最後一筆結束時 `endActivity`，避免 Splex 被遮住時計時器延後。
- 「停下來」到 `wait` 返回最多約 2 秒（一輪刷新）。
- App 結束時，所有等待中的連線直接關閉，CLI 回結束碼 3。

### 6.6 建置與發佈

- `splex-cli` 只依賴 Foundation（與 Darwin），不連結 GhosttyKit 或 AppKit；Debug 與 Release 都建置。
- Splex target 依賴 `splex-cli`，以 Copy Files 放入 `Contents/Helpers`。`./Scripts/dev.sh build／run／install` 不必改，`install` 用 `ditto` 複製整個 App，Helpers 會一起帶過去。
- 測試 host 是 Splex.app，CLI 的端到端測試從 `Bundle.main` 找到 `Contents/Helpers/splex` 執行。
- 作為單元測試 host 時（`AppDelegate.isRunningUnitTests`）不建立端點與 server，不碰使用者的 socket。

## 7. 錯誤處理與邊界情況

| 情況 | 行為 |
|---|---|
| 不是在 Splex 終端機裡，或這個 Splex 沒有在服務 | CLI 不連線，說明見第 5 節，結束碼 3 |
| Splex 沒在執行、socket 不存在、連線被拒 | 結束碼 3，訊息依 errno（4.4），`ENOENT`／`ECONNREFUSED` 附 socket 路徑 |
| Splex 的回應解析失敗（CLI 與 App 版本不一致） | 結束碼 3，提示重開 Splex |
| Claude Code 沙箱擋住 Unix socket | `EPERM`／`EACCES` 的說明，結束碼 3；實際行為待驗證（第 10 節） |
| 啟動時有殘留的 `control.sock` | 拿到 flock 才處理：是 socket 就 unlink 重建，不是 socket 就拒絕服務 |
| 同一個 bundle id 有兩個 Splex | 先拿到 flock 的服務，另一個不服務、不注入、不碰檔案；結束時只 unlink 自己 bind 的 socket |
| `control/` 是 symlink 或不是自己的 | 拒絕服務，寫 log |
| 同時連線超過 16 條 | 寫一行 `busy` 再關閉，CLI 結束碼 3 |
| 連線後 5 秒內沒送完一行 | 關閉連線 |
| 請求不是合法 JSON、缺欄位、`ids` 超過 32 | `bad_request` |
| 新版 CLI 搭配舊版 App（Debug 重新建置後） | `unsupported`，附雙方版本與「請重開 Splex」 |
| token 對應的終端機已結束或 restart | `unauthorized` |
| App 重開後還原的終端機 | 啟動順序（6.2）保證還原前就注入新 token |
| `--repo` 或 cwd 不在 git repo 裡 | `not_a_repository` |
| `--base` 不是本機 branch、是任務 branch | `invalid_draft`（4.2） |
| 名稱太長、含控制字元 | CLI 結束碼 2；繞過 CLI 時 App 回 `invalid_draft` |
| 名稱轉成 slug 後和現有任務或 `task/` branch 撞名 | 英數字名稱：`invalid_draft`；日期編號：自動往下編 |
| branch 在建立前一刻被外部搶先 | 不回滾，`invalid_draft` |
| 路徑在建立前一刻被外部搶先 | 只刪掉 git 剛建的 branch，`invalid_draft` |
| 表單與 CLI 同時建立 | `TaskManager` 依序處理，第二個看得到第一個 |
| CLI 在 `task new` 中被中斷（Bash 逾時、使用者中斷） | 任務照樣建好；`--help` 提醒先 `list` |
| 任務剛建立或 App 重啟後還原、claude 還沒啟動 | `starting`，從第一次看到起 60 秒內不算停下來 |
| claude 卡在信任資料夾對話框、讀不到狀態 | `unknown` 30 秒後算停下來並說明；實際寫不寫登記檔待驗證 |
| claude 結束、終端機回到 shell | `exited`，算停下來 |
| 任務終端機響鈴、送通知、子代理失敗 | 不影響 `agent` 與停止判斷 |
| 任務在 `wait` 期間被合併或丟棄 | 列入 `gone` |
| `wait` 的 ID 全部不存在 | `ok`，全部列入 `gone`，結束碼 0 |
| `wait` 被 Bash 工具逾時殺掉 | server 偵測到斷線，移除那筆等待 |
| 同一筆等待同時逾時又斷線 | 只回應一次 |
| App 在 `wait` 中結束 | 連線關閉，CLI 結束碼 3 |
| App 結束時正在建立任務 | 不等待；可能留下 worktree 與 branch（已知限制） |
| 開啟者的終端機在子任務建立後關閉 | `origin` 保留 Workspace 名稱與 PaneID；不影響子任務 |

## 8. 測試策略

**共同約束**

- 測試不得呼叫 `setenv`／`unsetenv`，環境一律注入。
- `ControlEndpoint`、`ControlServer` 的 init 必須傳入路徑，不提供預設值；預設路徑由純函式計算，只有 `AppDelegate` 呼叫，測試只測純函式的輸出。
- socket 測試用 `mkdtemp("/tmp/splex-XXXXXX")` 建立目錄，`tearDown` 刪除，並斷言路徑短於 104 bytes。
- CLI 端到端測試一律明確指定 `process.environment`，不繼承測試行程的環境。
- 時間相關的判斷（逾時、30／60／15 秒規則）用注入的 `now` 與直接呼叫 `check(now:)`，不真的等。

| 測試檔 | 涵蓋內容 |
|---|---|
| `ControlProtocolTests` | 請求與回應的編碼解碼來回一致；多出的欄位被忽略；缺欄位解碼失敗 |
| `ControlCommandLineTests` | 各指令 argv → 請求；沒有描述旗標、兩個描述旗標都給、空描述、名稱空白／超過 100 字／含控制字元、`--timeout` 超出範圍、`ids` 超過 32 → 結束碼 2；`--prompt-file -` 讀 stdin、超過 64 KiB → 2；回應 → TSV 與 key/value 輸出、控制字元跳脫、JSON 輸出；各錯誤碼對應的結束碼；`wait` 逾時 → 4、全部 gone → 0 |
| `ControlClientTests` | errno 對應的說明；寫入失敗後讀得到回應時照回應結束 |
| `ControlEnvironmentTests` | 注入三個 `SPLEX_*`；`.unavailable` 時只有 `SPLEX_CLI` 與 PATH；Workspace 設定 `PATH=/custom/bin` 時結果是 `<Helpers>:/custom/bin`；移除其他 Splex Helpers 項目；設定裡的 `SPLEX_SESSION_TOKEN` 被覆蓋 |
| `InheritedSessionEnvironmentTests`（由現有 `InheritedClaudeEnvironmentTests` 擴充） | Claude 與 Splex 兩組變數都被列出；注入 environment 與 unset |
| `SessionTokenRegistryTests` | token 是 64 個十六進位字元且每次不同；終端機不再存活 → 查不到；restart 後舊 token 查不到；發新 token 時移除舊項目 |
| `ControlEndpointTests` | 路徑純函式；`control/` 不存在時建立為 0700；已存在 0755 時修正為 0700；symlink 或不是 socket 的檔案 → 拒絕；殘留 socket 被重建；拿不到 flock 時不刪、不覆蓋；結束時 inode 不同不 unlink；socket 權限 0600 |
| `ControlServerTests` | 真的 socket：送一行收一行；超過 256 KiB → `too_large`；超過 16 條 → 先收到 `busy`；5 秒讀取逾時（以短逾時注入）；uid 檢查；`task.wait` 期間對端關閉 → handler 收到取消；`task.new` 期間對端關閉 → 不取消 |
| `ControlCommandHandlerTests`（`FakeTaskGit`、`FakeTerminalEngine`） | 無效 token、終端機已結束 → `unauthorized`；`task.new` 寫入 origin（含 PaneID）、不改選取的 Workspace；cwd 在任務 worktree 時解析到主 repo；`--base` 是 tag、`origin/main`、`task/` branch、不存在 → `invalid_draft`；名稱含換行、超過 100 字 → `invalid_draft`；`list`、`status` 的內容；稽核記錄被呼叫 |
| `TaskAgentStateTests` | 4.3 表格的每一列：busy → running；idle 但從沒看過 running 且未滿 15 秒 → 不算停下；`unknown` 未滿／超過 30 秒；`starting` 未滿／超過 60 秒；claude 結束回到 shell → exited；響鈴、通知、子代理失敗的提示存在時 agent 不變 |
| `TaskWaitCoordinatorTests` | 第一次判斷在 refresh completion 之後；`timeout` 0 只判斷一次；RUN 時 `check` 不回應、停下來時回應；逾時回 `timedOut`；部分與全部 ID 不存在 → `gone`；取消後不再回應；同時逾時又取消只回應一次；有等待時持有 activity、沒有時釋放 |
| `TaskManagerTests`（新增） | 以 `FakeTaskGit` 的放行閘門讓第一個 `create` 卡在 `addWorktree`，再送第二個（一個帶 origin、一個不帶）：放行後兩者的 branch 不同；第 6 個 CLI 任務 → `limitReached`，手動任務不計入；`origin != nil` 不改選取；外部已存在同名 branch 時 `addWorktree` 失敗、不回滾、該 branch 仍在；其他錯誤會回滾；git 已有 `task/<日期>-1`、`tasks` 是空的時，中文名稱得到 `<日期>-2`；`flush()` 後檔案已寫入 |
| `WorkspaceManagerTests`（新增） | `startSession` 在 `launch.environment` 之後套用 `sessionEnvironment`；`restoreSessionsFromLastRun()` 啟動的終端機帶 token；編碼後的 document 找不到 token；`createWorkspace(select: false)` 不改選取；`afterStatusRefresh` 每輪都呼叫 |
| `TaskRepositoryTests`（新增） | 沒有 `origin` 的舊 `tasks.json` 解碼成 nil；有 origin 時來回一致 |
| `SplexCLIEndToEndTests` | 執行 `Bundle.main` 裡的 `Contents/Helpers/splex`，連到測試用 server（handler 用替身）：`task list` 輸出與結束碼 0；缺少環境變數 → 3；`--json` 可解析；`--version` 印出協定版本 |
| `TaskBarTests`、Sidebar 測試 | origin 有值時 tooltip 顯示開啟者，沒有時維持原樣；建任務（origin 不為 nil）後 `selectedWorkspaceID` 與 `window.firstResponder` 不變 |
| `FakeTaskGit` | 新增可放行的 `addWorktree` 閘門；`addWorktree` 成功時更新 `existingBranches`；可設定 `addWorktree` 的錯誤種類 |

## 9. 實機驗收（Debug 版）

建置會影響同一個工作目錄的其他 session，執行前先協調時段。

1. 建置後確認：`xcodebuild -list` 看得到 `splex-cli`；`Build/Products/Debug` 同時有 `Splex.swiftmodule` 與 `SplexCLI.swiftmodule`；`Splex.app/Contents/Helpers/splex` 存在；`codesign -dv` 檢查 App 與 Helpers。
2. 在 Debug 版的終端機執行 `splex --version`、`echo $SPLEX_SOCKET`、`echo $PATH`：找得到指令，路徑在 `dev.splex.Splex.debug/control/` 底下，PATH 開頭是 Helpers。
3. 在專案目錄執行 `splex task new --name cli-check --prompt-file - <<'EOF' … EOF`：Sidebar 多一個任務、畫面與焦點不變、新任務的 claude 開始工作；tooltip 顯示開啟者。
4. `splex task list`、`splex task status <ID>`、`splex task wait <ID> --timeout 540`：claude 停下來後約 2 秒內返回，結束碼 0。
5. 在從沒開過 claude 的新 worktree 開任務，觀察信任資料夾對話框出現時 `status` 的 `agent`，以及 `wait` 是否在 30 秒後以 `unknown` 返回。
6. 在 Splex 以外的終端機 App 執行 `"$SPLEX_CLI" task list`（用完整路徑）：結束碼 3。
7. 連開到第 6 個 CLI 任務：`limit_reached`，結束碼 1。
8. 結束 Splex 再重開：在還原的終端機執行 `splex task list`，結束碼 0。
9. 在 Splex 的 claude 裡請它「用 splex 開兩個任務，在背景等它們做完再告訴我」：Claude Code 先問授權，之後以背景執行 `wait` 並回報結果；另外觀察前景執行 `wait` 被 Bash 工具逾時結束後，再呼叫一次是否正常。
10. 在 Debug 版執行中重新建置（`./Scripts/dev.sh build`），再執行 `splex task list`：回正常結果或 `unsupported`，App 不崩潰。
11. 在正式版的終端機執行 `./Scripts/dev.sh run` 啟動 Debug 版：Debug 版終端機的 `$SPLEX_SOCKET` 指向 Debug 版，正式版的 `splex` 仍正常。
12. `./Scripts/dev.sh install` 之後，正式版的 `Contents/Helpers/splex` 存在且簽章有效。
13. 驗收完丟棄驗收用的任務，清掉 worktree 與 branch。

### 9.1 2026-10-24 實機驗收結果（Debug 版，14124b2）

這台機器沒有螢幕錄製與輔助使用權限，所以改由 Workspace 的預設指令在真的 Splex 終端機裡執行驗收腳本，把結果寫到暫存檔；需要外部呼叫時，用那個終端機的 token 執行 `Contents/Helpers/splex`（同一條 socket 與憑證路徑）。驗收用暫存的 git repo，Debug 版資料先備份，結束後還原並以 shasum 比對一致。

| 步驟 | 結果 |
|---|---|
| 1 建置 | 通過：`xcodebuild -list` 有 `splex-cli`；`Splex.swiftmodule` 與 `SplexCLI.swiftmodule` 並存；`Contents/Helpers/splex` 存在，`codesign --verify --deep` 通過（ad-hoc） |
| 2 環境 | 通過：`SPLEX_SOCKET` 指向 `dev.splex.Splex.debug/control/control.sock`；`control/` 0700、`control.sock` 0600；token 64 碼；Workspace 設定的假 `SPLEX_SESSION_TOKEN` 被覆蓋；Workspace 設定的 `/custom/bin` 保留在 PATH；login shell 的 `path_helper` 把系統目錄排到前面，Helpers 仍在 PATH，`command -v splex` 找得到 |
| 3 開任務 | 通過：`task new --prompt-file -` 結束碼 0，輸出 `agent starting`、`reason claude 尚未啟動`；畫面與焦點未經目視（沒有螢幕權限），由 `SidebarTaskTooltipTests.testCLITaskKeepsSelectionAndFocus` 涵蓋 |
| 4 list／status／wait | 通過：`list`、`status`、`--json` 正常。使用者信任資料夾後，`trust-check` 的 claude 寫完短文（登記檔 18:27:49 idle），`status` 讀到 `idle`。第 9 步實測：essay-b 在 18:32:15.55 變 idle，`wait` 在 18:32:15.98 返回（0.43 秒）；essay-a 18:32:12.83 idle，1.5 秒內讀到。另外實測到「太早返回」保護：essay-a 剛啟動時短暫讀到 idle（從沒看過 running、未滿 15 秒），`wait` 沒有返回 |
| 5 信任資料夾 | 通過：新 worktree 的 claude 卡在信任對話框時**不寫** `~/.claude/sessions/<pid>.json`，狀態為 `unknown`；`wait --timeout 150` 在 30 秒時以結束碼 0 返回並附上原因（第 10 節的待驗證事項因此確認） |
| 6 Splex 以外 | 通過：沒有憑證時結束碼 3（訊息為第 5 節的「沒有可用的 Splex 服務」）；錯誤 token 為 `unauthorized`、結束碼 1 |
| 7 上限 | 通過：預先放入 5 個 CLI 任務，第 6 個回 `limit_reached`、結束碼 1，訊息逐列列出 5 個任務 |
| 8 重開 App | 通過：還原的終端機拿到新 token，`task list` 結束碼 0 |
| 9 claude 實際使用 | 通過：使用者在 Debug 版的 claude 裡要求「用 splex 開兩個任務並在背景等」。claude 先讀 `splex --help`、`splex task --help`；執行 `splex task new` 前 Claude Code 先詢問授權，使用者允許後，用 `--prompt-file - <<'EOF'` 開出 essay-a、essay-b，以 `run_in_background` 執行 `splex task wait`，返回後回報兩個都是 idle、結束碼 0。這次子任務沒有出現信任資料夾對話框，所以「unknown 時請使用者處理」的說明沒有被觸發（unknown 的返回行為見第 5 步） |
| 10 執行中重建 | 通過：`dev.sh build` 後 `task list` 結束碼 0，App 未崩潰 |
| 11 從正式版啟動 Debug 版 | 未驗：目前的正式版還沒有這個功能，終端機沒有 `SPLEX_*` 可繼承；由 `InheritedSessionEnvironmentTests` 涵蓋 |
| 12 install | 通過：正式版正在執行（裡面有其他 session），所以用 `SPLEX_INSTALL_DIR=<暫存目錄> ./Scripts/dev.sh install` 走同一條 Release 建置與 `ditto` 安裝。安裝後 bundle id 為 `dev.splex.Splex`，`Contents/Helpers/splex` 存在，`codesign --verify --strict`（helper）與 `--deep --strict`（App）通過，`splex --version` 印出協定 1，只連結 Foundation 與系統 Swift 函式庫。`~/Applications/Splex.app` 未動 |
| 13 清理 | 完成：worktree、branch、token 檔都已刪除，Debug 資料還原 |

另外觀察到：
- 結束 App 時 `control.sock` 會被刪除，只留 `control.lock`。
- App 被強制結束（SIGTERM，沒有走 `applicationWillTerminate`）後殘留的 `control.sock`，下次啟動會被清掉重建。
- 驗收腳本把終端機的指令換掉後，App 結束時會跳出既有的「仍有程式在執行」確認框；這是原本的行為，與本功能無關。

## 10. 風險、已知限制與待驗證事項

**待驗證**

- **手寫 pbxproj 新增 target**：synchronized group 同時屬於兩個 target、Copy Files 階段與簽章；驗證方式見 9 第 1 步。
- **libghostty 的環境變數合併**：`TerminalSessionConfiguration.environment` 會覆蓋同名變數（現有註解如此），PATH 以 9 第 2 步確認。
- ~~**信任資料夾對話框**~~：2026-10-24 確認對話框期間不寫 `~/.claude/sessions/<pid>.json`，4.3 的 `unknown` 規則照原設計生效（9.1 第 5 步）。
- **Claude Code 沙箱**：開啟沙箱時連 Unix socket 的結果。
- **App Nap**：Splex 被完全遮住數分鐘後，`wait` 返回的延遲。
- **Claude Code Bash 工具的 stdin**：`--prompt-file -` 與 heredoc 在 Bash 工具裡的行為（9 第 9 步）。

**已知限制**

- App 結束時正在建立的任務可能留下 worktree 與 branch，需要手動清理（或用 `git worktree prune`）。
- 同一個任務 Workspace 有多個 claude 時，`status`／`wait` 看的是 `claudePane` 找到的那一個（和 Sidebar 一致）。之後要改，可以在 `TaskModel` 記下第一個 PaneID（restart 時不變）。
- token 存在於終端機所有子程序的環境中，直到終端機結束。

**其他風險**

- **Swift 6 嚴格並行**：socket 在背景佇列、handler 在主執行緒，跨界的型別要是 `Sendable`。
- **Claude Code 的狀態檔不是公開規格**：`TaskAgentState` 依賴 `AgentMonitor` 的判斷，Claude Code 升級後可能改變。
- **與另一個 session 並行開發**：Inspector 工作台在同一個 main 上進行；改程式或建置前先協調，本設計不改 Inspector，也不改 `DESIGN.md`、`PRODUCT.md`、`Docs/KNOWN_ISSUES.md`、`Docs/WORKSPACE_ARCHITECTURE.md`（必要時另外協調）。

## 11. 文件

| 文件 | 改動 |
|---|---|
| `README.md` | 新增「在 Splex 裡讓 claude 開任務」：指令、`--prompt-file -` 範例、背景執行 `wait`、允許清單建議、`"$SPLEX_CLI"` 不符合 `Bash(splex task:*)` 這類規則 |
| `Docs/ROADMAP.md`、`Docs/WORKSPACE_ROADMAP.md` | Phase 3 的 CLI 項目改成「開任務、列出、查狀態、等待（完成）」；「送出指令、讀取輸出」留為之後的項目 |
| `Docs/ARCHITECTURE.md` | 新增 Control 層（端點、server、handler、token）與 CLI target；修正把 `sendText` 列為 Phase 3 CLI 依據的描述 |

## 12. 審查裁決（2026-10-23 兩隊對抗審查）

A 隊（安全與穩健）與 B 隊（精簡與可用）各自起草、查證定稿後交叉質詢，共 41 項。採用的修正已寫進上面各節；以下記錄重點與不採用的部分。

| 項目 | 裁決 |
|---|---|
| 還原的終端機拿不到 token（A1、B1、Y1，critical） | 採用：端點在啟動一開始準備好，`sessionEnvironment` 進 `WorkspaceManager.init`，還原前注入；服務與否和注入綁在一起 |
| `wait` 被 Bash 工具逾時殺掉（A2、B3，critical） | 採用斷線偵測、只回應一次、`busy`、`--help` 背景執行說明。不採用「每個 token 最多 4 筆 wait」（和 5 個名額衝突，斷線偵測已能釋放）與「多餘位元組回 bad_request」 |
| socket 目錄權限矛盾（A3、B2） | 採用 `control/` 子目錄、symlink 與擁有者檢查、自己的目錄權限不對就修正。不採用路徑過長時的替代目錄（帳號名稱要超過約 33 字元才會遇到，暫存目錄還可能被系統清掉） |
| 殘留 socket 競態、結束時誤刪（A4） | 採用 flock 與 inode 比對；不採用新增 `SPLEX_UNAVAILABLE` 變數，改由「不服務就不注入」加上 CLI 的說明 |
| `task.new` 斷線、App 結束（A5） | 採用不受斷線影響、`flush()`；不採用 `terminateLater` 等待建立完成（和既有結束確認交錯，空窗只有數秒），列為已知限制 |
| 排隊放錯層、回滾不安全（A6、A16、B8） | 採用：排隊與上限移進 `TaskManager.create`；外部搶先建立時不回滾；`selectsWorkspace` 由 origin 決定。不採用「branch 指向 baseCommit 才刪」的雙重檢查（同一基底剛分出的 branch 也成立，擋不到） |
| 停止判斷被響鈴、子代理失敗卡住；讀不到狀態一律 RUN；claude 結束的狀態（A7、A15、B4、B5、X5、Y2） | 採用：改用 `TaskClaudeState` 加 `starting`／`unknown`／`exited` 與時間規則、「太早返回」保護。不另開 `WorkspaceManager.agentStopState`，避免和 Sidebar 的判斷分家 |
| `--mine` 與 SessionID（A8、B11） | 刪掉 `--mine`；origin 保留 PaneID 與 workspaceID 供稽核；不加 revoke 掛點，改為驗證時要求終端機存活、發 token 時清掉舊項目 |
| 限制 `--repo`（A9） | 不採用（不減少有 Bash 的 claude 的能力，還會擋住正常用途）；採用允許清單只建議 list／status／wait 免問 |
| `--base` 任意 ref（A10、B6） | 採用本機 branch 與非任務 branch 的檢查 |
| 日期編號 slug 撞既有 branch（A17） | 採用 B 隊的做法：一次讀 `task/` branch 加進 existing，不逐一呼叫 git |
| 繼承的 `SPLEX_*`、token 寫進 metadata（A11、B15、B16） | 採用 |
| 測試碰到使用者環境（A12） | 採用 |
| SIGPIPE、stdin、ids 上限（A13、B7） | 採用 `SO_NOSIGPIPE`、明確的 `--prompt-file`、讀取上限、`ids` 上限；不採用 stdin 2 秒逾時（時間啟發式不可靠）與強制背景解碼 |
| 輪詢方式（A14、Y4） | 採用每輪刷新驅動加單一截止計時器；第一次判斷前先立刻刷新 |
| pbxproj 模組撞名（B10） | 採用 `PRODUCT_MODULE_NAME = SplexCLI` 與驗證步驟 |
| 範例格式、對齊、版本訊息（B12、B13） | 採用真實格式與完整 ID；改 TSV／key-value 並跳脫；`unsupported` 保留雙方版本 |
| `wait` 全部 gone（B14） | 採用：回 ok、結束碼 0 |
| 沙箱、TaskBar 空間、文件與驗收（B17、B18、B19） | 採用 |
| PATH 被覆蓋（X1） | 採用：保留使用者的 PATH，只前置 Helpers |
| 名稱限制（X2） | 採用 |
| App Nap（X3）、稽核記錄（X4）、token 說法（X6）、多個 claude（Y3） | 採用（Y3 列為已知限制） |

## 13. 實作備註（2026-10-24）

實作期間與上面設計不同、或原文沒定的決定，已直接寫回各節；這裡列出來源（Ruling 見 `.superpowers/sdd/2026-10-23-agent-cli/progress.md`）。

- Ruling 5：6.3、7 路徑衝突時由 `TaskGit.addWorktree` 刪掉 git 先建好的 branch；branch 衝突時什麼都不刪。
- Ruling 9：4.4、4.6 新增只由 CLI 產生的 `usage_error`（結束碼 2）與 `connection_failed`（結束碼 3），`--json` 下也走 stdout。
- Ruling 10：4.4、4.7 前景執行 `wait` 時，Bash 工具 `timeout` 設 600000、`--timeout` 用 540。
- Ruling 11：4.4、4.5 文字與 JSON 輸出是原範例的超集合；`list` 的 result 是 `{"tasks":[…]}`；`createdAt` 精確到秒；新增 `ControlDecodingError.unsupportedCommand`。
- Ruling 13：4.3 `TaskClaudeState.none` 時 Workspace 為 RUN → `starting`，其他（含 nil）→ `exited`；`unknown` 的 30 秒從第一次看到起算、看到其他狀態重置。
- Ruling 14：6.5 逾時計時器改為每筆 waiter 各一個。
- Ruling 15：4.6 `limit_reached` 的訊息格式；`task.new` 在獨立 Task 裡跑完（6.3）；版本檢查最先做。
- Ruling 16：5 `peerPID` 由 server 補進請求；`unauthorized`／`unsupported` 由 server 記錄。
- Ruling 17：5 稽核只記已授權的請求，未授權由 server 記。
- Ruling 18：4.4、4.5、7 先 parse 再查環境變數；回應解析失敗算結束碼 3；`ENOENT`／`ECONNREFUSED` 訊息附路徑。
- Ruling 19：6.2 結束流程拆成 `stop()` 與 `closeSocket()`；開啟者 tooltip 只加在「任務 · 狀態」那一行。
- Ruling 2：6.5 取消的等待以 `timedOut: true` 的快照完成。
- Ruling 6：6.3 回滾在不繼承取消的 `Task` 裡執行。
- Ruling 20：5 終端機結束後 token 立即失效，有測試守著。
- 最終審閱修正：4.3 `starting` 的 60 秒改從第一次看到起算；4.4 `wait` 逾時另在 stderr 印一行；4.7 與 README 加上 wait 因使用者待處理而返回的指引；`gone` 照呼叫端的拼法回；`ControlServer.start()` 失敗時關閉 socket。

## 14. 2026-12-15 新增：`task discard` 與 `--full-access`

來源：使用者 2026-12-15 定案「Claude 監督、Codex 實作」派工工作流（設計在 `~/mgc-dispatch/docs/specs/2026-12-15-codex-supervisor-workflow-design.md` 第 8 節 S2）。Supervisor（Claude）用 `splex task new --agent codex` 派任務，驗收通過、使用者核准後自己在 Splex 外用 git 合併與 push。原本的「審閱、合併與丟棄只能在畫面上操作」改成：審閱與合併仍在畫面上，丟棄多了 CLI 的收尾路徑。

**`splex task discard <ID>`**（`task.discard`，`arguments: {"id": …}`；成功的 result 是 `{"id","name","branch"}`，文字輸出 `discarded`、`name`、`branch`）

- 原因：Splex 偵測不到畫面外的合併，任務會一直計入 `TaskManager.cliTaskLimit`（整個 App 共用 5 個）。
- 效果與畫面上的丟棄相同（`TaskManager.discard`：刪 Workspace → 移除 worktree → 刪 branch → 刪紀錄）。
- 規則在 `TaskDiscarder`，比畫面嚴格（畫面會先列出會丟掉什麼讓使用者確認，CLI 沒有這一步）。依序檢查，任一條不過就拒絕，沒有強制選項（允許清單只看前綴，`--force` 會一起被放行）：
  1. `origin.paneID` 等於請求者的窗格（照 `tab close`）→ 否則 `forbidden`。使用者手動建立的任務沒有 origin，一律拒絕。
  2. `state` 是 `working` 或 `reviewing`，而且不在合併或清理中 → 否則 `not_discardable`。
  3. 先讓 `AgentMonitor` 重讀一次；agent 是 `idle`（且已過剛啟動的寬限）或 `exited` → 否則 `agent_not_stopped`。
  4. worktree 底下沒有 Tab agent（退回重做時會在任務 worktree 開 codex Tab）→ 否則 `not_discardable` 並列出 Tab agent。
  5. `TaskManager.unsettledWork`：worktree 沒有未 commit 的檔案；`task/` branch 與 worktree 的 HEAD 都沒有「既不在 `refs/heads/<基底>`、也不在任何遠端追蹤分支」的 commit（`rev-list --count <tip> --not refs/heads/<基底> --remotes`）→ 否則 `not_discardable`。用 merge 或 fast-forward 合併才看得出已合併；squash 合併會被拒絕，改由使用者在畫面上丟棄。已 push 也算收好（使用者 2026-12-15 決定）：l1-ems 的做法是任務分支 rebase 後只 push、不合併；本機的追蹤分支要跟著更新（`git push origin …` 會更新，用完整網址 push 後要 `git fetch`）。遠端分支刪掉並 prune 之後會再被當成沒收好，偏安全。
  6. git 查完後在 MainActor 上把 1–4 再檢查一次，通過就直接丟棄。
- 清理中途失敗：回 `git_failed`，任務停在 `cleanupFailed`、仍佔名額，請使用者到畫面上重試；之後 CLI 再丟會被第 2 條擋下。
- 新錯誤碼 `not_discardable`（舊版 CLI 讀到不認得的錯誤碼時當成 `internal`，訊息照常顯示）。協定版本仍是 2。
- 誰能丟：判斷依據是開任務那一格的窗格 ID（`origin.paneID`），不是 claude session 或 token。同一格重開 claude、結束 Splex 或重開機後還原的窗格、拖到別的 Workspace 都還算；關掉那一格改在新窗格開 supervisor 就不算，由使用者在畫面上丟棄（使用者 2026-12-15 決定維持）。
- 稽核：新增 `task.discard` 一筆（requester、opener、peer、name、agentType、branch、outcome）。
- 允許清單建議加上 `Bash(splex task discard:*)`。

**`--full-access`**（`task new`、`tab new` 共用的旗標，只能搭配 `--agent codex`）

- 原因：使用者決定 Codex 在任務 worktree 要能跑 Docker、連網、commit，而且 codex 卡在授權畫面時 Splex 看不出來。範圍是「只給這套工作流派出的任務」，所以做成 CLI 旗標，由 supervisor skill 明確帶上；不做成 App 設定（會影響所有 CLI 開的 codex），也不一律帶上。
- 效果：codex 以 `codex --dangerously-bypass-approvals-and-sandbox -c "$SPLEX_CODEX_TRUST" -- "$SPLEX_TASK_PROMPT"` 啟動（`CodexFolderTrust.fullAccessLaunchCommand`），信任目錄的設定照舊。
- 線上：`arguments.fullAccess` 只在 true 時寫出，缺少時是 false；舊版 App 會忽略它，照一般權限啟動。App 端再檢查一次，claude 帶 `fullAccess` 回 `bad_request`。
- 稽核：`task.new`／`tab.new` 加記 `fullAccess=`。
