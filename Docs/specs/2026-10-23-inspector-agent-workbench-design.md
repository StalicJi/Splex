# Inspector AI 工作台設計

日期：2026-10-23
狀態：設計已確認，待使用者審閱 spec

## 1. 目的

右側 Inspector 現在由上而下有三張卡片，大部分內容在別處已經看得到：

| 卡片 | 顯示內容 | 別處已經有 |
|---|---|---|
| Workspace | 名稱、目錄、Branch、Project | 名稱、branch／路徑在 Sidebar 選取卡片；branch、目錄也在底部狀態列 |
| TERMINALS 名冊 | 每個窗格的狀態＋標題 | Tab 列、窗格標題列、Sidebar 數量、需要注意選單（⌥⌘U） |
| 作用中窗格 · Tab N | 作用中窗格的主對話狀態＋子代理樹 | 窗格標題列已有狀態與「子代理 N」；閒置時只剩「閒置 14 秒」 |

這次把 Inspector 改成「AI 工作台」：列出目前 Workspace 每個 Claude Code／Codex 窗格，一個窗格一張卡片，顯示狀態、最後回答摘要與執行中的子代理，點一下跳到那個窗格。資料都已經由 `AgentMonitor` 每 2 秒讀好（`AgentActivity.lastAnswer`、`subagents`），不新增讀取來源。

**成功標準**

- 不切 Tab、不往上捲終端機，就能知道這個 Workspace 每個 AI 窗格在做什麼、剛剛回答了什麼、有沒有在等你。
- 卡片上的狀態與 Sidebar、Tab、窗格標題列、狀態列永遠一致（Single Source of State Rule）。
- 卡片依 Tab 順序固定排列，狀態變化時不會跳動；每 2 秒更新時畫面不閃爍。
- 點卡片的結果與 ⇧⌘U、需要注意清單、系統通知跳轉完全一樣（共用 `reveal`）。

## 2. 範圍

**包含**

- 拿掉 Workspace 卡片（含 Project 名稱）與 TERMINALS 名冊。
- 新的「AI 窗格」區段：每個 Claude Code／Codex 窗格一張卡片。
- `AgentSectionView` 改寫成以窗格為單位的卡片；子代理只列 RUN 與 FAIL。
- 同步更新 DESIGN.md、PRODUCT.md、Docs/WORKSPACE_ARCHITECTURE.md、Docs/KNOWN_ISSUES.md 與「狀態與數字說明」面板。

**不包含**

- 一般 shell 窗格：不出現在 Inspector（Tab 列與 Sidebar 已經看得到）。
- 其他 Workspace 的 AI 窗格：只列目前 Workspace。
- 新的讀取來源：Codex 仍沒有等授權事件，沒有 WAIT（`AgentMonitor` 既有限制）；token、context 用量不在這次範圍。
- 在 Inspector 裡回覆或操作 AI（送出訊息、停止子代理等）。
- Inspector 預設收起、⌃⌘I、寬度規則：不動。

## 3. 已拍板的決定

| # | 決定 | 理由 |
|---|---|---|
| 1 | Inspector 改成 AI 工作台，拿掉 Workspace 卡片與名冊 | 兩者都和 Sidebar／Tab 列／狀態列重複 |
| 2 | Project 名稱直接拿掉，不搬到別處 | Sidebar 的 Quick Access 已有 Projects |
| 3 | 最後回答摘要最多 3 行，滑過（tooltip）看完整預覽 | 卡片高度穩定，窗格多時也放得下；預覽本身最多 200 字 |
| 4 | 子代理只列 RUN 與 FAIL | 完成、停止的不需要處理，不占位置 |
| 5 | 卡片照 Tab 順序（同一 Tab 內照窗格版面順序）固定排列 | 位置可預期，WAIT 靠狀態色塊辨認 |
| 6 | 作用中窗格的卡片不加底色，只有標題用粗體 | 使用者指定；其他卡片標題用一般字重 |
| 7 | 卡片狀態讀 `WorkspaceManager.status(of:)`，不用 `AgentActivity.conversationIndicator` | 與 Sidebar 一致；「回答完成」的 WAIT 在卡片上也是 WAIT |
| 8 | 做法：`AgentSectionView` 改寫成一窗格一卡片（方案 A），不疊多個舊元件、不用 `NSTableView` | 重用標題列與子代理樹；Inspector 只丟資料 |

## 4. 版面

```
┌ Inspector ──────────────────────┐
│ AI 窗格                ● 1  ◑ 1 │  ← 區段標題（卡片外）＋各狀態的窗格數
│ ┌─────────────────────────────┐ │
│ │ ✳ 介面大小與放置位置  ○ IDLE │ │  ← 第一行：icon、標題、狀態欄位
│ │   Tab 1 · 閒置 3 分 12 秒    │ │  ← 第二行：Tab 編號＋時間或通知
│ │   已把 Inspector 寬度改成…   │ │  ← 最後回答，最多 3 行
│ │   …（第 3 行截斷）           │ │
│ │   ─────────────────────     │ │
│ │   子代理         1 執行中/3  │ │
│ │   ├ ● RUN 搜尋測試檔  12 秒  │ │  ← 只列 RUN／FAIL
│ │   └ ✕ FAIL 跑 build         │ │
│ └─────────────────────────────┘ │
│ ┌─────────────────────────────┐ │
│ │ ✳ Claude Code        ○ IDLE │ │  ← 作用中窗格：標題粗體，無底色
│ │   Tab 2 · 閒置 14 秒          │ │
│ │   好了，已經 push。          │ │
│ └─────────────────────────────┘ │
└─────────────────────────────────┘
```

### 4.1 區段

- 區段標題「AI 窗格」（Section Header，放在卡片外，與現在「作用中窗格 · Tab N」同一個位置），右側是各狀態的窗格數：狀態符號（`StatusBadge` 的符號樣式，不畫 WAIT 色塊）加數字（Data），由左到右依 WAIT、FAIL、RUN、IDLE 排列，數量為 0 的狀態不顯示（FAIL 只在有失敗時出現），已結束的窗格沒有卡片所以不算。狀態一律取各卡片的 `AgentPaneSummary.status`，不另外計算。整組只有一個 tooltip 與語音說明，例如「3 個 AI 窗格：1 個在等你、1 個執行中、1 個閒置」（失敗寫「1 個失敗」）。Inspector 很窄時仍是同一行的符號加數字。
- 卡片之間 12pt（`Spacing.gutter`），沿用 `InspectorGroupView` 的圓角、底色與內距。
- 整個區段占滿 Inspector 高度，卡片多時整體在區段內捲動；卡片本身不再各自捲動。
- 作用中窗格改變時（切 Tab、切窗格、點窗格標題列的「子代理 N」），把它的卡片捲到可見範圍。

### 4.2 卡片的四個部分

| 部分 | 內容 | 字型與顏色 |
|---|---|---|
| 第一行 | AI icon（12pt）、窗格標題（拿掉 AI CLI 加在前面的狀態符號）、右側狀態欄位 | 標題：作用中 Text Emphasized，其他 Text；狀態欄位為完整版 |
| 第二行 | `Tab N · <時間或通知>` | 見 4.3 |
| 回答摘要 | `AgentActivity.lastAnswer`，最多 3 行，結尾截斷，tooltip 為完整預覽；沒有回答時整行隱藏 | Text、`labelColor` |
| 子代理 | 分隔線、小標「子代理」＋右側「N 執行中/M」、樹狀清單 | 沿用現有 `SubagentTreeView` 樣式 |

第二行與回答摘要都跟標題文字對齊，icon 像懸掛標點（沿用 `alignSecondLine`）。

### 4.3 第二行的文字

依序取第一個成立的，規則與 Sidebar 第二行一致：

1. 這個窗格有提示（`manager.attention(for:)`）：寫提示摘要，`labelColor`。例外：「回答完成」只寫「回答完成」，不重複預覽，因為回答已經在下一行。
2. claude 仍在等你（`manager.agentWaiting(for:)`）：寫 `AgentAlert.waiting(text).summary`（例如「在等你：等你授權」），`labelColor`。
3. 讀得到 `AgentActivity`：寫 `AgentSectionView.lastActionText` 的結果（「閒置 3 分 12 秒」「12 秒前有動作」「剛剛有動作」），`secondaryLabelColor`。
4. 都沒有：只寫 `Tab N`。

文字一行、結尾截斷，tooltip 為完整文字。

### 4.4 狀態欄位

- 一律讀 `WorkspaceManager.status(of:in:)`，卡片不自己推算 RUN／IDLE／WAIT。
- 已知差異：主對話閒置、只有子代理在跑時，狀態欄位以 `status(of:)` 為準（可能是 IDLE）；子代理樹裡仍看得到 RUN。
- `AgentActivity.conversationIndicator` 不再被 Inspector 使用；沒有其他使用者時刪除。

### 4.5 子代理

- 只列 `running` 與 `failed`，執行中排前面，失敗的由新到舊。
- 沒有 RUN 也沒有 FAIL 時整段（含分隔線與小標）隱藏，即使有已完成的子代理。
- 小標右側計數維持「N 執行中/M」（M 含已完成、停止），格式不變。
- 拿掉「另有 N 個已結束」列與 `AgentSectionView.maximumFinishedSubagents`。

### 4.6 特殊狀態

| 情況 | 顯示 |
|---|---|
| 窗格有 Claude／Codex，但讀不到狀態（`agentActivity` 回傳 nil） | 第一行照常；第二行照 4.3；第三行「讀不到 Claude Code 的狀態。」（`secondaryLabelColor`，依 CLI 換名稱） |
| Workspace 沒有任何 AI 窗格 | 區段標題右側不顯示各狀態數量；一行說明「這個 Workspace 沒有執行 Claude Code 或 Codex 的窗格。」 |
| 沒有選取 Workspace | 整個區段隱藏 |
| AI CLI 結束（`codingAgent` 變成 nil） | 下一次 `reload()` 時卡片消失 |

### 4.7 精簡版面（Inspector 窄於 260pt）

沿用現有規則：卡片內距 4pt、狀態欄位只有符號、子代理經過時間移到 tooltip、樹狀縮排變小。回答摘要仍是最多 3 行。

### 4.8 點選與 VoiceOver

- 整張卡片可點，點了呼叫 `onRevealSession(sessionID)`（主視窗的 `reveal`）；tooltip「切換到這個終端機」。
- 每張卡片是一個 VoiceOver 按鈕，label 依序為：AI CLI 名稱、標題、`Tab N`、狀態念法、第二行文字、回答摘要；作用中那張 `isAccessibilitySelected` 為 true。子代理清單維持獨立的 list，可逐列念出。

## 5. 元件與資料流

```
AgentMonitor.onRefresh（每 2 秒）──▶ InspectorViewController.refreshAgents()
切換 Workspace／Tab／窗格、窗格開關 ──▶ InspectorViewController.reload()
                                         │ 組出 [AgentPaneSummary]
                                         ▼
                                  AgentWorkbenchView.show(_:now:)
                                         │ 依 sessionID 重用或新建卡片
                                         ▼
                                  AgentPaneCardView.show(_:now:)
```

### 5.1 `AgentPaneSummary`（新，值型別）

一張卡片需要的資料打包在一起，避免多個參數分開傳：

| 欄位 | 型別 | 來源 |
|---|---|---|
| `sessionID` | `SessionID` | 窗格 |
| `tabNumber` | `Int` | Tab 在 Workspace 中的位置 + 1 |
| `title` | `String` | 現有 `paneTitle(of:in:)`（拿掉狀態符號） |
| `codingAgent` | `CodingAgent` | `liveSession.codingAgent`，只收 `AgentMonitor.monitoredAgents` |
| `status` | `SessionStatus` | `manager.status(of:in:)` |
| `notice` | `String?` | 4.3 的第 1、2 項 |
| `activity` | `AgentActivity?` | `agentActivity(sessionID)` |
| `isActive` | `Bool` | 是否為目前 Tab 的作用中窗格 |

`Equatable`；內容沒變時卡片不重畫。

### 5.2 `AgentWorkbenchView`（新）

- 對外：`show(_ summaries: [AgentPaneSummary], now: Date)`、`isCompact`、`onReveal: ((SessionID) -> Void)?`。
- 內部：區段標題與數量、`VerticalScrollView` 裡的卡片 stack、空狀態說明。
- 以 `sessionID` 為 key 保留卡片 View：卡片組成（順序與成員）不變時只呼叫每張卡片的 `show`，不拆掉重建，避免每 2 秒閃爍；組成改變時才重排 stack。
- 作用中卡片改變時捲到可見範圍。

### 5.3 `AgentPaneCardView`（由 `AgentSectionView` 改寫）

- 對外：`show(_ summary: AgentPaneSummary, now: Date)`、`isCompact`、`onActivate`。
- 內部沿用 `MainConversationHeaderView`（改成吃 `AgentPaneSummary`，標題字重依 `isActive`）、新增回答摘要 label、`SubagentTreeView`（改成只列 RUN／FAIL）。
- `lastActionText`、`elapsed`、`recentActionInterval` 維持靜態函式（搬到新型別或保留在擴充中皆可，介面不變）。
- 拿掉 `Content.notAgent`（非 AI 窗格不會有卡片）與卡片外標題「作用中窗格 · Tab N」。

### 5.4 `InspectorViewController`

- 只剩 `AgentWorkbenchView` 一個子 View；`reload()` 與 `refreshAgents()` 都是「組出 summaries → 交給 workbench」，兩者合併成同一個私有函式。
- 刪除：Workspace 卡片相關屬性、`GitBranchCache`、`keyValueRow`、`locationRow`、`keyWidthConstraints`、名冊（`RosterEntry`、`RosterRowView`、`setRoster`、`rosterMaximumShare`、`terminalCount`）。
- `onRevealSession`、`preferredWidth`、`init(manager:agentActivity:)` 介面不變，`MainWindowController` 不用改。

### 5.5 一併刪除

- `InspectorGroup.selectedRowBackground`、`InspectorGroup.selectedRowCornerRadius`（只有名冊在用）。
- `TreeNoteRowView`、`AgentSectionView.maximumFinishedSubagents`。
- 狀態與數字說明面板（`StatusLegendWindowController`）「主對話與子代理（Inspector）」一段的「子代理完成」「子代理被停止」兩列；這段沒有其他內容時整段拿掉（RUN、FAIL 已在「終端機」段說明）。`Subagent.State` 的 `completed`、`stopped` 與其 `indicator` 仍保留（資料層與計數仍會用到）。

## 6. 文件更新

| 文件 | 改動 |
|---|---|
| DESIGN.md | 「Inspector Roster」改寫成「Inspector AI 工作台」；Layout 的 Inspector 段、Inspector 分組卡片段（拿掉作用中列灰底）、Agent 狀態（拿掉 DONE／STOP 在 Inspector 的描述）、Typography 中 Inspector 的 Workspace 名稱、One Count Rule 中 Inspector 的部分 |
| PRODUCT.md | 「右側 Inspector（終端機名冊、作用中窗格的 Agent 狀態與子代理）」改成「右側 Inspector（AI 工作台：每個 AI 窗格的狀態、最後回答與子代理）」 |
| Docs/WORKSPACE_ARCHITECTURE.md | `InspectorViewController.swift` 那一列改寫；`WorkspaceContentViewController.swift` 那列「Workspace 名稱在 Sidebar 選取列與 Inspector」改成只在 Sidebar |
| Docs/KNOWN_ISSUES.md | 第 42 行改成「只列 Claude Code 與 Codex 窗格；讀不到狀態時卡片內只有一行說明」 |

## 7. 測試

### 7.1 自動測試

`AgentSectionViewTests` 改寫成 `AgentWorkbenchViewTests`（卡片與區段）與 Inspector 整合測試，涵蓋：

- 只列 AI 窗格：Workspace 有 Claude、Codex、shell 各一個窗格時，只有兩張卡片，順序照 Tab。
- 作用中卡片標題是 Text Emphasized，其他是 Text；沒有任何卡片有底色。
- 回答摘要最多 3 行（`maximumNumberOfLines == 3`），tooltip 是完整預覽；沒有回答時隱藏。
- 子代理只列 RUN／FAIL；只有已完成的子代理時整段隱藏；計數仍是「N 執行中/M」。
- 第二行：有提示時是提示摘要、回答完成只寫「回答完成」、claude 仍在等時是「在等你：…」、其他是 `lastActionText`。
- 狀態欄位與 `manager.status(of:in:)` 相同（含「回答完成」的 WAIT）。
- 讀不到狀態、沒有 AI 窗格、沒有 Workspace 三種空狀態。
- 點卡片呼叫 `onRevealSession`，帶正確的 `sessionID`。
- 每 2 秒更新、卡片組成不變時，卡片 View 是同一個物件（不重建）。
- 精簡版面：狀態欄位只有符號、子代理沒有經過時間。
- 卡片很多時區段在 Inspector 內捲動，Inspector 不撐高視窗。
- 保留並改寫：`testLastActionText`、`testSubagentRowAccessibilityLabel`、`testCodexPaneCardUsesCodexWording`。

`StatusConsistencyTests` 的 `rosterBadge(tabNumber:in:)` 改成找 accessibility label 含 `Tab N` 的卡片上的狀態欄位，原有斷言不變。

### 7.2 實機驗收（Debug 版）

- 一個 Workspace 開兩個 Tab 的 Claude Code、一個 shell、一個 Codex（若有）：卡片數、順序、作用中粗體。
- 讓 Claude 回答完：Sidebar 與卡片同時 WAIT，第二行「回答完成」，第三行是回答。
- 派子代理：卡片出現 RUN 子代理；完成後消失、計數保留。
- 拖窄 Inspector 到 260pt 以下；淺色／深色各一張離屏截圖。
- 點卡片跳到其他 Tab 的窗格；點窗格標題列「子代理 N」時 Inspector 捲到該卡片。

## 8. 風險

| 風險 | 等級 | 處理 |
|---|---|---|
| 每 2 秒重建卡片造成閃爍（Sidebar 曾發生過） | 中 | 5.2 以 `sessionID` 保留卡片 View，只有組成改變才重排；有自動測試鎖住 |
| 狀態欄位改讀 `status(of:)` 後，「只有子代理在跑」時顯示和以前不同 | 低 | 已拍板（決定 7）；子代理樹仍顯示 RUN |
| 刪掉名冊後，`StatusConsistencyTests` 失去 Inspector 這一層 | 低 | 改成檢查卡片狀態欄位，覆蓋範圍不變 |
| 拿掉 Workspace 卡片後，Inspector 沒有 AI 窗格時幾乎是空的 | 低 | 顯示空狀態說明；Inspector 預設收起 |
