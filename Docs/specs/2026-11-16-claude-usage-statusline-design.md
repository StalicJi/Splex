# Claude 用量一鍵接上 statusline 設計

> 狀態：設計已由使用者逐段確認（2026-11-16，brainstorming）。尚未實作。

## 1. 目的

Splex 底部狀態列的 Claude 用量（5h／7d）只讀 `~/.claude/splex-usage.json`，這個檔目前要靠使用者自己寫 statusline 腳本產生。沒設定過 statusline 的新使用者，Claude 那段永遠沒有資料，也不知道為什麼。

Claude Code 只在執行 statusline 時把 `rate_limits` 交給外部程式（本機其他檔案都沒有用量；`api/oauth/usage` 是未公開 API 又要讀登入憑證，不採用）。所以這份設計讓 Splex 自己幫使用者接上 statusline：按一次、同意後，Splex 改好 `~/.claude/settings.json`，之後用量就會出現。

成功的樣子：

- 從沒設定過 Claude Code 的新使用者，在狀態列看到「啟用用量」，按下、確認，下一次 claude 回應後就看得到 5h／7d。
- 已經有自己 statusline 的使用者接上後，claude 裡看到的狀態列一模一樣。
- 不需要終端機、不需要 `jq`；隨時可以在設定頁中斷連接，還原成原本的設定。

## 2. 範圍

**包含**

- 狀態列與設定頁的啟用入口、確認視窗、各狀態的提示（第 4 節）。
- 改寫與還原 `~/.claude/settings.json` 的 `statusLine`（第 5 節）。
- 轉接腳本 `~/.claude/splex-statusline.sh`（第 6 節）。
- CLI 子指令 `splex usage record-claude`，以及把用量解析、合併規則搬到 `Shared/` 讓 App 與 CLI 共用（第 7 節）。
- 相關文案、說明面板、DESIGN.md 更新（第 10 節）。

**不包含**

- 改走 `api/oauth/usage` 或讀 Claude Code 登入憑證。
- 專案層級 `.claude/settings.json`、`.claude/settings.local.json` 與公司派發的 managed settings 的 `statusLine`（見第 11 節）。
- Codex 用量（本來就直接讀 `~/.codex/sessions`，不受影響）。
- 自動移除使用者自己 statusline 腳本裡寫快照的那段（例如作者本機 `~/.claude/statusline.sh` 的 jq 合併；接上後兩邊都寫，有合併規則不會出錯）。

## 3. 已拍板的決定

| # | 決定 | 原因 |
|---|---|---|
| 1 | 走 statusline，不打用量 API | statusline 是有文件的官方介面；API 未公開、要讀憑證與連網，Splex 給別人用時有政策風險 |
| 2 | 入口：狀態列 Claude 段的「啟用用量」＋設定頁按鈕，兩處共用同一個確認視窗 | 新手不一定會找設定頁；狀態列就在看得到用量的地方 |
| 3 | 改 `settings.json` 之前一定要使用者在確認視窗按「啟用」 | 這是使用者的全域設定 |
| 4 | 已有 statusline 時用轉接方式保留：原本的指令照跑，輸出與結束碼都用原本的 | 使用者看到的 claude 狀態列不變 |
| 5 | 寫回 `settings.json` 時重新產生整份 JSON（key 排序、兩格縮排），只改 `statusLine`，內容不變；同時留備份 | 只改一段文字要自己處理 JSON 跳脫與巢狀，出錯風險高；Claude Code 自己改設定時也會重寫整份 |
| 6 | 轉接腳本放 `~/.claude/splex-statusline.sh`，Debug 版與正式版共用一份 | 路徑固定，`settings.json` 不必跟著 App 換位置 |
| 7 | 腳本記的 CLI 路徑失效時才由啟動中的 Splex 換成自己的 | Debug 版與正式版不會輪流改寫 |
| 8 | 快照合併沿用 2026-11-16 加的 `AgentUsageWindow.fresher` 規則，App 與 CLI 共用 | 多個 claude 視窗同時寫時不會退回舊數字 |
| 9 | 按「不要」後狀態列不再提示，設定頁按鈕仍在 | 不打擾，但隨時找得到 |

## 4. 狀態與提示

`ClaudeUsageConnection.state()` 依序判斷，第一個符合的就是目前狀態：

| # | 狀態 | 判斷方式 | 狀態列 Claude 段 | 設定頁「狀態列用量」 |
|---|---|---|---|---|
| 1 | 沒有 Claude Code | `~/.claude` 資料夾不存在 | 不顯示 | 「沒有偵測到 Claude Code」 |
| 2 | 已接上、有資料 | `statusLine.command` 是 Splex 的指令、轉接腳本存在，快照讀得到 | 正常顯示數字 | 「已接上」＋「中斷連接」 |
| 3 | 已接上、還沒資料 | `statusLine.command` 是 Splex 的指令、轉接腳本存在，快照讀不到 | `5h —  7d —`，tooltip：「已接上，claude 下一次回應後就會出現用量。只有 Pro／Max 訂閱有用量。」 | 同一段說明＋「中斷連接」 |
| 4 | 被別人改掉 | 有 Splex 的接上紀錄（第 5.1 節的原始設定檔），但 `statusLine.command` 已經不是 Splex 的指令；或指令是 Splex 的、轉接腳本卻不見了 | 有快照就照常顯示（停住後超過 10 分鐘變淡），tooltip 加一句「statusline 已被改掉，到設定頁重新接上」 | 「statusline 已被改掉」＋「重新接上」 |
| 5 | 自己的 statusline 在寫 | 沒有 Splex 的接上紀錄，但快照讀得到 | 正常顯示數字，不顯示任何提示 | 「目前由你自己的 statusline 提供」＋「接上 Claude Code」（可選） |
| 6 | 還沒接上 | 以上都不符合 | 沒按過「不要」時：Claude 圖示＋淡色「啟用用量」按鈕，tooltip：「讓 Splex 接上 Claude Code 的 statusline，就能在這裡看到 5 小時與每週用量」；按過「不要」時不顯示 | 「接上 Claude Code」按鈕＋一句說明 |

- 狀態列只在使用者勾選了 Claude 用量時才顯示上述內容（沿用 `AgentUsagePreferences`）。
- 按「啟用用量」或「接上 Claude Code」都跳同一個確認視窗（第 4.1 節）；「重新接上」也是。
- 「不要」記在 `UserDefaults`（key `SplexClaudeUsagePromptDismissed`），只影響狀態列的提示。
- 狀態每次 `AgentUsageStatusView.refresh` 時重新判斷，設定頁開啟時與按完按鈕後也重新判斷。

### 4.1 確認視窗

`NSAlert`，文字如下（實作時可微調用字，資訊不能少）：

- 標題：「讓 Splex 接上 Claude Code 的狀態列？」
- 內文：
  - 「Splex 會修改 ~/.claude/settings.json 的 statusLine，讓 Claude Code 把 5 小時與每週用量交給 Splex。」
  - 原本有 statusline 時加：「你原本的狀態列會照常顯示。」
  - 「改之前會備份成 settings.json.splex-backup，之後可以在 Splex 設定裡中斷連接，還原原本的設定。」（沒有 `settings.json` 時只說後半句，不提備份）
  - 第 9 節查證後如果需要重開：「已經開著的 claude 要重開才會生效。」
- 按鈕：「啟用」（預設）、「不要」。

`settings.json` 已經是 Splex 的指令、只是轉接腳本不見時（狀態 4 的一種，見 5.3），接上不會改 `settings.json`，確認視窗改成：

- 標題：「讓 Splex 補回 Claude Code 的轉接腳本？」
- 內文：「~/.claude/settings.json 已經設定由 Splex 接上，但轉接腳本 ~/.claude/splex-statusline.sh 不見了，claude 的狀態列因此無法顯示。」「Splex 會重新產生這個腳本，不會修改 settings.json。」（不提備份與重開：`settings.json` 沒變，下一次 statusline 更新就會用到新腳本）
- 按鈕：「補回」（預設）、「不要」。

哪一種確認視窗、要不要提原本的狀態列與備份，都由 `ClaudeUsageConnection.connectPreview()` 決定，與 `connect()` 實際的行為一致。

接上失敗時（例如 `settings.json` 不是合法 JSON、寫入失敗）不改任何檔案，改跳錯誤視窗說明原因：

- `settings.json` 解不開：「~/.claude/settings.json 的格式無法解析，Splex 沒有修改它。修好後再試一次。」
- 原始設定檔解不開、轉接腳本也取不回原本的指令：說明為了不弄丟原本的設定沒有修改任何檔案，並指引從 `settings.json.splex-backup`（如果有）找回原本的 `statusLine`、再刪掉 `splex-statusline-original.json`。
- 其他讀寫失敗：「Splex 讀寫 ~/.claude 裡的設定檔時失敗，沒有完成修改。」附上系統的錯誤說明（不一律說是權限問題，例如也可能是磁碟已滿）。

## 5. `settings.json` 的修改與還原

只處理使用者層級的 `~/.claude/settings.json`。

### 5.1 接上

1. 讀取並解析 `settings.json`；檔案不存在時當成 `{}`。解析失敗或最外層不是物件 → 停止，回報錯誤（第 4.1 節）。
2. `statusLine.command` 已經是 Splex 的指令 → 不改 `settings.json`，視為成功（重複接上）；只有轉接腳本不見時補回腳本：`original_command` 從原始設定檔取（存 `null` 或檔案不存在 → 空字串，檔案不存在時順便存 `{"statusLine": null}`；原始設定檔解不開 → 回報錯誤，不改檔）。
3. 把目前的 `statusLine` 物件原封不動存到 `~/.claude/splex-statusline-original.json`：`{"statusLine": <原本的物件>}`；原本沒有就存 `{"statusLine": null}`。這個檔同時是「Splex 接上過」的紀錄。
4. 把整份 `settings.json` 複製成 `settings.json.splex-backup`（覆蓋舊備份；檔案不存在就不備份）。
5. 產生轉接腳本（第 6 節）。
6. 新的 `statusLine`：原本的物件，只把 `type` 設為 `"command"`、`command` 換成 Splex 的指令；`padding`、`refreshInterval` 等其他欄位保留。原本沒有就是 `{"type": "command", "command": <Splex 的指令>}`。
7. 用 `JSONSerialization`（`.prettyPrinted`、`.sortedKeys`、`.withoutEscapingSlashes`）產生整份 JSON，先寫暫存檔再換名。

Splex 的指令固定為 `sh "$HOME/.claude/splex-statusline.sh"`；判斷「是不是 Splex 的指令」：與這個字串相同，或指令字串含 `splex-statusline.sh`（例如 `sh ~/.claude/splex-statusline.sh`）。這種指令絕不記成原本的設定，否則腳本會呼叫自己。原始設定檔與備份檔的權限沿用 `settings.json`（沒有時 0600）。

### 5.2 中斷連接

1. 讀取並解析 `settings.json`（失敗 → 回報錯誤，不改檔）。
2. `statusLine.command` 還是 Splex 的指令 → 換回 `splex-statusline-original.json` 存的物件；存的是 `null` 或檔案不存在就移除 `statusLine`。檔案在但解不開、最外層不是物件或沒有 `statusLine` → 改用轉接腳本的 `original_command`，把目前 `statusLine` 的 `command` 換回它（空字串就移除 `statusLine`）；腳本也讀不到 → 回報錯誤（第 4.1 節「原始設定檔解不開」），不改任何檔案。要換回的指令本身也是 Splex 的指令（舊版紀錄可能記成這樣）→ 移除 `statusLine`，不換回一個指向即將刪除的腳本的指令。寫法同 5.1 第 7 步。
3. 已經不是 Splex 的指令 → 不動 `settings.json`（使用者或其他工具後來改過，不能蓋掉）。
4. 刪除 `splex-statusline-original.json`、`splex-statusline.sh`、`splex-usage.json`。備份檔保留。

刪掉快照是為了讓狀態判斷回到第 6 種（還沒接上），而不是停在第 5 種顯示舊數字；使用者自己的 statusline 若也在寫快照，下一次寫入後會回到第 5 種。

### 5.3 重新接上（狀態 4）

狀態 4 有兩種來源，「重新接上」的做法不同：

- **`statusLine` 被改成別的指令**：等同先刪除舊的接上紀錄再照 5.1 接上；被改掉之後的 `statusLine` 成為新的「原本設定」，接上後照樣保留它的輸出。確認視窗用 4.1 的一般版本。
- **`statusLine` 還是 Splex 的指令，但轉接腳本不見了**（例如清理 `~/.claude` 時刪掉，或 `settings.json` 從別台電腦同步過來）：走 5.1 第 2 步，只補回腳本；`settings.json` 與原始設定檔都不動，舊的接上紀錄保留。確認視窗用 4.1 的「補回轉接腳本」版本。

## 6. 轉接腳本

Splex 產生 `~/.claude/splex-statusline.sh`，內容範例：

```sh
#!/bin/sh
# 由 Splex 產生，請不要手動修改；中斷連接請到 Splex 設定。
# Claude Code 每次更新狀態列時執行：先把輸入交給 Splex 記錄用量（背景執行，不拖慢狀態列），
# 再原封不動交給原本的 statusline，輸出與結束碼都用原本的。
splex_cli='/Applications/Splex.app/Contents/Helpers/splex'
original_command='sh /Users/someone/.claude/statusline.sh'

# 原本的指令若又執行這支腳本，第二層直接結束，避免無限遞迴。
[ -n "$SPLEX_STATUSLINE_ACTIVE" ] && exit 0
SPLEX_STATUSLINE_ACTIVE=1
export SPLEX_STATUSLINE_ACTIVE
# $(...) 會吃掉結尾的換行：多讀一個 x 再拿掉，原本的 statusline 收到的輸入才會一模一樣。
input=$(cat; printf x)
input=${input%x}
if [ -x "$splex_cli" ]; then
  printf '%s' "$input" | "$splex_cli" usage record-claude >/dev/null 2>&1 &
fi
[ -n "$original_command" ] || exit 0
printf '%s' "$input" | sh -c "$original_command"
```

- `splex_cli` 是產生腳本時的 `Bundle.main` 裡 `Contents/Helpers/splex` 的絕對路徑；`original_command` 是原本的 `statusLine.command`（沒有就是空字串）。兩者都用單引號包住，內容裡的 `'` 轉成 `'\''`。
- 原本沒有 statusline 時腳本不輸出任何東西，claude 的畫面和接上前一樣。
- CLI 不存在或失敗時只略過記錄，原本的 statusline 照常。
- Splex 啟動時：腳本存在、且腳本裡的 `splex_cli` 不存在或不可執行 → 用目前的 CLI 路徑重新產生腳本（`original_command` 從 `splex-statusline-original.json` 取）。路徑還有效就不動。腳本不存在、`settings.json` 卻是 Splex 的指令時，也照 5.1 第 2 步補回腳本。以上都只在目前的 CLI 路徑可執行時做。

## 7. CLI：`splex usage record-claude`

- 從 stdin 讀 Claude Code 傳給 statusline 的 JSON（上限沿用 `ControlProtocol.maxPromptBytes` 的讀法）。
- 沒有 `rate_limits` 或兩個區間都沒有 → 不寫檔，結束碼 0。
- 讀取現有快照，5h、7d 各自用 `AgentUsageWindow.fresher` 合併；`updated_at` 只在傳入的數字至少有一個區間被採用時更新成現在（與 `AgentUsage.keepingFresher` 同一條規則）。
- 寫入格式不變：`{"updated_at": 秒, "rate_limits": {"five_hour": {...}, "seven_day": {...}}}`，先寫暫存檔再換名；合併結果和現有內容一樣就不寫。
- 不需要 `SPLEX_SOCKET`／`SPLEX_SESSION_TOKEN`，在 Splex 以外的終端機也能跑。`ControlCommandLine.parse` 新增一種本機執行的結果（例如 `.local(LocalCommand)`），`SplexCommand.run` 遇到它就直接在本機處理，不連 Splex 服務。
- 快照路徑預設 `$HOME/.claude/splex-usage.json`；測試時用環境變數 `SPLEX_CLAUDE_USAGE_FILE` 覆寫。
- `splex --help` 列出這個子指令，說明「給 Claude Code statusline 用，平常不需要手動執行」。

### 7.1 搬到 `Shared/`

CLI 只編譯 `Shared/`。把下列內容從 `Workspace/AgentUsage.swift` 搬到 `Shared/AgentUsageSnapshot.swift`（檔名實作時可調整）：`AgentUsageWindow`（含 `fresher`）、Claude 快照的解析，以及新增的「合併並產生快照 JSON」函式。`AgentUsageProvider`、`AgentUsage`、Codex 解析與 `AgentUsageReader` 留在 App 端。

## 8. 架構

| 元件 | 位置 | 責任 |
|---|---|---|
| `ClaudeUsageConnection` | `Workspace/` | 對外只有 `state()`、`connect()`、`disconnect()`、`repairScriptIfNeeded()`；內部處理 `settings.json`、原始設定檔、備份與轉接腳本。路徑（home）與 CLI 路徑可注入，測試指向暫存目錄 |
| `ClaudeUsageConnectionPrompt` | `UI/` | 確認視窗與錯誤視窗；狀態列與設定頁共用 |
| `AgentUsageStatusView` | `UI/` | 依 `state()` 顯示第 4 節的內容與「啟用用量」按鈕 |
| `SettingsWindowController` | `UI/` | 用量區塊加上狀態說明與按鈕，取代現在「需要 statusline 寫出 …」的固定說明 |
| `AppDelegate` | `App/` | 啟動時呼叫 `repairScriptIfNeeded()` |
| `splex usage record-claude` | `Shared/`＋`Tools/SplexCLI/` | 第 7 節 |

## 9. 實作時要先查證

- 已經開著的 claude 在 `settings.json` 改了之後，是馬上改用新的 `statusLine`，還是要重開。結果決定確認視窗與狀態 3 的 tooltip 要不要加「已開著的 claude 要重開才會生效」。
  - 結果（2026-11-16，Claude Code 2.1.325）：未能查證。實作時的自動化不允許修改使用者真正的 `settings.json`，先保守加上這句提示；實機驗收（計畫 Task 8）時確認，若會即時生效再拿掉。
- Claude Code 等 statusline 輸出的時間限制：確認背景執行的 CLI 不會讓狀態列被判定逾時。
  - 結果：CLI 的 stdout／stderr 都導到 `/dev/null`，背景程序不佔用 statusline 的輸出管線，腳本不等它結束。
- statusline 程序結束後，Claude Code 會不會連同背景的 CLI 一起結束（例如結束整個 process group）。會的話改成前景執行 CLI（Swift 執行檔啟動約幾十毫秒），並量測對狀態列更新的影響。
  - 結果（旁證）：使用者現有的 statusline 腳本用同樣方式（`>/dev/null 2>&1 &`）在背景執行 context-guard，它寫的狀態檔持續更新，背景程序沒有被結束。維持背景執行；實機驗收時以快照檔是否更新再確認一次。

## 10. 文件與文案

要一起更新，不能留下「需要自己寫 statusline」的舊說法：

- `UI/SettingsWindowController.swift`：用量說明（目前第 67 行）與讀不到時的原因（第 307 行）。
- `UI/StatusLegendWindowController.swift`：說明面板的「5h 34%」那列（第 126 行）。
- `Workspace/AgentUsage.swift` 開頭的資料來源註解、`UI/AgentUsageStatusView.swift` 的 `staleInterval` 註解。
- `DESIGN.md` 第 281 行附近的設定視窗用量提示。改之前先跟同時在改 DESIGN.md 的 session 協調。
- `README.md` 加一段：如何在 Splex 裡接上 Claude 用量、會改到哪些檔案、如何還原。

## 11. 已知限制

- 專案層級或 managed settings 的 `statusLine` 會蓋過使用者層級，那些專案裡的 claude 不會跑轉接腳本，數字不會更新（會停住、變淡）。Splex 無法得知每個專案的設定，不另外偵測。
- 只有 Pro／Max 訂閱的 Claude Code 會傳 `rate_limits`；用 API key 的使用者接上後也不會有數字（狀態 3 的 tooltip 有說明）。
- 有 claude 在跑才會更新；全部關掉後數字停在最後一次。
- 多個 claude 視窗同時寫快照時，可能漏掉一次比較新的數字，下一次更新會補回來，不會退回舊數字。
- 依賴 Claude Code statusline 輸入的 `rate_limits` 欄位格式；Claude Code 改版若調整，要跟著改解析。

## 12. 測試

全部在暫存目錄的假 HOME 裡跑，不碰真正的 `~/.claude`。

**`ClaudeUsageConnectionTests`**

- 原本沒有 `statusLine`：接上後 `statusLine` 是 Splex 的指令、原始設定檔存 `null`、腳本的 `original_command` 是空字串；中斷連接後 `statusLine` 被移除，其他設定不變。
- 原本有 `statusLine`（含 `padding`、`refreshInterval`）：接上後保留這些欄位、只換 `command`；中斷連接後完全還原。
- 其他設定的內容在接上與中斷連接前後都相同（比對解析後的物件）。
- 重複接上不改變任何檔案。
- `settings.json` 不存在：接上後產生只有 `statusLine` 的檔案。
- `settings.json` 不是合法 JSON：接上回報錯誤，檔案內容一個 byte 都沒變，也沒有產生腳本與原始設定檔。
- 接上後 `statusLine` 被別人改掉：`state()` 是狀態 4；中斷連接不動 `settings.json`，只刪 Splex 的檔案。
- 備份檔內容等於接上前的 `settings.json`。
- `state()` 的六種狀態各一個案例。
- `repairScriptIfNeeded()`：腳本裡的 CLI 路徑失效時換成新的；有效時不改寫（比對修改時間）。
- 原本的指令含單引號時，產生的腳本仍正確（用 `sh` 實際執行驗證）。

**轉接腳本（用 `sh` 實際執行）**

- 原本的 statusline 是 `printf hello` 之類的指令：輸出照常、結束碼相同。
- 原本沒有 statusline：沒有輸出、結束碼 0。
- CLI 路徑不存在：原本的輸出照常。
- CLI 存在時，快照檔被寫入（等背景程序結束後檢查）。

**CLI（`SplexCLIEndToEndTests` 或新的測試類別）**

- 傳入有 `rate_limits` 的 JSON：寫出正確格式的快照。
- 傳入舊 session 的數字：快照不退回、`updated_at` 不變。
- 沒有 `rate_limits`：不建立檔案，結束碼 0。
- 不設 `SPLEX_SOCKET` 也能執行。

**UI**

- 狀態 6：狀態列顯示「啟用用量」；寫入「不要」的設定後不再顯示。
- 狀態 3：顯示 `5h —  7d —`，tooltip 含「已接上」。
- 設定頁在各狀態顯示對應的說明與按鈕文字。
- 確認視窗的按鈕與內文（把 `NSAlert` 的建立抽成可測的函式，不實際跳出視窗）。

**實機驗收**

- 用全新的 macOS 使用者帳號（或備份後清空 `~/.claude/settings.json` 的 `statusLine`）：按狀態列「啟用用量」→ 確認 → 開 claude 問一句 → 狀態列出現數字。
- 原本有自訂 statusline 的帳號：接上後 claude 的狀態列外觀不變；中斷連接後 `settings.json` 的 `statusLine` 與接上前相同。
