# 審閱意見送回 claude 設計

日期：2026-10-21
狀態：已實作（實作計畫 `Docs/plans/2026-10-21-review-feedback.md`）；2026-10-22 Debug 版實機驗收完成（見 9.1）

## 1. 目的

任務一條龍（`2026-10-18-task-pipeline-design.md`）的審閱畫面目前只有三條路：繼續修改、合併、丟棄。最常見的情況其實是「大致可以，但這幾個地方要改」，現在只能按「繼續修改」回到終端機，憑記憶打字描述檔名與行號，描述不準時 claude 容易改錯地方。

這份設計讓使用者在審閱畫面的 diff 上直接對某一行或某幾行留意見，寫完一次貼過去：Splex 把所有意見整理成一段帶檔名、行號與程式碼原文的 prompt，貼進任務的 claude 輸入框（不按 Return），任務回到進行中，由使用者確認後自己按 Return 送出。審閱 → 修改 → 再審閱可以一直循環，不必離開審閱畫面去組織文字。

**成功標準**

- 在審閱畫面雙擊 diff 的某一行，或選取幾行後用右鍵選單，就能寫一則意見；同一次審閱可以在不同檔案留多則。
- 按「貼到 claude」後，一段可直接照做的修改指示出現在 claude 的輸入框，畫面切回任務的終端機並取得焦點；使用者按 Return 才送出。
- claude 正在等授權或回答問題時，不會把意見誤送進那個對話框。
- Git 歷史的 diff 行為完全不變，不出現留言功能。

## 2. 範圍

**包含**

- 任務審閱畫面（`TaskReviewViewController`）的「逐檔」與「全部」兩種檢視都能留意見。
- 意見清單：查看、跳到該行、修改、刪除。
- 組成 prompt、檢查 claude 狀態、以 bracketed paste 貼進任務的 claude 輸入框；不自動按 Return。
- 有未貼上的意見時離開審閱或合併，先確認。

**不包含**

- 意見持久化：意見只存在記憶體，貼上或離開審閱就清掉，重開 App 不保留。（已由 2026-10-23 功能整合設計 C3 取代：意見在貼上成功、丟棄任務、合併時確認丟掉才清；重開 App 仍不保留）
- claude 以外的 agent（Codex 等）；任務目前也只用 claude 啟動。
- 在 diff 行之間直接顯示意見內文（需要可變列高，改動 `GitDiffView` 太大）；本版只在行號欄標記，內文看意見清單。
- Git 歷史畫面的留言。
- 替使用者按 Return 送出：輸入框裡可能有使用者打到一半的文字，要讓使用者看過再送。
- 確認 claude 真的收到並開始處理（貼上是單向輸入）。

## 3. 互動流程

```
審閱中 ──雙擊行／右鍵「加入意見…」──▶ 編輯意見（popover）──儲存──▶ 審閱中（意見 N 則）
   │                                                                   │
   │                                                       按「貼到 claude」
   │                                                                   ▼
   │                                                     檢查 claude 窗格與狀態
   │                                                     ├─ 可以貼 ─▶ 貼上 prompt（不按 Return）
   │                                                     │            清空意見、回到進行中、切到終端機
   │                                                     │            使用者看過後自己按 Return
   │                                                     └─ 不能貼 ─▶ 說明原因，意見保留
   │
   └─ 繼續修改／Esc／合併…／丟棄…（有未貼上意見）──▶ 確認「丟掉 N 則意見？」
```

### 3.1 留意見

- **單行**：雙擊 diff 的某一列（hunk 標頭除外）。
- **多行**：拖選或 Shift 點選幾列，在選取範圍上按右鍵，選「加入意見…」。右鍵單一列也有同一個選項。
- 跳出錨定在該列的 `NSPopover`：上方一行顯示 `路徑 第 N 行` 或 `第 N–M 行`，下方是多行文字框。⌘↩ 儲存、Esc 取消；內容空白時「儲存」不能按。
- 點 popover 外面關閉時保留草稿：下次在同一個位置新增（或打開同一則意見）時帶回；按「取消」或 Esc 丟掉草稿，儲存後清掉，離開審閱時全部清空。
- 已經有意見的列，雙擊（或右鍵單一列）會打開那則意見編輯，不會新增第二則；並排時只看新意見會錨定的那一側（3.2），點左欄的刪除行不會打開右欄新增行的意見。選取多列時一律新增。
- 有意見的列在行號欄畫一個小標記（`text.bubble` SF Symbol，沿用強調色），選取或捲動時都看得到。

### 3.2 對應到哪一側的行號

| 情況 | 錨定的行 |
|---|---|
| 單欄，選取範圍內有新側的行 | 新側（新增或未修改的行），行號是 worktree 目前的行號 |
| 單欄，選取範圍只有刪除的行 | 舊側，行號是分岔點版本的行號，標成「已刪除」 |
| 並排，點在右欄 | 新側；選取範圍沒有新側的行（只有刪除）時改用舊側 |
| 並排，點在左欄 | 選取範圍含刪除的行時用舊側；只有未修改的行時用新側（兩側內容相同，新側行號才是 worktree 目前的位置）；只有補齊塊時用新側 |
| rename | 路徑用新路徑；舊側意見另外附上舊路徑 |

行號範圍取選取列中該側的最小與最大行號；不連續的選取（⌘ 點選）只取最小到最大的區段，中間的列一併引用。

### 3.3 意見清單

- 摘要列在「重新整理」左邊多一個「意見 (N)」按鈕，N 為 0 時隱藏；旁邊是「貼到 claude」按鈕（N 為 0 時不能按）。
- 按「意見 (N)」跳出 popover 清單，每則一列：`路徑:行號`、意見前兩行。點一列會切到該檔案並捲到那一行；列尾有「編輯」「刪除」。
- ⌘R 重新整理後意見保留。若錨定的行號在新的 diff 裡找不到相同的程式碼原文，標記改成灰色並在清單顯示「位置已變動」，仍然會一起貼上（prompt 裡附的是留言當時的原文，claude 依原文找得到位置）。
- 只有已載入 diff 的檔案能判斷位置是否變動；其他檔案顯示為一般狀態。

### 3.4 貼到 claude

按「貼到 claude」（快捷鍵 ⌘↩，焦點在意見 popover 以外時）：

1. 找出任務的 claude 窗格（3.5）。
2. 依 claude 狀態判斷能不能貼（3.6）。
3. 組成 prompt（第 4 節），以 bracketed paste 貼進該窗格。不送 Return：大量貼上在 Claude Code 會收成 `[Pasted text #1 +N lines]`，內容完整；使用者確認輸入框後自己按 Return。
4. 清空意見，呼叫 `TaskManager.resumeWork`，切到任務的終端機並讓該窗格取得焦點，使用者直接按 Return 就能送出。

### 3.5 找任務的 claude 窗格

在任務的 Workspace（`TaskModel.workspaceID`）裡，依下列順序取第一個 `codingAgent == .claude` 的 live session：

1. 目前 Tab（`selectedTabID`）的作用中窗格（`activePaneID`）。
2. 目前 Tab 的其他窗格。
3. 其他 Tab 的窗格，依 Tab 順序。

一個都沒有時（claude 已結束，或使用者在 shell 裡）不貼上。說明「這個任務沒有執行中的 claude」，並提供「複製意見」，把同一段 prompt 放進剪貼簿，讓使用者自己貼。

### 3.6 依 claude 狀態判斷

狀態來自 `AgentMonitor.activity(for:)`（讀 Claude Code 的 `sessions/<pid>.json`）。

| 狀態 | 處理 | 原因 |
|---|---|---|
| `idle` | 直接貼上 | 輸入框空著等使用者輸入 |
| `busy` | 不貼上，說明「claude 正在工作，等這一輪結束再貼」，意見保留 | Claude Code 忙碌時輸入框的行為（排隊、中斷）隨版本不同，不依賴它 |
| `waiting(_)` | 不貼上，說明「claude 在等你：<waitingFor>，先回到終端機處理」 | 這時接收輸入的是授權或問答對話框，貼上的文字可能被當成選項按鍵 |
| 讀不到狀態（舊版 Claude Code，或 monitor 還沒讀到） | 確認「無法確認 claude 是否閒置，仍要貼上？」 | 不擋住使用者，但讓使用者知道風險 |

貼上前再讀一次狀態（`AgentMonitor.refresh`），不使用輪詢的舊值，縮小「剛好開始忙」的時間差。

### 3.7 有未貼上意見時

| 動作 | 處理 |
|---|---|
| 繼續修改、Esc | 確認「丟掉 N 則未貼上的意見？」，按「丟掉」才離開 **（已由 2026-10-23 功能整合設計 C3 取代：離開審閱不再丟掉意見也不再詢問，只有合併會問）** |
| 合併… | 確認「丟掉 N 則未貼上的意見？」，按「丟掉」才打開合併 sheet；合併被擋下、取消或失敗而仍在審閱中時，意見保留 **（已由 2026-10-23 功能整合設計 C3 調整：合併仍是唯一會問的離開方式，確認文字改成「合併會結束任務，N 則意見還沒貼，要丟掉嗎？」，按「丟掉」才繼續）** |
| 丟棄… | 沿用丟棄任務的確認，意見一併丟掉，不再另外問 |
| 切到其他 Workspace | 審閱畫面沒有關閉，意見保留 |
| 開 Git 歷史 | 審閱與 Git 歷史互斥，開 Git 歷史會結束審閱；有未貼上的意見時先確認「丟掉 N 則未貼上的意見？」，取消則不開 Git 歷史 **（已由 2026-10-23 功能整合設計 C3 取代：離開審閱不再丟掉意見也不再詢問，只有合併會問）** |
| 結束 App | 不另外確認，意見遺失（範圍已排除持久化） |

開 Git 歷史的處理是 2026-10-21 實作時決定的：既有的任務一條龍讓審閱與 Git 歷史互斥，所以不能像切換 Workspace 那樣保留審閱畫面。

## 4. Prompt 格式

```
請依照以下 code review 意見修改這個 worktree 的程式碼。
行號是審閱當時的位置；如果已經變動，以引用的程式碼為準。

1. UI/TaskBarView.swift 第 88–90 行
   > statusLabel.textColor = .red
   > statusLabel.font = .systemFont(ofSize: 11)
   > statusLabel.stringValue = text
   改用設計系統的警告色，不要寫死顏色。

2. Workspace/TaskGit.swift 原本第 40 行（已刪除）
   > guard !branch.isEmpty else { throw TaskGitError.emptyBranch }
   這個檢查不能拿掉，空 branch 會讓後面的 git 指令失敗。
```

規則：

- 檔案依審閱清單的順序（路徑排序），同一檔案內依行號排序後編號。
- 引用的程式碼前面加 `> `，不用 Markdown code fence，避免原文含有 ``` 時格式錯亂。
- 每則最多引用 8 行、每行最多 200 字元；超過時保留前 8 行並加一行 `> …（共 N 行）`。
- 意見內文原樣保留換行，續行縮排三格。
- 移除控制字元（`\x00`–`\x1f` 中除了 `\n`、`\t`，以及 `\x7f`）。特別是 ESC：內文或程式碼含 `ESC [ 201 ~` 會提早結束 bracketed paste，剩下的內容會被當成按鍵輸入，其中的換行就等於按了 Return。

組 prompt 是純函式，沒有副作用，方便單元測試。

## 5. 架構

相依方向維持 `UI → Workspace`、`Workspace → Terminal`（`TerminalSession` protocol）。

### 5.1 Workspace 層

| 型別 | 職責 |
|---|---|
| `ReviewComment` | 一則意見：`id`、`path`、`oldPath`（rename 時）、`anchor`、`body` |
| `ReviewCommentAnchor` | 意見錨定的位置：`side`（`.new`／`.old`）、`lines: ClosedRange<Int>`、`quotedCode: [String]`，三者總是一起出現所以包成一個型別。從選取的 `GitDiffRow` 與點選的一側建立（3.2 的規則）；也負責 ⌘R 後判斷錨點是否還對得上，以及某一列是否在錨點範圍內（畫標記用） |
| `ReviewFeedbackPrompt` | `static func make(_ comments: [ReviewComment]) -> String`：第 4 節的格式、截斷與控制字元過濾 |
| `ReviewFeedbackDelivery` | 對外唯一入口 `paste(_ prompt: String, intoTask: TaskModel, allowUnknownStatus: Bool) async -> Outcome`。內部依 3.5 找窗格、依 3.6 判斷狀態、貼上文字。`Outcome` 為 `.pasted`、`.noClaude`、`.busy`、`.waiting(String)`、`.statusUnknown`。狀態未知時由 UI 確認，再以 `allowUnknownStatus: true` 呼叫一次 |
| `ReviewCommentBook` | 依 `TaskID` 保存審閱中任務的意見（只在記憶體）。審閱畫面每次切回來都會重新載入，意見不能放在畫面上，否則切到別的 Workspace 再回來就不見了（3.7）。任務不再是審閱中（繼續修改、貼上、合併、丟棄、遺失）時清掉 |

`AgentMonitor` 的修改：新增 `refreshedActivity(for:) async`，立刻讀一次再回傳該窗格的狀態（3.6 的「貼上前再讀一次」）。目前 `refresh(completion:)` 被下一次 refresh 取代時，前一次的 completion 不會被呼叫；改成保留尚未呼叫的 completion，在取代它的那次讀完時一起呼叫，否則定時器剛好觸發時，等狀態的一方會永遠等不到。

`ReviewFeedbackDelivery` 依賴 `WorkspaceManager`（找窗格與 live session）和一個讀狀態的閉包（正式環境接 `AgentMonitor.refreshedActivity`）。貼上成功後也由它把該窗格設為作用中窗格（`WorkspaceManager.setActivePane`），UI 只需要聚焦作用中的終端機。不放進 `TaskManager`，因為 `TaskManager` 管的是 git 與任務狀態，不認識 `AgentMonitor`；回到進行中仍由 UI 在 `.pasted` 之後呼叫 `TaskManager.resumeWork`。

### 5.2 Terminal 層

`GhosttyTerminalSession` 既有的 `sendText(_:)`（以貼上的方式送出、遵循 bracketed paste、不會自動執行；目前只在具體型別上，給整合測試用）提升到 `TerminalSession` protocol。不新增送 Return 的介面。`FakeTerminalSession`（`Tests/SplexTests/FakeTerminalEngine.swift`）記錄收到的文字，供測試檢查。

### 5.3 UI 層

| 型別 | 職責 |
|---|---|
| `GitDiffView` | 新增可選的 `commenting: GitDiffCommenting?`（預設 nil，Git 歷史不設定，行為不變）。設定後：雙擊與右鍵選單交給它、行號欄畫意見標記。對外只多出「目前選取的列與點選的一側」與「重繪標記」，不知道 `ReviewComment` 的內容 |
| `GitDiffCommenting`（protocol） | `GitDiffView` 問「這一列有沒有意見」與通知「要對這些列留意見」；由審閱畫面實作 |
| `GitChangesPane`、`GitExpandedChangesList` | 把 `commenting` 傳給它們建立的每個 `GitDiffView`，並帶入該檔案的 `GitFileChange` |
| `ReviewCommentEditor` | 編輯單則意見的 popover |
| `ReviewCommentList` | 意見清單 popover |
| `TaskReviewViewController` | 讀寫 `ReviewCommentBook` 裡這個任務的意見；摘要列的「意見 (N)」與「貼到 claude」；把貼上交給外層 |
| `MainWindowController` | 持有 `ReviewCommentBook` 並傳給內容區。處理貼上：呼叫 `ReviewFeedbackDelivery`，依 `Outcome` 顯示說明或確認，成功後清掉意見、`resumeWork` 並聚焦終端機。繼續修改與合併前有未貼上的意見時確認（3.7）；任務列與審閱畫面的按鈕都經過 `handleTaskAction`，所以確認放在這裡。任務變更時清掉不在審閱中的任務的意見 |

`TaskBarAction` 多一個 `.pasteFeedback`（prompt 由 `MainWindowController` 從 `ReviewCommentBook` 組成），沿用既有 `onAction` → `onTaskAction` → `handleTaskAction` 的路線。合併進行中（`tasks.isBusy`）時和其他動作一樣擋下。

## 6. 錯誤處理與邊界情況

| 情況 | 處理 |
|---|---|
| 貼上前 claude 窗格被關掉 | `ReviewFeedbackDelivery` 拿不到 live session，回傳 `.noClaude`，意見保留 |
| 使用者在 claude 輸入框打了一半還沒送出 | 貼上的內容接在後面；因為不自動按 Return，使用者回到終端機時看得到，可以自己整理後再送 |
| 意見很多、prompt 很長 | 不限制總長；Claude Code 會把大量貼上收成 `[Pasted text #1 +N lines]`，按 Return 送出後內容完整 |
| 錨定的檔案在 ⌘R 後消失（claude 把修改還原了） | 清單顯示「檔案已無修改」，仍可貼上或刪除 |
| 二進位檔或「沒有內容差異」的檔案 | 沒有可選的列，不能留意見 |
| diff 過大被截斷 | 只能對顯示出來的部分留意見 |
| 任務在審閱中變成 `missing` | 沿用現狀：審閱畫面關閉，意見丟掉 |

## 7. 測試策略

- **`ReviewCommentAnchor`**：單欄新增、未修改、純刪除、新刪混合；並排左右欄與補齊塊；不連續選取；rename；⌘R 後原文一致、行號位移、原文不見三種情況。
- **`ReviewFeedbackPrompt`**：單行與多行、已刪除、rename、排序與編號、8 行與 200 字元截斷、內文多行縮排、含 ``` 的原文、ESC 與其他控制字元被移除。
- **`ReviewFeedbackDelivery`**：用假引擎的 `WorkspaceManager` 與假的狀態閉包，測 3.5 的窗格順序（作用中窗格、同 Tab、其他 Tab、沒有 claude）、3.6 的四種狀態、`allowUnknownStatus`，以及假 session 收到的文字（只有貼上，沒有 Return）。
- **UI**：比照 `MainWindowLayoutTests`，測雙擊開編輯 popover、已有意見時改成編輯、意見數量與「貼到 claude」按鈕的啟用狀態、有未貼上意見時 Esc 與合併會確認、貼上成功後回到終端機且任務為進行中。
- **回歸**：`GitHistoryViewTests` 全部通過；另外確認 Git 歷史的 `GitDiffView` 雙擊與右鍵沒有留言選項。
- **手動驗收**：在 Debug App 用真的 claude 跑一次完整循環（留三則意見 → 貼上 → 確認輸入框後按 Return → claude 修改 → 審閱 → 再貼一次），並在 claude 等授權時按「貼到 claude」，確認被擋下。

## 8. 預設值

| 項目 | 值 |
|---|---|
| 新增意見 | 雙擊列；右鍵「加入意見…」 |
| 儲存／取消意見 | ⌘↩ ／ Esc |
| 貼到 claude | 摘要列按鈕，⌘↩ |
| 引用程式碼上限 | 每則 8 行、每行 200 字元 |
| 貼上後 | 不按 Return；清空意見、任務回到進行中、聚焦 claude 窗格 |

## 9. 風險與待驗證事項

2026-10-22 在 Debug 版實機驗收（任務 Review Lab 3，claude 在任務 worktree 裡執行），結果見 9.1；以下各項已補上實測結論。

- **只貼上、不按 Return**：2026-10-21 確定採用。多一步，但送出前使用者看得到輸入框，打到一半的文字不會被一起送出。
- **大量貼上收成 `[Pasted text #1 +N lines]`**：使用者在輸入框看不到全文，只看到摺疊後的標記。2026-10-22 實測按 Return 後，對話紀錄收到完整的 `<pasted_content>`（開頭兩行、檔名行號、引用與意見）；實測的 prompt 約 6 行，更長的內容沒有測。
- **`busy` 時擋下是否太嚴格**：2026-10-22 實測忙碌時會擋下並保留意見，沒有評估放寬；如果之後確認 Claude Code 忙碌時貼上的內容會穩定留在輸入框、不影響這一輪，可以考慮改成允許貼上並提示。
- **狀態檔的時間差**：`sessions/<pid>.json` 由 Claude Code 自己更新，貼上前重讀仍可能有短暫落差；`waiting` 被誤判成 `idle` 的後果最嚴重（貼上的文字可能被授權對話框當成選項按鍵）。2026-10-22 實測 `waiting`（`input needed`，claude 用 AskUserQuestion 提問時）會擋下，對話框沒有被輸入任何東西；`permission prompt` 沒有實測，因為那個 claude 的權限設定寬鬆，指令不會停下來要授權。另外發現 Claude Code 執行 Bash 期間可能寫 `status: "shell"`，原本被當成沒有資訊，已改成忙碌（`bd98325`）。
- **雙擊與表格選取的衝突**：`GitDiffView` 的 `NSTableView` 目前沒有用到雙擊（`doubleAction`）。2026-10-22 實測雙擊打開編輯框正常；⌘C 複製選取列沒有實測。

### 9.1 2026-10-22 實機驗收結果

| 項目 | 結果 | 實測內容 |
|---|---|---|
| 小框標題、清單跳轉、行號欄標記、5 位數行號 | 通過 | 10500 這類行號與標記不重疊，選取與未選取都看得到標記 |
| 小框裡 Return 換行 | 通過 | 文字框變成兩行，沒有儲存 |
| 點小框外面 | 通過 | 草稿保留，畫面停在審閱中 |
| 小框裡按 Esc | 通過（驗收中修正） | 原本 Esc 被 NSPopover 當成點外面而留下草稿；改成文字框攔下 `cancelOperation:` 走取消（`36060f9`）。新增與既有意見都會丟掉未存的修改 |
| 小框裡按 ⌘↩ | 通過（驗收中修正） | 原本 popover 不是 key window，⌘↩ 落到主視窗的「貼到 claude」；改看鍵盤焦點所在的視窗（`36060f9`）。現在只儲存、不貼上 |
| 既有意見再打開 | 通過 | 打開的是同一則，點外面保留修改，「取消」與 Esc 還原成已儲存內容 |
| 意見清單開著時按 Esc | 通過（驗收中修正） | 原本會連帶觸發離開審閱；改成先關開著的 popover（`686f306`） |
| claude 閒置時貼上 | 通過 | 貼上後 claude 維持 idle、對話紀錄沒有新增；使用者按 Return 才送出 |
| claude 忙碌時貼上 | 通過 | 提示「claude 正在工作，等這一輪結束再貼」，意見保留 |
| claude 等你回覆時貼上 | 通過 | 提示「claude 在等你：等你回覆，先回到終端機處理」，意見保留 |
| claude 等授權時貼上 | 未實測 | 見上方「狀態檔的時間差」 |
| 有意見時合併 | 通過 | 先確認「丟掉 1 則未貼上的意見？」；合併因主工作目錄有暫存修改被擋下後，任務留在審閱中，意見還在 |

驗收中有一次重啟後的第一輪，存意見沒有成功、接著 Esc 直接離開審閱；逐步重做後正常，懷疑是剛啟動時版面還沒穩定就送出按鍵，無法完全排除程式問題。
