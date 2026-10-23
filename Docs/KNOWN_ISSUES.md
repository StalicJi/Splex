# 已知問題與限制

最後更新：2026-10-15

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
- 剪貼簿只支援純文字（`text/plain`），不支援圖片等其他格式；從 Finder 拷貝的檔案用 ⌘V 無法貼上成路徑（改用拖放）。在 Claude Code 中貼上剪貼簿圖片請用 Ctrl+V，由 Claude Code 自行讀取系統剪貼簿。
- 終端機區域沒有右鍵選單；沒有 Terminal Inspector、設定介面（設定沿用 `~/.config/ghostty/config`）。
- 沒有 App 圖示與 About 視窗的客製內容。
- Ghostty 設定檔中的 `new_tab`、`new_split`、`goto_split`、`resize_split`、`equalize_splits`、`toggle_split_zoom`、`close_tab` 會轉給 Workspace 處理；`new_window`、`goto_tab` 尚未支援。

## Workspace 系統的限制

- App 結束後終端機程序一定會結束，重新開啟只能還原版面並重新啟動 Session，無法接回原本的程序（見 `WORKSPACE_LIFECYCLE.md`）。
- Shell 自行結束（`exit`）時窗格直接移除，所以 `exited` 狀態不會保留在版面上。
- `unfocused-split-opacity` / `unfocused-split-fill` 只在 App 啟動時讀取一次，修改 Ghostty 設定檔後需要重新開啟 Splex。
- 放大窗格時沒有其他窗格的縮圖或數量提示，只在內容區標頭顯示「已放大窗格」。
- 「需要注意」提示只存在執行期間，不寫入 `workspaces.json`；App 不在前景時另外發送 macOS 系統通知（可在設定視窗關閉）。
- 正在看的終端機（作用中 App、選取的 Workspace 與 Tab 的作用中窗格）響鈴時不標示，只發出系統提示音。
- 環境變數以明文存在 `workspaces.json`，不適合放密碼或 token；之後可考慮改存 Keychain。
- 環境變數存檔後，註解與空行不會保留（內部以 dictionary 儲存）。
- 沒有獨立的 Project 管理畫面；Project 只能從關聯它的 Workspace 設定中編輯。
- Quick Access 的 Worktrees 可以開啟既有的 worktree；建立與刪除 worktree 只透過任務（新任務、合併、丟棄）。需要系統有 `/usr/bin/git`。
- 任務的啟動指令透過 `"${SHELL:-/bin/zsh}" -lic` 執行 claude；登入 shell 是 fish 等不支援這組參數的 shell 時無法啟動。任務 Workspace 最後的 shell 結束時，窗格會停在 libghostty 的「按任意鍵關閉」畫面。
- 任務紀錄（`tasks.json`）無法讀取時只記錄 log 並改用空白紀錄，原檔會備份；已建立的 worktree 與 `task/` branch 需要手動清理。
- Inspector 的 Agent 狀態只涵蓋 Claude Code 與 Codex；其他 AI CLI 或讀不到狀態時，卡片內只有一行說明。
- Focus Mode 與 Inspector 的展開狀態不會保存，重新開啟 App 時回到預設（Inspector 收起）。
- 整合測試在系統忙碌時偶爾會等待逾時而失敗（曾出現一次 2 個失敗、耗時 52 秒，重跑即通過）。
- 刪除 Workspace 不會刪除它參照的 Project；沒有任何 Workspace 參照的 Project 目前會留在設定檔中。
- `lastActivityAt` 只在終端機標題或目錄改變時更新，不代表真正的輸出活動。
- 選單指令需要 Splex 是作用中的 App（有 key window）才會生效。這是 macOS 的標準行為；從背景送出按鍵的自動化工具會無效。
- 單元測試以 Test Host 方式執行，測試期間 Splex.app 會啟動但不開視窗；整合測試會建立不顯示的視窗。

## 行為說明（libghostty 既有行為，非 Splex 錯誤）

- 指定 `TerminalSessionConfiguration.command` 時，指令結束後畫面會保留，按任意鍵才關閉（libghostty 對嵌入式 `command` 強制 `wait-after-command`）。
- Shell 執行不到 250ms（`abnormal-command-exit-runtime`）就結束時，會被視為異常結束，只顯示錯誤訊息、不關閉視窗。
- 子程序的 `TERM_PROGRAM` 為 `ghostty`（libghostty 設定），而不是 `Splex`。若之後要讓程式辨識 Splex，可透過 `TerminalSessionConfiguration.environment` 覆蓋。

## 尚未人工驗證的項目

以下項目已實作，但自動化測試與本次實機驗證都沒有涵蓋，需要人工測試：

- Workspace：以鍵盤按 ⌘N、⌘1~9、⌃⌘[ / ⌃⌘] 切換（已驗證以選單、Sidebar 按鈕、⌘⇧R、⌘D、⌘Q 操作）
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
- 版面操作：⌘⌥ / ⌘⌃ + 方向鍵、⌘⌃=、⌘⇧↩ 的實際按鍵操作與非作用中窗格變暗的視覺效果（規則已有單元測試，變暗與放大的 View 狀態已有整合測試）
- 「需要注意」：實際由 Claude Code 觸發通知、Sidebar ● 與通知內容顯示、Dock 數量與跳動、⌘⇧U 跳轉（規則已有單元測試，BEL / OSC 9 轉換已有整合測試）
