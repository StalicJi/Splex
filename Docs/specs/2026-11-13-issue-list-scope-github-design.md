# 我的單：依 Workspace 篩選與 GitHub 來源設計

> 狀態：設計已由使用者逐段確認（2026-11-13，brainstorming）；同日經對抗檢視修訂，使用者拍板 D1～D7 全部採納建議方案（第 12 節）。尚未實作。前一份設計是 `Docs/specs/2026-11-11-gitlab-assigned-list-design.md`（以下稱「GitLab 清單 spec」），本文件只寫改變的部分，沒提到的行為照舊。

## 1. 目的

GitLab 清單目前列出所有專案指派給我或我開的單，使用者要自己找現在這個 Workspace 是哪個專案。這份設計讓清單跟著 Sidebar 選取的 Workspace 走：Workspace 在哪個專案，就只顯示那個專案的 Task 與 Issue；另外加上 GitHub 來源，因為 Splex 自己是 GitHub 專案（`github.com/StalicJi/Splex`）。

成功的樣子：

- 在 Sidebar 選 api-v2 的任一個 Workspace（含 worktree），清單只剩 api-v2 的單；標題列寫「GITLAB  api-v2 · Task 7 · 00:41 更新」。
- 選 splex 的 Workspace，清單顯示 StalicJi/Splex 指派給我或我開的 open issue；標題列寫「GITHUB  Splex · Issue 2 · 00:41 更新」。
- 選一個不是 git 的目錄，清單位置寫清楚原因，而不是空白或顯示別的專案的單。
- 切換 Workspace 時清單立刻換，不等網路（資料已經抓過的話）；畫面上看到的單，就是選單動作（⌘↩、⌥⌘C、拷貝連結）作用的單。

## 2. 範圍

**包含**

- 清單依作用中終端機目錄的 `origin` remote 篩選，只顯示一個專案；清單開著時，在終端機裡 `cd` 到別的 repo 也會跟著換（D6）。
- GitHub 來源：指派給我與我開的 open issue（不含 PR），詳細內容與最近 5 則留言，三個動作照舊。
- GitHub 登入沿用 `gh` CLI（`gh auth token --hostname github.com`）。
- 設定視窗加 GitHub 勾選與狀態。
- 標題列標題依來源與專案變化；選單、按鈕、語音名稱改名「我的單」。
- 拿掉上一輪加的專案列（清單回到「類型段 → 單」兩層）。
- GitLab 清單請求改依更新時間排序（行為改變，第 5.6 節）。

**不包含**

- GitHub 的 Pull Request、GitLab 的 Merge Request。
- 多個專案合併的總覽（「全部」模式）。
- GitHub Enterprise（`github.com` 以外的 GitHub host）。
- SSH 窗格裡遠端 repo 的對應。
- fork 工作流程退回找 `upstream` remote（D5）。
- 任何寫入 GitHub 的動作（2026-11-21 的 issue-reply spec 取代：新增留言這一種寫入已開放，其餘仍不做）。

## 3. 已拍板的決定

| # | 決定 | 理由 |
|---|---|---|
| S1 | 對不到專案時清單顯示說明，不顯示其他專案的單 | 使用者選擇；避免誤以為是這個專案的單 |
| S2 | GitHub 只列 Issue，不列 PR | 和 GitLab「我的單」定義一致、範圍最小 |
| S3 | GitHub token 用 `gh auth token`，不另存 Keychain | 使用者已登入 gh，不用多一份 token |
| S4 | 設定視窗加「使用 GitHub」勾選；勾了才執行 `gh` | 不讓每次啟動都跑外部程式；可以關掉 |
| S5 | 標題列寫「來源＋專案」：`GITHUB  Splex`、`GITLAB  api-v2`；對不到寫「我的單」 | 使用者選擇；專案名稱改由標題列顯示 |
| S6 | 各來源抓「我的單」全部，在本機依專案篩選（做法 1） | 切換 Workspace 立刻有結果、請求數不變；代價是每個來源 100 張上限是全域的 |
| S7 | 拿掉專案列 | 篩選後畫面只有一個專案，專案列沒有資訊量 |
| S8 | 既有 `GitLab*` 型別不改名；新的中性型別用 `Issue*`，GitHub 專屬用 `GitHub*` | 避免一次大規模改名 |
| S9 | 讀作用中終端機的目錄（和 Git 歷史、狀態列同一個來源） | 一致；cd 進哪個 repo 就看哪個 repo |
| S10 | 篩選與選取住在 board（不是畫面）；畫面與選單都只問「目前來源的 board」 | 對抗檢視 B1：畫面看到的單才是動作作用的單 |

## 4. 畫面與互動

### 4.1 入口

- 標題列按鈕出現的條件改成「GitLab 有網址，或 GitHub 有勾選」；兩個都沒有時不在工具列上，清單開著的話關掉。
- 改名「我的單」的地方：工具列按鈕 tooltip「我的單（⌃⌘G）」、工具列項目的 `label` 與開啟狀態的語音描述（「我的單（開啟中）」）、選單「顯示方式 › 我的單」與其中「顯示或隱藏我的單」項目、清單表格的語音名稱「我的單」、設定視窗的說明文字、DESIGN.md／README 的對應段落。子選單其餘項目（重新整理、在瀏覽器開啟、拷貝連結、拷貝成 prompt）與快捷鍵（⌃⌘G、⌘R、⌘↩、⌥⌘C）不變，文字不帶來源名稱。
- 按鈕圖示（`list.bullet.rectangle`）、開啟狀態的呈現不變。

### 4.2 標題列

左邊 Section Header 加摘要，依範圍（第 5.4 節）：

| 範圍 | Section Header | 摘要（`secondaryLabelColor`） |
|---|---|---|
| GitHub 專案 | `GITHUB` | `Splex · Issue 2 · 00:41 更新` |
| GitLab 專案 | `GITLAB` | `api-v2 · Task 7 · 00:41 更新` |
| 對不到（任何原因） | `我的單`（中文不大寫） | 空白 |
| 範圍判斷中超過 300ms（第 5.4 節） | `我的單` | `讀取中…` |
| 專案資料讀取中 | 依來源 | `Splex · 讀取中…` |

- 專案名稱：篩選後有單時，取第一張單 `projectPath` 的最後一段（API 的大小寫，例如 `Splex`）；沒有單時取 origin 路徑的最後一段。專案名稱整段用 Text 字型，不套用「數字、冒號、斜線用 Data 字型」的逐字規則；後面的張數與時間照舊用 Data 字型。
- 張數只算篩選後的單；0 張的類型不寫。全部 0 張時摘要寫 `api-v2 · 00:41 更新`。
- 更新失敗的寫法照 GitLab 清單 spec：FAIL 符號加「更新失敗：…（顯示 10:42 的資料）」，前面仍有專案名稱。
- 右側 ↻ 與 ✕ 不變。↻（⌘R）一律可按（讀取中除外）：清掉目前目錄的 remote 快取並重判範圍，範圍是專案時重新整理該來源；範圍是說明狀態時等同「重試」。

### 4.3 清單

- 兩層：類型段（灰底段標題 `TASK`、`ISSUE`，右側張數）→ 單。拿掉專案列，單列不再縮排。
- 單的第一行仍只寫 `#編號`（專案名稱在標題列）；語音名稱唸完整單號（`Splex#12`）。
- GitHub 的單一律歸 `ISSUE` 段。
- 篩選後沒有單：清單與詳細內容的位置換成置中說明「這個專案沒有指派給你或你開的單。」（沒有按鈕）。來源整體有截斷時另加一行「只抓了最近更新的 100 筆，這個專案的單可能沒有全部列出。」（GitHub 的 100 筆含 PR）。

### 4.4 選取

- board 只在「目前專案」的單裡選取（第 5.3 節）。範圍換到另一個專案時，選取新專案清單的第一張（`byUser: false`，不算已讀）；換回來時不記得先前的選取。
- 同一個範圍內重新整理，選取規則照 GitLab 清單 spec，但「原選取不在就選下一張」「都沒有就選第一張」都只在目前專案的單裡找。
- 範圍不是專案時，board 沒有選取：⌘↩、⌥⌘C、拷貝連結停用。
- 範圍判斷中（第 5.4 節的待定期間），單的動作停用（選單與詳細內容的三顆按鈕），清單仍可捲動。
- 已讀規則不變：只有使用者自己選取（點擊、方向鍵、點已選取的列）才算已讀。

### 4.5 詳細內容（GitHub 的單）

版面與 GitLab 相同（閱讀區字級、按鈕在標題下、寬度上限 760pt）：

- 第一行 `Splex#12 · Issue`。
- byline：「某人 開的 · 指派給你 · 3 天前更新」，規則照 GitLab；作者是 null（帳號已刪除）時寫「已刪除的使用者」。
- 小標：labels 與 milestone；GitHub issue 沒有期限，不顯示期限小標。
- 描述用同一套 Markdown 排版，網頁根網址是 `https://github.com`：根相對連結（`/owner/repo/...`）解析到 github.com，其他相對連結以 repo 網址（`https://github.com/StalicJi/Splex/`）為基準。這和 GitHub 網頁以 issue 頁面為基準不同，是刻意的簡化。GitLab 專屬的 `/uploads/` 規則只在 GitLab 套用。圖片照 GitLab 清單 spec 顯示成連結文字。
- 最近留言：最新 5 則人寫的留言；`user.type == "Bot"` 的留言濾掉；`user` 是 null 的留言照樣顯示，作者寫「已刪除的使用者」。
- 「拷貝成 prompt」的格式照 GitLab 清單 spec 5.5，來源名稱寫 GitHub。

### 4.6 範圍的說明（置中，取代清單與詳細內容）

| 範圍 | 說明 | 按鈕 |
|---|---|---|
| 沒有選取任何 Workspace | 「還沒有任何 Workspace。」 | 無 |
| 作用中窗格正在 SSH | 「SSH 窗格裡的專案不支援，請切到本機的終端機。」 | 無 |
| 不是 git repository（含目錄不存在） | 「這個 Workspace 不是 git repository。」 | 無 |
| 沒有 origin | 「這個 repository 沒有 origin remote。」 | 無 |
| 找不到可用的 git | 「找不到可用的 git（需要 Xcode Command Line Tools）。」 | 無 |
| origin 不是 GitHub，也不是設定的 GitLab | 「origin 在 `host/路徑`，不是 GitHub，也不是設定的 GitLab（`設定的host`）。」；沒有設定 GitLab 時括號改「也還沒設定 GitLab 網址」 | 「打開設定」 |
| origin 是 GitHub，GitHub 沒勾選 | 「這是 GitHub 專案，GitHub 尚未開啟。」 | 「打開設定」 |
| origin 無法解析（本機路徑、`file://` 等） | 「看不懂 origin 的網址：`原文`。」 | 無 |
| 讀 git 失敗（逾時、safe.directory 等） | 「讀取 git remote 失敗：stderr 第一行」（逾時寫「逾時」） | 「重試」 |

- `host/路徑`、`原文`、stderr 用 Data 字型。
- 「打開設定」開設定視窗（同 ⌘,）；「重試」等同 ↻（⌘R），所以有選單項目。
- 判斷中的畫面見第 5.4 節。

## 5. 架構

### 5.1 模組

| 檔案 | 狀態 | 責任 |
|---|---|---|
| `Workspace/GitRemote.swift` | 新 | `GitRemote.parse(_:) -> GitRemote?`：正規化成 `host`（小寫、去 port、去使用者與密碼、去 `www.`）、`path`（去開頭與結尾 `/`、去 `.git`），以及 `isSSHAlias`（scp 式或 `ssh://` 寫法時為 true） |
| `Workspace/IssueScope.swift` | 新 | `IssueScope` 列舉與 `IssueScopeResolver`（第 5.4 節） |
| `Workspace/IssueProvider.swift` | 新 | `IssueSource`、`IssueProvider` 協定：`currentUser()`、`openItems()`、`recentNotes(for:)`，`throws(GitLabError)` |
| `Workspace/GitHubClient.swift` | 新 | 實作 `IssueProvider`，解析 GitHub JSON（第 5.7 節） |
| `Workspace/GitHubTokenReader.swift` | 新 | 實作 `GitLabTokenReading`（第 5.8 節） |
| `Workspace/GitHubPreferences.swift` | 新 | `isEnabled`（UserDefaults `SplexGitHubEnabled`）與 `didChange` 通知 |
| `Workspace/ProcessRunner.swift` | 改 | `ProcessRunning.run` 加 `environment: [String: String]?`（nil 表示繼承 App 的環境） |
| `Workspace/GitLabClient.swift` | 改 | 實作 `IssueProvider`；transport 協定改成 `get(_ url: URL, headers: [String: String])`，header 由 client 組；清單請求加排序參數 |
| `Workspace/GitLabBoard.swift` | 改 | 只認 `IssueProvider` 與環境（第 5.2 節）；篩選與選取（第 5.3 節） |
| `Workspace/GitLabModels.swift` | 改 | `GitLabItem` 加 `source`、`projectPath`；`projectURL` 改成解析時存下的欄位 |
| `Workspace/GitLabError.swift` | 改 | `presentation(for:)`（第 6 節）；新增 `ghNotFound`、`ghNotLoggedIn`、`rateLimited(resetAt:)`、`ssoRequired` |
| `Workspace/GitLabSeenStore.swift` | 改 | key 依來源（GitHub：`SplexGitHubSeen`、`SplexGitHubSeenBaseline`；GitLab 的 key 不變）；`ownerID` 改變時清掉 |
| `Workspace/GitLabSections.swift` | 改 | 拿掉 `GitLabProjectGroup` 與 `projectName(of:)`；`GitLabSection` 回到 `kind` ＋ `items`；保留 `shortReference(of:)` |
| `Workspace/GitLabMarkdown.swift` | 改 | `/uploads/` 規則只在 GitLab 套用 |
| `UI/GitLabViewController.swift` | 改 | 持有 resolver，注入兩個 board；顯示範圍、標題、說明；對外提供第 5.5 節的介面 |
| `UI/GitLabListView.swift` | 改 | 拿掉專案列與縮排；語音名稱改「我的單」 |
| `UI/GitLabDetailView.swift` | 改 | 待定期間停用按鈕；作者 null 的顯示 |
| `UI/GitHubSettingsRow.swift` | 新 | 設定視窗的 GitHub 組（第 7 節） |
| `UI/SettingsWindowController.swift` | 改 | 放入 GitHub 組 |
| `UI/WorkspaceContentViewController.swift` | 改 | 在 `reload()` 把「目錄＋是否 SSH」交給清單；開關清單改走第 5.5 節的介面 |
| `UI/MainWindowController.swift`、`UI/MainMenu.swift` | 改 | 建兩個 board 並注入；按鈕條件、改名、設定變更（第 7 節）；選單驗證與動作改問 `GitLabViewController` |

### 5.2 來源與 board

```swift
enum IssueSource: Equatable, Sendable { case gitLab, gitHub }
```

主視窗建兩個 `GitLabBoard`（各一個來源），一起注入 `WorkspaceContentViewController` 與 `GitLabViewController`。兩個 board 的單不會同時顯示，所以 `GitLabItem.id`（Int）不會撞號，選取、已讀、留言快取照用 Int。

`GitLabEnvironment` 依來源取值，board 不再直接讀 `GitLabPreferences`：

| 欄位 | GitLab | GitHub |
|---|---|---|
| `source` | `.gitLab` | `.gitHub` |
| `isEnabled()` | 有 GitLab 網址 | GitHub 有勾選 |
| `apiBaseURL()` | 設定的網址 | `https://api.github.com` |
| `webBaseURL()`（Markdown 與連結） | 設定的網址 | `https://github.com` |
| `projectHost()`（範圍比對） | 設定網址的 host | 不用（固定 GitHub host 集合） |
| `tokenReader` | `GitLabTokenReader`（Keychain） | `GitHubTokenReader`（gh） |
| `makeProvider(token, transport)` | `GitLabClient` | `GitHubClient` |
| `seenStore` | 現有 key | GitHub key |
| `refetchesUserEachRefresh` | false（照舊只抓一次） | true（`gh auth switch` 換帳號時跟著換） |

- `refresh()`、`loadNotesIfNeeded()` 的前提改成 `isEnabled()`。
- 畫面的 Markdown 與連結一律用 `board.webBaseURL`，不再讀 GitLab 設定。
- `GitLabItem.source` 給 prompt、byline 等需要來源名稱的地方用。
- `GitLabItem.projectPath`：GitLab 取 `references.full` 的 `#` 前面（`group/sub/api-v2`）；沒有 `references.full` 時從 `web_url` 的 `/-/` 前面取，再去掉 base 網址（含路徑前綴）。GitHub 取 `repository_url` 的 `/repos/` 之後（`StalicJi/Splex`）。
- `GitLabItem.ref`：GitLab 照舊；GitHub 是「repo 名稱#編號」（`Splex#12`）。

### 5.3 篩選與選取（住在 board）

```swift
board.setVisibleProject(_ path: String?)   // nil：沒有專案（說明狀態）
board.visibleSections: [GitLabSection]      // 篩選後依類型分段
board.selectedItem: GitLabItem?             // 只會是可見的單
```

- 篩選：`item.projectPath` 與 `path` 不分大小寫相等。
- `setVisibleProject` 改變時：選取原選取（若可見）或可見清單的第一張（`byUser: false`）；沒有可見的單時選取為 nil。只有選取改變時才抓留言。
- `selectionAfterRefresh`、`selectedItem`、`loadNotesIfNeeded` 都只看可見的單。
- `GitLabSections.make` 只吃可見的單；標題列張數、截斷提示都從 `visibleSections` 與 snapshot 的 `isTruncated` 來。
- `reset()`（GitLab 網址改變）時保留 `visibleProject`，只清資料。

### 5.4 範圍判斷

```swift
enum IssueScope: Equatable {
    case noWorkspace
    case resolving
    case project(IssueSource, path: String)
    case sshPane
    case notRepository
    case noOrigin
    case gitUnavailable
    case unsupportedHost(host: String, path: String)
    case gitHubDisabled(path: String)
    case unparsableOrigin(String)
    case failed(reason: String)
}
```

`IssueScopeResolver` 的輸入是 `IssueLocation`（`directory: String?`、`isSSHPane: Bool`），步驟：

1. 沒有目錄 → `.noWorkspace`；`isSSHPane` → `.sshPane`（不執行任何程式）。
2. `FileManager` 檢查目錄存在，不存在 → `.notRepository`。
3. 用 `GitCommandRunner`（`LC_ALL=C`、`GIT_TERMINAL_PROMPT=0`）執行 `git -C <目錄> remote get-url origin`，外加 5 秒逾時：
   - 成功：解析輸出（`git remote get-url` 已展開 `insteadOf`）。
   - stderr 含 `not a git repository` → `.notRepository`；含 `No such remote` → `.noOrigin`；`xcrun: error` 或 `invalid active developer path` → `.gitUnavailable`；其他 → `.failed(reason: stderr 第一行)`；逾時 → `.failed(reason: "逾時")`。
4. `GitRemote.parse` 失敗（本機路徑、`file://`、空字串）→ `.unparsableOrigin(原文)`。
5. remote 是 SSH 寫法（scp 式或 `ssh://`）時，host 先經 `ssh -G <host>` 解析（`/usr/bin/ssh`，`LC_ALL=C`，逾時 2 秒，取輸出的 `hostname` 行，小寫）；失敗或逾時就用原本的 host（D1）。
6. 解析後的 host 屬於 GitHub 集合（`github.com`、`ssh.github.com`；`www.` 已在第 5.1 節去掉）→ GitHub 有勾選時 `.project(.gitHub, path)`，否則 `.gitHubDisabled(path)`。
7. 有 GitLab 網址，且 host 等於 `projectHost()`（不分大小寫、不比 port）→ `.project(.gitLab, path)`；GitLab 網址有路徑前綴（`https://host/gitlab`）而 remote 是 https 時，先從 path 去掉前綴。
8. 其他 → `.unsupportedHost(host, path)`。

快取與並行：

- 只快取「git 結束碼 0 的 remote 輸出」與 `not a git repository`、`No such remote` 兩種結果（依目錄），以及 `ssh -G` 的 hostname（依 host）。逾時、`.failed`、`.gitUnavailable` 不快取。範圍本身不快取（GitHub 勾選、GitLab 網址可能改變，每次用快取的 remote 重算）。
- ↻、「重試」清掉目前目錄的 remote 快取與對應 host 的 `ssh -G` 快取。
- 同一個位置同時只跑一組判斷；位置變了，舊的判斷結果照樣寫進快取，但不套用到畫面（世代編號，同 board）。
- 待定期間（D7）：位置改變後，畫面先沿用目前範圍；300ms 內有結果就直接換，超過就改顯示 `.resolving`（標題「我的單」、摘要「讀取中…」、清單位置置中「讀取中…」）。待定期間單的動作停用（第 4.4 節）。第一次打開清單、沒有可沿用的畫面時直接顯示 `.resolving`。

### 5.5 資料流與接線

1. `WorkspaceContentViewController.reload()` 每次執行時呼叫 `gitLab.setLocation(IssueLocation(...))`：目錄用 `activeDirectory(in:tab:)`（和 Git 歷史、狀態列同一個來源），`isSSHPane` 用和狀態列相同的判斷：`manager.liveSession(sid)?.sshCommand != nil || manager.launchedSSH[sid] != nil`。`setLocation` 對相同的值去重，只記下位置。
2. 清單開著時，位置改變就判斷範圍（D6：cd 到別的 repo 也會換）；清單關著時只記下，不執行任何程式。
3. `GitLabViewController.open()`（打開清單）：判斷目前位置的範圍；範圍是專案時重新整理該來源（照 GitLab 清單 spec「打開時重新整理」，只限目前來源）。
4. 範圍是 `.project(source, path)`：`board(source).setVisibleProject(path)`；該 board 還沒抓過就抓。另一個 board 的 `setVisibleProject(nil)`。
5. 範圍不是專案：兩個 board 都 `setVisibleProject(nil)`；畫面顯示第 4.6 節的說明。
6. `GitLabViewController.close()`：兩個 board 都 `cancelAll()`。

`GitLabViewController` 對外的介面（主視窗的選單驗證與動作只問它，不直接問 board）：

| 介面 | 意義 |
|---|---|
| `isAnySourceEnabled` | GitLab 有網址或 GitHub 有勾選；決定按鈕出現與 ⌃⌘G 能不能按 |
| `currentBoard: GitLabBoard?` | 範圍是專案時是該來源的 board，否則 nil |
| `selectedItem: GitLabItem?` | `currentBoard?.selectedItem`，待定期間為 nil |
| `canRefresh` | 清單開著，且 `currentBoard` 不在讀取中 |
| `open()`、`close()`、`refresh()`、`setLocation(_:)` | 見上 |

### 5.6 GitLab 清單請求的改變

清單請求加 `order_by=updated_at&sort=desc`，讓 100 張上限保留「最近更新」的單（原本預設依建立時間，GitLab 清單 spec 的「最近更新的 100 張」其實不成立）。這是 GitLab 既有行為的改變，測試要另外斷言。其他 GitLab 請求不變。

### 5.7 GitHub API

API 根網址 `https://api.github.com`；網頁根網址 `https://github.com`。Header：`Authorization: Bearer <token>`、`Accept: application/vnd.github+json`、`X-GitHub-Api-Version: 2022-11-28`；保留 URLSession 預設的 `User-Agent`（GitHub 要求）。GitHub client 送出前檢查網址的 scheme 是 https、host 是 `api.github.com`，否則不送。

| 用途 | 請求 |
|---|---|
| 目前使用者 | `GET /user`（每次重新整理都抓） |
| 指派給我 | `GET /issues?filter=assigned&state=open&sort=updated&direction=desc&per_page=100` |
| 我開的 | `GET /issues?filter=created&state=open&sort=updated&direction=desc&per_page=100` |
| 留言 | `GET /repos/{projectPath}/issues/{number}/comments?per_page=100`；留言依 ID 由舊到新，沒有排序參數。`Link` 有 `rel="last"` 時，從它取出 `page=N`，自己組 `...&page=N` 抓最後一頁（不直接用 `Link` 給的網址）；最後一頁濾完不到 5 則且 N>1 時再抓 N-1 頁 |

- 兩個清單請求各 1 頁，依 `id` 去重；`Link` 有 `rel="next"` 就標成截斷。
- 帶 `pull_request` 欄位的項目是 PR，濾掉（濾掉的仍佔 100 筆名額，所以截斷提示寫「100 筆」）。
- 必要欄位：`id`、`number`、`updated_at`、`html_url`，以及 `repository.full_name` 或 `repository_url` 其中之一；缺任何一個就略過這一筆。寬鬆欄位：`title` 缺值為空字串；`body` 為 null 時沒有描述；`user` 為 null 時作者是「已刪除的使用者」（`id` 0）；`labels` 的元素可以是字串或含 `name` 的物件；`milestone` 為 null 時沒有里程碑；`type`（issue types）忽略，`kind` 一律 `.issue`；`dueDate` 為 nil；`projectID` 取 `repository.id`，沒有時 0。
- 使用者：`login`→`username`、`name`→`name`、`id`→`id`。
- 留言的 `hasMore`：人寫的留言總數超過 5 則（依抓到的頁與 `rel="last"` 推算）。
- 錯誤對應見第 6 節；轉址防護照 GitLab（只允許同 scheme、同 host、同 port）。

### 5.8 gh token

- 依序找 `/opt/homebrew/bin/gh`、`/usr/local/bin/gh`、`/opt/local/bin/gh`；取第一個「是一般檔案或指向一般檔案的 symlink、可執行、群組與其他人沒有寫入權限」的。都沒有 → `ghNotFound`。不用 PATH（GUI App 沒有 shell 的 PATH）。
- 執行 `gh auth token --hostname github.com`（`ProcessRunner`，逾時 5 秒），環境變數只帶 `HOME` 與 `PATH=/usr/bin:/bin`（`GH_TOKEN`、`GITHUB_TOKEN`、`GH_CONFIG_DIR` 等一律不傳）。
  - 結束碼 0 且輸出去頭尾空白後非空 → token。
  - stderr 含 `keychain` 或 `security`（不分大小寫）→ `keychainUnavailable`。
  - 其他非 0 結束碼或空輸出 → `ghNotLoggedIn`。
  - 逾時或無法執行 → `keychainUnavailable`。
- 不加 `--no-refresh`（D4）：token 快過期時 gh 會自動續期，這時會連網路。
- 每次抓清單與留言都重新執行（和 GitLab 每次重讀 Keychain 一致）。token 只在記憶體，不寫 log、網址、錯誤訊息；gh 的 stderr 只用來分類，不顯示給使用者。

## 6. 錯誤處理

錯誤的顯示位置照 GitLab 清單 spec（從沒成功過：置中說明＋動作；成功過：保留舊清單＋FAIL 摘要）。範圍的說明（第 4.6 節）優先於來源的錯誤。

`GitLabError.presentation(for source: IssueSource) -> (message: String, hint: (command: String, note: String)?, offersPrivacySettings: Bool)`；畫面一律用它，依 `board.source` 取。保留不帶參數的 `message`，等於 `presentation(for: .gitLab).message`，GitLab 的文字完全不變。GitHub 的對應：

| 錯誤 | GitHub 訊息 | 可拷貝指令 |
|---|---|---|
| `ghNotFound` | 「找不到 gh。請先安裝 GitHub CLI：」 | `brew install gh` |
| `ghNotLoggedIn` | 「gh 尚未登入。請在終端機執行：」 | `gh auth login` |
| `keychainUnavailable` | 「無法從 gh 取得登入（鑰匙圈鎖定、逾時或無法執行）。」 | 無 |
| `unauthorized` | 「GitHub token 無效或已過期（HTTP 401）。請在終端機執行：」 | `gh auth refresh` |
| `rateLimited(resetAt:)` | 「GitHub API 次數用完，HH:MM 後再試。」 | 無 |
| `ssoRequired` | 「這個組織要求 SSO 授權。請在終端機執行：」 | `gh auth refresh` |
| `forbidden` | 「GitHub token 權限不足（HTTP 403）。」 | 無 |
| `unreachable` | 「連不上 GitHub（api.github.com）。」 | 無；`offersPrivacySettings` 為 false |
| `redirectedToOtherHost` | 「GitHub 要求轉址到其他主機，已拒絕（不會把 token 送過去）。」 | 無 |
| `http`、`network`、`badFormat`、`cancelled` | 把 GitLab 文字裡的「GitLab」換成「GitHub」 | 無 |
| `notConfigured` | 「GitHub 尚未開啟。」（範圍判斷會先擋下，正常不會出現） | 無 |
| `tokenNotFound`、`insecureHTTPBlocked` | 不會發生（GitHub 不讀 Keychain、一律 https）；保留 GitLab 文字 | — |

次數限制與 SSO 的判斷（GitHub）：

- 429 → `rateLimited`。
- 403 且（`x-ratelimit-remaining` 為 0，或有 `retry-after`）→ `rateLimited`。
- 403 且有 `x-github-sso` → `ssoRequired`。
- 其他 403 → `forbidden`。
- 重試時間：有 `retry-after` 時是現在＋秒數；否則取 `x-ratelimit-reset`（epoch 秒）；都沒有時訊息寫「稍後再試」。

留言抓不到只影響「最近留言」段，照 GitLab。

## 7. 設定

設定視窗在 GitLab 組下面加 GitHub 組（`GitHubSettingsRow`）：

- 勾選框「使用 GitHub（沿用 gh 的登入）」。
- 下方一行 `secondaryLabelColor` 狀態，旁邊文字動作「重新檢查」（只在勾選時可按）。
- 只有勾選的當下與按「重新檢查」時才執行 gh（第 5.8 節的同一套）；打開設定視窗不執行。通常不連網路（token 快過期時 gh 會自動續期）。
- 狀態文字（五種）：
  - 沒勾選：「勾選後，GitHub 專案的 Workspace 會顯示指派給你或你開的 issue。」
  - 檢查中：「檢查 gh 的登入…」
  - 成功：「已取得 gh 的登入。」
  - `ghNotLoggedIn`：「gh 尚未登入：在終端機執行 gh auth login。」
  - `ghNotFound`：「找不到 gh：brew install gh。」
  - `keychainUnavailable`：「無法執行 gh（鑰匙圈鎖定、逾時或無法執行）。」
- 過期的檢查結果不得蓋掉新狀態（同 GitLab 設定列的規則）。

設定變更的處理（主視窗收到 `GitLabPreferences.didChange` 或 `GitHubPreferences.didChange`）：

1. GitLab 網址真的改變：GitLab board `reset()`（照舊，含清 GitLab 已讀紀錄）。
2. GitHub 取消勾選：GitHub board `cancelAll()` 並清掉清單資料與 `me`，**不清已讀紀錄**（D3）。勾選時不立刻抓。
3. 兩種變更之後都一樣：更新按鈕出現與否；兩個來源都關掉時，清單開著就關閉；否則清單開著時用快取的 remote 重算目前範圍（不重跑 git），範圍是專案且該來源還沒抓過就抓。

已讀紀錄：GitHub board 每次重新整理都抓 `/user`；`me.id` 和已讀紀錄記下的帳號 id 不同（`gh auth switch` 換帳號）時，清掉 GitHub 的已讀紀錄並重新建立基準。

## 8. 邊界情況

| 情況 | 行為 |
|---|---|
| Workspace 是 worktree | `remote get-url origin` 和主 repo 相同 → 同一個專案 |
| origin 的路徑大小寫和 API 不同（`stalicji/splex`） | 比對不分大小寫 |
| GitLab 子群組路徑 | 整條路徑比對（`a/b/c`） |
| GitHub 多帳號的 ssh 別名（`git@github.com-work:o/r`） | `ssh -G` 解析成 `github.com` → GitHub |
| SSH over 443（`ssh://git@ssh.github.com:443/o/r`） | host 屬於 GitHub 集合 |
| 公司 GitLab 的 ssh remote 用 IP 或別名 | `ssh -G` 解析後等於設定的 host 才算；用 IP 而設定也是同一個 IP 時直接相等 |
| 從 gitlab.com、bitbucket 等 clone 的專案 | `.unsupportedHost`，不會顯示成「沒有單」 |
| 同一個專案的單超過 100 筆全域上限 | 可能漏單，顯示第 4.3 節的截斷提示 |
| 切 Workspace 時判斷還沒回來又切走 | 舊結果寫進快取但不套用；待定規則見第 5.4 節 |
| GitHub 的 issue 被轉移到別的 repo | 依 `repository_url` 的新路徑歸屬 |
| repo 改名或搬家，origin 還是舊路徑 | API 回新路徑，對不上 → 顯示「沒有單」；列進已知限制 |
| 清單關著時切換 Workspace 或 cd | 只記位置，不執行任何程式；打開時才判斷 |
| GitHub 勾選但 gh 沒登入 | 範圍是 GitHub 專案時顯示 `ghNotLoggedIn` 說明與指令 |
| ssh 結束回到本機 shell | `sshCommand` 清掉後下一次 `reload()` 改判本機目錄 |
| 手打 `ssh` 進遠端 | `sshCommand` 有值 → `.sshPane` |

## 9. 分階段

1. `GitRemote` 解析、`ProcessRunning` 加環境變數、`IssueScope` resolver（純邏輯＋假執行器）。
2. `IssueProvider` 與 transport header 介面、`GitLabItem` 加欄位、`GitLabEnvironment` 依來源、board 的篩選與選取、已讀紀錄分來源、GitLab 清單排序參數（GitLab 其他行為不變）。
3. GitHub token reader、client、preferences、錯誤的 `presentation(for:)`。
4. 清單：拿掉專案列、依範圍篩選、標題列、範圍說明、待定期間。
5. 主視窗接線：兩個 board、位置傳遞、`GitLabViewController` 介面、按鈕條件、改名「我的單」、設定變更。
6. 設定視窗的 GitHub 組。
7. 文件（README、DESIGN.md、PRODUCT.md、KNOWN_ISSUES.md）。
8. 全套測試與實機驗收。

## 10. 測試

單元測試不連網路、不讀 Keychain；不執行 `gh`、`git`、`ssh`（一律用假的執行器、token reader、transport）。例外是用 `/usr/bin/env` 驗證 `ProcessRunner` 的環境變數傳遞。

| 測試類別 | 驗什麼 |
|---|---|
| `GitRemoteTests` | https、`git@host:path`、`ssh://git@host:2222/path`、`https://user:pass@host/path`（帳密不進結果）、`www.github.com`、`git@github.com-work:o/r`（`isSSHAlias`）、`git://`、有無 `.git`、`.git/` 結尾、子群組、大小寫、IPv6 `[::1]`；`file://`、本機絕對路徑、相對路徑 `../repo`、空字串與亂碼回 nil |
| `ProcessRunnerTests`（擴充） | `environment` 給值時子程序只看到那些變數（`/usr/bin/env`）；nil 時繼承 |
| `IssueScopeTests` | 沒有目錄、SSH 窗格不執行任何程式；目錄不存在；`not a git repository`、`No such remote`、`xcrun: error`、`dubious ownership`（`.failed` 帶 stderr 第一行）、逾時；GitHub host 有勾／沒勾；ssh 別名經 `ssh -G` 解析成 github.com；GitLab host 相同／不同／`ssh -G` 解析後相同；GitLab 前綴路徑；gitlab.com 落到 `.unsupportedHost`；快取規則（成功與兩種已知錯誤快取，逾時不快取，清快取後重跑）；過期結果寫快取但不套用；git 呼叫帶 `LC_ALL=C` |
| `GitHubClientTests` | 兩個 filter 合併去重；請求帶 `sort=updated&direction=desc`；濾掉 PR；`Link` next → 截斷；header 正確、沒有 `PRIVATE-TOKEN`；欄位對應與寬鬆規則（`labels` 字串／物件、`user` null、缺必要欄位略過）；留言最後一頁、不足 5 則補抓前一頁、濾 Bot、`hasMore`；送出前 host 檢查；401、403、403＋remaining 0、403＋`retry-after`、429、403＋`x-github-sso`、轉址到別的 host |
| `GitLabClientTests`（擴充） | 清單請求帶 `order_by=updated_at&sort=desc`；只送 `PRIVATE-TOKEN` |
| `GitHubTokenReaderTests` | 參數含 `--hostname github.com`；環境只有 `HOME` 與固定 `PATH`；搜尋路徑順序與檔案權限檢查；成功（去空白）、找不到 gh、stderr 含 keychain、非 0 結束碼、空輸出、逾時 |
| `GitLabErrorTests`（擴充） | GitLab 的 `message` 不變；GitHub 的訊息、指令、`offersPrivacySettings` 為 false |
| `GitLabBoardTests`（擴充） | 改用 provider 後既有測試全過；只開 GitHub（沒有 GitLab 網址）也能抓與抓留言；`setVisibleProject` 後選取只在可見的單裡、範圍 nil 時沒有選取、重新整理後不會選到別的專案；GitHub 每次重新整理抓 `/user`、帳號 id 改變清已讀；GitHub 已讀紀錄用新 key、取消勾選不清 |
| `GitLabSectionsTests`（改） | 不再分專案組；類型排序與新到舊照舊 |
| `GitLabModelsTests`（改） | `projectURL`、`projectPath` 的解析與 fallback |
| `GitLabViewTests`（擴充） | 依範圍篩選；切換專案選第一張；標題列兩種來源的摘要（0 張類型不顯示、名稱帶數字時整段 Text 字型、名稱用 API 大小寫）；第 4.6 節每一種說明與按鈕；篩選後沒有單與截斷提示；待定 300ms 內不閃、超過顯示讀取中且動作停用；沒有專案列；GitHub 描述以 github.com 為基準排版 |
| `GitHubSettingsTests`（新） | 勾選／重新檢查才讀 gh；五種狀態；過期結果不覆蓋 |
| `GitLabCoverTests`、`MenuCoverageTests`、`MainMenuShortcutTests`（擴充） | 只開 GitHub 時按鈕出現、⌃⌘G 與 ⌘R 可按；GitLab 網址清空但 GitHub 開著時清單不關、範圍重算；兩邊都關時清單關閉；改名「我的單」（選單、工具列 label、語音）；`reload()` 傳位置；範圍不是專案或待定時 ⌘↩、⌥⌘C 停用；GitLab 讀取中時看 GitHub 專案仍可 ⌘R |
| `GitHubLiveCheckTests`（新） | 沒有 `SPLEX_LIVE_GITHUB=1` 就 skip；有時實際呼叫 gh 與 api.github.com，只讀。子代理不得設這個變數 |

既有測試的連鎖修改：`GitLabTestFixtures.item` 加 `source`、`projectPath`（預設 `group/web`，和 fixture 的 webURL 一致）；`GitLabTokenReaderTests` 的假執行器跟著協定加 `environment`；GitLab 的假 transport 改成收 headers。

實機代驗（只有主線做，子代理不得執行 gh）：splex Workspace 顯示 GitHub issue，張數與 `gh issue list --repo StalicJi/Splex --state open --limit 200 --assignee @me` 和 `--author @me` 去重後一致；api-v2、模擬器 A、模擬器 B 的 Workspace 各自只顯示自己的單；非 git 目錄、SSH 窗格顯示說明；cd 到別的 repo 時清單跟著換；深淺色截圖。

使用者驗收：設定勾選與取消 GitHub 時按鈕出現與消失；Sidebar 連續切換 Workspace 時清單跟著換、不閃爍；斷網切到 GitHub 專案顯示「連不上 GitHub」；只開 GitHub、清空 GitLab 網址時清單仍可用。

## 11. 文件與已知限制

- README：清單改名「我的單」、依 Workspace 篩選、GitHub 需要 gh 與勾選。
- DESIGN.md：GitLab 檢視段改寫（標題列來源＋專案、拿掉專案列、範圍說明、待定期間）；第 188 行工具列按鈕描述與 Behavior Rules 中的 GitLab 字樣。
- PRODUCT.md：功能描述更新。
- Docs/KNOWN_ISSUES.md 新增：
  - 每個來源 100 筆上限是全域的（GitHub 的 100 筆含 PR），單很多時可能漏單。
  - repo 改名或搬家後，origin 還是舊路徑時對不上（請更新 origin）。
  - fork 工作流程（issue 在 upstream）不會顯示 upstream 的單。
  - gh 只支援 Homebrew 與 MacPorts 的安裝路徑；`GH_CONFIG_DIR`、`XDG_CONFIG_HOME` 自訂設定位置不支援；不支援 GitHub Enterprise。
  - 組織開了 OAuth App 存取限制又沒核准 GitHub CLI 時，該組織的單可能不會出現（未證實）。

## 12. 對抗檢視紀錄

2026-11-13 派一個子代理對照程式與 GitHub 官方文件審查初稿：Blocker 1、Major 12、Minor 18，全文在 session scratchpad 的 `scope-github-findings.md`。所有問題都已修進上文；下面是使用者拍板的取捨（2026-11-13，D1～D7 全部採納建議）：

| # | 問題 | 建議（已寫進上文） | 另一個選項 |
|---|---|---|---|
| D1 | 非 GitHub 的 origin 要不要比對 host | 要：`ssh -G` 解析 ssh 別名；GitLab 要 host 等於設定的 host，否則 `.unsupportedHost` | 只比路徑：ssh 用別名或 IP 一定對得上，但 gitlab.com、GitHub 的 ssh 別名會顯示成「沒有單」 |
| D2 | GitHub 用 `/issues` 還是 Search API | `/issues` 加 `sort=updated`；截斷提示寫「100 筆（含 PR）」 | Search API 可直接排除 PR，但每分鐘 30 次、欄位不同 |
| D3 | 取消勾選 GitHub 要不要清已讀紀錄 | 不清；只在 `gh` 換帳號時清 | 清掉：重新勾選時新動態全部歸零 |
| D4 | gh 的環境與自動續期 | 只帶 `HOME`、固定 `PATH`；不加 `--no-refresh`（快過期時自動續期，會連網路） | 加 `--no-refresh`：保證不連網路，但 token 過期時直接 401 |
| D5 | fork 要不要退回找 `upstream` | 這一輪不做，列已知限制 | 做：origin 對不到單時再試 upstream |
| D6 | 清單開著時 cd 要不要即時換 | 要：接在 `reload()`，去重，只在清單開著時判斷 | 不要：只在切 Tab、切 Workspace、打開、重新整理時判斷 |
| D7 | 範圍判斷中怎麼顯示 | 沿用舊畫面 300ms，超過顯示「讀取中…」；待定期間停用單的動作 | 一律立刻顯示「讀取中…」（切換時會閃） |

另外由審查衍生、已直接修正的重點：篩選與選取住在 board（S10）；board 依來源取得啟用狀態與網址（第 5.2 節）；SSH 判斷改用 `sshCommand`；git 改用 `GitCommandRunner`（`LC_ALL=C`）；GitLab 清單請求改依更新時間排序（第 5.6 節，行為改變）；`gh auth token` 加 `--hostname github.com`；留言分頁自己組網址並檢查 host；錯誤訊息依來源的 `presentation(for:)`；改名「我的單」的完整清單；設定視窗狀態五種。
