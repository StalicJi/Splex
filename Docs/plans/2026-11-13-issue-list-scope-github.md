# 我的單：依 Workspace 篩選與 GitHub 來源實作計畫

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 清單跟著 Sidebar 選取的 Workspace（作用中終端機目錄的 `origin`）只顯示那個專案的單，並新增 GitHub 來源（`gh auth token`），標題列寫「來源＋專案」。

**Architecture:** 邏輯放在 `Workspace/`：`GitRemote` 正規化 remote、`IssueScopeResolver` 把位置變成範圍、`IssueProvider` 讓 `GitLabBoard` 不分來源（GitLab／GitHub 各一個 board），篩選與選取住在 board（spec S10）。畫面 `GitLabViewController` 持有 resolver 與兩個 board，依範圍顯示清單或說明；`WorkspaceContentViewController.reload()` 把位置交給它；主視窗的選單只問它。

**Tech Stack:** Swift 6（嚴格並行）、AppKit、`URLSession`、`Process`、XCTest、Xcode synchronized groups（新檔不必改 `project.pbxproj`）。

**Spec:** `Docs/specs/2026-11-13-issue-list-scope-github-design.md`（commit `fd83f57`；以下以「spec 5.4」引用章節）。沒提到的行為照 `Docs/specs/2026-11-11-gitlab-assigned-list-design.md`（「GitLab spec」）。

## Global Constraints

- 測試指令（`<類別>` 換成測試類別；多個就重複 `-only-testing`）：
  `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer && xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' test -only-testing:SplexTests/<類別>`
- 部署目標 macOS 13：**不把帶 typed throws 的 closure 存進屬性、Optional 或陣列**；注入點用 protocol，protocol 方法可以寫 `async throws(GitLabError)`；`do/catch` 要拿到型別時寫 `do throws(GitLabError)`。不用 `NSToolbarItem.isHidden`。
- spec 拍板的數值：git 逾時 5 秒、`ssh -G` 逾時 2 秒、`gh` 逾時 5 秒、範圍待定 300ms；GitHub API `https://api.github.com`、網頁 `https://github.com`、header `Authorization: Bearer <token>`、`Accept: application/vnd.github+json`、`X-GitHub-Api-Version: 2022-11-28`；清單 `per_page=100` 各 1 頁；留言顯示 5 則；GitHub host 集合 `github.com`、`ssh.github.com`（`www.` 由解析去掉）；gh 路徑依序 `/opt/homebrew/bin/gh`、`/usr/local/bin/gh`、`/opt/local/bin/gh`，參數 `auth token --hostname github.com`，環境只有 `HOME` 與 `PATH=/usr/bin:/bin`；UserDefaults key `SplexGitHubEnabled`（Bool）、`SplexGitHubSeen`（`[String: Double]`）、`SplexGitHubSeenBaseline`（Bool）、`SplexGitHubSeenOwner`（Int，記下已讀紀錄屬於哪個 GitHub 帳號 id）；GitLab 的 key 不變。
- 使用者看到的文字一律照 spec 原文（4.1～4.6、6、7 節）；程式碼註解與文字用繁體中文（台灣用語）；簡單函式不寫註解，商業規則要寫為什麼。
- DESIGN.md：數字、時間、`#編號`、`host/路徑`、stderr 用 `Typography.data`；說明文字用 `Typography.text`＋`secondaryLabelColor`；不用彩色；FAIL 符號經 `StatusBadge`。
- **單元測試不連網路、不讀 Keychain、不執行 `gh`、`git`、`ssh`、`/usr/bin/security`。** 例外只有 `ProcessRunnerTests` 跑 `/usr/bin/env`、`/bin/echo` 這類無害指令。token 用假字串 `test-token-not-real`，並驗證錯誤的 `message` 不含它。UserDefaults 一律 `UserDefaults(suiteName: "SplexTests-\(UUID())")`，tearDown `removePersistentDomain(forName:)`。不呼叫 `setenv`／`unsetenv`。
- `GitHubLiveCheckTests`（Task 7）沒有 `SPLEX_LIVE_GITHUB=1` 時 `XCTSkip`；只有主線帶 `TEST_RUNNER_SPLEX_LIVE_GITHUB=1` 執行，子代理不設這個變數、不執行 `gh`。
- 每個 task 的 commit 只 `git add` 自己的檔案（`.superpowers/` 不要加）；訊息格式 `Type(Scope): Subject`（Header ≤72 字元），空一行後 body 編號條列、每行句號結尾，空一行後 `Co-Authored-By: Claude <實際模型> <noreply@anthropic.com>`。在 main 上 commit，不開分支、不 push、不用 `git stash`。
- 開始改程式前、每次 xcodebuild 與 commit 前，用 ListAgents 確認沒有其他 splex session 在改同一批檔案；有的話先 SendMessage 協調。

## Review Focus

1. **Sidebar 快速連切三個 Workspace，第一個的 git 最慢回來**：畫面停在最後選的那個，第一個的結果不會蓋上來；待定期間 ⌘↩／⌥⌘C 停用。→ Task 8 `testStaleScopeResultIsNotApplied`、`testPendingScopeDisablesActions`。
2. **git 輸出的 remote 帶換行、帳密或大寫**（`https://User:pw@GitHub.com/StalicJi/Splex.git\n`）：正規化成 `github.com` + `StalicJi/Splex`，帳密不進任何欄位。→ Task 1 `testHTTPSWithCredentialsAndNewline`。
3. **重新整理後原選取的單被關掉**：新選取只在同一個專案裡找，不會跳到別的專案的單，詳細內容也不會抓那張的留言。→ Task 5 `testRefreshNeverSelectsOtherProject`。
4. **GitHub `/issues` 回應少了 `repository` 物件、`labels` 混字串與物件、`user` 是 null**：那一筆照樣出現，專案路徑取自 `repository_url`，作者寫「已刪除的使用者」。→ Task 7 `testLenientFields`。
5. **使用者清空 GitLab 網址，但 GitHub 還勾著、正在看 splex**：清單不關，範圍不變；切到 l1-ems 時改顯示「不是 GitHub，也還沒設定 GitLab 網址」。→ Task 9 `testClearingGitLabKeepsListOpenWhenGitHubEnabled`。

---

## 階段一：純邏輯

### Task 1: `GitRemote` 解析與 `ProcessRunning` 環境變數

**Files:**
- Create: `Workspace/GitRemote.swift`
- Modify: `Workspace/ProcessRunner.swift`、`Workspace/GitLabTokenReader.swift`（呼叫點）
- Test: `Tests/SplexTests/GitRemoteTests.swift`（新）、`Tests/SplexTests/ProcessRunnerTests.swift`、`Tests/SplexTests/GitLabTokenReaderTests.swift`（假執行器跟著協定改）

**Interfaces:**
- Produces:
  - `struct GitRemote: Equatable, Sendable { let host: String; let path: String; let isSSH: Bool; static func parse(_ remote: String) -> GitRemote? }`：`host` 小寫、去 port、去使用者與密碼、去開頭 `www.`（IPv6 去掉方括號）；`path` 保留原大小寫，去前後空白與換行、去開頭與結尾 `/`、去結尾 `.git`；`isSSH` 在 scp 式（`git@host:path`）與 `ssh://` 時為 true。`file://`、本機絕對或相對路徑、空字串、沒有路徑的網址回 nil。
  - `protocol ProcessRunning` 的需求改成 `func run(_ executable: URL, _ arguments: [String], environment: [String: String]?, timeout: Duration) async throws -> ProcessResult`（nil 表示繼承 App 的環境）；在 protocol extension 保留 `run(_:_:timeout:)`，轉呼叫 `environment: nil`。

- [ ] **Step 1: 寫失敗的測試**
  - `GitRemoteTests`：
    - `testHTTPS`：`https://github.com/StalicJi/Splex.git` → `("github.com", "StalicJi/Splex", isSSH: false)`。
    - `testHTTPSWithCredentialsAndNewline`：`"https://User:pw@GitHub.com/StalicJi/Splex.git\n"` → host `github.com`、path `StalicJi/Splex`，`String(describing:)` 不含 `pw`。
    - `testSCPStyle`：`git@10.0.0.5:group/sub/proj.git` → `("10.0.0.5", "group/sub/proj", true)`。
    - `testSSHWithPort`：`ssh://git@ssh.github.com:443/o/r.git` → `("ssh.github.com", "o/r", true)`。
    - `testSSHAlias`：`git@github.com-work:o/r` → host `github.com-work`、`isSSH == true`。
    - `testWWWAndTrailingSlash`：`https://www.github.com/o/r.git/` → `("github.com", "o/r", false)`。
    - `testGitProtocol`：`git://host/a/b.git` → `("host", "a/b", false)`。
    - `testIPv6`：`ssh://git@[::1]:2222/a/b` → host `::1`。
    - `testSubgroupKeepsCase`：`https://host/Group/Sub/Proj` → path `Group/Sub/Proj`。
    - `testUnparsable`：`file:///tmp/r`、`/Users/x/repo`、`../repo`、`""`、`"???"`、`https://host` → nil。
  - `ProcessRunnerTests`：
    - `testEnvironmentIsReplacedWhenGiven`：`/usr/bin/env`、`environment: ["HOME": "/tmp/h", "PATH": "/usr/bin:/bin"]` → 輸出只有這兩行（排序後比對）。
    - `testNilEnvironmentInherits`：`/usr/bin/env`、`environment: nil` → 輸出含 `PATH=`。
- [ ] **Step 2: 跑 `GitRemoteTests`、`ProcessRunnerTests` 確認失敗**（編譯失敗：找不到 `GitRemote`、`run(_:_:environment:timeout:)`）。
- [ ] **Step 3: 實作** `GitRemote.parse`（有 `://` 用 `URLComponents`；沒有時符合 `[user@]host:path` 且 host 不含 `/` 才算 scp 式）；`ProcessRunner` 在 `environment != nil` 時設 `process.environment`。`GitLabTokenReader` 與 `GitLabTokenReaderTests` 的假執行器改成實作新需求（行為不變）。
- [ ] **Step 4: 跑 `GitRemoteTests`、`ProcessRunnerTests`、`GitLabTokenReaderTests` 確認通過。**
- [ ] **Step 5: Commit** `Feat(Workspace): Parse git remotes and pass process environments`

### Task 2: 範圍判斷 `IssueScopeResolver`

**Files:**
- Create: `Workspace/IssueScope.swift`
- Test: `Tests/SplexTests/IssueScopeTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `GitRemote`、`ProcessRunning`；既有 `GitCommandRunner`、`GitError`。
- Produces:
  - `enum IssueSource: Equatable, Sendable { case gitLab, gitHub }`（放這個檔案；spec 5.1 寫在 `IssueProvider.swift`，放這裡是因為範圍先用到，Task 3 不再重複定義）。
  - `struct IssueLocation: Equatable, Sendable { let directory: String?; let isSSHPane: Bool }`
  - `enum IssueScope: Equatable`：spec 5.4 的 11 個 case，名稱照抄（`noWorkspace`、`resolving`、`project(IssueSource, path: String)`、`sshPane`、`notRepository`、`noOrigin`、`gitUnavailable`、`unsupportedHost(host:path:)`、`gitHubDisabled(path:)`、`unparsableOrigin(String)`、`failed(reason:)`）。
  - `struct IssueScopeSettings: Equatable, Sendable { let gitLabBaseURL: URL?; let isGitHubEnabled: Bool }`
  - `enum OriginLookup: Equatable, Sendable { case url(String), notRepository, noOrigin, gitUnavailable, failed(String) }`
  - `protocol IssueLocationProbing: Sendable { func origin(of directory: String) async -> OriginLookup; func sshHostname(for host: String) async -> String? }`
  - `struct IssueLocationProbe: IssueLocationProbing`（正式版）：目錄不存在 → `.notRepository`；`GitCommandRunner().run(["remote", "get-url", "origin"], in:)` 外加 5 秒逾時（逾時取消 Task，回 `.failed("逾時")`）；`static func lookup(from error: GitError) -> OriginLookup`（`notARepository` → `.notRepository`；`gitNotFound` → `.gitUnavailable`；`commandFailed` 含 `No such remote` → `.noOrigin`，否則 `.failed(stderr 第一行)`）。`ssh -G <host>` 用 `ProcessRunner`（`/usr/bin/ssh`，環境為 App 環境加 `LC_ALL=C`，逾時 2 秒），`static func hostname(fromSSHConfig output: String) -> String?` 取 `hostname ` 開頭那行並小寫；失敗回 nil。
  - `@MainActor final class IssueScopeResolver { init(probe: any IssueLocationProbing); func scope(for location: IssueLocation, settings: IssueScopeSettings) async -> IssueScope; func cachedScope(for location: IssueLocation, settings: IssueScopeSettings) -> IssueScope?; func clearCache(for location: IssueLocation); static func scope(for remote: GitRemote, resolvedHost: String, settings: IssueScopeSettings) -> IssueScope }`
    - `scope(for:settings:)`：spec 5.4 步驟 1～8；同一個目錄的 origin 查詢進行中時共用同一個 Task；快取規則照 spec 5.4（只快取 `.url`、`.notRepository`、`.noOrigin`；`ssh -G` 依 host 快取成功結果）。
    - `cachedScope`：不執行任何程式，用快取算範圍；沒有快取回 nil（設定變更時重算用，spec 7）。
    - `clearCache`：清掉該目錄的 origin 快取與對應 host 的 `ssh -G` 快取。
    - 靜態 `scope(for:resolvedHost:settings:)`：GitHub 集合判斷、GitLab host 比對（不分大小寫、不比 port）、GitLab 網址有路徑前綴且 remote 非 SSH 時從 path 去掉前綴。

- [ ] **Step 1: 寫失敗的測試** `IssueScopeTests`（用假的 `IssueLocationProbing`，記錄呼叫次數，可以設成延遲回應）：
  - `testNoDirectoryAndSSHPaneRunNothing`：`directory: nil` → `.noWorkspace`；`isSSHPane: true` → `.sshPane`；兩者 probe 呼叫次數 0。
  - `testLookupResults`：probe 回 `.notRepository`／`.noOrigin`／`.gitUnavailable`／`.failed("fatal: detected dubious ownership")` → 對應 case，`.failed(reason:)` 帶原字串。
  - `testUnparsableOrigin`：`.url("/Users/x/repo")` → `.unparsableOrigin("/Users/x/repo")`。
  - `testGitHubEnabledAndDisabled`：`https://github.com/StalicJi/Splex.git`，`isGitHubEnabled` true → `.project(.gitHub, path: "StalicJi/Splex")`；false → `.gitHubDisabled(path: "StalicJi/Splex")`。
  - `testSSHAliasResolvesToGitHub`：`git@github.com-work:o/r`，probe 的 `sshHostname` 回 `github.com` → `.project(.gitHub, path: "o/r")`。
  - `testGitLabHostMatch`：設定 `http://10.0.0.5`；`git@10.0.0.5:g/p.git` → `.project(.gitLab, path: "g/p")`；`https://gitlab.com/g/p` → `.unsupportedHost(host: "gitlab.com", path: "g/p")`；設定為 nil 時 `git@10.0.0.5:g/p` → `.unsupportedHost`。
  - `testGitLabAliasResolvedBySSH`：設定 `http://gitlab.corp`，remote `git@corp-alias:g/p`，`sshHostname` 回 `gitlab.corp` → `.project(.gitLab, ...)`；回 nil → `.unsupportedHost(host: "corp-alias", ...)`。
  - `testGitLabPathPrefixStripped`：設定 `https://host/gitlab`，remote `https://host/gitlab/g/p.git` → path `g/p`；SSH remote `git@host:g/p` → path `g/p`。
  - `testCacheRules`：同目錄第二次 → origin 呼叫 1 次；`.failed` 不快取（第二次再呼叫）；`clearCache` 後再呼叫；`cachedScope` 在沒快取時回 nil、不呼叫 probe。
  - `testConcurrentSameDirectoryShareOneQuery`：同時兩個 `scope(for:)` → origin 呼叫 1 次。
  - `testLookupFromGitError`：`IssueLocationProbe.lookup(from:)` 四種 `GitError` 的對應；`hostname(fromSSHConfig:)` 從多行輸出取出 `hostname GitHub.com` → `github.com`。
- [ ] **Step 2: 跑 `IssueScopeTests` 確認失敗。**
- [ ] **Step 3: 實作** `IssueScope.swift`。
- [ ] **Step 4: 跑 `IssueScopeTests` 確認通過。**
- [ ] **Step 5: Commit** `Feat(Workspace): Resolve the issue scope from the active directory`

### Task 3: `IssueProvider`、transport header 與 `GitLabItem` 新欄位

**Files:**
- Create: `Workspace/IssueProvider.swift`
- Modify: `Workspace/GitLabClient.swift`、`Workspace/GitLabModels.swift`
- Test: `Tests/SplexTests/GitLabClientTests.swift`、`Tests/SplexTests/GitLabModelsTests.swift`、`Tests/SplexTests/GitLabTestSupport.swift`（fixture 與假 transport）

**Interfaces:**
- Consumes: Task 2 的 `IssueSource`。
- Produces:
  - `protocol IssueProvider: Sendable { func currentUser() async throws(GitLabError) -> GitLabUser; func openItems() async throws(GitLabError) -> GitLabItemList; func recentNotes(for item: GitLabItem) async throws(GitLabError) -> GitLabNotes }`
  - `protocol GitLabTransport: Sendable { func get(_ url: URL, headers: [String: String]) async throws -> GitLabResponse }`；`URLSessionGitLabTransport` 照 headers 設定，不再自己寫 `PRIVATE-TOKEN`，不清掉預設 `User-Agent`。
  - `GitLabClient: IssueProvider`（init 不變）；送出 `["PRIVATE-TOKEN": token]`；清單請求多帶 `order_by=updated_at`、`sort=desc`（spec 5.6）。
  - `GitLabItem` 加 `let source: IssueSource`、`let projectPath: String`；`projectURL` 從計算屬性改成 `let projectURL: URL?`（GitLab 解析時從 `web_url` 的 `/-/` 前面取）。`projectPath`：`references.full` 的最後一個 `#` 前面；沒有時從 `web_url` 的 `/-/` 前面去掉 GitLab base 網址（含路徑前綴）。`GitLabDecoding.items(from:baseURL:)` 多一個 `baseURL` 參數供 fallback。
  - 測試支援：`GitLabTestFixtures.item(...)` 加 `source: IssueSource = .gitLab`、`projectPath: String = "group/web"`；`GitLabFakeTransport` 記下每個 key 最後一次的 `headers` 與 `URL`（`lastHeaders(_ key:)`、`lastURL(_ key:)`）。

- [ ] **Step 1: 寫失敗的測試**
  - `GitLabClientTests.testListRequestsSortByUpdatedAt`：兩個清單請求的 query 含 `order_by=updated_at` 與 `sort=desc`。
  - `GitLabClientTests.testSendsOnlyPrivateTokenHeader`：`lastHeaders("issues") == ["PRIVATE-TOKEN": "test-token-not-real"]`。
  - `GitLabModelsTests.testProjectPathAndURL`：`references.full = "microgrid/PJ1/l1-ems#68"`、`web_url = "http://h/microgrid/PJ1/l1-ems/-/work_items/68"` → `projectPath == "microgrid/PJ1/l1-ems"`、`projectURL == http://h/microgrid/PJ1/l1-ems`、`source == .gitLab`。
  - `GitLabModelsTests.testProjectPathFallbackStripsBasePrefix`：沒有 `references`、base `http://h/gitlab`、`web_url = "http://h/gitlab/g/p/-/issues/3"` → `projectPath == "g/p"`。
- [ ] **Step 2: 跑 `GitLabClientTests`、`GitLabModelsTests` 確認失敗。**
- [ ] **Step 3: 實作**；把所有建立 `GitLabItem` 的地方補齊新欄位（含 fixture）。
- [ ] **Step 4: 跑 `GitLabClientTests`、`GitLabModelsTests`、`GitLabBoardTests`、`GitLabViewTests` 確認通過（GitLab 其他行為不變）。**
- [ ] **Step 5: Commit** `Refactor(Workspace): Add IssueProvider and per-client request headers`

## 階段二：board 與清單

### Task 4: 清單拿掉專案分組

**Files:**
- Modify: `Workspace/GitLabSections.swift`、`UI/GitLabListView.swift`
- Test: `Tests/SplexTests/GitLabSectionsTests.swift`、`Tests/SplexTests/GitLabViewTests.swift`

**Interfaces:**
- Produces: `struct GitLabSection: Equatable, Sendable { let kind: GitLabItemKind; let items: [GitLabItem] }`；`GitLabSections.make(_ items: [GitLabItem]) -> [GitLabSection]`（類型排序、段內新到舊，照 9d59857 之前）；保留 `GitLabSections.shortReference(of:)`；刪除 `GitLabProjectGroup`、`projectName(of:)`。清單表格的語音名稱改「我的單」。

- [ ] **Step 1: 改測試**：`GitLabSectionsTests` 刪掉分組與 `projectName` 的測試，保留 `shortReference`；`GitLabViewTests` 的 `testSectionsAndRows` 改成 `numberOfRows == 5`（兩個段標題＋三張單），單列 `#1` 的左緣和段標題文字左緣對齊（不縮排），段標題右側張數仍和時間右緣對齊；刪掉專案列的斷言；新增 `testListAccessibilityLabel`：`table.accessibilityLabel() == "我的單"`。
- [ ] **Step 2: 跑 `GitLabSectionsTests`、`GitLabViewTests` 確認失敗。**
- [ ] **Step 3: 實作**：拿掉 `Row.project`、`GitLabProjectCell`、`itemIndent`、`projectIconWidth`。
- [ ] **Step 4: 跑 `GitLabSectionsTests`、`GitLabViewTests` 確認通過。**
- [ ] **Step 5: Commit** `Refactor(Views): Drop the project rows from the issue list`

### Task 5: board 依來源取值、篩選與選取住在 board

**Files:**
- Modify: `Workspace/GitLabBoard.swift`、`Workspace/GitLabSeenStore.swift`；呼叫點機械式改名：`UI/GitLabViewController.swift`、`UI/MainWindowController.swift`、`UI/WorkspaceContentViewController.swift`
- Test: `Tests/SplexTests/GitLabBoardTests.swift`、`Tests/SplexTests/GitLabSeenStoreTests.swift`、`Tests/SplexTests/GitLabTestSupport.swift`

**Interfaces:**
- Consumes: Task 2 `IssueSource`；Task 3 `IssueProvider`、`GitLabTransport`；Task 4 `GitLabSections`。
- Produces:
  - `struct GitLabEnvironment { var source: IssueSource; var isEnabled: () -> Bool; var apiBaseURL: () -> URL?; var webBaseURL: () -> URL?; var tokenReader: any GitLabTokenReading; var makeTransport: @Sendable () -> any GitLabTransport; var makeProvider: @Sendable (URL, String, any GitLabTransport) -> any IssueProvider; var seenStore: GitLabSeenStore; var refetchesUserEachRefresh: Bool; var now: () -> Date; static var liveGitLab: GitLabEnvironment }`（`liveGitLab` 取代 `live`；GitHub 版在 Task 7）。
  - `GitLabSeenStore.init(defaults: UserDefaults = .standard, keys: Keys = .gitLab)`；`struct Keys { let seen: String; let baseline: String; let owner: String?; static let gitLab = Keys(seen: "SplexGitLabSeen", baseline: "SplexGitLabSeenBaseline", owner: nil); static let gitHub = Keys(seen: "SplexGitHubSeen", baseline: "SplexGitHubSeenBaseline", owner: "SplexGitHubSeenOwner") }`；`reconcile(with:ownerID:)`：有 owner key 且記下的 id 和 `ownerID` 不同時先清掉再建基準。
  - `GitLabBoard`：
    - `var source: IssueSource`、`var isEnabled: Bool`、`var webBaseURL: URL?`（取代 `isConfigured`、`baseURL`）。
    - `enum Visibility: Equatable { case all, project(String), hidden }`；`private(set) var visibility: Visibility = .all`；`func setVisibility(_ visibility: Visibility)`。`.all` 只給既有測試與接線前的預設，Task 8 之後畫面只設 `.project` 或 `.hidden`。
    - `var visibleItems: [GitLabItem]`、`var visibleSections: [GitLabSection]`；`Snapshot` 改存 `items: [GitLabItem]`（拿掉 `sections`）。
    - `selectedItem` 只回可見的單；`selectionAfterRefresh`、`loadNotesIfNeeded` 只看可見的單；`setVisibility` 改變時：原選取可見就留著，否則選可見清單第一張（不算已讀），沒有可見的單時為 nil；只有選取改變才抓留言。
    - `refresh()`、`loadNotesIfNeeded()` 的前提改成 `isEnabled`；client 由 `makeProvider(apiBaseURL, token, transport)` 建立。
    - `refetchesUserEachRefresh` 為 true 時每次 refresh 都抓 `/user`，並把 `me?.id` 傳給 `seenStore.reconcile(with:ownerID:)`。
    - `func clearData()`：取消進行中的請求，`state = .idle`、清 `me`、清留言快取、選取 nil；不清已讀紀錄、保留 `visibility`（spec 7 第 2 點）。`reset()` 照舊（含清已讀），也保留 `visibility`。

- [ ] **Step 1: 寫失敗的測試**
  - `GitLabBoardTests.testVisibilityFiltersSectionsAndSelection`：兩個專案各兩張；`setVisibility(.project("group/b"))` 後 `visibleSections` 只有 b 的單、`selectedItem` 是 b 最新那張；`.hidden` 後 `selectedItem == nil`、`visibleSections` 為空。
  - `testProjectMatchIsCaseInsensitive`：`.project("GROUP/B")` 也對得到 `group/b`。
  - `testRefreshNeverSelectsOtherProject`：選 b 的第二張，重新整理後它不見了 → 選取是 b 的另一張，不是 a 的；b 全部不見 → nil，且沒有對 a 的單發留言請求。
  - `testSwitchingVisibilityLoadsNotesOnlyOnSelectionChange`：同一個 visibility 設兩次，留言請求次數不增加。
  - `testDisabledSourceDoesNotFetch`：`isEnabled` 回 false → `refresh()` 不發請求。
  - `testUsesProviderFromEnvironment`：`makeProvider` 收到的 URL 是 `apiBaseURL()`。
  - `testRefetchUserEachRefreshAndResetSeenOnAccountChange`：`refetchesUserEachRefresh = true`、`keys: .gitHub`；第一次 `/user` id 1，第二次 id 2 → `/user` 請求 2 次；第二次後所有單都不是新動態（重建基準）。
  - `testClearDataKeepsSeenAndVisibility`：`clearData()` 後 `state == .idle`、`me == nil`、`visibility` 不變、已讀紀錄還在。
  - `GitLabSeenStoreTests.testGitHubKeysDoNotTouchGitLab`：用 `.gitHub` 寫入後，`.gitLab` 的 store 沒有變化。
- [ ] **Step 2: 跑 `GitLabBoardTests`、`GitLabSeenStoreTests` 確認失敗。**
- [ ] **Step 3: 實作**；呼叫點改用 `isEnabled`、`webBaseURL`、`visibleSections`、`GitLabEnvironment.liveGitLab`（行為不變）。
- [ ] **Step 4: 跑 `GitLabBoardTests`、`GitLabSeenStoreTests`、`GitLabViewTests`、`GitLabCoverTests`、`MenuCoverageTests` 確認通過。**
- [ ] **Step 5: Commit** `Refactor(Workspace): Scope the board selection to the visible project`

## 階段三：GitHub

### Task 6: 錯誤的來源呈現、gh token、GitHub 設定值

**Files:**
- Modify: `Workspace/GitLabError.swift`
- Create: `Workspace/GitHubTokenReader.swift`、`Workspace/GitHubPreferences.swift`
- Test: `Tests/SplexTests/GitLabErrorTests.swift`（沒有就新建）、`Tests/SplexTests/GitHubTokenReaderTests.swift`、`Tests/SplexTests/GitHubPreferencesTests.swift`

**Interfaces:**
- Consumes: Task 1 `ProcessRunning`；Task 2 `IssueSource`。
- Produces:
  - `GitLabError` 新增 `ghNotFound`、`ghNotLoggedIn`、`rateLimited(resetAt: Date?)`、`ssoRequired`。
  - `struct CommandHint: Equatable { let command: String; let note: String? }`；`struct GitLabErrorPresentation: Equatable { let message: String; let hint: CommandHint?; let offersPrivacySettings: Bool }`；`func presentation(for source: IssueSource) -> GitLabErrorPresentation`。文字照 spec 6 的表（`rateLimited` 的時間用本地時區 `HH:mm`，nil 時寫「GitHub API 次數用完，稍後再試。」）。`message`、`offersPrivacySettings`、`tokenHint` 保留，等於 GitLab 的呈現（GitLab 文字完全不變）。
  - `struct GitHubTokenReader: GitLabTokenReading { init(runner: any ProcessRunning = ProcessRunner(), candidates: [String] = GitHubTokenReader.defaultCandidates, isUsableExecutable: @escaping @Sendable (String) -> Bool = GitHubTokenReader.isSafeExecutable); static let defaultCandidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/opt/local/bin/gh"]; static func isSafeExecutable(_ path: String) -> Bool }`：spec 5.8 的流程與結果對應；環境 `["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]`。
  - `struct GitHubPreferences { static let didChange: Notification.Name; init(defaults: UserDefaults = .standard); var isEnabled: Bool { get }; func setEnabled(_ enabled: Bool) }`（key `SplexGitHubEnabled`；值真的改變才發通知）。

- [ ] **Step 1: 寫失敗的測試**
  - `GitLabErrorTests.testGitLabMessagesUnchanged`：每個既有 case 的 `presentation(for: .gitLab).message == message`，`unreachable` 的 `offersPrivacySettings == true`。
  - `testGitHubPresentation`：`ghNotFound` 的 hint 是 `brew install gh`；`ghNotLoggedIn` 的 hint 是 `gh auth login`；`unauthorized` 的 hint 是 `gh auth refresh`；`unreachable(host: "api.github.com")` 的訊息是「連不上 GitHub（api.github.com）。」且 `offersPrivacySettings == false`；`http(status: 500, path: "x")` 的訊息含「GitHub 回應 HTTP 500」。
  - `testRateLimitedTime`：`resetAt` 是今天 14:05 → 訊息「GitHub API 次數用完，14:05 後再試。」；nil → 「稍後再試」。
  - `GitHubTokenReaderTests`（假 runner 記錄參數與環境）：
    - `testRunsWithHostnameAndMinimalEnvironment`：參數 `["auth", "token", "--hostname", "github.com"]`、環境的 key 只有 `HOME`、`PATH`，`PATH == "/usr/bin:/bin"`。
    - `testPicksFirstUsableCandidate`：第一個不可用、第二個可用 → 執行第二個。
    - `testNoCandidate`：都不可用 → 丟 `ghNotFound`，runner 沒被呼叫。
    - `testTrimsToken`：輸出 `"gho_x\n"` → `"gho_x"`。
    - `testKeychainErrorIsKeychainUnavailable`：結束碼 1、stderr `"error: failed to read keychain"` → `keychainUnavailable`。
    - `testNotLoggedIn`：結束碼 1、stderr `"no oauth token"` → `ghNotLoggedIn`；結束碼 0 但輸出空白 → `ghNotLoggedIn`。
    - `testTimeout`：runner 丟 `.timedOut` → `keychainUnavailable`。
    - `testIsSafeExecutable`：暫存目錄裡權限 0755 的檔案 → true；0775（群組可寫）→ false；目錄 → false。
  - `GitHubPreferencesTests.testToggleAndNotification`：預設 false；`setEnabled(true)` 發一次通知；再設 true 不發。
- [ ] **Step 2: 跑 `GitLabErrorTests`、`GitHubTokenReaderTests`、`GitHubPreferencesTests` 確認失敗。**
- [ ] **Step 3: 實作。**
- [ ] **Step 4: 跑上述三個類別與 `GitLabTokenReaderTests` 確認通過。**
- [ ] **Step 5: Commit** `Feat(Workspace): Read the GitHub token through gh`

### Task 7: `GitHubClient` 與 GitHub 環境

**Files:**
- Create: `Workspace/GitHubClient.swift`
- Test: `Tests/SplexTests/GitHubClientTests.swift`、`Tests/SplexTests/GitHubLiveCheckTests.swift`、`Tests/SplexTests/GitLabTestSupport.swift`（GitHub JSON 樣本）

**Interfaces:**
- Consumes: Task 3 `IssueProvider`、`GitLabTransport`、`GitLabItem`；Task 5 `GitLabEnvironment`、`GitLabSeenStore.Keys.gitHub`；Task 6 錯誤 case、`GitHubTokenReader`、`GitHubPreferences`。
- Produces:
  - `struct GitHubClient: IssueProvider { static let apiBaseURL: URL; static let webBaseURL: URL; init(token: String, transport: any GitLabTransport) }`：請求與欄位對應照 spec 5.7；送出前檢查 https 與 host `api.github.com`，否則丟 `redirectedToOtherHost`。
  - `enum GitHubDecoding { static func items(from: Data) throws(GitLabError) -> [GitLabItem]; static func user(from: Data) throws(GitLabError) -> GitLabUser; static func comments(from: Data) throws(GitLabError) -> [GitLabNote]; static func linkRelations(_ header: String?) -> [String: Int]  /* rel → page */; static func error(status: Int, headers: [String: String], now: Date) -> GitLabError? }`。
  - 已刪除的使用者：`GitLabUser(id: 0, username: "", name: "已刪除的使用者")`。
  - `extension GitLabEnvironment { static var liveGitHub: GitLabEnvironment }`：`source: .gitHub`、`isEnabled: { GitHubPreferences().isEnabled }`、API／網頁根網址固定、`GitHubTokenReader()`、`makeProvider` 建 `GitHubClient`（忽略 URL 參數）、`GitLabSeenStore(keys: .gitHub)`、`refetchesUserEachRefresh: true`。

- [ ] **Step 1: 寫失敗的測試** `GitHubClientTests`（手寫 JSON，用虛構的 `octo/demo` repo）：
  - `testListMergesFiltersAndDropsPullRequests`：assigned 回 id 1、2（2 有 `pull_request`），created 回 id 1、3 → 結果 id `[1, 3]`；兩個請求的 query 含 `filter=assigned`／`filter=created`、`state=open`、`sort=updated`、`direction=desc`、`per_page=100`。
  - `testHeaders`：`Authorization == "Bearer test-token-not-real"`、`Accept == "application/vnd.github+json"`、`X-GitHub-Api-Version == "2022-11-28"`，沒有 `PRIVATE-TOKEN`。
  - `testTruncatedByNextLink`：`Link: <...page=2>; rel="next"` → `isTruncated == true`。
  - `testFieldMapping`：`number 12`、`repository.full_name "octo/demo"`、`html_url` → `ref == "demo#12"`、`projectPath == "octo/demo"`、`projectURL == https://github.com/octo/demo`、`source == .gitHub`、`kind == .issue`、`dueDate == nil`。
  - `testLenientFields`：沒有 `repository`、只有 `repository_url = "https://api.github.com/repos/octo/demo"`；`labels: ["bug", {"name": "ui"}]`；`user: null`；`body: null` → 一筆，`projectPath == "octo/demo"`、`labels == ["bug", "ui"]`、作者「已刪除的使用者」、`description == nil`。缺 `number` 的那一筆略過。
  - `testCommentsUseLastPageAndBackfill`：第一頁回 `Link` `rel="last"` page 3；第 3 頁 2 則人寫＋1 則 Bot；第 2 頁 4 則 → 顯示最後 5 則（由舊到新）、`hasMore == true`、第 3 頁與第 2 頁的請求網址由 client 自己組（host 是 `api.github.com`）。
  - `testCommentsWithNullUser`：`user: null` 的留言照樣出現，作者「已刪除的使用者」。
  - `testRefusesNonGitHubHost`：直接對 client 的內部請求函式（或用 `Link` 指向 `https://evil.example/...` 的回應）→ 不送出、丟 `redirectedToOtherHost`。
  - `testErrorMapping`：401 → `unauthorized`；403＋`x-ratelimit-remaining: 0`＋`x-ratelimit-reset` → `rateLimited`（時間正確）；403＋`retry-after: 60` → `rateLimited(now+60)`；429 → `rateLimited`；403＋`x-github-sso` → `ssoRequired`；其他 403 → `forbidden`；`URLError(.cannotConnectToHost)` → `unreachable(host: "api.github.com")`。
  - `testErrorsDoNotLeakToken`：上述每個錯誤的 `presentation(for: .gitHub).message` 不含 `test-token-not-real`。
  - `GitHubLiveCheckTests.testLiveIssues`：沒有 `SPLEX_LIVE_GITHUB` 就 `XCTSkip`；有時用正式的 `GitHubTokenReader` 與 `URLSessionGitLabTransport` 抓 `/user` 與清單，斷言不丟錯。
- [ ] **Step 2: 跑 `GitHubClientTests` 確認失敗。**
- [ ] **Step 3: 實作。**
- [ ] **Step 4: 跑 `GitHubClientTests`、`GitHubLiveCheckTests`（應為 skipped）確認通過。**
- [ ] **Step 5: Commit** `Feat(Workspace): Fetch my GitHub issues`

## 階段四：畫面與接線

### Task 8: 清單依範圍顯示（`GitLabViewController`）

**Files:**
- Modify: `UI/GitLabViewController.swift`、`UI/GitLabDetailView.swift`、`Workspace/GitLabMarkdown.swift`、`Workspace/GitLabDisplayText.swift`；建構點：`UI/WorkspaceContentViewController.swift`、`UI/MainWindowController.swift`（只把 GitHub board 建出來並一路傳進來，行為接線在 Task 9）
- Test: `Tests/SplexTests/GitLabViewTests.swift`、`Tests/SplexTests/GitLabMarkdownTests.swift`、`Tests/SplexTests/GitLabDisplayTextTests.swift`

**Interfaces:**
- Consumes: Task 2 resolver 與型別；Task 5 board 介面；Task 6 `presentation(for:)`；Task 7 `liveGitHub`。
- Produces:
  - `GitLabViewController.init(gitLabBoard: GitLabBoard, gitHubBoard: GitLabBoard, resolver: IssueScopeResolver, settings: @escaping () -> IssueScopeSettings, pasteboard: NSPasteboard = .general, openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }, openSettings: @escaping () -> Void = {}, pendingDelay: Duration = .milliseconds(300))`
  - spec 5.5 的介面：`isAnySourceEnabled: Bool`、`currentBoard: GitLabBoard?`、`selectedItem: GitLabItem?`、`canRefresh: Bool`、`scope: IssueScope`、`isScopePending: Bool`、`func open()`、`func close()`、`func refresh()`、`func setLocation(_ location: IssueLocation)`、`func settingsDidChange()`（Task 9 呼叫：用 `cachedScope` 重算，必要時抓）。`open()` 取代原本由外面呼叫 `board.refresh()`；`close()` 兩個 board 都 `cancelAll()`。
  - 範圍套用：`.project(source, path)` → 該 board `setVisibility(.project(path))`、還沒抓過（`.idle`）就 `refresh()`；另一個 board `setVisibility(.hidden)`。其他範圍 → 兩個都 `.hidden`。
  - 待定：`setLocation` 或 `refresh()` 觸發判斷時記世代編號；`pendingDelay` 內結果回來就直接套用，超過就把 `scope` 設成 `.resolving`；待定期間 `isScopePending == true`、`selectedItem == nil`、詳細內容三顆按鈕停用（`GitLabDetailView.setActionsEnabled(_:)`）。舊世代的結果不套用。
  - 標題列：spec 4.2 的表；`GitLabDisplayText.summary(projectName: String, sections: [GitLabSection], fetchedAt: Date) -> NSAttributedString`（專案名稱整段 Text 字型，0 張類型不顯示）；專案名稱取 `visibleItems.first?.projectPath` 最後一段，沒有單時取範圍 path 最後一段。
  - 範圍說明：spec 4.6 每一列的文字與按鈕（「打開設定」呼叫 `openSettings`，「重試」等同 `refresh()`）；篩選後沒有單與截斷提示（spec 4.3）。錯誤一律用 `error.presentation(for: board.source)`（GitHub 的 `unreachable` 沒有隱私權按鈕；有 hint 時顯示可拷貝的指令列）。
  - `GitLabMarkdown.render(_ markdown: String, projectURL: URL?, baseURL: URL, source: IssueSource = .gitLab)`：`/uploads/` 規則只在 `.gitLab`；畫面一律傳 `board.webBaseURL` 與 `board.source`。

- [ ] **Step 1: 寫失敗的測試**（`GitLabViewTests` 改用新的 init，假 resolver probe 可設延遲與結果；兩個 board 用假 transport；`pendingDelay` 測試時傳 `.milliseconds(50)`）
  - `testGitHubScopeShowsOnlyThatProject`：GitHub board 有 `octo/demo` 2 張、`octo/other` 1 張；範圍 `.project(.gitHub, "octo/demo")` → 清單 3 列（ISSUE 段＋2 張），標題 `GITHUB`、摘要 `demo · Issue 2 · 10:42 更新`。
  - `testGitLabScopeTitleSkipsZeroTypes`：只有 Task → 摘要 `l1-ems · Task 7 · 10:42 更新`（不含 Issue）；專案名稱 `l1-ems` 整段是 `Typography.text`。
  - `testSwitchingProjectSelectsFirst`：從 A 切到 B → 選取 B 的第一張，`board.isFresh` 不變（不算已讀）。
  - `testScopeMessages`：`.noWorkspace`、`.sshPane`、`.notRepository`、`.noOrigin`、`.gitUnavailable`、`.unsupportedHost`（有 GitLab／沒有 GitLab 兩種文字）、`.gitHubDisabled`、`.unparsableOrigin`、`.failed(reason:)` 各自的置中文字照 spec 4.6；`.unsupportedHost`、`.gitHubDisabled` 有「打開設定」按鈕（按下呼叫 `openSettings`）；`.failed` 有「重試」；標題是「我的單」、摘要空白。
  - `testEmptyProjectAndTruncationNote`：範圍是專案但沒有單 →「這個專案沒有指派給你或你開的單。」；snapshot 截斷時另有「只抓了最近更新的 100 筆，這個專案的單可能沒有全部列出。」
  - `testStaleScopeResultIsNotApplied`：位置 A（延遲 200ms）→ 位置 B（立即）→ 最後畫面是 B，A 晚到不改畫面。
  - `testPendingScopeDisablesActions`：從已顯示的 A 切到延遲 200ms 的 B：50ms 前仍顯示 A；超過 50ms 顯示「讀取中…」；待定期間 `selectedItem == nil`、三顆按鈕 `isEnabled == false`；結果回來後恢復。
  - `testOpenRefreshesOnlyCurrentSource`：範圍是 GitHub 專案 → `open()` 只對 GitHub transport 發清單請求。
  - `testCloseCancelsBothBoards`：兩個 board 都在讀取中 → `close()` 後兩個都不是 `.loading`。
  - `testGitHubUnreachableHasNoPrivacyButton`、`testGhNotLoggedInShowsCommand`：從沒成功過的 GitHub 錯誤 → 沒有「打開隱私權與安全性設定」；`gh auth login` 指令列可見。
  - `testGitHubMarkdownUsesGitHubBase`：GitHub 單描述 `[x](/octo/demo/blob/main/a.md)` → 連結 `https://github.com/octo/demo/blob/main/a.md`。
  - `GitLabMarkdownTests.testUploadsRuleOnlyForGitLab`：`/uploads/abc/f.png` 在 `.gitLab` 解析到專案網址下，在 `.gitHub` 解析到 `https://github.com/uploads/abc/f.png`。
- [ ] **Step 2: 跑 `GitLabViewTests`、`GitLabMarkdownTests`、`GitLabDisplayTextTests` 確認失敗。**
- [ ] **Step 3: 實作**；`WorkspaceContentViewController` 改成 `init(..., gitLab: GitLabBoard, gitHub: GitLabBoard, scopeResolver: IssueScopeResolver)` 並建 `GitLabViewController`；`MainWindowController` 多建一個 `GitLabBoard(environment: .liveGitHub)` 與 `IssueScopeResolver(probe: IssueLocationProbe())`（init 參數 `gitHub: GitLabBoard? = nil` 供測試注入）。`setGitLabVisible` 改呼叫 `gitLab.open()`／`gitLab.close()`。
- [ ] **Step 4: 跑 `GitLabViewTests`、`GitLabMarkdownTests`、`GitLabDisplayTextTests`、`GitLabCoverTests` 確認通過。**
- [ ] **Step 5: Commit** `Feat(Views): Show the issue list for the workspace project`

### Task 9: 主視窗接線、改名「我的單」、設定變更

**Files:**
- Modify: `UI/WorkspaceContentViewController.swift`、`UI/MainWindowController.swift`、`UI/MainMenu.swift`
- Test: `Tests/SplexTests/GitLabCoverTests.swift`、`Tests/SplexTests/MenuCoverageTests.swift`、`Tests/SplexTests/MainMenuShortcutTests.swift`

**Interfaces:**
- Consumes: Task 8 的 `GitLabViewController` 介面；Task 6 `GitHubPreferences.didChange`。
- Produces:
  - `WorkspaceContentViewController.reload()` 每次呼叫 `gitLab.setLocation(IssueLocation(directory:isSSHPane:))`：沒有選取 Workspace 時 `directory: nil`；目錄用 `activeDirectory(in:tab:)`；`isSSHPane = manager.liveSession(sid)?.sshCommand != nil || manager.launchedSSH[sid] != nil`（`sid` 為作用中窗格）。
  - 選單驗證與動作只問 `content.gitLab`：⌃⌘G 看 `isAnySourceEnabled`（或清單開著）；⌘R 看 `canRefresh`；⌘↩、⌥⌘C、拷貝連結看 `selectedItem != nil`。
  - 改名：選單 `我的單`、`顯示或隱藏我的單`；工具列項目 `label`、tooltip「我的單（⌃⌘G）」、開啟狀態語音「我的單（開啟中）」。
  - 設定變更（spec 7）：GitLab 網址真的改變 → GitLab board `reset()`；GitHub 取消勾選 → GitHub board `clearData()`；之後一律：更新按鈕出現與否，兩個來源都關掉時關清單，否則清單開著時呼叫 `gitLab.settingsDidChange()`。按鈕出現條件改成 `content.gitLab.isAnySourceEnabled`。

- [ ] **Step 1: 寫失敗的測試**
  - `GitLabCoverTests.testOnlyGitHubEnabledShowsButtonAndOpens`：GitLab 網址 nil、GitHub 勾選 → 工具列有按鈕，⌃⌘G 可打開，⌘R 可按。
  - `testClearingGitLabKeepsListOpenWhenGitHubEnabled`：清單開著看 GitHub 專案時清空 GitLab 網址 → 清單仍開著、範圍不變；切到 GitLab 專案的位置 → 顯示 `.unsupportedHost`（沒有 GitLab 的文字）。
  - `testBothSourcesOffClosesList`：清單開著時 GitLab 清空、GitHub 取消 → 清單關閉、按鈕消失。
  - `testUncheckingGitHubClearsDataButKeepsSeen`：取消勾選 → GitHub board `.idle`，已讀紀錄還在；正在看 GitHub 專案時改顯示「GitHub 尚未開啟」。
  - `testReloadPassesLocation`：切換 Workspace、切 Tab → `gitLab` 收到對應的 `IssueLocation`；作用中窗格有 `sshCommand` 時 `isSSHPane == true`。
  - `testActionsFollowVisibleSelection`：範圍 `.notRepository` 時 ⌘↩、⌥⌘C、拷貝連結停用；GitLab 讀取中但範圍是 GitHub 專案時 ⌘R 可按。
  - `MenuCoverageTests`／`MainMenuShortcutTests`：選單標題改成「我的單」「顯示或隱藏我的單」，快捷鍵不變。
- [ ] **Step 2: 跑 `GitLabCoverTests`、`MenuCoverageTests`、`MainMenuShortcutTests` 確認失敗。**
- [ ] **Step 3: 實作**；`MainWindowController` 監聽 `GitHubPreferences.didChange`。
- [ ] **Step 4: 跑上述三個類別與 `GitLabViewTests`、`MainWindowLayoutTests` 確認通過。**
- [ ] **Step 5: Commit** `Feat(Views): Wire the issue list to the active workspace`

### Task 10: 設定視窗的 GitHub 組

**Files:**
- Create: `UI/GitHubSettingsRow.swift`
- Modify: `UI/SettingsWindowController.swift`
- Test: `Tests/SplexTests/GitHubSettingsTests.swift`

**Interfaces:**
- Consumes: Task 6 `GitHubPreferences`、`GitHubTokenReader`（以 `GitLabTokenReading` 注入）。
- Produces: `@MainActor final class GitHubSettingsRow { let checkbox: NSButton; let statusLine: NSTextField; let recheckButton: NSButton; init(preferences: GitHubPreferences, tokenReader: any GitLabTokenReading); func reload(); func toggle(); func recheck() async }`；`SettingsWindowController.init` 多 `gitHubPreferences:`、`gitHubTokenReader:` 參數（預設正式版），把這組放在 GitLab 組下面、同樣的版面規則（狀態行寬 ≤ 300pt）。

- [ ] **Step 1: 寫失敗的測試** `GitHubSettingsTests`（假 token reader 記呼叫次數、可延遲）：
  - `testOpeningDoesNotRunGh`：建立並 `reload()` → reader 呼叫 0 次，沒勾選的狀態文字照 spec 7。
  - `testCheckingRunsGhOnce`：勾選 → 呼叫 1 次、`isEnabled == true`、成功文字「已取得 gh 的登入。」。
  - `testStatusTexts`：`ghNotLoggedIn`、`ghNotFound`、`keychainUnavailable` 三種文字照 spec 7；檢查中「檢查 gh 的登入…」。
  - `testRecheckOnlyWhenChecked`：沒勾選時「重新檢查」停用。
  - `testStaleCheckDoesNotOverwrite`：勾選（延遲回成功）後立刻取消勾選 → 最後文字是沒勾選的說明。
- [ ] **Step 2: 跑 `GitHubSettingsTests` 確認失敗。**
- [ ] **Step 3: 實作。**
- [ ] **Step 4: 跑 `GitHubSettingsTests`、`GitLabSettingsTests` 確認通過。**
- [ ] **Step 5: Commit** `Feat(Views): Add the GitHub switch to Settings`

## 階段五：文件與驗收

### Task 11: 文件

**Files:**
- Modify: `README.md`、`DESIGN.md`、`PRODUCT.md`、`Docs/KNOWN_ISSUES.md`

- [ ] **Step 1: 依 spec 11 更新**：README 的清單說明（改名「我的單」、依 Workspace 篩選、GitHub 需要 gh 與勾選）；DESIGN.md 的 GitLab 檢視段（標題列來源＋專案、拿掉專案列、範圍說明、待定 300ms）、標題列按鈕描述（第 188 行一帶）與 Behavior Rules 中的 GitLab 字樣；PRODUCT.md 功能描述；KNOWN_ISSUES 的五條。不寫公司 IP、專案路徑、同事名字。
- [ ] **Step 2: 檢查**：`grep -n "GitLab 清單" README.md DESIGN.md PRODUCT.md` 只剩描述 GitLab 來源本身的地方。
- [ ] **Step 3: Commit** `Docs(Project): Describe the workspace-scoped issue list`

### Task 12: 全套測試與實機驗收（主線）

- [ ] **Step 1: 全套測試**：`-only-testing:SplexTests`，預期 0 失敗（`MainWindowLayoutTests` 的版面測試若失敗，先確認螢幕沒睡再重跑）。
- [ ] **Step 2: GitHub 實測**：`TEST_RUNNER_SPLEX_LIVE_GITHUB=1` 跑 `GitHubLiveCheckTests`。
- [ ] **Step 3: 實機代驗**（暫時測試 `Tests/SplexTests/ZZ*Temp.swift`，用正式 board、resolver 與 transport，截圖存 scratchpad，用完以完整路徑刪除、不 commit）：spec 10 的實機代驗清單（splex 的張數和 `gh issue list --repo StalicJi/Splex --state open --limit 200` 的 `--assignee @me`、`--author @me` 去重後一致；l1-ems、站場模擬器、設備模擬器各自只顯示自己的單；非 git 目錄、SSH 窗格的說明；cd 換 repo；深淺色截圖）。
- [ ] **Step 4: 回報使用者**：測試數字、代驗結果與截圖、需要真人驗收的 4 項（spec 10）；push 等使用者決定。
