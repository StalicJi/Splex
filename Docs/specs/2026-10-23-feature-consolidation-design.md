# 功能整合與操作改善設計

日期：2026-10-23
狀態：已實作；待使用者實機驗收（見計畫「執行紀錄」）

## 1. 目的

Splex 的功能是一個一個長出來的：Agent 狀態、需要注意、任務一條龍、審閱意見、Git 歷史、終端機搜尋。每個功能單獨看都合理，但放在一起有三類問題：

- **同一件事有好幾個答案。** 「在等你」有兩個來源：提示佇列與 claude 的即時狀態（`WorkspaceManager.status(of:)` 與 `AgentBadge.isWaitingForUser`）。看過一眼沒回答就切走，Sidebar 會變回 RUN，窗格標題列卻可能同時有兩個 WAIT。終端機計數 `1/2` 在 Sidebar 與 Inspector 的算法也不同。
- **同一個動作從不同入口進去，結果不同。** ⇧⌘U 會收起 Git 歷史並交出焦點；系統通知只切窗格（`AttentionNotifier.swift:123`）；Inspector 名冊只設作用中窗格（`InspectorViewController.swift:255`）。
- **審閱與終端機互相卡住。** 審閱中 claude 要授權時，「貼到 claude」叫你先回終端機（review-feedback spec:108），回終端機卻要丟掉意見（同 spec:117）。被審閱畫面蓋住的終端機仍被當成「正在看」，提示被吞掉（`WorkspaceManager.swift:688-698`）；跳轉時焦點還會交給被蓋住的終端機（`WorkspaceContentViewController.swift:256` 只擋 Git 歷史），打的字會送進看不見的授權對話框。

這份設計由 2026-10-22～23 的 2 對 2 對抗討論產生：A 隊（以任務生命週期為中心）與 B 隊（以終端機骨架為中心）各自提案、交叉質詢、修正答辯，最後由裁判彙整，並經使用者拍板第 3 節的 4 項決定。原則是**不新增大型概念**：骨架維持 Sidebar、Tab、窗格、Inspector、狀態列與選單，把重複的資訊與入口收斂到既有位置，補上缺的鍵盤入口與說明。

**成功標準**

- 只要 claude 還在等你（授權、回覆），所有層級（Sidebar、Tab、窗格標題列、狀態列、Inspector）都顯示 WAIT；看過一眼不會讓它消失。
- 審閱或看 Git 歷史時，提示照常進來；鍵盤焦點與終端機指令永遠不會作用在看不見的終端機上。
- 審閱到一半可以回終端機回答 claude，再回到審閱，意見都還在。
- 從 ⇧⌘U、需要注意清單、系統通知、Inspector 名冊跳到一個終端機，結果完全一樣。
- 建任務 → 審閱 → 留意見 → 貼回 → 合併，全程可以只用鍵盤。
- 狀態字、數字、圖示的意思，都能在畫面上或「說明」選單查到。
- **既有功能一項都不少**（第 11 節逐項對照），每一項整合都有自動測試或明列的實機驗收。

## 2. 範圍

**包含**

- 第 4 節的 C1～C13 共 13 項整合，以及開工前的 Phase 0 測試保護網。
- 推翻 review-feedback spec 的三條規則（spec:30、:117、:121），改成「離開審閱保留意見」（C3）。
- 新增「任務」選單、⌥⌘R、⇧⌘M、⌥⌘U 三個快捷鍵，以及「說明」選單。

**不包含**

- 新的大型畫面：Mission Control、命令面板、浮動 HUD、常駐的待辦清單視窗。
- Git 歷史與審閱合併成同一個畫面（資料來源與目的不同，只統一覆蓋規則）。
- 狀態列改成常駐在覆蓋畫面之外（會重排三選一版面，`setChrome` :410-413）。
- 新增 `SessionStatus` 的種類：回答完成維持 WAIT（決定 1）。
- Codex 的 WAIT：Codex 的紀錄沒有等授權的事件（`AgentMonitor.swift:4-5`），維持靠 Codex 自己送的通知。
- 意見持久化到磁碟：意見仍只存在記憶體，重開 App 不保留。
- 意見編輯框的草稿：離開審閱時仍照現在清掉（`ReviewCommentsViewTests.testDraftClearedAfterSaveAndWhenLeavingReview` 原樣通過）。
- 原生 sheet（新任務、Workspace 設定、合併）的字級：DESIGN.md 的 One Size 規範外框，sheet 用 macOS 慣例的 13pt。
- 窗格標題列的目錄顯示規則、Inspector 的 Workspace 卡片：不動。

## 3. 已拍板的決定

| # | 決定 | 理由 |
|---|---|---|
| 1 | **回答完成維持 WAIT 色塊與閃爍**，不新增 DONE 狀態 | 回答完成是「可以審閱了」的觸發點，屬於「輪到你」；和「等你授權」的差別交給 Sidebar 第二行的文字（「回答完成：…」「在等你：等你授權」） |
| 2 | **離開審閱保留意見**，推翻 review-feedback spec:30、:117、:121 | 原規則和 spec:108 互相矛盾，造成審閱中 claude 要授權時的死結 |
| 3 | **選單快捷鍵在 XCTest 測不了時，改由實機驗收** | Phase 0 先嘗試建立選單派送的測試支架；跑不通就在計畫與 PR 寫明這部分證據較弱 |
| 4 | **直接在 main 上實作**，不開分支 | 使用者指定 |

## 4. 整合項目

### Phase 0：測試保護網（不改功能）

開工前先把「現在的行為」鎖住，之後每一階段改動才知道有沒有退化。

- **移除測試裡的 `setenv`。** `InheritedClaudeEnvironmentTests.swift:33-35` 用 `setenv`，`TaskGitTests.swift:19` 的註解寫明改過環境變數後 libghostty 讀設定檔會當掉。`InheritedClaudeEnvironment.removeFromProcess` 改成可注入 environment 與 unset 函式，測試不再改動行程環境。
- **鎖住既有快捷鍵。** `testExistingShortcutsArePreserved` 把第 7.3 節列為「不變」的每個 `(key, modifiers, action)` 逐一斷言。
- **鎖住會被改到的現有行為。** ⇧⌘U 與鈴鐺選單到得了子代理失敗；回答完成顯示 WAIT 色塊並閃爍；Dock 數字只算還沒看過的提示；Sidebar 右鍵選單、狀態列、已結束窗格、調整窗格大小、外觀選單的現有行為。
- **選單快捷鍵測試支架。** 用既有的 ⌥⌘G 試 `NSApp.mainMenu = MainMenu.make()` → 視窗成為 key → `NSApp.mainMenu?.performKeyEquivalent(with:)`。跑得通，之後的 ⌥⌘R、⇧⌘M、⌥⌘U 都走它；跑不通，依決定 3 改成「選單結構斷言＋`sendAction`」，真正的按鍵交給實機驗收。
- **處理基準失敗。** `GitHistoryViewTests.testLogColumnCollapsesAndRestores` 在 main 上穩定失敗。查出原因修好；修不好就標 `XCTExpectFailure` 並寫明原因，讓「全部通過」成為可判定的門檻。

### C1：狀態只有一個來源

**現況。** 「在等你」來自兩處：提示佇列（看過就清掉，`WorkspaceManager.swift:645`、:695-698）與 `AgentBadge.isWaitingForUser`（只畫在窗格標題列與 Inspector）。`AgentMonitor` 對同一次等待只提示一次，所以看過一眼沒回答就切走，Sidebar、Tab、Dock、⇧⌘U 都不再知道它在等。

**規則。**

- 新增值型別 `AgentWaiting(text:since:)`：在等什麼（例如「等你授權」）、從什麼時候開始等。`AgentMonitor.apply` 每一輪呼叫 `manager.setAgentWaiting(_:for:)`，claude 不再等、Session 結束或登記檔消失時清掉。
- `status(of:)` 取「提示的狀態」與「claude 在等 ? WAIT : nil」兩者較高的；兩者都沒有才看程序存活。`status(ofWorkspace:)` 與 Tab 旗標都由它彙總。
- **Tab 旗標。** 任一窗格有提示或 claude 仍在等時，取它們的彙總；否則照現在看作用中窗格，所以作用中窗格結束時的 EXIT 保留。
- **Sidebar 第二行**依序取第一個成立的：
  1. 還沒看過的提示摘要（現有：「在等你：…」「回答完成：…」「子代理失敗：…」等）
  2. claude 仍在等你：「在等你：<AgentWaiting.text>」（新增）
  3. 任務 Workspace：「任務 · <任務狀態>」，任務的 claude 閒置而且沒有提示時加「 · claude 閒置」，有未貼上的意見時加「 · 意見 N」（新增後兩段）
  4. branch
  5. 目錄
- 回答完成、響鈴、通知、子代理失敗的提示規則不變；Dock 數字仍只算還沒看過的提示。
- Codex 窗格永遠不寫入 `agentWaiting`。

**效果。** 看一眼沒回答就切走，它仍然是 WAIT，第二行寫出在等什麼；回答完、claude 開始忙，所有層級在下一輪 refresh 同時回到 RUN。

### C2：終端機被蓋住的規則

**現況。** Git 歷史開著時會停用終端機選單指令（`MainWindowController.swift:882-884`），焦點也會擋（`WorkspaceContentViewController.swift:256`）；審閱開著時兩者都沒擋。`viewedSessionID` 不知道終端機被蓋住，被蓋住的作用中窗格仍算「正在看」，提示被擋下（`WorkspaceManager.swift:609`）。

**規則。** 新增唯一的判斷 `isTerminalCovered`：目前的 Workspace 正在顯示 Git 歷史或審閱。四條規則都讀它：

1. `validateMenuItem` 停用終端機指令（新增 Tab、切換 Tab、關閉 Tab、分割、選擇／調整窗格、放大、關閉窗格）。
2. 上述 action 開頭加 guard，擋住不經過選單的直接呼叫。
3. `focusActiveTerminal` 在被蓋住時不交焦點（取代現在只擋 Git 歷史的 guard）。
4. 被蓋住時 `viewedSessionID` 為 nil，不算「正在看」。

`WorkspaceManager` 以注入 closure 取得 `isTerminalCovered`，方式和現有的 `isAppActive` 相同。覆蓋狀態改變時（開關 Git 歷史、進出審閱）通知 manager 跑一次 `reconcileAttention`，讓「重新露出來的終端機」的提示當場算看過。

**開始審閱時**，清掉該任務 claude 的「回答完成」提示（你已經看到它做完、正在處理）；等你授權、子代理失敗的提示保留。

> 2026-10-23 後續決定：改成 DESIGN.md 的 The Answered Rule，開始審閱不再清掉回答完成；回答完成只在使用者於該窗格輸入、或 AI CLI 開始新的一輪時清掉，正在看的窗格也照樣顯示 WAIT。下方 Phase 計畫裡提到審閱清除與 `testStartingReviewClearsAnsweredNoticeOnly` 的部分以此為準（該測試改為 `testStartingReviewKeepsAnsweredNotice`）。

### C3：審閱可以暫離，意見保留

**現況。** `tasks.onChange` 用 `reviewComments.keepOnly(reviewing)` 清掉不在審閱中的任務的意見（`MainWindowController.swift:142-144`）；繼續修改、Esc、開 Git 歷史前都要確認「丟掉 N 則未貼上的意見？」（`confirmDroppingComments`，:548）。

**規則。**

- `keepOnly` 的範圍改成「還存在的任務」。意見只在三種情況清掉：貼上成功、丟棄任務、合併時確認丟掉。
- 繼續修改、Esc、⌥⌘R、開 Git 歷史、從 `reveal` 離開審閱，都**不再詢問**，意見保留。
- 只有合併會問：「合併會結束任務，N 則意見還沒貼，要丟掉嗎？」。
- 任務進行中而且有未貼上的意見時，Sidebar 第二行與任務列顯示「意見 N」。
- 回到審閱時，先載入**有意見的那些檔案**的 diff 再比對錨點，讓「位置已變動」也涵蓋沒打開的檔案（補足 review-feedback spec:79 的限制）。比對規則沿用 spec:78。
- 意見編輯框的草稿照舊在離開審閱時清掉。

**效果。** 審閱中 claude 要授權：⌥⌘R 回終端機 → 回答 → 等 claude 做完這一輪 → ⌥⌘R 回到審閱，意見還在，位置變了的會標出來 → ⌘↩ 貼上。

### C4：統一跳轉 `reveal`，⇧⌘U 會輪流

**規則。** 新增 `MainWindowController.reveal(_ sessionID:)`，依序：

1. 選到那個 Workspace、Tab、窗格，清掉它的提示（現有 `revealSession`）。
2. 收起 Git 歷史。
3. 該窗格所在 Workspace 的任務在審閱中時，讓任務回到進行中（C3 之後意見保留，沒有代價）。
4. 把焦點交給終端機（經過 C2 的檢查，這時已經不會被蓋住）。
5. 記下這個 session 的 `lastVisitedAt`（manager 內部資料，不對外公開）。

四個入口都改走它：⇧⌘U、需要注意清單的項目、系統通知（`AttentionNotifier` 改成注入 reveal closure）、Inspector 名冊點選。

**⇧⌘U 的順序：**

1. 還沒看過的提示，不分種類（包含子代理失敗），新的在前。這和現在的 `jumpToLatestAttention` 相同。
2. 看過但 claude 仍在等的 session，依 `lastVisitedAt` 由舊到新（最久沒去看的在前）。
3. 跳過目前畫面上的那一個 session。

兩種都沒有時，選單項目停用。連按就能把所有在等你的繞完，刻意擱著的那一個不會卡住後面的。

### C5：需要注意清單

工具列的鈴鐺選單（`AttentionMenu`）改成全 App 的「需要注意」清單，仍是原生 `NSMenu`，兩段：

- **新的（N）**：還沒看過的提示，新的在前。每一項寫「Workspace · 終端機」、時間與摘要。
- **看過、仍在等你（M）**：claude 仍在等、但提示已經看過的 session，依「最久沒去看」排序，寫「等你授權 · 已等 4 分鐘」。

同一個 session 只列一次（有新提示時列在「新的」）。底部是「跳到下一個需要注意的終端機 ⇧⌘U」。項目不畫狀態字（NSMenu 項目不是 `StatusBadge`，見 DESIGN.md「所有狀態顯示都使用 `StatusBadge`」），由分段標題說明。點項目走 `reveal`。

- **空的時候**：停用項目「沒有需要注意的終端機」，下一行「claude 在等你、回答完成、子代理失敗、響鈴或送出通知時會列在這裡」。
- **鍵盤入口**：Workspace 選單新增「顯示需要注意清單」⌥⌘U。
- **彈出位置**：從工具列按鈕點，維持現在在滑鼠位置彈出；從選單或快捷鍵叫出，固定在內容區右上角。工具列項目維持一般 `NSToolbarItem`，不改成自訂 view（`MainWindowController.swift:407` 的註解：icon 大小才一致）。彈出動作抽成可注入的 presenter，方便測試。
- **工具列項目**：label 從「通知」改成「需要注意」；有內容時 tooltip 寫「需要注意（新的 N、仍在等你 M）」，把它和 Dock 數字（只算新的）的差別寫出來。

### C6：窗格標題列只有一個 WAIT

**現況。** WAIT 時，`StatusBadge` 的符號（`PaneHeaderView.swift:56`）與 `AgentBadgeView` 自畫的色塊（`AgentBadgeView.swift:73-80`）同時出現；WAIT 時子代理數 `●N` 被藏起來。`AgentBadgeView` 沒用 `StatusBadge`，違反 DESIGN.md。

**規則。**

- 窗格標題列的 `StatusBadge` 在 WAIT 時切成完整樣式（色塊＋狀態字），其他狀態維持只有符號。
- `AgentBadgeView` 改名 `SubagentCountView`，只顯示文字「子代理 N」（0 個時隱藏），WAIT 時也顯示。點一下打開 Inspector 並把這個窗格設為作用中。
- `AgentBadge` 拿掉 `isWaitingForUser`，等待改由 C1 的 `agentWaiting` 表達。

### C7：終端機計數只有一個定義

Sidebar 的 `1/2` 算程序存活（`WorkspaceSidebarViewController.swift:373-377`），Inspector TERMINALS 的 `1/2` 算 RUN＋WAIT（`InspectorViewController.swift:169`）。新增 `RunningCount(running:total:)`，帶 `text`（全部在跑時只寫 `2`，否則 `1/2`）與 `spokenText`（「2 個終端機，1 個執行中」），由 `manager.sessionCounts(in:)` 產生，兩處共用，以 Sidebar 現在的規則為準。子代理計數維持「1 執行中/3」。

### C8：任務選單與鍵盤審閱

**新增「任務」選單**（放在 Workspace 與編輯之間）：

```
新任務…                     ⇧⌘N   ← 從 Workspace 選單搬來，鍵不變
───
審閱變更                    ⌥⌘R   ← 審閱中顯示成「回到終端機」
貼到 claude                       ← 不綁鍵（審閱畫面內的 ⌘↩ 不變）
合併…                       ⇧⌘M   ← 只在審閱中可用，先開 sheet 確認
───
重試清理
丟棄任務…
只移除紀錄…
```

只有目前 Workspace 是任務 Workspace、狀態允許時才啟用，條件和任務列按鈕相同。

**鍵盤審閱：**

- 進入審閱時焦點交給檔案清單（取代現在只交給根 View，`TaskReviewViewController.swift:143`）。
- `GitChangesPane` 設定 key view loop：搜尋檔案 → 檔案清單 → diff 表格，Tab／⇧Tab 循環。Git 歷史共用這個元件，行為一起受惠。
- 在審閱的 diff 表格選取行後按 Return＝「加入意見…」。並排 diff 用鍵盤時沒有 `clickedColumn`（`GitDiffView.swift:309`），預設錨定在新版那一側；選取範圍只有刪除行時錨定在舊版那一側。雙擊與右鍵保留。
- Git 歷史的 diff 按 Return 不做任何事（Git 歷史沒有留言功能）。
- Esc 在檔案清單或 diff 上照舊沿 responder chain 到 `ReviewRootView.cancelOperation`，離開審閱（C3 之後不丟意見）。

### C9：任務列寫出「下一步」

任務列的狀態字後面加一句下一步，claude 的狀態用 `ReviewFeedbackDelivery` 既有的 claude 窗格查找（和「貼到 claude」用同一個函式），不另做一份：

| 情況 | 任務列顯示 |
|---|---|
| 進行中，claude 閒置 | 「下一步：審閱（⌥⌘R）」 |
| 進行中，claude 在忙 | 「claude 在做，等它做完再審閱」 |
| 進行中，claude 在等你 | 「claude 在等你回覆」或「claude 在等你授權」 |
| 進行中，讀不到 claude 狀態 | 「claude 啟動中…」 |
| 進行中，沒有執行中的 claude | 「沒有執行中的 claude，可以審閱」 |
| 審閱中，claude 閒置 | 「下一步：貼意見（⌘↩）或合併（⇧⌘M）」 |
| 審閱中，claude 在忙 | 「claude 在做，等它做完再貼意見」 |
| 審閱中，claude 在等你 | 「claude 在等你授權 · ⌥⌘R 回到終端機（意見保留）」 |

清理未完成、worktree 遺失等狀態維持現有的主按鈕與說明，不加下一步。

### C10：任務的生命週期動作集中在任務列

**現況。** 「繼續修改」「丟棄…」同時出現在任務列（`TaskBarView.swift:117-136`）與審閱摘要列（`TaskReviewViewController.swift:83-98`）；「合併…」只在審閱摘要列。Focus Mode 會隱藏任務列（`WorkspaceContentViewController.swift:398-402`），但審閱畫面照樣顯示。

**規則。**

- **任務列負責生命週期。** 進行中：「審閱變更」；審閱中：「繼續修改」＋「合併…」；清理未完成：「重試清理」；⋯ 選單：「丟棄任務…」「只移除紀錄…」。
- **審閱摘要列只負責內容。** 摘要、並排切換、意見 (N)、貼到 claude ⌘↩、重新整理 ⌘R。
- **Focus Mode。** 只收終端機的外框；任務在審閱中時，任務列保留顯示。
- **窄視窗。** 最小視窗 640pt、Sidebar 展開時，任務列依序截斷：錯誤訊息 → `branch ← 基底`（中段截斷）→ 名稱；狀態字與兩顆按鈕不壓縮。

### C11：用詞、圖示、字級

見第 6 節術語對照。另外：

- 窗格標題列的分割按鈕從 `+` 改成 `rectangle.righthalf.inset.filled`（`+` 同時代表新增 Workspace、新增 Tab、分割；`rectangle.split.2x1` 已是 diff 並排的圖示，`GitChangesPane.swift:327`），`accessibilityDescription` 為「向右分割」。
- `SessionPlaceholderView` 的標題 `NSFont.systemFontSize + 1`（14pt）改成 12pt（屬於外框，套 One Size）。
- 孤兒任務名稱的 tooltip 改成「說明＋空一行＋`失敗訊息：<原始訊息>`」，原始訊息不能被蓋掉（`WorkspaceSidebarViewController.swift:172` 是唯一看得到失敗原因的地方）。

### C12：狀態說明與用量空狀態

- **「說明」選單**，設成 `NSApp.helpMenu`，只放一個項目「狀態與數字說明…」，打開非 modal 的面板。這樣 Help 搜尋只會找到一個能執行的項目，不會出現一堆停用的說明文字。
- **面板內容**用真的 `StatusBadge` 畫，內容由 `SessionStatus.allCases` 與 `StatusIndicator` 產生，新增狀態時不會漏：
  - 終端機：WAIT 輪到你（claude 等你授權或回覆、回答完成、響鈴或送出通知）；FAIL 啟動失敗或子代理失敗；RUN 程序還在跑（claude 閒置也算，任務會另外寫「claude 閒置」）；EXIT 已結束，可以重新啟動。
  - 主對話與子代理（Inspector）：IDLE、DONE、STOP。
  - 數字：`1/2` 執行中／全部終端機；「子代理 2」；「1 執行中/3」；工具列「新的 N、仍在等你 M」與 Dock 只算新的；`5h 34%` 是 AI 用量，Claude 需要 statusline 寫出 `~/.claude/splex-usage.json`。
- **設定視窗的用量來源**：勾選了但讀不到資料時，寫「目前讀不到 Claude Code 用量：需要 statusline 寫出 `~/.claude/splex-usage.json`」。`SettingsWindowController` 改成可注入用量讀取，方便測試。

### C13：文件同步

每個階段結束時同步，最後整體核對一次：

- DESIGN.md：標題列右側的按鈕（:184）、窗格標題列 WAIT 改用完整樣式、Agent 狀態段落、新增五條規則（狀態單一來源、覆蓋規則、計數格式、任務動作位置、畫面動作都有選單項目）。
- PRODUCT.md:31-32（Inspector 不再是佔位、Agent 偵測已完成）。
- Docs/KNOWN_ISSUES.md:42。
- review-feedback spec :30、:117、:121：標註被本 spec 的 C3 取代。
- `WorkspaceContentViewController.swift:5` 的過時註解。

## 5. 畫面分工

| 區塊 | 唯一職責 | 這次的變更 |
|---|---|---|
| 選單列 | 每個動作的完整索引與快捷鍵 | 新增「任務」「說明」選單；Workspace 選單加 ⌥⌘U |
| 標題列 | 品牌、Sidebar 切換、Tab、三顆全域按鈕（Git 歷史、需要注意、Inspector） | 鈴鐺改名「需要注意」 |
| Sidebar | 所有 Workspace 一眼掃完 | 狀態讀 C1；第二行規則；計數用 C7 |
| Tab 列 | 目前 Workspace 的 Tab | 旗標涵蓋非作用中窗格仍在等的 claude，作用中窗格的 EXIT 保留 |
| 窗格標題列 | 這個窗格是誰、在做什麼 | 只剩一個 WAIT；「子代理 N」 |
| 終端機區 | 主角 | 被蓋住時拿不到焦點、指令停用、不算正在看 |
| 任務列 | 任務走到哪、下一步做什麼、生命週期動作 | 下一步一句話；意見數；審閱中有「合併…」；Focus Mode 下審閱中保留 |
| 審閱畫面 | 看 diff、留意見、貼回 | 只負責內容；焦點交給檔案清單；Return 加入意見；離開不丟意見 |
| Inspector | 單一 Workspace 的細節，預設收起 | 計數用 C7；名冊點選走 `reveal` |
| 狀態列 | 作用中終端機的狀態、branch、路徑、用量 | 狀態讀 C1；快捷鍵符號順序 |
| 需要注意清單 | 全 App「輪到你」的名單 | 兩段；⌥⌘U；點選走 `reveal` |
| 說明面板 | 狀態字與數字的圖例 | 新增 |

**主視窗：審閱中，claude 在等你授權**

```
選單列：Splex│Workspace│任務│編輯›尋找│終端機│顯示方式│視窗│說明
標題列：[Splex][⊟]│(審閱中 Tab 列收起)                       [Git 歷史][需要注意][Inspector]
┌Sidebar─────────────────────┬內容區──────────────────────────────────────────────────────┐
│WORKSPACES               +  │[☑ Fix Login  task/fix-login ← main │ 審閱中 · 意見 2              │
│ WAIT Fix Login        ⌘1   │  claude 在等你授權 · ⌥⌘R 回到終端機（意見保留）  [繼續修改][合併…] ⋯]│
│  在等你：等你授權       1  │┌審閱摘要列──────────────────────────────────────────────────┐│
│ WAIT Docs             ⌘2   ││ 修改 3 個檔案 +40 −2 · main 已前進 1 個 commit                ││
│  回答完成：好了         1  ││                  [並排][意見 (2)][貼到 claude ⌘↩][重新整理]   ││
│  ◐   API              ⌘3   │├──────────────────────────────────────────────────────────┤│
│  任務 · 進行中 · claude 閒置│ 檔案清單 │ diff（選取行後按 Return 加入意見；雙擊、右鍵也可以）  ││
│QUICK ACCESS ...            │└──────────────────────────────────────────────────────────┘│
└────────────────────────────┴────────────────────────────────────────────────────────────┘
```

**窗格標題列**

```
│[■WAIT][AI] 子代理 2  claude          … ⤢ ◧ × │  ← 唯一的色塊
│[◐][AI] claude-2  ~/w/app/sub          … ⤢ ◧ × │
```

**需要注意清單**（點按鈕在滑鼠位置；⌥⌘U 在內容區右上角）

```
 新的（2）
   Other · claude-3       10:42 · 在等你：等你回覆
   Docs · claude          10:40 · 回答完成：好了
 ─────────
 看過、仍在等你（2）
   App · claude-2         等你授權 · 已等 4 分鐘
   Fix Login · claude     等你授權 · 已等 1 分鐘
 ─────────
 跳到下一個需要注意的終端機            ⇧⌘U
```

## 6. 術語對照

| 現在 | 改成 | 位置 |
|---|---|---|
| WAIT 的語音名稱「需要注意」（`StatusBadge.swift:225`） | 「輪到你」；tooltip 照 DESIGN.md 等於語音名稱 | 所有 `StatusBadge` |
| 工具列「通知」、tooltip「需要注意的終端機」 | label「需要注意」；tooltip「需要注意（新的 N、仍在等你 M）」 | 標題列 |
| 「跳到需要注意的終端機」 | 「跳到下一個需要注意的終端機」 | Workspace 選單 |
| 鈴鐺選單空的時候「沒有需要注意的終端機」 | 同一行，加一行說明會列出什麼 | 需要注意清單 |
| `●2` | 「子代理 2」 | 窗格標題列 |
| 「審閱」 | 「審閱變更」 | 任務列、任務選單 |
| 「丟棄…」 | 「丟棄任務…」 | 任務列 ⋯、孤兒區、審閱、任務選單 |
| 「移除紀錄…」 | 「只移除紀錄…」 | 任務列 ⋯、孤兒區、任務選單 |
| 任務 Workspace 的「刪除 Workspace…」 | 動態改成「丟棄任務…」，走丟棄任務的確認 | Workspace 選單、Sidebar 右鍵 |
| Sidebar 右鍵「設定…」 | 「Workspace 設定…」 | Sidebar 右鍵 |
| 「繼續修改」的 tooltip | 「回到終端機，意見會保留（Esc／⌥⌘R）」 | 任務列 |
| 「丟掉 N 則未貼上的意見？」 | 只在合併時：「合併會結束任務，N 則意見還沒貼，要丟掉嗎？」 | 合併確認 |
| 「關閉終端機（⌘W）」（`PaneHeaderView.swift:183`、:245） | 「關閉窗格（⌘W）」，和選單一致 | 窗格標題列 |
| 「⌘⇧↩」（`PaneHeaderView.swift:178`） | 「⇧⌘↩」，和選單符號順序一致 | tooltip、狀態列 |
| 搜尋列「往上找（⌘G）」 | 「尋找下一個：往上（⌘G）」「尋找上一個：往下（⇧⌘G）」；選單標題不動 | 搜尋列 tooltip |
| 已結束窗格「重新啟動」 | 「重新啟動這個終端機」 | 已結束窗格 |
| 「worktree 遺失」「清理未完成」 | 名稱不變，tooltip 寫出原因與能做什麼；清理未完成附原始失敗訊息 | 任務列、Sidebar |
| Repository、WORKSPACES 等英文區段標題、子代理「1 執行中/3」 | **保留** | — |

## 7. 快捷鍵與選單

### 7.1 新增與改行為

| 鍵 | 動作 | 範圍 | 變更 |
|---|---|---|---|
| ⇧⌘U | 跳到下一個需要注意的終端機 | 全域 | 改行為：加上「看過仍在等」並輪流（C4） |
| ⌥⌘U | 顯示需要注意清單 | 全域 | 新增 |
| ⌥⌘R | 審閱變更 ⇄ 回到終端機 | 任務 Workspace | 新增；和 ⌥⌘G、⌥⌘F 同屬「切換覆蓋畫面」 |
| ⇧⌘M | 合併… | 審閱中 | 新增；先開 sheet，不會直接改寫 branch |
| Tab／⇧Tab | 搜尋檔案 → 檔案清單 → diff | 審閱、Git 歷史 | 新增 key view loop |
| Return | 加入意見 | 審閱 diff 有選取行時 | 新增；雙擊、右鍵保留 |
| Esc | 離開審閱 | 審閱 | 不再丟意見；popover 開著時先關 popover（不變） |
| ⇧⌘N | 新任務 | 全域 | 選單項目搬到「任務」，鍵不變 |

### 7.2 衝突查證

MainMenu 裡 u 只有 ⇧⌘U（:65），r 只有 ⇧⌘R（:45），m 只有 ⌘M（視窗選單）；Ghostty 的 `Vendor/ghostty/src/config/Config.zig` 沒有 u、r、m 的預設綁定。使用者自訂的 Ghostty keybind 放進實機驗收（`ghostty +list-keybinds`）。

### 7.3 維持不變（由 `testExistingShortcutsArePreserved` 鎖住）

⌘N、⌘1–9、⌃⌘[ ]、⇧⌘L、⇧⌘R、⌘I、⇧⌘W、⇧⌘O、⌥⌘O、⌘T、⇧⌘[ ]、⌃1–9、⌥⌘W、⌘D、⇧⌘D、⌘[ ]、⌥⌘方向鍵、⌃⌘方向鍵、⌃⌘=、⇧⌘↩、⌘W、⌘F、⌘G、⇧⌘G、⌘E、⌘B、⌃⌘I、⌥⌘G、⌥⌘F、⌘,、⌘Q。審閱與 Git 歷史內的 ⌘↩、⌘R、⌥⌘↑↓、⌥⌘B 也不變。

## 8. 架構

### 8.1 Workspace 層

- `AgentWaiting`（值型別）：`text`、`since`。
- `WorkspaceManager`
  - 新增 `setAgentWaiting(_:for:)`、`agentWaiting(for:)`；內部保存每個 session 的 `lastVisitedAt`。
  - 新增注入 `isTerminalCovered: () -> Bool`，`viewedSessionID` 讀它；新增 `terminalCoverageDidChange()` 觸發 `reconcileAttention`。
  - `status(of:)` 合併 `agentWaiting`；新增 `sessionCounts(in:) -> RunningCount`。
  - `jumpToLatestAttention` 改成 C4 的順序，跳過目前畫面上的 session。
  - 開始審閱時清掉該任務 claude 的 `.agent(.answered)` 提示的入口。
- `AgentMonitor.apply`：每一輪寫入 `agentWaiting`；Codex 不寫。
- `AgentBadge`：拿掉 `isWaitingForUser`。
- `ReviewCommentBook`：`keepOnly` 的呼叫端改成傳「還存在的任務」。
- `ReviewFeedbackDelivery`：找任務 claude 窗格的函式改成 internal，給 C9 共用。
- `InheritedClaudeEnvironment.removeFromProcess`：可注入 environment 與 unset。

### 8.2 UI 層

- `MainWindowController`：`reveal(_:)`；任務選單的 action 與 `validateMenuItem`；終端機指令以 `isTerminalCovered` 停用並在 action 開頭 guard；需要注意清單的 presenter；`confirmDroppingComments` 只留合併的版本。
- `MainMenu`：「任務」「說明」選單；Workspace 選單加 ⌥⌘U、搬走 ⇧⌘N；說明選單設成 `NSApp.helpMenu`。
- `AttentionMenu`：改成兩段的需要注意清單（建議把「要列哪些項目」抽成可單獨測試的純函式，選單只負責呈現）。
- `AttentionNotifier`：開啟通知時呼叫注入的 reveal closure。
- `InspectorViewController`：名冊點選走 reveal；計數用 `RunningCount`。
- `WorkspaceSidebarViewController`：第二行規則；計數；右鍵改名；孤兒 tooltip。
- `TabStripView`／`WorkspaceContentViewController.tabStatus`：旗標規則。
- `PaneHeaderView`：WAIT 完整樣式、分割圖示、用詞；`AgentBadgeView` → `SubagentCountView`。
- `WorkspaceContentViewController`：`focusActiveTerminal` 讀 `isTerminalCovered`；覆蓋狀態改變時通知 manager；Focus Mode 下審閱中保留任務列。
- `TaskBarView`：下一步一句話、意見數、生命週期按鈕、截斷順序。
- `TaskReviewViewController`：拿掉生命週期按鈕；進入時焦點交給檔案清單；回到審閱時預先載入有意見的檔案。
- `GitChangesPane`：key view loop。
- `GitDiffView`：Return 加入意見（只在審閱的留言模式），錨點側邊規則。
- `StatusBadge`：語音名稱；新增唯讀 `isFlashing` 供測試讀取閃爍。
- `SessionPlaceholderView`：12pt、按鈕文字。
- `StatusLegendPanel`（新增）：說明面板。
- `SettingsWindowController`：用量讀取可注入；空狀態說明。

### 8.3 依賴順序

C2 是 C3、C4 的前提（離開審閱與跳轉都要靠覆蓋判斷保證焦點安全）；C3 是 C4 的前提（`reveal` 離開審閱時不能丟意見）；C1 是 C4、C5、C6 的前提；C8 的任務選單是 C10 的前提（Focus Mode 與窄視窗下仍有鍵盤入口）。

## 9. 錯誤處理與邊界情況

| 情況 | 行為 |
|---|---|
| claude 在等，使用者看過但沒回答 | 維持 WAIT；第二行「在等你：<原因>」；Dock 不再計入；⇧⌘U 第二輪會到 |
| claude 從等待變忙或閒置 | 下一輪 refresh 清掉 `agentWaiting`，所有層級同時更新 |
| Session 結束或登記檔消失 | 清掉 `agentWaiting` 與 `lastVisitedAt` |
| 一個 session 同時有新提示又仍在等 | 清單只列在「新的」；工具列與 Dock 計數只算一次 |
| 啟動失敗、程序已不在的 session | Sidebar 照舊顯示 FAIL；不進清單、不計入數字 |
| 審閱中，任務的 claude 要授權 | 提示照常進來（不算正在看）；任務列寫出 ⌥⌘R 回到終端機 |
| ⇧⌘U 的目標在審閱中的任務 | `reveal` 讓任務回到進行中，意見保留，焦點交給終端機 |
| 審閱或 Git 歷史開著時按 ⌘W、⌘D、⌘T | 選單停用；直接呼叫 action 也被 guard 擋下 |
| 回到審閱時，有意見的檔案已不在 diff 中 | 那則意見標「位置已變動」，仍會一起貼上（沿用 spec:78） |
| 合併時有未貼上的意見 | 先確認；取消則不合併、意見保留 |
| 選取範圍只有刪除行時按 Return | 錨定在舊版那一側 |
| Git 歷史的 diff 按 Return | 不做任何事 |
| 需要注意清單從溢出選單叫出 | 照「從選單叫出」處理，出現在內容區右上角 |
| 視窗 640pt、審閱中 | 任務列依 C10 的順序截斷，兩顆按鈕完整顯示 |
| Focus Mode 下審閱 | 任務列保留；離開審閱後任務列照舊隱藏 |
| Codex 窗格 | 不寫入 `agentWaiting`；Codex 自己送的通知照常成為提示 |

## 10. 預設值

| 項目 | 值 |
|---|---|
| WAIT 語音名稱 | 「輪到你」 |
| 回答完成的顯示 | WAIT 色塊＋閃爍（不變） |
| Dock 數字 | 只算還沒看過的提示（不變） |
| ⇧⌘U 順序 | 新的提示（新的在前）→ 仍在等的（最久沒去看的在前），跳過目前畫面上的 |
| 需要注意清單位置 | 點按鈕：滑鼠位置；⌥⌘U：內容區右上角 |
| 鍵盤加入意見的錨點 | 新版那一側；只有刪除行時舊版那一側 |
| 意見清除時機 | 貼上成功、丟棄任務、合併時確認丟掉 |
| 任務列截斷順序 | 錯誤訊息 → `branch ← 基底` → 名稱 |

## 11. 功能完整性對照

**沒有任何功能被移除或降級。** 刻意的行為改變只有兩處：(1) 離開審閱不再丟掉意見；(2) ⇧⌘U 的範圍變大並會輪流。其餘都是位置、文字或補上入口。

| 現有功能 | 整合後在哪、怎麼進入 | 行為 | 由哪個測試保證 |
|---|---|---|---|
| Workspace 清單（⌘N、⌘1–9、⌃⌘[ ]、⇧⌘L、拖曳排序、窗格拖入） | Sidebar | 不變 | `testDraggingWorkspaceRowReordersSidebar`、`testDroppingTerminalOnSidebarRowMovesItToThatWorkspace`、`testFocusWorkspaceListExpandsSidebarAndMovesKeyboardFocus`、`testCommandDigitSwitchesWorkspaceWithoutMenu`、`testExistingShortcutsArePreserved` |
| Sidebar 第二行 | Sidebar | 多了仍在等的原因、claude 閒置、意見數 | 改寫 `testSidebarSecondLineShowsTaskState`；新增 `testSidebarSecondLineKeepsWaitingTextAfterSeen`、`testTaskSecondLineShowsIdleClaude`、`testSidebarAndTaskBarShowUnpastedCount` |
| Sidebar 數量 | Sidebar | 和 Inspector 共用定義 | `RunningCountTests.*`、`testSidebarAndInspectorShowSameTerminalCount` |
| Sidebar 右鍵 | Sidebar | 改名；任務 Workspace 的刪除走丟棄 | `SidebarContextMenuTests.*` |
| Quick Access | Sidebar；⇧⌘O、⌥⌘O、⇧⌘N | 不變；「新任務」選單項目搬到「任務」 | `QuickAccessTests`、`testProjectsMenu*`、`testWorktreesMenu*`、改寫 `testNewTaskMenuItemAndQuickAccessButton` |
| 沒有 Workspace 的任務 | Sidebar | 改名；tooltip 保留失敗訊息 | `testCleanupFailedTaskWithoutWorkspaceAppearsInSidebarTaskArea`、`testMissingTaskWithoutWorkspaceCanBeDiscardedFromSidebar`、`testOrphanTooltipKeepsFailureMessage` |
| Tab 列與旗標 | 標題列 | 旗標涵蓋非作用中窗格的等待；EXIT 保留 | 改寫 `testTabStripAnnouncesAttentionAndWhichTabCloses`；`testControlDigitSwitchesTabWithoutMenu`、`testTabFlagShowsWaitingAgentInInactivePane`、`testTabFlagKeepsExitOfActivePane` |
| 窗格標題列 | 終端機區 | 一個 WAIT；「子代理 N」可點 | 改寫 `testPaneHeaderShowsAgentBadge`；`testWaitingPaneHeaderShowsExactlyOneWaitPlate`、`testRunningPaneHeaderStaysGlyphOnly`、`testSubagentCountOpensInspectorOnThatPane` |
| 窗格動作（…、放大、分割、關閉、拖曳） | 窗格標題列、終端機選單 | 改名、換分割圖示；被蓋住時停用 | `PaneHeaderTests`（改字）、`PaneLayoutTests`、`SplitTreeTests`、`testPaneSplitButtonUsesSplitSymbol`、`testTerminalCommandsAreDisabledWhileReviewing` |
| 已結束窗格 | 終端機區 | 改字、12pt | `testStoppedPaneShowsReasonAndRestartsInPlace` |
| 狀態列 | 底部 | 狀態讀 C1；改符號順序 | `testStatusBarHeightStaysFixedWhenRestartButtonAppears`、`StatusBarTests.testShowsZoomHintBranchPathAndRestart` |
| AI 用量 | 狀態列、設定 | 設定多了空狀態說明 | `AgentUsageTests`、`testSettingsExplainsProviderWithoutData` |
| Inspector | ⌃⌘I | 計數統一；名冊點選走 `reveal` | `AgentSectionViewTests`、`InspectorGroupViewTests`、`testInspector*`、`testEveryRevealEntryLeavesReviewAndFocusesVisibleTerminal` |
| 需要注意的各層標示 | 各層 | WAIT 持續到 claude 不再等；被蓋住時照常提示 | `WorkspaceAttentionTests`、`StatusConsistencyTests`、`AttentionWhileCoveredTests` |
| 回答完成 | 各層 | **不變**：WAIT 色塊＋閃爍 | Phase 0 `testAnsweredNoticeShowsWaitPlateAndFlashes`，之後每一階段原樣通過 |
| 子代理失敗可達性 | ⇧⌘U、清單「新的」 | **不變** | Phase 0 `testJumpAndMenuReachSubagentFailure` |
| Dock 數字與跳動 | Dock | 不變 | `testDockBadgeCountsUnseenNoticesOnly`、`testDockBadgeIgnoresSeenStillWaiting` |
| 鈴鐺選單 | 工具列、⌥⌘U | 兩段；點選走 `reveal` | 改寫 `testNotificationsToolbarItemListsAttentionAndRevealsTerminal`；`AttentionMenuTests.*` |
| 系統通知 | macOS | 點選走 `reveal` | `AttentionNotifierTests`、`testOpeningNotificationUsesSharedReveal` |
| ⇧⌘U | Workspace 選單 | 範圍變大、輪流 | `testJumpVisitsNewestAttentionFirst`、`testJumpSelectsTabAndPaneOfAttention`（原樣）、`testJumpRotatesThroughStillWaitingAgents`、`testJumpSkipsCurrentlyDisplayedSession`、`testJumpMenuItemEnabledWhileAgentStillWaiting` |
| 任務列 | 內容區頂端 | 下一步、意見數、審閱中有合併、Focus Mode 下審閱中保留 | `TaskBarTests`（改寫）、`testTaskBarShowsNextStep`、`testReviewShowsEachTaskActionExactlyOnce`、`testFocusModeHidesTaskBar`（原樣）、`testFocusModeKeepsTaskBarWhileReviewing`、`testReviewTaskBarFitsAt640` |
| 新任務 sheet | ⇧⌘N、Quick Access、任務選單 | 不變 | `NewTaskSheetTests` |
| 審閱（摘要、意見、貼上、⌘R、Esc） | 任務列、⌥⌘R、任務選單 | 離開保留意見；鍵盤路徑；生命週期按鈕移到任務列 | `TaskReviewViewTests`、`ReviewCommentsViewTests`、`ReviewFeedbackFlowTests`（部分改寫）、`GitDiffCommentingTests`、`ReviewCommentsKeptTests.*`、`ReviewKeyboardPathTests.*`、`TaskMenuTests.*` |
| 合併 | 任務列、⇧⌘M | 多了入口；有意見時仍確認 | `TaskMergeSheetTests`、`TaskManagerTests`、改寫 `testMergeWithCommentsConfirmsFirst`、`testMergeMenuOnlyEnabledWhileReviewing` |
| 丟棄、重試清理、只移除紀錄 | 任務列 ⋯、任務選單、右鍵、孤兒區 | 改名 | `testDiscardConfirmationListsWhatWillBeDeleted`、改寫 `testDiscardDoesNotAskAboutComments`、`TaskManagerTests` |
| Git 歷史（含翻譯） | ⌥⌘G | 開啟時不再問意見；共用 key view loop；Return 不做事 | `GitHistoryViewTests`、`GitCommitSummaryViewTests`、`GitDiffViewTests`、`testOpeningGitHistoryKeepsComments`、`testReturnInGitHistoryDiffDoesNothing` |
| 終端機搜尋 | ⌘F 等 | 只改 tooltip | `TerminalSearch*Tests`（改字）、`testFindSubmenuItems`（原樣） |
| 拖放檔案路徑 | 終端機 | 不變 | `TerminalDropContentTests` |
| Focus Mode | ⌥⌘F | 審閱中保留任務列，其餘不變 | `testFocusModeHidesEverythingButTerminalAndRestoresPreviousState`、`testFocusModeHidesPaneHeaders`、`testFocusModeKeepsTaskBarWhileReviewing` |
| 設定、Workspace 設定、外觀 | ⌘,、⌘I、顯示方式 | 不變或改字 | `testSettingsWindowSwitchesAppearance`、`WorkspaceSettingsSheetTests`、`testAppearanceItemsSelectMode` |
| Workspace 動作（重新命名、關閉、刪除、重新啟動） | 選單、右鍵 | 任務 Workspace 的刪除改名 | `testCloseWorkspaceMenuEnabledOnlyWithRunningSessions`、`testDeletingTaskWorkspaceGoesThroughDiscard` |
| Agent 監控 | 背景 | 多寫入 `agentWaiting` | `AgentMonitorTests`、`ClaudeActivityReaderTests`、`CodexActivityReaderTests`、`testCodexPaneNeverSetsAgentWaiting` |
| 結束確認、Session 還原 | — | 不變 | `QuitConfirmationTests`、`SessionRestoreTests` |
| 說明 | 選單列 | 新增 | `testHelpMenuHasSingleLegendItem`、`StatusLegendTests.*` |

## 12. 測試策略

### 12.1 共同約束

- 測試放在 `Tests/SplexTests`，沿用 `FakeTerminalEngine`、`FakeTaskGit`、`ClaudeHomeFixture`、`CodexHomeFixture`。
- **不用 `setenv`。** 前景狀態用 `WorkspaceManager(isAppActive:)` 注入，覆蓋狀態用新的 `isTerminalCovered` 注入。
- 在 View 裡處理的按鍵（Tab、Return、Esc、⌘↩）用 `window.sendEvent` 走完整派送（比照 `ReviewCommentsViewTests` 的做法），不要直接呼叫 `performKeyEquivalent`。
- 選單快捷鍵：Phase 0 支架跑得通就用支架；否則用「`MainMenu.make()` 結構斷言（鍵、修飾鍵、action）＋`NSApp.sendAction`＋`validateMenuItem`」，真正的按鍵列入實機驗收（決定 3）。
- 「在等你」「輪到你」用 `StatusBadge.status` 與語音標籤斷言，不比對畫面像素；圖示比對常數名稱，不比對 `tiffRepresentation`。
- **階段門檻：** 已知失敗清單以外全部通過；偶發的整合測試重跑 2 次仍失敗就擋下；該階段的實機驗收逐項打勾。Phase 0 修好 `setenv` 後全套跑 5 次並記錄，用來驗證或排除偶發失敗的嫌疑。

### 12.2 Phase 0

| 測試 | Given／When／Then |
|---|---|
| 改寫 `InheritedClaudeEnvironmentTests.testRemoveFromProcessUnsetsMatchingVariablesAndKeepsOthers` | 注入假的 environment 與記錄用的 unset → 只 unset 要清掉的名字；整個測試不呼叫 `setenv` |
| `MainMenuShortcutTests.testExistingShortcutsArePreserved` | 第 7.3 節每個鍵都在 `MainMenu.make()`，action 一致 |
| `MenuKeyEquivalentHarnessTests.testOptionCommandGTogglesGitHistoryThroughMenu` | 設好主選單、視窗成為 key → 對選單送 ⌥⌘G → 回傳 true、Git 歷史開著。失敗時依決定 3 處理並記錄 |
| `testJumpAndMenuReachSubagentFailure` | 背景 claude 子代理失敗 → `jumpToAttention` 後作用中窗格是它；鈴鐺選單列出「子代理失敗：…」 |
| `testAnsweredNoticeShowsWaitPlateAndFlashes` | 背景 answered → Sidebar 那一列 `.waiting`、有色塊、`isFlashing == true` |
| `testDockBadgeCountsUnseenNoticesOnly` | 背景 2 個提示 → `"2"`；reveal 一個後 `"1"` |
| `SidebarContextMenuTests.testContextMenuItems` | 先鎖住現在的項目，Phase 1 再改字 |
| `StatusBarTests.testShowsZoomHintBranchPathAndRestart` | 放大一個窗格、另一個結束 → 有放大提示、路徑、重新啟動；按下後兩個都有 live session |
| `testJumpToAttentionMenuActionClosesGitHistory` | Git 歷史開著、背景有提示 → `sendAction(jumpToAttention)` → Git 歷史關閉、焦點在該終端機內 |
| `testResizeAndEqualizeMenuActions`、`testCloseWorkspaceMenuEnabledOnlyWithRunningSessions`、`testAppearanceItemsSelectMode`、`testStoppedPaneShowsReasonAndRestartsInPlace` | 鎖住現有行為 |

上表除了改寫 `InheritedClaudeEnvironmentTests` 與處理 `testLogColumnCollapsesAndRestores`，其餘都是 Phase 0 新增的測試（目前 repo 裡沒有）；第 11 節引用它們時，指的是 Phase 0 之後的狀態。
| `GitHistoryViewTests.testLogColumnCollapsesAndRestores` | 修好或標 `XCTExpectFailure` 並寫明原因 |

### 12.3 各項整合

**C1 狀態單一來源**

- 改寫：`AgentMonitorTests` 中用到 `isWaitingForUser` 的測試（含 `testPaneHeaderShowsAgentBadge`、`testCodexPaneShowsRunningSubagentsBadge`）；`testAlertForViewedPaneIsNotRaised` 保留 `attentionCount == 0` 並加 `status == .waiting`；`testRegistrationRemovedClearsBadgeAndWaiting` 改斷言 `agentWaiting` 清掉；`testTabStripAnnouncesAttentionAndWhichTabCloses` 與 `StatusBadgeTests` 的語音名稱。
- 新增：
  - `StatusConsistencyTests.testEverySurfaceShowsSameStatusForWaitingAgent`：Workspace A 的 Tab 2 跑 claude，fixture 是等授權 → refresh、reveal、切到 B，這時佇列為空（`attentionCount == 0`）→ A 的 Sidebar 列、Tab 2、窗格標題列、狀態列、Inspector 名冊都是 `.waiting`，第二行「在等你：等你授權」→ fixture 改 busy、refresh 一次 → 每一處都是 `.running`。
  - `WorkspaceAttentionTests.testAgentWaitingKeepsWaitStatusAfterNoticeIsSeen`、`testWaitingOutranksFailedNotice`、`testAgentWaitingClearsWhenSessionEnds`、`testLaunchFailedSessionIsNotCounted`。
  - `testSidebarSecondLineKeepsWaitingTextAfterSeen`、`testTaskSecondLineShowsIdleClaude`（idle 時有「· claude 閒置」，busy 後消失）。
  - `testTabFlagShowsWaitingAgentInInactivePane`、`testTabFlagKeepsExitOfActivePane`。
  - `testDockBadgeIgnoresSeenStillWaiting`、`testSeenStillWaitingDoesNotFlashAgain`。
  - `AgentMonitorTests.testCodexPaneNeverSetsAgentWaiting`。
- 實機驗收：讓真的 claude 停在授權，看一眼不回答就切走 → 所有層級 WAIT；回答後 2 秒內全部回到 RUN。

**C2 覆蓋規則**

- 原樣通過：`testTogglingKeepsTerminalSessionsRunningAndDisablesTerminalCommands`、`testAttentionFromVisibleActivePaneIsIgnoredWhileAppIsActive`。
- 新增：
  - `testTerminalCommandsAreDisabledWhileReviewing`：審閱中終端機指令的 `validateMenuItem` 全為 false；直接呼叫 `closePane(nil)` 後沒有 session 被關；離開審閱後恢復。
  - `testCoveredTerminalNeverBecomesFirstResponder`：審閱中或 Git 歷史開著時 `focusActiveTerminal(force: true)` → first responder 不在任何終端機 view 內。
  - `AttentionWhileCoveredTests.testAgentAlertWhileReviewingSameTaskIsRaised`：任務審閱中被選取，claude 由 busy 變等授權 → `attentionCount == 1`（修正前失敗）。
  - `AttentionWhileCoveredTests.testBellWhileGitHistoryOpenIsRaisedAndClearedOnClose`。
  - `testLeavingReviewClearsNoticeOfNowVisibleTerminal`。
  - `testStartingReviewClearsAnsweredNoticeOnly`：任務 claude 有 answered、另一窗格有 waiting → 開始審閱後 answered 清掉、waiting 保留。
- 實機驗收：審閱中按 ⌘W、⌘T 沒作用；審閱時讓 claude 要授權，Sidebar 變 WAIT。

**C3 意見保留**

- 改寫 `ReviewFeedbackFlowTests`：`testResumeWithCommentsConfirmsFirst` → `testResumeKeepsCommentsWithoutAsking`；`testTaskBarResumeAlsoConfirms` → `testEscapeKeepsCommentsThroughWindowDispatch`（`window.sendEvent(Esc)`）；`testOpeningGitHistoryWithCommentsConfirmsFirst` → `testOpeningGitHistoryKeepsComments`；`testCommentsClearedWhenTaskLeavesReview` → `testCommentsKeptWhenTaskLeavesReview`；`testMergeWithCommentsConfirmsFirst` 改文案；`testConfirmDoesNothingWhenTaskLeftReviewMeanwhile` 改由合併觸發。
- 原樣通過：`testBusyAndWaitingShowReasonAndKeepComments`、`testCommentsSurviveSwitchingWorkspace`、`testDiscardDoesNotAskAboutComments`、`ReviewCommentsViewTests.testDraftClearedAfterSaveAndWhenLeavingReview`。
- 新增 `ReviewCommentsKeptTests`：
  - `testWaitingClaudeDuringReviewCanBeAnsweredWithoutLosingComments`：審閱中 2 則意見、claude 等授權 → 貼上被擋並說明 → 離開審閱：`.working`、沒有 sheet、2 則意見、焦點在任務 claude 的終端機 → fixture 改 idle、回到審閱、貼上 → 送出的文字含 2 則意見，意見清空。
  - `testCommentsClearedOnPasteDiscardAndMerge`。
  - `testMovedAnchorMarkedInUnopenedFileAfterReturning`：意見在檔案 B 第 12 行、畫面是檔案 A → 離開審閱、改掉 B 那一行、回到審閱不開 B → 清單顯示「位置已變動」。
  - `testSidebarAndTaskBarShowUnpastedCount`。
- 實機驗收：完整走一次「審閱中 claude 要授權」的流程。

**C4 統一 reveal 與 ⇧⌘U**

- 原樣通過：`testJumpVisitsNewestAttentionFirst`、`testJumpSelectsTabAndPaneOfAttention`、Phase 0 新增的 `testJumpToAttentionMenuActionClosesGitHistory`。
- 新增：
  - `testEveryRevealEntryLeavesReviewAndFocusesVisibleTerminal`：任務 X 審閱中有 1 則意見、X 的 claude 有提示、畫面在別的 Workspace、Git 歷史開著 → 依序走 ⇧⌘U、清單項目、注入的通知開啟、名冊點選（每輪重設）→ 每輪 Git 歷史關閉、X 是 `.working`、沒有 sheet、意見 1 則、終端機可見、first responder 在 X 作用中的終端機內。
  - `testJumpRotatesThroughStillWaitingAgents`：s1（較早看過）、s3 仍在等，s2 有新提示 → 連跳順序 s2 → s1 → s3 → s1；全部不再等時回傳 false。
  - `testJumpSkipsCurrentlyDisplayedSession`、`testJumpMenuItemEnabledWhileAgentStillWaiting`。
  - `AttentionNotifierTests.testOpeningNotificationUsesSharedReveal`：closure 只收到 1 次、`SessionID` 正確。
- 實機驗收：App 在背景、審閱開著時點系統通知 → 看到終端機、可以直接打字。

**C5 需要注意清單**

- 改寫：`testNotificationsToolbarItemListsAttentionAndRevealsTerminal`（改字、跳過分段標題）。
- 新增：
  - `AttentionMenuTests.testMenuListsNewAndStillWaitingOnce`：依序是停用的「新的（1）」→ 項目 → 分隔線 → 停用的「看過、仍在等你（1）」→ 含「等你授權 · 已等」的項目 → 跳轉項目；同一個 session 不出現兩次。
  - `AttentionMenuTests.testFailedNoticeListedUnderNew`、`testEmptyMenuExplainsWhatAppearsHere`。
  - `testKeyboardInvokedListAnchorsAtContentTopRight`：presenter 收到 `window.contentView` 與內容區右上角的點。
  - `testToolbarClickedListUsesMouseLocation`：sender 是 `NSToolbarItem` 時沿用滑鼠位置。
  - `testToolbarItemDescribesNewAndStillWaitingCounts`。
- 實機驗收：⌥⌘U 時滑鼠在畫面另一側，清單仍在內容區右上角；方向鍵＋Return 可操作；VoiceOver 念出分段標題。

**C6 窗格標題列**

- 新增：`testWaitingPaneHeaderShowsExactlyOneWaitPlate`（可見的「WAIT」恰好 1 個、有色塊、「子代理 2」可見）、`testRunningPaneHeaderStaysGlyphOnly`、`testSubagentCountOpensInspectorOnThatPane`。
- 改寫：用 identifier `agentBadge` 找 view 的地方改成 `subagentCount`。
- 實機驗收：淺色、深色、提高對比各截一張離屏截圖。

**C7 計數**

- 新增：`RunningCountTests.testTextFollowsSidebarCountRule`（`(2,2) → "2"`、`(1,2) → "1/2"`、語音文字）、`testSidebarAndInspectorShowSameTerminalCount`（一個 RUN、一個活著但有 FAIL 提示、一個已結束 → 兩處都是「2/3」）。
- 改寫：`testInspector*` 中斷言計數的部分。

**C8 任務選單與鍵盤審閱**

- 改寫：`testNewTaskMenuItemAndQuickAccessButton`（改從「任務」選單找）。
- 新增：
  - `MainMenuShortcutTests.testTaskMenuItems`：結構照 C8，鍵與 action 正確；Workspace 選單沒有 ⇧⌘N、有 ⌥⌘U；`testMainMenuHasNoDuplicateShortcuts` 仍通過。
  - `TaskMenuTests.testReviewMenuTogglesAndValidates`、`testMergeMenuOnlyEnabledWhileReviewing`、`testPasteFeedbackMenuEnabledOnlyWithComments`、`testDiscardMenuShowsSameConfirmationAsTaskBar`。
  - 支架可用時：`TaskMenuTests.testOptionCommandRTogglesReviewThroughMenuKeyEquivalent`。
  - `ReviewKeyboardPathTests.testEnteringReviewFocusesFileList`、`testTabCyclesSearchFileListAndDiff`、`testEscapeFromDiffTableLeavesReview`。
  - `ReviewKeyboardPathTests.testCommentWithoutMouseFromEnteringReview`：`toggleReview` 後全程 `window.sendEvent` 送 ↓、Tab、↓、Return → 意見編輯框出現、錨點在新版那一側 → 輸入 → ⌘↩ → 1 則意見。
  - `GitDiffCommentingTests.testReturnOnSelectedLinesOpensCommentEditor`、`testReturnOnDeletedOnlySelectionAnchorsOldSide`、`testReturnWithoutSelectionDoesNothing`、`testReturnInGitHistoryDiffDoesNothing`。
  - `MenuCoverageTests.testEveryOnScreenActionHasMenuEquivalent`：`TaskBarAction` 每個 case、窗格標題列的分割／放大／關閉、執行時讀出的 `window.toolbar.items` 每個 action、「子代理 N」對應的 Inspector 動作，都在 `MainMenu.make()` 找得到相同 action 的項目。
- 實機驗收：`ghostty +list-keybinds` 對照使用者設定；前景 App 按 ⌥⌘R、⇧⌘M、⌥⌘U、⇧⌘U 都有作用；全程不用滑鼠走一次建任務 → 審閱 → 留意見 → 貼回 → 合併。

**C9 任務列下一步**

- 新增：`testTaskBarShowsNextStep`（C9 表格 8 種情況各一筆，claude 在其他 Tab 時也找得到）、`testPrimaryButtonTooltipShowsShortcut`。
- 改寫：`testTaskBarShowsBranchStateAndPrimaryAction`、`testTaskBarForMissingAndCleanupFailedTasks`。

**C10 生命週期動作**

- 改寫：`TaskBarTests` 與 `TaskReviewViewTests` 中用標題找「審閱」「丟棄…」「移除紀錄…」「繼續修改」「合併…」按鈕的地方（含 `TaskReviewViewTests.swift:84`）。
- 新增：`testReviewShowsEachTaskActionExactlyOnce`（審閱中「繼續修改」「合併…」各 1 個且都在任務列；審閱畫面沒有生命週期按鈕）、`testFocusModeKeepsTaskBarWhileReviewing`、`testReviewTaskBarFitsAt640`（兩顆按鈕完整在任務列內、不重疊，branch 被截斷）。
- 原樣通過：`testFocusModeHidesTaskBar`（進行中）。

**C11 用詞、圖示、字級**

- 改寫：`PaneHeaderTests` 的「關閉窗格」、`TerminalSearchBarTests` 的 tooltip、`MainWindowLayoutTests` 的「通知」字串、`TaskBarTests` 的任務用詞。
- 新增 `TerminologyTests`：`testStatusSpokenNames`（`.waiting` 念「輪到你」，tooltip 等於語音名稱）、`testShortcutHintsUseMenuModifierOrder`（沒有「⌘⇧」）、`testSidebarContextMenuNamesWorkspaceSettingsAndTaskDiscard`、`testOrphanButtonsUseTaskTerms`、`testPaneSplitButtonUsesSplitSymbol`（常數不同於 diff 並排圖示、`accessibilityDescription` 為「向右分割」）。
- 新增 `testOrphanTooltipKeepsFailureMessage`、`testTaskStatesExplainThemselves`（tooltip 同時含說明與原始失敗訊息）。
- 實機驗收：VoiceOver 走一次 Sidebar、Tab、窗格標題列。

**C12 說明與用量空狀態**

- 新增：`MainMenuShortcutTests.testHelpMenuHasSingleLegendItem`（`NSApp.helpMenu` 是「說明」，只有「狀態與數字說明…」）、`StatusLegendTests.testLegendDrawsEveryIndicator`（`StatusBadge` 涵蓋所有 `SessionStatus` 與 IDLE、DONE、STOP；文字含「claude 閒置也算」「Dock 只算」「splex-usage.json」）、`AgentUsageTests.testSettingsExplainsProviderWithoutData`。
- 實機驗收：Help 搜尋「審閱」「合併」找得到「任務」選單的項目。

**C13 文件**：人工對照第 4 節 C13 的清單，不寫 XCTest。

## 13. 分階段

每個階段可以單獨交付與退回，結束時跑完整測試並做該階段的實機驗收。

| 階段 | 內容 | 成本 | 風險 |
|---|---|---|---|
| Phase 0 | 測試保護網 | S | 低 |
| Phase 1 | C11 用詞圖示字級、C12 說明與用量空狀態、C7 計數、C13 對應段落 | S–M | 低 |
| Phase 2 | C2 覆蓋規則、C3 意見保留：先解掉焦點安全與審閱死結 | M | 中 |
| Phase 3 | C1 狀態單一來源、C4 reveal 與 ⇧⌘U、C5 需要注意清單、C6 窗格標題列 | M | 中 |
| Phase 4 | C8 任務選單與鍵盤審閱（含 `MenuCoverageTests`：任務選單存在後才會通過）、C9 任務列下一步 | M | 中 |
| Phase 5 | C10 生命週期動作集中到任務列 | M | 中 |

## 14. 風險與待驗證事項

- **選單快捷鍵在 XCTest 的派送**：測試主程式不一定在前景（見 UI 驗證紀錄），Phase 0 的支架可能跑不通；依決定 3 改由實機驗收。
- **WAIT 變得更持久**：claude 卡在等授權時，所有層級都會一直是 WAIT，這是刻意的；若實際使用覺得吵，再討論是否在 Sidebar 降低強調，不在本 spec 範圍。
- **key view loop 寫在共用的 `GitChangesPane`**：Git 歷史會一起受影響，`GitHistoryViewTests` 必須全部通過。
- **Ghostty 使用者自訂 keybind** 可能佔用 ⌥⌘R、⇧⌘M、⌥⌘U，只能實機對照。
- **`AgentMonitor` 的 refresh 週期**（約 2 秒）決定 WAIT 消失的延遲；實機驗收以 2 秒為準。
- **Claude Code 登記檔不是公開規格**：`status`／`waitingFor` 的寫法在升級後可能改變，C1 依賴它（見既有的 Claude Code 狀態訊號紀錄）。
- **`reveal` 會讓審閱中的任務回到進行中**：資料上只改任務狀態、意見保留；若使用者覺得「跳過去就離開審閱」不直覺，再評估改成停在審閱畫面（辯論中 A 隊的做法）。

### 實作備註（與設計不同或刻意保留的地方）

- WAIT 的語音名稱與 tooltip 是「輪到你」，畫面上的狀態字仍是 WAIT。
- Sidebar 的 WAIT 色塊原本不會閃爍（重載時換成新的 cell，狀態的前後比較記在 cell 上而遺失）。2026-10-23 另行修正：由 Sidebar 記住每個 Workspace 上一輪的狀態交給 `StatusBadge.setStatus(_:previous:)`，還沒放進視窗時先記下、放進視窗再播放；由 `testAnsweredNoticeShowsWaitPlateAndFlashes`、`testSidebarFlashesOnlyOnTransitionToWait`、`testFlashRequestedBeforeWindowPlaysOnceInWindow` 鎖住。
- diff 裡的 hunk 標頭列不能選取（Git 歷史的 diff 也一樣），鍵盤 ↓ 才會直接落在程式碼行，Return 才能加入意見；滑鼠點 hunk 標頭不再選取它。
- 審閱中的任務若 claude 狀態是 none／unknown，任務列不顯示「下一步」。
- 選單快捷鍵（⌥⌘R、⇧⌘M、⌥⌘U、⇧⌘U 等）只測 `MainMenu.make()` 結構、`NSApp.sendAction` 與 `validateMenuItem`；實際按鍵（Phase 0 支架在測試環境不可用）列入實機驗收。
- 第 11 節的 `testPaneHeaderShowsAgentBadge` 已改名：現由 `testPaneHeaderShowsSubagentCount` 與 `testWaitingPaneHeaderShowsExactlyOneWaitPlate` 涵蓋。
