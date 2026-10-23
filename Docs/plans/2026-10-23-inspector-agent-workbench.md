# Inspector AI 工作台 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 右側 Inspector 拿掉 Workspace 卡片與 TERMINALS 名冊，改成目前 Workspace 每個 Claude Code／Codex 窗格一張卡片（狀態、最後回答、RUN／FAIL 子代理），點卡片跳到該窗格。

**Architecture:** Workspace 層新增純值的 `AgentPaneSummary` 與 `WorkspaceManager.agentPaneSummaries(in:activity:)`，所有「哪些窗格、什麼狀態、第二行寫什麼」的規則都在這裡，不碰 AppKit。`AgentSectionView.swift` 改寫成 `AgentPaneCardView.swift`（一張卡片＝一個窗格），新增 `AgentWorkbenchView` 以 `sessionID` 保留卡片、整體捲動。`InspectorViewController` 只剩「組 summaries → 交給 workbench」。

**Tech Stack:** Swift、AppKit、XCTest。

**Spec:** `Docs/specs/2026-10-23-inspector-agent-workbench-design.md`（以下簡稱 spec，章節編號沿用）。

## Global Constraints

- 分支：直接在 main 上做（使用者已在 main 上 commit spec）；不自動開分支、不 push。
- 新檔案放進 `UI/`、`Workspace/`、`Tests/SplexTests/` 即可，專案用 file system synchronized groups，不改 `project.pbxproj`。改名用 `git mv`。
- 程式註解與文件用繁體中文；簡單函式不寫註解。
- UI 文字（逐字）：
  - 區段標題 `AI 窗格`；空狀態 `這個 Workspace 沒有執行 Claude Code 或 Codex 的窗格。`
  - 讀不到狀態 `讀不到 <CodingAgent.displayName> 的狀態。`
  - 第二行 `Tab N`、`Tab N · <detail>`（中間是「空白·空白」）；回答完成的 detail 是 `回答完成`。
  - 子代理計數 `N 執行中/M`；卡片 tooltip `切換到這個終端機`。
- 數值：回答摘要 `maximumNumberOfLines = 3`；卡片間距 `Spacing.gutter`；精簡版面門檻沿用 `InspectorGroup.compactWidth`（260）。
- 狀態一律讀 `WorkspaceManager.status(of:in:)`（spec 決定 7），卡片不自行推算。
- 測試指令（`$TEST`）：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' -test-timeouts-enabled YES -maximum-test-execution-time-allowance 120 test`；單一類別或方法加 `-only-testing:SplexTests/<類別>[/<方法>]`。
- 已知偶發失敗（照實列出名稱，重跑 2 次仍失敗才算擋下）：`GhosttyColorSchemeTests.testConditionalThemeFollowsSplexAppearance`、`WorkspaceIntegrationTests.testSwitchingWorkspacesKeepsShellRunningAndOnlyShowsSelectedWorkspace`、`GhosttyTerminalIntegrationTests.testNarrowSplitPaneKeepsTerminalWithinPaneBounds`。
- 實機驗收只用 Debug 版（`Scripts/dev.sh`），不碰 `~/Applications/Splex.app` 穩定版與它的資料。
- commit 格式：`Type(Scope): Subject`，空一行後是編號英文句子（句點結尾），最後一行 `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`。每個 commit 只 `git add` 該 task 列出的檔案。

## Review Focus

1. 每 2 秒更新時使用者已經往下捲 → 捲動位置不變，只有作用中窗格改變時才捲到它的卡片（Task 3 `testRefreshKeepsScrollPositionWhenActiveUnchanged`）。
2. 兩個窗格標題相同（兩個都叫「Claude Code」）→ 兩張卡片都在，各自對應自己的 session，點了跳到對的窗格（Task 3 `testSameTitlesKeepSeparateCards`）。
3. 窗格關閉或 AI CLI 結束 → 下一次 `show` 移除那張卡片，不殘留在 stack 或快取裡（Task 3 `testRemovesCardsForGonePanes`）。
4. 回答是 200 字、沒有空白的一長串（網址、路徑）→ 仍最多 3 行，卡片不被撐高（Task 2 `testAnswerWithoutSpacesStaysWithinThreeLines`）。
5. 切換 Workspace → 只剩新 Workspace 的卡片，不夾雜上一個 Workspace 的（Task 3 `testSwitchingWorkspaceReplacesCards`）。

---

### Task 1: `AgentPaneSummary` 與窗格摘要規則

**Files:**
- Create: `Workspace/AgentPaneSummary.swift`
- Modify: `UI/AgentSectionView.swift`（`lastActionText`、`elapsed`、`recentActionInterval`、`AgentActivity.lastActionDate` 搬走後改呼叫新位置）
- Test: `Tests/SplexTests/AgentPaneSummaryTests.swift`；`Tests/SplexTests/AgentSectionViewTests.swift` 的 `testLastActionText` 搬到新測試檔

**Interfaces:**
- Consumes: `WorkspaceManager.liveSession(_:)`、`status(of:in:)`、`attention(for:)`、`agentWaiting(for:)`、`AgentMonitor.monitoredAgents`、`CodingAgent.headerTitle(from:)`。
- Produces:
  ```swift
  struct AgentPaneSummary: Equatable {
      enum Detail: Equatable {
          case notice(String)       // labelColor
          case lastAction(String)   // secondaryLabelColor
      }
      let sessionID: SessionID
      let tabNumber: Int
      let title: String             // 已拿掉 AI CLI 的狀態符號
      let codingAgent: CodingAgent
      let status: SessionStatus
      let notice: String?           // spec 4.3 第 1、2 項
      let activity: AgentActivity?
      let isActive: Bool
      func detail(now: Date) -> Detail?   // spec 4.3；nil 時第二行只有「Tab N」
      static let recentActionInterval: TimeInterval = 3
      static func lastActionText(since: Date, now: Date, isIdle: Bool) -> String
      static func elapsed(from: Date, to: Date) -> String
  }
  extension AgentActivity { var lastActionDate: Date? }   // 從 AgentSectionView.swift 搬來，行為不變
  extension WorkspaceManager {
      func agentPaneSummaries(in workspaceID: WorkspaceID,
                              activity: (SessionID) -> AgentActivity?) -> [AgentPaneSummary]
  }
  ```

- [ ] **Step 1: 寫失敗的測試**（`AgentPaneSummaryTests`，用 `FakeTerminalEngine` 建 Workspace，`session.codingAgent`、`session.title` 直接設定，比照 `AgentSectionViewTests.makeInspector`）

  - `testListsOnlyAgentPanesInTabOrder`：Tab 1 = Claude 窗格＋分割出的 shell 窗格，Tab 2 = Codex。斷言 `map(\.tabNumber) == [1, 2]`、`map(\.codingAgent) == [.claude, .codex]`。
  - `testIsActiveFollowsSelectedTabAndActivePane`：Tab 1 兩個 Claude 窗格、選取 Tab 2 時兩者都是 false；選回 Tab 1 並 `setActivePane` 第二個 → 只有第二個是 true。
  - `testTitleDropsAgentStatusGlyph`：`session.title = "◐ App 內 supervisor 測試"` → `title == "App 內 supervisor 測試"`。
  - `testStatusMatchesWorkspaceManager`：`raiseAgentAlert(.answered("好了", at: now), for:)` 後 `status == .waiting` 且等於 `manager.status(of:in:)`。
  - `testNoticeText`：回答完成 → `"回答完成"`；`setAgentWaiting(AgentWaiting(text: "等你授權", since: now), for:)` → `"在等你：等你授權"`；子代理失敗提示（`.failed(agentID: "a", name: "建置", reason: nil)`）→ `"子代理失敗：建置"`；提示與 waiting 同時存在 → 提示優先；都沒有 → nil。
  - `testDetail`：有 notice → `.notice(notice)`；沒有 notice、activity 閒置 30 秒 → `.lastAction("閒置 30 秒")`；activity 為 nil → nil。
  - `testLastActionText`：原 `AgentSectionViewTests.testLastActionText` 的四個斷言，改呼叫 `AgentPaneSummary.lastActionText`。

- [ ] **Step 2: 執行，確認失敗**

  Run: `$TEST -only-testing:SplexTests/AgentPaneSummaryTests`
  Expected: 編譯失敗，`AgentPaneSummary` 未定義。

- [ ] **Step 3: 實作 `Workspace/AgentPaneSummary.swift`**

  依 Tab 順序、`tab.layout.paneIDs` 順序走訪；`codingAgent` 不在 `AgentMonitor.monitoredAgents` 或 `liveSession` 為 nil 的窗格略過。標題沿用現在 `InspectorViewController.paneTitle(of:in:)` 的來源順序（`live.title` → `lastTitle` → `"終端機"`）再 `headerTitle(from:)`。`isActive` = 該 Tab 是 `selectedTab` 且 `pane == tab.activePaneID`。notice：`attention(for:)` 的 reason 是 `.agent(.answered)` 時寫 `"回答完成"`，其他寫 `reason.summary`；沒有提示時看 `agentWaiting(for:)` 寫 `AgentAlert.waiting(text).summary`。`detail(now:)` 的 lastAction 用 `activity.lastActionDate` 與 `activity.isIdle`。把 `AgentSectionView.swift` 裡三個靜態成員與 `lastActionDate` 刪掉，呼叫處改成 `AgentPaneSummary.*`。

- [ ] **Step 4: 執行，確認通過**

  Run: `$TEST -only-testing:SplexTests/AgentPaneSummaryTests -only-testing:SplexTests/AgentSectionViewTests`
  Expected: 全部 PASS。

- [ ] **Step 5: Commit**

  ```bash
  git add Workspace/AgentPaneSummary.swift UI/AgentSectionView.swift Tests/SplexTests/AgentPaneSummaryTests.swift Tests/SplexTests/AgentSectionViewTests.swift
  git commit  # Feat(Workspace): Summarize each agent pane for the Inspector
  ```

---

### Task 2: `AgentPaneCardView`（一窗格一卡片）

**Files:**
- Rename + rewrite: `UI/AgentSectionView.swift` → `UI/AgentPaneCardView.swift`
- Rename + rewrite: `Tests/SplexTests/AgentSectionViewTests.swift` → `Tests/SplexTests/AgentPaneCardViewTests.swift`
- Modify: `UI/InspectorViewController.swift:33,90,138,177-199`（暫時：原位置改放作用中窗格的那張卡片，Task 3 換掉）
- Modify: `UI/StatusLegendWindowController.swift:22,57-62`、`Tests/SplexTests/StatusLegendTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `AgentPaneSummary`、`detail(now:)`、`AgentPaneSummary.elapsed`。
- Produces:
  ```swift
  @MainActor final class AgentPaneCardView: NSView {
      var isCompact: Bool                     // 傳給 InspectorGroupView、狀態欄位、子代理樹
      var onActivate: (() -> Void)?           // 點擊與 accessibilityPerformPress
      private(set) var summary: AgentPaneSummary?
      func show(_ summary: AgentPaneSummary, now: Date)
  }
  ```
  子 View identifier（測試用）：狀態欄位 `mainConversationStatus`（沿用）、標題 `agentPaneTitle`、第二行 `agentPaneDetail`、回答 `agentPaneAnswer`、子代理列 `subagentRow`（沿用）。

- [ ] **Step 1: 改寫測試檔**（`git mv` 後改寫；共用的 `texts`／`visibleTexts`／`descendants`／`running` 輔助函式保留）

  保留並改成用 `AgentPaneCardView.show(summary, now:)`：`testSubagentRowAccessibilityLabel`、`testCodexPaneCardUsesCodexWording`（只剩「讀不到 Codex 的狀態。」與 Claude 對照）。刪掉：`testCardEmptyStates` 裡 `.notAgent` 的部分、`testSubagentTreeShowsRunningFirstAndLimitsFinished`、所有 `testInspector*`、`testCompactInspector*`、`testActivePaneCard*`（Task 3 改寫在 Inspector 測試）。新增：

  - `testCardShowsTitleStatusDetailAndAnswer`：summary（Tab 2、標題「介面大小」、`.idle`、activity 閒置 30 秒、`lastAnswer: "已把寬度改成 320"`）→ 可見文字含 `介面大小`、`IDLE`、`Tab 2 · 閒置 30 秒`、`已把寬度改成 320`；沒有 `作用中窗格` 字樣。
  - `testStatusComesFromSummaryNotActivity`：`status: .waiting`、activity `.idle` → 狀態欄位 `token == "WAIT"`、`isShowingPlate`。
  - `testActiveTitleIsEmphasizedWithoutBackground`：`isActive: true` → `agentPaneTitle` 的 font == `Typography.textEmphasized`；false → `Typography.text`；兩種情況下 `AgentPaneCardView` 自己的 `layer?.backgroundColor` 都是 nil，且 `isActive` 切換前後 `InspectorGroupView` 卡片的底色相同（作用中不加底色）。測試不引用 `InspectorGroup.selectedRowBackground`（Task 3 會刪掉）。
  - `testNoticeDetailUsesLabelColor`：notice `"回答完成"` → `agentPaneDetail` 文字 `Tab 1 · 回答完成`、`textColor == .labelColor`；lastAction → `.secondaryLabelColor`；detail 為 nil → 文字 `Tab 1`。
  - `testAnswerIsLimitedToThreeLinesWithTooltip`：`agentPaneAnswer.maximumNumberOfLines == 3`、`toolTip == lastAnswer`；`lastAnswer` 為 nil → 隱藏。
  - `testAnswerWithoutSpacesStaysWithinThreeLines`：`lastAnswer` 為 200 個 `a`，卡片寬 296 排版後 `agentPaneAnswer.frame.height <= ceil(font.boundingRectForFont.height) * 3 + 1`。
  - `testNoActivityShowsUnreadableNote`：activity nil → 可見文字含 `讀不到 Claude Code 的狀態。`，沒有 `agentPaneAnswer`、沒有子代理段。
  - `testSubagentsListOnlyRunningAndFailed`：RUN×1、DONE×2、STOP×1、FAIL×2（lastActivityAt 不同）→ 子代理列 token 依序 `["RUN", "FAIL", "FAIL"]`，失敗的新的在前；計數 `1 執行中/6`；沒有 `另有` 字樣。
  - `testSubagentSectionHiddenWithoutRunningOrFailed`：只有 DONE／STOP → 可見文字沒有 `子代理`，沒有可見的 `TreeBranchView`。
  - `testCardIsAccessibilityButton`：`accessibilityRole() == .button`、label == `"Claude Code，介面大小，Tab 2，\(SessionStatus.idle.spokenName)，閒置 30 秒，已把寬度改成 320"`（各段用 `，` 連接，nil 略過；第二行只念 detail，不重複「Tab 2」）；`isAccessibilitySelected() == isActive`；`accessibilityPerformPress()` 呼叫 `onActivate`。
  - `testCompactCardUsesGlyphsAndHidesElapsed`：`isCompact = true` → 所有可見 `StatusBadge.style == .glyph`，子代理列沒有可見的經過時間文字。

  `StatusLegendTests.testLegendDrawsEveryIndicator`：`completed`、`stopped` 兩行改成 `XCTAssertFalse`，並斷言可見文字不含 `主對話與子代理`。

- [ ] **Step 2: 執行，確認失敗**

  Run: `$TEST -only-testing:SplexTests/AgentPaneCardViewTests -only-testing:SplexTests/StatusLegendTests`
  Expected: 編譯失敗，`AgentPaneCardView` 未定義。

- [ ] **Step 3: 實作 `AgentPaneCardView`**

  卡片＝沒有標題的 `InspectorGroupView(content: body)`，body 由上而下：標題列（`MainConversationHeaderView` 改吃 summary：`badge.status = summary.status`、標題字重依 `isActive`、第二行改成 `Tab N` / `Tab N · detail`）、回答 label（`wrappingLabelWithString`、`Typography.text`、`labelColor`、`maximumNumberOfLines = 3`、`lineBreakMode = .byTruncatingTail`，用 `alignSecondLine` 對齊標題）、讀不到狀態的說明、`SubagentTreeView`。`SubagentTreeView.show` 只取 `running` 與 `failed`（失敗依 `lastActivityAt` 由新到舊），兩者都沒有時 `isHidden = true`；計數仍用全部子代理。刪除 `Content`、`PaneContext`、`maximumFinishedSubagents`、`TreeNoteRowView`、`AgentActivity.conversationIndicator`。卡片 `mouseDown` 與 `accessibilityPerformPress` 呼叫 `onActivate`；外觀改變時用最後一次的 summary 重畫（沿用 `lastShown` 做法）。

  `InspectorViewController`：`agentSection` 改成 `AgentPaneCardView`；`refreshAgents()` 取 `manager.agentPaneSummaries(in:activity: agentActivity).first(where: \.isActive)`，有就 `show`、沒有就隱藏；刪除 `paneTitle` 以外已無人用的 `PaneContext` 程式。`StatusLegendWindowController` 拿掉「主對話與子代理（Inspector）」段與 `subagentRows()`。

- [ ] **Step 4: 執行，確認通過**

  Run: `$TEST -only-testing:SplexTests/AgentPaneCardViewTests -only-testing:SplexTests/AgentPaneSummaryTests -only-testing:SplexTests/StatusLegendTests -only-testing:SplexTests/StatusConsistencyTests`
  Expected: 全部 PASS（`StatusConsistencyTests` 此時仍用名冊，應不受影響）。

- [ ] **Step 5: Commit**

  ```bash
  git add UI/AgentPaneCardView.swift UI/AgentSectionView.swift UI/InspectorViewController.swift UI/StatusLegendWindowController.swift Tests/SplexTests/AgentPaneCardViewTests.swift Tests/SplexTests/AgentSectionViewTests.swift Tests/SplexTests/StatusLegendTests.swift
  git commit  # Feat(Views): Draw one Inspector card per agent pane
  ```

---

### Task 3: `AgentWorkbenchView` 與 Inspector 改版

**Files:**
- Create: `UI/AgentWorkbenchView.swift`
- Rewrite: `UI/InspectorViewController.swift`（只剩 workbench）
- Modify: `UI/DesignTokens.swift:86-88`（刪 `selectedRowBackground`、`selectedRowCornerRadius`）
- Test: `Tests/SplexTests/AgentWorkbenchViewTests.swift`、`Tests/SplexTests/InspectorViewControllerTests.swift`（新）、`Tests/SplexTests/StatusConsistencyTests.swift:236,269-276`、`Tests/SplexTests/AgentPaneCardViewTests.swift`（若 Task 2 的背景斷言引用了被刪的 token）
- Docs: `DESIGN.md`、`PRODUCT.md:31`、`Docs/WORKSPACE_ARCHITECTURE.md:55,57`、`Docs/KNOWN_ISSUES.md:42`（spec 第 6 節逐項）

**Interfaces:**
- Consumes: Task 1 `agentPaneSummaries(in:activity:)`；Task 2 `AgentPaneCardView`。
- Produces:
  ```swift
  @MainActor final class AgentWorkbenchView: NSView {
      var isCompact: Bool
      var onReveal: ((SessionID) -> Void)?
      private(set) var cards: [AgentPaneCardView]   // 顯示順序
      func show(_ summaries: [AgentPaneSummary], now: Date)
  }
  ```
  `InspectorViewController` 對外不變：`init(manager:agentActivity:)`、`onRevealSession`、`reload()`、`refreshAgents()`、`preferredWidth`。數量 label identifier `agentPaneCount`。

- [ ] **Step 1: 寫失敗的測試**

  `AgentWorkbenchViewTests`（直接餵 `[AgentPaneSummary]`）：
  - `testHeaderShowsTitleAndCount`：兩筆 → 可見文字含 `AI 窗格`，`agentPaneCount` 為 `2`。
  - `testEmptyState`：空陣列 → 可見文字含空狀態句、`agentPaneCount` 隱藏、`cards.isEmpty`。
  - `testRefreshReusesCardViews`：同一組 sessionID 再 `show` 一次（activity 不同）→ `cards` 每個元素 `===` 前一次的。
  - `testRemovesCardsForGonePanes`：三筆 → 兩筆，`cards.count == 2`，被移除的卡片 `superview == nil`。
  - `testSameTitlesKeepSeparateCards`：兩筆標題都是 `Claude Code`、sessionID 不同 → 兩張卡片；對第二張 `accessibilityPerformPress()` → `onReveal` 收到第二個 sessionID。
  - `testScrollsActiveCardIntoViewWhenActiveChanges`：10 筆、高度 300，第 10 筆設為 active → 排版後 `scroll.documentVisibleRect` 與第 10 張卡片在 documentView 中的 frame 相交。
  - `testRefreshKeepsScrollPositionWhenActiveUnchanged`：同上場景，active 是第 1 筆；手動捲到底（`scroll(to:)`）後用相同 active 再 `show` → `documentVisibleRect.origin.y` 不變。
  - `testCompactPropagatesToCards`：`isCompact = true` → 每張卡片 `isCompact == true`。

  `InspectorViewControllerTests`（真 `WorkspaceManager` + `FakeTerminalEngine`，`agentActivity` 傳閉包）：
  - `testInspectorShowsOnlyAgentPaneCards`：Claude（標題 `◐ App 內 supervisor 測試`）＋ shell → 一張卡片；可見文字不含 `TERMINALS`、`Branch`、`Project`、`◐`。
  - `testHiddenWithoutWorkspace`：沒有 Workspace → workbench `isHidden`。
  - `testSwitchingWorkspaceReplacesCards`：A 有 Claude、B 有 Codex，`selectWorkspace(B)` 後 `reload()` → 只有 Codex 卡片。
  - `testClickingCardRevealsSession`：設 `onRevealSession` 收集參數，對卡片 `accessibilityPerformPress()` → 收到該 sessionID；不設 `onRevealSession` 時改由 `manager.revealSession` 切到該窗格（`activePaneID` 變成它）。
  - `testCompactInspectorShowsGlyphBadgesWithoutElapsedTime`：沿用舊測試的內容（寬 200 → 全 `.glyph`、沒有經過時間；寬 320 → 全 `.full`）。
  - `testCardsScrollWithinInspector`：12 個 Claude 窗格（`newTab` 12 次），高 500 → workbench frame 在 Inspector bounds 內，捲動 View 的 documentView 高度大於可見高度。

  `StatusConsistencyTests`：`rosterBadge(tabNumber:in:)` 改名 `agentCardBadge(tabNumber:in:)`，找 `summary?.tabNumber == tabNumber` 的 `AgentPaneCardView`，回傳 identifier 為 `mainConversationStatus` 的 `StatusBadge`；斷言訊息改 `"Inspector 卡片"`。

- [ ] **Step 2: 執行，確認失敗**

  Run: `$TEST -only-testing:SplexTests/AgentWorkbenchViewTests -only-testing:SplexTests/InspectorViewControllerTests -only-testing:SplexTests/StatusConsistencyTests`
  Expected: 編譯失敗，`AgentWorkbenchView` 未定義。

- [ ] **Step 3: 實作 `AgentWorkbenchView`**

  標題列：`Typography.sectionHeaderText("AI 窗格")` ＋ 右側 `Typography.dataLabel()`；左右縮排 `InspectorGroup.padding`（精簡 `compactPadding`），與卡片內文字對齊。卡片放進垂直 `NSStackView`（spacing `Spacing.gutter`）再包 `VerticalScrollView` 並 `prefersContentHeight()`。以 `[SessionID: AgentPaneCardView]` 保留卡片：sessionID 順序與上次相同時只呼叫各卡片 `show`；不同時依新順序重排 arrangedSubviews，新的才建立、消失的移除並從字典刪掉。記住上一次 active 的 sessionID，改變時在下一次排版後對該卡片 `scrollToVisible(bounds)`。

- [ ] **Step 4: 改寫 `InspectorViewController`**

  `loadView` 的 stack 只放 workbench（四周 `Spacing.gutter`，上緣貼 safe area，下緣 `lessThanOrEqualTo` Inspector 下緣）；`reload()` 與 `refreshAgents()` 都呼叫同一個私有 `showAgentPanes()`：沒有選取 Workspace 時 workbench 隱藏，否則 `workbench.show(manager.agentPaneSummaries(in:activity: agentActivity), now: Date())`。`workbench.onReveal`：有 `onRevealSession` 就交給它，否則 `manager.revealSession(_:)`。刪除 Workspace 卡片、`GitBranchCache`、`keyValueRow`、`locationRow`、`keyWidthConstraints`、`RosterEntry`、`RosterRowView`、`setRoster`、`rosterMaximumShare`、`terminalCount`、`paneTitle`。刪 `DesignTokens` 兩個 selectedRow token。

- [ ] **Step 5: 執行，確認通過**

  Run: `$TEST -only-testing:SplexTests/AgentWorkbenchViewTests -only-testing:SplexTests/InspectorViewControllerTests -only-testing:SplexTests/StatusConsistencyTests -only-testing:SplexTests/AgentPaneCardViewTests -only-testing:SplexTests/InspectorGroupViewTests`
  Expected: 全部 PASS。

- [ ] **Step 6: 更新文件**

  依 spec 第 6 節改 `DESIGN.md`（「Inspector Roster」改寫成「Inspector AI 工作台」，含 4.1–4.8 的版面規則；Layout 的 Inspector 段、分組卡片段拿掉作用中列灰底、Agent 狀態拿掉 Inspector 的 DONE／STOP、Typography 拿掉 Inspector 的 Workspace 名稱、One Count Rule 拿掉 Inspector）、`PRODUCT.md`、`Docs/WORKSPACE_ARCHITECTURE.md`、`Docs/KNOWN_ISSUES.md`。完成後 `grep -n "名冊\|TERMINALS\|Roster" DESIGN.md PRODUCT.md Docs/*.md` 只剩與 Sidebar 有關或歷史紀錄的行。

- [ ] **Step 7: Commit**

  ```bash
  git add UI/AgentWorkbenchView.swift UI/InspectorViewController.swift UI/DesignTokens.swift Tests/SplexTests/AgentWorkbenchViewTests.swift Tests/SplexTests/InspectorViewControllerTests.swift Tests/SplexTests/StatusConsistencyTests.swift Tests/SplexTests/AgentPaneCardViewTests.swift DESIGN.md PRODUCT.md Docs/WORKSPACE_ARCHITECTURE.md Docs/KNOWN_ISSUES.md
  git commit  # Feat(Views): Turn the Inspector into an agent pane workbench
  ```

---

### Task 4: 全套測試與實機驗收

**Files:** 無程式改動（驗收發現問題時回到對應 task 修正，另外 commit）。

- [ ] **Step 1: 跑全套測試**

  Run: `$TEST`
  Expected: 除 Global Constraints 列出的偶發失敗外全部 PASS；偶發失敗照實列出名稱並重跑 2 次。

- [ ] **Step 2: Debug 版實機檢查**（`Scripts/dev.sh` 啟動；沒有螢幕錄製權限時用離屏截圖，做法見記憶「Splex UI 驗證與卡死診斷」）

  依 spec 7.2 逐項：兩個 Tab 的 Claude＋一個 shell（＋Codex 若有）的卡片數、順序、作用中粗體；回答完成時 Sidebar 與卡片同時 WAIT、第二行 `回答完成`；派子代理時出現 RUN、完成後消失但計數保留；拖窄到 260pt 以下；淺色／深色截圖；點卡片跳到其他 Tab；點窗格標題列「子代理 N」時捲到該卡片。

- [ ] **Step 3: 回報使用者實機驗收**

  列出自動測試結果、截圖路徑與尚未驗證的項目，請使用者在 Debug 版親自確認；使用者確認前不 push。
