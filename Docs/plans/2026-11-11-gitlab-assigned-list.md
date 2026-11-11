# GitLab 清單實作計畫

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 標題列按鈕（`⌃⌘G`）打開蓋住內容區的 GitLab 檢視，依類型列出指派給我與我開的還開著的單，點進去看排版過的描述與最近留言，並能拷貝成 prompt、開網頁、拷貝連結。

**Architecture:** 邏輯放在 `Workspace/`（`GitLab*.swift` 與通用的 `ProcessRunner`），全部是可注入、可單元測試的值型別或小類別；`GitLabBoard`（`@MainActor`）是唯一的狀態中心。畫面放在 `UI/`：`GitLabViewController` 只讀 board 的狀態；`WorkspaceContentViewController` 把它疊在 column（任務列＋內容區）上，`MainWindowController` 負責標題列、選單、跳轉與設定變更。網路走 `URLSession`，token 由 `/usr/bin/security` 讀 Keychain。

**Tech Stack:** Swift 6（嚴格並行）、AppKit、Foundation `AttributedString(markdown:)`、`URLSession`、XCTest、Xcode synchronized groups（新檔不必改 `project.pbxproj`；只有 Task 1 的 Info.plist 設定要改）。

**Spec:** `Docs/specs/2026-11-11-gitlab-assigned-list-design.md`（commit `f5ee4ac`；以下以「spec 4.2」引用章節）。

## Global Constraints

- 測試指令（`<類別>` 換成測試類別；多個就重複 `-only-testing`）：
  `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer && xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' test -only-testing:SplexTests/<類別>`
- 部署目標 macOS 13：不用 `NSToolbarItem.isHidden`；**不把帶 typed throws 的 closure 存進屬性、Optional 或陣列**（macOS 15 以前沒有 runtime 支援）。注入點一律用 protocol；protocol 方法可以寫 `async throws(GitLabError)`。`do/catch` 要拿到型別時寫 `do throws(GitLabError)`（先例 `Control/ControlEndpoint.swift:43`）。
- spec 拍板的數值：Keychain 帳號 `NSUserName()`、服務 `gitlab-token`；`security` 逾時 5 秒；HTTP 請求逾時 10 秒；清單每個 scope 1 頁、`per_page=100`；留言 `per_page=100`、顯示 5 則；清單欄寬預設 340pt、範圍 260～480pt，詳細內容最小 320pt；工具列高 28pt；新動態圓點 6pt；「已拷貝」顯示 1.5 秒；設定輸入框寬約 300pt；UserDefaults key `SplexGitLabURL`（String）、`SplexGitLabSeen`（`[String: Double]`，單 id → `updatedAt.timeIntervalSince1970`）、`SplexGitLabSeenBaseline`（Bool）；`NSSplitView.autosaveName` 為 `SplexGitLabSplit`。
- 使用者看到的文字一律照 spec 原文（4.4～4.6、5.5、6、7 節）；程式碼註解與文字用繁體中文（台灣用語）；簡單函式不寫註解，商業規則要寫為什麼。
- DESIGN.md：只有單號、數字、時間用 `Typography.data`；說明文字用 `Typography.text`＋`secondaryLabelColor`；不用彩色色塊、不用 GitLab 標籤顏色；內容區不用圓角卡片（D1、D2）；FAIL 符號經 `StatusBadge`（`.glyph` 樣式、`status = .fail`）取色。
- **單元測試不連網路、不讀真的 Keychain、不執行 `/usr/bin/security`；** `ProcessRunner` 的測試只跑 `/bin/echo`、`/bin/sh -c 'exit 44'`、`/bin/sleep` 這類無害指令。測試資料是手寫 JSON，不放公司的 IP、專案路徑、單據內容或同事名字（D6）；token 用假字串 `test-token-not-real`，並驗證錯誤的 `description`／`message` 不含它。UserDefaults 一律用 `UserDefaults(suiteName: "SplexTests-\(UUID())")`，tearDown 呼叫 `removePersistentDomain(forName:)`。不呼叫 `setenv`／`unsetenv`。
- 唯一例外是 Task 1 的 `GitLabLiveCheckTests`：沒有 `SPLEX_LIVE_GITLAB_URL` 時 `XCTSkip`；只有主線在使用者同意下（spec 3 #13）帶 `TEST_RUNNER_SPLEX_LIVE_GITLAB_URL=…` 執行，子代理不設這個變數。
- 每個 task 的 commit 只 `git add` 自己的檔案（`.superpowers/` 不要加）；訊息格式 `Type(Scope): Subject`（Header ≤72 字元），body 編號條列、每行句號結尾，結尾一行 `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`（實際模型不同時照實寫）。在 main 上 commit，不開分支、不 push。
- 開始改程式前、每次 xcodebuild 與 commit 前，用 ListAgents 確認沒有其他 splex session 在改同一批檔案；有的話先 SendMessage 協調，對方沒回覆不當成同意。

## Review Focus

1. **GitLab 回傳的 JSON 裡某一筆欄位形狀怪異**（`milestone` 是字串、`labels` 是物件陣列、`assignees` 缺）：只丟那個欄位的值，不丟整筆、不讓整份清單變成「格式看不懂」。→ Task 2 `testOddOptionalFieldsDoNotDropItem`。
2. **使用者在設定裡貼了帶空白、結尾斜線或大寫 scheme 的網址**（` HTTP://10.0.0.5/gitlab/ `）：正規化後能用，API 打到 `http://10.0.0.5/gitlab/api/v4/...`。→ Task 2 `testNormalizesPastedURL`、Task 3 `testPathPrefixIsKept`。
3. **描述裡有中文段落換行、Windows 換行（`\r\n`）與表格夾中文**：換行保留、不多空格、不多出空行，表格原文不被切壞。→ Task 5 `testCRLFAndChineseLineBreaks`、`testTableWithChineseKeepsSource`。
4. **網路很慢時使用者連按 `⌘R`、快速上下換選取，接著關掉檢視**：不重複發清單請求，晚到的留言不會蓋到別張單，關掉後不再更新畫面。→ Task 6 `testLateNotesForPreviousSelectionAreDropped`、`testCloseCancelsAndIgnoresLateResults`。
5. **GitLab 開著時點系統通知或 `⇧⌘U` 跳到某個終端機**：GitLab 關掉、焦點真的進到那個終端機，打的字不會送進看不見的地方。→ Task 8 `testRevealClosesGitLabAndFocusesTerminal`。

---

## 階段一：連線閘門

### Task 1: `ProcessRunner`、Info.plist 補充檔與連線實測

**Files:**
- Create: `Workspace/ProcessRunner.swift`
- Create: `Resources/Info.plist`
- Modify: `Splex.xcodeproj/project.pbxproj`（App target 的 Debug 與 Release 兩個設定區塊，約 397～436 行，`INFOPLIST_KEY_NSPrincipalClass` 所在的那兩段）
- Test: `Tests/SplexTests/ProcessRunnerTests.swift`、`Tests/SplexTests/GitLabLiveCheckTests.swift`

**Interfaces:**
- Produces:
  - `struct ProcessResult: Sendable, Equatable { let exitCode: Int32; let standardOutput: String; let standardError: String }`
  - `enum ProcessRunnerError: Error, Equatable { case launchFailed(String); case timedOut }`
  - `protocol ProcessRunning: Sendable { func run(_ executable: URL, _ arguments: [String], timeout: Duration) async throws -> ProcessResult }`
  - `struct ProcessRunner: ProcessRunning`（非 0 結束碼照常回傳，不丟錯；逾時時結束子程序並丟 `.timedOut`；所在 Task 被取消時結束子程序並丟 `CancellationError`）

- [ ] **Step 1: 寫失敗的測試** `ProcessRunnerTests`
  - `testReturnsExitCodeAndOutput`：`/bin/echo hello` → `exitCode == 0`、`standardOutput == "hello\n"`。
  - `testNonZeroExitIsReturnedNotThrown`：`/bin/sh -c "exit 44"` → `exitCode == 44`。
  - `testTimeoutTerminatesProcess`：`/bin/sleep 5`、`timeout: .milliseconds(200)` → 丟 `ProcessRunnerError.timedOut`，總耗時 < 2 秒。
  - `testCancellationTerminatesProcess`：在 Task 裡跑 `/bin/sleep 5`，50ms 後 `cancel()` → 丟 `CancellationError`，總耗時 < 2 秒。
  - `testMissingExecutableIsLaunchFailed`：`/nonexistent/tool` → `.launchFailed`。
- [ ] **Step 2: 跑測試確認失敗**（`ProcessRunnerTests`，預期編譯失敗：找不到 `ProcessRunner`）
- [ ] **Step 3: 實作 `ProcessRunner`**：`Process`＋兩條 `Pipe`，在背景讀完 stdout／stderr 再等結束（避免輸出塞滿 pipe 卡住）；`withTaskCancellationHandler` 處理取消；逾時用另一個 Task 計時後 `terminate()`。
- [ ] **Step 4: 跑測試確認通過**
- [ ] **Step 5: Info.plist 補充檔與用途說明**
  - `Resources/Info.plist`：只有 `NSAppTransportSecurity` → `NSAllowsLocalNetworking = YES`（`Resources/` 不是 synchronized 資料夾，不會被加進 Copy Bundle Resources）。
  - pbxproj 的 App target Debug 與 Release 都加 `INFOPLIST_FILE = Resources/Info.plist;` 與 `INFOPLIST_KEY_NSLocalNetworkUsageDescription = "Splex 會連到你在設定裡填的 GitLab，也讓終端機裡的程式（例如 ssh）連到區域網路上的裝置。";`
  - 驗證：建置成功、沒有「Multiple commands produce」；`plutil -p build/DerivedData.noindex/Build/Products/Debug/Splex.app/Contents/Info.plist` 看得到 `NSAppTransportSecurity`、`NSLocalNetworkUsageDescription` 與原本的 `NSPrincipalClass`。也用 `-configuration Release build` 建置一次確認（只 build，不 install）。
- [ ] **Step 6: 寫 `GitLabLiveCheckTests.testPlainHTTPRequestIsNotBlockedByATS`**：沒有環境變數 `SPLEX_LIVE_GITLAB_URL` 時 `throw XCTSkip`；有的話用 `URLSession.shared` 不帶 token GET `{base}/api/v4/version`，斷言沒有 `URLError(.appTransportSecurityRequiresSecureConnection)`，任何 HTTP 狀態碼（預期 401）都算通過；錯誤時把 `URLError.code` 印進失敗訊息。子代理跑一次確認是 skipped。
- [ ] **Step 7（主線執行，不派子代理）: 實測**：用 `TEST_RUNNER_SPLEX_LIVE_GITLAB_URL=<使用者設定的網址> <測試指令> -only-testing:SplexTests/GitLabLiveCheckTests` 跑一次。
  - 通過 → 記下結果，繼續。
  - 被 ATS 擋（-1022）→ 照 D4（使用者已核准）在 `Resources/Info.plist` 的 `NSExceptionDomains` 加 `192.168.0.0/16`、`10.0.0.0/8`、`172.16.0.0/12`，各自 `NSExceptionAllowsInsecureHTTPLoads = YES`、`NSIncludesSubdomains = NO`，重跑；仍然被擋就停下來回報使用者。
  - 其他錯誤碼（例如連不上）→ 記下錯誤碼，回報使用者是否在公司網路，不自行改設定。
  - 同時記下有沒有跳出區域網路權限詢問。結果寫進 SDD ledger。
- [ ] **Step 8: Commit**（`Feat(Workspace): Add a process runner and allow LAN plain HTTP`；只加上述檔案）

## 階段二：資料層

### Task 2: `GitLabError`、`GitLabModels`、`GitLabPreferences`

**Files:**
- Create: `Workspace/GitLabError.swift`、`Workspace/GitLabModels.swift`、`Workspace/GitLabPreferences.swift`
- Test: `Tests/SplexTests/GitLabModelsTests.swift`、`Tests/SplexTests/GitLabPreferencesTests.swift`

**Interfaces:**
- Produces:
  - `enum GitLabError: Error, Equatable, Sendable { case notConfigured, cancelled, tokenNotFound, keychainUnavailable, unreachable(host: String), insecureHTTPBlocked, unauthorized, forbidden, redirectedToOtherHost, http(status: Int, path: String), network(code: Int), badFormat }`，`var message: String`（spec 6 的說明文字原文；`unreachable` 帶主機名稱、`http` 寫「GitLab 回應 HTTP 503。」、`network` 寫「連線 GitLab 時發生錯誤（錯誤碼 -1001）。」）、`var offersPrivacySettings: Bool`（只有 `.unreachable` 為 true）、`var tokenHint: (command: String, note: String)?`（只有 `.tokenNotFound` 有，內容照 spec 6）。`CustomStringConvertible` 回 `message`。
  - `struct GitLabUser: Equatable, Sendable { let id: Int; let username: String; let name: String?; var displayName: String }`（`name` 空或缺時用 `username`）
  - `enum GitLabItemKind: Hashable, Sendable { case issue, task, incident, testCase, other(String); init(issueType: String?); var title: String; var sortRank: Int }`（`title`：`Issue`、`Task`、`Incident`、`Test case`、原字；`sortRank`：task 0、issue 1、其他 2）
  - `struct GitLabItem: Equatable, Sendable, Identifiable { let id: Int; let iid: Int; let projectID: Int; let ref: String; let kind: GitLabItemKind; let title: String; let description: String?; let webURL: String; let author: GitLabUser; let assignees: [GitLabUser]; let labels: [String]; let milestone: String?; let dueDate: String?; let updatedAt: Date; var projectURL: URL? }`（`projectURL`：`webURL` 截掉 `/-/` 起的部分）
  - `struct GitLabItemList: Equatable, Sendable { let items: [GitLabItem]; let isTruncated: Bool }`
  - `struct GitLabNote: Equatable, Sendable { let id: Int; let author: GitLabUser; let body: String; let createdAt: Date; let isSystem: Bool }`
  - `struct GitLabNotes: Equatable, Sendable { let notes: [GitLabNote]; let hasMore: Bool }`
  - `enum GitLabDecoding { static func items(from data: Data) throws(GitLabError) -> [GitLabItem]; static func notes(from data: Data) throws(GitLabError) -> [GitLabNote]; static func user(from data: Data) throws(GitLabError) -> GitLabUser }`（用 `JSONSerialization` 逐欄位寬鬆讀取；日期接受有無小數秒的 ISO 8601）
  - `enum GitLabURLError: Error, Equatable { case unsupportedScheme, missingHost }`
  - `struct GitLabPreferences { static let didChange: Notification.Name; init(defaults: UserDefaults = .standard); var baseURL: URL? { get }; func save(_ url: URL?); static func validate(_ text: String) -> Result<URL?, GitLabURLError>; static func needsATSWarning(_ url: URL) -> Bool }`（`save` 只有值真的改變才寫入並 post `didChange`）

- [ ] **Step 1: 寫失敗的測試**
  - `GitLabModelsTests`
    - `testDecodesItemFields`：一筆完整 JSON（`issue_type: "task"`、`references.full: "group/sub/web#65"`、兩個 assignee、labels、milestone.title、due_date）→ 各欄位正確，`ref == "web#65"`、`kind == .task`、`projectURL == "http://gitlab.internal/group/sub/web"`。
    - `testSkipsItemsMissingRequiredFields`：分別缺 `id`、`iid`、`project_id`、`author`、`updated_at` 的五筆加一筆正常 → 只剩 1 筆。
    - `testMissingTitleAndWebURLBecomeEmpty`：缺 `title`、`web_url` 仍保留，值為 `""`。
    - `testFallsBackToProjectIDRef`：沒有 `references` → `ref == "42#7"`。
    - `testOddOptionalFieldsDoNotDropItem`（Review Focus 1）：`milestone: "v1"`、`labels: [{"name":"x"}]`、沒有 `assignees`、`issue_type: 3` → 保留這筆，`milestone == nil`、`labels == []`、`assignees == []`、`kind == .issue`。
    - `testTopLevelObjectIsBadFormat`：`{"message":"x"}` → 丟 `.badFormat`。
    - `testKindMapping`：`issue`、`task`、`incident`、`test_case`、`nil`、`"epic"` → 對應 case 與 `title`。
    - `testDecodesNotesWithSystemFlag`、`testDecodesUserDisplayName`（`name` 空字串 → `displayName == username`）。
    - `testErrorMessagesNeverContainToken`：所有 case 的 `message` 與 `description` 都不含 `test-token-not-real`，且 `.tokenNotFound` 的指令是 `security add-generic-password -a "$USER" -s gitlab-token -w`。
  - `GitLabPreferencesTests`
    - `testValidateAcceptsHTTPAndHTTPS`、`testValidateRejectsOtherSchemesAndMissingHost`（`ftp://x`、`http://`、`gitlab.internal`）、`testEmptyMeansDisabled`（`"  "` → `.success(nil)`）。
    - `testNormalizesPastedURL`（Review Focus 2）：`" HTTP://10.0.0.5/gitlab/ "` → `http://10.0.0.5/gitlab`。
    - `testNeedsATSWarning`：`http://gitlab.internal` true；`http://10.0.0.5`、`http://[fd00::1]`、`http://gitlab.local`、`http://gitlab`、`https://gitlab.example.com` false。
    - `testSavePostsDidChangeOnlyWhenChanged`、`testBaseURLRoundTrip`（注入的 suite）。
- [ ] **Step 2: 跑測試確認失敗**（`GitLabModelsTests`、`GitLabPreferencesTests`）
- [ ] **Step 3: 實作三個檔案**（介面照上；`validate` 先 trim、把 scheme 轉小寫、去掉結尾 `/`）
- [ ] **Step 4: 跑測試確認通過**
- [ ] **Step 5: Commit**（`Feat(Workspace): Model GitLab work items and settings`）

### Task 3: `GitLabTokenReader`、`GitLabTransport`、`GitLabClient`

**Files:**
- Create: `Workspace/GitLabTokenReader.swift`、`Workspace/GitLabClient.swift`
- Test: `Tests/SplexTests/GitLabTokenReaderTests.swift`、`Tests/SplexTests/GitLabClientTests.swift`

**Interfaces:**
- Consumes: `ProcessRunning`、`ProcessResult`、`ProcessRunnerError`（Task 1）；`GitLabError`、`GitLabDecoding`、模型（Task 2）。
- Produces:
  - `protocol GitLabTokenReading: Sendable { func read() async throws(GitLabError) -> String }`
  - `struct GitLabTokenReader: GitLabTokenReading { init(runner: any ProcessRunning = ProcessRunner(), account: String = NSUserName()) }`：執行 `/usr/bin/security`，參數 `["find-generic-password", "-a", account, "-s", "gitlab-token", "-w"]`，`timeout: .seconds(5)`；結束碼 0 → trim 後回傳（空字串算 `.tokenNotFound`）；44 → `.tokenNotFound`；其他、`launchFailed`、`timedOut` → `.keychainUnavailable`；`CancellationError` → `.cancelled`。
  - `struct GitLabResponse: Sendable { let status: Int; let headers: [String: String]; let body: Data }`（header 名稱一律小寫）
  - `protocol GitLabTransport: Sendable { func get(_ url: URL, token: String) async throws -> GitLabResponse }`
  - `final class URLSessionGitLabTransport: NSObject, GitLabTransport, URLSessionTaskDelegate`：ephemeral session、`timeoutIntervalForRequest = 10`、header `PRIVATE-TOKEN`；`urlSession(_:task:willPerformHTTPRedirection:newRequest:)` 主機不同就回 `nil` 並讓 `get` 丟 `GitLabError.redirectedToOtherHost`。
  - `struct GitLabClient { init(baseURL: URL, token: String, transport: any GitLabTransport); func currentUser() async throws(GitLabError) -> GitLabUser; func openItems() async throws(GitLabError) -> GitLabItemList; func recentNotes(for item: GitLabItem) async throws(GitLabError) -> GitLabNotes; static func mapError(_ error: any Error, host: String) -> GitLabError }`

- [ ] **Step 1: 寫失敗的測試**（假的 `ProcessRunning`、假的 `GitLabTransport` 記錄每次的 URL 與 token，依路徑回傳預設的回應或錯誤）
  - `GitLabTokenReaderTests`：`testRunsSecurityWithExpectedArguments`（執行檔 `/usr/bin/security`、參數、逾時 5 秒）、`testTrimsToken`（`"abc\n"` → `"abc"`）、`testExit44IsTokenNotFound`、`testOtherFailuresAreKeychainUnavailable`（結束碼 51、`.timedOut`、`.launchFailed`）、`testCancellationIsCancelled`。
  - `GitLabClientTests`
    - `testTokenOnlyInHeader`：URL 的字串不含 token；transport 收到的 token 正確。
    - `testOpenItemsQueriesBothScopesAndDeduplicates`：URL 依序含 `scope=assigned_to_me&state=opened&per_page=100` 與 `scope=created_by_me&state=opened&per_page=100`；同一 `id` 只出現一次。
    - `testTruncationNeedsIntegerNextPage`：`x-next-page: "2"` → `isTruncated`；`""` 或缺 → false。
    - `testPathPrefixIsKept`（Review Focus 2）：base `http://10.0.0.5/gitlab` → 請求 `http://10.0.0.5/gitlab/api/v4/issues?...`。
    - `testRecentNotesFiltersSystemAndKeepsFiveOldestFirst`：URL 為 `/projects/42/issues/7/notes?sort=desc&order_by=created_at&per_page=100`；8 則人寫＋3 則系統（desc）→ 顯示最新 5 則、依時間舊到新、`hasMore == true`。
    - `testNotesHasMoreWhenAllSystem`：全部系統留言且有 `x-next-page` → `notes == []`、`hasMore == true`。
    - `testStatusMapping`：401 → `.unauthorized`、403 → `.forbidden`、503 → `.http(status: 503, path: "/api/v4/issues")`（path 不含查詢字串）。
    - `testURLErrorMapping`：`.timedOut`、`.cannotConnectToHost`、`.cannotFindHost`、`.notConnectedToInternet`、`.networkConnectionLost`、`.dnsLookupFailed` → `.unreachable(host:)`；`.appTransportSecurityRequiresSecureConnection` → `.insecureHTTPBlocked`；`.cancelled` 與 `CancellationError` → `.cancelled`；`.badServerResponse` → `.network(code: -1011)`；`GitLabError.redirectedToOtherHost` 原樣傳出。
    - `testBadJSONIsBadFormat`。
  - 轉址防護另寫 `testRedirectToOtherHostIsRefused`：直接呼叫 `URLSessionGitLabTransport` 的 delegate 方法，新 request 主機不同 → completion 收到 `nil`；同主機 → 原 request。
- [ ] **Step 2: 跑測試確認失敗**
- [ ] **Step 3: 實作**（`openItems` 兩個 scope 依序呼叫；`recentNotes` 用 `GitLabDecoding.notes` 後濾 `isSystem`）
- [ ] **Step 4: 跑測試確認通過**
- [ ] **Step 5: Commit**（`Feat(Workspace): Read the GitLab token and fetch work items`）

## 階段三：純邏輯

### Task 4: `GitLabSections`、`GitLabSeenStore`、`GitLabPrompt`、`GitLabDisplayText`

**Files:**
- Create: `Workspace/GitLabSections.swift`、`Workspace/GitLabSeenStore.swift`、`Workspace/GitLabPrompt.swift`、`Workspace/GitLabDisplayText.swift`
- Test: `Tests/SplexTests/GitLabSectionsTests.swift`、`Tests/SplexTests/GitLabSeenStoreTests.swift`、`Tests/SplexTests/GitLabPromptTests.swift`、`Tests/SplexTests/GitLabDisplayTextTests.swift`

**Interfaces:**
- Consumes: 模型（Task 2）。
- Produces:
  - `struct GitLabSection: Equatable, Sendable { let kind: GitLabItemKind; let items: [GitLabItem] }`；`enum GitLabSections { static func make(_ items: [GitLabItem]) -> [GitLabSection] }`
  - `final class GitLabSeenStore { init(defaults: UserDefaults = .standard); func isFresh(_ item: GitLabItem) -> Bool; func markSeen(_ item: GitLabItem); func reconcile(with list: GitLabItemList); func reset() }`
  - `enum GitLabPrompt { static func text(for item: GitLabItem) -> String }`
  - `enum GitLabDisplayText { static func relativeTime(_ date: Date, now: Date, calendar: Calendar = .current) -> String; static func person(_ user: GitLabUser, me: GitLabUser?) -> String; static func byline(for item: GitLabItem, me: GitLabUser?, now: Date) -> String; static func dueDate(_ isoDate: String) -> String?; static func summary(of sections: [GitLabSection], fetchedAt: Date) -> String }`

- [ ] **Step 1: 寫失敗的測試**
  - `GitLabSectionsTests`：`testOrderTaskIssueThenOthersByName`（含 `.other("epic")`、`.incident`）、`testEmptySectionsAreOmitted`、`testItemsNewestFirst`。
  - `GitLabSeenStoreTests`：`testFirstReconcileMarksAllSeen`、`testNewerUpdatedAtIsFresh`、`testNewItemAfterBaselineIsFresh`、`testMarkSeenClearsFresh`、`testReconcileDropsMissingIDs`、`testReconcileKeepsIDsWhenTruncated`（守方 C1）、`testResetRebuildsBaseline`、`testNothingIsFreshBeforeBaseline`。
  - `GitLabPromptTests`：`testPromptFormat` 斷言整段字串等於 spec 5.5 的格式（用 `web#65`、`Task`、標題、`http://gitlab.internal/group/web/-/work_items/65`、描述 `"- [ ] 步驟一"`）；`testPromptOmitsEmptyDescription`（`nil` 與只有空白都省略「描述：」段，結尾沒有多餘空行）。
  - `GitLabDisplayTextTests`
    - `testRelativeTime`：30 秒 `剛剛`、5 分 `5 分`、3 小時 `3 時`、2 天 `2 天`、30 天 `30 天`、31 天同年 `10/12`、跨年 `2025/10/12`。
    - `testPersonUsesYouForMe`、`testBylineFormats`：`小明 開的 · 指派給你 · 5 分前更新`；多人用「、」；沒有指派 `小明 開的 · 未指派 · 剛剛更新`；`me == nil` 時照名字。
    - `testDueDate`：`"2026-11-20"` → `"期限 11/20"`；格式錯 → `nil`。
    - `testSummary`：`Task 9 · Issue 1 · 10:42 更新`（`fetchedAt` 用固定時區的日期）。
- [ ] **Step 2: 跑測試確認失敗**
- [ ] **Step 3: 實作四個檔案**（`relativeTime` 門檻：<60 秒、<60 分、<24 時、≤30 天，其後寫日期）
- [ ] **Step 4: 跑測試確認通過**
- [ ] **Step 5: Commit**（`Feat(Workspace): Group GitLab items and remember seen ones`）

### Task 5: `GitLabMarkdown`

**Files:**
- Create: `Workspace/GitLabMarkdown.swift`
- Test: `Tests/SplexTests/GitLabMarkdownTests.swift`

**Interfaces:**
- Produces: `enum GitLabMarkdown { static func render(_ markdown: String, projectURL: URL?, baseURL: URL) -> NSAttributedString; static func resolve(_ reference: String, projectURL: URL?, baseURL: URL) -> URL? }`

- [ ] **Step 1: 寫失敗的測試**（斷言 `string` 內容與指定範圍的屬性）
  - `testBlocksAreSeparatedByNewlines`：`"# 標題\n\n段落"` → 字串 `"標題\n段落"`（標題後恰好一個換行）。
  - `testHeadingIsBoldNotLarger`：標題的字型是 `Typography.textEmphasized`、點數 12。
  - `testSoftBreakStaysLineBreak`：`"第一行\n第二行"` → `"第一行\n第二行"`（沒有空格）。
  - `testCRLFAndChineseLineBreaks`（Review Focus 3）：`"甲\r\n乙\r\n\r\n丙"` → `"甲\n乙\n丙"`。
  - `testListsHaveMarkersAndIndent`：`- a`、`1. b` → `"• a"`、`"1. b"`，`paragraphStyle.headIndent == 16`；`- [ ] 待辦` 照字面保留 `[ ]`。
  - `testCodeIsMonospaced`：行內與區塊程式碼的字型是 `Typography.data`。
  - `testHTMLIsShownAsText`：`"<details>x</details>"` 原樣出現在字串裡。
  - `testTableKeepsSource`、`testTableWithChineseKeepsSource`（Review Focus 3）：`"| 欄 | 值 |\n|---|---|\n| 甲 | 一 |"` 原文三行完整出現、字型 `Typography.data`。
  - `testImageBecomesTextLink`：`![截圖](/uploads/abc/a.png)` → 字串含 `[圖片] 截圖`，`link` 為專案網址下的 `/uploads/abc/a.png`；沒有說明時用檔名 `a.png`。
  - `testResolveRules`：`projectURL = http://h/gitlab/grp/proj`、`baseURL = http://h/gitlab`：
    - `https://x.test/a` → 原樣
    - `/uploads/def/a.pdf` → `http://h/gitlab/grp/proj/uploads/def/a.pdf`
    - `/grp/other/-/issues/1` → `http://h/gitlab/grp/other/-/issues/1`
    - `docs/x.md` → `http://h/gitlab/grp/proj/docs/x.md`
  - `testLinksUseResolvedURL`：`[附件](/uploads/def/a.pdf)` 的 `link` 屬性等於上面的結果。
- [ ] **Step 2: 跑測試確認失敗**
- [ ] **Step 3: 實作**：先把 `\r\n` 換成 `\n`；`AttributedString(markdown:options:)` 用 `interpretedSyntax: .full`、`failurePolicy: .returnPartiallyParsedIfPossible`、`appliesSourcePositionAttributes: true`，**不傳 `baseURL`**；依 `presentationIntent` 的區塊身分逐段輸出，區塊之間補 `\n`；`inlinePresentationIntent` 的 softBreak／lineBreak 輸出 `\n`；表格區塊用來源位置（UTF-8 位元組欄位，以 `utf8` view 換算）切回原文；`link`／`imageURL` 一律經 `resolve`。
- [ ] **Step 4: 跑測試確認通過**
- [ ] **Step 5: Commit**（`Feat(Workspace): Render GitLab Markdown for the detail view`）

## 階段四：狀態中心

### Task 6: `GitLabBoard`

**Files:**
- Create: `Workspace/GitLabBoard.swift`
- Test: `Tests/SplexTests/GitLabBoardTests.swift`

**Interfaces:**
- Consumes: Task 2～4 的全部型別；`GitLabTokenReading`、`GitLabTransport`。
- Produces:
  - `struct GitLabEnvironment { var preferences: GitLabPreferences; var tokenReader: any GitLabTokenReading; var makeTransport: @Sendable () -> any GitLabTransport; var seenStore: GitLabSeenStore; var now: () -> Date; static var live: GitLabEnvironment }`
  - `@MainActor final class GitLabBoard`：
    - `struct Snapshot: Equatable { let sections: [GitLabSection]; let isTruncated: Bool; let fetchedAt: Date }`
    - `enum ListState: Equatable { case idle; case loading(previous: Snapshot?); case loaded(Snapshot); case failed(GitLabError, previous: Snapshot?) }`
    - `enum NotesState: Equatable { case loading; case loaded(GitLabNotes); case failed(GitLabError) }`
    - `init(environment: GitLabEnvironment)`
    - `var isConfigured: Bool`、`private(set) var state: ListState`、`private(set) var selectedID: Int?`、`var selectedItem: GitLabItem?`、`private(set) var me: GitLabUser?`、`var isLoading: Bool`、`var onChange: (() -> Void)?`
    - `func refresh()`、`func select(_ id: Int?, byUser: Bool)`、`func notesState(for id: Int) -> NotesState?`、`func retryNotes()`、`func isFresh(_ item: GitLabItem) -> Bool`、`func cancelAll()`、`func reset()`

- [ ] **Step 1: 寫失敗的測試**（假 token reader、假 transport 可以延後回應：用 `CheckedContinuation` 由測試決定何時回；`now` 固定）
  - `testRefreshLoadsSectionsAndBaselines`：`idle` → `loading(previous: nil)` → `loaded`；第一次成功後全部 `isFresh == false`。
  - `testRefreshWhileLoadingDoesNothing`：讀取中再呼叫 `refresh()`，清單請求次數不變。
  - `testFailureKeepsPreviousSnapshot`：先成功再失敗 → `failed(.unreachable, previous: 舊 snapshot)`。
  - `testUserFailureDoesNotFailList`：`/user` 回 500、清單成功 → `loaded`、`me == nil`。
  - `testCancelledDoesNotChangeState`。
  - `testSelectionRules`：打開後自動選第一張（`byUser: false`）；重新整理後原選取還在就保留；消失就選同一段的下一張，再沒有就第一張。
  - `testOnlyUserSelectionMarksSeen`（D5）：自動選取與重新整理保留都不算已讀；`select(id, byUser: true)` 後 `isFresh == false`。
  - `testNotesFetchedOnceAndClearedOnRefresh`：同一張選兩次只請求一次；`refresh()` 成功後再選會重新請求。
  - `testLateNotesForPreviousSelectionAreDropped`（Review Focus 4）：選 A（留言延後）→ 選 B → A 的回應晚到，`notesState(for: A)` 不變成 loaded、畫面通知不因它觸發。
  - `testCloseCancelsAndIgnoresLateResults`（Review Focus 4）：`cancelAll()` 後清單回應晚到 → 狀態不變。
  - `testResetCancelsAndClears`：讀取中 `reset()` → `state == .idle`、`selectedID == nil`、`me == nil`、舊主機的晚到結果被丟棄、`seenStore` 已重設。
  - `testNotConfiguredRefreshDoesNothing`：`baseURL == nil` 時不讀 token、不發請求。
- [ ] **Step 2: 跑測試確認失敗**
- [ ] **Step 3: 實作**：每次 `refresh`／`reset`／`cancelAll` 遞增世代編號，回應回來時編號不同就丟棄；留言請求另有自己的編號；`.cancelled` 不改狀態；每次狀態改變呼叫 `onChange`。
- [ ] **Step 4: 跑測試確認通過**
- [ ] **Step 5: Commit**（`Feat(Workspace): Hold the GitLab list state in a board`）

## 階段五：畫面

### Task 7: `GitLabViewController`、清單與詳細內容

**Files:**
- Create: `UI/GitLabViewController.swift`、`UI/GitLabListView.swift`、`UI/GitLabDetailView.swift`
- Test: `Tests/SplexTests/GitLabViewTests.swift`

**Interfaces:**
- Consumes: `GitLabBoard`（Task 6）、`GitLabDisplayText`、`GitLabMarkdown`、`GitLabPrompt`（Task 4、5）。
- Produces:
  - `@MainActor final class GitLabViewController: NSViewController { init(board: GitLabBoard, pasteboard: NSPasteboard = .general, openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }); var onClose: (() -> Void)?; func focusList(); func refresh(); func openSelectedInBrowser(); func copySelectedLink(); func copySelectedPrompt(); static let buttonActions: [Selector] }`
  - `@MainActor @objc protocol GitLabActions { func toggleGitLab(_ sender: Any?); func refreshGitLab(_ sender: Any?); func openGitLabItemInBrowser(_ sender: Any?); func copyGitLabLink(_ sender: Any?); func copyGitLabPrompt(_ sender: Any?) }`（宣告在 `UI/GitLabViewController.swift`；Task 8 由 `MainWindowController` 實作）。
  - 畫面上的選單動作按鈕（工具列「重新整理」「關閉」、錯誤狀態的「重新整理」、詳細內容三顆）的 `action` 用 `#selector(GitLabActions.xxx(_:))`、`target = nil`（走 responder chain）；`buttonActions` 列出這五個 selector。「打開隱私權與安全性設定」（開 `x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork`，經注入的 `openURL`）與留言的「重試」（呼叫 `board.retryNotes()`）只在畫面內部處理，不列入 `buttonActions`。測試時用一個實作 `GitLabActions` 的假 responder 接在 view controller 後面，確認按鈕送出的 selector。
  - 清單 `GitLabListView`（`NSTableView` 包在捲動區）實作 `copy(_:)` → 拷貝選取單的連結；`keyDown` 的 Esc 呼叫 `onClose`。

- [ ] **Step 1: 寫失敗的測試**（離屏視窗，board 用假環境；pasteboard 用 `NSPasteboard(name: .init("SplexTests-\(UUID())"))`）
  - `testLayoutMatchesSpec`：工具列高 28；清單欄預設寬 340、最小 260、最大 480；詳細內容最小 320；`splitView.autosaveName == "SplexGitLabSplit"`。
  - `testToolbarTitleAndSummary`：標題 `GitLab · 我的單`；載入後摘要 `Task 2 · Issue 1 · 10:42 更新`；讀取中 `讀取中…` 且「重新整理」停用。
  - `testSectionsAndRows`：段標題 `TASK`、`ISSUE` 與張數；列的第一行用 `Typography.data`、第二行標題最多 2 行。
  - `testFreshRowIsBoldWithGrayDot`（D1）：有新動態的列標題是 `Typography.textEmphasized`，圓點是 `circle.fill`、顏色 `secondaryLabelColor`；語音名稱含「有新動態」。
  - `testSelectionUsesSystemRow`（D2）：選取列的 row view `isEmphasized == false`；不畫自訂卡片。
  - `testDetailFieldsAndEmptyStates`：byline、標籤／里程碑／期限小標只在有值時出現；沒有描述寫 `沒有描述。`；留言各狀態文字照 spec 4.5（`還沒有留言。`、`最近 100 筆動態裡沒有留言。`、`在瀏覽器看全部留言`、`讀取留言中…`）。
  - `testErrorStates`：從沒成功過的 `.tokenNotFound` → 置中說明、指令與「重新整理」；`.unreachable` → 多一顆「打開隱私權與安全性設定」並寫「› 區域網路」；之前成功過再失敗 → 保留清單，摘要是 `更新失敗：…（顯示 10:42 的資料）` 且前面有 FAIL 符號（`StatusBadge`、`.fail`）。
  - `testEmptyListMessage`：`沒有指派給你或你開的單。`；截斷時清單底部有 `只顯示最近更新的 100 張，其餘請到網頁查看。`
  - `testCopyActions`：`copySelectedPrompt()` 的剪貼簿內容等於 `GitLabPrompt.text(for:)`；`copySelectedLink()` 是 `webURL`；按鈕文字變 `已拷貝`，1.5 秒後還原（用可注入的計時或等待 expectation）。
  - `testOpenInBrowserUsesInjectedOpener`。
  - `testListCopyCommandCopiesLink`：清單為 first responder 時送 `copy(_:)` → 剪貼簿是連結。
  - `testArrowKeysSelectByUser`：方向鍵換選取呼叫 `select(_, byUser: true)`（新動態圓點消失），從 Task 段最後一張按 `↓` 跳到 Issue 段第一張（跳過段標題列）。
  - `testDetailScrollsToTopOnSelection`：捲到詳細內容底部後換選取，捲動位置回到頂端。
  - `testButtonsSendGitLabActions`：每顆選單動作按鈕的 `action` 都在 `buttonActions` 裡、`target == nil`；點「拷貝成 prompt」時接在後面的假 `GitLabActions` responder 收到 `copyGitLabPrompt(_:)`。
- [ ] **Step 2: 跑測試確認失敗**
- [ ] **Step 3: 實作三個檔案**（版面、字型與顏色照 spec 4.3～4.6 與 Global Constraints；`board.onChange` 時只更新變動的部分，不整個重建；相對時間在 `board` 的 `fetchedAt` 或重新顯示時重算）
- [ ] **Step 4: 跑測試確認通過**
- [ ] **Step 5: Commit**（`Feat(Views): Add the GitLab list and detail views`）

### Task 8: 接進內容區、主視窗、標題列與選單

**Files:**
- Modify: `UI/WorkspaceContentViewController.swift`、`UI/MainWindowController.swift`、`UI/MainMenu.swift`
- Test: `Tests/SplexTests/GitLabCoverTests.swift`（新）、`Tests/SplexTests/MainMenuShortcutTests.swift`、`Tests/SplexTests/MenuCoverageTests.swift`

**Interfaces:**
- Consumes: `GitLabViewController`、`GitLabActions`、`GitLabViewController.buttonActions`（Task 7）；`GitLabBoard`、`GitLabEnvironment`、`GitLabPreferences.didChange`（Task 2、6）。
- Produces:
  - `WorkspaceContentViewController`：`init(..., gitLab: GitLabBoard)` 新參數；`var isShowingGitLab: Bool { get }`、`func setGitLabVisible(_ visible: Bool)`、`func toggleGitLab()`、`var onGitLabVisibilityChange: (() -> Void)?`
  - `MainWindowController`：`init(..., gitLab: GitLabBoard? = nil)`（nil 時用 `GitLabBoard(environment: .live)`）；`@objc func toggleGitLab(_:)`、`refreshGitLab(_:)`、`openGitLabItemInBrowser(_:)`、`copyGitLabLink(_:)`、`copyGitLabPrompt(_:)`；工具列識別碼 `Splex.gitLab`。
  - `MainMenu`：「顯示方式」在「Git 歷史」下面加子選單「GitLab」，項目、快捷鍵與啟用條件照 spec 4.1 的表。

- [ ] **Step 1: 寫失敗的測試**（`GitLabCoverTests` 照 `AttentionWhileCoveredTests` 建 `MainWindowController`，board 用假環境並設定好網址；假 transport 立即回應）
  - `testToolbarButtonOnlyWhenConfigured`：沒有網址時工具列沒有 `Splex.gitLab`；post `didChange` 設好網址後出現在 Git 歷史項目左邊；再清空就移除。
  - `testToggleCoversColumnAndTerminal`：`⌃⌘G`（呼叫 `toggleGitLab(_:)`）後 `isTerminalCovered == true`、任務列被蓋住（column 隱藏）、Tab 列收起；沒有選取任何 Workspace 時也能打開。
  - `testUnderlyingViewsHiddenWhileShowing`：底下是審閱中與 Git 歷史開著兩種情況，GitLab 開著時 `terminalChrome`、`gitHistory.view`、`review.view` 都隱藏；關掉後依原狀態顯示，任務狀態仍是 `.reviewing`。
  - `testKeyEquivalentsGoToGitLabNotReview`：審閱中開 GitLab，送 `⌘↩` 與 `⌘R` 的 `keyDown` 事件給 `window.performKeyEquivalent` → `content.review.onAction` 沒收到 `.pasteFeedback`、審閱的重新整理沒被觸發；GitLab 的 `openURL` 與清單請求有被呼叫。
  - `testRevealClosesGitLabAndFocusesTerminal`（Review Focus 5）：GitLab 開著時 `reveal(sessionID)` → GitLab 關閉、first responder 是那個終端機的 surface view。
  - `testOpenSSHClosesGitLab`、`testNewWorkspaceAndNewTaskCloseGitLab`（D3：在 `newWorkspace(_:)`、`newTask(_:)` 開頭關掉）。
  - `testEnteringReviewClosesGitLab`：選取中 Workspace 的任務由 `.working` 轉 `.reviewing`（經 `tasks.onChange`）→ GitLab 關閉；切換到本來就在審閱的 Workspace → GitLab 保持開著且焦點不被 `review.focus()` 搶走。
  - `testOptionCommandGWhileGitLabOpen`：底下 Git 歷史關著 → 按後 GitLab 關、Git 歷史開；底下本來開著 → GitLab 關、Git 歷史仍開。
  - `testWindowEscapeClosesGitLabFirst`：Git 歷史在下、焦點在 Sidebar，呼叫 `cancelOperation(_:)` → GitLab 關、Git 歷史仍開；焦點回終端機的規則照舊。
  - `testSwitchingWorkspaceKeepsGitLabOpen`：從 Sidebar 選另一個 Workspace → 仍開著。
  - `testButtonStatesAndMenuChecks`：開著時 GitLab 按鈕呈開啟樣式、選單項目打勾；Git 歷史按鈕在被蓋住時不亮。
  - `testURLChangeResetsBoard`：開著時改成另一個網址 → `board.reset()` 後立刻重新整理；清空 → 關閉。
  - `MainMenuShortcutTests.testGitLabSubmenu`：子選單位置、標題、快捷鍵（`⌃⌘G`、`⌘R`、`⌘↩`、無、`⌥⌘C`）。
  - `MenuCoverageTests.testEveryOnScreenActionHasMenuEquivalent`：把 `GitLabViewController.buttonActions` 加進 `onScreen`。
  - `testMenuValidation`：沒網址時全部停用；開著且讀取中時「重新整理」停用；沒有選取時三個動作停用。
- [ ] **Step 2: 跑測試確認失敗**
- [ ] **Step 3: 實作 `WorkspaceContentViewController`**
  - GitLab 檢視加在 `container` 上、約束和 column 相同；開著時 `column.isHidden = true`。
  - `isTerminalCovered`：`isShowingGitLab` 為 true 時直接回 true（放在 `guard let workspaceID` 之前）。
  - `reloadGitHistory()`：`gitHistory.view.isHidden = !visible || isShowingGitLab`；`terminalChrome?.isHidden` 也算進 `isShowingGitLab`；開著 GitLab 時不呼叫 `gitHistory.focusCommitList()`。
  - `reloadReview(for:)`：`review.view.isHidden = !isReviewing || isShowingGitLab`；`terminalChrome?.isHidden = isShowingGitHistory || isReviewing || isShowingGitLab`；開著 GitLab 時不呼叫 `review.focus()`（`reviewLoadedTaskID` 照常更新）。
  - `setGitLabVisible`：改變時呼叫 `reload()`、`reportCoverageChange()`、`onGitLabVisibilityChange`；打開時 `board.refresh()` 並 `focusList()`；關閉時 `board.cancelAll()` 並 `focusActiveTerminal(force: true)`。
- [ ] **Step 4: 實作 `MainWindowController` 與 `MainMenu`**
  - 工具列：`toolbarDefaultItemIdentifiers` 在 `gitHistoryToolbarItem` 前加 `Splex.gitLab`；項目 `label = "GitLab 清單"`、`toolTip = "GitLab 清單（⌃⌘G）"`、`action = #selector(toggleGitLab(_:))`、`isBordered = false`、`autovalidates = false`，圖示 `list.bullet.rectangle`（用既有的 `toolbarImage(symbol:description:isHighlighted:)`）。存在與否用 `updateGitLabItemPresence()`（照 `updateBrandVisibility` 的移除／插入，插入索引取 Git 歷史項目的位置）；視窗建立時與 `GitLabPreferences.didChange` 時呼叫。
  - `updateGitHistoryButton()` 的 `isOn` 改成 `content.isShowingGitHistory && !content.isShowingGitLab`；新增 `updateGitLabButton()`，由 `content.onGitLabVisibilityChange` 呼叫。
  - `cancelOperation`：先判斷 `content.isShowingGitLab`。
  - `toggleGitHistory`：GitLab 開著時先 `setGitLabVisible(false)`，Git 歷史沒開才 `setGitHistoryVisible(true)`；否則照舊 toggle。
  - `uncoverAndFocusTerminal`：第一行 `content.setGitLabVisible(false)`。`newWorkspace(_:)`、`newTask(_:)` 開頭也關。
  - `tasks.onChange`：記住上一輪「選取中 Workspace 的任務是否在審閱」，由 false 變 true 時 `content.setGitLabVisible(false)`。
  - 觀察 `GitLabPreferences.didChange`：`board.reset()`、`updateGitLabItemPresence()`；網址變 nil 且開著 → 關閉；改成另一個且開著 → `board.refresh()`。
  - `MainWindowController` 宣告遵守 `GitLabActions`，五個 action 轉呼叫 `content` 的 GitLab 檢視；`validateMenuItem` 依 spec 4.1 的啟用條件，`toggleGitLab` 開著時 `state = .on`。
  - `MainMenu`：「顯示方式」的 Git 歷史下面加子選單（`GitLab`），快捷鍵 `⌃⌘G`（`[.command, .control]`、`"g"`）、`⌘R`、`⌘↩`（`"\r"`、`[.command]`）、拷貝連結無、`⌥⌘C`（`"c"`、`[.command, .option]`）。
- [ ] **Step 5: 跑測試確認通過**（`GitLabCoverTests`、`MainMenuShortcutTests`、`MenuCoverageTests`、`AttentionWhileCoveredTests`、`GitHistoryViewTests`、`ReviewFeedbackFlowTests`、`SSHOpenTests`、`MainWindowLayoutTests`）
- [ ] **Step 6: Commit**（`Feat(Views): Open the GitLab list over the content area`）

## 階段六：設定

### Task 9: 設定視窗的 GitLab 組

**Files:**
- Create: `UI/GitLabSettingsRow.swift`
- Modify: `UI/SettingsWindowController.swift`
- Test: `Tests/SplexTests/GitLabSettingsTests.swift`

**Interfaces:**
- Consumes: `GitLabPreferences`、`GitLabTokenReading`（Task 2、3）。
- Produces: `SettingsWindowController.init(..., gitLabPreferences: GitLabPreferences = GitLabPreferences(), gitLabTokenReader: any GitLabTokenReading = GitLabTokenReader())`；`@MainActor final class GitLabSettingsRow { init(preferences: GitLabPreferences, tokenReader: any GitLabTokenReading); let label: NSTextField; let field: NSTextField; let statusLine: NSTextField; let recheckButton: NSButton; func commit(); func recheck() async }`

- [ ] **Step 1: 寫失敗的測試**
  - `testFieldWidthAndPlaceholder`：寬約 300pt、placeholder `https://gitlab.example.com`；位置在「系統通知」那組之後，組上方 `topPadding == Spacing.gutter`。
  - `testStatusLines`：依序驗證 spec 7 的全部狀態行文字：空白、格式錯誤、ATS 提示、讀得到、讀不到（找不到這筆）、讀不到（鑰匙圈可能已鎖定）。
  - `testInvalidInputKeepsTextAndDoesNotSave`：輸入 `ftp://x` 後 commit → 輸入框文字不變、`preferences.baseURL` 不變、沒有 post `didChange`。
  - `testValidInputSavesAndChecksToken`：commit 後儲存、post `didChange`、token reader 被呼叫一次。
  - `testOpeningWindowDoesNotReadToken`：`showWindow` 不呼叫 token reader；「重新檢查」才呼叫。
- [ ] **Step 2: 跑測試確認失敗**
- [ ] **Step 3: 實作**（照既有 `NSGridView` 的寫法加一組：`[label, field]`、`[empty, statusLine＋recheckButton]`；離開輸入框或 Return 時 `commit()`）
- [ ] **Step 4: 跑測試確認通過**（再加跑 `CommandFinishSettingsTests` 確認既有設定沒壞）
- [ ] **Step 5: Commit**（`Feat(Views): Add the GitLab setting`）

## 階段七：文件與驗收

### Task 10: 文件

**Files:**
- Modify: `DESIGN.md`、`README.md`、`PRODUCT.md`、`Docs/KNOWN_ISSUES.md`

- [ ] **Step 1: 照 spec 11 更新**
  - DESIGN.md：標題列按鈕清單加入 GitLab；Components 加「GitLab 檢視」（工具列、清單列、新動態灰色圓點、詳細內容段落、錯誤狀態）；The Cover Rule 改成「跳轉（reveal）一律先離開審閱、Git 歷史與 GitLab 再交焦點」並列入 GitLab 檢視；Failure Red 的用途加上「GitLab 更新失敗」；選單「顯示方式 › GitLab」。
  - README、PRODUCT.md：功能說明與設定方式（設定視窗的網址、Keychain 的 `gitlab-token` 與建立指令）。不寫公司的 IP、專案或同事名字。
  - `Docs/KNOWN_ISSUES.md`：spec 11 的九條已知限制。
- [ ] **Step 2: 檢查** `grep -n '192\.168\.105\|microgrid\|Walker' DESIGN.md README.md PRODUCT.md Docs/KNOWN_ISSUES.md` 沒有結果。
- [ ] **Step 3: Commit**（`Docs(Project): Describe the GitLab list`）

### Task 11: 全套測試與實機驗收（主線執行，不派子代理）

- [ ] **Step 1: 全套測試**：去掉 `-only-testing` 跑整個 `SplexTests`，預期 0 失敗（`GitLabLiveCheckTests` 為 skipped）。
- [ ] **Step 2: 實機驗收** spec 10 的 1～6 項，照 `splex-ui-verification` 的驗收版做法（改名、透明、拍完就關），結果與截圖路徑寫進 SDD ledger。不修改、不刪除使用者 Keychain 的 `gitlab-token`。
- [ ] **Step 3: 回報使用者**：測試數字、驗收結果、spec 12 第 1～8 項實測的答案；push 等使用者決定。
