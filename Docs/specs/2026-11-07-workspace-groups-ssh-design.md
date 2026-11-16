# Workspace 分組與 SSH 連線管理設計

> 已實作（commit 範圍：`84c4a30` 之後，到最終整體審查修正的最後一個 commit，也就是 `c9b59ad`，共 33 個 commit；使用者驗收後追加的 Sidebar 三層樣式是 `4a0ca00`，以及同步本文件、README、DESIGN.md 的文件 commit；2026-11-08 再改成群組全部收起、Orca 式群組樣式與 SSH 連線圖示）。實作時和原文不同之處以「實作時調整」標明。

2026-11-07。本版已納入對抗檢視（攻方 A 正確性、攻方 B 介面化簡、守方查證）的結論與使用者拍板，紀錄見第 11 節。

## 1. 目的

使用者有兩個日常的麻煩，都出在 Sidebar：

- **同一個專案開很多個 Workspace：** 例如 `l1-ems` 有 5 個 Workspace（茂林案、中華系整、苗栗案、屏東案、部署），在清單裡攤平，看不出它們是一組，也佔空間。
- **SSH 連線沒有家：** 每次都在窗格裡手打 `ssh icpsi-lab@192.168.105.216`；連上之後，窗格標題列和狀態列還顯示本機路徑與 branch，看起來像在本機，Workspace 也一直顯示 RUN。

成功的樣子：

- 同一個專案的 Workspace 可以收合，收合時整組收起；群組列仍然看得出整組有沒有人在等我（整組狀態，有人在等就是 WAIT 色塊），目前選的 Workspace 在這一組裡時，選取卡片畫在群組列上。（**實作時調整（2026-11-08 使用者改成全部收起）：** 原本是收合時留下選取中與在等你的成員。）
- Workspace 底下就看到它的 SSH 連線，點一下就連上或跳過去，一眼分得出哪個區塊在遠端。

## 2. 範圍

**包含**

- Sidebar 依 Project 自動分組，可展開與收合。
- Workspace 底下的 SSH 列：保存的連線，加上自動認出的手動 `ssh`。
- 從清單開啟、跳轉、重連 SSH 區塊。
- 新增、編輯、刪除連線，以及把手動的 `ssh` 一鍵存進清單。
- SSH 窗格在標題列、狀態列與 Workspace 狀態上的呈現。
- 選單列「終端機 › SSH 連線」與 `⌥⌘S`。

**不包含**

- 手動建立分組，或把不同 Project 的 Workspace 放在同一組。
- 任務 Workspace 併入群組。
- App 重開時自動重連。
- 儲存密碼或私鑰，以及任何金鑰管理。
- 追蹤遠端目前的資料夾、遠端 Git 狀態、SFTP、通道（port forwarding）管理。
- 認出 `mosh`、`autossh`、透過本機 `tmux` 執行的 `ssh`、在遠端再跳一層的 `ssh`，以及帶遠端指令的 `ssh -t host tmux attach`。
- Ghostty 的 `ssh-*` shell integration feature：預設關閉，而且它需要的 `ghostty` 執行檔不在 `Splex.app` 裡，本來就不能用。
- 解析 `~/.ssh/config` 的 `Include` 與 `Match`；`~/.ssh/config` 裡的 `RemoteCommand`、`SessionType` 等設定也不處理，從 argv 看不到。
- SSH 項目單獨收合。
- Focus Mode 的 SSH 標示（標題列與狀態列都隱藏）；Sidebar 第二行維持 Workspace 的本機 branch。

**已知的後續項目（既有狀況，不在這份設計內）：** `TERM` 預設是 `xterm-ghostty`，遠端沒有對應的 terminfo 時，`clear`、`vim` 可能出錯。尚未實際連線驗證。

## 3. 已拍板的決定

| # | 決定 | 原因 |
|---|---|---|
| 1 | 分組依 `projectID` 自動產生，不提供手動分組 | 要解決的就是同一個專案開很多個，資料已經有了 |
| 2 | 同一個 Project 有 2 個以上成員才成群 | 只有 1 個時多一層沒有意義 |
| 3 | SSH 清單以保存的連線為主，手動的 `ssh` 也自動出現並可一鍵保存 | 只做保存會漏掉手打的窗格，只做偵測省不掉打指令 |
| 4 | 清單屬於單一 Workspace，不是全域 | 使用者要的是在 Workspace 底下管理 |
| 5 | App 重開不自動重連：區塊回到本機 Shell，項目顯示未連線，點了才連 | 使用者決定 |
| 6 | SSH 窗格的狀態算 IDLE | Splex 分不出遠端是否在忙，一直顯示 RUN 沒有資訊量 |
| 7 | 在 SSH 窗格按 `⌘D` 維持開本機終端機 | 不改變既有分割的意義；要再開遠端區塊用「再開一個區塊」 |
| 8 | 不儲存密碼 | 由 `ssh` 在終端機裡詢問 |
| 9 | 收合只藏沒被選取、也沒在等你或失敗的成員；跳轉不改收合狀態（D1）。**2026-11-08 使用者改成全部收起：** 收合時成員一律藏起來，群組列顯示整組狀態，選取被收起來時卡片畫在群組列；跳轉仍不改收合狀態 | 看得到誰在等、選的是誰，收合也不會每次跳轉就被打開；改成全部收起是因為留下成員看起來沒有整組收乾淨 |
| 10 | 所有列的狀態欄對齊同一條線；群組列與 SSH 列精簡，SSH 項目一直顯示、不能單獨收合（D2）。**2026-11-08 改：** 照 DESIGN.md The Fixed Column Rule 的例外，群組列是標題、不佔狀態欄（資料夾圖示從狀態欄左緣開始，收合時的整組狀態放在右側）；SSH 列的狀態欄照留寬度但不放符號，連線狀態用 `SSH` 前的圖示 | The Fixed Column Rule 與 Single Source of State，也留給名稱足夠的寬度 |
| 11 | 任務 Workspace 不併入群組（D3） | CLI 開任務時畫面不切換，不能默默推動 `⌘` 編號 |
| 12 | 同一個區塊只有在沒有子程序、`ssh` 結束後沒按過鍵時才重用（D4） | 用過的本機 Shell 不能被一鍵清掉 |
| 13 | SSH 用 `initial_input` 在正常的登入 Shell 裡輸入 `ssh`，不用 `command` | 斷線後的 Shell 和平常完全相同，見第 5.3 節 |

## 4. Sidebar 結構

展開：

```text
○ IDLE  站場模擬器               ⌘1
○ IDLE  設備模擬器               ⌘2
        l1-ems           ⌘3–7     ▾
○ IDLE    PJ2603017-茂林案       ⌘3
          PF2604001-中華系整     ⌘4
          PJ2603018-苗栗案       ⌘5
          PJ2606011-屏東案       ⌘6
◐ RUN     中華系整（部署）       ⌘7
○         SSH autoserver
          SSH pj2603018-1           ← 灰字＝未連線
○ IDLE  splex                    ⌘8
```

收合，選取在 `中華系整（部署）`：

```text
○ IDLE  l1-ems           ⌘3–7     ▸
◐ RUN     中華系整（部署）       ⌘7
○         SSH autoserver
          SSH pj2603018-1
○ IDLE  splex                    ⌘8
```

> 上面兩張是原始設計。2026-11-08 起收合時整組收起（選取在部署時，卡片畫在群組列上），群組列與 SSH 列的樣式見 4.3。

### 4.1 分組行為

| 情境 | 行為 |
|---|---|
| 成群條件 | `projectID` 相同且有對應的 Project，`workingDirectory` 等於 Project 的 `rootDirectory` 或在它底下，符合的成員有 2 個以上 |
| 任務 Workspace | **2026-11-16 使用者改決定：** 收進專案群組（`<repo>.worktrees/<slug>` 也算成員，排在群組最後），但不佔 `⌘` 編號（`WorkspaceOrdering.shortcutOrder`），所以開任務不會推動其他編號。以下是原決定：不成群。任務的 worktree 在 `<repo>.worktrees/<slug>`，不在 `rootDirectory` 底下（`TaskSlug.worktreePath`），所以上一條就排除了，不用新增欄位；`projectID` 照留，環境變數和檢查要用。新任務照舊加在清單尾端 |
| 收合時留下的成員 | **實作時調整（2026-11-08 使用者改成全部收起）：** 不留任何成員，所有成員和它們的 SSH 列一律隱藏，選取中、WAIT、FAIL 的成員也一樣。原本是留下選取中與 WAIT、FAIL 的成員 |
| 成員轉成 WAIT 或 FAIL | **實作時調整（2026-11-08）：** 收合時不長出列，群組列的整組狀態跟著變；由非 WAIT 變成 WAIT 時，群組列的 WAIT 色塊照既有規則閃一下（前一個狀態以群組為單位記）。原本是以成員的列出現在群組列下方 |
| 群組列的狀態 | **實作時調整（2026-11-08 使用者改成全部收起）：** 只有收合時顯示，內容是全部成員的彙總（`SessionStatus.summary`，WAIT 優先），放在群組列右側、成員數的左邊；WAIT、FAIL 用完整樣式（WAIT 是色塊），其他狀態只有符號；展開時不顯示也不留寬。原本是被藏起來的成員的彙總，放在左側的狀態欄 |
| 群組列右側 | 成員數（例如 `5 個`）。**實作時調整：** 原本寫編號範圍（例如 `⌘3–7`），使用者驗收時把範圍的尾數看成數量，而且 220pt 寬時範圍會把名稱擠掉，改成只寫成員數；各成員的 `⌘N` 照舊顯示在自己那一列 |
| 點群組列 | 只展開或收合，不切換 Workspace；群組列不會是選取列 |
| `⌘1`～`⌘9` | 編號依 `document.workspaces` 順序，不因收合改變 |
| 跳到被藏起來的成員 | `⌘` 數字、上一個／下一個 Workspace、`⇧⌘U`、通知、Inspector 卡片都不改收合狀態。**實作時調整（2026-11-08 使用者改成全部收起）：** 該成員不會出現，選取卡片畫在群組列上（只是畫面標示：表格沒有選取列，群組列仍然不是選取列，語音加「含目前的 Workspace」），群組列捲到看得見。原本是該成員因為變成選取中而留在群組下方 |
| 拖拉排序 | 群組整組移動；展開時成員只能在自己的群組內排序；收合時成員不能拖；未分組的 Workspace 不能拖進群組內部 |
| 放置點調整 | 落在 Workspace 列與它的 SSH 列之間，改成該 SSH 列之後；落在別的群組內部，改成該群組的上方或下方 |
| 把終端機拖到 Sidebar | 放到 Workspace 列或它的 SSH 列都算該 Workspace；群組列不接受 |
| 展開狀態 | 記在 `WorkspaceDocument`，App 重開後維持；升級後預設全部展開。`normalizedForLaunch` 與群組解散時，清掉成員不足 2 個的 Project |
| 鍵盤 | `↑`／`↓` 只走可見的 Workspace 列；選取的成員在群組內時，`←` 收合、`→` 展開；上一個／下一個 Workspace 依文件順序，會走到被藏起來的成員。**實作時調整（2026-11-08 使用者改成全部收起）：** 選取被收起來（表格沒有選取列）時，`↑`／`↓` 以群組列的位置當起點，移到上方或下方最近的可見 Workspace 列，那個方向沒有就不動；`→` 展開群組，卡片回到該成員；`←` 在已收合時不做事 |
| 選單 | Workspace 選單加「展開／收合目前的群組」，選取的 Workspace 不在群組內時停用 |

### 4.2 順序不變式

畫面順序必須等於 `document.workspaces` 的順序，`⌘` 數字和拖拉才不會錯亂。所以同一個群組的成員在文件裡一定相鄰。群組的位置是第一個成員的位置。

`WorkspaceOrdering` 是純函式，分成三個操作：

| 操作 | 時機 | 規則 |
|---|---|---|
| `normalized(_:)` | 載入文件、解除關聯、改目錄之後 | 穩定排序：把成員往第一個成員靠攏，其餘相對順序不變 |
| `joining(_:group:)` | 建立成員、`linkWorkspace`、`applySettings` 新關聯 | 把它移到該群組最後一個成員後面。例：`[X,Y,g1…g5]` 的 X 加入群組，得到 `[Y,g1…g5,X]` |
| `move(block:toVisibleRow:)` | 拖拉 | 以整段成員為單位移動，先把可見列號換算成文件索引，套用第 4.1 節的放置點調整 |

`WorkspaceManager.moveWorkspace(_:to:)` 的參數明訂是文件索引，不能傳可見列號。

**編號的後果：** 手動新增同一個 Project 的 Workspace 時，它排在群組最後，後面的 Workspace 編號加一。例如 `splex` 從 `⌘8` 變 `⌘9`。這是使用者自己操作、看得到的變化，予以接受；任務不併入群組，所以 CLI 開任務不會發生這件事。

目前的 8 個 Workspace 已符合這個順序，所以升級後 `⌘` 數字不變；不相鄰的舊資料第一次載入時編號可能改變。

### 4.3 列的規格

Sidebar 第一行可用約 184pt（寬度 220pt 時），上限 360pt。狀態欄固定 52pt（The Fixed Column Rule），Workspace 列（群組成員與未分組）的狀態欄都在同一個 x。**2026-11-08 改：** 例外照 DESIGN.md：群組列是標題、不佔狀態欄，資料夾圖示從狀態欄左緣開始；SSH 列的狀態欄照留寬度但不放符號，`SSH` 與名稱的位置不變。寬度是從約束推算的估算值。

| 列 | 列高 | 內容 | tooltip | 語音 |
|---|---|---|---|---|
| 群組 | 32pt，一行；上方留 10pt 白，收合時下方也留（算在列高裡） | `folder.fill` 圖示（從狀態欄左緣開始）、緊接在後的粗體 Project 名稱；右側是收合時的整組狀態、成員數（例如 `5 個`）、列尾 chevron | 完整名稱與成員數 | 「l1-ems，群組，5 個 Workspace，1 個在等你，已收合」；選取的 Workspace 收在裡面時加「含目前的 Workspace」 |
| 群組成員 | 沿用 60／74pt；群組的最後一列下方留 10pt 白 | 和現有 Workspace 列相同；名稱內縮 8pt，改中段截斷 | 完整名稱 | 和現有 Workspace 列相同 |
| 未分組 Workspace | 沿用 60／74pt | 不變 | 不變 | 不變 |
| SSH | 24pt，一行 | 狀態欄（照留寬度，不放符號）、`SSH` 前 4pt 的 12pt 連線圖示、Token 字型的 `SSH` 文字、名稱（Data 等寬字型，比成員名稱再內縮 12pt，頭部截斷）；未保存項目滑過或選單開啟時，尾端顯示保存按鈕 | 完整指令、窗格數、狀態（連線中／未連線／未保存） | 「autoserver，SSH，連線中，按下切換窗格」「pj2603018-1，SSH，未連線，按下連線」；按鈕念「保存連線：目標」 |

- **SSH 列的名稱寬度：** 220pt 時約 90pt（估算），`icpsi-lab@192.168.105.216` 看得到 host。
- **SSH 列的狀態：** **實作時調整（2026-11-08）：** 狀態欄不再放 `StatusBadge`（欄寬照留，`SSH` 與名稱的位置不變），改用貼著 `SSH` 的連線圖示：連線中（含未保存的手打 ssh）是 `network`、`labelColor`；未連線是 `network.slash`、`secondaryLabelColor`，`SSH` 和名稱也轉灰；遠端響鈴（讀 `status(of:)`，多個窗格取彙總，結果是 WAIT）時圖示轉成 WAIT 的顏色，和 `StatusBadge` 同一個來源（終端機主題的黃色）。畫面上沒有「連線中」「未連線」的文字，文字放 tooltip 與語音。
- **`SSH` 文字：** 無彩、無框、無底色，WAIT 仍是唯一的有色色塊（One Plate Rule）。
- **選取卡片：** 群組列和 SSH 列不是選取列。**實作時調整（2026-11-08）：** 卡片包住選取的 Workspace 和它的 SSH 列，由各列的列框各畫一段（上、中、下段），接起來是一張卡片，圓角只在整張卡片的上下兩端，焦點外框也照分段畫；選取的成員被收合藏起來時，卡片畫在群組列上。換選取只更新受影響列的列框，不重載表格。

> **實作時調整（Sidebar 三層樣式，使用者驗收後追加）：** 使用者實機看過後反映群組標題不醒目、群組外的列看起來像成員、群組／成員／SSH 三層分不出來。
>
> 第一版（`4a0ca00`，先加線）：群組列改 32pt、粗體名稱加 `folder.fill`、右側只寫成員數；群組列上方與群組最後一列（含最後一個成員的 SSH 列）下方各一條 1pt `separatorColor` 分隔線，成員列與群組內的 SSH 列在左側留白處畫 1pt 垂直導引線；SSH 列名稱改 Data 等寬字型並再內縮 12pt。
>
> 第二版（2026-11-08，改留白，參考 Orca 的專案列）：使用者覺得分隔線加導引線圍出的「框框」很奇怪，選了比較頁的樣式 A，所以拿掉分隔線與導引線，改用留白分隔：群組列上方、群組最後一列（展開時是最後一個成員或它的最後一條 SSH 列，收合時是群組列本身）下方各留 10pt，兩組相鄰時只留一次，清單第一列是群組列時上方不留；留白算在列高裡，由列框把內容放在留白以外，選取卡片不包到留白。群組列的 `folder.fill` 從狀態欄左緣開始、名稱緊接在後，群組名稱因此在成員名稱的左邊（父層在左、子層在右）；收合時的整組狀態移到右側成員數的左邊。成員列不動（狀態欄位置、名稱內縮 8pt、中段截斷照舊）。SSH 列的連線狀態改用 `SSH` 前的 `network`／`network.slash` 圖示（使用者選「網路」），選取卡片包住 SSH 列。未分組 Workspace 列外觀不變；沒有加有色底色（One Plate Rule），不做動畫。
- **動畫：** 展開與收合一律不做動畫，「減少動態效果」不用另外處理。

## 5. SSH 行為

### 5.1 認出 SSH

`AgentMonitor` 既有的 2 秒週期會呼叫 `WorkspaceManager.refreshStatuses()`，它在這一輪同時讀取每個終端機的 `sshCommand`，有變化就通知 UI，不新增計時器。

`TerminalSession` 新增 `sshCommand: SSHCommand?`，做法和 `codingAgent` 相同：用 `foregroundProcessID` 取前景程序，再用 `ProcessArguments` 讀 argv，每次重讀，不用 pid 快取。

`SSHCommand.detect(arguments:)` 只認互動式連線：

| 情況 | 結果 |
|---|---|
| argv[0] 的檔名是 `ssh`，有連線目標，後面沒有遠端指令 | 認得 |
| 帶 `-p 2222`、`-p2222`、`-i`、`-J`、`-o`、`-L`、`-tt`、`-A` 等選項；選項寫在連線目標後面；`-lNancy`（`N` 是 `-l` 的值） | 認得 |
| `ssh -- host` | 認得，`--` 之後第一個是連線目標 |
| `ssh host uptime`、`ssh host -- uptime`、`ssh -t host tmux attach`（有遠端指令） | 不認 |
| 帶 `-N`、`-f`、`-n`、`-W`、`-O`、`-G`、`-V`、`-Q`、`-s`、`-Z`，包含群聚寫法（`-fNL 8080:x:80`） | 不認 |
| `-o SessionType=none`、`-o SessionType=subsystem`、`-o ForkAfterAuthentication=yes`、`-o RemoteCommand=…`、`-o StdinNull=yes` | 不認 |
| `autossh`、`sshd`、`scp`、`rsync` | 不認 |

選項逐字母解析，是否帶值依本機 `man ssh` 的選項表。解析不了時一律當成不是 SSH，寧可漏掉也不誤判。

**「連線中」的定義：** 本機的 `ssh` 程式在前景執行，或 Splex 剛發出啟動、還沒第一次讀到 `sshCommand`（見第 5.2 節）。不保證已登入，輸入密碼時也算；網路斷掉到 `ssh` 逾時之前也算。

### 5.2 項目與對應

每個 Workspace 的 SSH 項目由兩個來源合併：保存的連線，以及該 Workspace 裡正在跑 `ssh` 的窗格。窗格依序判斷屬於哪個項目：

1. **Splex 自己開的窗格：** 看 `WorkspaceManager.launchedSSH: [SessionID: SSHConnectionID?]`（只存在執行期）。開啟時寫入；第一次讀到 `sshCommand` 後轉為執行中，之後讀到 nil 就移除；寫入後 10 秒還沒讀到也移除。在表裡的窗格算這個連線連線中，不比對參數。
2. **其他窗格：** `SSHCommand` 的參數和保存的連線完全相同，就算該連線（`ssh -p 22 a` 和 `ssh a -p 22` 視為不同）。
3. **都不符合：** 算未保存項目。參數相同的窗格合成一列；列的識別值是 `SSHCommand`。

讀到 `sshCommand` 時，依對應結果覆寫窗格的 `sshConnectionID`，對不到就清成 nil。

| 項目 | 顯示 | 消失時機 |
|---|---|---|
| 保存、有窗格連線中 | 狀態符號、`SSH`、名稱 | 刪除時 |
| 保存、沒有連線 | 灰字的 `SSH`、名稱 | 刪除時 |
| 未保存（手動的 `ssh`） | 狀態符號、`SSH`、連線目標 | `ssh` 結束時 |

- Workspace 沒有任何項目時，不佔任何列；手打 `ssh` 約 2 秒內就會出現，要新增也可以用 Workspace 右鍵、選單列或 `⌥⌘S`。
- 終端機被拖到別的 Workspace 時，連線跟著窗格走，`transfer` 清掉 `sshConnectionID` 和 `launchedSSH` 裡的紀錄，在新 Workspace 依上述規則重新對應。

### 5.3 開啟與重連

入口在 `MainWindowController.openSSH(_:)`：呼叫 `manager.openSSH` 拿到 SessionID 後，走和 `reveal` 相同的順序（`setGitHistoryVisible(false)`、審閱中 `resumeWork`、`focusActiveTerminal(force: true)`）。這樣焦點才會進終端機，密碼打得進去，開著 Git 歷史或審閱時也看得到結果。

`WorkspaceManager.openSSH` 依序判斷：

1. 切到該 Workspace。
2. 有窗格連線中（包含 `launchedSSH` 裡剛發出啟動的）：跳到那個窗格；多個時從目前窗格往後依序切換。所以連點兩下不會開出兩個連線。
3. 有可重用的窗格：`sshConnectionID` 指向這個連線，而且符合下面任一情況。候選順序同 `agentPane(running:in:)`：目前 Tab 的作用中窗格、同 Tab、其他 Tab。
   - Session 還活著：`isAtShellPrompt`、Shell 沒有子程序（`proc_listchildpids(foregroundProcessID)`，放在 `Terminal/ProcessDetails.swift`），而且 `ssh` 結束後沒按過會送進終端機的鍵。符合時在同一個 Pane 換一個新 Session 並連線。
   - Pane 已停止（沒有活著的 Session）：直接 `restart` 帶 launch，不用先結束。
4. Workspace 有作用中的窗格：向右分割（`SplitPlacement.right`，和 `⌘D` 相同）並連線。
5. 沒有任何 Tab：開新 Tab 並連線。

「再開一個區塊」略過第 2 步。未保存項目的「再開一個區塊」用該窗格的參數，`launchedSSH` 的值是 nil，不寫 `sshConnectionID`。

**重用的代價：** 換 Session 會清掉這個區塊的畫面內容和 Shell 的環境變數。子程序與按鍵兩個條件要並用：只查按鍵擋不住手打 `npm run dev &` 之後才 `ssh`；只查子程序擋不住用過一小時的 Shell。

> **實作時調整（重用前查整個 PTY 與關閉確認）：** 檢查的是整個 PTY 上的程序與關閉確認，不只前景程序的子程序。巢狀 Shell（`bash`、`poetry shell`、`nix develop`、`sudo -s`）時，外層的背景工作掛在外層 Shell 底下，前景的內層 Shell 沒有子程序；換 Session 關掉 PTY 後外層收到 SIGHUP 會轉給它。所以 `ProcessDetails.hasOtherProcessesOnTerminal` 用 `proc_pidinfo(PROC_PIDTBSDINFO)` 從前景 pid 取 tty（`e_tdev`），以 `proc_listpids(PROC_TTY_ONLY)` 列出同一個 tty 上的程序，只允許前景程序和它的祖先（login、外層 Shell），前景有子程序也算；查不出來（例如 `sudo -s` 的 root Shell）時當成有別的程序。另外要求 `needsCloseConfirmation` 是 false，和關閉窗格的確認一致，也照使用者的 `confirm-close-surface` 設定。

> **實作時調整（`ProcessArguments.isInteractiveShell`）：** Shell 帶了腳本參數（例如 `bash deploy.sh`）就不算停在提示字元，所以跑腳本的窗格會顯示 RUN；bash 的 `--rcfile`、`--init-file`、`-o`、`+o`、`-O`、`+O` 的下一個參數視為選項的值，不當成腳本。

**按鍵的起算點：** `WorkspaceManager` 用執行期的 `reconnectableSessions: Set<SessionID>` 記錄。輪詢第一次看到窗格從 `ssh` 回到提示字元時加入，`terminalSessionDidReceiveUserInput` 時移除。不能從最後一次看到 `ssh` 起算，否則輸入 `exit` 本身就算按過鍵。最多有約 2.5 秒的空窗，這段時間打的字不算；背景工作由子程序條件擋住。

> **實作時調整（按鍵的起算點）：** Splex 發出啟動時就把窗格列入 `reconnectableSessions`，連線很快失敗、輪詢從沒看過 `ssh` 時也能重用同一個區塊；還在 `launchedSSH` 裡的窗格不重用。App 重開時，只有這次啟動不會跑任何指令的窗格（沒有 `defaultCommand`）才列入。

**啟動方式：** `SessionLaunch.command` 改成 Optional，新增 `initialInput`。SSH 啟動時 `command` 是 nil（也略過 `defaultCommand`），`initialInput` 是 `SSHCommand.launchInput`，由 `GhosttyTerminalSession.makeSurface` 設到 `surfaceConfig.initial_input`：

```text
ssh <逐一 POSIX 單引號的參數>\n
```

只含 `[A-Za-z0-9@%+=:,./_-]` 的參數不加引號，其餘用單引號包起來，`'` 轉成 `'\''`。`ssh` 本身不加引號，別名和函式才會生效。`initialInput` 只存在 `startSession` 的區域變數，不寫回 `metadata.configuration`，所以 `restart` 不會重跑 `ssh`。

**這樣做的好處：** 新 Session 就是有 shell integration 的一般登入 Shell，和手打完全相同。`ssh` 結束後回到的 Shell 有 OSC 7／133／2，標題會更新、`cd` 會追蹤、在提示字元關閉不用確認、第二次 `exit` 正常關閉窗格。

**這樣做的代價：**

- 這一行在提示字元出現前會被 tty 回顯一次。
- 指令會進 Shell 歷史，和手打相同。
- `.zshrc` 如果讀 stdin，輸入會被吃掉（實驗重現過，本機真實的 rc 不會）。發生時 `launchedSSH` 10 秒後移除，項目回到未連線。

### 5.4 斷線與 App 重開

| 情境 | 行為 |
|---|---|
| 斷線或輸入 `exit` | 區塊回到本機 Shell，項目約 2 秒內變灰 |
| 再點一次 | 符合第 5.3 節第 3 步時在同一個區塊重連，畫面內容會清掉 |
| 那個區塊有背景工作、已經按過鍵或正在跑別的指令 | 第 3 步不成立，開新區塊 |
| App 重開 | 不重連。`restart` 複製 `sshConnectionID` 並加入 `reconnectableSessions`，區塊回到本機 Shell，項目變灰，點了才在同一個區塊連線 |
| App 重開後 Shell 還沒啟動完就點 | `isAtShellPrompt` 是 false，開新區塊 |
| Workspace 設了 `defaultCommand` | App 重開後區塊跑該指令，不是本機 Shell，第 3 步不成立，開新區塊 |
| 手動的 `ssh`（未保存）遇到 App 重開 | 項目消失，區塊回到本機 Shell |

### 5.5 清單管理

| 操作 | 入口 | 行為 |
|---|---|---|
| 新增 | Workspace 右鍵、選單列、`⌥⌘S` | 開 sheet |
| 保存手動的 `ssh` | 項目尾端按鈕、項目右鍵、選單列 | 用連線目標當名稱直接存；連線中的窗格寫入 `launchedSSH` 並覆寫 `sshConnectionID` |
| 編輯 | 項目右鍵、選單列 | 開 sheet，可改名稱和連線目標。Splex 開的窗格維持對應，改動下次開啟才生效 |
| 刪除 | 項目右鍵、選單列 | **實作時調整：不跳確認。** 只移除清單項目，不中斷連線中的區塊；該區塊之後顯示為未保存，清掉指向它的 `sshConnectionID` 和 `launchedSSH` 紀錄 |
| 刪除 Workspace | 既有的確認視窗 | 有保存連線時，訊息多寫一句會一併刪除 N 個 SSH 連線設定 |
| 丟棄任務 | `MainWindowController.discardTask` 的確認視窗 | detail 清單同樣多寫一行 |

**右鍵選單依列的種類重建：**

| 列 | 選單 |
|---|---|
| 群組 | 展開／收合 |
| 保存的項目 | 連線、再開一個區塊、編輯…、刪除 |
| 未保存的項目 | 保存、再開一個區塊 |
| Workspace | 既有項目，加上「新增 SSH 連線…」 |

**Sheet 欄位：**

- **連線目標（必填）：** `NSComboBox`，選項來自 `~/.ssh/config` 的 `Host`（略過含 `*`、`?`、`!` 的樣式），也可以直接輸入 `user@host -p 2222`。開頭多打 `ssh ` 也接受。開頭的 `~/` 比照 Shell 展開，才能和手打的 argv 對得上。
- **名稱（選填）：** 空白時用連線目標。

輸入不合法時在 sheet 內顯示原因，不關閉：空白、引號不成對、有遠端指令、帶第 5.1 節不認的選項、同一個 Workspace 已有相同參數的連線。

**秘密：** 參數原樣保存。保存時擋下含 `sshpass` 的參數；其他把秘密寫進參數的情況偵測不到，`workspaces.json` 就會有明文。

**鍵盤與選單：** The Every Action Has a Menu Item Rule。

- `⌥⌘S` 彈出 SSH 選單，比照 `⇧⌘O` 的彈出方式（Sidebar 收起時在視窗中央），打字可選。「終端機 › SSH 連線」子選單是相同內容。
- 內容：目前 Workspace 的所有項目（選擇時和點項目相同，按住 `⌥` 換成「再開一個區塊」）；分隔線；「保存目前窗格的連線」（作用中窗格是未保存項目時才可用）；「新增 SSH 連線…」；「編輯」「刪除」子選單。
- 這個選單不列入 `MainWindowController.terminalActions`，Git 歷史或審閱蓋住終端機時一樣可用，第 5.3 節會先收起遮蓋。

### 5.6 窗格的 SSH 標示

| 位置 | 變化 |
|---|---|
| 窗格標題列 | `agentIcon` 旁新增 Token 字型的 `SSH` 文字 View（`agentIcon` 是固定 12×12 的 image view，放不下文字）；`directoryLabel` 顯示連線目標，不顯示本機路徑 |
| `PaneHeader` | 新增 `sshDestination: String?`，否則 `guard newHeader != header` 會擋掉更新 |
| 底部狀態列 | 作用中窗格是 SSH 時，不顯示 branch，路徑位置改成 `SSH 連線目標` |
| Workspace 狀態 | `WorkspaceManager.isIdle` 把 SSH 窗格算成閒置 |
| 響鈴與通知 | 不變，遠端送來的照樣觸發「需要注意」 |
| 關閉窗格、結束 App 的確認 | 不變 |
| Focus Mode | 沒有標題列與狀態列，沒有標示，不處理 |
| Sidebar 第二行 | 維持 Workspace 的本機 branch，不處理 |
| 語音 | 窗格標題列的語音標籤加上「SSH，連線目標」 |

## 6. 資料模型

新增欄位一律是 Optional 並預設 nil，舊版設定檔才解碼得過（和 `agentConversation`、`restartsOnLaunch` 相同做法），不動 `schemaVersion`。

```swift
// Terminal/SSHCommand.swift
struct SSHCommand: Codable, Equatable, Hashable, Sendable {
    /// `ssh` 後面的參數，不含 argv[0]。
    let arguments: [String]
    /// 顯示用的連線目標；有 `-l` 時併成 `user@host`。
    var destination: String { get }
    /// 第 5.3 節的輸入文字，結尾有換行。
    var launchInput: String { get }
    /// 從程序的 argv 判斷；不是互動式 ssh 時回傳 nil。
    static func detect(arguments: [String]) -> SSHCommand?
    /// 解析使用者輸入；失敗時回傳原因。
    static func parse(_ text: String) -> Result<SSHCommand, SSHCommandError>
}

// Workspace/WorkspaceModels.swift
struct SSHConnection: Codable, Equatable, Identifiable, Sendable {
    let id: SSHConnectionID
    var name: String
    var command: SSHCommand
}

struct WorkspaceModel {
    /// nil 視為空清單；用容錯包裝解碼，壞掉時丟棄該筆並記錄。
    var sshConnections: LossyArray<SSHConnection>? = nil
}

struct SessionMetadata {
    /// 這個窗格對應的保存連線；用來在斷線或 App 重開後重用同一個區塊。
    var sshConnectionID: SSHConnectionID? = nil
}

struct WorkspaceDocument {
    var collapsedProjectIDs: Set<ProjectID>? = nil
}

// Workspace/WorkspaceManager.swift
struct SessionLaunch {
    var command: String?
    var environment: [String: String]
    var initialInput: String? = nil
}

// Terminal/TerminalSession.swift
struct TerminalSessionConfiguration {
    /// 只在 startSession 的區域變數裡設定，不會存進 metadata。
    var initialInput: String? = nil
}
```

`sshConnections` 不能用一般陣列：`VersionedJSONFile` 解碼失敗會把整份 `workspaces.json` 改名備份，改用空白設定，一筆壞掉的連線就會讓所有 Workspace 消失。做法比照 `ProjectModel.checkSettings` 的註解。

`SSHConnectionID` 沿用 `Workspace/Identifiers.swift` 的 `TypedID`。

## 7. 架構

| 單元 | 位置 | 職責 | 依賴 |
|---|---|---|---|
| `SSHCommand` | `Terminal/SSHCommand.swift`（新增） | 解析 argv 與使用者輸入、組輸入文字 | 無 |
| `SSHConfigHosts` | `Terminal/SSHConfigHosts.swift`（新增） | 從 `~/.ssh/config` 文字讀出可選的 `Host`；讀不到時回傳空清單 | 無 |
| `WorkspaceOrdering` | `Workspace/WorkspaceOrdering.swift`（新增） | 成群條件、第 4.2 節的順序操作與放置規則 | 模型 |
| `SidebarLayout` | `Workspace/SidebarLayout.swift`（新增） | 純函式：輸入 Workspace、Project、收合狀態、選取、狀態、SSH 項目，輸出可見列 | 模型 |
| `WorkspaceManager` | 既有 | `openSSH`、連線清單的增刪改、`launchedSSH`、`reconnectableSessions`、收合狀態、`isIdle` | 上述單元 |
| `MainWindowController` | 既有 | `openSSH(_:)`、選單動作 | `WorkspaceManager` |
| `WorkspaceSidebarViewController` | 既有 | 依 `SidebarLayout` 畫列、處理點擊與拖放 | `WorkspaceManager` |
| `SSHConnectionSheet` | `UI/SSHConnectionSheet.swift`（新增） | 新增與編輯連線 | `SSHCommand`、`SSHConfigHosts` |

**Sidebar 的列要改成多種類型：** `WorkspaceSidebarViewController.Row` 目前是每列一個 Workspace 的 struct，改成 `workspace`、`group`、`ssh` 三種 case。這是這份設計最大的改動，下列每一處都要處理：

- `tableView(_:heightOfRow:)`、`viewFor`、`rowViewForRow`，以及 `shouldSelectRow`（只有 Workspace 列可選）。
- `applySelection`、`previousStatuses`。
- 右鍵選單：`prepareContextMenu` 依列的種類重建，`UI/WorkspaceSidebarViewController.swift:119` 目前整張表格共用一份。
- 拖放：`moveWorkspace(id, to: row)` 傳的是列號，要換算；`transferTargetRow` 要處理群組列與 SSH 列。
- **識別值：** `contextMenuRow` 與 `rowDragType` 目前存列號，但計時器在 `.common` 模式，選單開著或拖曳途中列會變動，可能刪錯或搬錯。要改存列的識別值（`WorkspaceID`、`ProjectID`、`SSHConnectionID` 或 `SSHCommand`）。

**實作時要注意的地方：**

- **換 Session 留下 Pane（已查證）：** `close()` 先把 `surface` 設 nil，`handleCloseRequest` 的 guard（`GhosttyTerminalSession.swift:256`）擋掉回呼；舊 View 由 `removeEndedSessions` 移除。要新增的是能結束活著的 Session 的函式，現有 `restart` 有 `!isLive` guard。
- **`split` 與 `launch`：** `split` 目前不接受 `launch`，要加。
- **`terminalSessionDidReceiveUserInput`：** 目前在沒有待處理提示時提早 return（`WorkspaceManager.swift:1147`），移除 `reconnectableSessions` 要放在 guard 之前。
- **argv 讀取次數：** 每 2 秒對每個終端機多讀一次。`isAtShellPrompt` 和 `sshCommand` 應該共用同一次讀取。
- **`reloadData`：** 只在列內容改變時才呼叫，SSH 項目不能讓每一輪都重載，否則會重現 Sidebar 閃爍。
- **寫入頻率：** 輪詢覆寫 `sshConnectionID` 時，只有值真的改變才 `mutateSession`。

## 8. 分階段

1. **偵測與窗格標示：** `SSHCommand.detect`、`sshCommand`、`isIdle`、窗格標題列與狀態列。不動 Sidebar，完成後手打的 `ssh` 就不再像在本機、不再一直 RUN。
2. **Workspace 分組：** `Row` 改多類型、`SidebarLayout`、`WorkspaceOrdering`、收合狀態、拖放。完成後解決第一個麻煩。
3. **SSH 區段：** SSH 列、未保存項目、連線清單、`openSSH`、重連、Sheet、右鍵選單、選單列與 `⌥⌘S`、App 重開的行為。

階段 1、2 可以互換，階段 3 依賴 1、2。

## 9. 測試

| 對象 | 方式 | 重點 |
|---|---|---|
| `SSHCommand.detect`、`parse` | 單元測試 | 第 5.1 節的表格逐項；`/usr/bin/ssh` 路徑；`-fNL 8080:x:80` 不認、`-lNancy` 認；`--`；`-o` 的四個設定；`~/` 展開；含 `sshpass` 時擋下 |
| `launchInput` | `env -i PATH=<假目錄>:/usr/bin:/bin /bin/sh -c "$launchInput"`，假的 `ssh` 記錄參數 | 含空白與單引號的參數逐字傳到 `ssh`。不能用登入 Shell：`path_helper` 會重排 `PATH`，呼叫到真的 `/usr/bin/ssh` |
| `SSHConfigHosts` | 單元測試 | 多個別名、樣式略過、註解、檔案不存在 |
| `WorkspaceOrdering` | 單元測試 | 成群門檻；任務路徑不成群；子目錄成群；`normalized` 靠攏；`joining` 排最後；`move` 整段上移、下移、尾端；放置點調整 |
| `SidebarLayout` | 單元測試 | 收合時整組收起（選取中與 WAIT／FAIL 的成員也藏）；SSH 列跟著成員；群組狀態是全部成員的彙總；編號不因收合改變；群組前後的留白；選取卡片的分段（2026-11-08 改寫） |
| `WorkspaceManager` | `FakeTerminalEngine`（新增 `sshCommand`） | `openSSH` 五個分支；連點兩次只開一個；`launchedSSH` 轉換與 10 秒逾時；有子程序或按過鍵就不重用；SSH 窗格是 IDLE；`restart` 保留 `sshConnectionID` 且不重跑 `ssh`；`transfer` 與刪除連線清掉 ID；舊版 JSON 解碼；壞掉的連線只丟棄該筆；`collapsedProjectIDs` 清理 |
| `MainWindowController` | 既有的 View 測試做法 | 開著 Git 歷史、審閱中開啟時會先收起，焦點進終端機 |
| Sidebar View | 既有的 View 測試做法 | 列的種類、點擊動作、依列重建的右鍵選單、列變動後右鍵仍作用在原項目、語音標籤、tooltip |
| 真的終端機 | `GhosttyTerminalIntegrationTests` | `initial_input` 真的送進 Shell（用 `echo` 標記驗證，對抗檢視只用模擬實驗驗證過）；`(exec -a ssh sleep 3)` 認出、結束後回到 nil；`initial_input` 啟動的 Shell 有 shell integration |

快捷鍵依既有結論測選單結構加 `NSApp.sendAction`，實際按鍵列入實機驗收。自動化測試一律不執行真的 `ssh`、不連真實主機。

**實機驗收（使用者操作）：**

1. `l1-ems` 的 5 個 Workspace 成一組，`⌘3`～`⌘7` 和升級前對應相同，案名中段截斷後看得出是哪一案。
2. 收合後整組收起，群組列顯示整組狀態（有成員在等你就是 WAIT 色塊）；選取的 Workspace 在裡面時卡片畫在群組列上；按 `⌘` 數字跳到被藏的成員，群組不會展開，卡片落在群組列（2026-11-08 使用者改成全部收起）。
3. 用 `splex task new` 開任務：不進群組，既有的 `⌘` 編號不變。
4. 手打 `ssh icpsi-lab@192.168.105.216`：約 2 秒內出現項目，標題列和狀態列顯示 `SSH`，Workspace 是 IDLE。
5. 一鍵保存後輸入 `exit`：項目變灰；再點一次，在同一個區塊重連，密碼打得進去。
6. `exit` 後跑一個背景工作，或按過鍵，再點：開新區塊，原本的區塊不受影響。
7. 連點兩下未連線的項目：只開一個連線。
8. 開著 Git 歷史時從 `⌥⌘S` 開啟：Git 歷史收起，看得到終端機。
9. 重開 App：區塊在本機 Shell，項目變灰，tooltip 寫未連線；點了才連。
10. 需要密碼的主機：在區塊裡正常詢問，`workspaces.json` 沒有密碼。
11. 斷線回到本機後：`cd` 會更新路徑，標題會更新，再 `exit` 窗格正常關閉。

## 10. 文件

實作時同步更新：

- `DESIGN.md`：Sidebar 的群組列、SSH 列、`SSH` 文字、列高。
- `PRODUCT.md`：Capabilities。
- `README.md`：功能說明。
- `StatusLegendWindowController` 的說明面板：新的符號與群組列的成員數。

## 11. 對抗檢視紀錄

2026-11-07 兩個攻方與一個守方：攻方 A（正確性）15 條、攻方 B（介面化簡）15 條，守方逐條回到程式碼查證，20 條成立、10 條部分成立，沒有整條駁回；守方另外新發現 7 條。主線抽查了 `initial_input`、`proc_listchildpids`、`reveal` 的順序、`⌥⌘S` 未被占用、Sidebar 寬度上限，都屬實。

**使用者拍板（全部採納守方建議）：**

| 題目 | 裁決 | 來源 |
|---|---|---|
| D1 收合行為 | 只藏沒被選取、也沒在等你或失敗的成員，跳轉不改收合狀態。**2026-11-08 使用者改成全部收起**（群組列顯示整組狀態，選取被收起來時卡片畫在群組列；跳轉仍不改收合狀態） | B1 |
| D2 列的視覺 | 狀態欄對齊；群組列與 SSH 列精簡；SSH 項目不能單獨收合。**2026-11-08 改**：群組列是標題、不佔狀態欄；SSH 列照留狀態欄寬但不放符號，連線狀態改用 `SSH` 前的 `network`／`network.slash` 圖示 | B3、B4、B5、B8、B9、B10、B12、B15、A15 |
| D3 任務 Workspace | 不併入群組 | A11、B13 |
| D4 重用區塊 | 還要沒有子程序、`ssh` 結束後沒按過鍵 | B2、A2 |

**主要修正：**

- **啟動方式改用 `initial_input`（A1、A7、N2）：** 原本的 `-lic` 寫法有引號巢狀的問題，回到本機後也沒有 shell integration，標題會停在遠端，第二次 `exit` 會停在 `Process exited`。
- **重用區塊的條件（A2、N3）：** 原本會在沒有確認的情況下，結束背景與暫停中的工作。
- **焦點與遮蓋（A3）：** 入口改到 `MainWindowController`，否則焦點留在 Sidebar，密碼打不進終端機。
- **對應規則（A4、A5、A6）：** 新增 `launchedSSH`，解決連點開出兩個連線與別名對不上；補上 stopped Pane、拖到別的 Workspace 與刪除連線時的規則。
- **識別值（A8）：** 右鍵與拖曳存項目本身，不存列號。
- **順序（A9、A10）：** 拆成三個操作，拖拉以整段成員為單位。
- **`detect` 的缺口（A13）：** 補上 `-Z`、`-n`、`--`、群聚寫法與四個 `-o` 設定。
- **解碼容錯（A14）：** 一筆壞掉的連線不能讓整份 `workspaces.json` 被當成損毀。
- **鍵盤與無障礙（B6、B14、B15）：** 新增 `⌥⌘S` 與完整的選單項目、語音與 tooltip 規格。
- **階段順序（B11）：** 偵測與標示先做，因為不用動 Sidebar。
- **列高（B7）：** 明定群組列 28pt、SSH 列 24pt。
- **守方新發現：** 測試照字面做會呼叫真的 `ssh`（N1）；`parse` 要展開 `~/`（N5）；一鍵保存會原樣存參數（N6）；`ssh-*` feature 在 Splex 裡本來就不能用（N4）；`TERM` 與遠端 terminfo（N7，列為後續項目）。

**沒有採納：**

| 提議 | 不採納的原因 |
|---|---|
| 改用 `NSOutlineView`（B6、B14） | 順序不變式靠扁平的 `SidebarLayout` 才好測；Outline 會多一份要同步的展開狀態，縮排也和 The Fixed Column Rule 衝突 |
| 群組預設收合（B7） | 使用者收一次就會被記住，升級當下不該藏東西 |
| 新連線改開新 Tab（B2） | 使用者同意過向右分割，切半也能用 `⌘W` 收回 |
| 狀態列不顯示連線目標（B12） | 遠端不一定設標題，會失去「一眼分得出」 |
| 延後 Sidebar 的 SSH 列、`SSHConfigHosts`、群組整組拖拉（B11） | 和決定 3、4 及第 2 節範圍衝突 |
| 認得 `ssh -t host tmux attach`（A13） | 寫明為已知限制，遠端指令無法一般性地判斷是否為互動式 |
| 把 SSH 列的 `SSH` 文字換成 `network` 小圖示（守方的 D2） | 使用者明確要求要有 SSH 標注，主線判斷保留文字，名稱寬度約從 104pt 降到 90pt（估算） |

**主線的補充決定：** 任務不併入群組，不新增欄位，也不讓 `WorkspaceManager` 依賴 `TaskManager`，改用 `workingDirectory` 是否在 Project 的 `rootDirectory` 底下判斷。任務的 worktree 在旁邊的 `<repo>.worktrees/` 裡，Workspace 指向 Project 子目錄（`applySettings` 允許）仍然成群。

**尚未驗證：**

- `initial_input` 只用模擬實驗（PTY 內啟動後立刻寫入）驗證過，沒有經過真的 libghostty，第 9 節有對應的整合測試。
- 雙擊 `NSTableView` 列時 `action` 是否送兩次查不出來（合成事件驅動不到表格）；`launchedSSH` 不依賴這個答案。
- 中段截斷的實際字串沒有抽查，列入實機驗收。

**實驗紀錄：** 守方用假的 `ssh` 絕對路徑做實驗，沒有執行真的 `ssh`，但實際跑過使用者的 `.zshrc`（沒有讀內容）。攻方 A 曾因登入 Shell 重設 `PATH`，意外呼叫兩次真的 `/usr/bin/ssh`（目標 `host` 解析失敗、無目標只印用法），並刻意用 `ProxyCommand=sleep` 跑過一次看 argv，回報都沒有連線；這也是 N1 的來源。
