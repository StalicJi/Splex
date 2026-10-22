# 終端機 scrollback 搜尋 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在每個終端機窗格右上角提供搜尋列，由 libghostty 比對與反白 scrollback，⌘F／⌘G／⌘⇧G／⌘E 操作，「Git 歷史」改用 ⌘⌥G。

**Architecture:** Terminal 層新增純值的 `TerminalSearchState` 與每個 session 一個的 `TerminalSearchController`（延遲送出、尋找剪貼簿、組 binding action 字串都封裝在內）。`GhosttyTerminalSession.view` 改成新的 `GhosttyTerminalContainerView`，裡面是 surface 與 `TerminalSearchBar` 兩個兄弟 View（surface 是 layer-hosting view，不能有子 View）；四個搜尋指令放在容器上，經 responder chain 從 surface 或搜尋框都收得到。`TerminalSession` 新增有預設值的 `focusView`，給焦點時用它。

**Tech Stack:** Swift、AppKit、libghostty（GhosttyKit）、XCTest。

**Spec:** `Docs/specs/2026-10-22-terminal-search-design.md`（以下簡稱 spec，章節編號沿用）。

## Global Constraints

- 分支：開始前詢問使用者要在哪個分支做，不自動開分支。
- 工作目錄有與本計畫無關、尚未 commit 的 `UI/ReviewCommentEditor.swift`、`Tests/SplexTests/CommandReturnButtonTests.swift`（⌘↩ 修正）：每個 commit 只 `git add` 該 task 列出的檔案，不碰這兩個檔。
- 新檔案放進 `Terminal/`、`Terminal/Ghostty/`、`UI/`、`Tests/SplexTests/` 即可，專案用 file system synchronized groups，不改 `project.pbxproj`。
- 程式註解與文件用繁體中文；簡單函式不寫註解。
- binding action 字串（逐字）：`start_search`、`search:<字>`、`navigate_search:next`、`navigate_search:previous`、`end_search`、`search_selection`。
- 數值：搜尋列寬度 280pt；內距 `Spacing.gutter`；1–2 個字延遲 0.3 秒，空字串或 3 個字以上立刻送；字數用 `String.count`。
- UI 文字（逐字）：
  - 輸入框 placeholder `搜尋`；計數 `無結果`、`-/N`、`N/M`。
  - 按鈕 tooltip：↑ `往上找（⌘G）`、↓ `往下找（⇧⌘G）`、✕ `結束搜尋（Esc）`；accessibility label：`往上找`、`往下找`、`結束搜尋`。SF Symbol：`chevron.up`、`chevron.down`、`xmark`。
  - 選單：子選單 `尋找`；項目 `尋找…`（⌘F）、`尋找下一個`（⌘G）、`尋找上一個`（⌘⇧G）、`使用所選範圍尋找`（⌘E）。
  - 工具列 tooltip `Git 歷史（⌥⌘G）`。
- 測試指令（`$TEST`）：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' -test-timeouts-enabled YES -maximum-test-execution-time-allowance 120 test`，單一類別加 `-only-testing:SplexTests/<類別>`。已知與本計畫無關的偶發失敗：`GitHistoryViewTests.testLogColumnCollapsesAndRestores`、`GhosttyColorSchemeTests.testConditionalThemeFollowsSplexAppearance`；出現時照實列出名稱。
- 測試不碰使用者的系統剪貼簿與尋找剪貼簿：單元測試用 `NSPasteboard(name: .init("SplexTests.find.\(UUID().uuidString)"))`，tearDown 呼叫 `releaseGlobally()`；經過真的 session（預設用 `.find`）的整合測試，開頭存下 `NSPasteboard.find` 的字串、`defer` 還原，比照既有的 `restoreClipboard`。
- 實機驗收只用 Debug 版（`Scripts/dev.sh`），不碰 `~/Applications/Splex.app` 穩定版與它的資料。
- commit 格式：`Type(Scope): Subject`，空一行後是編號英文句子，最後一行 `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`。

## Review Focus

1. 打了 1–2 個字、300ms 內就按 ↩ → 先送出延遲中的搜尋再導覽，不能變成「沒有搜尋可導覽」而毫無反應（Task 1 `testNextFlushesPendingNeedle`）。
2. 搜尋列已開、焦點在終端機時再按 ⌘F → 焦點回到輸入框並全選，搜尋字不變、不重送搜尋（Task 1 `testBeginWhileSearchingKeepsNeedleAndRefocuses`）。
3. 尋找剪貼簿是空的（或沒有字串）時按 ⌘F → 搜尋列出現、輸入框空白，不送出 `search:`（Task 1 `testBeginWithEmptyPasteboardSendsNothing`）。
4. 打字中 controller 回推狀態給搜尋列 → 不能把輸入框的字改寫成正規化後的版本（游標跳動、貼上的換行在打字時被換掉）（Task 3 `testUpdateDoesNotRewriteFieldWithSameNeedle`）。
5. 搜尋列開著時切換淺色／深色 → 背景與外框顏色跟著更新（layer 的 CGColor 不會自己更新）（Task 3 `testColorsFollowAppearanceChange`）。

---

### Task 1: 搜尋狀態與 controller

**Files:**
- Create: `Terminal/TerminalSearch.swift`（`TerminalSearchState`、`TerminalSearchPresenting`、`TerminalSearchScheduling`、`MainQueueSearchScheduler`、`TerminalSearchController` 一起變動，放同一檔）
- Test: `Tests/SplexTests/TerminalSearchStateTests.swift`、`Tests/SplexTests/TerminalSearchControllerTests.swift`

**Interfaces:**
- Consumes: 無
- Produces:
  ```swift
  struct TerminalSearchState: Equatable {
      var needle: String
      var total: Int?      // nil：還沒算完（C 介面的 -1）
      var selected: Int?   // nil：沒有選到；0 是最新（最下面）一筆
      init(needle: String, total: Int? = nil, selected: Int? = nil)
      var counterText: String   // spec 3.2：""、"無結果"、"-/N"、"(selected+1)/total"
      var canGoOlder: Bool      // ↑、navigate_search:next
      var canGoNewer: Bool      // ↓、navigate_search:previous
      static func normalizedNeedle(_ raw: String) -> String   // \n、\r → 空白
      static func sendDelay(for needle: String) -> TimeInterval  // 0 或 0.3
  }
  @MainActor protocol TerminalSearchPresenting: AnyObject {
      func showSearch(_ state: TerminalSearchState)   // 顯示或更新
      func focusSearchField()                          // 輸入框取得焦點並全選
      func hideSearch()
  }
  @MainActor protocol TerminalSearchScheduling {
      /// 回傳的 closure 取消這次排程。
      func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void
  }
  struct MainQueueSearchScheduler: TerminalSearchScheduling  // DispatchWorkItem + DispatchQueue.main.asyncAfter
  @MainActor final class TerminalSearchController {
      weak var presenter: TerminalSearchPresenting?
      private(set) var state: TerminalSearchState?   // nil：沒在搜尋
      init(perform: @escaping (String) -> Void, pasteboard: NSPasteboard = .find,
           scheduler: TerminalSearchScheduling = MainQueueSearchScheduler())
      // libghostty 回呼
      func begin(needle: String?)
      func end()
      func update(total: Int)       // 負數視為 nil
      func update(selected: Int)    // 負數視為 nil
      // 使用者操作
      func needleDidChange(_ raw: String)
      func next()
      func previous()
      func requestEnd()             // 送 end_search；實際隱藏等 END_SEARCH 回呼的 end()
      func refreshFromPasteboard()
      // 生命週期
      func stop()                   // session 關閉：取消延遲，之後所有呼叫都忽略
  }
  ```

行為規則（spec 3.1、3.2、3.6、6）：
- `begin` 在沒搜尋時：參數非空就用它並寫回剪貼簿，否則讀剪貼簿字串（沒有就空字串）；正規化後建立 state；搜尋字非空就**立刻**送 `search:<字>`（不套延遲）；接著 `showSearch`、`focusSearchField`。已在搜尋時：參數非空才換字、寫剪貼簿、立刻送；一律 `showSearch`、`focusSearchField`。
- `needleDidChange`：正規化後與 `state.needle` 相同就不做事；否則更新 state、取消前一次排程，依 `sendDelay` 立刻或延遲「送 `search:<字>` 並寫剪貼簿」，然後 `showSearch`。
- `next`／`previous`：有延遲中的搜尋就先立刻送出，再送導覽字串。
- `end`：取消排程、`state = nil`、`hideSearch`。`update(total:)`／`update(selected:)` 在 `state == nil` 時忽略，否則更新並 `showSearch`。
- `refreshFromPasteboard`：搜尋中且剪貼簿字串正規化後與 `needle` 不同，才換字、立刻送（不寫回剪貼簿）、`showSearch`。
- `stop` 之後 `begin` 等所有方法都不做事。

- [ ] **Step 1: 寫失敗的測試**

```swift
// TerminalSearchStateTests
func testCounterAndNavigationFollowSpecTable() {
    // (total, selected) → (counterText, canGoOlder, canGoNewer)
    // (nil, nil) → ("", true, true)
    // (0, nil)   → ("無結果", false, false)
    // (12, nil)  → ("-/12", true, true)
    // (12, 11)   → ("12/12", false, true)
    // (12, 0)    → ("1/12", true, false)
    // (12, 4)    → ("5/12", true, true)
    // (1, 0)     → ("1/1", false, false)
}
func testSendDelayByCharacterCount() {
    // "" → 0；"a" → 0.3；"錯誤" → 0.3；"abc" → 0；"錯誤訊" → 0
}
func testNormalizedNeedleReplacesLineBreaks() {
    // normalizedNeedle("a\nb\r") == "a b "；normalizedNeedle(" x:y ") == " x:y "（不修剪、冒號保留）
}

// TerminalSearchControllerTests（perform 記錄器 actions: [String]、獨立 pasteboard、ManualScheduler：記下 (delay, work, isCancelled)，fireAll() 執行未取消的；FakePresenter 記錄 shown/focusCount/hideCount）
func testBeginWithNeedleWritesPasteboardAndSearches() {
    // begin(needle: "x") → actions ["search:x"]、pasteboard 字串 "x"、presenter shown.last?.needle == "x"、focusCount 1
}
func testBeginWithoutNeedleReadsPasteboard() {
    // pasteboard 預放 "err" → begin(needle: nil) → state.needle "err"、actions ["search:err"]
}
func testBeginWithEmptyPasteboardSendsNothing() {
    // pasteboard 清空 → begin(needle: nil) → state.needle ""、actions []、presenter 有 show 與 focus
}
func testBeginWhileSearchingKeepsNeedleAndRefocuses() {
    // begin("abc") 後 actions 清空；begin(nil) → actions []、needle 仍 "abc"、focusCount 2
    // begin("xyz") → actions ["search:xyz"]、pasteboard "xyz"
}
func testShortNeedleIsDelayedAndOnlyLastIsSent() {
    // begin(nil)（空）→ needleDidChange("a")、needleDidChange("ab") → actions []、第一個排程已取消
    // fireAll() → actions ["search:ab"]、pasteboard "ab"
}
func testLongOrEmptyNeedleIsSentImmediately() {
    // needleDidChange("abc") → ["search:abc"]；needleDidChange("") → 再加 "search:"
}
func testSameNormalizedNeedleIsNotResent() {
    // needleDidChange("a b") 後 needleDidChange("a\nb") → 不再送出、不再排程
}
func testNextAndPreviousSendNavigation() {
    // begin("abc") 後 next() → "navigate_search:next"；previous() → "navigate_search:previous"
}
func testNextFlushesPendingNeedle() {
    // begin(nil)、needleDidChange("ab")（延遲中）、next() → actions ["search:ab", "navigate_search:next"]，排程已取消
}
func testRequestEndSendsEndSearchWithoutHiding() {
    // requestEnd() → actions 最後 "end_search"、state 仍非 nil、hideCount 0
}
func testEndHidesAndIgnoresLateCallbacks() {
    // update(total: 3)、update(selected: 0) → shown.last 的 counterText "1/3"
    // end() → state nil、hideCount 1；update(total: 5) → state 仍 nil、shown 數量不變
    // update(total: -1) 於搜尋中 → state.total == nil
}
func testStopCancelsPendingAndIgnoresEverything() {
    // needleDidChange("ab")（延遲中）→ stop() → fireAll() 後 actions 沒有 "search:ab"
    // stop 後 begin(needle: "x") → actions 不變、state nil
}
func testRefreshFromPasteboardReplacesOnlyWhenDifferent() {
    // begin("abc")、actions 清空；pasteboard 改 "def" → refresh → actions ["search:def"]、needle "def"
    // 再 refresh → actions 不變；沒搜尋時 refresh → 不做事
}
```

- [ ] **Step 2: 跑測試確認失敗** Run: `$TEST -only-testing:SplexTests/TerminalSearchStateTests -only-testing:SplexTests/TerminalSearchControllerTests`。Expected：編譯失敗，找不到 `TerminalSearchState`。
- [ ] **Step 3: 實作 `Terminal/TerminalSearch.swift`**（規則見上；`state.total`／`selected` 由 controller 從 `Int` 轉成 `Int?`）。
- [ ] **Step 4: 跑測試確認通過** Expected：16 個測試通過。
- [ ] **Step 5: Commit** `Feat(Function): Track terminal search state and drive libghostty search actions`

---

### Task 2: surface 外包一層容器，焦點改用 `focusView`

**Files:**
- Create: `Terminal/Ghostty/GhosttyTerminalContainerView.swift`
- Modify: `Terminal/TerminalSession.swift`（protocol 與 extension）、`Terminal/Ghostty/GhosttyTerminalSession.swift:18-35,51`、`UI/TerminalAreaView.swift:110-114`、`UI/WorkspaceContentViewController.swift:254-262`
- Modify（測試）：`Tests/SplexTests/FakeTerminalEngine.swift`、`Tests/SplexTests/GhosttyTerminalIntegrationTests.swift:62,135,201-203,227-228`
- Test: `Tests/SplexTests/MainWindowLayoutTests.swift`、`Tests/SplexTests/GhosttyTerminalIntegrationTests.swift`

**Interfaces:**
- Consumes: 無
- Produces:
  ```swift
  protocol TerminalSession { var focusView: NSView { get } }   // 新增的 requirement
  extension TerminalSession { var focusView: NSView { view } }
  @MainActor final class GhosttyTerminalContainerView: NSView {
      let surfaceView: GhosttySurfaceView
      init(surfaceView: GhosttySurfaceView)   // Task 4 會改成 init(surfaceView:search:)
  }
  // GhosttyTerminalSession：view → 容器、focusView → surfaceView
  // TerminalAreaView
  var activeTerminalFocusView: NSView?   // 作用中 session 的 focusView
  // FakeTerminalEngine
  var makeView: () -> NSView = { NSView() }   // 交給新建的 FakeTerminalSession 當 view
  ```

容器規則（spec 5.1）：layer-backed（`wantsLayer = true`）、`isFlipped` 為 `false`、`acceptsFirstResponder` 為 `false`；surface 的 frame 等於 bounds，autoresizing `[.width, .height]`。`focusActiveTerminal`：已有焦點的判斷改成 `(window.firstResponder as? NSView)?.isDescendant(of: activeTerminalView) == true`，移動焦點改成 `makeFirstResponder(activeTerminalFocusView)`。

- [ ] **Step 1: 寫失敗的測試**

```swift
// MainWindowLayoutTests（content controller 用 PaneHeaderTests.contentController(of:) 同樣的 split 查找方式取得）
func testReloadKeepsFocusInsideActiveTerminal() {
    // engine.makeView = { FocusableView() }（acceptsFirstResponder true 的 NSView 子類別，測試檔內 private）
    // 建 Workspace → session = engine.createdSessions.last；在 session.view 加一個 NSTextField 並 makeFirstResponder
    // content.reload() → (window.firstResponder as? NSView)?.isDescendant(of: session.view) == true
    // 並且 firstResponder 不是 session.view 本身（修正前會被搶回 session.view → 失敗）
}
func testFocusActiveTerminalUsesFocusView() {
    // 同樣用 FocusableView；window.makeFirstResponder(nil) 後 content.focusActiveTerminal(force: true)
    // → window.firstResponder === session.focusView，且 session.focusView === session.view（預設值）
}

// GhosttyTerminalIntegrationTests
func testContainerHostsSurfaceWithoutSubviews() {
    // session.view is GhosttyTerminalContainerView；session.focusView is GhosttySurfaceView
    // focusView.superview === session.view；focusView.frame == session.view.bounds；focusView.subviews.isEmpty
    // window.setContentSize(600x300) 後 focusView.frame 仍等於 session.view.bounds
}
```

- [ ] **Step 2: 跑測試確認失敗**（分兩段，因為整個測試 target 一起編譯）：
  1. 先只寫兩個 `MainWindowLayoutTests`，並加上 `FakeTerminalEngine.makeView` 與 `TerminalSession.focusView`（含 extension 預設值），讓它們能編譯。Run: `$TEST -only-testing:SplexTests/MainWindowLayoutTests`。Expected：`testReloadKeepsFocusInsideActiveTerminal` 失敗（焦點被搶回 `session.view`）；`testFocusActiveTerminalUsesFocusView` 通過（預設值就是 `view`）。
  2. 再寫 `testContainerHostsSurfaceWithoutSubviews`。Run: `$TEST -only-testing:SplexTests/GhosttyTerminalIntegrationTests`。Expected：編譯失敗，找不到 `GhosttyTerminalContainerView`。
- [ ] **Step 3: 實作**：容器類別、session 的 `view`／`focusView`、`activeTerminalFocusView`、`focusActiveTerminal`；調整既有整合測試：第 62、135 行改成 `session.focusView as? GhosttySurfaceView`，第 228 行改成 `makeFirstResponder(session.focusView)`，第 203 行保留檢查 `session.view.layer?.masksToBounds` 並加一行檢查 `session.focusView.layer?.masksToBounds == true`。
- [ ] **Step 4: 跑測試確認通過** Run: `$TEST`（完整套件，因為 `session.view` 的意義改變）。Expected：全部通過（已知偶發失敗照實列出）。
- [ ] **Step 5: Commit** `Refactor(Views): Wrap the terminal surface in a container view with a separate focus view`

---

### Task 3: 搜尋列 View

**Files:**
- Create: `UI/TerminalSearchBar.swift`
- Test: `Tests/SplexTests/TerminalSearchBarTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `TerminalSearchController`、`TerminalSearchState`
- Produces:
  ```swift
  @MainActor final class TerminalSearchBar: NSView, NSTextFieldDelegate {
      static let preferredWidth: CGFloat = 280
      init(controller: TerminalSearchController)
      var onRequestTerminalFocus: (() -> Void)?   // Esc 且有字
      var onFieldFocus: (() -> Void)?             // 輸入框取得焦點
      let searchField: NSTextField                // 測試用
      var modifierFlags: () -> NSEvent.ModifierFlags   // 預設讀 NSApp.currentEvent；測試注入
      func update(with state: TerminalSearchState)
      func focusField()                           // makeFirstResponder(searchField) 並全選
      // 測試用唯讀：counterText、isOlderEnabled、isNewerEnabled
  }
  ```

行為（spec 3.3、3.5、5.2）：`controlTextDidChange` → `controller.needleDidChange(searchField.stringValue)`；`control(_:textView:doCommandBy:)`：`insertNewline:` 依 `modifierFlags()` 是否含 `.shift` 呼叫 `previous()`／`next()` 並回傳 true；`cancelOperation:` 有字時呼叫 `onRequestTerminalFocus`、沒字時 `controller.requestEnd()`，回傳 true；其他回傳 false。↑ → `next()`、↓ → `previous()`、✕ → `requestEnd()`。`update(with:)` 只在 `normalizedNeedle(searchField.stringValue) != state.needle` 時改寫輸入框；計數文字用 `secondaryLabelColor`、`Typography.data`。外觀：圓角 `PaneCard.cornerRadius`、背景 `windowBackgroundColor`、細外框 `separatorColor`，在 `viewDidChangeEffectiveAppearance` 重新套用 layer 顏色。輸入框用 `NSTextField` 子類別，`becomeFirstResponder` 成功時呼叫 `onFieldFocus`。

- [ ] **Step 1: 寫失敗的測試**（controller 用 Task 1 的記錄器 perform 與獨立 pasteboard，先 `begin(needle: "abc")`）

```swift
func testReturnFindsOlderAndShiftReturnFindsNewer() {
    // doCommandBy insertNewline: → 回傳 true、actions 最後 "navigate_search:next"
    // modifierFlags = { .shift } 後 → "navigate_search:previous"
}
func testEscapeWithTextReturnsFocusAndWithoutTextEnds() {
    // 有字：cancelOperation: → onRequestTerminalFocus 被呼叫、actions 沒有 "end_search"
    // stringValue = "" 後：cancelOperation: → actions 最後 "end_search"、onRequestTerminalFocus 未再呼叫
}
func testButtonsDriveController() {
    // 依 accessibility label 找按鈕 performClick：往上找 → next、往下找 → previous、結束搜尋 → end_search
}
func testCounterAndButtonsFollowState() {
    // update(with: .init(needle: "abc", total: 12, selected: 11)) → counterText "12/12"、isOlderEnabled false、isNewerEnabled true
    // total 0 → "無結果"、兩者 false
}
func testTypingForwardsNeedle() {
    // searchField.stringValue = "error"；送出 controlTextDidChange → actions 最後 "search:error"
}
func testUpdateDoesNotRewriteFieldWithSameNeedle() {
    // searchField.stringValue = "a\nb"；update(with: .init(needle: "a b")) → stringValue 仍 "a\nb"
    // update(with: .init(needle: "zzz")) → stringValue "zzz"
}
func testFieldFocusNotifies() {
    // 放進視窗，focusField() → onFieldFocus 被呼叫一次、searchField 的 currentEditor 選取範圍是全部
}
func testColorsFollowAppearanceChange() {
    // appearance = .darkAqua 後觸發 viewDidChangeEffectiveAppearance → layer.backgroundColor ==
    // 在 darkAqua 下解析的 windowBackgroundColor.cgColor；換回 .aqua 再比一次
}
```

- [ ] **Step 2: 跑測試確認失敗** Run: `$TEST -only-testing:SplexTests/TerminalSearchBarTests`。Expected：編譯失敗，找不到 `TerminalSearchBar`。
- [ ] **Step 3: 實作 `UI/TerminalSearchBar.swift`**（水平 `NSStackView`：輸入框、計數、三個按鈕；輸入框可縮，計數與按鈕 hugging/compression 設高優先，不縮；按鈕 `bezelStyle = .accessoryBarAction` 或無框圖示按鈕，與現有 PaneHeader 按鈕風格一致）。
- [ ] **Step 4: 跑測試確認通過** Expected：8 個測試通過。
- [ ] **Step 5: Commit** `Feat(Views): Add the terminal search bar view`

---

### Task 4: 容器顯示搜尋列、session 接 libghostty 的搜尋 action

**Files:**
- Modify: `Terminal/Ghostty/GhosttyTerminalContainerView.swift`、`Terminal/Ghostty/GhosttyTerminalSession.swift`（init、`handle(action:)`、`close()`）、`Terminal/Ghostty/GhosttySurfaceView.swift`（`performBindingAction` 改 internal、新增 `hasSurface`／`hasSelection`、`onApplicationDidBecomeActive`）
- Test: `Tests/SplexTests/TerminalSearchContainerTests.swift`（新）、`Tests/SplexTests/GhosttyTerminalIntegrationTests.swift`

**Interfaces:**
- Consumes: Task 1 全部、Task 2 的容器與 `focusView`、Task 3 的 `TerminalSearchBar`
- Produces:
  ```swift
  // GhosttyTerminalContainerView: TerminalSearchPresenting, NSUserInterfaceValidations
  init(surfaceView: GhosttySurfaceView, search: TerminalSearchController)   // 設 search.presenter = self
  private(set) var searchBar: TerminalSearchBar?   // 第一次 showSearch 時建立，之後隱藏／顯示重用
  @objc func startSearch(_ sender: Any?)       // surfaceView.performBindingAction("start_search")
  @objc func findNext(_ sender: Any?)          // search.next()
  @objc func findPrevious(_ sender: Any?)      // search.previous()
  @objc func searchSelection(_ sender: Any?)   // surfaceView.performBindingAction("search_selection")
  // GhosttySurfaceView
  func performBindingAction(_ action: String)   // 由 private 改 internal
  var hasSurface: Bool { get }
  var hasSelection: Bool { get }               // ghostty_surface_has_selection
  var onApplicationDidBecomeActive: (() -> Void)?   // 在既有 didBecomeActive 觀察者裡呼叫
  // GhosttyTerminalSession
  let search: TerminalSearchController          // 測試讀 search.state
  ```

規則（spec 3.4、4.1、5.1、6）：
- 版面：`layout()` 裡 surface 填滿；搜尋列寬 `max(0, min(TerminalSearchBar.preferredWidth, bounds.width - 2 * Spacing.gutter))`、高為 `fittingSize.height`，右上角對齊內距 `Spacing.gutter`（`isFlipped == false`，所以 `y = bounds.maxY - gutter - height`），加在 surface 之上。
- `showSearch`：建立或顯示搜尋列並 `update(with:)`；`focusSearchField` → `searchBar.focusField()`；`hideSearch`：焦點在搜尋列內就 `window.makeFirstResponder(surfaceView)`，再隱藏。
- 搜尋列接線：`onRequestTerminalFocus` → `makeFirstResponder(surfaceView)`；`onFieldFocus` → `surfaceView.onBecomeFirstResponder?()`。
- 選單驗證：`startSearch` → `surfaceView.hasSurface`；`findNext`／`findPrevious` → `search.state != nil`；`searchSelection` → `surfaceView.hasSelection`。
- session：`search` 的 `perform` 接 `surfaceView.performBindingAction`；`handle(action:)` 新增 `GHOSTTY_ACTION_START_SEARCH`（needle 取 `start_search.needle`，nil 指標視為 nil）→ `begin`、`END_SEARCH` → `end`、`SEARCH_TOTAL` → `update(total: Int(...total))`、`SEARCH_SELECTED` → `update(selected: Int(...selected))`，四者回傳 true；`close()` 先 `search.stop()`；`surfaceView.onApplicationDidBecomeActive = { search.refreshFromPasteboard() }`。

- [ ] **Step 1: 寫失敗的測試**

```swift
// TerminalSearchContainerTests（GhosttySurfaceView(frame:) 不 attach surface；controller 用記錄器 perform 與獨立 pasteboard）
func testShowAndHideSearchBar() {
    // controller.begin(needle: "abc") → container.searchBar 不為 nil、isHidden false、searchField 為 "abc"
    // controller.end() → searchBar.isHidden true
}
func testSearchBarStaysInsideNarrowPane() {
    // 容器 800x400：searchBar.frame.width 280、maxX 788、maxY 388
    // 容器 200x400：width 176、minX 12、maxX 188
}
func testFindItemsValidateAgainstSearchState() {
    // 沒搜尋：validate findNext／findPrevious 為 false；startSearch 為 false（沒有 surface）
    // begin 後 findNext／findPrevious 為 true；findNext(nil) → actions 最後 "navigate_search:next"
}
func testHideReturnsFocusFromBarToSurface() {
    // 放進視窗；begin → 焦點在搜尋框；end() → window.firstResponder === surfaceView
    // 焦點在視窗內另一個文字框時 end() → 焦點不動
}

// GhosttyTerminalIntegrationTests（MARK: - 搜尋；用既有 startSession，不另開 spec 7 寫的 GhosttySearchIntegrationTests：
// startSession、tearDown 都是這個類別的 private，另開類別得複製一份。存下並還原 NSPasteboard.find）
func testSearchRoundTripThroughLibghostty() {
    // run("printf 'nee%sdle-%s\\n' '' 1 '' 2 '' 3; echo other")：指令本身不含 "needle"，畫面上只有輸出的 3 筆；等 "other"
    // container.startSearch(nil) → waitUntil searchBar 顯示且 firstResponder 在 searchBar 內
    // searchField.stringValue = "needle"、送 controlTextDidChange → waitUntil session.search.state?.total == 3
    // 焦點仍在搜尋框：window.firstResponder!.tryToPerform(#selector(GhosttyTerminalContainerView.findNext(_:)), with: nil)
    //   回傳 true（responder chain 從 field editor 到得了容器）→ waitUntil state.selected != nil
    // 重複 findNext（最多 5 次）直到 counterText == "3/3" → isOlderEnabled false；再 findNext → 仍 "3/3"（不循環）
    //   （不寫死第一次 findNext 後的計數：libghostty 打字後是否自動選第一筆未確認）
    // session.focusView.tryToPerform(#selector(GhosttyTerminalContainerView.findPrevious(_:)), with: nil) 回傳 true → "2/3"
    // session.search.requestEnd() → waitUntil searchBar.isHidden、window.firstResponder === session.focusView
}
func testSearchFieldFocusReportsTerminalFocus() {
    // delegate 記錄 terminalSessionDidBecomeFocused 次數；startSearch 後等搜尋框有焦點 → 次數增加
}
```

- [ ] **Step 2: 跑測試確認失敗** Run: `$TEST -only-testing:SplexTests/TerminalSearchContainerTests -only-testing:SplexTests/GhosttyTerminalIntegrationTests`。Expected：編譯失敗（`init(surfaceView:search:)`、`searchBar` 不存在）。
- [ ] **Step 3: 實作**（規則見上；`testContainerHostsSurfaceWithoutSubviews` 要繼續通過：搜尋列是容器的子 View，不是 surface 的）。
- [ ] **Step 4: 跑測試確認通過** Run: `$TEST`。Expected：全部通過（已知偶發失敗照實列出）。
- [ ] **Step 5: Commit** `Feat(Views): Show the search bar and handle libghostty search actions per pane`

---

### Task 5: 「尋找」選單與 Git 歷史改鍵

**Files:**
- Modify: `UI/MainMenu.swift:76-83,144`、`UI/MainWindowController.swift:314-315,398`
- Test: `Tests/SplexTests/MainMenuShortcutTests.swift`（新）

**Interfaces:**
- Consumes: Task 4 的四個 `@objc` selector（`GhosttyTerminalContainerView.startSearch(_:)` 等）
- Produces: 「編輯」選單在「全選」之後加分隔線與 `尋找` 子選單（spec 4.1）；「Git 歷史」modifiers 改 `[.command, .option]`。

- [ ] **Step 1: 寫失敗的測試**

```swift
func testFindSubmenuItems() {
    // MainMenu.make() 的「編輯」→「尋找」子選單，依序 (title, key, modifiers, action)：
    // ("尋找…", "f", [.command], startSearch)、("尋找下一個", "g", [.command], findNext)、
    // ("尋找上一個", "g", [.command, .shift], findPrevious)、("使用所選範圍尋找", "e", [.command], searchSelection)
}
func testGitHistoryUsesOptionCommandG() {
    // 「顯示方式」的「Git 歷史」：key "g"、modifiers [.command, .option]
}
func testMainMenuHasNoDuplicateShortcuts() {
    // 遞迴收集所有 keyEquivalent 非空的項目；正規化成 (小寫鍵, modifiers ∩ [.command,.option,.control,.shift]，
    // 原鍵是大寫字母時加 .shift)；重複的組合為空，失敗訊息列出重複的項目標題
}
```

- [ ] **Step 2: 跑測試確認失敗** Run: `$TEST -only-testing:SplexTests/MainMenuShortcutTests`。Expected：`testFindSubmenuItems`、`testGitHistoryUsesOptionCommandG` 失敗；`testMainMenuHasNoDuplicateShortcuts` 現在通過（目前沒有重複，它是護欄）。實作時先只加「尋找」子選單、不改 Git 歷史，跑一次確認 `testMainMenuHasNoDuplicateShortcuts` 因 ⌘⇧G 重複而失敗、訊息列出「Git 歷史」與「尋找上一個」，再改鍵。
- [ ] **Step 3: 實作**：選單項目與改鍵；`MainWindowController.swift:314-315` 註解改 ⌥⌘G、`:398` tooltip 改 `Git 歷史（⌥⌘G）`。
- [ ] **Step 4: 跑測試確認通過** Run: `$TEST -only-testing:SplexTests/MainMenuShortcutTests -only-testing:SplexTests/GitHistoryViewTests -only-testing:SplexTests/MainWindowLayoutTests`。Expected：全部通過。
- [ ] **Step 5: Commit** `Feat(Views): Add the Find menu and move Git history to Option-Command-G`

---

### Task 6: 文件與實機驗收

**Files:**
- Modify: `README.md`（「終端機」清單加一條：⌘F 在窗格右上角搜尋 scrollback，⌘G／⌘⇧G 往上／往下，⌘E 用選取文字搜尋，搜尋字與系統的尋找剪貼簿同步；「常用快捷鍵」表加 `搜尋 / 往上找 / 往下找 / 用選取文字搜尋 | ⌘F / ⌘G / ⌘⇧G / ⌘E` 與 `Git 歷史 | ⌥⌘G` 兩列）
- Modify: `Docs/KNOWN_ISSUES.md:24`（移除「搜尋」）
- Modify: `Docs/specs/2026-10-17-git-history-view-design.md` 第 14、39、69、200 行（⌘⇧G → ⌘⌥G，加註「2026-10-22 因終端機搜尋改鍵」）
- Modify: `Docs/specs/2026-10-22-terminal-search-design.md`（狀態改「已實作（實作計畫 `Docs/plans/2026-10-22-terminal-search.md`）」；第 9 節記錄實測結果與日期）

- [ ] **Step 1: 完整測試** Run: `$TEST`。Expected：全部通過；把結果（含偶發失敗名稱）記下。
- [ ] **Step 2: 實機驗收（Debug 版）**：逐項執行 spec 第 7 節「Debug 版實機驗收」表格的 8 項，另外確認 spec 第 9 節兩個待驗證項：搜尋框有焦點時 ⌘E 會傳到容器（field editor 沒攔下）、注音組字中 ↩ 不跳結果。每項記錄結果。
- [ ] **Step 3: 更新文件**（上列檔案），實測結果寫進 spec 第 9 節。
- [ ] **Step 4: Commit** `Docs(Project): Describe terminal search and record acceptance results`
