# 任務一條龍設計

日期：2026-10-18
狀態：已實作（實作計畫 `Docs/plans/2026-10-18-task-pipeline.md`）

## 1. 目的

把「交給 AI agent 一件事」從開工到收尾做成 Splex 裡的一條流程：建任務 → 自動建 worktree 與 branch → 開 Workspace 跑 claude → 在 Splex 內審 diff → squash 合併或丟棄 → 清掉 worktree 與 branch。

和其他終端機的差別在於整段串起來：Ghostty、iTerm2 只提供終端機；以 agent 為主的工具多半只做其中一段（平行開 worktree、或只做通知）。Splex 已經有 Workspace、「需要注意」提示、系統通知、Agent 狀態與 Git diff 檢視器，這份設計把它們接成一條線。

對應 `WORKSPACE_ARCHITECTURE.md` 第 8 節預留的 Mission：任務是獨立模組，讀取 `WorkspaceManager` 的資料，`WorkspaceModel` 不依賴任務型別。

**成功標準**

- 按 ⇧⌘N 填名稱與描述，送出後幾秒內切到新的 Workspace，claude 已經在 worktree 裡帶著任務描述開始工作。
- 同時跑多個任務，每個任務在 Sidebar 都看得到狀態；claude 停下來時照現有方式提醒。
- 不離開 Splex 就能看完任務對基底 branch 的全部修改（含未 commit 的檔案），一鍵 squash 合併或丟棄。
- 收尾後不留下 worktree、branch、Workspace 或任務紀錄；失敗時留下可重試的狀態，不會默默殘留。
- 使用者平常留在主工作目錄、尚未 commit 的修改，在合併過程中不被動到。

## 2. 範圍

**包含**

- 建任務表單、`git worktree add`、建立 Workspace 並以任務描述啟動 claude。
- 任務列（任務 Workspace 內容區上方的狀態列）與 Sidebar 的任務狀態。
- 審閱畫面：比較基底與 worktree 目前內容，沿用 Git 歷史的「變更」分頁元件。
- 本機 squash 合併回基底 branch、丟棄、清理，以及失敗時的回復與重試。
- 任務紀錄持久化（`tasks.json`），重開 App 後接續。

**不包含**

- push、開 Pull Request、追蹤遠端狀態；push 仍由使用者自己做。
- 自動判斷任務完成：claude 停下來只提示，進入審閱一律由使用者按「審閱」。
- 以 CLI 讓 claude 自己宣告完成（之後做 `splex` CLI 時再接）。
- claude 以外的 agent（Codex、Copilot）；啟動指令先固定為 claude。
- 自動解衝突；有衝突時交給使用者或請 claude 在 worktree 內 rebase。
- 任務總覽畫面（Mission Control）。

## 3. 生命週期

```
建立中 ──成功──▶ 進行中 ──按「審閱」──▶ 審閱中 ──合併──▶ 清理 ──▶（移除紀錄）
   │                ▲                     │
   失敗：倒序回復     └────「繼續修改」──────┤
   不留下紀錄                              └──丟棄──▶ 清理 ──▶（移除紀錄）

清理任一步失敗 ──▶ 清理未完成（可重試）
worktree 或任務 branch 不見 ──▶ 遺失（只能丟棄）
```

| 狀態 | 意義 | 可做的事 |
|---|---|---|
| `working`（進行中） | Workspace 開著，claude 在 worktree 裡工作 | 審閱、丟棄 |
| `reviewing`（審閱中） | 顯示審閱畫面；claude 仍在背景，可以隨時回去 | 繼續修改、合併、丟棄 |
| `cleanupFailed`（清理未完成） | 合併或丟棄已決定，清理沒做完；記錄失敗的步驟與錯誤訊息 | 重試清理 |
| `missing`（遺失） | 啟動或操作時發現 worktree 目錄或任務 branch 不存在 | 丟棄 |

「建立中」只存在於建立流程的執行期間，不寫入 `tasks.json`；建立失敗時不留下紀錄。

claude 停下來等回覆時，沿用現有的「需要注意」提示、系統通知與 Agent 狀態，任務狀態不因此改變。

## 4. 介面與互動

### 4.1 入口

- Workspace 選單新增「新任務…」，快捷鍵 ⇧⌘N（⌘N 是「新增 Workspace…」，⇧⌘N 目前未使用）。
- Sidebar Quick Access 新增「新任務」按鈕。
- Worktrees 選單最後一行原本是停用的「建立新的 worktree 尚未支援」，直接移除；Worktrees 選單只列既有的 worktree，不再放「新任務…」，避免和 Quick Access 按鈕重複。

### 4.2 建任務表單（sheet）

| 欄位 | 預設與規則 |
|---|---|
| Repository | 作用中終端機所在目錄的 repo（與狀態列、Git 歷史相同的判斷方式）；不在 repo 裡時為空，必須選一個 |
| 基底 branch | 該 repo 主工作目錄目前所在的 branch；下拉選單可改選其他本機 branch |
| 名稱 | 必填。下方即時預覽 branch 名稱與 worktree 路徑；branch 已存在或路徑已存在時在欄位下方提示，不能送出 |
| 任務描述 | 必填，多行。Return 換行，⌘Return 送出 |

- slug 規則：名稱轉小寫，英數字以外的字元換成 `-`，連續的 `-` 合併、去掉頭尾，最長 40 字元；結果是空字串（例如名稱全是中文）時改用 `yyyyMMdd-N`（N 為當天第幾個任務）。
- branch：`task/<slug>`。
- worktree 路徑：`<repo 上一層>/<repo 資料夾名稱>.worktrees/<slug>`。放在 repo 外面，git status、建置工具、Spotlight 範圍都不會掃到。
- 送出後 sheet 顯示進度，完成才關閉；失敗時留在 sheet 顯示 git 的錯誤訊息，欄位內容保留。

### 4.3 任務列與 Sidebar

- 任務 Workspace 的內容區最上方（Tab 列之上）多一條 28pt 的任務列：任務名稱、`task/<slug> ← <基底>`、狀態文字；右側主要按鈕在進行中是「審閱」，審閱中是「繼續修改」；「丟棄…」放在列尾的更多選單。清理未完成時顯示錯誤訊息與「重試清理」。
- Sidebar 該列的第二行（原本顯示 branch）改顯示任務狀態，例如「任務 · 進行中」。WAIT 時仍優先顯示通知摘要，規則與現在相同。
- 任務 Workspace 的「刪除 Workspace…」改成走「丟棄任務…」流程，避免只刪掉 Workspace、留下 worktree 與 branch。
- Focus Mode 時隱藏任務列，與 Tab 列相同。

### 4.4 審閱畫面

- 和 Git 歷史一樣蓋在終端機區域上：終端機隱藏但不 resize，claude 照常在背景執行。審閱與 Git 歷史互斥，開一個就關另一個。
- 摘要列：

  ```
  修改 12 個檔案  +340 −58  ·  main 已前進 3 個 commit   [重新整理]   [繼續修改] [丟棄…] [合併…]
  ```

- 下方沿用 Git 歷史的「變更」分頁：檔案樹與搜尋、diff 檢視器、逐檔／全部、並排／單欄、長行水平捲動。
- 比較範圍：`git merge-base <基底> HEAD` 對上 worktree 目前的檔案內容，包含任務 branch 上已 commit、尚未 commit、以及尚未追蹤（未被 ignore）的檔案。也就是之後 squash 進基底的全部內容；基底在建任務後新增的 commit 不會混進來，只在摘要列顯示「已前進 N 個 commit」。
- 不自動輪詢；進入審閱與按「重新整理」（⌘R）時才重新讀取。
- Esc 等同「繼續修改」。

## 5. 合併、丟棄與清理

### 5.1 合併（squash）

| 步驟 | 動作 | 擋下或失敗時 |
|---|---|---|
| 1. 檢查主工作目錄 | 主工作目錄必須停在基底 branch；暫存區（index）必須是空的 | 擋下並說明原因，不做任何修改。暫存區有內容會被混進 squash commit，所以不允許 |
| 2. 檢查重疊 | 主工作目錄裡尚未暫存的修改與尚未追蹤的檔案，不能和任務修改或新增的檔案是同一個路徑 | 擋下並列出重疊的檔案。沒有重疊時這些修改原封不動保留 |
| 3. 收齊修改 | worktree 有尚未 commit 或尚未追蹤的檔案時，在任務 branch 上 `git add -A` 並 commit（訊息 `Splex: 合併前收齊 <名稱> 的修改`） | 失敗時停止，任務留在審閱中 |
| 4. squash | 在主工作目錄執行 `git merge --squash task/<slug>` | 有衝突時執行 `git reset --merge` 還原（使用者原本未暫存的修改不受影響），列出衝突檔案，建議請 claude 在 worktree 內 rebase 到最新的基底；任務留在審閱中 |
| 5. commit 訊息 | sheet 預填：第一行為任務名稱，空一行後是任務描述；可修改 | 取消時只還原 squash 改到的路徑（別人在這期間暫存或修改的其他檔案不動；同一個檔案又被改過時整個不還原並說明），任務留在審閱中 |
| 6. commit | `git commit -F <訊息檔>` | 失敗（例如 pre-commit hook 拒絕）時顯示輸出，照步驟 5 還原，任務留在審閱中 |
| 7. 清理 | 見 5.3 | 見 5.3 |

步驟 1、2 在按下「合併…」時就先檢查，通過才開始寫入。

### 5.2 丟棄

確認對話框列出會刪除的內容：任務 branch 上相對基底有幾個 commit、worktree 裡有幾個尚未 commit 的檔案、worktree 路徑。確認後直接清理（5.3）。

### 5.3 清理（合併與丟棄共用）

1. 結束任務的所有終端機並刪除它的 Workspace（`WorkspaceManager.deleteWorkspace`；前面已經確認過，不再顯示「有執行中的終端機」警告）。
2. `git worktree remove --force <路徑>`；目錄已不存在時改用 `git worktree prune`。
3. `git branch -D task/<slug>`；branch 已不存在時略過。
4. 刪除任務紀錄。

任一步失敗：已完成的合併不回復；任務改為 `cleanupFailed`，記錄失敗的步驟與錯誤訊息，在任務列與 Sidebar 提供「重試清理」，重試時從失敗的步驟繼續。Workspace 已不存在的任務（`cleanupFailed` 或 `missing`）改顯示在 Sidebar 底部的任務區（只有存在這類任務時才出現）。

清理一直失敗（例如主 repo 已被搬走）時的出口：`cleanupFailed` 與 `missing` 的任務提供「移除紀錄…」，確認框列出需要手動移除的 branch 與 worktree 資料夾，確認後只刪除任務紀錄。

合併進行中（squash 已放進暫存區、commit 訊息 sheet 尚未結束）時，同一個任務的丟棄、重試清理、再次合併都會被拒絕。commit 失敗或取消時還原 squash 若也失敗，明確告知主工作目錄仍留著 squash 的暫存內容，並附上 git 的輸出。

建任務途中可以取消：中止 git 子程序，倒序移除這次建出的 worktree 與 branch。

## 6. 架構

相依方向維持 `UI → Workspace`，Workspace 層不 import AppKit。任務模組依賴 `WorkspaceManager`，`WorkspaceManager` 與 `WorkspaceModel` 不知道任務存在。

### 6.1 Workspace 層

| 型別 | 職責 |
|---|---|
| `TaskModel`、`TaskID`、`TaskState` | 任務紀錄：名稱、描述、`repositoryRoot`、`baseBranch`、`baseCommit`、`branch`、`worktreePath`、`workspaceID`、狀態、建立時間；`cleanupFailed` 附帶失敗步驟與錯誤訊息 |
| `TaskRepository` | `tasks.json` 的讀寫，和 `workspaces.json` 同一個資料夾（`~/Library/Application Support/<bundle id>/`），沿用 `WorkspaceRepository` 的原子寫入、損毀備份與 `schemaVersion` |
| `TaskGit`（protocol）＋ `TaskGitCLI` | 任務需要的 git 寫入與查詢：建 worktree、狀態檢查、變更清單與單檔 diff、收齊修改、squash、還原、commit、移除 worktree、刪 branch。用 `GitCommandRunner` 執行；寫入指令不設 `GIT_OPTIONAL_LOCKS=0` |
| `TaskManager` | 對外唯一入口：`create`、`startReview`、`resumeWork`、`checkMerge`、`merge`、`discard`、`retryCleanup`。內部負責狀態轉換、失敗回復與清理順序，呼叫 `TaskGit` 與 `WorkspaceManager`；以 `onChange` 通知 UI |
| `TaskSlug` | 名稱轉 slug、branch 名稱與 worktree 路徑 |

`GitChangesPane` 的小重構：目前吃「一個 commit＋`GitRepository`」。改成依賴只有兩個方法的協定（列出變更檔案、取得單檔 diff），Git 歷史的 commit 與任務審閱各自實作。Git 歷史行為不變。

### 6.2 UI 層

| 型別 | 職責 |
|---|---|
| `NewTaskSheet` | 建任務表單與進度、錯誤顯示 |
| `TaskBarView` | 任務列 |
| `TaskReviewViewController` | 審閱畫面：摘要列＋`GitChangesPane` |
| `TaskMergeSheet` | commit 訊息編輯與合併進度 |
| 既有檔案的修改 | `MainMenu`（新任務）、`WorkspaceSidebarViewController`（Quick Access 按鈕、Worktrees 選單、任務狀態行、刪除改走丟棄、清理未完成區）、`WorkspaceContentViewController`（任務列、審閱覆蓋層，與 Git 歷史互斥）、`MainWindowController`（選單指令、`TaskManager` 的變更通知） |

## 7. 資料流

**建立**

1. 驗證名稱、slug、branch 與路徑不存在。
2. `git -C <repo> worktree add -b task/<slug> <worktreePath> <baseCommit>`。
3. `WorkspaceManager.createWorkspace(name:workingDirectory:linkToProject: false)`；不關聯 Project，避免和主 repo 的 Workspace 共用環境變數。
4. 第一個終端機的設定：`environment["SPLEX_TASK_PROMPT"] = 任務描述`，`command = exec "${SHELL:-/bin/zsh}" -lic 'claude -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'`。用環境變數傳描述，不必處理引號與換行；`--` 讓以 `-` 開頭的描述（例如 Markdown 清單）不被當成 claude 的選項；claude 結束後留在 worktree 的 shell，不會停在 libghostty「按任意鍵關閉」的畫面。libghostty 以 `/bin/sh -c` 執行帶參數的 command，而從 Finder 開啟的 App 的 PATH 不含 `~/.local/bin`、Homebrew 等路徑，所以先進入使用者的登入互動 shell（`-lic`）讀取 `.zprofile`／`.zshrc` 再執行 claude。
5. 寫入 `tasks.json`，切到新的 Workspace。

失敗時倒序回復已完成的步驟：刪 Workspace → `git worktree remove --force` → `git branch -D`，不留下紀錄。

**啟動 App**

讀 `tasks.json` 後逐筆檢查 `working` 與 `reviewing` 的任務：Workspace 不在、worktree 目錄不在或任務 branch 不在時標成 `missing`。`cleanupFailed` 的任務不檢查，Workspace 本來就可能已刪除；重開後一律回到 `working`，不自動打開審閱畫面。終端機不會自動重新啟動，沿用現有「經使用者同意才重新啟動」的規則；重新啟動時只開 shell，不再帶任務描述啟動 claude。

## 8. 錯誤處理與邊界情況

| 情況 | 處理 |
|---|---|
| 作用中終端機不在 repo 裡 | 表單的 Repository 為空，必須選一個才能送出 |
| 基底 branch 在合併前被刪除 | 合併 sheet 讓使用者改選要合進的 branch |
| 使用者在任務 worktree 裡自己切換了 branch | 審閱與合併以紀錄中的 `task/<slug>` 為準；worktree 的 HEAD 不是它時擋下合併並說明 |
| 合併時 claude 仍在執行 | 合併確認時提示「會結束這個任務的終端機」 |
| repo 有 submodule 或 LFS | 不特別處理；`git worktree add` 的行為與命令列相同，風險列在第 11 節 |
| git 執行失敗 | 顯示 git 的 stderr（`LC_ALL=C`，英文原文），不翻譯、不吞掉 |

## 9. 測試策略

- **`TaskGitCLI`**：在暫存資料夾建立真的 git repo（專案已依賴 `/usr/bin/git`），實際跑 worktree add、變更清單（含未追蹤檔案）、收齊修改、squash、衝突與 `reset --merge` 還原、主工作目錄有未暫存修改時的重疊判斷、清理與 prune。
- **`TaskManager`**：用假的 `TaskGit` 與假引擎的 `WorkspaceManager`，測狀態轉換、建立失敗的倒序回復、清理在每一步失敗時的 `cleanupFailed` 與從失敗步驟重試、啟動時的 `missing` 判斷。
- **`TaskSlug`**：英文、中文、符號、長度上限、重複名稱。
- **`TaskRepository`**：存讀、損毀檔備份、`schemaVersion`。
- **UI**：比照 `MainWindowLayoutTests`，測表單送出與錯誤顯示、任務列按鈕隨狀態切換、審閱與 Git 歷史互斥且終端機不 resize、刪除任務 Workspace 改走丟棄。
- **回歸**：`GitHistoryViewTests` 全部通過，確認 `GitChangesPane` 重構不影響 Git 歷史。

## 10. 預設值

| 項目 | 值 |
|---|---|
| branch 前綴 | `task/` |
| worktree 位置 | `<repo 上一層>/<repo 名稱>.worktrees/<slug>` |
| slug 長度上限 | 40 字元 |
| 啟動指令 | `exec "${SHELL:-/bin/zsh}" -lic 'claude -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'` |
| 合併方式 | 本機 `git merge --squash` 後 commit |
| 快捷鍵 | 新任務 ⇧⌘N；審閱中重新整理 ⌘R、Esc 繼續修改 |

## 11. 風險與待驗證事項

- `claude "<prompt>"` 以位置參數帶入第一個 prompt 並進入互動模式：已由 `claude --help`（`Usage: claude [options] [command] [prompt]`，預設啟動互動模式）確認，2026-10-18。
- 啟動指令的 PATH 與 prompt 傳遞：以 `env -i` 只留 `PATH=/usr/bin:/bin` 模擬 Finder 啟動，直接 `/bin/sh -c` 找不到 claude；改用 `-lic` 後找得到，含引號、`$`、反引號、換行的 prompt 逐字相同，2026-10-18。使用者在最後的 shell 裡 `exit` 時，窗格會停在 libghostty 的「按任意鍵關閉」畫面（嵌入式 command 的固定行為），與一般窗格直接關閉不同，可接受。
- `git merge --squash` 在主工作目錄有未暫存修改時，git 只在會覆蓋到的檔案才拒絕；第 5.1 節步驟 2 的重疊檢查要和 git 的判斷一致，用實際 repo 測試確認。
- 大型 repo 的 `git worktree add` 可能要幾秒到幾十秒；表單需要顯示進度，取消時要能結束子程序並回復。
- 有 submodule、Git LFS 或 sparse checkout 的 repo 未驗證。
