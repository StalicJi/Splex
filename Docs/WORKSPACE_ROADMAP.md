# Workspace 路線圖

## 已完成（Workspace Management System 第一版）

- 多個 Workspace：建立、切換、重新命名、關閉（結束終端機但保留版面）、刪除（有執行中終端機時警告）
- Project 參照（同目錄的 Workspace 共用同一個 Project）
- Tab 與水平 / 垂直分割，分隔線可拖曳
- Sidebar：清單、右鍵選單、鍵盤操作；標頭顯示目錄、Git branch、執行中數量
- Session 生命週期狀態（created / starting / running / exited / failed / terminated）
- JSON 持久化：原子寫入、損毀檔備份、版本號與遷移機制
- 重新開啟 App 時還原版面並啟動上次仍在執行的 Session。目錄消失時會改用替代目錄。
- CLI 開啟的 Claude Code 背景工作會跨 App 重啟保留，可用 attach 接回。詳見 [Workspace 與 Session 生命週期](WORKSPACE_LIFECYCLE.md)。
- 快捷鍵與選單
- 「需要注意」提示：BEL / 桌面通知（OSC 9 / 777）→ Sidebar 與 Tab 標示 ●、Dock 數量，⌘⇧U 跳到最新一筆
- 版面操作補強：依方向選擇窗格、移動分隔線、平均分配、放大窗格、非作用中窗格變暗
- Workspace / Project 設定編輯：名稱、工作目錄、預設指令、環境變數、Project 關聯與共用環境變數
- 主畫面改版：工具列、Sidebar 新樣式與 Quick Access（Projects / Worktrees）、標頭與狀態列、右側 Inspector（佔位）、Focus Mode

## 下一步（建議順序）

1. **補齊人工驗收項目**（見 `KNOWN_ISSUES.md`）：快捷鍵、右鍵選單、拖曳分隔線、Tab 列與新版主畫面的實際操作。
2. ~~**Sidebar 拖曳排序、Tab 改名**~~：已完成。Tab 改名可從選單列「終端機 > 重新命名 Tab…」、Tab 右鍵選單或雙擊 Tab 進入，清空名稱恢復顯示終端機標題。
3. **Inspector 擴充**：Claude Code 等 Agent 狀態偵測、Git diff 摘要。
4. ~~**Git Worktree 建立**~~：已由任務完成（見 `Docs/specs/2026-10-18-task-pipeline-design.md`）。

## Phase 3 以後

- **Mission Control**：Workspace 下的 Mission（AI Agent + Git Worktree + Sessions + Task State）。設計原則見 `WORKSPACE_ARCHITECTURE.md` 第 8 節。
- **Git Worktree Manager**：從 Workspace 建立 worktree，並自動開啟對應的終端機。
- **Claude Code Session 偵測與 Agent 狀態**：利用前景程序、終端機標題、`COMMAND_FINISHED` 事件。
- **CLI / Unix Socket API**：開任務、列出、查狀態、等待（完成；見 `Docs/specs/2026-10-23-agent-cli-design.md`）。以 `WorkspaceID` / `SessionID` 定址的建立 Workspace、送出指令、讀取輸出留待之後。
- **一般終端機重接**：研究 tmux 整合或 Persistent Session Host。詳見 [Workspace 與 Session 生命週期](WORKSPACE_LIFECYCLE.md#6-未來研究方向目前不實作)。
