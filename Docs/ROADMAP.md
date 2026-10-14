# DevMux 路線圖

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

- Workspace 模型：一個視窗內管理多個 TerminalSession
- Tabs
- 水平 / 垂直 Split（處理 libghostty 的 `NEW_SPLIT`、`GOTO_SPLIT`、`RESIZE_SPLIT` 等 action）
- Sidebar（工作區與 Session 清單）
- 快捷鍵系統與設定
- 新視窗（`NEW_WINDOW` action）

架構準備：`GhosttyTerminalSession.handle(action:)` 目前把這些 action 交回 libghostty 預設處理，屆時改為透過 delegate 交給 Workspace 層。

## Phase 3：AI 開發工作流程

- Claude Code Session 偵測（前景程序 pid、終端機標題、畫面內容）
- Agent 狀態顯示（執行中、等待輸入、完成）
- Git Worktree Manager：為每個 Agent 建立獨立 worktree 與終端機
- CLI / Unix Socket API：從外部建立 Session、送出指令、讀取輸出

## Phase 4：進階管理

- Agent Supervisor：多 Agent 協調與監控
- Token Usage Analytics
- Session Restore（重新啟動後還原工作區、工作目錄與指令）
- Project Knowledge Base
