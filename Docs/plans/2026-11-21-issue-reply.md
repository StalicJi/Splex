# 我的單留言與回覆 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在我的單的詳細內容裡新增留言（GitLab、GitHub）與回覆 GitLab 討論串。

**Architecture:** 傳輸層加 POST；`IssueProvider` 加 `postComment`，GitLab 讀留言改用 `/discussions` 並在 client 裡挑好要顯示的討論串；`GitLabBoard` 管送出狀態；畫面新增可重用的 `IssueComposerView`，草稿與展開中的討論串由 `GitLabViewController` 保管。

**Tech Stack:** Swift、AppKit、XCTest（假傳輸層，不連網路）。

**Spec:** `Docs/specs/2026-11-21-issue-reply-design.md`（實作前先讀完；本計畫只寫實作決定，行為以 spec 為準）。

## Global Constraints

- 新寫的註解用繁體中文（台灣用語）；畫面文字逐字照 spec，例如「寫留言…（可用 Markdown，⌘↩ 送出）」「回覆這個討論串…（⌘↩ 送出）」「還有 N 則較早的回覆」「不確定有沒有送出，請先確認上面的留言再決定要不要重試。」。
- 字級、顏色、間距只用 `Typography`、`ReadingType`、`Spacing`、系統語意色；輸入框文字 13pt（`ReadingType.bodySize`）。
- 不加第三方套件；部署目標 macOS 13（`NSLocking.withLock` 不能用）。
- token 只放 header；POST 只打 spec 第 6 節的三個端點；轉址到其他主機照舊拒絕。
- 單元測試不得連網路、不得執行 gh／git；建立主視窗一律用 `makeIssueListDoubles()`（`IssueListTestIsolationTests` 會掃）。
- 測試指令：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' test -only-testing:SplexTests/<Class>`
- 每個 task 結束 commit，訊息結尾加 `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`。

## Review Focus

- 連按兩次 ⌘↩ 或「留言」：只能送出一個 POST（Task 4 的 `testDoubleSendPostsOnce`）。
- 送出中切到別張單、或那張單在背景更新後離開清單：結果記在原本那張單、不當掉、不寫到別張單的草稿（Task 4 的 `testResultStaysWithOriginalItemAfterSwitching`）。
- GitLab 與 GitHub 剛好有同 id 的單：草稿不能互相蓋掉（Task 6 的 `testDraftsAreKeptPerSourceItemAndTarget`）。
- 回覆框展開中，重新讀取後那個討論串不見了（被刪）：回覆框收起、草稿保留（Task 6 的 `testExpandedThreadThatDisappearsCollapses`）。
- 內文含換行、雙引號、反斜線、中文與 emoji：JSON 送出的內容和輸入框一字不差（Task 3 的 `testPostBodyIsExactJSON`）。

---

### Task 1: 傳輸層 POST 與寫入錯誤

**Files:**
- Modify: `Workspace/GitLabClient.swift`（`GitLabTransport`、`URLSessionGitLabTransport`）
- Modify: `Workspace/GitLabError.swift`
- Modify: `Tests/SplexTests/GitLabTestSupport.swift`、`Tests/SplexTests/GitLabClientTests.swift`、`Tests/SplexTests/GitHubClientTests.swift`（三個假傳輸層）
- Test: `Tests/SplexTests/GitLabErrorTests.swift`（沒有就建立）

**Interfaces:**
- Produces:
  - `protocol GitLabTransport { func get(_ url: URL, headers: [String: String]) async throws -> GitLabResponse; func post(_ url: URL, headers: [String: String], json: Data) async throws -> GitLabResponse }`
  - `GitLabError.postOutcomeUnknown`（新 case）
  - `extension GitLabError { func postFailureMessage(for source: IssueSource) -> String }`
  - `GitLabFakeTransport`：`post` 用和 `get` 相同的 key 規則與 `Rule`，另記錄 `func lastPost(_ key: String) -> (url: URL, headers: [String: String], json: Data)?` 與 `func postCount(_ key: String) -> Int`；`key(for:)` 加上 `/discussions` → `"discussions/<iid>"`、`/discussions/<id>/notes` → `"discussions/<iid>/<id>/notes"`。

- [ ] **Step 1: 寫失敗的測試** `testPostFailureMessages`：`.unauthorized` → 「token 無效或已過期，留言沒有送出。」；`.forbidden` 對 `.gitLab` → 「這個 token 沒有寫入權限（需要 api scope），或你不能在這張單留言。」、對 `.gitHub` → 「gh 的登入沒有寫入權限（需要 repo scope），或你不能在這張單留言。」；`.http(status: 404, path: "x")` → 「找不到這張單或這個討論串，可能已被刪除或移動。」；`.postOutcomeUnknown` → 「不確定有沒有送出，請先確認上面的留言再決定要不要重試。」；其他（例如 `.unreachable(host: "h")`）→ 「留言沒有送出：」＋ `presentation(for:).message`。
- [ ] **Step 2: 跑測試，確認因為缺少 case／函式而編譯失敗**
- [ ] **Step 3: 實作** `post` 於 `URLSessionGitLabTransport`：`httpMethod = "POST"`、`Content-Type: application/json`、`httpBody = json`，3xx 帶 Location 照 `get` 丟 `redirectedToOtherHost`；三個假傳輸層加 `post`（`GitLabClientTests`、`GitHubClientTests` 的私有假物件只需能記錄與回應）。`GitLabError` 加 case 與 `postFailureMessage`，`message` 對新 case 回傳同一句。
- [ ] **Step 4: 跑 `GitLabErrorTests`、`GitLabClientTests`、`GitHubClientTests`，全部通過**
- [ ] **Step 5: Commit**（`Feat(Issues): Add POST to the issue transport and write error messages`）

### Task 2: 討論串資料型別與 GitHub 新增留言

**Files:**
- Modify: `Workspace/GitLabModels.swift`、`Workspace/IssueProvider.swift`、`Workspace/GitHubClient.swift`
- Test: `Tests/SplexTests/GitHubClientTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `post`、`postOutcomeUnknown`
- Produces:
  - `struct IssueThread: Equatable, Sendable { let id: String?; let notes: [GitLabNote]; let hiddenReplyCount: Int }`（`id` 是 GitLab 討論串 id，nil 代表不能回覆；`notes[0]` 是開頭，其餘是顯示中的回覆，舊到新）
  - `GitLabNotes`：存 `threads: [IssueThread]` 與 `hasMore`；`init(threads:hasMore:)`；保留 `init(notes:hasMore:)`（每則留言變成一個 `id == nil`、沒有隱藏回覆的討論串）與計算屬性 `notes: [GitLabNote]`（所有討論串的留言攤平），讓既有呼叫端不必改。
  - `enum IssueReplyTarget: Hashable, Sendable { case newComment; case thread(String) }`
  - `IssueProvider.postComment(_ body: String, on item: GitLabItem, to target: IssueReplyTarget) async throws(GitLabError)`

- [ ] **Step 1: 寫失敗的測試** `testPostCommentSendsBodyToIssueComments`：回應 201 時 `lastPost` 的路徑結尾是 `/repos/octo/demo/issues/12/comments`、header 有 `Authorization: Bearer <token>`、JSON 解回來是 `["body": "第一行\n第二行"]`；`testPostCommentMapsStatuses`：401 → `.unauthorized`、403 → `.forbidden`、404 → `.http(status: 404, …)`、`URLError(.timedOut)` 與 `.networkConnectionLost` → `.postOutcomeUnknown`、`.cannotConnectToHost` → 照讀取時的對應；`testGitHubNotesAreSingleNoteThreads`：`recentNotes` 回傳的每個討論串 `id == nil` 且只有一則。
- [ ] **Step 2: 跑測試確認失敗**
- [ ] **Step 3: 實作** 型別與協定；`GitHubClient.postComment` 用與讀取相同的 header，201 才算成功；`.thread` 目標在 GitHub 是程式錯誤（`assertionFailure` 後照新增留言送）。`GitLabClient` 先加一個會被 Task 3 取代的 `postComment` 空實作（丟 `.http(status: 501, path: "")`），讓專案能編譯。
- [ ] **Step 4: 跑 `GitHubClientTests`、`GitLabViewTests` 全部通過**（`GitLabNotes(notes:hasMore:)` 相容，既有測試不必改）
- [ ] **Step 5: Commit**（`Feat(Issues): Model comment threads and post GitHub comments`）

### Task 3: GitLab 讀討論串與送出

**Files:**
- Modify: `Workspace/GitLabClient.swift`、`Workspace/GitLabModels.swift`（`GitLabDecoding` 加 `discussions(from:)`）
- Test: `Tests/SplexTests/GitLabClientTests.swift`

**Interfaces:**
- Consumes: Task 1、Task 2 的型別與 `post`
- Produces: `GitLabClient.recentNotes(for:)` 改讀 `/discussions` 並回傳 `GitLabNotes(threads:hasMore:)`；`GitLabClient.postComment` 正式實作。常數 `static let threadsShown = 5`、`static let repliesShown = 5`、`static let discussionPageLimit = 5`。

- [ ] **Step 1: 寫失敗的測試**
  - `testDiscussionsFollowNextPageUpToFivePages`：每頁 `per_page=100`，`x-next-page` 有值就讀下一頁，讀滿 5 頁仍有下一頁時 `hasMore == true` 且第 6 頁沒有被請求。
  - `testSystemNotesAndSystemOnlyThreadsAreDropped`：討論串裡的 `system: true` 留言不顯示；全部是系統留言的討論串不出現。
  - `testPicksFiveMostRecentlyActiveThreads`：7 個討論串依「最後一則人類留言的 `created_at`」新到舊取 5 個，`hasMore == true`。
  - `testLongThreadShowsOpeningNoteAndLastFiveReplies`：1 則開頭＋8 則回覆 → `notes` 是開頭＋最後 5 則、`hiddenReplyCount == 3`、`id` 是討論串的 `id` 字串。
  - `testPostNewCommentAndReply`：`.newComment` 打 `POST …/issues/<iid>/notes`；`.thread("abc")` 打 `POST …/issues/<iid>/discussions/abc/notes`；header 只有 `PRIVATE-TOKEN`（加上 Content-Type）；201 成功；401／403／404／逾時對應同 Task 2。
  - `testPostBodyIsExactJSON`：內文 `"他說 \"好\"\\n下一行 😀"`（含真的換行）送出後，JSON 解碼的 `body` 和原字串相等。
- [ ] **Step 2: 跑測試確認失敗**
- [ ] **Step 3: 實作** 討論串回應的欄位：`id`（字串）、`individual_note`、`notes[]`（`id`、`body`、`author`、`created_at`、`system`）；解析沿用 `GitLabDecoding` 的寬鬆風格（欄位怪異就略過那則）。路徑組法沿用 `fetch` 的逐段附加，POST 抽成 `send(path:json:)` 共用錯誤對應。
- [ ] **Step 4: 跑 `GitLabClientTests`、`GitLabViewTests` 全部通過**
- [ ] **Step 5: Commit**（`Feat(Issues): Read GitLab discussions and post comments and replies`）

### Task 4: Board 的送出流程與已讀

**Files:**
- Modify: `Workspace/GitLabBoard.swift`、`Workspace/GitLabSeenStore.swift`
- Test: `Tests/SplexTests/GitLabBoardTests.swift`（沒有就建立；假環境寫法照 `GitLabViewTests` 的 `makeBoard`）

**Interfaces:**
- Consumes: `IssueProvider.postComment`、`IssueReplyTarget`
- Produces:
  - `enum IssuePostState: Equatable { case idle, sending, failed(GitLabError), uncertain }`
  - `struct IssueReplyKey: Hashable { let itemID: Int; let target: IssueReplyTarget }`
  - `GitLabBoard.postState(for key: IssueReplyKey) -> IssuePostState`
  - `GitLabBoard.post(_ body: String, to target: IssueReplyTarget) async -> Bool`：對目前選取的單送出，成功回 true。
  - `GitLabSeenStore.recordOwnComment(_ item: GitLabItem)`：已讀留言數＝（原本的紀錄，沒有就用 `item.commentCount`）＋1。

- [ ] **Step 1: 寫失敗的測試**
  - `testSuccessfulPostReloadsNotesAndDoesNotAddUnread`：送出成功後狀態回到 `.idle`、留言重新讀取一次（`requestCount("discussions/<iid>")` 增加），清單更新後該單 `unreadCommentCount == 0`（`commentCount` 從 1 變 2）。
  - `testFailedPostKeepsFailedState`：403 → `.failed(.forbidden)`，回傳 false，留言不重新讀取。
  - `testUncertainPostReloadsNotes`：`URLError(.timedOut)` → `.uncertain`，留言重新讀取一次。
  - `testDoubleSendPostsOnce`：送出中（假傳輸層 `.hold`）再呼叫一次 `post`，第二次立刻回 false，`postCount` 是 1。
  - `testResultStaysWithOriginalItemAfterSwitching`：送出中改選另一張單，放行後狀態記在原本那張單的 key，另一張單的狀態仍是 `.idle`；原本的單在放行前已經從清單消失時也不當掉。
- [ ] **Step 2: 跑測試確認失敗**
- [ ] **Step 3: 實作** 狀態存在 `[IssueReplyKey: IssuePostState]`，變更時 `notifyChange()`；`sending` 期間同一個 key 不再送；成功：`recordOwnComment`、清掉這張單的 `notesCache` 並 `loadNotesIfNeeded()`（只在它仍是選取中的單時；不是的話只清快取）；`.postOutcomeUnknown` → `.uncertain` 並同樣重新讀取；其他錯誤 → `.failed`。送出時重新讀 token（`makeProvider`）。
- [ ] **Step 4: 跑 `GitLabBoardTests`、`GitLabViewTests`、`GitLabSeenStoreTests`（若存在）全部通過**
- [ ] **Step 5: Commit**（`Feat(Issues): Post comments from the board and keep own comments read`）

### Task 5: 輸入框元件

**Files:**
- Create: `UI/IssueComposerView.swift`
- Test: `Tests/SplexTests/IssueComposerViewTests.swift`

**Interfaces:**
- Consumes: `IssuePostState`、`GitLabError.postFailureMessage(for:)`
- Produces:
  - `@MainActor final class IssueComposerView: NSView`，`enum Kind { case newComment, reply }`，`init(kind: Kind, source: IssueSource)`
  - `var text: String { get set }`、`var onSend: ((String) -> Void)?`、`var onCancel: (() -> Void)?`、`var onTextChange: ((String) -> Void)?`
  - `func apply(_ state: IssuePostState, canPost: Bool)`（`canPost == false` 時可打字但送出鈕停用，例如留言還在讀取或讀取失敗）、`func focus()`
  - `let textView: IssueComposerTextView`（`NSTextView` 子類別，給測試用）、`let sendButton: NSButton`、`let cancelButton: NSButton?`（只有 `.reply` 有）、`let statusLine: NSTextField`

- [ ] **Step 1: 寫失敗的測試**
  - `testPlaceholdersAndButtons`：`.newComment` placeholder「寫留言…（可用 Markdown，⌘↩ 送出）」、按鈕「留言」、沒有取消；`.reply` placeholder「回覆這個討論串…（⌘↩ 送出）」、按鈕「取消」「回覆」。
  - `testSendDisabledWhenBlank`：`text = "  \n "` 時送出鈕停用，`"嗨"` 時可按；按下呼叫 `onSend("嗨")`；`apply(.idle, canPost: false)` 時即使有字也停用、但仍可打字。
  - `testCommandReturnSendsOnlyWhenFocused`：`textView` 是 first responder 時 `performKeyEquivalent(⌘↩)` 回 true 並呼叫 `onSend`；不是 first responder 時回 false。
  - `testEscapeCallsCancel`：`textView.cancelOperation(nil)` 與 `complete(nil)`（NSTextView 預設把 Esc 當 `complete:`）都呼叫 `onCancel`。
  - `testStates`：`.sending` → 文字與按鈕停用、送出鈕「送出中…」；`.failed(.forbidden)`（source `.gitLab`）→ 可編輯、`statusLine` 是 Task 1 的 GitLab 403 句子、出現「重試」，按下呼叫 `onSend(text)`；`.uncertain` → `statusLine` 是「不確定有沒有送出…」那句；`.idle` → 狀態行隱藏。
  - `testHeightGrowsFromThreeToTenLines`：空白時高度約 3 行，貼 20 行文字後高度停在 10 行並可捲動。
- [ ] **Step 2: 跑測試確認失敗**
- [ ] **Step 3: 實作** 文字區用 `NSScrollView` 包 `IssueComposerTextView`（`ReadingType.bodySize`、有邊框、placeholder 用 `placeholderAttributedString` 或自繪灰字）；按鈕 `.rounded` `controlSize = .small`；語音名稱：`.newComment`「新增留言」，`.reply` 由呼叫端設定。
- [ ] **Step 4: 跑 `IssueComposerViewTests` 全部通過**
- [ ] **Step 5: Commit**（`Feat(UI): Add the issue comment composer`）

### Task 6: 詳細內容的討論串卡片、回覆與草稿

**Files:**
- Modify: `UI/GitLabDetailView.swift`、`UI/GitLabViewController.swift`
- Test: `Tests/SplexTests/GitLabViewTests.swift`

**Interfaces:**
- Consumes: Task 2 的 `IssueThread`、Task 4 的 board API、Task 5 的 `IssueComposerView`
- Produces:
  - `GitLabDetailView`：`var onPost: ((IssueReplyTarget, String) -> Void)?`、`var onExpandThread: ((String?) -> Void)?`、`var onDraftChange: ((IssueReplyTarget, String) -> Void)?`、`var onComposerCancel: ((IssueReplyTarget) -> Void)?`；`func applyReplies(_ context: IssueReplyContext)`（只更新輸入框，不重建留言卡片）；`func focusNewComment()`。
  - `struct IssueReplyContext: Equatable { var expandedThreadID: String?; var drafts: [IssueReplyTarget: String]; var states: [IssueReplyTarget: IssuePostState]; var canPost: Bool }`
  - `GitLabViewController.focusNewComment()`（給 Task 7 的選單用）、`var canAddComment: Bool`。

- [ ] **Step 1: 寫失敗的測試**
  - `testGitLabThreadCardShowsRepliesIndented`：一個討論串 1 則開頭＋2 則回覆 → 一張 `InspectorGroupView` 卡片，回覆的作者標籤比開頭多內縮 12pt，回覆之間有分隔線；有「回覆」按鈕。
  - `testHiddenRepliesLineOpensBrowser`：`hiddenReplyCount == 3` → 有「還有 3 則較早的回覆」，按下 `openURL` 收到該單網址。
  - `testGitHubCardsHaveNoReplyButton`：`id == nil` 的討論串沒有「回覆」。
  - `testOnlyOneReplyBoxExpanded`：按 A 的「回覆」再按 B 的，畫面上只有一個 `.reply` 的輸入框，在 B 的卡片裡；A 的草稿仍在。
  - `testNewCommentBoxAtBottomForBothSources`：GitLab 與 GitHub 的單留言區最後一個子 View 是 `.newComment` 的輸入框；留言讀取中時可輸入但送出鈕停用。
  - `testDraftsAreKeptPerSourceItemAndTarget`：在 GitLab 單 #5 打字、切到 GitHub 單 #5、再切回來，草稿還在且沒有出現在 GitHub 單。
  - `testExpandedThreadThatDisappearsCollapses`：展開的討論串在重新讀取後不見了 → 沒有回覆框、草稿仍保留在控制器。
  - `testSuccessClearsDraft`：送出成功後該目標的草稿清空、回覆框收起。
  - `testHeaderCountsThreadsAndReplyBoxIsLabelled`：「最近留言」右側數字是討論串數（3 串共 7 則時寫 3）；展開回覆框的語音名稱是「回覆 小明 開頭的討論串」。
  - `testNewCommentEscapeReturnsFocusToList`：新增留言框按 Esc 後 first responder 是清單表格，草稿保留；再按一次 Esc 照舊關閉我的單。
  - `testTypingSurvivesBoardRefresh`：輸入框有焦點並打了字時，board 通知變更（例如背景更新）後，同一個 `textView` 物件仍在、文字與焦點不變。
- [ ] **Step 2: 跑測試確認失敗**
- [ ] **Step 3: 實作** 卡片內的回覆列表用垂直 stack；回覆框與新增留言框各用一個長期存在的 `IssueComposerView`，重建留言時把同一個物件放回對的位置（回覆框放進展開中的卡片底部，取代「回覆」按鈕），避免打字中被換掉。草稿表 `[IssueDraftKey: String]`（`IssueDraftKey` = 來源＋單 id＋目標）與「每張單展開中的討論串」都放在 `GitLabViewController`；board 變更時呼叫 `applyReplies`。新增留言框的 Esc：焦點回到清單表格；回覆框的 Esc 或「取消」：收起。
- [ ] **Step 4: 跑 `GitLabViewTests`、`GitLabCoverTests` 全部通過**
- [ ] **Step 5: Commit**（`Feat(UI): Show GitLab threads with replies and comment boxes in the issue detail`）

### Task 7: 選單、⌘↩ 優先序、DESIGN.md

**Files:**
- Modify: `UI/MainMenu.swift`、`UI/MainWindowController.swift`、`DESIGN.md`、`Docs/specs/2026-11-13-issue-list-scope-github-design.md`（只改「任何寫入 GitHub 的動作」不包含的那一行，註明由 2026-11-21 spec 取代）
- Test: `Tests/SplexTests/IssueListMenuTests.swift`

**Interfaces:**
- Consumes: `GitLabViewController.focusNewComment()`、`canAddComment`
- Produces: `MainWindowController.addIssueComment(_:)`（`@objc`）

- [ ] **Step 1: 寫失敗的測試**
  - `testAddCommentMenuItem`：「顯示方式 › 我的單」裡「拷貝成 prompt」之後有「新增留言…」、沒有快捷鍵；我的單關著或沒有選取的單時停用；可按時執行後 first responder 是新增留言框的 `textView`。
  - `testCommandReturnInComposerDoesNotOpenBrowser`：新增留言框有焦點時，對視窗送出 ⌘↩ 的 key event（`window.sendEvent`，見 `splex-ui-verification` 記憶的寫法），送出了一個 POST、`openURL` 沒被呼叫；焦點在清單時 ⌘↩ 照舊開瀏覽器。
- [ ] **Step 2: 跑測試確認失敗**
- [ ] **Step 3: 實作** 選單項目與 validate；DESIGN.md 照 spec 第 9 節改：留言區段落、選單清單加「新增留言…」、把「只讀」的說法改成 spec 第 4 節。
- [ ] **Step 4: 跑 `IssueListMenuTests`、`MenuCoverageTests`、`MainMenuShortcutTests`、`GitLabViewTests` 全部通過**
- [ ] **Step 5: Commit**（`Feat(UI): Add the "新增留言…" menu item and document comment replies`）

### Task 8: 全套測試、截圖與交付（由主控執行，不派子代理）

- [ ] **Step 1:** 跑全套測試；失敗的先單獨重跑，照實記錄。
- [ ] **Step 2:** 用暫時測試拍截圖：GitLab 單多個討論串（含一串超過 5 則回覆）、展開回覆框、送出失敗；GitHub 單的新增留言框；深淺色各一。拍完刪掉暫時測試。
- [ ] **Step 3:** 回報使用者，等使用者提供 GitLab 測試單後再做 spec 第 10 節的真人驗收；push 前先問。
