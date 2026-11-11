# GitLab 清單設計

> 狀態：設計已由使用者逐段確認（2026-11-11，brainstorming）；2026-11-12 經對抗檢視修訂，使用者拍板 D1～D6 全部採納守方建議（第 12 節）。尚未實作。

## 1. 目的

使用者在公司 GitLab 上有一批指派給自己或自己開的 Task 與 Issue，目前要開瀏覽器才看得到內容；Claude Code 裡的 `gitlab-sync` mod 只顯示張數與新動態的一行摘要。這份設計在 Splex 加一個全幅的 GitLab 清單檢視：標題列按一下就能依類型看到所有還開著的單、點進去讀描述與最近留言，並把單的內容拷貝成 prompt 交給 AI agent。

成功的樣子：

- 按標題列的 GitLab 按鈕（或 `⌃⌘G`），內容區換成清單；張數和 `gitlab-sync` 狀態列上的「Task N 張 · Issue N 張」一致（例外見第 11 節）。
- 點一張 Task，右側看到排版過的描述與同事最近的留言；按「拷貝成 prompt」後貼進 claude 就能開始做。
- 同事在舊單補了留言，下次重新整理時那張單標示為有新動態。
- 不在公司網路時，畫面清楚說明是連不上，而不是空白或當掉。

## 2. 範圍

**包含**

- 標題列按鈕、選單項目與 `⌃⌘G`，開關蓋住內容區（含任務列）的 GitLab 檢視。
- 清單：指派給我（`assigned_to_me`）與我開的（`created_by_me`）還開著的 work item，依類型分段。
- 詳細內容：欄位、Markdown 排版的描述、最近 5 則人寫的留言。
- 三個動作：拷貝成 prompt、在瀏覽器開啟、拷貝連結。
- 有新動態的標示（Splex 自己記已讀）。
- 設定視窗的 GitLab 網址與 token 讀取狀態。
- Info.plist 的區域網路用途說明與明文 http 例外。

**不包含**

- 任何寫入 GitLab 的動作（留言、關單、改標籤、改指派）。
- 從單建立 Splex 任務（任務一條龍）；之後另外設計。
- 背景輪詢、系統通知、標題列按鈕上的數字（`gitlab-sync` 已在 Claude Code 裡負責通知）。
- Merge Request。
- 下載描述與留言裡的圖片、排版 Markdown 表格。
- GitHub 或其他平台。

## 3. 已拍板的決定

| # | 問題 | 決定 |
|---|---|---|
| 1 | 放在哪裡 | Splex 內建（方案 D），不做成 Claude Code mod 或網頁 |
| 2 | 版面 | D2：標題列按鈕開全幅檢視，蓋住內容區；不放 Inspector |
| 3 | 清單範圍 | 指派給我的加上我開的，和 `gitlab-sync` 的張數一致 |
| 4 | 寫入 | 只讀不寫，要改就開網頁 |
| 5 | 動作 | 只有拷貝成 prompt、在瀏覽器開啟、拷貝連結；建立任務之後再做 |
| 6 | 描述與留言 | 描述照 Markdown 排版；留言列最近 5 則人寫的，略過系統留言 |
| 7 | 新動態 | 標示；第一次使用全部當已讀 |
| 8 | 標題列按鈕 | 不帶數字，只負責開關 |
| 9 | 更新時機 | 打開檢視時抓一次，加手動重新整理；不做背景輪詢 |
| 10 | 連線做法 | Splex 自己用 `URLSession` 連 GitLab；token 用 `/usr/bin/security` 讀 Keychain，和 `gitlab-sync` 共用同一筆 |
| 11 | 網址來源 | Splex 設定視窗自己填，不讀 Claude Code 的設定檔 |
| 12 | 快捷鍵 | `⌃⌘G`（`⌥⌘G` 已是 Git 歷史） |
| 13 | 實機驗收 | 可以用使用者的 token 對公司 GitLab 發讀取請求 |

對抗檢視後使用者拍板的 D1～D6 見第 12 節，正文已照拍板結果寫。

## 4. 畫面與互動

### 4.1 入口

- 標題列在 Git 歷史按鈕左邊加一顆按鈕（SF Symbol `list.bullet.rectangle`），tooltip「GitLab 清單（⌃⌘G）」，語音名稱「GitLab 清單」。不帶數字。檢視開著時按鈕呈開啟狀態（和 Git 歷史按鈕開著時同一種樣式）。
- 部署目標是 macOS 13，沒有 `NSToolbarItem.isHidden`；按鈕的顯示與隱藏照 `updateBrandVisibility`（`UI/MainWindowController.swift`）的做法，用移除與插入，插入位置依 Git 歷史項目的索引計算。
- 選單列「顯示方式」在「Git 歷史」下面加子選單「GitLab」：

| 項目 | 快捷鍵 | 啟用條件 |
|---|---|---|
| 顯示或隱藏 GitLab 清單（開著時打勾） | `⌃⌘G` | 有設定網址 |
| 重新整理 | `⌘R` | 檢視開著且不在讀取中 |
| 在瀏覽器開啟 | `⌘↩` | 檢視開著且有選取 |
| 拷貝連結 | 無 | 檢視開著且有選取 |
| 拷貝成 prompt | `⌥⌘C` | 檢視開著且有選取 |

- 清單有鍵盤焦點時，「編輯 › 拷貝」（`⌘C`）拷貝選取那張單的連結；詳細內容裡有選取文字時，`⌘C` 照常拷貝文字（responder chain 決定，不另加快捷鍵）。
- 沒有設定網址時，標題列按鈕不在工具列上，子選單項目全部停用。
- 停用的選單項目仍會攔下同一個快捷鍵（實測），所以 GitLab 關著時 `⌘R`、`⌘↩`、`⌥⌘C` 不會送進終端機；Ghostty 預設只有 `⌘↩` 綁 `toggle_fullscreen`，Splex 本來就沒有處理，影響寫進已知限制。

### 4.2 蓋住的範圍與層級

- 整個視窗共用一個開關，不是每個 Workspace 各自開。從 Sidebar 點選、`⌘` 數字、上一個／下一個 Workspace 切換時，檢視保持開著，Sidebar 照常可用。不受 Focus Mode 影響；沒有任何 Workspace 或沒有選取時也能打開。
- GitLab 檢視掛在 `WorkspaceContentViewController` 的 column 層，連任務列一起蓋住。
- **開著時底下一律隱藏：** `terminalChrome`、`gitHistory.view`、`review.view` 都設 `isHidden = true`（避免底下按鈕的 `⌘R`、`⌘↩`、`⌥⌘B` 先吃到按鍵，也避免終端機的滑鼠追蹤透過來）。`reloadGitHistory`、`reloadReview` 計算 `isHidden` 時要把 GitLab 開著算進去。底下的 Git 歷史、審閱「狀態」都不動，關掉 GitLab 就依原狀態顯示，不會讓審閱中的任務回到進行中。
- GitLab 開著時不呼叫 `review.focus()`、`gitHistory.focusCommitList()`（切到正在審閱的 Workspace 不搶焦點）。
- **會先關掉 GitLab 的動作：**
  - 跳轉：`uncoverAndFocusTerminal`（`reveal`：`⇧⌘U`、需要注意清單、系統通知、Inspector 卡片）與開啟 SSH。
  - `⌘N` 新增 Workspace、建立新任務（D3）。
  - 任務狀態轉成審閱中（由任務狀態轉換的事件觸發，不在 `reload` 裡推算）。
  - `⌥⌘G`：GitLab 開著時，等於「關掉 GitLab，並確保目前 Workspace 的 Git 歷史開著」（底下本來就開著就只是露出來）。
- 開著期間照 The Cover Rule 算「終端機被蓋住」（`isTerminalCovered` 為 true）：終端機選單指令停用、不交出鍵盤焦點、不算正在看；Tab 列與搜尋列跟著收起。被蓋住時 Git 歷史按鈕不呈開啟狀態。
- 開啟時焦點移到清單；關閉（清單裡按 Esc、工具列「關閉」、`⌃⌘G`）時焦點還給作用中終端機。
- 視窗層的 Esc（`MainWindowController.cancelOperation`，焦點不在 GitLab 檢視裡時）先關 GitLab，再輪到 Git 歷史。
- 設定裡的網址被清空時，開著的檢視自動關閉。

### 4.3 版面

- 上方 28pt 工具列：左邊「GitLab · 我的單」（Text Emphasized），接摘要：張數與時間用 Data 字型、說明文字用 Text，都是 `secondaryLabelColor`，例如「Task 9 · Issue 1 · 10:42 更新」。讀取中時摘要寫「讀取中…」。右邊文字動作「重新整理（⌘R）」「關閉（Esc）」（`controlAccentColor`）；讀取中「重新整理」停用。
- 下方左右分欄（`NSSplitView`，分隔線可拖，`autosaveName` 記住位置）：左欄清單預設 340pt、範圍 260～480pt；右欄詳細內容，最小 320pt。
- 背景是 `windowBackgroundColor`；整個檢視不用卡片包住。

### 4.4 清單

- 依類型分段，段標題用 Section Header 樣式（`TASK`、`ISSUE`），右側 Data 字型的張數。段的順序：Task、Issue，其他類型（Incident、Test case、不認得的照原字）依名稱排在後面；0 張的段不顯示。
- 段內依 `updated_at` 新到舊。
- 每列兩行：
  - 第一行：Data 字型的 `專案#編號`（`references.full` 最後一段，例如 `web#65`），右側相對時間（`剛剛`、`5 分`、`3 時`、`2 天`；超過 30 天寫日期 `10/12`，不同年寫 `2025/10/12`）。
  - 第二行：標題，Text，最多 2 行、結尾截斷，tooltip 為完整標題。
- 有新動態的列（D1）：標題改 Text Emphasized，單號前加 `secondaryLabelColor` 的 SF Symbol `circle.fill`（6pt）；語音名稱加「有新動態」。不使用彩色。
- 選取列（D2）：和 Git 歷史清單相同的系統選取列（`NSTableRowView`，`isEmphasized = false` 的無彩灰底），不畫卡片。
- 清單焦點下 `↑`／`↓` 換選取，跨段連續；選取改變就更新詳細內容。
- 每列的語音名稱：類型、單號、標題、更新時間、有新動態（有的話）。
- 相對時間在重新整理、重新打開檢視時重算，不另設計時器。
- 清單被截斷時（第 5.2 節），最下面一行灰字「只顯示最近更新的 100 張，其餘請到網頁查看。」

### 4.5 詳細內容

由上到下：

1. Data 字型 `web#65`，接 Text 的「 · Task」。
2. 標題，Text Emphasized，可換行、可選取。
3. 一行 Text、`secondaryLabelColor`：`小明 開的 · 指派給你 · 5 分前更新`。人名顯示 `name`，沒有時用 `username`；開單人或指派對象是自己時寫「你」（讀不到目前使用者時照名字顯示）。指派對象多人時以頓號分隔；沒有指派時寫「未指派」。
4. 標籤、里程碑、期限：1pt `separatorColor` 細框的小標（比照 Git 標籤 `GitBadgeView` 的樣式），有值才顯示；標籤名稱與里程碑名稱用 Text，期限寫「期限 11/20」（日期用 Data）。依 One Plate Rule 不使用 GitLab 標籤的顏色。
5. 「描述」段（D2）：Subsection Title「描述」，下面是排版後的描述（第 5.4 節）；不用卡片。沒有描述時寫灰字「沒有描述。」
6. 「最近留言」段：上方 1pt `separatorColor` 分隔線，Subsection Title「最近留言」，右側 Data 字型的「顯示的則數」。每則留言：`secondaryLabelColor` 的「作者 · 時間」，下面是排版後的內容；留言之間 1pt 分隔線。狀態：
   - 讀取中：「讀取留言中…」
   - 沒有留言且 `hasMore` 為 false：「還沒有留言。」
   - 沒有留言但 `hasMore` 為 true：「最近 100 筆動態裡沒有留言。」加文字動作「在瀏覽器看全部留言」
   - 有留言且 `hasMore` 為 true：最下面加「在瀏覽器看全部留言」
   - 失敗：見第 6 節
7. 三顆按鈕（一般 push button）：「拷貝成 prompt」「在瀏覽器開啟」「拷貝連結」。拷貝後按鈕文字暫時換成「已拷貝」1.5 秒。

整個詳細內容在右欄內捲動。換選取時捲回頂端。

### 4.6 載入與空狀態

- 第一次抓取時，清單與詳細內容的位置換成置中的「讀取中…」。
- 抓取成功但沒有任何單：置中寫「沒有指派給你或你開的單。」
- 清單是空的時右欄空白。
- 打開檢視時預設選取第一張；重新整理後原本選取的單還在就保留，不在了就改選同一段的下一張，再沒有就選第一張。

## 5. 架構

邏輯放 `Workspace/`，畫面放 `UI/`。UserDefaults、子程序與網路都可注入，測試不碰真的環境。注入點一律用 protocol，不存帶 typed throws 的 closure（部署目標 macOS 13 下，typed throws 的函式型別放進 Optional 或陣列編不過）。

### 5.1 模組

| 模組 | 責任 | 對外介面 |
|---|---|---|
| `ProcessRunner`（新） | 通用子程序執行器：執行指定執行檔與參數，回傳結束碼、stdout、stderr；支援取消與逾時（逾時就結束子程序）。`GitCommandRunner` 寫死 git 參數、拿不到結束碼，不能直接用 | `func run(_ executable: URL, _ arguments: [String], timeout: Duration) async throws -> ProcessResult` |
| `GitLabPreferences` | GitLab 網址存 UserDefaults（`SplexGitLabURL`，`UserDefaults` 可注入）；正規化（去前後空白與結尾斜線）與驗證（scheme 必須是 http 或 https、要有主機名稱） | `baseURL: URL?`、`static func validate(_ text: String) -> Result<URL?, GitLabURLError>`（空字串回 `nil`，代表關閉）、`static func needsATSWarning(_ url: URL) -> Bool`；變更時發 `didChange` 通知 |
| `GitLabTokenReader` | 用 `ProcessRunner` 執行 `/usr/bin/security find-generic-password -a <NSUserName()> -s gitlab-token -w`，逾時 5 秒，去掉前後空白；每次重新整理重讀，不快取、不寫 log、不存檔 | `func read() async throws(GitLabError) -> String` |
| `GitLabClient` | `URLSession` 呼叫 REST API v4；token 只放 `PRIVATE-TOKEN` header；每個請求逾時 10 秒；轉址到別的主機時拒絕（`URLSessionTaskDelegate` 的 `willPerformHTTPRedirection`）；傳輸層是可注入的 `GitLabTransport` protocol | `currentUser()`、`openItems() -> GitLabItemList`、`recentNotes(for:) -> GitLabNotes`，皆 `async throws(GitLabError)` |
| `GitLabModels` | `GitLabItem`、`GitLabNote`、`GitLabUser`、`GitLabItemKind`；GitLab 專用的寬鬆解碼（第 5.2 節） | 只有資料 |
| `GitLabSections` | 純函式：分段、排序、段的順序 | `static func make(_ items: [GitLabItem]) -> [GitLabSection]` |
| `GitLabSeenStore` | UserDefaults（`SplexGitLabSeen`，可注入）存「單 id → 看過時的 `updated_at`」與是否已建立基準 | `isFresh(_:)`、`markSeen(_:)`、`reconcile(with list: GitLabItemList)`、`reset()` |
| `GitLabPrompt` | 純函式：拷貝成 prompt 的文字 | `static func text(for item: GitLabItem) -> String` |
| `GitLabMarkdown` | 純函式：Markdown 轉 `NSAttributedString`（第 5.4 節） | `static func render(_ markdown: String, projectURL: URL, baseURL: URL) -> NSAttributedString` |
| `GitLabDisplayText` | 純函式：相對時間、人名（「你」、頓號、未指派）、摘要文字 | 數個 static 函式 |
| `GitLabBoard` | `@MainActor` 狀態中心：清單狀態、選取、留言快取、已讀、目前使用者快取；組合上面的模組；用世代編號丟掉晚到的結果 | `refresh()`、`select(_ id:, byUser: Bool)`、`reset()`、`state`、`selection`、`notesState(for:)`、`isFresh(_:)`；狀態變更用 closure 通知 UI |
| `GitLabViewController` | 工具列、分欄、清單、詳細內容；只讀 `GitLabBoard` 的狀態並轉發使用者動作 | 由 `WorkspaceContentViewController` 掛在 column 層；`onClose` |
| `GitLabListView`／`GitLabDetailView` | 清單（`NSTableView`）與詳細內容（捲動的 stack） | 由 `GitLabViewController` 建立 |
| `GitLabSettingsRow` | 設定視窗的一組：網址輸入框、狀態行、「重新檢查」 | 由 `SettingsWindowController` 加入 |

`GitLabBoard` 由 `MainWindowController` 建立一份並注入 `WorkspaceContentViewController`；網址為 `nil` 時 board 不發任何請求。

### 5.2 API 與解析

- 清單：`GET {base}/api/v4/issues?scope=assigned_to_me&state=opened&per_page=100` 與 `scope=created_by_me` 各抓 1 頁（和 `gitlab-sync` 相同）；依 `id` 去重。任一個回應的 `X-Next-Page` 有值且是整數時，`GitLabItemList.isTruncated` 為 true。
- 留言：`GET {base}/api/v4/projects/{project_id}/issues/{iid}/notes?sort=desc&order_by=created_at&per_page=100`，濾掉 `system == true`，取前 5 則，依時間舊到新顯示；`GitLabNotes.hasMore` 在濾完後超過 5 則、或 `X-Next-Page` 有值且是整數時為 true。
- 目前使用者：`GET {base}/api/v4/user` 取 `id`、`username`、`name`，網址不變就快取；失敗不影響清單，只是不顯示「你」。
- `{base}` 可以帶路徑前綴（例如 `http://host/gitlab`），API 路徑接在後面。
- 類型對照沿用 `gitlab-sync`：`issue_type` 的 `issue`→Issue、`task`→Task、`incident`→Incident、`test_case`→Test case；沒有這個欄位時當 Issue；不認得的照原字。
- `GitLabItem` 欄位：`id`、`iid`、`projectID`、`ref`、`kind`、`title`、`description`、`webURL`、`author`、`assignees`、`labels`、`milestone`（標題）、`dueDate`、`updatedAt`。
- **解析規則（對齊 `gitlab-sync`）：**
  - 頂層不是 JSON 陣列 → `.badFormat`。
  - 每一筆：`id`、`iid`、`project_id`（數字）、`author`、`updated_at` 是必要欄位，缺任何一個就跳過那一筆；`title`、`web_url` 缺值給空字串。
  - `ref` 取 `references.full` 最後一段；沒有時用 `{project_id}#{iid}`。
  - 非必要欄位（`description`、`assignees`、`labels`、`milestone`、`due_date`、`issue_type`）型別不對時當沒有值，不丟整筆。
  - 不使用現有的 `LossyArray`（它在頂層不是陣列時回空陣列、log 是給 workspaces.json 的）。

### 5.3 資料流

1. 使用者打開檢視 → `GitLabBoard.refresh()`。讀取中再呼叫 `refresh()` 不做事；只有改網址（`reset()`）與關閉檢視會取消進行中的請求。
2. `GitLabTokenReader.read()` 讀 token。
3. `GitLabClient.openItems()` 抓清單；`currentUser()` 沒有快取時一起抓，失敗忽略。
4. `GitLabSeenStore.reconcile(with:)`：沒有基準時全部記成已讀並建立基準；有基準時刪掉不在清單裡的 id，但清單被截斷時不刪（暫時沒抓到不代表單不見了）。
5. `GitLabSections.make` 分段，`state` 變成已載入（含抓取時間），清單重畫；留言快取清空，選取依第 4.6 節保留或改選。
6. 選取改變：
   - 使用者點選或用方向鍵換選取（`byUser: true`）→ `markSeen`（記下該單目前的 `updatedAt`）。
   - 打開時自動選第一張、重新整理後保留或改選（`byUser: false`）→ 不算已讀（D5）。
   - 沒有留言快取時 `recentNotes(for:)`；換選取時取消上一筆留言請求，晚回來的舊結果依世代編號丟棄。
7. 關閉檢視會取消所有進行中的請求；`.cancelled` 不改變顯示的狀態。

`isFresh(item)` 的規則：已建立基準，且（這張單沒有已讀紀錄，或 `updatedAt` 晚於已讀紀錄）。

### 5.4 Markdown 排版

- 用 `AttributedString(markdown:options:)`，`interpretedSyntax: .full`、`failurePolicy: .returnPartiallyParsedIfPossible`、`appliesSourcePositionAttributes: true`；**不傳 `baseURL` 給解析器**，網址自己補。
- 依 `presentationIntent` 轉成 `NSAttributedString`：
  - 區塊之間自己補換行（解析結果的區塊之間沒有 `\n`）。
  - 段落內的換行照原文保留成換行（不讓 softBreak 變成空格，中文才不會多出空格）。
  - 標題：Text Emphasized（不放大字級，照 The One Size Rule）。
  - 項目清單與編號清單：段落縮排 16pt，前面加「•」或「1.」；task list 的 `[ ]`／`[x]` 照字面顯示。
  - 程式碼區塊與行內程式碼：SF Mono 11pt；區塊加淡底（`quaternaryLabelColor` 的一半）。
  - 引言：左縮排 12pt、`secondaryLabelColor`。
  - 連結：`link` 屬性，點了用系統預設瀏覽器開啟。
  - 原始 HTML（行內與區塊）照原文顯示成文字。
- 表格：依來源位置（UTF-8 位元組欄位）從原文切回表格那幾行，用 SF Mono 照原文顯示，不排版。
- 圖片（`![說明](路徑)`）：換成文字連結「[圖片] 說明或檔名」。
- **網址補全（連結與圖片同一套）：** 絕對網址不變；`/uploads/…` 接在「專案網址」後面；其他 `/` 開頭的路徑接在 `{base}` 後面（保留路徑前綴）；其他相對路徑接在專案網址後面。專案網址 = 單的 `web_url` 截掉 `/-/` 之後的部分。

### 5.5 拷貝成 prompt 的格式

```
請處理這張 GitLab 單：
web#65（Task）準備站場模擬器與設定檔
http://gitlab.internal/group/web/-/work_items/65

描述：
<描述原文（Markdown）>
```

沒有描述時省略最後一段（含「描述：」那一行）。不附留言。描述照原文，不補全相對網址（已知限制）。

### 5.6 Info.plist

- `INFOPLIST_KEY_NSLocalNetworkUsageDescription`：「Splex 會連到你在設定裡填的 GitLab，也讓終端機裡的程式（例如 ssh）連到區域網路上的裝置。」（Splex 開的 shell 與子程序也算在 Splex 頭上。）
- 明文 http：`NSAppTransportSecurity` 是字典，`INFOPLIST_KEY_*` 寫不進去，改用 Info.plist 補充檔，和自動產生的合併：
  - 檔案放在 `Resources/Info.plist`（不在 synchronized 資料夾裡，避免被加進 Copy Bundle Resources 造成「Multiple commands produce Info.plist」）。
  - App target 的 Debug 與 Release 都設 `INFOPLIST_FILE = Resources/Info.plist`。
  - 內容先只有 `NSAllowsLocalNetworking = YES`。
- 第 1 階段先用 Splex.app（不是 CLI 小程式）對公司 GitLab 發真實請求，確認 `NSAllowsLocalNetworking` 能放行內網 IP 的明文 http。Apple 文件對 IP 位址的說法前後矛盾，放行不了時改用備案（D4）：`NSExceptionDomains` 加 `192.168.0.0/16`、`10.0.0.0/8`、`172.16.0.0/12`，各自 `NSExceptionAllowsInsecureHTTPLoads = YES`。不使用 `NSAllowsArbitraryLoads`，也不把公司的 IP 寫進 Info.plist。
- 連到經 VPN 或路由轉送的位址時，macOS 的區域網路權限可能根本不會詢問（TN3179：只算直接連的網段）；會詢問的話，第一次請求可能在使用者回應前就被拒絕。

## 6. 錯誤處理

`GitLabError` 的分類與顯示：

| 情況 | 怎麼判斷 | 說明文字 | 動作 |
|---|---|---|---|
| 沒設定網址 | `baseURL == nil` | 不顯示檢視（按鈕不在工具列） | — |
| 取消 | `URLError.cancelled`、`CancellationError` | 不顯示，狀態不變 | — |
| Keychain 沒有這筆 | `security` 結束碼 44 | 「Keychain 裡找不到 gitlab-token。」下一行 Data 字型：`security add-generic-password -a "$USER" -s gitlab-token -w`，再一行說明「最後的 -w 不帶值，執行後會提示輸入 token。」 | 重新整理 |
| Keychain 讀不出來 | `security` 其他非 0 結束碼、執行失敗、或 5 秒逾時 | 「無法讀取 Keychain（鑰匙圈可能已鎖定）。」 | 重新整理 |
| 連不上 | `URLError` 的 `.timedOut`、`.cannotConnectToHost`、`.cannotFindHost`、`.notConnectedToInternet`、`.networkConnectionLost`、`.dnsLookupFailed` | 「連不上 GitLab（主機名稱）。可能不在公司網路或 VPN 沒開，或 macOS 沒有允許 Splex 使用區域網路；剛允許的話請再按一次重新整理。」 | 重新整理、「打開隱私權與安全性設定」（`x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork`，旁邊寫「› 區域網路」） |
| 明文 http 被擋 | `URLError.appTransportSecurityRequiresSecureConnection`（-1022） | 「App 的設定不允許這個網址的明文 http 連線。請改用 https，或使用區域網路的 IP 位址。」 | 重新整理 |
| token 無效 | HTTP 401 | 「GitLab token 無效或已過期（HTTP 401）。」 | 重新整理 |
| token 權限不足 | HTTP 403 | 「GitLab token 權限不足，需要 read_api（HTTP 403）。」 | 重新整理 |
| 轉址到別的主機 | redirect 的主機和 `{base}` 不同 | 「GitLab 要求轉址到其他主機，已拒絕（不會把 token 送過去）。」 | 重新整理 |
| 其他 HTTP 錯誤 | 其他非 2xx | 「GitLab 回應 HTTP 503。」 | 重新整理 |
| 其他網路錯誤 | 其他 `URLError` | 「連線 GitLab 時發生錯誤（錯誤碼）。」 | 重新整理 |
| 格式不對 | 頂層不是預期的 JSON 結構 | 「GitLab 回應的格式看不懂。」 | 重新整理 |

- **從沒成功過：** 清單與詳細內容的位置換成置中的說明與動作按鈕；工具列摘要寫「讀取失敗」。
- **之前成功過、這次失敗：** 保留舊清單與選取；工具列摘要換成 FAIL 符號（`xmark.circle.fill`，經 `StatusBadge.palette` 取主題紅，符合 The Legible Text Rule）加「更新失敗：連不上 GitLab（顯示 10:42 的資料）」，tooltip 為完整說明。
- **留言抓不到：** 只有「最近留言」段寫一行錯誤說明與「重試」，清單與描述不受影響。
- 所有錯誤的 `description` 都不包含 token；HTTP 錯誤只寫狀態碼與 API 路徑（不含查詢字串）。

## 7. 設定

設定視窗在「系統通知」下面加一組（`NSGridView` 照用量、通知那幾組的寫法）：

- **GitLab：** 網址輸入框，寬約 300pt，placeholder `https://gitlab.example.com`。
- 輸入框下方一行 `secondaryLabelColor` 的狀態：
  - 網址空白：「填入網址後，標題列會出現 GitLab 清單按鈕。」
  - 網址格式錯誤：「網址要以 http:// 或 https:// 開頭，並包含主機名稱。」輸入框保留使用者打的字，已儲存的值不變。
  - http 且主機不是 IP、不是 `.local`、也不是不帶點的名稱：「明文 http 只支援區域網路位址，請改用 https。」（仍儲存）
  - 有網址：儲存後用 `GitLabTokenReader` 檢查一次：「Keychain 的 gitlab-token：讀得到」「讀不到（找不到這筆）」或「讀不到（鑰匙圈可能已鎖定）」；旁邊文字動作「重新檢查」。打開設定視窗時不自動檢查（避免鑰匙圈鎖住時跳出解鎖視窗）。不連 GitLab、不顯示 token。
- 離開輸入框或按 Return 時驗證並儲存。
- 網址改變（含清空）時：發 `GitLabPreferences.didChange`；標題列按鈕立刻出現或消失；`GitLabBoard.reset()` 先取消所有進行中的請求，再清空清單、選取、留言快取與目前使用者快取；`GitLabSeenStore.reset()`（不同 GitLab 的 id 不能混用）；檢視開著時，網址被清空就關閉，改成另一個就立刻重新整理。

## 8. 邊界情況

| 情況 | 行為 |
|---|---|
| 單同時是我開的也指派給我 | 依 `id` 去重，只出現一次 |
| 單在兩次重新整理之間被關閉或改指派 | 下次重新整理後從清單消失；清單沒被截斷時刪除已讀紀錄 |
| 選取的單消失 | 改選同一段的下一張，再沒有就選第一張（不算已讀） |
| 第一次抓取就失敗 | 不建立基準；之後第一次成功才建立 |
| 自己在 GitLab 上改了單 | 也會被標為有新動態（已知限制） |
| 讀取中按重新整理 | 不做事；按鈕與選單項目在讀取中停用 |
| 快速換選取 | 取消上一筆留言請求，晚回來的結果丟棄 |
| 網址帶路徑前綴 | API 路徑與 `/` 開頭的連結都接在前綴後面 |
| token 前後有換行或空白 | 去掉 |
| 鑰匙圈鎖住 | 5 秒逾時歸「無法讀取 Keychain」，不會卡在讀取中 |
| 描述很長 | 全部顯示，在右欄捲動 |
| 單超過每個 scope 100 張 | 只顯示最近更新的 100 張，清單底部說明；不刪已讀紀錄 |
| 最近 100 筆動態都是系統留言 | 寫「最近 100 筆動態裡沒有留言。」並附連結 |
| 檢視關著時網址被改 | 照第 7 節重設；下次打開重新抓取 |
| 檢視開著時網址改成另一個 | 照第 7 節重設並立刻重新整理 |
| Splex 啟動時 | 不發任何請求；第一次打開檢視才抓 |

## 9. 分階段

1. **連線驗證：** `Resources/Info.plist` 補充檔與用途說明；`ProcessRunner`；在 Splex.app 用最小請求確認 ATS（第 5.6 節，必要時換備案）、區域網路詢問會不會出現、被拒時的錯誤碼。
2. **資料層：** `GitLabPreferences`、`GitLabTokenReader`、`GitLabModels`、`GitLabClient`（含錯誤分類與轉址防護），全部單元測試。
3. **純邏輯：** `GitLabSections`、`GitLabSeenStore`、`GitLabPrompt`、`GitLabMarkdown`、`GitLabDisplayText`。
4. **狀態中心：** `GitLabBoard`。
5. **畫面：** `GitLabViewController` 與清單、詳細內容；接上 `WorkspaceContentViewController` 的 column 層、隱藏底下的 View、The Cover Rule、跳轉與 Esc、與 Git 歷史／審閱的關係；標題列按鈕與選單。
6. **設定：** 設定視窗的 GitLab 組。
7. **文件與驗收：** DESIGN.md、README、PRODUCT.md、KNOWN_ISSUES；實機驗收。

## 10. 測試

**原則：** 單元測試不連網路、不讀真的 Keychain、不執行真的 `security`；`GitLabTransport`、`ProcessRunner` 用假的實作，UserDefaults 每個測試用自己的 suite。測試資料是手寫 JSON，欄位照 GitLab API，不放公司單據內容。token 用假字串，並驗證錯誤的 `description` 不含 token。

| 對象 | 測試 |
|---|---|
| `ProcessRunner` | 回傳結束碼與 stdout；逾時會結束子程序並回報逾時；取消（用 `/bin/sleep`、`/bin/echo` 這類無害指令） |
| `GitLabPreferences` | 接受 http／https；拒絕其他 scheme、沒有主機名稱；去掉前後空白與結尾斜線；空字串代表關閉；`needsATSWarning` 對 IP、`.local`、不帶點名稱、https 為 false，對 http 加一般網域為 true；變更時發通知 |
| `GitLabTokenReader` | 參數是 `find-generic-password -a <使用者> -s gitlab-token -w`；去掉前後空白；結束碼 44 → 找不到；其他非 0 與逾時 → 讀不到；錯誤不含 token |
| `GitLabClient` | header 有 `PRIVATE-TOKEN`、網址沒有 token；兩個 scope 合併去重；`X-Next-Page` 有整數值才算截斷（空字串不算）；路徑前綴；留言濾掉系統留言、取 5 則、舊到新、`hasMore`；401、403、503、取消、各 `URLError` 類別、-1022、格式錯誤的分類；轉址到別的主機被拒；`/user` 失敗不影響清單 |
| `GitLabModels` | 頂層不是陣列 → 格式錯誤；缺必要欄位的單被跳過；`title`／`web_url` 缺值給空字串；非必要欄位型別不對不丟整筆；`issue_type` 對照；`references.full` 取最後一段、缺值用 `project_id#iid` |
| `GitLabSections` | 段的順序 Task、Issue、其他依名稱；0 張不顯示；段內新到舊 |
| `GitLabSeenStore` | 沒有基準時全部記成已讀；`updated_at` 變新 → 新；新出現的單 → 新；`markSeen` 後不新；刪掉不在清單的 id；截斷時不刪；`reset` 後重新建立基準 |
| `GitLabPrompt` | 格式固定；沒有描述時省略描述段 |
| `GitLabMarkdown` | 區塊之間有換行；段內換行保留；標題粗體不放大；清單縮排與符號；行內與區塊程式碼等寬；連結屬性；網址補全四種情況（含路徑前綴與 `/uploads`）；表格照原文（含中文）；圖片變成文字連結；HTML 照原文 |
| `GitLabDisplayText` | 相對時間（剛剛、分、時、天、30 天後寫日期、跨年寫年份）；「你」、頓號、未指派、`name` 缺值用 `username`；摘要文字 |
| `GitLabBoard` | 狀態轉換；失敗保留舊資料並標示更新失敗；讀取中再 refresh 不做事；`reset` 取消並清空、晚到的舊結果被丟棄；取消不改狀態；重新整理清空留言快取；選取保留與改選規則；只有 `byUser` 的選取算已讀；換選取丟棄舊留言結果 |
| UI（離屏） | 沒有網址時按鈕不在工具列、選單停用；`⌃⌘G` 開關、按鈕狀態與選單打勾；開著時 `isTerminalCovered` 為 true、Tab 列收起、任務列被蓋住；開著時 `terminalChrome`、`gitHistory.view`、`review.view` 都隱藏；審閱中開 GitLab 時按 `⌘R`、`⌘↩` 只觸發 GitLab；關掉 GitLab 回到原畫面；`reveal`、開 SSH、`⌘N`、新任務、進入審閱會關 GitLab；`⌥⌘G` 關 GitLab 並確保 Git 歷史開著；清單裡 Esc 與視窗層 Esc 都先關 GitLab、焦點還給終端機；切到審閱中的 Workspace 不搶焦點；選單項目啟用條件；有新動態的列粗體加灰色圓點；空欄位不顯示；清單焦點下 `⌘C` 拷貝連結 |
| 設定組 | 驗證錯誤時保留輸入、不儲存；狀態行全部情況（空白、格式錯誤、ATS 提示、讀得到、找不到、鑰匙圈鎖定）；打開視窗不自動檢查；「重新檢查」；儲存後發通知 |

**實機驗收**（使用者同意用自己的 token 對公司 GitLab 發 GET 請求；照 `splex-ui-verification` 的驗收版做法：改名、透明、拍完就關）：

1. 打開清單能載入。如果有跳出區域網路權限詢問就允許，必要時再按一次重新整理；沒有跳出也算正常（經 VPN 或路由的位址不一定詢問）。同時確認第 5.6 節的 ATS 設定與「打開隱私權與安全性設定」實際打開哪一頁。
2. 清單張數與 `gitlab-sync` 的「Task N 張 · Issue N 張」一致。
3. 選一張有留言的單，看得到最近留言；描述的條列、連結、換行排版正確。
4. 三個動作：剪貼簿內容正確、瀏覽器打開正確的單。
5. 斷開公司網路後重新整理：顯示連不上，保留舊資料。
6. 淺色與深色各截一張，對照 DESIGN.md。

不修改、不刪除使用者 Keychain 裡的 `gitlab-token`；401、403、找不到 token 與鑰匙圈鎖定只用單元測試驗證。

## 11. 文件與已知限制

**文件：**

- DESIGN.md：標題列新按鈕；GitLab 檢視的元件（工具列、清單列、詳細內容、灰色新動態圓點）；The Cover Rule 改成「跳轉（reveal）一律先離開審閱、Git 歷史與 GitLab 再交焦點」並加上 GitLab 檢視；Failure Red 的用途加上「GitLab 更新失敗」；選單「顯示方式 › GitLab」。
- README、PRODUCT.md：功能說明與設定方式（網址、Keychain 的 `gitlab-token`）。
- `Docs/KNOWN_ISSUES.md`：下列已知限制。

**已知限制：**

- `updated_at` 不分是誰改的，自己留言或改標籤也會被標成有新動態。
- Markdown 表格不排版、圖片不下載（顯示成連結）。
- 「拷貝成 prompt」的描述是原文，裡面的 `/uploads/…` 相對連結 agent 打不開。
- 只列還開著的單，每個 scope 最多 100 張；張數在單數超過 100 張、或資料欄位缺漏時可能和 `gitlab-sync` 不同。
- 只支援一台 GitLab；不支援 Merge Request。
- 沒有背景更新：檢視開著時的資料停在上次重新整理的時間。
- 選單的 `⌘R`、`⌘↩`、`⌥⌘C` 在 GitLab 關著時也會攔下按鍵，Ghostty 自訂 keybind 用到這三組時收不到。
- 明文 http 只支援區域網路的 IP 位址、`.local` 與不帶點的主機名稱。
- 拒絕 macOS 的區域網路權限，也會擋住 Splex 終端機裡的程式（例如 ssh）連區域網路。

## 12. 對抗檢視紀錄

2026-11-12 派出攻方 A（技術可行性，14 條）、攻方 B（整合一致性，25 條），由守方逐條查證並裁決。三方都沒有修改 repo、沒有執行 `xcodebuild`、`dev.sh`，也沒有連公司 GitLab；實驗程式在 scratchpad 的 `attack-a/`、`defense/`。

**主要修正：**

- 底下的 View 沒隱藏，`⌘R`、`⌘↩`（審閱的「貼到 agent」）、`⌥⌘B` 會被蓋住的按鈕先吃到（攻方 A 實測）：GitLab 開著時隱藏 `terminalChrome`、`gitHistory.view`、`review.view`，掛在 column 層連任務列一起蓋住（4.2）。
- 跳轉、開 SSH 不會關 GitLab，違反 The Cover Rule：改成先關（4.2、11）。視窗層 Esc、`⌥⌘G`、切到審閱中 Workspace 的焦點、進入審閱的判斷方式一併寫清楚。
- ATS 對 IP 位址的文件說法矛盾、Info.plist 補充檔不能放在 synchronized 資料夾、區域網路權限對 VPN 位址不一定詢問（5.6、10）。
- `GitCommandRunner` 拿不到結束碼、`security` 在鑰匙圈鎖住時會一直等：新增 `ProcessRunner`，5 秒逾時；設定視窗不再一打開就讀 token（5.1、7）。
- 缺「取消」分類、refresh 規則前後矛盾、typed throws closure 在 macOS 13 編不過：加 `.cancelled`、世代編號、注入點用 protocol、讀取中不重複開始（5.3、6）。
- Markdown 相對網址補全會錯、區塊之間沒換行、中文多空格、表格原文要靠來源位置（5.4）。
- `LossyArray` 在格式錯誤時會顯示「沒有單」：改用 GitLab 專用的寬鬆解碼，必要欄位與補值規則對齊 `gitlab-sync`，每個 scope 1 頁（5.2）。
- 截斷時刪除已讀紀錄會讓單誤標為新（守方 C1）；403 權限不足獨立一類（C2）；轉址到別的主機拒絕，避免洩漏 token（5.1、6）。
- 字型與顏色依 Mono Is Data、Failure Red 用途修正；網址 placeholder 改 https 並加 ATS 提示；`GitLabPreferences` 可注入；標題改「GitLab · 我的單」；`/user` 失敗不影響清單。

**沒有採納：**

- 刪掉清單焦點下的 `⌘C`：它就是「拷貝連結」的快捷鍵，選單項目照樣存在，符合 Every Action Has a Menu Item Rule。
- URLSession 設 `waitsForConnectivity`：離線時會一直等到逾時；改成說明「剛允許的話請再按一次重新整理」。
- 依賴 `activity_filter=only_comments`：和 GitLab 版本有關；改成一次抓 100 筆再自己濾。

**使用者拍板（2026-11-12，全部採納守方建議）：**

| # | 問題 | 決定 | 沒選的選項 |
|---|---|---|---|
| D1 | 新動態的標示 | 粗體＋`secondaryLabelColor` 的 `circle.fill`，不用彩色（DESIGN.md 明文禁止另做彩色圓點） | 照 mock 用藍色圓點並修改 DESIGN.md；只用粗體不加符號 |
| D2 | 選取列與描述／留言的容器 | 比照 Git 歷史：系統無彩灰選取列，描述與留言用 Subsection Title＋分隔線（DESIGN.md 規定內容區不用圓角容器） | 照 mock 用卡片並在 DESIGN.md 寫例外 |
| D3 | 哪些動作順手關 GitLab | 跳轉、開 SSH、`⌘N` 新 Workspace、新任務、進入審閱都關；從 Sidebar 點選或 `⌘` 數字切換時保持開著 | 只有跳轉與開 SSH 關；換到別的 Workspace 就關（推翻 4.2） |
| D4 | ATS 備案 | 事先核准：`NSAllowsLocalNetworking` 放行不了時，改用私有網段 CIDR 例外加 `NSExceptionAllowsInsecureHTTPLoads`，不用 `NSAllowsArbitraryLoads`、不寫死公司 IP | 放行不了時停下來再問 |
| D5 | 什麼時候算已讀 | 只有使用者自己點選或用方向鍵換選取才算；自動選取不算 | 選到就算（第一張一打開就清掉標示）；顯示超過 N 秒才算 |
| D6 | spec 與文件裡的公司內部資訊 | 匿名化：範例改用 `gitlab.internal`、`group/web`、「同事」；不寫公司 IP、專案路徑與同事名字（repo 推到 GitHub） | 照實寫 |

**仍未驗證，留到第 1 階段實測：**

1. Splex.app 只開 `NSAllowsLocalNetworking` 能不能放行公司 GitLab 的明文 http；不行就換 D4 的備案。
2. 區域網路權限詢問會不會出現、被拒時的錯誤碼。
3. `Privacy_LocalNetwork` 錨點實際打開哪一頁（本機 macOS 找不到這個錨點）。
4. 鑰匙圈鎖住時 `security` 的實際行為，5 秒逾時後解鎖視窗是否留在畫面上。
5. `X-Next-Page` 在最後一頁的實際值。
6. `Resources/Info.plist` 在 Debug 與 Release 都能建置、不出現「Multiple commands produce」。
7. 公司 GitLab 的 `/issues` 回不回 task 類型與 `references.full`（`gitlab-sync` 已顯示 Task 張數，間接證實）。
8. 段內換行照原文保留後，和 GitLab 網頁的顯示是否一致。
