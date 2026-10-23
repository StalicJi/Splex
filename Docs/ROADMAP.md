# Splex 路線圖

## Phase 1：Terminal MVP（目前階段）

| 項目 | 狀態 |
|---|---|
| 原生 AppKit 視窗 + 內嵌 libghostty 終端機 | 完成 |
| 啟動使用者預設登入 Shell、PATH 相容 | 完成 |
| 鍵盤輸入（含 IME）、滑鼠選取與捲動 | 完成 |
| 複製、貼上、全選；不安全貼上確認 | 完成 |
| 視窗縮放同步終端機尺寸 | 完成 |
| Shell 結束關閉視窗、結束 App 時釋放資源 | 完成 |
| 可重現的 GhosttyKit 建置（固定 commit + Zig 版本 + SHA256） | 完成 |
| 單元測試與整合測試 | 完成 |

收尾工作（建議在 Phase 2 前處理）：見 [KNOWN_ISSUES.md](KNOWN_ISSUES.md) 中標示「Phase 1 收尾」的項目。

## Phase 2：工作區與多終端機

| 項目 | 狀態 |
|---|---|
| Workspace 模型、Project 參照、持久化與還原 | 完成 |
| Tabs | 完成 |
| 水平 / 垂直 Split（`NEW_SPLIT`、`GOTO_SPLIT` previous / next） | 完成 |
| Sidebar | 完成 |
| 內建快捷鍵 | 完成（自訂快捷鍵介面延後） |
| 依方向切換、`RESIZE_SPLIT`、`EQUALIZE_SPLITS`、zoom | 未完成 |
| 新視窗（`NEW_WINDOW`） | 延後（目前為單一主視窗） |

Workspace 的後續規劃見 [WORKSPACE_ROADMAP.md](WORKSPACE_ROADMAP.md)。

## Phase 3：AI 開發工作流程

- Claude Code Session 偵測（前景程序 pid、終端機標題、畫面內容）
- Agent 狀態顯示（執行中、等待輸入、完成）
- Git Worktree Manager：為每個 Agent 建立獨立 worktree 與終端機
- CLI / Unix Socket API：開任務、列出、查狀態、等待（完成）；送出指令、讀取輸出留待之後

## Phase 4：進階管理

- Agent 狀態：讀 Claude Code 內建的狀態檔與對話紀錄，顯示忙碌／等你／子代理，不需要 mod 或 hook；Codex 讀 `~/.codex/state_N.sqlite` 與對話紀錄，顯示忙碌／閒置／子代理與回答完成（沒有等授權事件，WAIT 靠 Codex 自己的通知；同目錄有好幾個 Codex 時不猜）
- Token Usage Analytics
- Session Restore（重新啟動後還原工作區、工作目錄與指令）
- Project Knowledge Base
