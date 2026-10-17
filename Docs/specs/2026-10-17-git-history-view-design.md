# Git 歷史檢視設計

日期：2026-10-17
狀態：待審閱

## 1. 目的

在 Splex 裡提供類似 Fork 的唯讀 Git 歷史檢視，不必離開 Splex 就能檢查 AI agent 在目前 Workspace 的分支上做了哪些 commit、改了哪些檔案、內容差異是什麼。按一下就切過去，再按一下回到終端機。

對應 PRODUCT.md 規劃中的「Inspector 擴充（Git diff 摘要）」，但以中央內容區的完整畫面呈現。

**成功標準**

- 從任一 Workspace 按工具列按鈕或 ⌘⇧G，中央區塊切成該 Workspace 目錄所在 repo 的歷史畫面。
- 能看到 commit 清單、單一 commit 的詳情、各檔案的 diff，以及該 commit 當下的檔案樹與檔案內容。
- 切回終端機時，終端機程序與畫面狀態完全不受影響。

## 2. 範圍

**包含**

- 唯讀：分支歷史、commit 詳情、diff、檔案樹與檔案內容。
- 預設顯示 HEAD 所在分支，可用下拉選單改看其他本機或遠端分支（只切換檢視，不 checkout）。
- 詳情三個分頁：Commit、Changes、File Tree。
- 每個 Workspace 各自記住目前是終端機模式還是 Git 模式，只存在記憶體。

**不包含**

- 任何寫入操作：stage、commit、checkout、push、pull、rebase、stash 等。
- 未提交的變更（working tree／staged diff）。
- 模式持久化：重開 App 一律回到終端機模式，不改 `WorkspaceDocument` schema。
- 自動輪詢更新。

## 3. 介面與互動

**入口**

- 工具列右側、Inspector 按鈕左邊加一個切換按鈕（SF Symbol 如 `clock.arrow.circlepath`），按下時呈現選取狀態。
- 「顯示方式」選單新增「Git 歷史」項目，快捷鍵 ⌘⇧G，項目前顯示勾選狀態。
- 沒有選取任何 Workspace 時，按鈕與選單項目停用。

**Git 模式下的中央內容區**

- 隱藏 Tab 列與底部狀態列（兩者都描述終端機），由 Git 畫面自己的標頭取代。
- 終端機區域只是隱藏，程序照常執行，「需要注意」提示照常運作。
- Focus Mode 下也可以切換；Git 畫面不受 Focus Mode 影響。

**版面**

```
┌ 標頭：分支選單 ▾   ·   repo 路徑   ·   [重新整理]  ────────────┐
├ Commit 清單（NSTableView）                                      │
│   refs 標籤＋訊息標題 │ 作者 │ 短 SHA │ 時間                     │
├──────────────── 可拖曳的水平分隔線 ─────────────────────────────┤
│ [Commit] [Changes] [File Tree]                                  │
│   選取 commit 的詳情                                             │
└─────────────────────────────────────────────────────────────────┘
```

- **Commit 分頁**：作者姓名與 email、作者時間、refs、完整 SHA（可拷貝）、parents（可點擊跳轉）、完整訊息（等寬字型）、變更檔案清單（狀態標示 A/M/D/R＋路徑）。點擊檔案清單的項目會切到 Changes 分頁並選取該檔。
- **Changes 分頁**：左側變更檔案清單，右側該檔的 unified diff，新增行、刪除行、hunk 標頭分別上色。
- **File Tree 分頁**：左側該 commit 當下的檔案樹（NSOutlineView，展開時才讀取該層），右側選取檔案的內容（等寬字型、唯讀）。

**鍵盤**

- 清單內上下鍵換 commit；⌘R 重新整理（只在 Git 模式啟用）；⌘⇧G 或 Esc 回到終端機。
- 標頭、清單、分頁與檔案清單都能用 Tab 鍵到達。

## 4. 架構

相依方向維持 `UI → Workspace`，Workspace 層不 import AppKit。

### 4.1 Workspace 層

| 型別 | 職責 |
|---|---|
| `GitRepository`（protocol）＋ `GitCLIRepository` | 對外的查詢介面，內部負責執行 git、解析、錯誤轉換 |
| `GitCommandRunner` | 執行 `/usr/bin/git`，收集 stdout／stderr，支援取消（`terminate()`） |
| `GitOutputParser` | 純函式，把各指令的輸出解析成模型 |
| `GitModels` | `GitRef`、`GitCommit`、`GitCommitDetail`、`GitFileChange`、`GitTreeEntry`、`GitDiff`、`GitError` |

對外介面：

```swift
protocol GitRepository: Sendable {
    func refs() async throws -> GitRefs                          // 目前 HEAD 與所有本機／遠端分支
    func log(ref: String, skip: Int, limit: Int) async throws -> [GitCommit]
    func commitDetail(sha: String) async throws -> GitCommitDetail
    func diff(sha: String, path: String) async throws -> GitDiff
    func tree(sha: String, directory: String) async throws -> [GitTreeEntry]
    func fileContent(sha: String, path: String) async throws -> GitFileContent
}
```

`GitCLIRepository(directory:)` 以作用中終端機所在的目錄建立（終端機沒有回報目錄時才用 Workspace 的 `workingDirectory`），與狀態列、Sidebar 顯示的 branch 一致。`GitDiff` 與 `GitFileContent` 內含 `isTruncated` 與 `isBinary` 旗標，UI 不必自己判斷。

### 4.2 UI 層

| 型別 | 職責 |
|---|---|
| `GitHistoryViewController` | 標頭、commit 清單、下方分頁的組裝；持有目前的 `GitRepository` 與請求流水號 |
| `GitCommitDetailView` | Commit 分頁 |
| `GitChangesViewController` | Changes 分頁（檔案清單＋diff） |
| `GitFileTreeViewController` | File Tree 分頁（outline＋檔案內容） |
| `GitDiffTextView` | 把 `GitDiff` 轉成上色的 `NSAttributedString` 顯示 |
| `WorkspaceContentViewController` | 新增 `contentMode`（`.terminal`／`.git`），以 `WorkspaceID` 為 key 存在記憶體的字典；依模式切換顯示 |
| `MainWindowController` | 工具列按鈕、選單 action `toggleGitHistory(_:)` 與啟用狀態驗證 |
| `MainMenu` | 「顯示方式」選單新增項目 |

顏色使用系統語意色（`systemGreen`／`systemRed` 加透明度作為行背景），淺色與深色外觀都要對比足夠；遵守「提高對比」設定。

## 5. 資料流

| 使用者動作 | 背景查詢 | 畫面更新 |
|---|---|---|
| 進入 Git 模式 | `refs()`＋`log(HEAD, 0, 500)` | 填入分支選單與清單，選取第一筆 |
| 切換分支選單 | `log(ref, 0, 500)` | 換掉清單 |
| 捲到清單底部 | `log(ref, 已載入數, 500)` | 接在清單後面；回傳少於 500 筆表示已到底 |
| 選取 commit | `commitDetail(sha)` | Commit 分頁；Changes 檔案清單同步更新 |
| Changes 選取檔案 | `diff(sha, path)` | 上色 diff |
| File Tree 展開資料夾 | `tree(sha, directory)` | 展開該層 |
| File Tree 選取檔案 | `fileContent(sha, path)` | 顯示內容 |
| 點擊 parent SHA | 不需要；不在已載入範圍時繼續分頁載入，最多再載入 2,000 筆，仍找不到就提示 | 跳到並選取該 commit |
| 重新整理（⌘R） | 重跑 `refs()`＋目前分支的 `log` | 盡量保留原本選取的 commit |

**git 指令**

所有指令都帶 `-C <目錄>`、`--no-pager`、`-c core.quotePath=false`，環境變數加 `GIT_OPTIONAL_LOCKS=0`（避免和 agent 同時操作 git 時搶 index 鎖）與 `LC_ALL=C`（錯誤訊息格式固定）。

| 查詢 | 指令 |
|---|---|
| refs | `symbolic-ref -q HEAD`、`rev-parse HEAD`、`for-each-ref --format=<欄位以 %x1f 分隔> refs/heads refs/remotes` |
| log | `log <ref> -z --decorate=full --format=<%H %P %an %ae %at %D %s，以 %x1f 分隔> --skip=N -n 500` |
| commitDetail | `show <sha> -z --format=<含 %B> --name-status -M`；merge commit 加 `--first-parent -m`，只和第一個 parent 比較 |
| diff | `show <sha> --format= -M -- <path>`；merge commit 同樣加 `--first-parent -m`，與 commitDetail 的範圍一致；root commit 由 `show` 自動與空樹比較 |
| tree | `ls-tree -z <sha> -- <directory>/`（根目錄不帶路徑） |
| fileContent | `cat-file -s <sha>:<path>` 取得大小，再 `cat-file -p <sha>:<path>` |

**過時請求**

- Commit 清單、詳情、diff、檔案內容各自有一個遞增的請求流水號；結果回來時流水號不是最新的就丟棄。
- 新請求開始時取消同一區塊的舊 Swift Task，`GitCommandRunner` 在取消時對子程序呼叫 `terminate()`。
- 切回終端機模式或切換 Workspace 時，取消該畫面所有進行中的請求。

**快取**

- 每個 `GitHistoryViewController` 只在記憶體保留目前分支已載入的 commit 清單與最近一個 commit 的詳情；不做跨 Workspace 的共用快取（YAGNI）。
- 再次進入 Git 模式時重新讀取，不沿用舊結果。

## 6. 錯誤處理與邊界情況

`GitRepository` 只拋出 `GitError`：

```swift
enum GitError: Error, Equatable {
    case notARepository
    case gitNotFound
    case commandFailed(stderr: String)
}
```

| 情況 | 判斷方式 | 行為 |
|---|---|---|
| 目錄不是 repo | stderr 含 `not a git repository` | 整頁空狀態「這個目錄不是 Git repository」＋「回到終端機」按鈕 |
| 找不到 git／未安裝 Command Line Tools | `/usr/bin/git` 無法執行，或 stderr 含 `xcrun: error` | 整頁空狀態「找不到 git」＋ stderr 第一行 |
| 空 repo | `rev-parse HEAD` 失敗且 `symbolic-ref` 成功 | 清單空狀態「這個分支還沒有 commit」 |
| detached HEAD | `symbolic-ref` 失敗 | 分支選單顯示「HEAD（detached, 短 SHA）」 |
| 個別指令失敗（ref 被刪除等） | 其他非零結束碼 | 只在該區塊顯示錯誤訊息與「重新整理」，不跳 alert |
| diff 過大 | 超過 5,000 行或 1 MB | 只顯示前段，附提示「diff 過大，已截斷」 |
| 檔案內容過大 | `cat-file -s` 超過 1 MB | 不讀取，顯示「檔案過大（大小）」 |
| 二進位檔 | diff 含 `Binary files`；內容前 8 KB 含 NUL | 顯示「二進位檔案」 |
| 特殊檔名 | 一律 `-z` 解析，並設定 `core.quotePath=false` | 中文、空白、換行都能正確顯示 |
| 執行很久 | 超過 10 秒 | 該區塊顯示讀取中與「取消」 |
| submodule | `ls-tree` 類型為 `commit` | 檔案樹顯示為不可展開的項目並標示 submodule |

## 7. 測試策略

| 層級 | 內容 | 做法 |
|---|---|---|
| Parser 單元測試 | log、show（name-status）、ls-tree、for-each-ref、diff hunk；涵蓋中文檔名、檔名有空白、merge commit、root commit、rename（`R100`）、二進位檔、空輸出 | 固定字串輸入，純函式測試，比照現有 `GitWorktree.parse` |
| `GitCLIRepository` 整合測試 | 對真實 repo 執行所有查詢並比對結果 | 測試時在暫存目錄 `git init`，建立數個 commit、分支、rename、二進位檔，結束時刪除 |
| 錯誤路徑 | 非 repo 目錄、空 repo、不存在的 ref、取消進行中的請求 | 同上 |
| UI 狀態 | 各 Workspace 各自記住模式；切換模式不影響 `TerminalAreaView` 與 Session；過時結果被丟棄；選單項目的啟用與勾選狀態 | 比照 `MainWindowLayoutTests` 與 `FakeTerminalEngine`，注入假的 `GitRepository` |
| 手動驗證 | 在本專案與一個大型 repo 實際操作：捲動與分頁載入、diff 上色、淺色／深色、提高對比、VoiceOver | Debug 版 |

## 8. 預設值

| 項目 | 值 |
|---|---|
| 每批載入 commit 數 | 500 |
| 跳到 parent 時最多額外載入 | 2,000 |
| diff 截斷門檻 | 5,000 行或 1 MB |
| 檔案內容上限 | 1 MB |
| 讀取中提示出現時間 | 10 秒 |
| 快捷鍵 | ⌘⇧G 切換、⌘R 重新整理（僅 Git 模式）、Esc 回到終端機 |
| git 路徑 | `/usr/bin/git`（沿用 `GitWorktree`） |

## 9. 風險與待驗證事項

- **⌘R 與終端機輸入**：⌘R 只在 Git 模式啟用。實作時要確認在終端機模式下停用的選單項目不會攔截按鍵，讓按鍵照常傳給終端機。
- **Esc 回到終端機**：Esc 只在焦點位於 Git 畫面時處理，不能影響其他元件（例如分支選單展開時，Esc 應該只關閉選單）。
- **大量 commit 的效能**：`NSTableView` 要以 view-based 重用 cell；diff 上色在背景產生 `NSAttributedString`。
- **文件更新**：實作完成後，同步更新 `Docs/WORKSPACE_ARCHITECTURE.md` 的模組表與 PRODUCT.md 的「已有」清單。

## 10. 分支圖（2026-10-17 補充）

commit 清單最左邊加入 Fork 風格的分支圖。

- **排序**：`git log` 加 `--date-order`，保證 child 一定在 parent 之前；預設排序在 commit 時間有偏差時會把 parent 排在前面，分支圖會錯亂。代價是 git 要先走完整個歷史才開始輸出，超大 repo 的第一頁會慢一些。
- **lane 配置**（`Workspace/GitGraphLayout.swift`，純函式）：每條 lane 記住接下來在等哪個 commit。等到的 commit 放在那條 lane；多條在等同一個 commit 表示匯合。第一個 parent 沿用同一條 lane，其他 parent 另開 lane；第一個 parent 已經在右邊的 lane 等待時，把那條併過來，主線維持在左邊。狀態保留，分頁載入時接著算。
- **繪製**（`GitGraphCellView`）：每列畫上半段與下半段的線，換 lane 用 S 形曲線；HEAD 所在 commit 畫空心圓。lane 顏色從 8 個系統色輪替，第一條為橘色。欄寬依 lane 數調整，最多畫 12 條。
- **標籤**：外框加淡色底，顏色跟 commit 所在的 lane；目前分支加 ✓、遠端分支加雲朵、tag 加標籤圖示。
- **訊息**：開頭符合 `Type(Scope)!:` 的 conventional commit 前綴用粗體。
- **範圍**：只畫目前選取分支可到達的歷史，不同時顯示所有分支。

## 11. Diff 檢視器、Changes 資料夾樹、Commit 內嵌 diff、語法上色（2026-10-17 補充）

分三個階段實作，每個階段附深色與淺色截圖確認。

**第一階段：diff 模型與檢視器**

- **對齊模型**（`Workspace/GitDiffLayout.swift`，純函式）：把 unified diff 轉成列。並排模式每列有舊側（舊行號＋內容）與新側（新行號＋內容）；連續的刪除與新增一對一配對，多出來的一側為空，畫成灰色補齊塊。hunk 標頭各自一列。單欄模式每行一列，帶舊、新行號。`\ No newline at end of file` 不算行號、不顯示。
- **檢視器**（`GitDiffView`）：view-based `NSTableView`，一列一組對齊的行。整行底色（新增綠、刪除紅、補齊灰）、行號欄直接畫在列上，左右天然同步捲動並重用列。文字欄寬取最長一行與可用寬度的較大值，超出時整個表格水平捲動。並排／單欄可切換，選擇記在 UserDefaults。
- **上一個／下一個修改**：按鈕與 ⌥⌘↑／⌥⌘↓，捲到上一個或下一個 hunk。
- **複製**：選取列後 ⌘C，複製那幾行內容（新側優先）。表格不支援任意框選文字。

**第二階段：Changes 分頁**

- 上方 commit 摘要列：作者頭像（姓名首字母＋依姓名決定的顏色）、作者、短 SHA、時間、標題。
- 左側改為資料夾樹（`NSOutlineView`，預設全部展開），檔案帶狀態字母與依副檔名的圖示；上方搜尋框過濾檔名。
- 右側上方是檔案路徑與工具按鈕（上一個／下一個、並排／單欄），下方是 diff 檢視器。

**第三階段：Commit 內嵌 diff 與語法上色**

- Commit 分頁改為可捲動的版面：資訊與訊息（含頭像）在上，檔案清單在下；點檔名展開或收合該檔 diff，嵌在檔名下方，高度依內容、超過 600pt 時內部捲動；右上角「Expand All」。
- 語法上色採自寫輕量 tokenizer：每種語言定義關鍵字、字串、註解、數字、型別（大寫開頭）的規則，在背景上色，顏色用系統語意色。先支援 Swift、TS/JS、JSON、Markdown、Shell、YAML、Python、Go；未知副檔名不上色。

**不包含**：空白字元顯示、自動換行、展開更多 context、行內（單字層級）差異標示、第三方上色套件。
