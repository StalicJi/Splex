# 已知問題與限制

最後更新：2026-10-14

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

- 沒有 Tabs、Split、Sidebar、多視窗；關閉唯一的視窗會結束 App。
- 剪貼簿只支援純文字（`text/plain`），不支援圖片等其他格式；從 Finder 拷貝的檔案無法貼上成路徑。
- 沒有右鍵選單、搜尋、Terminal Inspector、設定介面（設定沿用 `~/.config/ghostty/config`）。
- 沒有 App 圖示與 About 視窗的客製內容。
- Ghostty 設定檔中的分頁、分割、新視窗等快捷鍵目前不會有作用（action 交回 libghostty 預設處理）。
- 單元測試以 Test Host 方式執行，測試期間 DevMux.app 會啟動但不開視窗；整合測試會建立不顯示的視窗。

## 行為說明（libghostty 既有行為，非 DevMux 錯誤）

- 指定 `TerminalSessionConfiguration.command` 時，指令結束後畫面會保留，按任意鍵才關閉（libghostty 對嵌入式 `command` 強制 `wait-after-command`）。
- Shell 執行不到 250ms（`abnormal-command-exit-runtime`）就結束時，會被視為異常結束，只顯示錯誤訊息、不關閉視窗。
- 子程序的 `TERM_PROGRAM` 為 `ghostty`（libghostty 設定），而不是 `DevMux`。若之後要讓程式辨識 DevMux，可透過 `TerminalSessionConfiguration.environment` 覆蓋。

## 尚未人工驗證的項目

以下項目已實作，但自動化測試與本次實機驗證都沒有涵蓋，需要人工測試：

- 輸入法組字（注音、日文、韓文）：候選字視窗位置、組字中按 Backspace / Esc
- 滑鼠拖曳選取文字後 ⌘C；雙擊、三擊選取
- 觸控板慣性捲動、`vim` / `less` 等全螢幕程式的捲動與滑鼠模式
- 貼上含換行的文字時的確認對話框
- 視窗在不同 DPI 的外接螢幕間移動
- 關閉仍有前景程序（例如執行中的 `vim`）的視窗時的確認對話框
- 執行中程序時按 ⌘Q 的確認對話框
