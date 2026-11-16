# Repo 主管 agent 設計

狀態：草稿（2026-11-16，待對抗審查與使用者審閱）

## 1. 目標

每個 repo 可以一鍵設定一個「主管 agent」：輪詢 GitLab 上白名單作者的新內容，分類成新需求／補充／討論／不清楚，排隊派給工作 agent，通過驗收後開 MR，人審 merge 後清理。主管的行為以預填規則提供，使用者可以修改。

### 1.1 使用者拍板的決定

| 題目 | 決定 |
|---|---|
| 執行模式 | 主管是主管 Workspace 裡的一個 claude，照說明檔跑；修改主管＝編輯規則與設定 |
| 檔案位置 | repo 外的主管資料夾 `~/SplexSupervisors/<repo>/` |
| 權限 | 預設允許清單（表單可改），清單外指令停下來等使用者 |
| 輪詢觸發 | Splex 定時敲門，主管窗格閒置才貼「執行一輪」 |
| 清理 | 主管呼叫 `splex task close`，Splex 確認 MR 已 merged 才清理 |
| 編輯介面 | 設定表單＋規則大文字框，可還原預設 |
| 輪詢來源 | issue 與 task（GitLab `/issues` 端點兩種都回傳）的本文與新留言、主管開的 MR 上的留言；label 過濾為選填，空白＝全部 |
| 驗收 | 沿用 Splex Project 檢查（build／測試） |
| worktree 初始化 | Project 層「初始化指令」＋ `SPLEX_TASK_PORT`，所有任務適用 |
| 卡住時 | 加 `blocked` label |

### 1.2 不做

- 不做 Splex 原生的分類或排程狀態機；判斷全交給主管 claude。
- 主管不能丟棄未 merge 的工作。
- 不自動 merge MR。

## 2. 架構與分工

```
主管 Workspace（cwd = ~/SplexSupervisors/<repo>/，歸在該 Project 群組、Sidebar 標「主管」）
  └ claude ← CLAUDE.md（固定短說明）→ 每輪重讀 RULES.md（規則）＋ supervisor.json（設定值）
       │  glab：讀 issue／task／MR 留言、回留言、改 label、開 MR
       │  splex task new／send／status／submit／close
       ▼
  工作任務（現有任務：worktree＋task/ branch＋Workspace）
       └ claude --settings <主管資料夾>/worker-settings.json
```

| 元件 | 負責 | 新增或沿用 |
|---|---|---|
| 主管資料夾 | `CLAUDE.md`（Splex 管、固定）、`RULES.md`（工作規則）、`supervisor.json`（表單值）、`.claude/settings.json`（主管允許清單）、`worker-settings.json`（工作 agent 允許清單）、`needs/`（需求單）、`state.json`（已處理留言、佇列、待送訊息） | 新增，由 Splex 產生 |
| 主管設定表單 | 見第 5 節 | 新增 |
| 定時敲門 | 每 N 分鐘檢查主管窗格，閒置才貼上並送出「執行一輪」 | 新增，參考 `ReviewFeedbackDelivery` 但要送出 Return |
| CLI 擴充 | `task status` 帶檢查結果；`task send`；`task submit`；`task close` | 新增，協定版本 2 → 3 |
| 並行上限 | Splex 強制：主管開的任務只算 `working`，`awaitingMerge` 不算；`task new` 與 `task send` 讓任務回到 `working` 時都要占名額；不計入既有 `cliTaskLimit`（5） | 新增 |
| worktree 初始化 | Project 設定「初始化指令」，建好 worktree 後、啟動 agent 前執行，帶 `SPLEX_TASK_PORT` | 新增，Project 層 |
| 驗收 | Project 檢查 | 沿用 |

**邊界原則：** 判斷（分類、措辭、要不要追問）交給主管；守門（並行上限、只能清理「送出的那一版」已 merge 的任務、只有開任務的主管 Workspace 能 `send`／`submit`／`close`、送出前檢查必須通過且對應目前程式碼）交給 Splex。

## 3. 一輪輪詢的資料流

Splex 貼「執行一輪」後，主管依 `RULES.md` 預設順序：

| 步驟 | 做什麼 | 讀寫 |
|---|---|---|
| 1. 讀狀態 | 讀 `supervisor.json`、`state.json` | 本機 |
| 2. 收新東西 | `glab api` 抓 `updated_after`＝上一輪時間減 5 分鐘緩衝的 issue／task（套用 label 過濾），以及自己開的 MR；只留白名單作者、留言 id 大於已處理、非系統留言、非主管自己留的 | GitLab 讀 |
| 3. 分類並處理 | 逐則處理，每則處理完立刻寫回 `state.json` | GitLab 寫、`needs/` |
| 4. 巡視工作任務 | 先投遞 `state.json` 裡待送的訊息（MR 意見優先於新工作）；再對每個工作任務 `splex task status`：agent 閒置且檢查通過 → 送出（第 4 節）；檢查失敗 → `task send` 錯誤，超過重試次數 → 加 `blocked` 並在原 issue 留言；在等使用者授權 → 跳過 | Splex CLI |
| 5. 派工 | 沒有待送訊息、且工作中任務數小於上限時，從 `queued` 依建立順序取；預估模組與進行中任務重疊就跳過、留到下一輪 | `splex task new` |
| 6. 收尾 | 對 `review` 中的任務 `splex task close`，被拒絕（未 merge）就略過 | Splex CLI |

**分類後的處理：**

| 分類 | 動作 |
|---|---|
| 不清楚 | 原處回留言發問，加 `needs-info`；之後的回覆當作補充重新判斷 |
| 補充（issue 留言） | 寫進 `needs/<iid>.md`；任務已在做 → `splex task send` 通知原 agent；還在排隊 → 只更新需求單 |
| 補充（MR 留言，MR 仍開著） | 同上，`task send` 讓任務從 `awaitingMerge` 回到 `working`；名額滿被拒時存成待送訊息，下一輪優先投遞 |
| MR 已 merge 之後的留言 | 不算補充，當成新需求處理（另開需求單與任務） |
| 新需求 | 建 `needs/<iid>.md`（frontmatter：來源、狀態、預估模組），加 `queued` |
| 討論 | 只記錄已讀 |

**防重複：**
- 主管留言都帶隱藏標記 `<!-- splex-supervisor reply-to:<留言id> -->`。glab 登入的是使用者本人帳號、而使用者在白名單內，沒有標記會把自己的回覆當成新需求。
- 回留言前先查是否已有同一個 `reply-to` 的留言；寫完 GitLab 但還沒寫回 `state.json` 就當掉時，下一輪不會重複回。

## 4. 任務狀態

`TaskState` 新增 `awaitingMerge`。`TaskModel` 新增 `port: Int?` 與 `submittedCommit: String?`（最近一次 `submit` push 出去的 HEAD）。舊的 `tasks.json` 沒有這些欄位也必須能讀。

```
            splex task new（主管開的，名額內）
                 ▼
   ┌──────► working ──── 檢查失敗 → task send 錯誤（仍 working）
   │             │ splex task submit（記下 submittedCommit）
   │             ▼
   │  task send  awaitingMerge ── task close 且有 sha＝submittedCommit 的 merged MR ──► 清理（沿用三步）
   └─（名額內）── │                                                                  失敗 → cleanupFailed（沿用）
                 └─ MR 被關閉但沒 merge → close 拒絕，留給使用者在 Splex 丟棄
```

**呼叫者授權：** `send`、`submit`、`close` 都要求呼叫者（`Requester.workspaceID`）等於任務 `origin.workspaceID`。綁 Workspace 而不綁窗格，是因為主管 claude 重開到新窗格時 `paneID` 會變。沒有 `origin` 的任務（手動建立）一律拒絕；使用者在 UI 上的操作不經過 CLI，不需要例外。被拒的請求照既有 `ControlAuditEntry` 記錄。

| 指令 | Splex 守門條件 | 做的事 |
|---|---|---|
| `task new`（由主管 Workspace 發出） | 該主管 `working` 任務數小於 `supervisor.json` 上限 | 建 worktree → 跑 Project 初始化指令 → 以 `worker-settings.json` 啟動 claude；不計入 `cliTaskLimit` |
| `task status` | 無 | 既有欄位外加最近一次檢查（outcome、失敗步驟、輸出尾端、指紋是否等於目前 worktree） |
| `task submit <id>` | 呼叫者授權；狀態 `working`；最近一次檢查 `passed` 且 `endFingerprint` 等於目前 worktree 指紋 | `commitAll` → 記 HEAD 為 `submittedCommit` → `git push -u origin task/...` → 狀態改 `awaitingMerge`，回傳 branch 與 commit。MR 由主管自己 `glab mr create`；重送時再 push，MR 自動更新 |
| `task send <id> <文字>` | 呼叫者授權；目標 agent 必須閒置；目標是 `awaitingMerge` 時要有空名額 | 貼進任務 agent 窗格並送出；`awaitingMerge` 改回 `working`。名額滿時回 `limitReached`、狀態不變 |
| `task close <id>` | 呼叫者授權；狀態 `awaitingMerge`；GitLab 上有 `source_branch` 等於任務 branch、`state` 為 `merged`、且 `sha` 等於 `submittedCommit` 的 MR | 跑既有清理流程 |

**為什麼要比對 `sha`：** 公司 GitLab 的 MR 預設 merge 後刪除 source branch（`should_remove_source_branch: true`）。任務再改、再 push 會重建同名 branch，舊的 merged MR 仍查得到同一個 `source_branch`；只看 branch 名稱會讓舊 MR 放行清理尚未 merge 的新工作。MR 是主管以 glab 開的，Splex 不知道 IID，所以用 merge 當下的 source HEAD（`sha`）對應「送出的那一版」。

**Splex 介面配合：** `awaitingMerge` 的任務在審閱畫面隱藏「本地合併」、改顯示「開啟 MR」，保留「丟棄」，避免同一份工作本機 squash 又在 GitLab merge。

## 5. 設定表單與一鍵建立

**入口：** 與「編輯檢查」（`editTaskChecks`）同一處，以及 Sidebar Project 群組右鍵。沒有主管時顯示「設定主管…」，有主管時顯示「編輯主管…」「移除主管…」。

**欄位（全部預填）：**

| 欄位 | 預設 | 說明 |
|---|---|---|
| GitLab 專案 | 由 `origin` 解析（`IssueScopeResolver`），唯讀 | 解析不出 GitLab 專案就不能建立 |
| 白名單作者 | 目前登入的 GitLab 帳號 | 一行一個 username |
| label 過濾 | 空白（全部） | |
| 輪詢間隔 | 5 分鐘（1～60） | |
| 並行上限 | 2（1～5） | |
| 狀態 label | `needs-info`／`queued`／`review`／`blocked` | |
| 檢查失敗重試 | 2 次 | |
| 主管允許清單、工作 agent 允許清單 | 預填 Claude Code permission rule | 一行一條 |
| 工作規則 | 使用者提供的流程展開成完整規則 | 對應 `RULES.md`，有「還原預設」 |

Project 尚未設定檢查時，表單顯示警告與「編輯檢查」按鈕（沒有檢查時 `submit` 永遠不會通過）。

**按「建立」後：**
1. 建 `~/SplexSupervisors/<repo 目錄名>/`，撞名加 `-2`；資料夾已存在時不覆蓋 `needs/`、`state.json`。
2. 寫入檔案。`CLAUDE.md` 只有固定短說明：「每輪開始先重新讀 `RULES.md` 與 `supervisor.json`」。理由：claude 只在啟動時讀 `CLAUDE.md`，規則另放、每輪重讀，修改下一輪生效。
3. `ProjectModel` 新增 `supervisor`（資料夾路徑、Workspace ID、是否暫停）。
4. 建主管 Workspace「主管 · <repo>」，歸在該 Project 群組，Sidebar 標「主管」，預設指令 `claude`（透過登入 shell）。
5. 第一次啟動時 claude 會跳「信任這個資料夾」，需要使用者按一次。
6. 開始敲門；第一輪由主管建立缺少的 label（寫在規則裡）。

**生效時機：**

| 改了什麼 | 何時生效 |
|---|---|
| 規則、`supervisor.json` | 下一輪 |
| 工作 agent 允許清單 | 下一個新任務（啟動時 `--settings`） |
| 主管允許清單 | 重啟主管 claude；偵測到有改時按鈕變「儲存並重新啟動主管」 |

**主管 Workspace 標題列：** 暫停／繼續、立即執行、編輯主管、開啟資料夾，顯示下一輪時間。

**移除主管：** 關閉主管 Workspace、停止敲門，進行中任務不受影響；資料夾保留並告知路徑。

**敲門判斷（純函式）：**

| 條件 | 結果 |
|---|---|
| 已暫停、找不到主管窗格、claude 沒在跑 | 不敲；標題列顯示「主管沒在執行」與重新啟動 |
| 狀態 busy、在等使用者、unknown（含信任對話框） | 這次跳過 |
| 窗格有未送出輸入 | 跳過；標題列顯示「主管窗格有未送出的輸入」 |
| 主管窗格是作用中視窗裡的作用中窗格（使用者正在看） | 跳過 |
| 閒置且到時間 | 貼上「執行一輪（Splex 排程 HH:mm）」並送出 |

**未送出輸入的判斷：** 每個窗格記一個旗標，由 Splex 在鍵盤輸入路徑（`GhosttySurfaceView.keyDown`、貼上、輸入法 `insertText`）更新：可見字元、貼上、輸入法輸入設為 true；Return、Ctrl-C 清為 false。只追蹤使用者的輸入，Splex 自己貼的敲門文字不算。判斷偏保守，誤判時只是少敲一次。「立即執行」視為使用者知情，略過這兩列（仍檢查 busy／waiting）。

不採「事件佇列」取代文字注入：claude 沒有穩定的外部收件介面（跨 session socket 是未公開的內部機制，權限模式不同時訊息會被扣住）。

**通知例外：** 主管 Workspace 不套用「回答完成 WAIT」、不發系統通知；只有在等使用者授權時才亮。

## 6. 錯誤處理

| 情況 | 處理 |
|---|---|
| GitLab 連不上、`glab` 失敗 | 主管在自己的輸出說明，不改 `state.json`，下一輪重試 |
| `task new` 超過並行上限 | 拒絕並列出工作中任務；需求留在 `queued` |
| 初始化指令失敗或逾時（預設 5 分鐘） | 沿用建立失敗回復流程，收掉 worktree 與 branch；錯誤附指令輸出最後幾行；主管依重試規則，用完標 `blocked` |
| `task send` 目標忙碌 | 拒絕回 `busy`；主管把待送內容留在 `state.json`，下一輪再送 |
| `task send` 目標是 `awaitingMerge` 但名額滿 | 拒絕回 `limitReached`，狀態不變；主管存成待送訊息，下一輪優先投遞 |
| `send`／`submit`／`close` 呼叫者不是任務的主管 Workspace，或任務沒有 `origin` | 拒絕回 `unauthorized`，寫稽核紀錄 |
| `task submit` 狀態不是 `working`／無檢查／未通過／指紋不符／push 失敗 | 各自錯誤碼與原因，維持原狀態 |
| `task close` 狀態不是 `awaitingMerge`／找不到 MR／MR 開著／關閉未 merge／merged 但 `sha` 不等於 `submittedCommit`／連不上 GitLab | 各自錯誤碼，不清理 |
| Splex 重開 | 沿用 session 接回，主管接回後繼續敲門 |
| 主管資料夾被外部刪除 | 標題列顯示錯誤、不敲門，提供「重新產生」 |

**port 分配：** 從 4100 起每任務間隔 10；`SPLEX_TASK_PORT` 為起始值，初始化指令可用起始值＋0～9。任務清掉後釋放。

## 7. 測試

| 層級 | 內容 |
|---|---|
| 單元 | `SupervisorConfig` 編解碼、預設、驗證；資料夾產生器（不覆蓋 `needs/`、`state.json`）；敲門判斷每一列（含未送出輸入、作用中窗格、「立即執行」略過）；未送出輸入旗標的設定與清除；並行上限計數（`awaitingMerge` 不算、`send` 回到 `working` 時名額滿被拒）；`submit` 指紋把關與記錄 `submittedCommit`；假 GitLab 測 `close` 的 MR 狀態，含「舊 MR 已 merged 但 `sha` 不同」要拒絕；`send`／`submit`／`close` 的呼叫者授權（同 Workspace 不同窗格可、別的 Workspace 不可、無 `origin` 不可）；舊 `tasks.json` 相容；port 分配與釋放；假 `ProcessRunning` 測初始化指令；`awaitingMerge` 時審閱畫面隱藏本地合併 |
| 隔離 | 沿用 `IssueListTestIsolationTests` 做法，測試不碰真的 `glab`／GitLab |
| 協定 | `ControlProtocolTests` 更新到版本 3 |
| 實機驗收 | 沙盒 GitLab 專案（待定）跑完整情境：開 issue → 不清楚回問 `needs-info` → 回覆後 `queued` → 派任務 → 檢查失敗丟回 → 通過送出、開 MR、`review` → MR 留言 → 修正重 push → 使用者 merge → `close` 清理；另驗並行上限兩種情況與相同模組依序 |

## 8. 分期

1. worktree 初始化與 port
2. CLI 擴充與 `awaitingMerge`
3. 主管設定、資料夾產生、敲門、預設規則

## 9. 待定

- 實機驗收用的沙盒 GitLab 專案。
- `RULES.md` 預設全文（實作第 3 期時撰寫，需使用者審閱）。

## 10. 已知限制

- 被標 `blocked` 的任務在 Splex 仍是 `working`，會繼續占名額；需要使用者介入（修好後讓主管重送，或在 Splex 丟棄）。
- 未送出輸入的旗標是啟發式：使用者用 Esc 或其他方式清掉 claude 輸入框時旗標不會清，會少敲門直到下一次 Return 或 Ctrl-C。
- GitLab 專案的 Merge method 若是 fast-forward 或 semi-linear（先 rebase 再合併），GitLab 會改寫 commit，merged MR 的 `sha` 永遠不等於 `submittedCommit`，`splex task close` 會一直回 `not_merged`（訊息會提示）；這種專案的任務要在 Splex 手動丟棄（Ruling 23，不改判斷）。
- `glab api` 仍可寫入 GitLab：主管 `.claude/settings.json` 的固定 deny 只擋常見的破壞指令（合併／核准 MR、改 repo／release／CI 變數／登入、`git push`，Ruling 22），`Bash(glab:*)` 底下的 `glab api --method POST|PUT|DELETE` 擋不住。
- 移除主管後，它開的舊任務 `origin` 指向已不存在的主管 Workspace，沒有任何 Workspace 能再用 CLI `send`／`submit`／`close`；要在 Splex 手動審閱、合併或丟棄。
- 重新設定主管（移除後再設定）會得到新的主管 Workspace ID，舊任務的 `origin` 對不上：新主管不能操作也不會補登舊任務，需在 Splex 手動處理。

## 11. 對抗審查裁決（2026-11-16，Codex）

| # | 意見 | 裁決 |
|---|---|---|
| 1 | 歷史 merged MR 可放行清理後續未合併變更（high） | 接受。查證公司 GitLab MR 預設 merge 後刪除 source branch，情境成立。改為 `submit` 記 `submittedCommit`，`close` 需 merged MR 的 `sha` 相符；不存 MR IID（Splex 拿不到）。MR merge 後的留言改當新需求 |
| 2 | `send` 繞過並行上限（high） | 接受。`awaitingMerge` 回到 `working` 也要占名額，滿了回 `limitReached`；主管下一輪先投遞待送訊息再派新工作。原先擔心的卡死不成立（工作中任務終會送出或被標 `blocked`）；`blocked` 占名額列為已知限制 |
| 3 | 敲門會送出使用者草稿（medium） | 接受問題，不採事件佇列。改以 Splex 鍵盤輸入路徑追蹤「未送出輸入」旗標，並在主管窗格為作用中時不敲 |
| 4 | `submit`／`close` 缺呼叫者授權（medium） | 接受。`send`／`submit`／`close` 都綁任務 `origin` 的 Workspace（不綁窗格，主管重開窗格後仍能管理）；無 `origin` 一律拒絕 |

## 12. 實作備註

實作（260af43..51477fe，21 個 task）與本文不同或本文沒寫到的決定，依序來自 SDD 裁決（Ruling）：

| 項目 | 決定 | 原因 |
|---|---|---|
| 型別名稱 | MR 狀態判斷結果叫 `MergeRequestOutcome`，不叫 `MergeCheck`（Ruling 6） | `TaskManager` 已有同名的本機合併前檢查型別 |
| 初始化指令執行 | 用 `posix_spawn`＋新 session＋逾時 `killpg`，不用 `Foundation.Process`（Ruling 5） | 逾時要連孫程序（如 `npm install`）一起殺，否則變孤兒繼續改 worktree |
| `SupervisorConfig` 欄位 | 多 `repositoryRoot`、`gitLabBaseURL`（Ruling 12） | 主管 cwd 不是 repo，`splex task new` 要 `--repo`、`glab` 要 `--hostname`；表單唯讀顯示 |
| 主管 `.claude/settings.json` | 加 `permissions.additionalDirectories: [repositoryRoot]`（Ruling 13） | 主管用 Glob／Grep 讀 repo 估模組時不必每次授權；`repositoryRoot` 變更與允許清單變更一樣需重啟主管 |
| 工作 agent 的 `--settings` | 啟動指令拆成兩段 `${SPLEX_TASK_SETTINGS:+--settings} ${SPLEX_TASK_SETTINGS:+"$SPLEX_TASK_SETTINGS"}`（Ruling 15） | zsh 不做 word splitting，原寫法變成單一參數「--settings /path」；已在 zsh 與 bash 實測，路徑含空白與單引號仍是一個參數 |
| 重新產生 | `regenerate` 回傳 `.restoredFromCache`／`.rebuiltFromDefaults`；沒有快取時以預設規則、綁定、Project 檢查與查得的設定重建並寫回（Ruling 16） | 重開 App 後快取消失，原設計會失效；重建後規則與允許清單回預設，UI 一律提示到「編輯主管」確認白名單作者 |
| 資料夾存在時 | `makeDraft` 與 `regenerate` 一律讀資料夾內容並更新快取 | 避免蓋掉使用者手改的 `RULES.md`／`supervisor.json` |
| 規則補登（中斷後收養任務） | 條件為任務 `openedBy` ＝ `主管 · <repositoryRoot 最後一段>`、名稱前綴 `<需求 id> `、且需求為 `queued`（Ruling 14） | 主管不知道自己的 Workspace ID；因此 Workspace 名稱不可改（撞名加 `-2` 時也不變），使用者改名則補登失敗、需重開任務，不會誤收養 |
| 敲門並行 | 每個主管 Workspace 有 in-flight 防護，「立即執行」與排程 tick 不會同時敲兩次（T17 修正） | 交錯時會雙重貼上 |
| 選單項目 | 暫停／繼續、立即執行、開啟資料夾、開啟 MR 都加到任務選單（Ruling 18） | `DESIGN.md`「每個動作都要有選單項目」規則；「重新啟動」「重新產生」只在故障時出現，比照窗格標題列按鈕不加選單（Ruling 19） |
| 名額預留 | 並行上限 ＝ working 數＋進行中預留數；`create` 與對 `awaitingMerge` 任務的 `send` 在通過檢查時預留、結束釋放（Ruling 8） | 兩個請求交錯時會超過上限 |
| `submit` 指紋 | `commitAll` 後比對 `HEAD^{tree}` 與檢查指紋，不符就不 push、回 `checksNotPassed`（Ruling 7） | 算指紋到 commit 之間的修改會被推出去；本機 commit 保留，下次檢查跑在它上面 |
| `close` | 必須是 merged 的 MR 且 `sha` 等於 `submittedCommit`；MR 查詢錯誤一律回 `gitlab_failed`：缺 base URL 時訊息為「尚未在 Splex 設定 GitLab 網址」（`MergeCheckError.unavailable`），origin 不是設定的 GitLab 時為「這個 repo 不是設定的 GitLab 專案」（`notGitLabProject`），兩者錯誤碼相同（Ruling 7、11） | 舊 MR 已 merged 不能放行後續未合併變更；正式環境以 `GitLabMergeChecker` 接線（Ruling 11 補計畫缺口） |
| 呼叫者授權 | 以 Workspace 判斷（任務 `origin`），不綁窗格 | 主管重開窗格後仍能管理；無 `origin` 一律拒絕 |
| 協定錯誤碼 | 新增 `wrong_state`、`setup_failed` 等；`splex task close` 文字輸出為 `closed\t<id>`、`branch\t<branch>` 兩行（Ruling 9） | 配合新指令 |
| 測試 | `testPushSetsUpstreamToTaskBranch` 允許 push 到測試自建的本機暫存 bare repo（Ruling 1） | 全域限制意在不碰網路與共用 remote |
| 固定 deny（最終修正波） | 主管 `.claude/settings.json` 固定 `permissions.deny`：`glab mr merge`／`mr approve`／`repo`／`release`／`variable`／`auth` 與 `git push`；`worker-settings.json` 固定 deny `git push`、`glab`；不出現在表單（Ruling 22） | `Bash(glab:*)` 太寬；deny 只會更保守 |
| 主管設定讀不到（最終修正波） | 只要有綁定就查得到主管（設定可為 nil）：主管列與 Sidebar 顯示「資料夾不見了」或「設定檔讀不懂」並提供「重新產生」；policy 的上限為 nil，`task new` 與重開等待 merge 的任務回 `wrong_state`「主管設定讀不到，請在 Splex 按「重新產生」」；不敲門 | 原本重開 App 後資料夾不見時主管從畫面消失、任務改算 CLI 上限 |
| `supervisor.json` 解碼（最終修正波） | 逐欄容錯，缺欄位或型別不對用預設值；`pollMinutes`、`maxConcurrent`、`checkRetries` 讀檔後夾回 1…60、1…5、0…5 | 使用者手改壞一欄不能讓主管停擺；手改 100 個並行不能照放行 |
| 接回工作 agent（最終修正波） | App 重開接回主管任務的 claude 對話時帶 `SPLEX_TASK_SETTINGS`（目前 policy 的路徑）與 `SPLEX_TASK_PORT`，接回指令同樣拆兩段 `--settings`；由 `WorkspaceManager.resumeLaunchOverride` 問 `TaskManager`；`AppDelegate` 改在 controller 建好後才接回 | 原本接回後工作 agent 沒有 deny 與 port |
| `task send` 與草稿（最終修正波） | 要送出的貼上（`task send`、敲門）遇到窗格有未送出輸入回 `busy`、不貼不送；審閱意見只貼不送，不受影響 | Return 會把使用者草稿連同訊息一起送出 |
| push 上限（最終修正波） | `git push` 超過 120 秒就結束並回 `git_failed`，任務維持進行中 | pre-push hook 或網路停滯時 `submit` 不能一直占著任務 |
| `close` 清理未完成（最終修正波） | MR 已合併但清理失敗時仍回成功，多 `warning`（文字輸出多一行 `warning\t…`），規則要求主管轉告使用者 | 不能讓主管以為還沒合併而一直重試 |

### 使用者審閱待辦（規則中實作者自決處）

`SupervisorDefaults.rules` 有四處是實作者自行決定，驗收時請一併確認是否合意：

1. 第一次執行設 baseline，不處理既有 issue。
2. MR 說明加 `Closes #iid`。
3. `--base` 用 GitLab 的 `default_branch`。
4. Project 關掉自動檢查時，任務會停住（沒有檢查 `submit` 不會通過）。

### 已知限制補充

- 丟棄 `awaitingMerge` 任務只刪本機 worktree 與 branch，GitLab 的 MR 與遠端 branch 要自己關。
- 主管被移除後，其進行中任務會改算進 CLI 上限 5（仍有綁定、只是設定讀不到時則拒絕新增與重開）。
- 除了 `push`（120 秒），其他 git 指令仍沒有上限。

### 延後項目摘要

各 task 審查與最終審查列為可延後、尚未處理的代表項目：

| 範圍 | 項目 |
|---|---|
| 初始化指令 | 建立途中取消時初始化會跑完或逾時（不理會取消）；被訊號結束時結束碼未改報 128+signal |
| 檢查表單 | 逾時欄以 toolTip 定位、標籤與欄位未建立 accessibility 關聯 |
| GitLab 查詢 | 錯誤訊息裡的路徑 `%2F` 被解碼；branch 含 `+` 時查詢字串未編成 `%2B`；`gitLabBaseURL` 帶路徑前綴時 `--hostname` 推導錯 |
| 送出 | `commitAll` 前沒有先停檢查（`onWillReleaseWorktree`），極少數情況會和檢查搶 `index.lock` |
| CLI 投遞 | `task send` 繞過畫面「貼上意見」的防重入；對進行中任務投遞期間沒有 busy |
| 規則（中斷） | `task send` 成功但未移出 `pending` 就中斷會重送；需求單建好未寫回就中斷會再寫一次補充 |
| 規則（GitLab） | MR 關閉未 merge 時需求一直停在 `review`；label 名稱含逗號會拆錯 |
| 重新產生 | 只有一個檔案壞掉、又沒有快取時，會用預設值一起蓋掉完好的另一個檔案 |
| 主管 Workspace | 重新啟動固定用第一個 Tab 的第一個窗格，使用者重排後可能重啟錯窗格 |
| 接線 | `onWorkspaceDeleted`、`supervisorPolicy`、`resumeLaunchOverride` 都是單一 closure，第二個實例會搶走接線 |
| 敲門排程 | 移除主管後 `lastKnockAt`／`lastSkips` 不清；ticker 跑很久後才建立的主管會立刻到期 |
| 鍵盤分類 | 組字中按 Esc／Backspace 清光仍算 `.text`（保守：少敲門）；Ctrl+Shift+C 也算中斷 |
| 回答完成 | 綁定主管前已存在的「回答完成」提示不會清掉 |
| 選單 | 「開啟 MR」選單項目沒有檢查任務是否忙碌；「立即執行」的回傳值只透過 `lastSkip` 顯示 |

## 13. 實機驗收清單（待使用者執行）

控制者裁決（Ruling 20）：以下步驟需要使用者的帳號與判斷，未由實作者代做。每項結果請填在「結果」欄。全套單元測試 2116 個、0 失敗（@51477fe）；最終修正波後的結果見本節末。

**開始前先確認：** 沙盒與公司 GitLab 專案的 Merge method（Settings → Merge requests）是「Merge commit」。fast-forward 或 semi-linear 會改寫 commit，`close` 會一直回 `not_merged`（見第 10 節）。

### A. 準備

| # | 項目 | 怎麼做 | 通過的樣子 | 結果 |
|---|---|---|---|---|
| 1 | 審閱預設規則 | 讀 `Workspace/SupervisorDefaults.swift` 的 `rules` 全文與上節四個自決處，依意見修改後重跑 `TEST SupervisorConfigTests` | 規則文字合意，測試 0 失敗 | |
| 2 | 指定沙盒 GitLab 專案 | 選一個可隨意開 issue／MR 的專案，clone 到本機；確認 `origin` 指向它，且 GitLab 網址已在設定填好 | 任務選單出現「設定主管…」且可建立 | |

### B. 完整情境（spec 第 7 節）

| # | 步驟 | 怎麼驗證 | 通過的樣子 | 結果 |
|---|---|---|---|---|
| 3 | 設定主管並首次啟動 | 「設定主管…」填表按「建立」；在主管窗格按一次「信任這個資料夾」 | 出現 `~/SplexSupervisors/<repo>/`（含 `CLAUDE.md`、`RULES.md`、`supervisor.json`、`.claude/settings.json`、`worker-settings.json`、`needs/`、`state.json`）；Sidebar 有「主管 · <repo>」；約 30 秒後第一次敲門 | |
| 4 | 開不清楚的 issue | 用白名單作者開一張描述含糊的 issue，按「立即執行」 | issue 被標 `needs-info` 並有留言回問；`needs/` 出現記錄 | |
| 5 | 回覆後排隊 | 在 issue 留言補資料，再跑一輪 | label 變 `queued` | |
| 6 | 派任務與初始化 | 專案「編輯檢查…」先設初始化指令（例如印出 `$SPLEX_TASK_PORT` 到檔案）與一個會失敗的檢查；再跑一輪 | 出現任務 Workspace；初始化指令有跑且 `SPLEX_TASK_PORT` 有值（可用到 +9）；任務 agent 以 `--settings` 啟動、不會一直停在授權確認 | |
| 7 | 檢查失敗丟回 | 讓任務產生會讓檢查失敗的變更 | 失敗輸出被丟回任務 agent，重試不超過 `checkRetries`，用完標 `blocked` 並留言 | |
| 8 | 通過、送出、開 MR | 改成檢查通過 | `submit` 後任務變等待 merge（不佔名額、審閱畫面無本地合併）；GitLab 有 MR，說明含 `Closes #iid`；issue 變 `review`；任務列「開啟 MR」開對網址 | |
| 9 | MR 留言再修正 | 在 MR 留一則意見，再跑一輪 | 主管用 `send` 把意見交給任務、任務回到進行中；修正後重新 `submit`，同一個 MR 更新 | |
| 10 | merge 與清理 | 在 GitLab merge MR（預設會刪 source branch），再跑一輪 | 主管 `close` 成功：worktree、branch、Workspace 清除；issue 結案 | |
| 11 | 並行上限 | 把並行上限設 1，開兩張 `queued` issue，其中一個任務送出後對其 MR 留言 | 滿額時 MR 意見被延後（`limit_reached`）；有空名額的下一輪先處理待送訊息再派新工作 | |
| 12 | 相同模組依序 | 開兩張會改同一模組的 issue | 主管依序派，不同時開兩個 | |

### C. Review Focus 與各 task 留下的實機待辦

| # | 項目 | 怎麼驗證 | 通過的樣子 | 結果 |
|---|---|---|---|---|
| 13 | 注音打字到一半不被敲門 | 主管窗格切到別的 Workspace 再回來，用注音打字到一半停 6 分鐘不送出 | 這 6 分鐘沒有被貼上敲門文字，主管列顯示「主管窗格有未送出的輸入」 | |
| 14 | 別的 Workspace 不能 close | 在別的 Workspace 的 claude 執行 `splex task close <主管任務 ID>` | 回 `unauthorized`、任務未被動到 | |
| 15 | 注音選字 Return | 注音選字後按 Return 確認，再按 Return 送出 | 選字 Return 不清旗標；一般 Return 才清 | |
| 16 | 組字中其他按鍵 | 組字中按 Esc、Backspace；聽寫、輸入法選單 `insertText`；Cmd+V、拖放；Ctrl-C（注音輸入法下） | 旗標行為合理（保守：寧可少敲）、Cmd+V 不重複計算 | |
| 17 | Shift／Option+Return | 在主管窗格輸入文字後按 Shift+Return（換行） | 草稿保留、不會被敲門送出。已在最終修正波修正（Ruling 21）：帶 Shift／Option／Control 的 Return 算輸入、Cmd+Return 不影響草稿，只有不帶修飾鍵的 Return 才清旗標；請實機確認 | |
| 18 | 使用者正在看判斷 | 在主管窗格為作用中窗格、別的 App 在前景、切到別的 Workspace 三種情況觀察敲門 | 只有主管窗格在作用中視窗的選取 Workspace 時才略過；其餘照常 | |
| 19 | 敲門文字完整送達 | 觀察真實 Ghostty 下貼上後送出 | claude 收到完整文字再送出，沒有只送出一半或漏 Return | |
| 20 | 檢查表單版面 | 開「編輯檢查…」 | 新增的初始化區塊約多 130pt，指令欄會換行、超過 3 行可捲動，不被切掉 | |
| 21 | 主管設定表單 | 開「設定主管…」，含小螢幕高度 | 480pt 內可捲動；多行文字框按 Return 只換行、不觸發「建立／儲存」；表單上再開「編輯檢查」sheet 可正常疊開與關閉 | |
| 22 | 儲存後重啟 | 編輯主管改允許清單後按「儲存並重新啟動主管」 | 主管 claude 重開；重啟失敗時會持續重試並提示，不留下半套狀態 | |
| 23 | Sidebar 群組右鍵與移除 | 專案群組右鍵的設定、編輯、移除主管；移除確認 | 選項依有無主管切換；移除後主管 Workspace 關閉、停止敲門、進行中任務不受影響、資料夾保留並告知路徑 | |
| 24 | 重新產生 | 刪掉主管資料夾後在主管列按「重新產生」，再重開 App 後重做一次 | 重建成功；回預設時提示「規則與白名單都回到預設值」，請到「編輯主管」確認白名單作者 | |
| 25 | 回答完成 WAIT 與通知 | 主管答完一輪 | 主管 Workspace 不出現回答完成的 WAIT、無系統通知；只有等授權時才亮 | |
| 26 | 窗格閒置狀態 | 長時間不動主管、其間睡眠喚醒 | 敲門仍正常、無滑鼠回報亂碼（見另案） | |
| 27 | 重開 App 接回工作 agent | 主管任務的工作 claude 還在跑時結束 Splex 再開 | 窗格接回原對話；在該任務窗格 `echo $SPLEX_TASK_PORT` 有值；agent 仍不能 `git push`（被 deny）；一般窗格照常接回，開 App 時畫面沒有異常閃爍 | |
| 28 | 設定檔讀不懂 | 把 `supervisor.json` 改成不合法的 JSON 後重開 App | 主管列與 Sidebar 顯示「設定檔讀不懂」與「重新產生」；主管 `splex task new` 回 `wrong_state`；按「重新產生」後恢復 | |
| 29 | 草稿擋下投遞 | 在任務的 claude 窗格打字不送出，讓主管 `task send` | 回 `busy`、草稿沒被送出；送出草稿後下一輪才投遞 | |

最終修正波（efb2fc2 起的 5 個 commit）後全套單元測試 2152 個（3 個略過）：唯一失敗是已知偶發的 `GhosttyColorSchemeTests.testConditionalThemeFollowsSplexAppearance`（逾時），單獨重跑 3 個 0 失敗。
