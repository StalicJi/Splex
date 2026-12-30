# Workspace 與 Session 生命週期

## 1. Session 狀態

Session 狀態來自實際的程序事件，不依賴 View 是否存在或可見。

| 狀態 | 意義 | 進入時機 |
|---|---|---|
| `created` | 已有設定，尚未啟動 | 建立 Pane 時；重新啟動前的新 Session |
| `starting` | 正在建立終端機與 Shell | 呼叫引擎 `makeSession` 期間 |
| `running` | Shell 程序執行中 | 引擎成功建立 Session |
| `exited` | Shell 程序自行結束 | 使用者輸入 `exit` 等，libghostty 回報 `processAlive = false` |
| `failed` | 啟動失敗 | 引擎拋出錯誤（原因記錄在 `failureReason`） |
| `terminated` | 被 Splex 結束 | 關閉 Pane / Tab、關閉或刪除 Workspace、結束 App |

```
created ──► starting ──► running ──► exited
                │            │
                ▼            └──────► terminated
              failed
```

補充：

- `exited` 的 Session 會連同 Pane 一起移除，與 Ghostty 的行為一致：輸入 `exit` 就關閉那個終端機。
- `terminated` 與 `failed` 的 Pane 會保留在版面上，顯示提示與「重新啟動」按鈕。
- 重新啟動會建立新的 `SessionID`，並沿用同一個 Pane。

## 2. 各種操作對程序的影響

| 操作 | 終端機 View | Shell 程序 | 模型 |
|---|---|---|---|
| 切換 Workspace / Tab | 隱藏，暫停繪製 | **繼續執行** | 只改選取狀態 |
| 視窗縮到最小、App 隱藏 | 不顯示 | **繼續執行** | 不變 |
| 重新命名 Workspace | 不變 | 不變 | 只改 `name`，ID 不變 |
| 關閉窗格（⌘W） | 移除 | 結束（前景有程序時先確認） | 移除 Pane 與 Session |
| 關閉 Tab（⌥⌘W） | 移除 | 結束（同上） | 移除 Tab |
| 關閉 Workspace（⌘⇧W） | 改顯示「未執行」 | 全部結束（同上） | 版面保留，Session 標記為 `terminated` |
| 刪除 Workspace | 移除 | 全部結束（有執行中的終端機時明確警告） | 移除 Workspace，不刪除任何檔案，也不刪除 Project |
| Shell 自行結束 | 移除 | 已結束 | 移除 Pane；Tab 空了就移除 Tab，Workspace 保留 |
| 結束 App（⌘Q） | — | 全部結束（前景有程序時先確認） | 標記 `terminated`、立即存檔 |

Workspace 是持續存在的工作情境：最後一個終端機關閉後，Workspace 仍然保留，並顯示「開啟終端機」。

## 3. App 結束與重新開啟

libghostty 在 macOS 上以 `/usr/bin/login` 包裝 Shell，PTY 由 Splex 持有。App 結束時，窗格的 Shell 和 attach client 都會結束（見 [Splex 架構](ARCHITECTURE.md)）。

| 行為 | 做法 |
|---|---|
| 還原版面 | 載入 Workspace、Tab、分割版面、選取狀態與 Session 資料 |
| 重啟終端機 | 上次結束或當掉時仍在執行的窗格，開啟 App 時會在原目錄啟動新的 Shell，並嘗試接回已記錄的 AI 對話 |
| 接回前景 Claude Code | 若已記下 `/cd` 換到的資料夾，重開後會從該資料夾接回同一段對話。進不去時，從窗格實際啟動的目錄接回。離開 Claude Code 後，登入 Shell 回到窗格實際啟動的目錄 |
| 接回背景 Claude Code | 只有 `splex task new`／`splex tab new` 開的 claude 會以 `claude --bg` 啟動，窗格使用 `claude attach`。App 結束後背景工作繼續跑，重開時先 attach，失敗才從窗格啟動的目錄以互動式 `claude --resume` 接回對話 |

Splex 從前景 attach 指令記下背景工作 ID 和對話 ID，換新的終端機 Session 時會一起帶過去。RUN、WAIT、IDLE 和最後回覆來自背景 worker 的登記檔與對話紀錄，worker 換 PID 後仍依同一個工作 ID 查詢。背景啟動失敗或無法解析工作 ID 時，直接開啟互動式 claude。

使用者關窗格、關 Tab、停止 Workspace 終端機或刪除 Workspace 時，Splex 對已辨識的背景工作執行 `claude stop`，對話仍可保留。停止失敗或逾時會記錄到系統記錄，窗格照常關閉。結束 App 時會儲存背景工作 ID，背景工作繼續執行。

這項整合依賴 Claude Code 2.1.358 的 `--bg` 輸出、背景登記檔與 attach 結束碼。Ctrl+Z 會離開 attach 回到 Shell，背景工作繼續，窗格狀態回到 Shell。← 會進入 Claude Code 的 agent 清單。Splex 重開後，原本的背景程序仍帶著上一輪的 `SPLEX_SESSION_TOKEN`，在其中執行 `splex task` 或 `splex tab` 會因舊憑證失效而被拒絕。

## 4. 工作目錄的決定規則

啟動或重新啟動 Session 時，依序使用第一個**仍存在**的目錄：

1. Session 最後回報的目錄（`lastWorkingDirectory`，需要 shell integration / OSC 7）。沒有回報時才使用 Session 啟動時的目錄（`configuration.workingDirectory`）
2. Workspace 目錄（`workingDirectory`）
3. 使用者家目錄

所以原本的目錄被刪除時不會崩潰，Pane 也會事先提示「這個目錄已不存在」。新 Tab 與新分割沿用目前作用中終端機的目錄。

Sidebar、Git 歷史和我的單以 Shell 的目錄為準。Claude Code 可能在另一個資料夾工作。

## 5. 資源清理

- 關閉終端機時，`TerminalSessionManager.terminate` 會呼叫 `TerminalSession.close()`，釋放 libghostty surface 並結束 Shell；`TerminalAreaView` 下次重繪時移除該 View。
- libghostty 的 close 回呼可能發生在它仍在使用 surface 的期間，因此 `GhosttyTerminalSession` 會延到下一輪 run loop 才通知上層，避免 use-after-free。
- 結束 App 的順序：`WorkspaceManager.prepareForTermination()` → 標記狀態並同步存檔 → `TerminalSessionManager.shutdown()` 結束所有 Session → 釋放引擎全域資源。

## 6. 未來研究方向（目前不實作）

- **tmux 整合**：Session 改在 tmux 內執行，App 結束後由 tmux server 保留程序，重新開啟時 attach。
- **Persistent Session Host**：由獨立的背景程序持有 PTY，Splex 透過 socket 連線。由於 libghostty 自己管理 PTY，這條路可能需要改用 `libghostty-vt`。
- **一般終端機重接**：未來可在 `SessionMetadata` 保存 tmux session 名稱等連線識別資訊。
