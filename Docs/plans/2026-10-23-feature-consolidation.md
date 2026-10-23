# 功能整合與操作改善 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把「在等你」收斂成單一來源、讓審閱與終端機不再互相卡住、統一跳轉入口、補齊任務流程的鍵盤入口與畫面說明，而且既有功能一項不少。

**Architecture:** Workspace 層由 `WorkspaceManager` 統一狀態：新增 `AgentWaiting`（claude 仍在等）、`isTerminalCovered`（終端機被 Git 歷史或審閱蓋住）與造訪時間，`status(of:)`、⇧⌘U 的順序、需要注意清單都從這裡算。UI 層由 `MainWindowController.reveal(_:)` 統一四個跳轉入口，新增「任務」與「說明」選單；審閱畫面只負責內容，生命週期動作集中到任務列。各階段可單獨交付與退回。

**Tech Stack:** Swift、AppKit、XCTest。

**Spec:** `Docs/specs/2026-10-23-feature-consolidation-design.md`（以下簡稱 spec，C1～C13、第 N 節沿用 spec 的編號）。

## Global Constraints

- 分支：**直接在 main 上實作**（spec 決定 4），不開分支、不開 worktree。
- 每個 commit 只 `git add` 該 task 列出的檔案。開始前 `git status` 應為乾淨。
- 新檔案放進 `Workspace/`、`UI/`、`Tests/SplexTests/` 即可，專案用 file system synchronized groups，不改 `project.pbxproj`。
- 程式註解與文件用繁體中文；簡單函式不寫註解，商業規則（為什麼）才寫。
- 測試指令（`$TEST`）：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' -test-timeouts-enabled YES -maximum-test-execution-time-allowance 120 test`；單一類別或方法加 `-only-testing:SplexTests/<類別>[/<方法>]`。
- 已知偶發失敗（照實列出名稱，重跑 2 次仍失敗才算擋下）：`GhosttyColorSchemeTests.testConditionalThemeFollowsSplexAppearance`、`WorkspaceIntegrationTests.testSwitchingWorkspacesKeepsShellRunningAndOnlyShowsSelectedWorkspace`、`GhosttyTerminalIntegrationTests.testNarrowSplitPaneKeepsTerminalWithinPaneBounds`。`GitHistoryViewTests.testLogColumnCollapsesAndRestores` 在 main 上穩定失敗，Task 4 處理。
- **測試不用 `setenv`**（libghostty 讀設定檔會當掉，見 `TaskGitTests.swift:19`）。
- 在 View 裡處理的按鍵（Tab、Return、Esc、⌘↩）用 `window.sendEvent(NSEvent.keyEvent(..., windowNumber: window.windowNumber, ...))`，比照 `ReviewCommentsViewTests`；不要直接呼叫 `performKeyEquivalent`。
- 選單快捷鍵：Task 4 的支架跑得通就用它測按鍵；跑不通就只測「`MainMenu.make()` 結構＋`NSApp.sendAction`＋`validateMenuItem`」，按鍵列入實機驗收（spec 決定 3）。
- 測試沿用既有輔助：`FakeTerminalEngine`／`FakeTerminalSession`、`FakeTaskGit`、`ClaudeHomeFixture`（`register(pid:sessionId:status:waitingFor:)`、`appendTranscript`、`addSubagent`）、`CodexHomeFixture`；`ReviewFeedbackFlowTests.makeController()`、`MainWindowLayoutTests.makeController(_:)`、`TaskBarTests.makeController(taskState:)` 的建法。
- UI 文字（逐字，spec 第 6 節）：
  - WAIT 語音名稱 `輪到你`；`StatusBadge` 的 tooltip 等於語音名稱。
  - 工具列需要注意 label `需要注意`；tooltip 沒有內容時 `需要注意`，有內容時 `需要注意（新的 N、仍在等你 M）`。
  - Workspace 選單：`跳到下一個需要注意的終端機`（⇧⌘U）、`顯示需要注意清單`（⌥⌘U）。
  - 需要注意清單：分段 `新的（N）`、`看過、仍在等你（M）`；仍在等的項目第二行 `<AgentWaiting.text> · 已等 N 分鐘`（不足 1 分鐘寫 `剛開始等`）；空的時候 `沒有需要注意的終端機`＋`claude 在等你、回答完成、子代理失敗、響鈴或送出通知時會列在這裡`；底部 `跳到下一個需要注意的終端機`。
  - 任務選單 `任務`：`新任務…`（⇧⌘N）、`審閱變更`／`回到終端機`（⌥⌘R）、`貼到 claude`、`合併…`（⇧⌘M）、`重試清理`、`丟棄任務…`、`只移除紀錄…`。
  - 任務列按鈕：`審閱變更`、`繼續修改`、`合併…`、`重試清理`；⋯ 選單 `丟棄任務…`、`只移除紀錄…`；`繼續修改` tooltip `回到終端機，意見會保留（Esc／⌥⌘R）`。
  - 合併確認：message `合併會結束任務，N 則意見還沒貼，要丟掉嗎？`，confirm `丟掉`。
  - Sidebar 第二行：`在等你：<text>`、`任務 · <狀態>`、` · claude 閒置`、` · 意見 N`；右鍵 `Workspace 設定…`，任務 Workspace 的刪除顯示 `丟棄任務…`。
  - 孤兒區按鈕 `丟棄任務…`、`只移除紀錄…`；tooltip 為說明＋`\n\n失敗訊息：<message>`。
  - 窗格標題列：`子代理 N`；關閉 tooltip `關閉窗格（⌘W）`；放大 tooltip `<放大窗格|還原窗格>（⇧⌘↩）`；分割 SF Symbol `rectangle.righthalf.inset.filled`、accessibilityDescription `向右分割`。
  - 狀態列 `已放大窗格（⇧⌘↩ 還原）`；搜尋列 tooltip `尋找下一個：往上（⌘G）`、`尋找上一個：往下（⇧⌘G）`。
  - 已結束窗格按鈕 `重新啟動這個終端機`，標題 12pt（`Typography` 的 12pt 字型）。
  - 說明選單 `說明` › `狀態與數字說明…`。
  - 任務列下一步：spec C9 表格 8 句（逐字）。
- commit 格式：`Type(Scope): Subject`（Type：Feat、Fix、Refactor、Test、Docs；Scope：Function、Views、Project），空一行後是編號英文句子、句尾句號，最後一行 `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`。
- 實機驗收只用 Debug 版（`Scripts/dev.sh`），不碰 `~/Applications/Splex.app` 與 `dev.splex.Splex` 的資料。

## Review Focus

1. 任務在審閱中時切到別的 Workspace 再切回來 → 回來時終端機仍被蓋住，它的提示不能被當成「看過」清掉（Task 12 `testSwitchingBackToReviewingWorkspaceKeepsItsNotice`）。
2. 使用者直接點進一個在等的終端機（沒有經過 ⇧⌘U）→ 也算造訪，⇧⌘U 的輪流順序要把它排到最後（Task 17 `testFocusingTerminalCountsAsVisit`）。
3. 在等你的 claude 窗格被拖到別的 Workspace → 新的 Workspace 顯示 WAIT，⇧⌘U 找得到它（Task 15 `testTransferredWaitingSessionStaysWaiting`）。
4. 合併被擋下（衝突、基底不見）或在 sheet 按取消 → 意見保留（Task 13 `testCommentsKeptWhenMergeIsBlockedOrCancelled`）。
5. 視窗 640pt、審閱中而且「下一步」那句很長 → 先截斷下一步文字，兩顆按鈕完整可按（Task 23 `testReviewTaskBarFitsAt640`）。

---

## Phase 0：測試保護網

### Task 1: 環境變數清理改成可注入，測試不再 `setenv`

**Files:**
- Modify: `App/InheritedClaudeEnvironment.swift`
- Test: `Tests/SplexTests/InheritedClaudeEnvironmentTests.swift`

**Interfaces:**
- Produces: `static func removeFromProcess(environment: [String: String] = ProcessInfo.processInfo.environment, unset: (String) -> Void = { unsetenv($0) })`；呼叫端（`AppDelegate`）不必改。

- [ ] **Step 1: 改寫測試 `testRemoveFromProcessUnsetsMatchingVariablesAndKeepsOthers`**：注入 `["CLAUDE_CODE_SPLEX_TEST": "1", "SPLEX_TEST_KEEP": "1", "CLAUDECODE": "1"]` 與記錄用的 unset，斷言收到的名稱 `== ["CLAUDECODE", "CLAUDE_CODE_SPLEX_TEST"]`。整個檔案不再出現 `setenv`、`getenv`。
- [ ] **Step 2: 跑 `$TEST -only-testing:SplexTests/InheritedClaudeEnvironmentTests`**，Expected：編譯失敗（沒有這個參數）。
- [ ] **Step 3: 實作新簽章**，依 `names(in:)` 的順序呼叫 `unset`。
- [ ] **Step 4: 再跑同一個指令**，Expected：PASS；`grep -rn "setenv(" Tests/` 沒有結果。
- [ ] **Step 5: Commit** `Test(Function): Remove setenv from the inherited environment test`。

### Task 2: 鎖住既有快捷鍵與選單、窗格行為

**Files:**
- Test: `Tests/SplexTests/MainMenuShortcutTests.swift`、`Tests/SplexTests/MainWindowLayoutTests.swift`、`Tests/SplexTests/PaneHeaderTests.swift`、Create `Tests/SplexTests/SidebarContextMenuTests.swift`、Create `Tests/SplexTests/StatusBarTests.swift`

**Interfaces:**
- Produces: 測試輔助 `MainMenuShortcutTests.shortcut(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> NSMenuItem?`（遞迴找 `MainMenu.make()` 的項目），之後的 task 會用。

這個 task 只寫測試，**現有程式應該全部通過**；不通過代表誤解了現狀，先回報不要改程式。

- [ ] **Step 1: 寫測試**
  - `testExistingShortcutsArePreserved`：spec 7.3 每個鍵寫成 `(key, modifiers, selector)` 陣列並逐一斷言存在且 action 一致（⌘1–9 檢查 `selectWorkspaceByNumber(_:)`，⌃1–9 檢查 `selectTabByNumber(_:)`，⌥⌘方向鍵與 ⌃⌘方向鍵檢查子選單裡的項目）。⇧⌘N 這一筆先斷言在 `Workspace` 選單（Task 20 再改到「任務」）。
  - `testAppearanceItemsSelectMode`：對每個「外觀：」項目 `sendAction(selectAppearance)` 後 `AppearanceMode.current` 等於對應模式、`validateMenuItem` 後只有它打勾；tearDown 還原原本的模式。
  - `testResizeAndEqualizeMenuActions`：兩個窗格，`resizePane`（tag 為 `.right` 的索引）讓比例改變；`equalizePanes` 回到 0.5。
  - `testCloseWorkspaceMenuEnabledOnlyWithRunningSessions`：全部結束時 false，有一個在跑時 true。
  - `SidebarContextMenuTests.testContextMenuItems`：標題依序 `["重新命名…", "設定…", "關閉（結束其中的終端機）", "", "刪除 Workspace…"]`（分隔線標題為空字串）。
  - `StatusBarTests.testShowsZoomHintBranchPathAndRestart`：放大一個窗格、結束另一個 → 狀態列可見文字含 `已放大窗格（⌘⇧↩ 還原）`、路徑、`重新啟動已結束的終端機`；按下後兩個窗格都有 live session。
  - `PaneHeaderTests.testStoppedPaneShowsReasonAndRestartsInPlace`：窗格結束後佔位畫面有按鈕 `重新啟動`，按下後同一個 `PaneID` 有新的 live session。
- [ ] **Step 2: 跑這五個測試類別**，Expected：PASS。
- [ ] **Step 3: Commit** `Test(Views): Lock existing shortcuts, menus and pane behavior`。

### Task 3: 鎖住提示的現有行為

**Files:**
- Modify: `UI/StatusBadge.swift`（只加測試用的唯讀屬性）
- Test: `Tests/SplexTests/WorkspaceAttentionTests.swift`、`Tests/SplexTests/MainWindowLayoutTests.swift`

**Interfaces:**
- Produces: `StatusBadge.isFlashing: Bool { plate.animation(forKey: "flash") != nil }`（測試用，比照 `GitDiffView.tableView`）。

- [ ] **Step 1: 寫測試**
  - `testJumpAndMenuReachSubagentFailure`：背景 Workspace 的 session `raiseAgentAlert(.failed(agentID: "a1", name: "lint", reason: nil), for:)` → `sendAction(jumpToAttention)` 後作用中窗格是它；`controller.attentionMenu.menuNeedsUpdate(menu)` 後有項目的標題含 `子代理失敗：lint`。
  - `testAnsweredNoticeShowsWaitPlateAndFlashes`：背景 Workspace 由 `.running` 變成有 answered 提示 → 該 Sidebar 列的 `StatusBadge.status == .waiting`、`isShowingPlate`、`isFlashing`。系統開著「減少動態效果」時 `XCTSkip`。
  - `testDockBadgeCountsUnseenNoticesOnly`：背景 2 個提示 → `NSApp.dockTile.badgeLabel == "2"`；`revealSession` 一個後 `"1"`。tearDown 把 `badgeLabel` 設回 nil。
  - `testJumpToAttentionMenuActionClosesGitHistory`：Git 歷史開著、背景有提示 → `sendAction(jumpToAttention)` 後 `isGitHistoryVisible == false`，first responder 在該終端機的 view 內。
- [ ] **Step 2: 跑測試**，Expected：只有 `isFlashing` 未定義的編譯錯誤。
- [ ] **Step 3: 加 `isFlashing`**。
- [ ] **Step 4: 再跑**，Expected：PASS。
- [ ] **Step 5: Commit** `Test(Function): Lock attention jump, Dock badge and answered flash`。

### Task 4: 選單快捷鍵支架與基準失敗

**Files:**
- Create: `Tests/SplexTests/MenuKeyEquivalentHarnessTests.swift`
- Modify: `Tests/SplexTests/GitHistoryViewTests.swift`（必要時連同 `UI/GitHistoryViewController.swift`）

**Interfaces:**
- Produces: 測試輔助 `func pressMenuKey(_ key: String, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow) -> Bool`（放在新檔案的 `extension XCTestCase`），之後的 task 只有支架可用時才用。

- [ ] **Step 1: 寫 `testOptionCommandGTogglesGitHistoryThroughMenu`**：`NSApp.mainMenu = MainMenu.make()`（tearDown 還原原本的 mainMenu）、`window.makeKeyAndOrderFront(nil)`，以 `pressMenuKey("g", [.command, .option], in: window)` 呼叫 `NSApp.mainMenu?.performKeyEquivalent(with:)`；斷言回傳 true 且 `isGitHistoryVisible`。
- [ ] **Step 2: 單獨跑 5 次、完整測試中跑 1 次**。全部通過 → 在本計畫的「執行紀錄」寫「支架可用」；任何一次失敗 → 把測試標 `XCTSkip("選單快捷鍵在測試環境不穩定，改由實機驗收")` 並寫「支架不可用」。之後 Task 20 依此決定。
- [ ] **Step 3: 查 `testLogColumnCollapsesAndRestores` 為何在 main 上穩定失敗**（比照 spec 與 `splex-ui-verification` 記憶的離屏排版要點）。修得好就修；修不好就包 `XCTExpectFailure("<原因>")`。
- [ ] **Step 4: 跑完整 `$TEST` 5 次**，把每次的失敗名單寫進「執行紀錄」，作為之後各階段的已知失敗清單。
- [ ] **Step 5: Commit** `Test(Views): Add the menu key equivalent harness and settle the baseline failure`。

---

## Phase 1：用詞、說明、計數

### Task 5: 終端機計數只有一個定義（C7）

**Files:**
- Create: `Workspace/RunningCount.swift`
- Modify: `Workspace/WorkspaceManager.swift`、`UI/WorkspaceSidebarViewController.swift:373-377`、`UI/InspectorViewController.swift:167-169`
- Test: Create `Tests/SplexTests/RunningCountTests.swift`、`Tests/SplexTests/MainWindowLayoutTests.swift`

**Interfaces:**
- Produces:
  ```swift
  struct RunningCount: Equatable {
      let running: Int
      let total: Int
      var text: String          // running == total ? "\(total)" : "\(running)/\(total)"
      var spokenText: String    // "\(total) 個終端機，\(running) 個執行中"
  }
  // WorkspaceManager
  func sessionCounts(in workspaceID: WorkspaceID) -> RunningCount   // running = 程序存活（現有 Sidebar 規則）
  ```

- [ ] **Step 1: 寫測試** `RunningCountTests.testTextFollowsSidebarCountRule`：`(2,2).text == "2"`、`(1,2).text == "1/2"`、`(1,2).spokenText == "2 個終端機，1 個執行中"`；`MainWindowLayoutTests.testSidebarAndInspectorShowSameTerminalCount`：一個 RUN、一個活著但有 `.failed` 提示、一個已結束 → Sidebar 列與 Inspector 的計數文字都是 `2/3`，accessibility label 相同。
- [ ] **Step 2: 跑**，Expected：FAIL（型別不存在／Inspector 顯示 `1/3`）。
- [ ] **Step 3: 實作** `RunningCount` 與 `sessionCounts(in:)`，Sidebar 的 `sessionCount(of:)` 與 Inspector 的計數改用它。
- [ ] **Step 4: 跑 `RunningCountTests`、`MainWindowLayoutTests`、`AgentSectionViewTests`、`InspectorGroupViewTests`**，Expected：PASS（`testInspector*` 斷言計數的地方若依舊算法寫死，改成新定義）。
- [ ] **Step 5: Commit** `Refactor(Views): Share one terminal count between Sidebar and Inspector`。

### Task 6: 用詞統一（C11 文字部分）

**Files:**
- Modify: `UI/StatusBadge.swift`（`spokenName`）、`UI/PaneHeaderView.swift:178,183,244-245`、`UI/WorkspaceContentViewController.swift:17`、`UI/TerminalSearchBar.swift`、`UI/WorkspaceSidebarViewController.swift`（右鍵、孤兒區）、`UI/TaskBarView.swift`、`UI/TaskReviewViewController.swift`（`丟棄…` 改字）、`UI/MainWindowController.swift`（`forgetTask` 的 confirm 標題維持 `移除紀錄`）
- Test: Create `Tests/SplexTests/TerminologyTests.swift`；改寫 `PaneHeaderTests`、`TerminalSearchBarTests`、`TaskBarTests`、`MainWindowLayoutTests`、`StatusBadgeTests`、`SidebarContextMenuTests`、`StatusBarTests`、`ReviewFeedbackFlowTests`、`TaskReviewViewTests` 中以舊標題找按鈕或比對字串的地方

**Interfaces:**
- Produces: `TaskState.explanation: String?`（`.missing`：`找不到這個任務的 Workspace、worktree 資料夾或 branch，只能丟棄或只移除紀錄`；`.cleanupFailed`：`合併或丟棄後，刪除 worktree 或 branch 失敗；可以重試清理`；其他 nil）。`WorkspaceSidebarViewController` 的右鍵選單改在 `menuNeedsUpdate` 依點到的列決定刪除項目的標題。

- [ ] **Step 1: 寫 `TerminologyTests`**
  - `testStatusSpokenNames`：`.waiting.spokenName == "輪到你"`；`StatusBadge` 設成 `.waiting` 後 `toolTip == "輪到你"`。
  - `testShortcutHintsUseMenuModifierOrder`：建主視窗、放大一個窗格，走訪 `window.contentView` 所有 `toolTip` 與 `NSTextField.stringValue`，都不含 `⌘⇧`。
  - `testSidebarContextMenuNamesWorkspaceSettingsAndTaskDiscard`：一般列有 `Workspace 設定…`、`刪除 Workspace…`；任務 Workspace 的列是 `丟棄任務…`，執行後出現丟棄確認 sheet（message 含 `要丟棄任務「`）。
  - `testOrphanButtonsUseTaskTerms`：孤兒區按鈕 `丟棄任務…`（遺失）或 `重試清理`（清理未完成），另一顆 `只移除紀錄…`。
  - `testTaskStatesExplainThemselves`：任務列狀態 tooltip：`.missing` 等於 explanation；`.cleanupFailed(_, "rm 失敗")` 同時含 explanation 與 `失敗訊息：rm 失敗`。
  - `testOrphanTooltipKeepsFailureMessage`：孤兒區名稱 tooltip 同時含 explanation 與原始訊息。
- [ ] **Step 2: 跑 `TerminologyTests`**，Expected：FAIL。
- [ ] **Step 3: 依 Global Constraints 的 UI 文字逐一改字**；孤兒區與任務列 tooltip 用 `[explanation, "失敗訊息：\(message)"]` 以 `\n\n` 連接。
- [ ] **Step 4: 改寫受影響的既有測試字串，跑完整 `$TEST`**，Expected：除已知失敗外 PASS。
- [ ] **Step 5: Commit** `Fix(Views): Use one name for each status, task action and shortcut`。

### Task 7: 分割圖示與已結束窗格（C11 圖示與字級）

**Files:**
- Modify: `UI/PaneHeaderView.swift:63`、`UI/GitChangesPane.swift:327`、`UI/SessionPlaceholderView.swift:11,27`
- Test: `Tests/SplexTests/TerminologyTests.swift`、`Tests/SplexTests/PaneHeaderTests.swift`

**Interfaces:**
- Produces: `PaneHeaderView.splitSymbolName = "rectangle.righthalf.inset.filled"`、`GitChangesPane.sideBySideSymbolName = "rectangle.split.2x1"`（static let，原本的字面值改用它）。

- [ ] **Step 1: 寫測試** `testPaneSplitButtonUsesSplitSymbol`：兩個常數不同、`NSImage(systemSymbolName: PaneHeaderView.splitSymbolName, accessibilityDescription: nil) != nil`、分割按鈕的 accessibility label 是 `向右分割`；改寫 Task 2 的 `testStoppedPaneShowsReasonAndRestartsInPlace`：按鈕 `重新啟動這個終端機`、標題字型 `pointSize == 12`。
- [ ] **Step 2: 跑**，Expected：FAIL。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 跑 `TerminologyTests`、`PaneHeaderTests`、`GitDiffViewTests`**，Expected：PASS。
- [ ] **Step 5: Commit** `Fix(Views): Give pane split its own symbol and size the stopped pane at 12pt`。

### Task 8: 狀態與數字說明（C12 說明）

**Files:**
- Create: `UI/StatusLegendWindowController.swift`
- Modify: `UI/MainMenu.swift`、`UI/MainWindowController.swift`
- Test: `Tests/SplexTests/MainMenuShortcutTests.swift`、Create `Tests/SplexTests/StatusLegendTests.swift`

**Interfaces:**
- Produces: `final class StatusLegendWindowController: NSWindowController`（非 modal 的 `NSPanel`，`init()`；測試用 `var badges: [StatusBadge]`）；`MainWindowController.showStatusLegend(_:)`；`MainMenu.make()` 最後加 `說明` 選單並設 `NSApp.helpMenu`。

- [ ] **Step 1: 寫測試**
  - `testHelpMenuHasSingleLegendItem`：`MainMenu.make()` 最後一個子選單標題 `說明`、`NSApp.helpMenu` 是它、只有一個項目 `狀態與數字說明…`，action 是 `showStatusLegend(_:)`。
  - `StatusLegendTests.testLegendDrawsEveryIndicator`：面板內 `StatusBadge` 的 `indicator` 集合包含每個 `SessionStatus.allCases` 的 indicator，以及 `StatusIndicator.idle`、`Subagent.State.completed.indicator`、`.stopped.indicator`；可見文字含 `claude 閒置也算`、`Dock 只算`、`splex-usage.json`。
- [ ] **Step 2: 跑**，Expected：FAIL。
- [ ] **Step 3: 實作**：內容依 spec C12 的三段（終端機、主對話與子代理、數字），每列一個 `StatusBadge`（或數字的等寬文字）加說明；由 `SessionStatus.allCases` 產生終端機那一段。
- [ ] **Step 4: 跑這兩個類別與 `testMainMenuHasNoDuplicateShortcuts`**，Expected：PASS。
- [ ] **Step 5: Commit** `Feat(Views): Explain status tokens and counts in a Help panel`。

### Task 9: 設定視窗的用量空狀態（C12 用量）

**Files:**
- Modify: `UI/SettingsWindowController.swift`、`UI/MainWindowController.swift`（建立處不變，用預設參數）
- Test: `Tests/SplexTests/AgentUsageTests.swift`

**Interfaces:**
- Produces: `SettingsWindowController.init(authorization: NotificationAuthorizing = UserNotificationAuthorization(), usageReader: @escaping (AgentUsageProvider) -> AgentUsage? = { AgentUsageReader.standard.read($0) })`。

- [ ] **Step 1: 寫 `testSettingsExplainsProviderWithoutData`**：勾選 Claude Code、注入的 reader 對 `.claude` 回傳 nil → `showWindow` 後可見文字含 `目前讀不到 Claude Code 用量：需要 statusline 寫出 ~/.claude/splex-usage.json`；回傳有資料時不含。Codex 讀不到時含 `目前讀不到 Codex 用量：~/.codex/sessions 沒有紀錄`。tearDown 還原 `AgentUsagePreferences.enabledProviders`。
- [ ] **Step 2: 跑**，Expected：FAIL。
- [ ] **Step 3: 實作**：`showWindow` 與勾選變動時重算，每個勾選中但讀不到的來源在 usageNote 下方加一行（`secondaryLabelColor`）。
- [ ] **Step 4: 跑 `AgentUsageTests`**，Expected：PASS。
- [ ] **Step 5: Commit** `Feat(Views): Tell which usage provider has no data in Settings`。

### Task 10: Phase 1 文件同步

**Files:**
- Modify: `DESIGN.md`、`PRODUCT.md:31-32`、`Docs/KNOWN_ISSUES.md:42`、`UI/WorkspaceContentViewController.swift:5`（只改註解）

- [ ] **Step 1: 改文件**：DESIGN.md 加「計數格式只有一個定義（`RunningCount`）」、WAIT 語音名稱改「輪到你」、標題列右側是 Git 歷史／需要注意／Inspector 三顆（:184）；PRODUCT.md 的 Inspector 與 Agent 偵測改成已完成；KNOWN_ISSUES.md:42 刪掉或改成現況；`WorkspaceContentViewController.swift:5` 拿掉「Workspace 名稱在工具列副標題」。
- [ ] **Step 2: `git diff --stat` 只有這四個檔案**。
- [ ] **Step 3: Commit** `Docs(Project): Sync docs with counts, terms and the Help panel`。
- [ ] **Step 4: Phase 1 實機驗收**（Debug 版）：VoiceOver 念 Sidebar 列的狀態為「輪到你」；Help 搜尋「狀態」找得到說明項目；設定視窗的用量提示。結果寫進「執行紀錄」。

---

## Phase 2：覆蓋規則與意見保留

### Task 11: Manager 知道終端機被蓋住（C2 Workspace 層）

**Files:**
- Modify: `Workspace/WorkspaceManager.swift`
- Test: Create `Tests/SplexTests/AttentionWhileCoveredTests.swift`

**Interfaces:**
- Produces（`WorkspaceManager`）：
  ```swift
  /// 目前選取的 Workspace 的終端機是否被 Git 歷史或審閱蓋住；由內容區設定，預設 false。
  var isTerminalCovered: () -> Bool
  func terminalCoverageDidChange()                       // 跑 reconcileAttention，有變動就 onChange(.attention)
  func clearAnsweredNotices(in workspaceID: WorkspaceID)  // 只清 .agent(.answered)
  ```
  `viewedSessionID` 在 `isTerminalCovered()` 時回傳 nil。

- [ ] **Step 1: 寫測試**（manager 層，不建視窗）
  - `testAgentAlertWhileCoveredIsRaised`：選取中的作用中窗格、`isTerminalCovered = { true }` → `raiseAgentAlert(.waiting("等你授權"), for:)` 回傳 true、`attentionCount == 1`。
  - `testUncoveringClearsNoticeOfNowVisibleTerminal`：承上，改成 `{ false }` 並呼叫 `terminalCoverageDidChange()` → `attentionCount == 0`，`onChange` 收到 `.attention`。
  - `testClearAnsweredNoticesKeepsOtherKinds`：同 Workspace 兩個 session 分別有 answered 與 waiting → `clearAnsweredNotices(in:)` 後只剩 waiting。
- [ ] **Step 2: 跑 `AttentionWhileCoveredTests`**，Expected：FAIL。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 跑 `AttentionWhileCoveredTests`、`WorkspaceAttentionTests`、`AgentMonitorTests`**，Expected：PASS。
- [ ] **Step 5: Commit** `Feat(Function): Treat a covered terminal as not being viewed`。

### Task 12: 內容區與選單套用覆蓋規則（C2 UI 層）

**Files:**
- Modify: `UI/WorkspaceContentViewController.swift`（`focusActiveTerminal`、`reloadGitHistory`、`reloadReview`、`reloadTabStrip`）、`UI/MainWindowController.swift`（`terminalActions`、`validateMenuItem`、各 action 開頭、`handleTaskAction(.review)`、init 接線）
- Test: `Tests/SplexTests/TaskReviewViewTests.swift`、`Tests/SplexTests/AttentionWhileCoveredTests.swift`

**Interfaces:**
- Consumes: Task 11。
- Produces: `MainWindowController.terminalActions` 從 `private static` 改成 `static`（測試要列舉）；`WorkspaceContentViewController.isTerminalCovered: Bool`（`isShowingGitHistory || 選取的任務在審閱中`）；`MainWindowController` init 設 `manager.isTerminalCovered = { [weak content] in content?.isTerminalCovered ?? false }`；內容區在覆蓋狀態改變時呼叫 `manager.terminalCoverageDidChange()`（比較前後值，只在改變時呼叫）。

- [ ] **Step 1: 寫測試**
  - `testTerminalCommandsAreDisabledWhileReviewing`：審閱中，`MainWindowController.terminalActions` 每個 selector 的選單項目 `validateMenuItem == false`；直接呼叫 `controller.closePane(nil)`、`splitRight(nil)` 後窗格數與 session 都不變；`resumeWork` 後 `closePane` 的 validate 回到 true。
  - `testCoveredTerminalNeverBecomesFirstResponder`：審閱中，first responder 設在審閱畫面 → `content.focusActiveTerminal(force: true)` 後 first responder 不在任何終端機 view 內；Git 歷史開著時同樣。
  - `testAgentAlertWhileReviewingSameTaskIsRaised`（主視窗整合，沿用 `ReviewFeedbackFlowTests` 的建法）：任務審閱中被選取，fixture `busy` → refresh → `waiting/permission prompt` → refresh → `attentionCount == 1`。
  - `testBellWhileGitHistoryOpenIsRaisedAndClearedOnClose`：Git 歷史開著時作用中終端機 `simulateAttention(.bell)` → `attentionCount == 1`；`setGitHistoryVisible(false)` 後 0。
  - `testStartingReviewClearsAnsweredNoticeOnly`：任務 claude 有 answered、同 Workspace 另一窗格有 waiting → `handleTaskAction(.review)`（經任務列按鈕）後只剩 waiting。
  - `testSwitchingBackToReviewingWorkspaceKeepsItsNotice`（Review Focus 1）：任務審閱中、切到 App Workspace、任務 claude 有提示 → 切回任務 Workspace 後 `attentionCount == 1`。
- [ ] **Step 2: 跑**，Expected：FAIL。
- [ ] **Step 3: 實作**：`terminalActions` 停用條件改成 `content.isTerminalCovered`；每個 terminal action 開頭 `guard !content.isTerminalCovered else { return }`；`focusActiveTerminal` 的第一個 guard 改成 `!isTerminalCovered`；`reloadTabStrip` 的區域變數改用新屬性；`.review` 在 `tasks.startReview` 後呼叫 `manager.clearAnsweredNotices(in: task.workspaceID)`。
- [ ] **Step 4: 跑 `TaskReviewViewTests`、`AttentionWhileCoveredTests`、`GitHistoryViewTests`、`ReviewFeedbackFlowTests`、`MainWindowLayoutTests`**，Expected：PASS（`testTogglingKeepsTerminalSessionsRunningAndDisablesTerminalCommands` 原樣通過）。
- [ ] **Step 5: Commit** `Fix(Views): Keep keys, focus and attention off a covered terminal`。

### Task 13: 審閱可以暫離，意見保留（C3）

**Files:**
- Modify: `UI/MainWindowController.swift`（`tasks.onChange`、`handleTaskAction`、`toggleGitHistory`、`confirmDroppingComments` 改名 `confirmMergingWithComments`）、`UI/TaskBarView.swift`、`UI/WorkspaceSidebarViewController.swift`（第二行意見數）
- Test: `Tests/SplexTests/ReviewFeedbackFlowTests.swift`、Create `Tests/SplexTests/ReviewCommentsKeptTests.swift`

**Interfaces:**
- Consumes: `ReviewCommentBook`（不改型別）。
- Produces: `TaskBarView.update(_ task: TaskModel, unpastedComments: Int)`；Sidebar 第二行的任務文字改成 `任務 · <狀態>`＋（`unpastedComments > 0` 時）` · 意見 N`，由 `sidebar.unpastedComments: (TaskID) -> Int` closure 取得（MainWindowController 接 `reviewComments.comments(for:).count`）。

- [ ] **Step 1: 改寫 `ReviewFeedbackFlowTests`**：`testResumeWithCommentsConfirmsFirst` → `testResumeKeepsCommentsWithoutAsking`（按任務列「繼續修改」→ 沒有 sheet、`.working`、意見 1 則）；`testTaskBarResumeAlsoConfirms` → `testEscapeKeepsCommentsThroughWindowDispatch`（`window.sendEvent(Esc)`）；`testOpeningGitHistoryWithCommentsConfirmsFirst` → `testOpeningGitHistoryKeepsComments`；`testCommentsClearedWhenTaskLeavesReview` → `testCommentsKeptWhenTaskLeavesReview`；`testMergeWithCommentsConfirmsFirst` 的 message 改成 `合併會結束任務，1 則意見還沒貼，要丟掉嗎？`；`testConfirmDoesNothingWhenTaskLeftReviewMeanwhile` 改由合併觸發。
- [ ] **Step 2: 寫 `ReviewCommentsKeptTests`**
  - `testWaitingClaudeDuringReviewCanBeAnsweredWithoutLosingComments`：2 則意見、fixture `waiting/permission prompt` → 按「貼到 claude」出現 `先回到終端機處理` 的 sheet（關掉）→ 任務列「繼續修改」→ `.working`、沒有 sheet、2 則意見、first responder 在任務 claude 的終端機 view 內 → fixture 改 `idle`、按「審閱」、按「貼到 claude」→ `session.sentTexts` 最後一筆含兩則意見內文，`book.comments(for:)` 為空。
  - `testCommentsClearedOnPasteDiscardAndMerge`：三種情況後都是空的；只 `resumeWork` 時不是空的。
  - `testCommentsKeptWhenMergeIsBlockedOrCancelled`（Review Focus 4）：`FakeTaskGit` 讓 `checkMerge` 回 `.blocked` → 確認丟掉後意見仍在（任務沒有真的合併）；合併 sheet 按取消 → 意見仍在。
  - `testSidebarAndTaskBarShowUnpastedCount`：進行中、2 則意見 → Sidebar 第二行與任務列狀態都含 `意見 2`。
- [ ] **Step 3: 跑這兩個類別**，Expected：FAIL。
- [ ] **Step 4: 實作**：`keepOnly(Set(tasks.tasks.map(\.id)))`；`.resume` 與 `toggleGitHistory` 不再詢問；`.merge` 走 `confirmMergingWithComments`；合併真的完成（`finishMerge` 後任務不在）時意見由 `keepOnly` 清掉；丟棄同理。
- [ ] **Step 5: 跑這兩個類別、`TaskBarTests`、`ReviewCommentsViewTests`**，Expected：PASS（`testBusyAndWaitingShowReasonAndKeepComments`、`testCommentsSurviveSwitchingWorkspace`、`testDiscardDoesNotAskAboutComments`、`testDraftClearedAfterSaveAndWhenLeavingReview` 原樣通過）。
- [ ] **Step 6: Commit** `Feat(Views): Keep review comments when leaving review`。

### Task 14: 回到審閱時判斷沒打開檔案的意見位置（C3 位置已變動）

**Files:**
- Modify: `UI/TaskReviewViewController.swift`（`reload`、`state(of:)`）
- Test: `Tests/SplexTests/ReviewCommentsKeptTests.swift`

**Interfaces:**
- Produces: `TaskReviewViewController` 內部 `private var commentedRows: [String: [GitDiffRow]]`：`reload` 讀到 source 後，對「有意見、而且還在變更清單裡」的路徑 `await source.diff(of:)`，用 `GitDiffLayout.unified` 算出列存起來；`state(of:)` 先看 `changes.displayedRows(forPath:)`，沒有再看 `commentedRows`。

- [ ] **Step 1: 寫 `testMovedAnchorMarkedInUnopenedFileAfterReturning`**：變更有 `a.txt`、`b.txt`，意見在 `b.txt` 第 12 行、畫面停在 `a.txt` → 離開審閱、`FakeTaskGit.diff` 改掉第 12 行 → 回到審閱、不打開 `b.txt` → `commentListEntries()` 中那則的 state 是 `.moved`。
- [ ] **Step 2: 跑**，Expected：FAIL（`.current`）。
- [ ] **Step 3: 實作**（讀取失敗的路徑略過，維持 `.current`）。
- [ ] **Step 4: 跑 `ReviewCommentsKeptTests`、`ReviewCommentsViewTests`、`TaskReviewViewTests`**，Expected：PASS。
- [ ] **Step 5: Commit** `Fix(Views): Check moved comments in files that are not open`。
- [ ] **Step 6: Phase 2 實機驗收**：審閱中按 ⌘W、⌘T 沒作用；審閱時讓 claude 要授權 → Sidebar 變 WAIT → 繼續修改 → 回答 → 審閱 → 意見還在 → 貼上。寫進「執行紀錄」。

---

## Phase 3：狀態單一來源、跳轉與清單

### Task 15: claude 仍在等你（C1 Workspace 層）

**Files:**
- Create: `Workspace/AgentWaiting.swift`
- Modify: `Workspace/WorkspaceManager.swift`、`Workspace/AgentMonitor.swift`
- Test: `Tests/SplexTests/WorkspaceAttentionTests.swift`、`Tests/SplexTests/AgentMonitorTests.swift`

**Interfaces:**
- Produces:
  ```swift
  struct AgentWaiting: Equatable, Sendable { let text: String; let since: Date }
  // WorkspaceManager
  func setAgentWaiting(_ waiting: AgentWaiting?, for sessionID: SessionID)   // 有變動才 onChange(.attention)
  func agentWaiting(for sessionID: SessionID) -> AgentWaiting?               // session 已不存活時 nil
  func stillWaiting(in workspaceID: WorkspaceID) -> AgentWaiting?            // 該 Workspace 沒有未看提示、但仍在等的第一個
  ```
  `status(of:in:)` 取「提示的狀態」與「仍在等 ? .waiting : nil」較大者；`reconcileAttention` 一併移除不存活 session 的 `agentWaiting`。`AgentMonitor.apply` 對 Claude 窗格寫入 `AgentWaiting(text: AgentActivity.waitingText(w), since: activity.statusChangedAt ?? now)`，其他狀態、讀不到登記檔、Codex 一律寫 nil。

- [ ] **Step 1: 寫測試**
  - `testAgentWaitingKeepsWaitStatusAfterNoticeIsSeen`：背景 claude waiting → `revealSession` → `attentionCount == 0`、`status(of:) == .waiting`、`status(ofWorkspace:) == .waiting`。
  - `testWaitingOutranksFailedNotice`：同一 session 有 failed 提示又在等 → `.waiting`。
  - `testAgentWaitingClearsWhenSessionEnds`：`terminateSessions` 後 `.exited`、`agentWaiting(for:) == nil`。
  - `testLaunchFailedSessionIsNotCounted`：啟動失敗的 session → `status == .failed`、`attentionCount == 0`。
  - `testTransferredWaitingSessionStaysWaiting`（Review Focus 3）：在等的 session 搬到另一個 Workspace → 新 Workspace `status(ofWorkspace:) == .waiting`、`stillWaiting(in:)` 不是 nil。
  - `AgentMonitorTests`：`testAlertForViewedPaneIsNotRaised` 加斷言 `status == .waiting`；`testRegistrationRemovedClearsBadgeAndWaiting` 加 `agentWaiting(for:) == nil`；新增 `testCodexPaneNeverSetsAgentWaiting`。
- [ ] **Step 2: 跑**，Expected：FAIL。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 跑 `WorkspaceAttentionTests`、`AgentMonitorTests`、`AttentionWhileCoveredTests`**，Expected：PASS。
- [ ] **Step 5: Commit** `Feat(Function): Keep WAIT while claude is still waiting after the notice is seen`。

### Task 16: Sidebar 第二行、Tab 旗標與 claude 閒置（C1 UI 層）

**Files:**
- Create: `Workspace/TaskClaudeState.swift`
- Modify: `Workspace/WorkspaceManager.swift`（`claudePane(in:)` 從 `ReviewFeedbackDelivery` 搬來）、`Workspace/ReviewFeedbackDelivery.swift`、`UI/WorkspaceSidebarViewController.swift`（`detail(for:)`）、`UI/WorkspaceContentViewController.swift`（`tabStatus`）、`UI/MainWindowController.swift`（接線）
- Test: `Tests/SplexTests/MainWindowLayoutTests.swift`、Create `Tests/SplexTests/StatusConsistencyTests.swift`

**Interfaces:**
- Produces:
  ```swift
  struct ClaudePane: Equatable { let pane: PaneID; let sessionID: SessionID }
  // WorkspaceManager：搜尋順序同原本（目前 Tab 作用中窗格 → 同 Tab → 其他 Tab）
  func claudePane(in workspaceID: WorkspaceID) -> ClaudePane?
  enum TaskClaudeState: Equatable {
      case none, unknown, idle, busy
      case waiting(String)   // AgentActivity.waitingText 之後的文字
      static func resolve(pane: ClaudePane?, activity: AgentActivity?) -> TaskClaudeState
  }
  // Sidebar 與內容區
  var taskClaudeState: (WorkspaceID) -> TaskClaudeState   // 預設 { _ in .none }
  ```
  `ReviewFeedbackDelivery` 改用 `workspaces.claudePane(in:)`，行為不變。Sidebar 第二行依 spec C1 的 5 層順序；第 3 層在 `.idle` 而且該 Workspace 沒有提示時加 ` · claude 閒置`。`tabStatus`：任一窗格有提示或 `agentWaiting` 時取彙總，否則看作用中窗格。

- [ ] **Step 1: 寫測試**
  - `StatusConsistencyTests.testEverySurfaceShowsSameStatusForWaitingAgent`：依 spec 12.3 C1（Sidebar 列、Tab 2、窗格標題列、狀態列、Inspector 名冊都是 `.waiting`，第二行 `在等你：等你授權`；改 busy 後 refresh 一次全部 `.running`）。
  - `testSidebarSecondLineKeepsWaitingTextAfterSeen`。
  - `testTaskSecondLineShowsIdleClaude`：任務 claude `idle` 而且沒有提示 → `任務 · 進行中 · claude 閒置`；改 `busy` 並 refresh → `任務 · 進行中`。
  - `testTabFlagShowsWaitingAgentInInactivePane`、`testTabFlagKeepsExitOfActivePane`。
  - `testDockBadgeIgnoresSeenStillWaiting`、`testSeenStillWaitingDoesNotFlashAgain`（refresh 前後 Sidebar 列 `isFlashing == false`）。
- [ ] **Step 2: 跑**，Expected：FAIL。
- [ ] **Step 3: 實作**；MainWindowController 的 `taskClaudeState` closure：`TaskClaudeState.resolve(pane: manager.claudePane(in:), activity: pane.flatMap { agentMonitor.activity(for: $0.sessionID) })`。
- [ ] **Step 4: 跑 `StatusConsistencyTests`、`MainWindowLayoutTests`、`TaskBarTests`、`ReviewFeedbackDeliveryTests`、`ReviewFeedbackFlowTests`**，Expected：PASS（`testSidebarSecondLineShowsTaskState` 依新規則改寫）。
- [ ] **Step 5: Commit** `Feat(Views): Show still-waiting reasons and idle task claude in the Sidebar`。

### Task 17: 統一 `reveal`，⇧⌘U 輪流（C4）

**Files:**
- Modify: `Workspace/WorkspaceManager.swift`、`UI/MainWindowController.swift`、`UI/AttentionMenu.swift`（`onReveal` 改成 `onSelect: ((SessionID) -> Void)?`）、`UI/AttentionNotifier.swift`、`UI/InspectorViewController.swift`（`RosterEntry` 加 `sessionID`、`onRevealSession`）、`App/AppDelegate.swift`
- Test: `Tests/SplexTests/WorkspaceAttentionTests.swift`、`Tests/SplexTests/MainWindowLayoutTests.swift`、`Tests/SplexTests/AttentionNotifierTests.swift`

**Interfaces:**
- Produces:
  ```swift
  // WorkspaceManager（init 新增 now: @escaping () -> Date = Date.init，造訪時間用它）
  var stillWaitingSessions: [SessionID]   // 仍在等、沒有未看提示；依上次造訪時間由舊到新，沒造訪過的最前
  func nextAttentionTarget() -> SessionID?   // spec C4 的順序，跳過「目前畫面上的」session（選取 Workspace 的選取 Tab 的作用中窗格，不論是否被蓋住）
  // jumpToLatestAttention() 改成 nextAttentionTarget().map(revealSession) ?? false
  // revealSession 與 terminalSessionDidBecomeFocused 都記下造訪時間
  // MainWindowController
  func reveal(_ sessionID: SessionID)   // spec C4 的 5 步
  // AttentionNotifier
  var reveal: ((SessionID) -> Void)?    // nil 時退回 manager.revealSession
  ```
  `jumpToAttention` 改成 `nextAttentionTarget().map(reveal)`，validate 為 `nextAttentionTarget() != nil`。`AttentionMenu.onSelect`、`inspector.onRevealSession`、`AppDelegate` 的 `notifier.reveal` 都接到 `controller.reveal`。

- [ ] **Step 1: 寫測試**
  - `testJumpRotatesThroughStillWaitingAgents`：注入遞增的 `now`；s1（較早造訪）、s3 仍在等，s2 有新提示 → 連續 `jumpToLatestAttention()` 依序到 s2、s1、s3、s1；全部改成 nil 後回傳 false。
  - `testJumpSkipsCurrentlyDisplayedSession`：只有目前畫面上的 session 在等 → `nextAttentionTarget() == nil`。
  - `testFocusingTerminalCountsAsVisit`（Review Focus 2）：s1、s3 都在等、s1 較早造訪 → `terminalSessionDidBecomeFocused(s1 的 session)` → 選到別處後 `nextAttentionTarget() == s3`。
  - `testJumpMenuItemEnabledWhileAgentStillWaiting`。
  - `testEveryRevealEntryLeavesReviewAndFocusesVisibleTerminal`：依 spec 12.3 C4，四個入口各一輪（`sendAction(jumpToAttention)`、`attentionMenu` 項目的 action、`AttentionNotifier` 的假 poster 觸發 `onOpen`、Inspector 名冊列 `onActivate`）。
  - `AttentionNotifierTests.testOpeningNotificationUsesSharedReveal`：closure 只收到 1 次且 `SessionID` 正確。
  - 原樣通過：`testJumpVisitsNewestAttentionFirst`、`testJumpSelectsTabAndPaneOfAttention`、Task 3 的 `testJumpToAttentionMenuActionClosesGitHistory`、`testJumpAndMenuReachSubagentFailure`。
- [ ] **Step 2: 跑**，Expected：FAIL。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 跑 `WorkspaceAttentionTests`、`MainWindowLayoutTests`、`AttentionNotifierTests`、`ReviewCommentsKeptTests`、`AgentSectionViewTests`**，Expected：PASS。
- [ ] **Step 5: Commit** `Feat(Views): Route every jump through one reveal and rotate still-waiting agents`。

### Task 18: 窗格標題列只有一個 WAIT（C6）

**Files:**
- Rename: `UI/AgentBadgeView.swift` → `UI/SubagentCountView.swift`（`git mv`）
- Modify: `Workspace/AgentActivity.swift`（`AgentBadge` 拿掉 `isWaitingForUser`）、`UI/PaneHeaderView.swift`、`UI/WorkspaceContentViewController.swift`、`UI/MainWindowController.swift`
- Test: `Tests/SplexTests/PaneHeaderTests.swift`、`Tests/SplexTests/AgentMonitorTests.swift`

**Interfaces:**
- Produces: `AgentBadge(running: Int)`，`isEmpty == (running == 0)`；`SubagentCountView`（identifier `subagentCount`，文字 `子代理 N`，0 時隱藏，`var onClick: (() -> Void)?`）；`PaneHeaderAction.showSubagents`；窗格標題列 `badge.style = header.status == .waiting ? .full : .glyph`。內容區收到 `.showSubagents` 時 `setActivePane` 並呼叫 `onShowInspector`（MainWindowController 打開 Inspector）。

- [ ] **Step 1: 寫測試**
  - `testWaitingPaneHeaderShowsExactlyOneWaitPlate`：等你＋2 個子代理 → 標題列可見的 `WAIT` 恰好 1 個、`isShowingPlate`、`子代理 2` 可見。
  - `testRunningPaneHeaderStaysGlyphOnly`。
  - `testSubagentCountOpensInspectorOnThatPane`：對非作用中窗格的 `子代理 1` 送 mouseDown／mouseUp → `isInspectorVisible`、作用中窗格變成它。
  - 改寫：`testBadgeAndAlertsFromActivity`、`testPaneHeaderShowsAgentBadge`、`testCodexPaneShowsRunningSubagentsBadge` 等用到 `isWaitingForUser` 或 identifier `agentBadge` 的地方。
- [ ] **Step 2: 跑**，Expected：FAIL。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 跑 `PaneHeaderTests`、`AgentMonitorTests`、`MainWindowLayoutTests`**，Expected：PASS。
- [ ] **Step 5: Commit** `Fix(Views): Show one WAIT per pane header and name the subagent count`。

### Task 19: 需要注意清單（C5）

**Files:**
- Modify: `UI/AttentionMenu.swift`、`UI/MainWindowController.swift`（`showAttentionMenu`、`updateNotificationsButton`、工具列 label）、`UI/MainMenu.swift`（Workspace 選單）
- Test: Create `Tests/SplexTests/AttentionMenuTests.swift`、`Tests/SplexTests/MainWindowLayoutTests.swift`、`Tests/SplexTests/MainMenuShortcutTests.swift`

**Interfaces:**
- Consumes: Task 15 `agentWaiting(for:)`、Task 17 `stillWaitingSessions`、`AttentionMenu.onSelect`。
- Produces: `AttentionMenu.init(manager: WorkspaceManager, now: @escaping () -> Date = Date.init)`；`MainWindowController.presentAttentionMenu: (NSMenu, NSPoint, NSView?) -> Void`（預設呼叫 `popUp(positioning: nil, at:in:)`，測試換成記錄用）；`showAttentionMenu(_ sender:)` 依 sender 是否為 `NSToolbarItem` 決定位置。

- [ ] **Step 1: 寫測試**
  - `testMenuListsNewAndStillWaitingOnce`、`testFailedNoticeListedUnderNew`、`testEmptyMenuExplainsWhatAppearsHere`（文字見 Global Constraints；已等 5 分鐘時第二行 `等你授權 · 已等 5 分鐘`）。
  - `testKeyboardInvokedListAnchorsAtContentTopRight`：從選單項目送 `showAttentionMenu` → presenter 收到 `window.contentView`，點的 y 等於 `contentLayoutRect.maxY - Spacing.small`、`x + menu.size.width <= contentLayoutRect.maxX`。
  - `testToolbarClickedListUsesMouseLocation`：sender 是工具列項目 → view 為 nil。
  - `testToolbarItemDescribesNewAndStillWaitingCounts`：1 則新提示＋1 個仍在等 → 工具列項目 label `需要注意`、`toolTip` 與 image 的 accessibilityDescription 都是 `需要注意（新的 1、仍在等你 1）`；都清掉後 `toolTip == "需要注意"`。強調色在「新的或仍在等」任一個大於 0 時開啟。
  - `MainMenuShortcutTests`：Workspace 選單有 `跳到下一個需要注意的終端機`（⇧⌘U）、`顯示需要注意清單`（⌥⌘U，action `showAttentionMenu(_:)`）；`testMainMenuHasNoDuplicateShortcuts` 通過。
  - 改寫 `testNotificationsToolbarItemListsAttentionAndRevealsTerminal`：跳過停用的分段標題找第一個可點的項目。
- [ ] **Step 2: 跑**，Expected：FAIL。
- [ ] **Step 3: 實作**（項目沿用現有的兩行 attributedTitle；分段標題與說明是停用項目）。
- [ ] **Step 4: 跑這三個類別與 `testExistingShortcutsArePreserved`**，Expected：PASS。
- [ ] **Step 5: Commit** `Feat(Views): List new and still-waiting agents in the attention menu`。
- [ ] **Step 6: Phase 3 實機驗收**：真的 claude 停在授權、看一眼不回答就切走 → 所有層級 WAIT；回答後 2 秒內回到 RUN；App 在背景、審閱開著時點系統通知 → 看到終端機、可以直接打字；⌥⌘U 位置與 VoiceOver；四種外觀的窗格標題列離屏截圖。寫進「執行紀錄」。

---

## Phase 4：任務選單、鍵盤審閱、任務列下一步

### Task 20: 任務選單（C8 選單）與畫面動作都有選單項目

**Files:**
- Modify: `UI/MainMenu.swift`（`makeTaskMenu()`，插在 Workspace 與編輯之間；Workspace 選單移除 `新任務…`）、`UI/MainWindowController.swift`
- Test: `Tests/SplexTests/MainMenuShortcutTests.swift`、Create `Tests/SplexTests/TaskMenuTests.swift`、Create `Tests/SplexTests/MenuCoverageTests.swift`、`Tests/SplexTests/MainWindowLayoutTests.swift`

**Interfaces:**
- Produces（`MainWindowController`，都作用在目前選取的 Workspace 的任務）：`toggleReview(_:)`、`pasteReviewFeedback(_:)`、`mergeSelectedTask(_:)`、`retrySelectedTaskCleanup(_:)`、`discardSelectedTask(_:)`、`forgetSelectedTask(_:)`；全部轉給 `handleTaskAction`。`validateMenuItem`：沒有任務時全部 false；`toggleReview` 標題在審閱中為 `回到終端機`、否則 `審閱變更`，只在 working／reviewing 啟用；`pasteReviewFeedback` 只在審閱中且意見 > 0；`mergeSelectedTask` 只在審閱中；`retrySelectedTaskCleanup` 只在清理未完成；`forgetSelectedTask` 只在清理未完成或遺失。

- [ ] **Step 1: 寫測試**
  - `testTaskMenuItems`：任務選單項目、鍵與 action 依 Global Constraints；Workspace 選單沒有 ⇧⌘N；`testMainMenuHasNoDuplicateShortcuts` 通過。`testExistingShortcutsArePreserved` 的 ⇧⌘N 改成在任務選單。
  - `TaskMenuTests.testReviewMenuTogglesAndValidates`：`sendAction(toggleReview)` 在 `.working ⇄ .reviewing` 間切換，validate 後標題跟著換；一般 Workspace 時 false。
  - `testMergeMenuOnlyEnabledWhileReviewing`：進行中 false、審閱中 true；`sendAction` 後 `git.callNames()` 含 `branchExists`。
  - `testPasteFeedbackMenuEnabledOnlyWithComments`、`testDiscardMenuShowsSameConfirmationAsTaskBar`（sheet message 含 `要丟棄任務「Fix Login」嗎？`）。
  - 支架可用時（Task 4）：`testOptionCommandRTogglesReviewThroughMenuKeyEquivalent`。
  - `MenuCoverageTests.testEveryOnScreenActionHasMenuEquivalent`：建立 `TaskBarAction` 每個 case 對應的 selector 表、窗格標題列的 split／zoom／close、執行時讀 `window.toolbar.items` 的每個 action、`showSubagents` 對應的 `toggleInspectorPanel(_:)`，每個都要在 `MainMenu.make()` 找到 action 相同的項目，缺的時候失敗訊息列出名稱。
  - 改寫 `testNewTaskMenuItemAndQuickAccessButton`：改從 `任務` 選單找。
- [ ] **Step 2: 跑**，Expected：FAIL。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 跑這四個類別與 `MainWindowLayoutTests`**，Expected：PASS。
- [ ] **Step 5: Commit** `Feat(Views): Add the Task menu so the task flow works from the keyboard`。

### Task 21: 鍵盤審閱（C8 鍵盤）

**Files:**
- Modify: `UI/GitChangesPane.swift`（key view loop、`focusFileList()`）、`UI/GitDiffView.swift`（`GitDiffTableView.keyDown` 的 Return）、`UI/TaskReviewViewController.swift`（`focus()`）
- Test: Create `Tests/SplexTests/ReviewKeyboardPathTests.swift`、`Tests/SplexTests/GitDiffCommentingTests.swift`

**Interfaces:**
- Produces: `GitChangesPane.focusFileList()`；`searchField.nextKeyView = outline`、`outline.nextKeyView = diffView.tableView`、`diffView.tableView.nextKeyView = searchField`；`GitDiffTableView` 收到 Return（keyCode 36／76、沒有修飾鍵）且 `commenting != nil` 時呼叫 `requestComment(selection: selectedRowIndexes, clickedSide: nil)`，否則交給 super；`TaskReviewViewController.focus()` 改成 `changes.focusFileList()`。錨點側邊沿用 `ReviewCommentAnchor` 在 `clickedSide == nil` 時的規則（新版優先、只有刪除行用舊版），不必另寫。

- [ ] **Step 1: 寫測試**
  - `testEnteringReviewFocusesFileList`、`testTabCyclesSearchFileListAndDiff`（`window.sendEvent` 送 Tab 三次回到搜尋欄）、`testEscapeFromDiffTableLeavesReview`（意見保留）。
  - `testCommentWithoutMouseFromEnteringReview`：依 spec 12.3 C8（`toggleReview` 後全程 `window.sendEvent`；editor 出現、錨點 `.new`；輸入後 ⌘↩；1 則意見）。
  - `GitDiffCommentingTests.testReturnOnSelectedLinesOpensCommentEditor`、`testReturnOnDeletedOnlySelectionAnchorsOldSide`、`testReturnWithoutSelectionDoesNothing`、`testReturnInGitHistoryDiffDoesNothing`。
- [ ] **Step 2: 跑**，Expected：FAIL。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 跑這兩個類別、`GitHistoryViewTests`、`GitDiffViewTests`、`ReviewCommentsViewTests`**，Expected：PASS（Git 歷史共用 key view loop，16 個既有測試都要過）。
- [ ] **Step 5: Commit** `Feat(Views): Review and comment on a diff without the mouse`。

### Task 22: 任務列寫出「下一步」（C9）

**Files:**
- Modify: `UI/TaskBarView.swift`、`UI/WorkspaceContentViewController.swift`（`reloadTaskBar`）
- Test: `Tests/SplexTests/TaskBarTests.swift`

**Interfaces:**
- Consumes: Task 16 `TaskClaudeState`、Task 13 的意見數。
- Produces: `TaskBarView.update(_ task: TaskModel, context: TaskBarContext)`，`struct TaskBarContext: Equatable { let unpastedComments: Int; let claude: TaskClaudeState }`（取代 Task 13 的 `unpastedComments:` 參數）；`static func nextStep(for state: TaskState, claude: TaskClaudeState) -> String?`（spec C9 表格逐字；`.waiting` 依文字選「回覆」或「授權」：`等你授權` → 授權，其他 → 回覆；清理未完成、遺失回傳 nil）。主按鈕 tooltip：`審閱變更（⌥⌘R）`、`回到終端機，意見會保留（Esc／⌥⌘R）`。

- [ ] **Step 1: 寫測試** `testTaskBarShowsNextStep`：表格 8 種情況各一筆斷言 `nextStep(for:claude:)`，再用主視窗驗一筆「claude 在其他 Tab、idle」時任務列可見文字含 `下一步：審閱（⌥⌘R）`；`testPrimaryButtonTooltipShowsShortcut`。改寫 `testTaskBarShowsBranchStateAndPrimaryAction`、`testTaskBarForMissingAndCleanupFailedTasks`。
- [ ] **Step 2: 跑**，Expected：FAIL。
- [ ] **Step 3: 實作**（下一步放在狀態字之後的獨立 label，`secondaryLabelColor`，壓縮優先序最低）。
- [ ] **Step 4: 跑 `TaskBarTests`、`ReviewCommentsKeptTests`**，Expected：PASS。
- [ ] **Step 5: Commit** `Feat(Views): Tell the next step of a task in the task bar`。
- [ ] **Step 6: Phase 4 實機驗收**：`ghostty +list-keybinds` 對照 ⌥⌘R、⇧⌘M、⌥⌘U；前景 App 按 ⌥⌘R、⇧⌘M、⌥⌘U、⇧⌘U 都有作用；全程不用滑鼠走一次建任務 → 審閱 → 留意見 → 貼回 → 合併；Help 搜尋「審閱」「合併」。寫進「執行紀錄」。

---

## Phase 5：生命週期動作集中到任務列

### Task 23: 任務列負責生命週期，審閱畫面只負責內容（C10）

**Files:**
- Modify: `UI/TaskBarView.swift`、`UI/TaskReviewViewController.swift`（移除繼續修改／丟棄／合併按鈕；`onAction` 只剩 `.pasteFeedback`，Esc 仍送 `.resume`）、`UI/WorkspaceContentViewController.swift`（`reloadTaskBar` 的 Focus Mode 規則）
- Test: `Tests/SplexTests/TaskBarTests.swift`、`Tests/SplexTests/TaskReviewViewTests.swift`、`Tests/SplexTests/ReviewFeedbackFlowTests.swift`、`Tests/SplexTests/ReviewCommentsKeptTests.swift`

**Interfaces:**
- Produces: 任務列在審閱中有 `繼續修改` 與 `合併…` 兩顆按鈕（合併 → `.merge`）；⋯ 選單 `丟棄任務…`、清理未完成或遺失時再加 `只移除紀錄…`；`reloadTaskBar` 在 `isChromeHidden && task.state != .reviewing` 時才隱藏。壓縮優先序由低到高：下一步 label → errorLabel → branchLabel（中段截斷）→ nameLabel；狀態字與按鈕 `required`。

- [ ] **Step 1: 寫測試**
  - `testReviewShowsEachTaskActionExactlyOnce`：審閱中 `繼續修改`、`合併…` 各 1 個且都在 `TaskBarView` 裡；審閱畫面沒有這兩個與 `丟棄任務…`，仍有 `貼到 claude`、`重新整理`。
  - `testFocusModeKeepsTaskBarWhileReviewing`：Focus Mode＋審閱中任務列可見；`resumeWork` 後隱藏（`testFocusModeHidesTaskBar` 原樣通過）。
  - `testReviewTaskBarFitsAt640`（Review Focus 5）：視窗 640pt、Sidebar 展開、審閱中、下一步是最長的那句 → 兩顆按鈕 frame 完全在任務列內且不重疊；下一步 label 被截斷（`fittingSize.width > frame.width`）。
  - 改寫審閱畫面測試中從審閱 view 找 `繼續修改`／`合併…`／`丟棄…` 的地方，改從任務列找（含 `TaskReviewViewTests.swift:84`、`ReviewFeedbackFlowTests` 的合併與丟棄）。
- [ ] **Step 2: 跑**，Expected：FAIL。
- [ ] **Step 3: 實作**。
- [ ] **Step 4: 跑完整 `$TEST`**，Expected：除已知失敗外 PASS。
- [ ] **Step 5: Commit** `Refactor(Views): Keep task lifecycle actions in the task bar only`。

### Task 24: 文件同步與整體驗收（C13）

**Files:**
- Modify: `DESIGN.md`、`Docs/specs/2026-10-21-review-feedback-design.md`、`Docs/specs/2026-10-23-feature-consolidation-design.md`（狀態行與驗收結果）、本計畫（執行紀錄）

- [ ] **Step 1: DESIGN.md**：窗格標題列 WAIT 改用完整樣式（StatusBadge 段落與 :219 附近）、`SubagentCountView`、新增五條規則（狀態單一來源、覆蓋規則、計數格式、任務動作位置、畫面動作都有選單項目）、任務列與審閱畫面的職責。
- [ ] **Step 2: review-feedback spec**：:30、:117、:121 標註「已由 2026-10-23 功能整合設計 C3 取代」，不刪原文。
- [ ] **Step 3: 跑完整 `$TEST`**，Expected：除已知失敗外 PASS，照實列出失敗名稱。
- [ ] **Step 4: 對照 spec 第 11 節**：每一列的測試都存在且通過（`grep -rn "func <名稱>" Tests/` 逐一確認），缺的補上或回報。
- [ ] **Step 5: 整合 spec 的狀態改成「已實作」並寫入各階段的實機驗收結果。**
- [ ] **Step 6: Commit** `Docs(Project): Record the consolidation results and supersede review-feedback rules`。

---

## 執行紀錄

### Phase 0：支架與基準失敗

- **選單快捷鍵支架：不可用。** `MenuKeyEquivalentHarnessTests.testOptionCommandGTogglesGitHistoryThroughMenu` 單獨跑 5 次都失敗：測試主程式在背景（`NSApp.isActive == false`、沒有 key window），主選單回報接手但 action 找不到 target。該測試改成 `XCTSkipIf`（完整測試中的 1 個預期略過）；之後的新快捷鍵只測 `MainMenu.make()` 結構＋`NSApp.sendAction`＋`validateMenuItem`，按鍵改由實機驗收。
- **基準失敗 `GitHistoryViewTests.testLogColumnCollapsesAndRestores`：產品 bug，已修。** 系統捲軸樣式為 legacy（接外接滑鼠）時，捲軸佔 17pt，scroll view 寬度壓不到 0，實際 App 收合後左邊會留空白；結果取決於跑測試的機器。修正：`applyLogCollapsed()` 收合時關掉垂直捲軸、展開時恢復；測試固定 legacy 捲軸樣式並補斷言。
- **Task 4 修正後連跑 5 次完整測試：** 552 tests，1 skipped，0 failures，5 次全過。

### 各階段實機驗收（agent 沒有螢幕與輔助使用權限，全部待使用者在 Debug 版 `Scripts/dev.sh` 驗收）

Phase 1 驗證方式是離屏截圖（淺色與深色），圖例面板與設定視窗可讀、無重疊、無裁切；小瑕疵不修：圖例說明文字與狀態欄位垂直對不齊（單行說明比 badge 高約半行）、「數字」段左欄固定 120pt 剛好塞滿。

- Phase 1：VoiceOver 念 Sidebar 列狀態為「輪到你」；Help 選單搜尋「狀態」找得到「狀態與數字說明…」。
- Phase 2：審閱中按 ⌘W、⌘T 沒作用；審閱時讓 claude 要授權，Sidebar 變 WAIT；繼續修改（及 Esc）→ 回答 → 審閱，意見還在，可貼上；⌃1–9 在審閱中不切 Tab。
- Phase 3：真的 claude 停在授權、看一眼不回答就切走，所有層級仍是 WAIT；回答後 2 秒內回到 RUN；App 在背景、審閱開著時點系統通知，看到終端機且可直接打字；⌥⌘U 清單位置（內容區右上角）與 VoiceOver；四種外觀的窗格標題列；真實按鍵 ⌥⌘U、⇧⌘U；Inspector 名冊在一般 Workspace 點選會關閉 Git 歷史並把焦點交給終端機。
- Phase 4：`ghostty +list-keybinds` 對照 ⌥⌘R、⇧⌘M、⌥⌘U 沒有衝突；前景 App 按 ⌥⌘R、⇧⌘M、⌥⌘U、⇧⌘U 都有作用；全程不用滑鼠走一次 建任務 → 審閱 → 留意見 → 貼回 → 合併；Help 搜尋「審閱」「合併」。
- Task 21（鍵盤審閱）：
  1. 進入審閱（⌥⌘R 或任務列「審閱變更」）後按 ↓↑，檔案清單有反應。
  2. 審閱中 Tab／⇧Tab 在搜尋檔案、檔案清單、diff 之間循環。
  3. Git 歷史的「變更」分頁也能 Tab 循環；在它的 diff 選一行按 Return 沒有反應。
  4. 審閱 diff 選一行按 Return（及數字鍵盤 Enter）打開「加入意見…」；並排時選修改行錨點在新版，只選刪除行是「原本第 N 行」。
  5. 編輯框直接打字，⌘↩ 儲存。
  6. 焦點在檔案清單或 diff 時按 Esc 離開審閱，意見保留。
  7. diff 第一次按 ↓ 跳過 hunk 標頭；滑鼠點 hunk 標頭不再選取它（確認可接受）。
  8. 全程不用滑鼠：建任務 → 審閱 → 留意見 → 貼回 → 合併。
  9. 不在審閱時，Sidebar 按 Tab／⇧Tab 會移到終端機；開關 Git 歷史、進出審閱後也一樣。
  10. 在審閱中結束 App、重新啟動後，Sidebar 按 Tab／⇧Tab 會移到終端機。

### 整體驗收（Task 24）

Task 24 的完整 `$TEST`：645 個測試，1 個略過（`MenuKeyEquivalentHarnessTests.testOptionCommandGTogglesGitHistoryThroughMenu`，支架不可用），0 個失敗。整體審閱後的修正（⇧⌘U 可跳到被審閱或 Git 歷史蓋住的作用中終端機、`MainMenu.make()` 不再改寫 `NSApp` 的視窗與說明選單）加了 4 個測試；2026-10-23 最後一次完整 `$TEST`（不篩選）：649 個測試，1 個略過（同上），0 個失敗。第 11 節的測試名稱逐一核對，只有 `testPaneHeaderShowsAgentBadge` 因改名對不上（已由 `testPaneHeaderShowsSubagentCount` 與 `testWaitingPaneHeaderShowsExactlyOneWaitPlate` 取代）。
