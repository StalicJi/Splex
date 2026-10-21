# 審閱意見貼到 claude Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在任務審閱畫面的 diff 上留意見，一次整理成帶檔名、行號與原文的 prompt，貼進任務的 claude 輸入框（不按 Return），任務回到進行中。

**Architecture:** Workspace 層新增純資料的 `ReviewComment`／`ReviewCommentAnchor`、記憶體中的 `ReviewCommentBook`（依 `TaskID` 保存）、純函式 `ReviewFeedbackPrompt`，以及唯一負責「找 claude 窗格 → 看狀態 → 貼上」的 `ReviewFeedbackDelivery`。UI 層的 `GitDiffView` 只多一個可選的 `commenting` 接點（Git 歷史不設定），審閱畫面實作它並顯示編輯與清單 popover；`MainWindowController` 處理貼上結果、離開前的確認與清除。

**Tech Stack:** Swift、AppKit、XCTest。

**Spec:** `Docs/specs/2026-10-21-review-feedback-design.md`（以下簡稱 spec，章節編號沿用）。

## Global Constraints

- 前置條件：工作目錄乾淨；分支依使用者規則先詢問，不自動開。
- 新檔案放進 `App/`、`UI/`、`Workspace/`、`Tests/SplexTests/` 即可，專案用 file system synchronized groups，不改 `project.pbxproj`。
- `Workspace/` 不直接 import AppKit；`GitDiffView` 在 `commenting == nil` 時行為與現在完全相同。
- 只貼上、不送 Return：`TerminalSession.sendText` 是唯一的輸入介面，不新增送 Return 的方法。
- UI 文字（逐字使用）：
  - 右鍵選單：`加入意見…`；編輯 popover 標題 `<路徑> 第 N 行`／`<路徑> 第 N–M 行`（舊側：`<路徑> 原本第 N 行`），按鈕 `儲存`（⌘↩）、`取消`（Esc）。
  - 摘要列：`意見 (N)`（N 為 0 時隱藏）、`貼到 claude`（⌘↩，N 為 0 時停用）。
  - 清單狀態：`位置已變動`、`檔案已無修改`；列尾按鈕 `編輯`、`刪除`。
  - 提示：`claude 正在工作，等這一輪結束再貼`；`claude 在等你：<AgentActivity.waitingText(waitingFor)>，先回到終端機處理`；`這個任務沒有執行中的 claude`（按鈕 `複製意見`、`取消`）；`無法確認 claude 是否閒置，仍要貼上？`（按鈕 `貼上`、`取消`）；`丟掉 N 則未貼上的意見？`（按鈕 `丟掉`、`取消`）。
- Prompt 開頭兩行（逐字）：`請依照以下 code review 意見修改這個 worktree 的程式碼。`、`行號是審閱當時的位置；如果已經變動，以引用的程式碼為準。`；引用上限每則 8 行、每行 200 字元。
- 測試指令（`$TEST`）：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' -test-timeouts-enabled YES -maximum-test-execution-time-allowance 120 test`，單一類別加 `-only-testing:SplexTests/<類別>`。已知與本計畫無關的失敗：`GitHistoryViewTests.testLogColumnCollapsesAndRestores`、`GhosttyColorSchemeTests.testConditionalThemeFollowsSplexAppearance`（偶發）。
- 測試不碰使用者的系統剪貼簿：比照 `GitDiffView.pasteboard`，用 `NSPasteboard(name: .init(UUID().uuidString))`。
- commit 格式：`Type(Scope): Subject`，內文為編號英文句子，最後一行 `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`。

## Review Focus

1. 定時器的 refresh 剛好在「貼上前再讀一次狀態」時觸發，取代了那次讀取 → 仍然要拿到結果，不能讓按鈕永遠沒反應（Task 3 `testReplacedRefreshStillCallsEarlierCompletion`）。
2. 意見或引用的程式碼含 `ESC [ 201 ~` → 被過濾掉，不會提早結束 bracketed paste（Task 2 `testControlCharactersAreRemoved`）。
3. 留了意見後切到別的 Workspace 再切回來 → 意見還在（Task 6 `testCommentsSurviveSwitchingWorkspace`）。
4. 用任務列的「繼續修改」（不是審閱畫面上的按鈕或 Esc）離開 → 一樣要確認（Task 6 `testTaskBarResumeAlsoConfirms`）。
5. claude 改完後按 ⌘R，原本那一行換了內容 → 標記變灰、清單顯示「位置已變動」，貼上時仍然包含這則意見（Task 1 `testMatchesDetectsShiftedOrChangedCode`、Task 5 `testStaleCommentShownInList`）。

---

### Task 1: 意見模型（ReviewComment、ReviewCommentAnchor、ReviewCommentBook）

**Files:**
- Create: `Workspace/ReviewComment.swift`（三個型別放在一起，一起變動）
- Test: `Tests/SplexTests/ReviewCommentTests.swift`

**Interfaces:**
- Consumes: `GitDiffRow`（`Workspace/GitDiffLayout.swift`）、`GitFileChange`、`TaskID`
- Produces:
  ```swift
  struct ReviewCommentAnchor: Equatable, Sendable {
      enum Side: Equatable, Sendable { case old, new }
      let side: Side
      let lines: ClosedRange<Int>
      let quotedCode: [String]
      /// rows：整份 diff 的列（GitDiffView 目前顯示的版面）；selection：選取的列；clickedSide：並排時滑鼠所在欄，單欄時 nil。
      /// 選取範圍只有 hunk 標頭時回傳 nil。
      init?(rows: [GitDiffRow], selection: IndexSet, clickedSide: Side?)
      /// rows 裡同一側、同樣行號的文字和 quotedCode 完全相同。
      func matches(_ rows: [GitDiffRow]) -> Bool
      /// 這一列在錨點這一側的行號落在 lines 內（畫標記用）。
      func contains(_ row: GitDiffRow) -> Bool
  }
  struct ReviewComment: Equatable, Identifiable, Sendable {
      let id: UUID
      let path: String
      let oldPath: String?
      let anchor: ReviewCommentAnchor
      var body: String
      init(id: UUID = UUID(), change: GitFileChange, anchor: ReviewCommentAnchor, body: String)  // path／oldPath 取自 change
  }
  @MainActor final class ReviewCommentBook {
      var onChange: ((TaskID) -> Void)?
      func comments(for task: TaskID) -> [ReviewComment]       // 加入順序
      func comment(for task: TaskID, path: String, covering row: GitDiffRow) -> ReviewComment?
      func save(_ comment: ReviewComment, for task: TaskID)    // 同 id 取代，否則加在最後
      func remove(_ id: UUID, for task: TaskID)
      func clear(_ task: TaskID)
      func keepOnly(_ tasks: Set<TaskID>)                       // 其他任務的意見全部丟掉
  }
  ```

- [ ] **Step 1: 寫失敗的測試**（列用 `GitDiffRow(kind:old:new:)` 直接建立）

```swift
func testUnifiedAddedLineAnchorsNewSide() {
    // rows: hunk、context(old 10/new 10 "a")、change(new 11 "b")；selection [2]，clickedSide nil
    // → side .new、lines 11...11、quotedCode ["b"]
}
func testUnifiedDeletedOnlyAnchorsOldSide() {
    // change(old 40 "x")、change(old 41 "y")；selection [1, 2] → side .old、lines 40...41、["x", "y"]
}
func testUnifiedMixedSelectionPrefersNewSide() {
    // change(old 5 "x")、change(new 5 "z")；selection 兩列 → side .new、lines 5...5、["z"]
}
func testSideBySideRightColumnUsesNewSide() {
    // 並排列 change(old 7 "p", new 7 "q")；clickedSide .new → .new、7...7、["q"]；只有刪除列時 → .old
}
func testSideBySideLeftColumnUsesOldOnlyWithDeletions() {
    // change(old 7 "p", new 7 "q")、clickedSide .old → .old、["p"]
    // context(old 3/new 4 "c")、clickedSide .old → .new、4...4、["c"]
    // change(old nil, new 9 "n")（左側是補齊塊）、clickedSide .old → .new、9...9
}
func testNonContiguousSelectionQuotesTheGap() {
    // new 20、21、22 三列；selection [第 1、3 列] → lines 20...22、quotedCode 三行都在
}
func testHunkHeaderOnlySelectionGivesNil() { }
func testMatchesDetectsShiftedOrChangedCode() {
    // anchor new 11 ["b"]：同一份 rows → true；rows 中 new 11 變成 "B" → false；"b" 移到 new 12 → false
}
func testBookSaveReplaceRemoveAndKeepOnly() {
    // save a、save b（task1）→ [a, b]；save a'（同 id 改 body）→ [a', b]；remove b → [a']
    // task2 也存一則；keepOnly([task2]) → task1 為空、task2 保留；每次變動都呼叫 onChange(taskID)
}
func testBookFindsCommentCoveringRow() {
    // path "f.swift" 的意見 new 10...12；comment(for:path:"f.swift",covering: new 11 的列) 找得到；
    // path 不同或 new 13 找不到
}
```

- [ ] **Step 2: 跑測試確認失敗** Run: `$TEST -only-testing:SplexTests/ReviewCommentTests`。Expected：編譯失敗，找不到 `ReviewCommentAnchor`。
- [ ] **Step 3: 實作三個型別**（`init?` 依 spec 3.2；`quotedCode` 取整份 rows 中該側行號落在 `lines` 的文字，依出現順序，同一行號只取一次）。
- [ ] **Step 4: 跑測試確認通過** Expected：10 個測試通過。
- [ ] **Step 5: Commit** `Feat(Function): Model review comments anchored to diff lines`

---

### Task 2: ReviewFeedbackPrompt

**Files:**
- Create: `Workspace/ReviewFeedbackPrompt.swift`
- Test: `Tests/SplexTests/ReviewFeedbackPromptTests.swift`

**Interfaces:**
- Consumes: `ReviewComment`、`ReviewCommentAnchor`（Task 1）
- Produces:
  ```swift
  enum ReviewFeedbackPrompt {
      static let maximumQuotedLines = 8
      static let maximumLineLength = 200
      /// spec 第 4 節的格式；沒有結尾換行。
      static func make(_ comments: [ReviewComment]) -> String
  }
  ```

格式（spec 第 4 節的例子就是期望輸出）：開頭兩行、空一行，接著每則一段，段與段之間空一行。每段第一行是 `N. <path> 第 A 行`／`第 A–B 行`（en dash）。舊側寫 `原本第 A 行（已刪除）`，rename 時括號內改成 `（已刪除；rename 前是 <oldPath>）`。接著是引用行 `   > <code>`，最後是意見內文，每行縮排三格。

- [ ] **Step 1: 寫失敗的測試**

```swift
func testFormatsSpecExample() {
    // spec 第 4 節兩則意見（TaskBarView.swift new 88...90、TaskGit.swift old 40...40）
    // → 完全等於 spec 範例文字（不含 code fence），沒有結尾換行
}
func testSortsByPathThenLine() {
    // 加入順序 b.swift:5、a.swift:30、a.swift:2 → 編號 1 a.swift 第 2 行、2 a.swift 第 30 行、3 b.swift 第 5 行
}
func testRenamedOldSideMentionsOldPath() {
    // path "new.swift"、oldPath "old.swift"、old 側 → "1. new.swift 原本第 3 行（已刪除；rename 前是 old.swift）"
}
func testTruncatesLongQuotes() {
    // 10 行引用 → 前 8 行 + "   > …（共 10 行）"；一行 250 字元 → 前 200 字元 + "…"
}
func testMultilineBodyAndBackticksStayIntact() {
    // body "第一行\n第二行" → "   第一行\n   第二行"；引用 "```swift" 原樣出現在 "   > ```swift"
}
func testControlCharactersAreRemoved() {
    // body "a\u{1B}[201~b\u{07}c\td"、code "x\u{7F}y"
    // → 內文行 "   a[201~bc\td"、引用行 "   > xy"；整份輸出不含 "\u{1B}"、"\u{07}"、"\u{7F}"
}
```

- [ ] **Step 2: 跑測試確認失敗** Run: `$TEST -only-testing:SplexTests/ReviewFeedbackPromptTests`。Expected：編譯失敗。
- [ ] **Step 3: 實作 `make`**（控制字元過濾套用在內文與每一行引用；先截斷再過濾或反過來都可以，但截斷以過濾後的字元計算）。
- [ ] **Step 4: 跑測試確認通過** Expected：6 個測試通過。
- [ ] **Step 5: Commit** `Feat(Function): Build the review feedback prompt for claude`

---

### Task 3: 貼上路徑（sendText 進 protocol、AgentMonitor 即時讀取、ReviewFeedbackDelivery）

**Files:**
- Modify: `Terminal/TerminalSession.swift`（protocol 加 `func sendText(_ text: String)`，說明「以貼上的方式送出，遵循 bracketed paste，不會自動執行」）
- Modify: `Terminal/Ghostty/GhosttyTerminalSession.swift`（既有 `sendText` 已符合，只調整 MARK 註解：不再只給測試用）
- Modify: `Tests/SplexTests/FakeTerminalEngine.swift`（`FakeTerminalSession` 加 `private(set) var sentTexts: [String] = []` 與 `sendText`）
- Modify: `Workspace/AgentMonitor.swift`
- Create: `Workspace/ReviewFeedbackDelivery.swift`
- Test: `Tests/SplexTests/AgentMonitorTests.swift`（新增測試）、`Tests/SplexTests/ReviewFeedbackDeliveryTests.swift`

**Interfaces:**
- Consumes: `WorkspaceManager.workspace(_:)`、`liveSession(_:)`、`setActivePane(_:in:)`、`TerminalTabModel.layout.paneIDs`／`activePaneID`／`paneSessions`、`TaskModel.workspaceID`、`AgentActivity.Status`
- Produces:
  ```swift
  // AgentMonitor
  /// 立刻讀一次，回傳這個終端機的狀態；讀不到時 nil。
  func refreshedActivity(for sessionID: SessionID) async -> AgentActivity?
  // refresh(completion:)：被下一次 refresh 取代時，尚未呼叫的 completion 交給新的那次，讀完一起呼叫。

  @MainActor struct ReviewFeedbackDelivery {
      enum Outcome: Equatable { case pasted, noClaude, busy, waiting(String), statusUnknown }  // waiting 帶 waitingFor 原文
      init(workspaces: WorkspaceManager, activity: @escaping @MainActor (SessionID) async -> AgentActivity?)
      /// 依 spec 3.5 找窗格、3.6 判斷狀態；.pasted 時已呼叫 sendText 並把該窗格設為作用中窗格。
      func paste(_ prompt: String, intoTask task: TaskModel, allowUnknownStatus: Bool) async -> Outcome
  }
  ```

- [ ] **Step 1: 寫失敗的測試**

```swift
// AgentMonitorTests
func testReplacedRefreshStillCallsEarlierCompletion() {
    // makeBackgroundClaude；連續呼叫 refresh { first } 與 refresh { second }（不等待）→ 兩個 expectation 都在 5 秒內 fulfill
}
func testRefreshedActivityReadsCurrentStatus() async {
    // 登記 status "idle" → refreshedActivity(for:)?.status == .idle；改成 "busy" 後立刻再呼叫 → .busy（不等定時器）
}

// ReviewFeedbackDeliveryTests（FakeTerminalEngine＋WorkspaceManager，比照 TaskReviewViewTests.makeController 建 TaskModel）
func testPastesIntoActiveClaudePaneWithoutReturn() async {
    // 一個窗格、codingAgent .claude、activity idle → .pasted；sentTexts == [prompt]
}
func testPrefersActivePaneThenSameTabThenOtherTabs() async {
    // Tab1：窗格 A（shell，作用中）、B（claude，split .right）；Tab2：C（claude）→ 貼到 B，A、C 沒收到；
    // B 改成 shell 後 → 貼到 C，且 C 成為作用中窗格、Tab2 成為 selectedTab
}
func testNoClaudePaneGivesNoClaude() async { /* 全是 shell → .noClaude，沒有任何 sentTexts */ }
func testBusyAndWaitingAreBlocked() async {
    // busy → .busy；waiting("permission prompt") → .waiting("permission prompt")；兩者都沒有 sentTexts
}
func testUnknownStatusNeedsPermission() async {
    // activity nil → .statusUnknown、沒有貼上；allowUnknownStatus true → .pasted
    // AgentActivity 存在但 status nil（舊版 Claude Code）→ 同上
}
```

- [ ] **Step 2: 跑測試確認失敗** Run: `$TEST -only-testing:SplexTests/ReviewFeedbackDeliveryTests -only-testing:SplexTests/AgentMonitorTests`。Expected：編譯失敗（`sentTexts`、`ReviewFeedbackDelivery`、`refreshedActivity` 不存在）。
- [ ] **Step 3: 實作**：protocol 與假 session 的 `sendText`；`AgentMonitor` 以 `pendingCompletions: [() -> Void]` 累積 completion，`refreshedActivity` 用 `withCheckedContinuation` 包 `refresh`；`ReviewFeedbackDelivery.paste` 依 spec 3.5、3.6。
- [ ] **Step 4: 跑測試確認通過** Expected：新增 7 個測試通過，`AgentMonitorTests` 原有測試全過。
- [ ] **Step 5: Commit** `Feat(Function): Paste review feedback into the task's idle claude pane`

---

### Task 4: diff 檢視器的留言接點

**Files:**
- Modify: `UI/GitDiffView.swift`
- Modify: `UI/GitChangesPane.swift`、`UI/GitExpandedChangesList.swift`
- Test: `Tests/SplexTests/GitDiffCommentingTests.swift`；回歸 `GitHistoryViewTests`

**Interfaces:**
- Consumes: `ReviewCommentAnchor.Side`（Task 1）、`GitChangeSource`
- Produces:
  ```swift
  enum GitDiffCommentMarker: Equatable { case current, stale }
  @MainActor protocol GitDiffCommenting: AnyObject {
      func commentMarker(for row: GitDiffRow, rows: [GitDiffRow], change: GitFileChange) -> GitDiffCommentMarker?
      /// anchorView／anchorRect：popover 要錨定的位置（被點的列）。
      func requestComment(rows: [GitDiffRow], selection: IndexSet, clickedSide: ReviewCommentAnchor.Side?,
                          change: GitFileChange, anchorView: NSView, anchorRect: NSRect)
  }
  // GitDiffView
  weak var commenting: GitDiffCommenting?     // 設定後才有雙擊（doubleAction）與右鍵選單「加入意見…」
  var commentChange: GitFileChange?           // 這份 diff 屬於哪個檔案；nil 時不能留言
  func requestComment(selection: IndexSet, clickedSide: ReviewCommentAnchor.Side?)  // 雙擊與選單共用；只有 hunk 標頭時不呼叫
  func reloadCommentMarkers()
  func row(ofLine number: Int, side: ReviewCommentAnchor.Side) -> Int?
  func scrollToLine(_ number: Int, side: ReviewCommentAnchor.Side)
  var tableView: NSTableView { get }          // 測試用
  // GitDiffCellView
  private(set) var commentMarker: GitDiffCommentMarker?  // 行號格畫 text.bubble：current 用強調色、stale 用 secondaryLabelColor
  // GitChangesPane
  weak var commenting: GitDiffCommenting?     // 傳給逐檔與「全部」清單裡的每個 GitDiffView，並設定各自的 commentChange
  func reloadCommentMarkers()
  /// 切到逐檔、選取該檔案，diff 載入後捲到那一行。
  func reveal(path: String, line: Int, side: ReviewCommentAnchor.Side)
  ```

雙擊或右鍵時依 `clickedColumn` 決定 `clickedSide`：並排的 `oldNumber`／`oldText` 為 `.old`、`newNumber`／`newText` 為 `.new`；單欄為 nil。右鍵點在選取範圍外的列時，先改成只選那一列。標記畫在錨點那一側的行號格；單欄時 `.new` 畫在 `newNumber` 欄，`.old` 畫在 `oldNumber` 欄。

- [ ] **Step 1: 寫失敗的測試**（測試內寫一個記錄呼叫的 `RecordingCommenting` 與只有兩個檔案的 `FakeChangeSource: GitChangeSource`）

```swift
func testWithoutCommentingThereIsNoMenuOrDoubleClick() {
    // show(diff) → tableView.menu == nil、tableView.doubleAction == nil
}
func testRequestCommentPassesRowsSideAndChange() {
    // commenting、commentChange 設定後 requestComment(selection: [2], clickedSide: .new)
    // → recording 收到同一份 rows、selection [2]、.new、change.path；selection 只有 hunk 標頭時沒有呼叫
}
func testContextMenuOffersAddCommentOnlyWhenCommenting() {
    // 設定 commenting 後 tableView.menu 有一個 "加入意見…" 項目
}
func testMarkersFollowCommenting() {
    // recording 對 new 11 回傳 .current、new 12 回傳 .stale → 單欄時 newNumber 欄的格子 commentMarker 分別是 .current、.stale，其他列 nil
}
func testRevealSelectsFileAndScrollsToLine() {
    // FakeChangeSource：a.swift（3 行）、b.swift（300 行新增）；pane 在「全部」模式；
    // reveal(path: "b.swift", line: 250, side: .new) → 切回逐檔、選到 b.swift，載入後 row(ofLine: 250) 在可見範圍內
}
```

- [ ] **Step 2: 跑測試確認失敗** Run: `$TEST -only-testing:SplexTests/GitDiffCommentingTests`。Expected：編譯失敗。
- [ ] **Step 3: 實作**（`reveal` 在 diff 還沒載入完時記下待捲動的行，`diffView.show` 之後才捲；`GitExpandedChangesList` 在 `makeDiffView` 時把 `commenting` 與該 item 的 `change` 帶進去）。
- [ ] **Step 4: 跑測試確認通過** Expected：5 個新測試通過；`$TEST -only-testing:SplexTests/GitHistoryViewTests` 除已知失敗外全過。
- [ ] **Step 5: Commit** `Feat(Views): Let diff views take comments when a reviewer opts in`

---

### Task 5: 審閱畫面的意見編輯與清單

**Files:**
- Create: `UI/ReviewCommentEditor.swift`（popover 內容：標題、`NSTextView`、儲存與取消）
- Create: `UI/ReviewCommentList.swift`（popover 內容：每則一列，點列跳轉，`編輯`／`刪除`）
- Modify: `UI/TaskReviewViewController.swift`（`init(comments: ReviewCommentBook)`；實作 `GitDiffCommenting`；摘要列加 `意見 (N)`、`貼到 claude`）
- Modify: `UI/TaskBarView.swift`（`TaskBarAction` 加 `case pasteFeedback`）
- Modify: `UI/WorkspaceContentViewController.swift`（init 加 `reviewComments: ReviewCommentBook`，傳給 `TaskReviewViewController`）
- Test: `Tests/SplexTests/ReviewCommentsViewTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `ReviewCommentBook`／`ReviewCommentAnchor`／`ReviewComment`；Task 4 的 `GitDiffCommenting`、`GitChangesPane.commenting`／`reveal`／`reloadCommentMarkers`
- Produces:
  ```swift
  final class ReviewCommentEditor: NSViewController {
      init(title: String, body: String, onSave: @escaping (String) -> Void)
      var text: String { get set }   // 測試用
      func save()                    // 空白（trim 後）時不呼叫 onSave；儲存按鈕同步停用
  }
  final class ReviewCommentList: NSViewController {
      struct Entry { let comment: ReviewComment; let state: State }   // State: .current、.moved（位置已變動）、.fileGone（檔案已無修改）
      init(entries: [Entry], onReveal: @escaping (ReviewComment) -> Void,
           onEdit: @escaping (ReviewComment) -> Void, onDelete: @escaping (ReviewComment) -> Void)
  }
  // TaskReviewViewController
  init(comments: ReviewCommentBook)
  private(set) var editor: ReviewCommentEditor?   // 測試用：目前開著的編輯 popover
  // 「貼到 claude」→ onAction?(.pasteFeedback)
  // WorkspaceContentViewController
  init(manager:terminalBackground:makeGitRepository:reviewComments:)
  ```

`requestComment` 先用 `book.comment(for:path:covering:)` 找選取的第一列：找到就編輯那則，找不到就用 `ReviewCommentAnchor(rows:selection:clickedSide:)` 建新的。清單的狀態：檔案不在目前的 `TaskReview.changes` 是 `.fileGone`；在，但目前 diff 的列 `anchor.matches` 為 false，是 `.moved`。`.moved` 要知道別的檔案的 diff，所以只對目前顯示中的檔案判斷，其他檔案視為 `.current`。

- [ ] **Step 1: 寫失敗的測試**（把 `TaskReviewViewController(comments:)` 單獨放進視窗，`TaskManager` 用 `FakeTaskGit`，比照 `TaskReviewViewTests` 建任務）

```swift
func testRequestCommentOpensEditorAndSaves() {
    // 找到 GitDiffView，requestComment(selection: [某個新增列], clickedSide: nil)
    // → editor 標題 "f0.txt 第 N 行"；text = "改這裡"、save() → book.comments(for:) 有一則、body "改這裡"
    // 摘要列出現 "意見 (1)"，"貼到 claude" 啟用
}
func testExistingCommentReopensForEditing() {
    // 同一列再 requestComment → editor.text == "改這裡"；改成 "改那裡" 存檔 → 仍然只有一則
}
func testEmptyBodyCannotBeSaved() { /* text = "  \n" → save() 後 book 仍為空 */ }
func testButtonsHiddenOrDisabledWithoutComments() { /* 沒有意見 → "意見 (0)" 不顯示、"貼到 claude" 停用 */ }
func testPasteButtonSendsPasteFeedbackAction() { /* 有一則意見，按 "貼到 claude" → onAction 收到 .pasteFeedback */ }
func testStaleCommentShownInList() {
    // 存一則 new 11 ["b"] 的意見後，把 FakeTaskGit.diff 的 new 11 換成 "B"，按 "重新整理"
    // → 清單 Entry 狀態 .moved（畫面文字 "位置已變動"），對應格子 commentMarker == .stale；
    // 再把 FakeTaskGit.review.changes 清空並重新整理 → 狀態 .fileGone（"檔案已無修改"），意見仍在 book 裡
}
func testListEntryRevealsLine() {
    // 兩個檔案，意見在 f1.txt；目前顯示 f0.txt → 呼叫清單的 onReveal → 逐檔路徑顯示 f1.txt
}
```

- [ ] **Step 2: 跑測試確認失敗** Run: `$TEST -only-testing:SplexTests/ReviewCommentsViewTests`。Expected：編譯失敗。
- [ ] **Step 3: 實作**（popover 用 `.transient`；`book.onChange` 觸發摘要列與 `changes.reloadCommentMarkers()` 更新；⌘↩ 在編輯 popover 內是儲存，在審閱畫面是貼到 claude）。
- [ ] **Step 4: 跑測試確認通過** Expected：7 個新測試通過；`TaskReviewViewTests` 全過。
- [ ] **Step 5: Commit** `Feat(Views): Add review comments and a comment list to task review`

---

### Task 6: MainWindowController 接線（貼上、離開確認、清除）

**Files:**
- Modify: `UI/MainWindowController.swift`
- Test: `Tests/SplexTests/ReviewFeedbackFlowTests.swift`

**Interfaces:**
- Consumes: Task 3 的 `ReviewFeedbackDelivery`、`AgentMonitor.refreshedActivity`；Task 2 的 `ReviewFeedbackPrompt.make`；Task 5 的 `.pasteFeedback`、`WorkspaceContentViewController(…reviewComments:)`
- Produces:
  ```swift
  init(manager:tasks:terminalTheme:makeGitRepository:agentReader:reviewComments: ReviewCommentBook = ReviewCommentBook())
  var feedbackPasteboard: NSPasteboard = .general   // 「複製意見」寫入的剪貼簿；測試換成獨立的
  ```

`handleTaskAction` 的變化：
- `.pasteFeedback`：組 prompt、呼叫 `ReviewFeedbackDelivery.paste`。`.pasted` 時 `reviewComments.clear(id)`、`tasks.resumeWork(id)`、`content.focusActiveTerminal(force: true)`。`.statusUnknown` 時先確認，按 `貼上` 後以 `allowUnknownStatus: true` 再呼叫一次。`.noClaude` 時的 alert 按 `複製意見` 會把 prompt 寫進 `feedbackPasteboard`。其他結果用 `inform` 顯示 Global Constraints 的文字。
- `.resume`、`.merge`：該任務有意見時先用 `WorkspaceActions.confirm` 問 `丟掉 N 則未貼上的意見？`（confirmTitle `丟掉`），確認後 `clear` 再照原流程走。`.discard` 不另外確認。
- `tasks.onChange`：先 `reviewComments.keepOnly(<state 為 .reviewing 的任務 id>)`，再 `reloadAll()`。

- [ ] **Step 1: 寫失敗的測試**（比照 `TaskReviewViewTests.makeController`；Claude 狀態比照 `AgentMonitorTests` 用 `ClaudeHomeFixture` 的 `register(pid: 4242, sessionId:status:waitingFor:)` 與 `appendTranscript(sessionId:_:)` 建立，以 `agentReader: ClaudeActivityReader(home: fixture.home)` 傳入；任務 Workspace 的 session 設 `codingAgent = .claude`、`foregroundProcessID = 4242`；意見直接 `book.save` 預先放好）

```swift
func testPasteWhenIdleFillsInputAndResumes() {
    // idle → handle .pasteFeedback（按審閱畫面的 "貼到 claude"）→ session.sentTexts == [ReviewFeedbackPrompt.make(意見)]；
    // 任務 state .working；book 為空；沒有任何 sheet
}
func testBusyAndWaitingShowReasonAndKeepComments() {
    // busy → sheet 文字含 "claude 正在工作，等這一輪結束再貼"；waiting "permission prompt" → 含 "claude 在等你：等你授權，先回到終端機處理"
    // 兩者都沒有 sentTexts、意見還在、任務仍是 .reviewing
}
func testNoClaudeOffersCopy() {
    // session.codingAgent = nil → sheet 含 "這個任務沒有執行中的 claude"；按 "複製意見" → feedbackPasteboard 字串 == prompt
}
func testUnknownStatusAsksBeforePasting() {
    // 不登記 pid → sheet "無法確認 claude 是否閒置，仍要貼上？"；按 "貼上" → sentTexts == [prompt]、任務 .working
}
func testResumeWithCommentsConfirmsFirst() {
    // 有 1 則意見，按審閱畫面 "繼續修改" → sheet "丟掉 1 則未貼上的意見？"；按 "取消" → 仍 .reviewing、意見還在；
    // 再按一次並按 "丟掉" → .working、意見清空
}
func testTaskBarResumeAlsoConfirms() { /* 同上，但按任務列上的 "繼續修改" */ }
func testMergeWithCommentsConfirmsFirst() { /* "合併…" → 先出現丟掉意見的確認，按 "丟掉" 後才進入合併流程（FakeTaskGit 的 checkMerge 被呼叫） */ }
func testCommentsSurviveSwitchingWorkspace() {
    // 存一則意見 → 切到另一個 Workspace 再切回 → 摘要列仍是 "意見 (1)"
}
func testCommentsClearedWhenTaskLeavesReview() {
    // tasks.resumeWork(id)（不經 UI）→ book.comments(for:) 為空
}
func testDiscardDoesNotAskAboutComments() {
    // 有意見時按 "丟棄…" → 出現的 sheet 是既有的丟棄確認（含 "要丟棄任務「Fix Login」嗎？"），不是丟掉意見的確認
}
```

- [ ] **Step 2: 跑測試確認失敗** Run: `$TEST -only-testing:SplexTests/ReviewFeedbackFlowTests`。Expected：編譯失敗（`reviewComments` 參數不存在）。
- [ ] **Step 3: 實作上述 `handleTaskAction` 與 `tasks.onChange` 的變化**；`ReviewFeedbackDelivery` 在 init 建立，`activity` 接 `{ [agentMonitor] in await agentMonitor.refreshedActivity(for: $0) }`。
- [ ] **Step 4: 跑測試確認通過** Expected：10 個新測試通過；`$TEST` 全部測試除已知失敗外全過。
- [ ] **Step 5: Commit** `Feat(Function): Paste review comments into claude from task review`

---

### Task 7: 文件與實機驗收

**Files:**
- Modify: `README.md`（「任務」那一條補一句：審閱時可以在 diff 上留意見，一次貼到任務的 claude 輸入框，確認後自己按 Return）
- Modify: `Docs/specs/2026-10-21-review-feedback-design.md`（狀態改成「已實作（實作計畫 `Docs/plans/2026-10-21-review-feedback.md`）」；第 9 節記錄實測結果與日期）

- [ ] **Step 1: 實機驗收（使用者操作）**：用 `Scripts/dev.sh` 開 Debug 版，建一個任務，讓 claude 改幾個檔案後按「審閱」。
  - 留三則意見（單行、多行、刪除行）→ 按「貼到 claude」。Expected：claude 輸入框出現內容（或 `[Pasted text #1 +N lines]`），沒有自動送出。按 Return 後 claude 收到完整內容，任務回到進行中。
  - 請 claude 執行需要授權的指令，在授權對話框出現時切回審閱畫面，留一則意見再按「貼到 claude」。Expected：顯示「claude 在等你：等你授權…」，授權對話框沒有被輸入任何東西。
  - claude 回答途中按「貼到 claude」。Expected：顯示「claude 正在工作…」。
- [ ] **Step 2: 把實測結果寫進 spec 第 9 節**（`[Pasted text]` 的完整性、`busy` 擋下是否太嚴格的觀察），更新 README 與 spec 狀態。
- [ ] **Step 3: Commit** `Docs(Project): Describe review feedback for task review`
