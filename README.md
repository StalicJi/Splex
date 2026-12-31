# Splex

Splex 是 macOS 原生終端機應用程式，以 Swift + AppKit 撰寫，終端機引擎使用 [Ghostty](https://github.com/ghostty-org/ghostty) 的 libghostty（GhosttyKit）。

長期目標是管理完整的開發工作情境，並整合 Claude Code、Codex、Git Worktree 與 AI Agent 管理。目前已完成 Terminal MVP 與 **Workspace Management System**。

## 目前功能

**Workspace**（詳見 [Docs/WORKSPACE_ARCHITECTURE.md](Docs/WORKSPACE_ARCHITECTURE.md)）

- 多個 Workspace（獨立的工作環境），左側 Sidebar 切換；切換時其他 Workspace 的程序持續執行
- 每個 Workspace 可有多個 Tab，Tab 內可水平 / 垂直分割，分隔線可拖曳
- Sidebar 依 Workspace 連結的 Project 分組，工作目錄可以在任何位置。一個成員也顯示群組列（「1 個」），拖曳該成員等於拖曳整組。未連結的 Workspace 單獨顯示。點群組列可展開或收合；收合時整組收起，群組列顯示整組的狀態（有人在等你就是 WAIT 色塊），選取的 Workspace 在裡面時選取卡片畫在群組列上；任務 Workspace 也收進它的專案群組，但不佔 ⌘1~⌘9 的編號
- SSH 連線：每個 Workspace 底下列出保存的連線，以及窗格裡手打的 `ssh`（可一鍵保存）；點一下連線或跳到該窗格；要再開一個區塊，在 ⌥⌘S 選單裡按住 ⌥ 選項目，或用項目右鍵選單的「再開一個區塊」；斷線後灰字顯示未連線，可在同一個區塊重連。新增、編輯、刪除用 Workspace 右鍵、項目右鍵或 ⌥⌘S 選單。不儲存密碼，App 重開也不自動重連；窗格標題列與狀態列會標示 `SSH` 與連線目標
- 手動新增 Workspace（⌘N）時，可選「只開終端機」、`claude` 或 `codex`。選了 Agent 就可指定模型，或「沿用 CLI 設定」，按「建立」後在第一個終端機開啟對話。下次新增時會帶入上次成功建立的選擇。
  - 選 `claude` 且工作目錄是 Git 子目錄或 worktree 時，表單會顯示要信任的 repo 根目錄。Claude Code 會記住整個 repo 的信任，家目錄的信任只對當次對話有效。
  - Splex 只在建立後 30 秒內，核對 claude 的工作目錄、信任提示與路徑，等畫面穩定 1 秒才代按一個鍵。對話框開著時會暫停，關閉後重新等待。操作過窗格、關閉窗格、前景 claude 換掉、資料夾被替換、快捷鍵攔截或逾時時會停止。方向鍵最多送三次，只有畫面確實選到「Yes」才送一次 Return。若未完成代按，可直接在終端機處理提示。
- Workspace 可關聯 Project（同一目錄共用），標頭顯示目錄、Git branch、執行中數量
- 重新命名、關閉（結束終端機但保留版面）、刪除（有執行中的終端機時警告）
- Workspace 設定自動保存。重新開啟 App 時還原版面，並重新啟動上次仍在執行的終端機
- 畫面以終端機為主角：標題列（Sidebar 上方的 App 名稱、Tab 列、Claude／Codex 用量圓環、Sidebar／我的單／Git 歷史／通知／Inspector 切換）、左側 Workspace Sidebar、終端機區域、底部狀態列（作用中終端機狀態、branch、目錄）、右側 Inspector（預設收起）
- Focus Mode（⌥⌘F）：收起 Sidebar、Inspector 與狀態列，保留終端機和已開啟的檔案窗格。再按一次還原
- 從 Project／Worktree 開啟（⇧⌘O／⌥⌘O，在視窗中央彈出選單）：從已建立的 Project，或目前 repository 的 Git worktree 開啟 Workspace（已有同目錄的 Workspace 就切換過去）
- 任務（⇧⌘N）：填名稱與描述，自動建立 `task/` branch 與 worktree，開一個 Workspace 並以描述啟動 claude 或 codex（建立時選）；完成後在 Splex 內審閱 diff（含未 commit 的修改），squash 合併回基底 branch 或丟棄，worktree、branch 與 Workspace 一併清除；審閱時可以在 diff 上雙擊或右鍵留意見，按「貼到 {agent}」（claude 或 codex）把所有意見整理成一段貼進該任務 agent 的輸入框（不會自動送出，確認後自己按 Return）
- Workspace 設定（⌘I 或 Sidebar 右鍵）：名稱、工作目錄、預設指令（例如 `claude`）、環境變數（`KEY=VALUE` 多行文字），以及關聯 Project 的名稱與共用環境變數；只套用到之後啟動的終端機
  - 一般 Workspace 的工作目錄若在目前 Project 的根目錄與任務 worktree 範圍外，設定會提醒並可改關聯。優先選擇包含新目錄、根目錄最長的既有 Project，找不到時以新目錄建立。這次才改到範圍外時預設勾選，開啟時已在範圍外且目錄未改時預設不勾選，手動切換後會保留選擇。任務的 Workspace 維持原有設定流程。
- 「需要注意」提示：背景終端機響鈴（BEL）或送出桌面通知（OSC 9 / 777，例如 Claude Code 等待回覆）時，Sidebar 與 Tab 標示 ●、Sidebar 顯示通知內容、Dock 顯示數量；背景窗格的長指令（跑超過門檻，預設 10 秒，可在設定調整）結束時也會標示，成功 WAIT、失敗 FAIL，需要 shell integration；⌘⇧U 依新到舊跳到需要注意的終端機
- 按標題列鈴鐺或 ⌥⌘U，查看所有 Workspace 的需要注意清單。「任務」段列出檢查失敗與等你審閱的任務，「讀不到狀態」段列出無法取得狀態的 agent 窗格。點一筆就切到對應的檢查或終端機。
- 我的單（⌃⌘G，需先設定 GitLab 網址或勾選 GitHub）：依 git origin 顯示目前 Workspace 專案的 Task 與 Issue，分段列出開著和最近 30 天關閉的單。搜尋框下可選「全部」（預設，列專案所有單）、「指派給我」（只列登入帳號負責的單）或「與我有關」（我開的、指派給我的，GitHub 也含我訂閱的）。「顯示方式 › 我的單」也能切換，選擇會記住並在不同專案與來源共用。
  - 標題列「我的單」按鈕右上角的紅圈顯示所有專案的未讀總數（新單加未讀留言）。未讀、新動態、通知與 AI 草稿都依「與我有關」的資料判斷。資料在打開檢視或按 ⌘R 時更新，背景每 5 分鐘更新與你有關的單。
  - 右側顯示描述與最近 5 則留言。也可留言、拷貝成 prompt 貼給 agent、在瀏覽器開啟或拷貝連結，這些動作同樣適用於只在「全部」出現的單。
  - 有對應專案時，空清單、第一次載入或讀取失敗都保留搜尋框和篩選。更新時先列已取得的單，失敗時保留上次成功取得的清單。「全部」第一次讀取失敗時，摘要會說明原因並先列出與你有關的單。結果有截斷時會提示到網頁查看。origin 對不到或不支援時（例如 SSH 窗格）顯示整頁說明。Esc 或 ⌃⌘G 關閉。
  - 在單據明細按「開任務…」可先檢視與修改預填的任務描述，再建立 worktree 交給 agent。Splex 會在建立前核對 Repository 的 origin。審閱中的任務會停在審閱畫面。
  - 按「交給 Bot」可選擇同一個 repository 的小組或單獨 Bot。單據會放進對話草稿，檢視後按「送出」才開始。明細的交辦紀錄可開啟任務及已送出單據的對話。

### Bot

新建 Bot 時會自動配一個像素機器人，也可以在「新增 Bot…」或「編輯 Bot…」的「頭像」欄改選其他機器人或職務圖示。同一個工作小組的成員使用不同的頭像。對話進行中仍可更換頭像。

在「BOTS」拖曳工作小組或單獨的 Bot 可調整順序，重開 Splex 後會保留。展開的成員會跟著小組移動。也可以從列的右鍵選單、VoiceOver 自訂動作，或開啟對話後從「Bot」選單選「上移」或「下移」。

1. 在 Sidebar 的「BOTS」按「＋」選「新增 Bot…」，填名字、職責，選擇 AI 和專案，再按「新增」。如果清單沒有專案，請先建立 Workspace 並關聯 Project。
2. 在「BOTS」點選 Bot，輸入訊息後按「送出 ⌘↩」。Return 換行。工作中可以再送一則等待，想中止時按「停止」。重開 Splex 仍可查看對話，已停止或中斷的訊息可以按「再試一次」。Bot 回覆支援 Markdown 排版，圖片會顯示為文字說明。
3. 要 Bot 記住一件事，請在訊息裡明確說「請記住」。儲存成功的回覆會標示「已加到記憶」。在右側 Inspector 的「記憶」按「查看與修改…」，編輯整段再按「儲存」，下一輪就會使用修改後的內容。本輪或同一段近期對話附有單據時，Splex 會暫停自動寫入記憶。這段期間仍可手動編輯。

Claude Code 會把對話傳給 Anthropic，使用你的訂閱額度。它只能讀這個專案，不能改檔。Codex 會把對話傳給 OpenAI，使用你的訂閱額度。它不能改檔，但讀得到你電腦上的其他檔案。新的一輪會帶入記憶與近期對話，上一輪讀過的檔案內容不會自動帶入。

#### 用工作小組交辦工作

在「BOTS」點小組名稱會開啟小組對話，點下方成員會開啟單獨對話。用小組列右側的箭頭，或選「Bot › 展開／收合小組」，可以切換成員清單。收合會記住，摘要仍會顯示正在工作的成員或目前開著的成員對話，右側也會保留需要你決定的件數。

1. 為同一個專案建立兩位 Bot，至少一位使用 Codex。專案目錄須是 Git 主工作樹的根目錄。在「BOTS」按「＋」選「新增工作小組…」，填名字，選負責人和 Codex 開發者，再按「新增」。每位 Bot 只能加入一個小組。
2. 在小組對話用一句話交辦，按「送出 ⌘↩」。預設由負責人先回覆，輸入開頭加上 `@名字` 可指定成員。也可以點 Bot 訊息旁的「回覆」，或選「Bot › 回覆最近的 Bot 訊息」，指定先回覆的成員並保留草稿。負責人交辦後，開發者在任務 worktree 開工。開發中送出的訊息會等這一步結束才處理。
3. 沿小組對話左側的工作線查看派工基底、開發、檢查與審查。點工作線段首的名稱、對話底部卡片的「看工作」，或從右側「工作清單」選一件工作。工作名稱下方可直接查看狀態和可用動作。「經過」按輪次列出派工、開發、檢查、審查、退回與續作，檢查失敗或逾時時可展開輸出。「差異」列出檔案的增刪行數，修正期間會標示上一輪的差異。負責人最多自動退回兩次，第 3 次要由你決定。需要補充時按「繼續…」，可以填續作指示。
4. 按「開啟審閱」看完整差異，確認後從審閱畫面按「合併…」。按下「合併…」後，在確認視窗出現前就可能執行 repository 的 Git hook，即使後來取消也可能已經執行。有合併衝突時，請在任務終端機解決後再合併。

負責人可以唯讀審查及派工。開發者只在任務 worktree 修改檔案，小組裡針對開發者的聊天仍是唯讀。派工從主工作樹當時分支的 commit 開工，不含未 commit 的修改。Bot 的任務由 Splex 的 Bot 畫面管理，`splex task` 無法存取。

新增工作小組時會列出專案檢查指令，可按「編輯檢查…」調整。開啟自動執行後，每次開發完會用你的權限執行這些指令，包含 Bot 剛寫的程式。關掉自動執行後仍可手動執行。沒有設定檢查時，負責人只能看差異審查。

#### 用討論小組交換意見

1. 在「BOTS」的「＋」或「Bot」選單選「新增討論小組…」。勾選 2～6 位 Bot，再選主持人。成員可以來自不同專案，可使用相同或不同的 AI。GitHub、GitLab、本機 Git repository 或沒有 Git 的資料夾都能加入。一位 Bot 在兩種小組裡合計只能加入一組，討論小組建立後成員固定。
2. 輸入框下方會顯示誰先回答。預設由主持人回答，主持人暫停時改由下一位有效成員回答。在訊息開頭加 `@名字` 或按「回覆」可以指定成員。Bot 可以用專用欄位把話交給一位有效成員，畫面會顯示交接雙方與內容。Bot 回覆內的 `@名字` 只是文字。
3. 討論小組只讀檔、回答，不派工也不會自動寫入記憶。Splex 會把對話、成員的記憶和讀到的檔案內容送給所選 AI 的廠商（Claude Code 的 Anthropic、Codex 的 OpenAI）。其他成員也能看到對話中的內容。本機的任何 Codex 都可能讀到存檔。
4. 改動 Bot 的 AI、專案或資料夾位置會讓成員暫停，改回設定或把資料夾、符號連結放回原處就會恢復。專案確定搬家時要刪除小組後重建，原對話會刪除。有效成員少於兩位時，小組仍能查看與刪除。
5. 每則新訊息最多用 6 次 Bot 回覆，一次一位。每次啟動都計入，包含失敗、停止與重試，也會使用各 AI 的訂閱額度。用完時，如果有人待接手或最後一輪需要重做，可在對話或「Bot」選單按「繼續討論」，加 6 次並接著回答。接手者暫停時需等他恢復。
6. 想在回答中插話，先按「停止」，等這輪收尾後再送出。送出新訊息會開新的一組 6 次回覆，並清除上一組待交接的話。

`bot-discussions.json` 儲存討論小組、對話與回覆次數。`bots.json` 儲存 Bot 的設定、記憶、單獨對話和工作小組的對話與工作紀錄。降到沒有討論小組的版本使用再升級，討論存檔仍會保留。

**Claude 用量**

Claude Code 的 Pro／Max／Ultra 訂閱會提供 5 小時與每週用量，兩個時段都列在標題列的 Claude 圓環旁。將滑鼠移到膠囊上可查看各時段的重設時間。

- 接上：在標題列按「啟用用量」、從「顯示方式」選單選「啟用 Claude 用量…」，或到設定（⌘,）按「接上 Claude Code」，確認後 Splex 會把 `~/.claude/settings.json` 的 `statusLine` 換成轉接腳本；原本有 statusline 的話照常顯示。已經開著的 claude 要重開才會生效。
- Splex 會動到四個檔案：`~/.claude/settings.json`（只改 `statusLine`，改之前備份成 `~/.claude/settings.json.splex-backup`）、`~/.claude/splex-statusline.sh`（轉接腳本）、`~/.claude/splex-statusline-original.json`（原本的 statusLine 設定）、`~/.claude/splex-usage.json`（用量快照）。
- 中斷連接：到設定按「中斷連接」，`statusLine` 還原成原本的設定，並刪除 Splex 寫的三個檔案（備份檔保留）。
- 限制：
  - 專案層級或 managed settings 的 `statusLine` 會蓋過使用者層級，那些專案裡的數字不會更新。
  - 用 API key 的 Claude Code 沒有用量數字。
  - 有 claude 在跑才會更新，全部關掉後數字停在最後一次並變淡。
  - 多個 claude 視窗同時寫入時可能漏掉一次較新的數字，下一次更新會補回。

**Codex 用量**

依 OpenAI 2026-12 的說明，Plus 與 Business Standard 有 5 小時與每週用量，Pro 與 Business Premium 只有每週用量。Splex 依 Codex 的紀錄在標題列的 Codex 圓環旁列出所有時段，換方案後，Codex 下一次回應寫下用量紀錄，Splex 重新讀取時就會更新。[Codex 用量說明](https://help.openai.com/articles/20001625)、[OpenAI 方案定價](https://learn.chatgpt.com/docs/pricing)

### 新留言通知與 AI 草稿

- Splex 執行時，「我的單」會定期向已啟用的 GitHub／GitLab 查詢。第一次成功抓取只建立基準；之後留言數增加時才查該張單的近期留言。Splex 不在前景且允許系統通知時，新留言會顯示來源、專案與單號。點通知會切到對應 Workspace 的那張單，沒有對應的 Workspace 時則在瀏覽器開啟單據。
- 在「設定 › 我的單」勾選自動擬稿後，現有清單內指派給你、或新留言有 `@你` 的單，才會將單據描述與近期留言交給 Claude Code 或 Codex 擬稿。草稿與等待中的項目保留到本次 Splex 執行結束。
- 擬稿優先使用 Claude Code。Splex 在每次擬稿前讀取標題列同一來源的 token 用量；任一有效時段達 90%，就改用仍低於門檻的 Codex。兩邊都達門檻、讀不到用量，或用量超過 10 分鐘沒更新時，會等待可用的來源。Claude Code 的用量資料需先接上 statusline。
- 開啟單據後，可查看 AI 草稿和「待你確認」事項。「套用 AI 草稿」只把內容帶進留言或回覆框，原本有草稿時會保留它。你編輯並按「留言」或「回覆」後，Splex 才會送出，送出前會再檢查登入帳號與討論是否變動。

**設定 GitLab 來源**

1. 用「設定…」（⌘,）打開設定視窗，在「GitLab」填入網址，例如 `https://gitlab.example.com`；離開輸入框或按 Return 儲存，標題列隨即出現「我的單」按鈕。
2. 把 Personal Access Token（權限 `read_api`）存進 Keychain，服務名稱 `gitlab-token`、帳號是登入的使用者名稱：

   ```sh
   security add-generic-password -a "$USER" -s gitlab-token -w
   ```

   最後的 `-w` 不帶值，執行後會提示輸入 token。Splex 只在抓資料時讀取，不會顯示或記錄 token；設定視窗的「重新檢查」只確認讀不讀得到。
3. 明文 `http://` 只支援區域網路的 IP 位址、`.local` 與不帶點的主機名稱，其他請用 https。第一次連區域網路時 macOS 會詢問是否允許 Splex 使用區域網路。

**設定 GitHub 來源**

需要先安裝 `gh`（`brew install gh`，支援 Homebrew 與 MacPorts 路徑）並執行 `gh auth login`。在設定視窗的「GitHub」勾選「使用 GitHub（沿用 gh 的登入）」，之後 GitHub 專案的 Workspace 會顯示指派給你、你開的或你留過言的 issue。Splex 只在勾選與按「重新檢查」時執行 `gh auth token`，不支援 GitHub Enterprise。

**終端機**

- 原生 AppKit 視窗，內嵌 libghostty 終端機（Metal 繪製）
- 啟動使用者預設的登入 Shell，沿用使用者的 Shell 設定與 PATH
- 鍵盤輸入，包含輸入法組字（注音、日文等）與 Ctrl 組合鍵
- 滑鼠選取、捲動；複製（⌘C）、貼上（⌘V）、全選（⌘A）
- 終端機右鍵會將點到的窗格設為作用中。選單依序為「拷貝、貼上、全選」｜「尋找…、使用所選範圍尋找」｜「開啟連結」（點在畫面上的 HTTP 或 HTTPS 網址時）｜「向右分割、向下分割」｜「清除畫面」｜「關閉窗格」。終端程式啟用滑鼠回報時，右鍵會送給程式，按住 Shift 再按右鍵可開啟選單。
- 在一般 Shell 或 Claude Code 等支援的 AI CLI 裡，⌘ 點輸出中的檔名（例如 `README.md`）即可開檔。SSH、tmux 或其他程式在前景時，單純檔名不能點，網址與既有連結仍由 Ghostty 處理。開啟文字檔時，檔案窗格會出現在同一個 Tab 的終端機右側，鍵盤焦點留在終端機。Markdown 可切換預覽與原始碼，窗格可搜尋、拷貝、拖曳調整寬度，並在看得見時自動更新。
- ⌘F 在窗格右上角搜尋 scrollback（英文不分大小寫），↩／⌘G 往上、⇧↩／⌘⇧G 往下（到頭會循環），⌘E 用選取文字搜尋，Esc 回到終端機、再按一次關閉；搜尋字與系統的尋找剪貼簿同步
- ⌘V 可以貼上剪貼簿中的檔案與網址物件。剪貼簿有文字時優先貼文字；檔案轉成跳脫後的路徑，含換行等不安全的內容會先詢問確認。
- 拖放：把檔案拖進終端機會輸入跳脫後的路徑（多個檔案以空白分隔，例如把圖片拖給 Claude Code），網址與文字直接輸入；不會自動執行
- 視窗縮放時同步調整終端機欄列數
- Shell 結束時自動關閉該窗格；結束 App 時釋放所有終端機資源
- 讀取使用者的 Ghostty 設定檔（`~/.config/ghostty/config`），字型、配色等設定與 Ghostty 共用
- 終端機配色跟著 Splex 的淺色／深色外觀切換：設定檔寫 `theme = light:X,dark:Y` 時換成對應主題；沒有自訂背景時，淺色使用淡灰底與深色文字，深色使用中性黑灰底（`#141414`）

後續規劃見 [Docs/ROADMAP.md](Docs/ROADMAP.md) 與 [Docs/WORKSPACE_ROADMAP.md](Docs/WORKSPACE_ROADMAP.md)。

## 在 Splex 裡讓 claude 開任務與 Tab agent

Splex 附一個 `splex` 指令（`Splex.app/Contents/Helpers/splex`），只能在 Splex 開啟的終端機裡使用：每個終端機啟動時會拿到自己的憑證（環境變數 `SPLEX_SESSION_TOKEN`、`SPLEX_SOCKET`），並把 Helpers 目錄放進 `PATH`。Splex 以外的終端機 App 執行會被拒絕（結束碼 3；`--help`／`--version` 除外）。重開 Splex 後還原的終端機會拿到新憑證。仍在執行的 Claude Code 背景工作會保留舊的 `SPLEX_SESSION_TOKEN`，在該工作裡執行 `splex task` 或 `splex tab` 會被拒絕。

在「任務 › Worktree 初始化…」或「新任務」表單的「Worktree 初始化…」可儲存專案設定。新任務建立 worktree 後，會先連結、再複製主 repo 的檔案或資料夾，接著用登入 shell 在新 worktree 執行選填的初始化指令，全部完成後才啟動 agent。初始化指令結束時，Splex 會停止它啟動且仍在同一程序群組的背景程序。連結清單與複製清單每行填一個 repo 內的相對路徑，適合 Git 忽略的本機依賴，目標已存在或上層路徑包含符號連結時會回報錯誤。連結來源須先在主 repo 被 Git 忽略。若新 worktree 的連結還未被忽略，Splex 會把路徑加入 repository 共用的 `info/exclude`。複製的內容須被新 worktree 的 Git 規則忽略。指令可讀取專案環境變數、`SPLEX_SOURCE_ROOT`（主 repo）與 `SPLEX_WORKTREE`（新 worktree）。逾時預設 300 秒，上限 1800 秒。任一步驟失敗、逾時或取消時會移除新 worktree 與任務 branch，並在建立入口回報失敗原因。畫面與 `splex task new` 都會套用這份設定。指令失敗時，CLI 顯示摘要，詳細錯誤輸出經過遮蔽後會顯示在新任務表單。

讓 claude 把工作拆成好幾個任務：每個任務各自有 worktree、`task/` branch、Workspace 與 agent（claude 或 codex），開的時候畫面不切換、焦點不被搶走。審閱與合併仍然只能由你在畫面上操作；已經在 Splex 外用 git 合併或 push 好的任務，開它的 claude 可以用 `splex task discard` 收尾。

| 指令 | 說明 |
|---|---|
| `splex task new --name <名稱> (--prompt <文字> \| --prompt-file <路徑\|->) [--agent claude\|codex] [--full-access] [--base <branch>] [--repo <路徑>]` | 開任務；`--agent` 不給時是 claude；`--base` 只能是主工作目錄的本機 branch；`--full-access` 見下方 |
| `splex task list` | 列出一般任務與 agent 的狀態 |
| `splex task status <ID>` | 查一個任務 |
| `splex task wait <ID>… [--timeout <秒>]` | 等任務的 agent 停下來（閒置、在等你、已結束，或任務離開進行中）才返回 |
| `splex task discard <ID>` | 丟棄自己開的、已經合併或 push 好的任務，效果和畫面上的丟棄相同；條件見下方 |
| `splex --help`、`splex <指令> --help`、`splex --version` | 說明（寫給 claude 看的）與版本 |

所有指令都接受 `--json`。預設輸出是固定欄位文字（`list` 與 `wait` 以 tab 分隔、第一列是欄名；`new`、`status`、`discard` 與 `close` 是一行一個 `key<TAB>value`）。結束碼：0 成功、1 Splex 拒絕（例如已有 5 個由 CLI 開啟的任務）、2 參數錯誤、3 連不到 Splex 或忙碌中、4 `wait` 逾時。

任務描述建議用 heredoc 從 stdin 傳入，內容照原樣交給新任務的 agent，不經 shell 跳脫：

```bash
splex task new --name fix-login --prompt-file - <<'EOF'
修正登入頁在 Safari 上按 Enter 沒反應的問題
EOF
```

要交給 codex 就加 `--agent codex`：

```bash
splex task new --name fix-login --agent codex --prompt-file - <<'EOF'
修正登入頁在 Safari 的排版問題，完成後執行測試。
EOF
```

成功時印出任務的欄位，以及可以直接複製的 `wait` 指令（`next`）與提醒（`note`），claude 與 codex 都有。agent 停下來（`idle`）時，`task status` 與 `task wait` 會在輸出最後附上它最後的回覆（超過 4000 字截斷，`--json` 時是 `lastReply`）。

codex 卡在授權畫面時，Splex 看到的是忙碌中，`wait` 不會把它當成停下來，可能等到逾時（結束碼 4）。

**`--full-access`**（只能搭配 `--agent codex`，`task new` 與 `tab new` 都可以用）：codex 帶 `--dangerously-bypass-approvals-and-sandbox` 啟動，不會停下來等授權、沒有沙箱，可以連網、跑 Docker、改 worktree 以外的檔案，也能 `git push`。給「Claude 監督、Codex 實作」這類你明確同意的工作流用；不給時照 codex 自己的設定（`~/.codex/config.toml`），畫面上手動開的 codex 也不受影響。系統記錄（`log show --predicate 'subsystem == "dev.splex.Splex" && category == "Control"'`）的 `task.new`／`tab.new` 會記下 `fullAccess=true`。

透過 `splex task new`／`splex tab new` 開的 claude 使用 Claude Code 2.1.358 的 `--bg` 行為。結束 Splex 後，背景工作會繼續執行。重開 Splex 時會先接回背景工作，失敗則以互動式 `claude --resume` 接回對話。使用者關閉窗格會停止已辨識的背景工作，並保留對話。詳見 [Workspace 與 Session 生命週期](Docs/WORKSPACE_LIFECYCLE.md)。

**丟棄任務**：`splex task discard <ID>` 給在 Splex 外用 git 合併或 push 任務後收尾用，會結束任務的終端機、刪 Workspace、worktree、`task/` branch 與紀錄，釋出 CLI 任務的名額。因為沒有畫面上的確認步驟，條件比較嚴格，下列情況一律拒絕（結束碼 1），也沒有強制選項：

- 不是這個終端機用 `splex task new` 開的任務（你手動建立的、別的 claude 開的都不行）。
- 任務是 `cleanupFailed`、`missing`，或正在合併、清理。
- agent 不是 `idle` 或 `exited`。
- worktree 裡還有 Tab agent（先 `splex tab close`）。
- worktree 有還沒 commit 的檔案、有被 Git 標記隱藏的修改，或無法檢查這些隱藏的修改。
- `task/` branch 或 worktree 目前的 commit 有既沒合併進基底 branch、也沒 push 的 commit。合併請用 merge 或 fast-forward，squash 合併看不出已經合併；只 push 不合併（例如推到 `Feat/…` 等人審）也算收好，但本機的 `origin/…` 追蹤分支要跟著更新，用完整網址 push 的話之後要 `git fetch`。

沒合併、要放棄的任務請在畫面上丟棄，畫面會先列出會丟掉什麼，包含被 Git 標記隱藏的修改。清理中途失敗時任務停在 `cleanupFailed`、仍佔名額，到畫面上重試清理。

**Tab agent**：`splex tab` 在同一個 Workspace、同一個目錄開一個背景 Tab，讓另一個 claude 或 codex 帶著描述啟動，之後可以查狀態與等待。沒有 worktree、沒有 branch，也沒有隔離。

CLI 開的 Claude Tab agent 與任務共用同一套背景工作機制。Ctrl+Z 會離開 attach 回到 Shell，背景工作會繼續執行，Splex 改顯示 Shell 的狀態。← 會進入 Claude Code 的 agent 清單。

**任務還是 Tab**：要隔離、之後由你審閱合併，用 `task new`；要在同一份檔案上分頭做事，用 `tab new`。

| 指令 | 說明 |
|---|---|
| `splex tab new --name <名稱> (--prompt <文字> \| --prompt-file <路徑\|->) [--agent claude\|codex]` | 在目前的 Workspace、執行 `splex` 時的目錄開 Tab agent；`--agent` 不給時是 claude；名稱不會變成 branch，中英文都可以 |
| `splex tab list` | 列出所有 Tab agent 與狀態（含 Workspace 與 Tab 編號） |
| `splex tab status <ID>` | 查一個 Tab agent |
| `splex tab wait <ID>… [--timeout <秒>]` | 等 Tab agent 停下來（閒置、在等你、已結束）才返回；已不在的 ID 列為 `gone` |
| `splex tab close <ID>` | 關掉自己開的、已經停下來的 Tab agent，釋出名額 |

輸出格式、`--json` 與結束碼和 `splex task` 相同。`tab new` 的描述同樣建議用 heredoc 傳入：

```bash
splex tab new --name write-tests --prompt-file - <<'EOF'
幫 LoginViewModel 補單元測試；只改 Tests/ 底下的檔案，不要 commit。
完成後把摘要寫到 $TMPDIR/write-tests.md
EOF
```

成功時印出 `id`、`name`、`agentType`、`workingDirectory`、`workspace`、`tab`、`agent`、`reason`、`openedBy`、`createdAt`，以及可以直接複製的 `wait` 指令（`next`）與提醒（`note`），claude 與 codex 都有。

同目錄沒有隔離，使用時請注意：

- 描述裡寫清楚分工（哪些檔案歸誰改）；建議由發起的 claude 統一 commit，子 agent 不要 commit、`git stash`、`git checkout`、`git reset`，也不要全專案格式化；build 與測試避免兩邊同時跑，會搶 DerivedData 等鎖。
- 子 agent 停下來（`idle`）時，`tab status` 與 `tab wait` 會附上它最後的回覆（超過 4000 字截斷）。結果很長時，請在描述裡指定放在 repo 外的結果檔（例如 `$TMPDIR/<名稱>.md`），不要放在 repo 裡，以免被 `git add -A` 一起 commit，`wait` 返回後再讀。
- 由 CLI 開啟的 Tab agent 最多 5 個，和任務分開算，關掉才會釋出名額。驗收完後由開它的 agent 執行 `splex tab close <ID>`，你也可以在畫面上關。`tab close` 只能關自己（同一個終端機）開的，而且 agent 要是 `idle` 或 `exited`；還在工作、在等你或讀不到狀態時一律拒絕，沒有強制關閉的選項。Tab 裡你另外分割的窗格會留著。
- 在任務的 worktree 裡開 Tab agent 時，任務的檢查會等它停下來才自動跑；合併前請確認它已經做完。
- 任務 ID 與 Tab agent ID 不能混用：`task` 指令只認任務 ID，`tab` 指令只認 Tab agent ID。
- `tab wait` 的背景執行與前景 `--timeout` 寫法和 `task wait` 相同（見「等待任務」）；`tab new` 被中斷時 Tab 可能已經開了，先 `splex tab list` 確認再決定要不要重開。
- codex 卡在授權畫面時 Splex 看不出來，`wait` 可能等到逾時（結束碼 4），需要時用 `splex tab status <ID>` 查。

**等待任務**：`wait` 可能等很久。在 Claude Code 裡請用背景執行（Bash 工具設定 `run_in_background: true`），任務停下來時會通知 claude。若在前景執行，Bash 工具預設 120 秒就逾時，請把 Bash 工具的 `timeout` 設成 600000（10 分鐘）、`--timeout` 用 540，結束碼 4 時再呼叫一次。`wait` 返回時若有任務是 `waiting`、`unknown` 或 `starting`，代表它在等你到 Splex 處理，claude 會告訴你是哪個任務與原因，不會馬上再 wait（會立刻返回）。`task new` 中途被中斷時任務可能已經建立，先 `splex task list` 確認再決定要不要重開。

**允許清單**：建議只把這八條加進 Claude Code 的允許清單，`task new` 與 `tab new` 保留詢問（它們會把描述交給一個新的 agent（claude 或 codex）執行，`--full-access` 也會在這時被你看到）；`tab close` 可以放行，因為 Splex 只讓它關自己開的、已經停下來的 Tab agent；`task discard` 也可以放行，因為 Splex 只讓它丟自己開的、commit 都已合併或已 push、沒有未 commit 檔案或被 Git 標記隱藏的修改，且隱藏修改檢查成功的任務：

```
Bash(splex task list:*)
Bash(splex task status:*)
Bash(splex task wait:*)
Bash(splex task discard:*)
Bash(splex tab list:*)
Bash(splex tab status:*)
Bash(splex tab wait:*)
Bash(splex tab close:*)
```

注意 `"$SPLEX_CLI"`（`PATH` 被 shell 設定蓋掉時的備援，值是 Helpers 裡 `splex` 的完整路徑）不符合 `Bash(splex task:*)`、`Bash(splex tab:*)` 這類規則，會重新詢問。`SPLEX_SESSION_TOKEN` 是這個終端機的憑證，不要印出或寫下。

設計細節見 [Docs/specs/2026-10-23-agent-cli-design.md](Docs/specs/2026-10-23-agent-cli-design.md)（任務）與 [Docs/specs/2026-11-17-tab-agent-cli-design.md](Docs/specs/2026-11-17-tab-agent-cli-design.md)（Tab agent）。

## 常用快捷鍵

| 功能 | 快捷鍵 |
|---|---|
| 新增 Workspace / 切換到第 N 個 | ⌘N / ⌘1~⌘9 |
| 上一個 / 下一個 Workspace | ⌃⌘[ / ⌃⌘] |
| 重新命名 / 關閉 Workspace | ⌘⇧R / ⌘⇧W |
| Workspace 設定 | ⌘I |
| 新增 / 關閉 Tab、切換 Tab | ⌘T / ⌥⌘W、⌘⇧[ / ⌘⇧] |
| 切換到第 N 個 Tab | ⌃1~⌃9 |
| 向右 / 向下分割、切換窗格 | ⌘D / ⌘⇧D、⌘[ / ⌘] |
| 選擇上 / 下 / 左 / 右方窗格 | ⌘⌥ + 方向鍵 |
| 調整窗格大小（移動分隔線） | ⌘⌃ + 方向鍵 |
| 平均分配窗格大小 | ⌘⌃= |
| 放大窗格 / 還原 | ⌘⇧↩ |
| 關閉窗格 | ⌘W |
| 顯示或隱藏 Sidebar / Inspector | ⌘B / ⌃⌘I |
| Focus Mode（只顯示終端機） | ⌥⌘F |
| 搜尋 / 往上找 / 往下找 / 用選取文字搜尋 | ⌘F / ⌘G / ⌘⇧G / ⌘E |
| 跳到上一個 / 下一個終端機提示列 | ⌘↑ / ⌘↓ |
| 在同一個 Tab 開啟檔案 | ⌘ 點終端機裡的檔名 |
| 選取一整段指令輸出 | ⌘＋三連擊輸出內容 |
| Git 歷史 / 我的單 | ⌥⌘G / ⌃⌘G |
| 從 Project / Worktree 開啟 Workspace | ⇧⌘O / ⌥⌘O |
| 快速跳轉至 Workspace、Tab、窗格或 SSH 連線 | ⌘P（輸入名稱、↑↓ 選取、Return 跳轉、Esc 關閉） |
| 新任務 | ⇧⌘N |
| 把鍵盤焦點移到 Workspace 清單 | ⇧⌘L（方向鍵切換，Return 回到終端機） |
| 跳到需要注意的終端機 | ⌘⇧U |
| 開啟「需要注意」選單 | ⌥⌘U |
| SSH 連線選單 | ⌥⌘S |

完整說明與 Ghostty 預設快捷鍵的差異見 [Docs/WORKSPACE_ARCHITECTURE.md](Docs/WORKSPACE_ARCHITECTURE.md) 第 7 節。

## 系統需求

| 項目 | 版本 | 說明 |
|---|---|---|
| macOS | 13.0 以上（執行）；開發機已在 macOS 27.0.1 驗證 | libghostty 最低支援 macOS 13 |
| Xcode | 27.0 以上（已驗證 27.0） | 需要 macOS SDK 與 Metal Toolchain |
| Metal Toolchain | 與 Xcode 版本相同 | 編譯 Ghostty 的 Metal shader |
| Zig | 0.16.0 | 由 `Scripts/bootstrap-zig.sh` 自動下載到專案內 `.tools/`，不需全域安裝 |
| Git | 任意近期版本 | 需要 submodule 支援 |

`xcode-select` 若指向 Command Line Tools，腳本會自動改用 `/Applications/Xcode.app`（透過 `DEVELOPER_DIR` 環境變數，不修改全域設定）。

## 快速開始

```bash
# 1. 取得原始碼（含 Ghostty submodule）
git clone --recurse-submodules https://github.com/StalicJi/Splex.git
cd Splex

# 2. 若尚未安裝 Metal Toolchain（只需一次，會安裝到 Xcode）
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -downloadComponent MetalToolchain

# 3. 下載 Zig 並建置 GhosttyKit（第一次約需數分鐘，之後會使用快取）
./Scripts/dev.sh setup

# 4. 建置並啟動 Splex
./Scripts/dev.sh run
```

## 開發指令

```bash
./Scripts/dev.sh setup             # 初始化 submodule、下載 Zig、建置 GhosttyKit
./Scripts/dev.sh build             # 建置 Debug
./Scripts/dev.sh build Release     # 建置 Release
./Scripts/dev.sh test              # 執行單元測試與 Ghostty 整合測試
./Scripts/dev.sh run               # 建置並啟動 Debug 版 App
./Scripts/dev.sh install           # 建置 Release 並安裝到 ~/Applications/Splex.app（日常使用的穩定版，可與 Debug 版同時執行）
./Scripts/dev.sh clean             # 刪除 build/
FORCE=1 ./Scripts/build-ghosttykit.sh   # 強制重新建置 GhosttyKit
```

建置產物位置：`build/DerivedData.noindex/Build/Products/<Debug|Release>/Splex.app`

App 圖示：原檔是 `Design/AppIcon/` 的兩個 SVG，正式版（Release）用 `Splex-icon.svg`、開發版（Debug）用右下角有 DEV 標籤的 `Splex-icon-dev.svg`。改了 SVG 之後執行 `./Scripts/generate-app-icons.sh`（需要 `brew install librsvg`）重新產生 `App/AppIcon.xcassets`，再把 PNG 一起 commit。

也可以直接使用 xcodebuild：

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug \
  -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' test
```

或在 Xcode 中開啟 `Splex.xcodeproj`，選擇 `Splex` scheme 執行（需先完成 `./Scripts/dev.sh setup`）。

## 測試

`./Scripts/dev.sh test` 包含以下測試：

- **單元測試**（`GhosttyInputTests`）：鍵盤修飾鍵、滑鼠按鍵等 NSEvent → libghostty 的轉換規則。
- **整合測試**（`GhosttyTerminalIntegrationTests`）：以 Splex.app 為 Test Host，實際啟動 Shell 並驗證
  `echo`、`pwd`、`ls`、`git --version`、`claude --version`（未安裝時略過）、視窗縮放後的欄列數與 `stty size`、
  剪貼簿複製貼上、拖放檔案（含空白與特殊字元的路徑）與文字、Shell `exit` 後的關閉通知、BEL 與 OSC 9 通知轉成「需要注意」事件。

- **Workspace 單元測試**（`SplitTreeTests`、`WorkspaceRepositoryTests`、`WorkspaceManagerTests`、`WorkspaceAttentionTests`、`PaneLayoutTests`、`WorkspaceSettingsTests`、`EnvironmentTextTests`、`QuickAccessTests`）：分割樹操作（含依方向尋找、調整大小、平均分配）、放大窗格、JSON 存讀與損毀處理、Workspace 建立／切換／改名／刪除／還原／目錄消失等規則、「需要注意」的標示／清除／⌘⇧U 跳轉順序、設定編輯與 Project 關聯規則、環境變數文字格式、git worktree 清單解析與從 Project / Worktree 開啟 Workspace（使用假引擎，不啟動 Shell）。
- **Workspace 整合測試**（`WorkspaceIntegrationTests`）：以真實 Shell 驗證切換 Workspace 不中斷程序、只顯示選取的 Workspace、分割與關閉窗格、非作用中窗格變暗與放大窗格、存檔後還原並在原目錄重新啟動。
- **主視窗版面測試**（`MainWindowLayoutTests`）：標題與工具列、狀態列內容、單一 Tab 時仍顯示 Tab 列、Inspector 預設收起與切換、Focus Mode 進出與還原、Sidebar 沒有 Quick Access 區塊、Projects／Worktrees 選單、Tab 列的 VoiceOver 標籤與關閉按鈕顯示規則。
- **設定畫面測試**（`WorkspaceSettingsSheetTests`）：實際開啟設定 sheet，驗證格式錯誤時在 sheet 內顯示行號且不套用、在環境變數區按 Return 是換行、儲存後關閉並套用。

整合測試會短暫使用系統剪貼簿，測試結束後會還原原本的文字內容。

## 專案結構

```
Splex/
├── App/                     App 進入點與 AppDelegate
├── Terminal/                終端機抽象層（TerminalEngine / TerminalSession）
│   └── Ghostty/             libghostty 實作（Runtime、Session、SurfaceView、輸入、剪貼簿）
├── Workspace/               Workspace 模型、SplitTree、WorkspaceManager、Session 管理、JSON 持久化
├── Control/                 `splex` 指令的 App 端：Unix socket 端點與伺服器、指令處理、token、等待協調
├── Shared/                  App 與 `splex` 共用的協定、命令列解析與 socket 用戶端
├── Tools/SplexCLI/          `splex` 指令（command-line tool target `splex-cli`）
├── UI/                      主視窗與工具列、Sidebar、內容區、Inspector、Tab 列、分割版面、主選單、間距與字級（DesignTokens）
├── Tests/SplexTests/       單元測試與整合測試
├── Scripts/                 建置腳本
├── Docs/                    架構、路線圖、已知問題
├── Vendor/ghostty/          Ghostty 原始碼（git submodule，固定 commit）
└── Splex.xcodeproj
```

詳見 [Docs/ARCHITECTURE.md](Docs/ARCHITECTURE.md)。

## 授權

Splex 以 [MIT License](LICENSE) 授權。Ghostty 及其相依套件的授權請見 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
