# 已知問題與限制

最後更新：2026-11-11

## 相依套件與建置

| 問題 | 影響 | 現況 / 對策 |
|---|---|---|
| libghostty-internal 不是公開 API | `ghostty.h` 明確說明只供 Ghostty 自家 macOS App 使用，升級 Ghostty 時可能有破壞性變更 | 固定 Ghostty commit；所有 `ghostty_*` 呼叫集中在 `Terminal/Ghostty/`。升級時需重新對照 header 並跑完整測試 |
| 使用 Ghostty main 而非正式 tag | 固定在 `291fd050b9e9`（版本字串 `1.3.2-HEAD`），不是正式發行版 | 最新正式版 v1.3.1 需要 Zig 0.15.x，而 Zig 0.15.2 在 macOS 27 上無法連結原生程式（詳見 ARCHITECTURE.md 第 3 節）。Ghostty 發布支援 Zig 0.16 的正式版後，應改釘正式 tag |
| 只建置本機架構（arm64） | Release 也只輸出 arm64，無法在 Intel Mac 執行 | `ONLY_ACTIVE_ARCH = YES`。若要 universal：`GHOSTTYKIT_TARGET=universal FORCE=1 ./Scripts/build-ghosttykit.sh`，並把 Release 的 `ONLY_ACTIVE_ARCH` 改回 `NO`（未驗證） |
| xcframework 約 127MB | 第一次建置需數分鐘 | 已 gitignore；以 commit + target + optimize + Zig 版本作為快取鍵，未變更時自動略過 |
| Metal Toolchain 需另外安裝 | 新開發機第一次建置會失敗並提示安裝指令 | README 已列出安裝步驟 |

## 授權（Phase 1 收尾，對外發佈前必須處理）

- libghostty 靜態連結了 FreeType、HarfBuzz、Oniguruma、zlib、libpng 等第三方套件，**尚未逐一審查授權義務**，`THIRD_PARTY_NOTICES.md` 目前只列出 Ghostty 本身的 MIT 條款。
- App 尚未簽署正式開發者憑證，也未公證（notarization）；目前使用 ad-hoc 簽章，只適合本機開發。

## 功能限制（第一階段刻意不做）

- 只有單一主視窗；關閉主視窗會結束 App（Workspace 會保存，下次開啟可還原）。
- ⌘V 遇到剪貼簿同時有檔案或網址物件與文字時，會貼文字。不支援圖片等其他格式。Ghostty 設定裡自訂的 `paste_from_clipboard` 按鍵與中鍵貼上也只處理文字。檔名含換行時，允許不安全貼上後會送出 Return，可能執行指令。Claude Code 的剪貼簿圖片由 Claude Code 自行讀取，可用 Ctrl+V。
- 沒有 Terminal Inspector、設定介面（設定沿用 `~/.config/ghostty/config`）。
- 沒有 App 圖示與 About 視窗的客製內容。
- Ghostty 設定檔中的 `new_tab`、`new_split`、`goto_split`、`resize_split`、`equalize_splits`、`toggle_split_zoom`、`close_tab` 會轉給 Workspace 處理；`new_window`、`goto_tab` 尚未支援。

## Workspace 系統的限制

- App 結束時窗格裡的 Shell 與前景程序都會結束。透過 `splex task new`／`splex tab new` 開啟的 claude 使用 Claude Code 2.1.358 的 `--bg` 行為，背景工作會繼續。Splex 重開後先用 attach 接回，失敗則用 `--resume`。使用者關閉窗格會停止已辨識的背景工作。詳見 [Workspace 與 Session 生命週期](WORKSPACE_LIFECYCLE.md)。
- Ctrl+Z 會離開 attach 回到 Shell，背景工作仍會執行，窗格回到 Shell 狀態。← 會進入 Claude Code 的 agent 清單。重開 Splex 後，原本的背景 claude 帶有舊的 `SPLEX_SESSION_TOKEN`，在背景工作內執行 `splex task` 或 `splex tab` 會被拒絕。
- Shell 自行結束（`exit`）時窗格直接移除，所以 `exited` 狀態不會保留在版面上。
- `unfocused-split-opacity` / `unfocused-split-fill` 只在 App 啟動時讀取一次，修改 Ghostty 設定檔後需要重新開啟 Splex。
- 放大窗格時沒有其他窗格的縮圖或數量提示，只在內容區標頭顯示「已放大窗格」。
- 長指令完成提示：任務窗格與接回對話的 AI 窗格用 `"${SHELL:-/bin/zsh}" -lic '…; exec …'` 啟動，Ghostty 認不出 shell、沒有注入 shell integration，沒有指令結束事件；同一個 Workspace 另開的分割或 Tab 不受影響。
- 長指令完成提示：Workspace「預設指令」窗格（`command`）同樣沒有 shell integration，例如設成 `/bin/bash`（Apple bash 被 Ghostty 排除）或 `tmux`。
- 長指令完成提示：`exec zsh`（例如 `omz reload`）之後 shell integration 消失，不再提示。
- 長指令完成提示：Ghostty 設定 `shell-integration = none` 或 shell 不支援時功能不作用，也不警告。
- 提示列跳轉與整段輸出選取需要 shell integration 送出的 OSC 133 標記。沒有這些標記的窗格（例如以 `-lic` 啟動的任務窗格、使用 Workspace 預設指令的窗格，或執行 `exec zsh` 後的窗格）與使用替代畫面的全螢幕 TUI 裡，⌘↑／⌘↓ 和「終端機」選單的提示列跳轉都沒有反應，⌘＋三連擊也無法選取一整段指令輸出。
- 長指令完成提示：`ssh`、`docker exec` 等前景程式裡面的指令不提示，只在程式本身結束時判斷。
- 長指令完成提示：背景工作（`&`）跑完時沒有事件，不提示。
- 長指令完成提示：`sudo …`（讀不到 root 程序的 argv）與以 subshell 開頭的管線沒有指令名稱。
- 長指令完成提示：管線的名稱是第一個指令、結束碼卻是最後一個（沒開 `pipefail` 時），例如 `xcodebuild test | xcpretty` 顯示 `xcodebuild test`，成功或失敗看的是 `xcpretty`。
- 長指令完成提示：`;`、`||` 串起來時結束碼來自最後一段、名稱可能是前一段，例如 `make test; echo done` 會顯示「指令完成：make test」，即使 make 失敗。
- 長指令完成提示：前景指令約每 2 秒取樣一次，跑不到一次取樣的指令沒有名稱，最後一次取樣之後才換上的指令可能顯示成前一個；App Nap 可能拉長取樣間隔。
- 長指令完成提示不讀 Ghostty 的 `notify-on-command-finish*` 設定，以 Splex 設定視窗為準。
- `splex task wait` 在 agent 狀態未知時用 Workspace 彙總是否為 RUN 判斷「啟動中」或「已結束」；任務 Workspace 的另一個窗格在 agent 啟動的前幾秒出現長指令提示（響鈴本來就有同樣問題）時，會被判成已結束。
- 「需要注意」提示只存在執行期間，不寫入 `workspaces.json`；App 不在前景時另外發送 macOS 系統通知（可在設定視窗關閉）。
- 正在看的終端機（作用中 App、選取的 Workspace 與 Tab 的作用中窗格）響鈴時不標示，只發出系統提示音。
- 環境變數以明文存在 `workspaces.json`，不適合放密碼或 token；之後可考慮改存 Keychain。
- 環境變數存檔後，註解與空行不會保留（內部以 dictionary 儲存）。
- 沒有獨立的 Project 管理畫面；Project 只能從關聯它的 Workspace 設定中編輯。
- 「從 Worktree 開啟」（⌥⌘O）可以開啟既有的 worktree；建立與刪除 worktree 只透過任務（新任務、合併、丟棄）。需要系統有 `/usr/bin/git`。
- 任務 worktree 的隱藏修改檢查涵蓋最外層 index 的 `assume-unchanged` 與 `skip-worktree`。Submodule 自己的 index 與 `submodule.<name>.ignore` 設定造成的隱藏修改可能看不到。要收進任務的 submodule 修改，請先在 submodule 內 commit，再提交任務 worktree 的 submodule 指標。
- 刪除 worktree 前的最後一次檢查只涵蓋當時已寫入的修改。外部程序或還沒停下的 claude 背景工作在檢查後寫入的修改，仍可能隨 worktree 一起刪除。
- 任務的啟動指令透過 `"${SHELL:-/bin/zsh}" -lic` 執行 claude；登入 shell 是 fish 等不支援這組參數的 shell 時無法啟動。任務 Workspace 最後的 shell 結束時，窗格會停在 libghostty 的「按任意鍵關閉」畫面。
- Workspace 設定（`workspaces.json`）或任務紀錄（`tasks.json`）無法讀取時，啟動會顯示原因並改用空白資料。備份失敗時會保留原檔，該檔在本次執行期間停止儲存。無法還原的任務所留下的 worktree 與 `task/` branch 需要手動處理。
- Inspector 只列 Claude Code 與 Codex 窗格；讀不到狀態時卡片內只有一行說明。
- Focus Mode 與 Inspector 的展開狀態不會保存，重新開啟 App 時回到預設（Inspector 收起）。
- 整合測試在系統忙碌時偶爾會等待逾時而失敗（曾出現一次 2 個失敗、耗時 52 秒，重跑即通過）。
- 刪除 Workspace 不會刪除它參照的 Project；沒有任何 Workspace 參照的 Project 目前會留在設定檔中。
- `lastActivityAt` 只在終端機標題或目錄改變時更新，不代表真正的輸出活動。
- 選單指令需要 Splex 是作用中的 App（有 key window）才會生效。這是 macOS 的標準行為；從背景送出按鍵的自動化工具會無效。
- 我的單（GitLab）：`updated_at` 不分是誰改的，自己留言或改標籤也會被標成有新動態。
- 我的單（GitLab）：圖片不下載（顯示成連結）；放在清單或引言裡的 Markdown 表格不跟著縮排。
- 我的單（GitLab）：「拷貝成 prompt」的描述是原文，裡面的 `/uploads/…` 相對連結 agent 打不開。
- 在「我的單」選「開任務…」只會帶入單據標題、網址和描述。描述內的圖片與附件相對路徑在 agent 那裡仍可能打不開。預填文字超過 16,000 個 Unicode scalar 時會截短描述，並在末尾標示省略。
- 用舊版 Splex 儲存新版的任務紀錄後，單據關聯會消失，任務仍可使用。再次用新版開啟時，該任務的合併預設訊息會恢復成名稱加描述。
- 我的單（GitLab）：只列還開著的單，每個 scope 最多 100 張；張數在單數超過 100 張、或資料欄位缺漏時可能和 `gitlab-sync` 不同。
- 我的單（GitLab）：只支援一台 GitLab；不支援 Merge Request。
- 我的單：背景每 5 分鐘更新（失敗不提示、維持上次的資料）；更新之間檢視開著時的資料停在上次抓取的時間。
- 我的單（GitLab）：選單的 `⌘R`、`⌘↩`、`⌥⌘C` 在 GitLab 關著時也會攔下按鍵（停用的選單項目仍會攔下快捷鍵），Ghostty 自訂 keybind 用到這三組時收不到。
- 我的單（GitLab）：明文 http 只支援區域網路的 IP 位址、`.local` 與不帶點的主機名稱（App Transport Security 設定 `NSAllowsLocalNetworking`），其他網址請用 https。
- 我的單（GitLab）：拒絕 macOS 的區域網路權限，也會擋住 Splex 終端機裡的程式（例如 ssh）連區域網路。
- 我的單：每個來源 100 筆上限是全域的（GitHub 的 100 筆含 PR），單很多時可能漏單。
- 我的單：repo 改名或搬家後，origin 還是舊路徑時對不上（請更新 origin）。
- 我的單：fork 工作流程（issue 在 upstream）不會顯示 upstream 的單。
- 我的單（GitHub）：gh 只支援 Homebrew 與 MacPorts 的安裝路徑；`GH_CONFIG_DIR`、`XDG_CONFIG_HOME` 自訂設定位置不支援；不支援 GitHub Enterprise。
- 我的單（GitHub）：「留過言的單」是靠 GitHub 的訂閱判斷的：手動取消訂閱的單不會出現，沒留言但按了訂閱的單會出現；GitLab 來源沒有這一類，只列指派給你或你開的單。
- 我的單（GitHub）：組織開了 OAuth App 存取限制又沒核准 GitHub CLI 時，該組織的單可能不會出現（未證實）。
- 單元測試以 Test Host 方式執行，測試期間 Splex.app 會啟動但不開視窗；整合測試會建立不顯示的視窗。

## 單據交給 Bot
- 舊版可以開啟附有單據的對話。用舊版重新儲存 `bots.json` 會移除單據關聯，訊息文字仍保留。升回新版後，明細找不到這些舊對話的交辦紀錄。從對話按「再試一次」時，該則訊息會依一般訊息的規則自動更新記憶。
- 小組依單據派工時，合併訊息可能包含單據文字。合併前請檢視訊息，再確認提交。

## 行為說明（libghostty 既有行為，非 Splex 錯誤）

- 指定 `TerminalSessionConfiguration.command` 時，指令結束後畫面會保留，按任意鍵才關閉（libghostty 對嵌入式 `command` 強制 `wait-after-command`）。
- Shell 執行不到 250ms（`abnormal-command-exit-runtime`）就結束時，會被視為異常結束，只顯示錯誤訊息、不關閉視窗。
- 子程序的 `TERM_PROGRAM` 為 `ghostty`（libghostty 設定），而不是 `Splex`。若之後要讓程式辨識 Splex，可透過 `TerminalSessionConfiguration.environment` 覆蓋。

## 尚未人工驗證的項目

以下項目已實作，但自動化測試與本次實機驗證都沒有涵蓋，需要人工測試：

- Workspace：以鍵盤按 ⌘N、⌘1~9、⌃⌘[ / ⌃⌘] 切換（已驗證以選單、Sidebar 按鈕、⇧⌘R、⌘D、⌘Q 操作）
- Sidebar 右鍵選單、方向鍵切換後按 Return 回到終端機
- 拖曳分隔線調整比例；Tab 列的切換、關閉與「＋」按鈕
- 關閉有前景程序的窗格 / Tab 時的確認對話框
- 輸入法組字（注音、日文、韓文）：候選字視窗位置、組字中按 Backspace / Esc
- 滑鼠拖曳選取文字後 ⌘C；雙擊、三擊選取
- 觸控板慣性捲動、`vim` / `less` 等全螢幕程式的捲動與滑鼠模式
- 貼上含換行的文字時的確認對話框
- 視窗在不同 DPI 的外接螢幕間移動
- 狀態列固定 24pt 高，避免出現重新啟動按鈕時終端機被迫重新調整大小（已有測試）。
- 從 Finder 實際拖放圖片到 Claude Code（拖放到終端機的路徑轉換已有整合測試）
- 新版主畫面：Sidebar 選取列的反白配色、Tab 關閉按鈕滑鼠移入顯示、Inspector 側欄材質、Focus Mode 的動畫與焦點（狀態切換已有 UI 整合測試）
- 版面視覺檢查：`impeccable detect` 不支援原生 Swift，無法自動檢查間距與字級，只能人工或以 View Debugger 確認
- Workspace 設定 sheet：實際的版面外觀、Tab 鍵在欄位間移動、「選擇…」目錄面板、勾選／取消關聯 Project（儲存與格式錯誤流程已有 UI 整合測試）
- 版面操作：⌥⌘ / ⌃⌘ + 方向鍵、⌃⌘=、⇧⌘↩ 的實際按鍵操作與非作用中窗格變暗的視覺效果（規則已有單元測試，變暗與放大的 View 狀態已有整合測試）
- 「需要注意」：實際由 Claude Code 觸發通知、Sidebar ● 與通知內容顯示、Dock 數量與跳動、⇧⌘U 跳轉（規則已有單元測試，BEL / OSC 9 轉換已有整合測試）
