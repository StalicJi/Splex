# Workspace 分組與 SSH 連線管理實作計畫

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 同一個專案的 Workspace 在 Sidebar 收成一組，收合時仍看得到選取中與在等你的成員；Workspace 底下列出 SSH 連線，點一下連上或跳過去，SSH 窗格一眼分得出在遠端。

**Architecture:** 兩個純邏輯單元決定 Sidebar 的樣子：`WorkspaceOrdering`（成群條件與文件順序）、`SidebarLayout`（可見列與放置規則）。`SSHCommand` 是沒有依賴的純值型別，負責解析 argv 與使用者輸入。`WorkspaceManager` 持有保存的連線與執行期的 `launchedSSH`、`reconnectableSessions`；既有 2 秒輪詢（`refreshStatuses`）更新 SSH 狀態。`WorkspaceSidebarViewController.Row` 改成多種列。SSH 用 `initial_input` 在一般登入 Shell 裡輸入指令。

**Tech Stack:** Swift 6（嚴格並行）、AppKit、XCTest、libghostty、Xcode synchronized groups（新檔不必改 `project.pbxproj`）。

**Spec:** `Docs/specs/2026-11-07-workspace-groups-ssh-design.md`（以下以「spec 5.3」引用章節）。

## Global Constraints

- 測試指令（`<類別>` 換成測試類別；多個就重複 `-only-testing`）：
  `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer && xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' test -only-testing:SplexTests/<類別>`
- spec 拍板的數值：群組列 28pt、SSH 列 24pt、Workspace 列沿用 60／74pt；成員與 SSH 列名稱內縮 8pt；狀態欄固定 52pt；`launchedSSH` 逾時 10 秒；新區塊 `SplitPlacement.right`；SSH 選單快捷鍵 `⌥⌘S`。
- **測試一律不執行真的 `ssh`、不連真實主機；** 也不執行真的 claude、codex。用登入 Shell（`-l`）測試時 `path_helper` 會重排 `PATH`，假的 `ssh` 蓋不過 `/usr/bin/ssh`，所以不得用登入 Shell 跑 `launchInput`。不得呼叫 `setenv`／`unsetenv`。
- 使用者看到的文字照 spec 原文；本計畫定下的文字（錯誤訊息、選單標題）照本計畫。程式碼註解與使用者看到的文字用繁體中文（台灣用語）；簡單函式不寫註解，商業規則要寫為什麼。
- `SSH` 文字用 `Typography.token`、`secondaryLabelColor`，無框無底色（One Plate Rule）；展開與收合不做動畫。
- 每個畫面上的動作都要有選單項目（The Every Action Has a Menu Item Rule）。
- 工作目錄有另一筆未 commit 的修正：`Terminal/Ghostty/GhosttyInput.swift`、`Tests/SplexTests/GhosttyInputTests.swift`。不要 `git add`、不要還原，也不要改這兩個檔案。
- 每個 task 的 commit 只 `git add` 自己的檔案；訊息格式 `Type(Scope): Subject`（Header ≤72 字元），body 編號條列、每行句號結尾，結尾 `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`。在 main 上 commit，不開分支、不 push。
- 開始改程式前、每次 xcodebuild 與 commit 前，用 ListAgents 確認沒有其他 splex session 在改同一批檔案；有的話先 SendMessage 協調，對方沒回覆不當成同意。

## Review Focus

1. **資料夾名稱有相同前綴：** `/a/l1-ems2`、`/a/l1-ems.worktrees/x` 不算 `/a/l1-ems` 底下；結尾多一個 `/` 或經過 symlink 仍算。→ Task 4 `testMembershipUsesPathComponentsNotStringPrefix`。
2. **`ssh` 啟動後 10 秒內就關掉窗格：** `launchedSSH` 不能留下幽靈的「連線中」。→ Task 12 `testClosingPaneDuringPendingLaunchRemovesEntry`。
3. **選取列上方多出或少了列（成員轉 WAIT、`ssh` 出現）：** 選取的 Workspace 不能被換掉。→ Task 7 `testRowsShiftingAboveSelectionDoesNotChangeSelectedWorkspace`、Task 15 `testSSHRowAppearingAboveSelectionKeepsSelection`。
4. **`~/.ssh/config` 的各種寫法：** `host`（小寫）、`Host=foo`、一行多個別名、前面有縮排、Tab 分隔、註解。→ Task 14 `testParsesCommonConfigForms`。
5. **Sheet 開著時 Workspace 被刪掉：** 按儲存不能當掉，要顯示錯誤。→ Task 14 `testSavingAfterWorkspaceDeletedShowsErrorInsteadOfCrashing`。

---

## 階段一：偵測與窗格標示（不動 Sidebar）

完成後用 Debug 版手打 `ssh`：標題列、狀態列顯示 `SSH`，Workspace 是 IDLE。

### Task 1: `SSHCommand`

**Files:**
- Create: `Terminal/SSHCommand.swift`
- Test: `Tests/SplexTests/SSHCommandTests.swift`

**Interfaces:**
- Produces:
  - `struct SSHCommand: Codable, Equatable, Hashable, Sendable`，`let arguments: [String]`（不含 argv[0]）
  - `var destination: String`（有 `-l` 時併成 `user@host`）、`var launchInput: String`、`var displayText: String`（`ssh` 加原始參數，給 tooltip）、`var containsSecretTool: Bool`
  - `static func detect(arguments: [String]) -> SSHCommand?`
  - `static func parse(_ text: String, homeDirectory: String = NSHomeDirectory()) -> Result<SSHCommand, SSHCommandError>`
  - `enum SSHCommandError: Error, Equatable { case empty, unbalancedQuotes, notInteractive, secretTool }`，`var message: String`：「請輸入連線目標。」「引號沒有成對。」「這不是互動式連線：不能有遠端指令，也不能用 -N、-f 這類選項。」「參數裡有 sshpass，不能保存。」

- [ ] **Step 1: 寫失敗的測試**

```swift
func testDetectRecognizesInteractiveForms() {
    for args in [["ssh","host"], ["/usr/bin/ssh","u@host"], ["ssh","-p","2222","host"], ["ssh","-p2222","host"],
                 ["ssh","host","-p","2222"], ["ssh","-tt","host"], ["ssh","-A","-i","/k","-J","b","-o","Port=22","-L","80:x:80","host"],
                 ["ssh","-lNancy","host"], ["ssh","--","host"], ["ssh","-o","SessionType=default","host"], ["ssh","-o","ForkAfterAuthentication=no","host"]] {
        XCTAssertEqual(SSHCommand.detect(arguments: args)?.arguments, Array(args.dropFirst()), "\(args)")
    }
}
func testDetectRejectsNonInteractiveForms() {
    for args in [["ssh"], ["ssh","host","uptime"], ["ssh","host","--","uptime"], ["ssh","-t","host","tmux","attach"],
                 ["ssh","-N","host"], ["ssh","-f","host"], ["ssh","-n","host"], ["ssh","-W","a:1","host"], ["ssh","-O","check","host"],
                 ["ssh","-G","host"], ["ssh","-V"], ["ssh","-Q","cipher"], ["ssh","-s","host","sftp"], ["ssh","-Z","host"],
                 ["ssh","-fNL","8080:x:80","host"], ["ssh","-@","host"],
                 ["ssh","-o","SessionType=none","host"], ["ssh","-osessiontype=subsystem","host"], ["ssh","-oForkAfterAuthentication=yes","host"],
                 ["ssh","-o","RemoteCommand=ls","host"], ["ssh","-o","RemoteCommand ls","host"], ["ssh","-o","StdinNull=yes","host"],
                 ["autossh","host"], ["sshd"], ["scp","a","b:c"], ["rsync","a","b:c"]] {
        XCTAssertNil(SSHCommand.detect(arguments: args), "\(args)")
    }
}
func testDestination() {
    XCTAssertEqual(SSHCommand(arguments: ["-l","bob","host"]).destination, "bob@host")
    XCTAssertEqual(SSHCommand(arguments: ["-lbob","-p","22","host"]).destination, "bob@host")
    XCTAssertEqual(SSHCommand(arguments: ["u@host","-p","22"]).destination, "u@host")
}
func testLaunchInputQuotesOnlyWhenNeeded() {
    XCTAssertEqual(SSHCommand(arguments: ["u@host","-p","2222"]).launchInput, "ssh u@host -p 2222\n")
    XCTAssertEqual(SSHCommand(arguments: ["-o","ProxyCommand=a b","host"]).launchInput, "ssh -o 'ProxyCommand=a b' host\n")
    XCTAssertEqual(SSHCommand(arguments: ["it's"]).launchInput, "ssh 'it'\\''s'\n")
}
/// `env -i PATH=<假目錄>:/usr/bin:/bin /bin/sh -c "$launchInput"`，假的 ssh 把參數逐行寫進檔案。
func testLaunchInputPassesArgumentsVerbatimToSsh() throws {
    let args = ["-o", "ProxyCommand=a b", "-o", "X=it's", "host"]
    XCTAssertEqual(try runWithFakeSsh(SSHCommand(arguments: args).launchInput), args)
}
func testParse() {
    XCTAssertEqual(try SSHCommand.parse("u@host -p 2222").get().arguments, ["u@host","-p","2222"])
    XCTAssertEqual(try SSHCommand.parse("ssh u@host").get().arguments, ["u@host"])
    XCTAssertEqual(try SSHCommand.parse(#"-o "ProxyCommand=a b" host"#).get().arguments, ["-o","ProxyCommand=a b","host"])
    XCTAssertEqual(try SSHCommand.parse("-i ~/.ssh/k host", homeDirectory: "/Users/me").get().arguments, ["-i","/Users/me/.ssh/k","host"])
    XCTAssertEqual(SSHCommand.parse("  "), .failure(.empty))
    XCTAssertEqual(SSHCommand.parse(#"a "b"#), .failure(.unbalancedQuotes))
    XCTAssertEqual(SSHCommand.parse("host uptime"), .failure(.notInteractive))
    XCTAssertEqual(SSHCommand.parse(#"-o "ProxyCommand=sshpass -p x nc %h %p" host"#), .failure(.secretTool))
}
```

- [ ] **Step 2: 跑 `SSHCommandTests`，確認因找不到型別而失敗**

- [ ] **Step 3: 實作 `Terminal/SSHCommand.swift`**

選項依本機 `man ssh`：不帶值 `46AaCfGgKkMNnqsTtVvXxYyZ`；帶值 `BbcDEeFIiJLlmOoPpQRSWw`；其中 `N f n W O G V Q s Z` 不算互動式。逐字母解析（`-fNL` 中 `L` 帶值、`-lNancy` 的 `Nancy` 是 `-l` 的值）；未知字母回傳 nil。連線目標後面可以再接選項，第一個非選項參數或 `--` 之後的參數才是遠端指令。`-o` 的關鍵字不分大小寫，值用 `=` 或空白分隔。不加引號的安全字元 `[A-Za-z0-9@%+=:,./_-]`。

- [ ] **Step 4: 跑 `SSHCommandTests`，確認全部通過**

- [ ] **Step 5: Commit** — `Feat(Function): Parse interactive ssh commands`

### Task 2: 認出 SSH 窗格並算成 IDLE

**Files:**
- Modify: `Terminal/TerminalSession.swift`、`Terminal/Ghostty/GhosttyTerminalSession.swift`、`Workspace/WorkspaceManager.swift:702-717`、`Tests/SplexTests/FakeTerminalEngine.swift`
- Test: `Tests/SplexTests/SSHSessionStatusTests.swift`、`Tests/SplexTests/GhosttyTerminalIntegrationTests.swift`

**Interfaces:**
- Consumes: `SSHCommand.detect(arguments:)`
- Produces: `TerminalSession.sshCommand: SSHCommand?`、`TerminalSession.isForegroundIdle: Bool`；`FakeTerminalSession.sshCommand` 可寫

- [ ] **Step 1: 寫失敗的測試**

```swift
func testSSHPaneCountsAsIdle() {
    fake.isAtShellPrompt = false; fake.sshCommand = SSHCommand(arguments: ["host"])
    XCTAssertEqual(manager.status(of: sessionID, in: workspaceID), .idle)
}
func testBellOnSSHPaneStillRaisesWait() {
    fake.sshCommand = SSHCommand(arguments: ["host"])   // 窗格不是正在看的那個
    XCTAssertTrue(fake.simulateAttention(.bell))
    XCTAssertEqual(manager.status(of: sessionID, in: workspaceID), .waiting)
}
func testSSHChangeNotifiesOnRefreshEvenIfStatusIsSame() {
    fake.isAtShellPrompt = true; manager.refreshStatuses(); changes.removeAll()
    fake.sshCommand = SSHCommand(arguments: ["host"]); manager.refreshStatuses()
    XCTAssertTrue(changes.contains(.attention))
}
// GhosttyTerminalIntegrationTests
func testForegroundSshIsDetected() throws {
    let session = try startSession(Self.isolatedShell)
    run("echo ready", in: session); waitForLine(in: session, description: "就緒") { $0 == "ready" }
    run("(exec -a ssh sleep 3)", in: session)
    waitUntil("認出 ssh", condition: { session.sshCommand?.arguments == ["3"] })
    waitUntil("結束後回到 nil", condition: { session.sshCommand == nil })
}
```

- [ ] **Step 2: 跑 `SSHSessionStatusTests`、`GhosttyTerminalIntegrationTests`，確認失敗**

- [ ] **Step 3: 實作**

`GhosttyTerminalSession` 抽出 `private var foregroundArguments: [String]?`，`isAtShellPrompt`、`codingAgent`、`sshCommand`、`isForegroundIdle` 都走它，`isForegroundIdle` 只讀一次 argv（spec 7）。協定用 extension 提供預設 `isForegroundIdle = isAtShellPrompt || sshCommand != nil`。`WorkspaceManager.isIdle` 改看 `isForegroundIdle`。`refreshStatuses` 新增 `lastSSHCommands: [SessionID: SSHCommand]`，和 `statuses` 一起比對，任一有變就 `onChange?(.attention)`。

- [ ] **Step 4: 跑同樣的測試，加上 `StatusConsistencyTests`，確認通過**

- [ ] **Step 5: Commit** — `Feat(Function): Treat panes running ssh as idle`

### Task 3: 窗格標題列與狀態列的 SSH 標示

**Files:**
- Modify: `UI/PaneHeaderView.swift`、`UI/WorkspaceContentViewController.swift:499-524,581-597`
- Test: `Tests/SplexTests/PaneHeaderTests.swift`、`Tests/SplexTests/StatusConsistencyTests.swift`

**Interfaces:**
- Consumes: `TerminalSession.sshCommand`
- Produces: `PaneHeader.sshDestination: String?`（預設 nil）

- [ ] **Step 1: 寫失敗的測試**

```swift
func testSSHHeaderShowsTokenAndDestination() {
    view.update(header(title: "u@box: ~", directory: "~/p", sshDestination: "u@host"), isActive: true)
    XCTAssertFalse(sshLabel(in: view).isHidden); XCTAssertEqual(sshLabel(in: view).stringValue, "SSH")
    XCTAssertEqual(directoryLabel(in: view).stringValue, "u@host")
    XCTAssertTrue(view.accessibilityLabel()!.contains("SSH，u@host"))
}
func testNonSSHHeaderHidesToken() { /* sshDestination nil：標籤隱藏、directoryLabel 是本機路徑 */ }
func testHeaderRefreshesWhenOnlySSHDestinationChanges() { /* 其他欄位相同，guard newHeader != header 不能擋掉 */ }
// StatusConsistencyTests
func testStatusBarShowsSSHDestinationInsteadOfBranchAndPath() { /* fake.sshCommand 設好後 reloadAttentionMarks：pathLabel 是 "SSH u@host"，branchGroup 不在 segments */ }
```

- [ ] **Step 2: 跑 `PaneHeaderTests`、`StatusConsistencyTests`，確認失敗**

- [ ] **Step 3: 實作**

`agentIcon` 固定 12×12 放不下文字，在它旁邊新增 `sshLabel`（`NSTextField`，identifier `sshToken`，`Typography.token`）。`update` 裡 `directoryLabel` 用 `sshDestination ?? directory`。`reloadStatusBar` 在作用中窗格有 `sshCommand` 時不加 `branchGroup`，`pathLabel` 改成 `SSH 連線目標`。Focus Mode 與 Sidebar 第二行不動（spec 5.6）。

- [ ] **Step 4: 跑同樣的測試，確認通過**

- [ ] **Step 5: Commit** — `Feat(Views): Label SSH panes in the header and status bar`

---

## 階段二：Workspace 分組

完成後 `l1-ems` 成一組，可收合，`⌘3`～`⌘7` 不變。階段一、二可以互換。

### Task 4: `WorkspaceOrdering`

**Files:**
- Create: `Workspace/WorkspaceOrdering.swift`
- Modify: `Workspace/WorkspaceManager.swift:223`（`canonicalPath` 改 `nonisolated static`，拿掉 `private`）
- Test: `Tests/SplexTests/WorkspaceOrderingTests.swift`

**Interfaces:**
- Produces（`enum WorkspaceOrdering`，全部是純函式；spec 4.2 的 `move(block:toVisibleRow:)` 拆成這裡的 `moving` 與 Task 6 的 `SidebarLayout.drop`，因為這裡不該知道畫面的列）：
  - `static func isMember(_ workspace: WorkspaceModel, of project: ProjectModel) -> Bool`
  - `static func groups(workspaces: [WorkspaceModel], projects: [ProjectModel]) -> [ProjectID: [WorkspaceID]]`（只含成員 2 個以上，依文件順序）
  - `static func normalized(_ workspaces: [WorkspaceModel], projects: [ProjectModel]) -> [WorkspaceModel]`
  - `static func joining(_ id: WorkspaceID, in workspaces: [WorkspaceModel], projects: [ProjectModel]) -> [WorkspaceModel]`
  - `static func moving(block: [WorkspaceID], before: WorkspaceID?, in workspaces: [WorkspaceModel]) -> [WorkspaceModel]`

- [ ] **Step 1: 寫失敗的測試**

```swift
func testGroupNeedsTwoMembers() { /* 同 Project 1 個 → 空；2 個 → 兩個都在 */ }
func testWorkspaceWithoutProjectOrUnknownProjectIsNotGrouped() { /* projectID nil、對不到 Project */ }
func testTaskWorktreeIsNotMember() { XCTAssertFalse(isMember(ws(dir: "/a/l1-ems.worktrees/x"), of: project(root: "/a/l1-ems"))) }
func testSubdirectoryIsMember() { XCTAssertTrue(isMember(ws(dir: "/a/l1-ems/sub"), of: project(root: "/a/l1-ems"))) }
func testMembershipUsesPathComponentsNotStringPrefix() {
    XCTAssertFalse(isMember(ws(dir: "/a/l1-ems2"), of: project(root: "/a/l1-ems")))
    XCTAssertTrue(isMember(ws(dir: "/a/l1-ems/"), of: project(root: "/a/l1-ems")))
    // 真實暫存資料夾裡建 symlink，經過 symlink 仍算成員
}
func testNormalizedPullsMembersToFirstMemberKeepingOthersInOrder() { XCTAssertEqual(names(normalized([g1,x,g2,y,g3])), ["g1","g2","g3","x","y"]) }
func testNormalizedLeavesAlreadyAdjacentDocumentUnchanged() { /* 使用者現況：8 個，順序完全不變 */ }
func testJoiningMovesExistingWorkspaceToEndOfGroup() { XCTAssertEqual(names(joining(x, in: [x,y,g1,g2])), ["y","g1","g2","x"]) }
func testMovingBlockUpDownAndToEnd() {
    XCTAssertEqual(names(moving(block: [g1,g2], before: nil, in: [a,g1,g2,b])), ["a","b","g1","g2"])
    XCTAssertEqual(names(moving(block: [g1,g2], before: a.id, in: [a,g1,g2,b])), ["g1","g2","a","b"])
    XCTAssertEqual(names(moving(block: [g1,g2], before: b.id, in: [a,g1,g2,b])), ["a","g1","g2","b"])
}
```

- [ ] **Step 2: 跑 `WorkspaceOrderingTests`，確認失敗**

- [ ] **Step 3: 實作** — 路徑比對用 `WorkspaceManager.canonicalPath` 後比 `pathComponents`，不用字串前綴。

- [ ] **Step 4: 跑 `WorkspaceOrderingTests`，確認通過**

- [ ] **Step 5: Commit** — `Feat(Function): Define workspace group membership and ordering`

### Task 5: Manager 維持順序與收合狀態

**Files:**
- Modify: `Workspace/WorkspaceModels.swift:154-161`、`Workspace/WorkspaceManager.swift`（`createWorkspace`、`linkWorkspace`、`applySettings`、`deleteWorkspace`、`moveWorkspace`、`normalizedForLaunch`）
- Test: `Tests/SplexTests/WorkspaceGroupingManagerTests.swift`

**Interfaces:**
- Consumes: `WorkspaceOrdering.*`
- Produces：
  - `WorkspaceDocument.collapsedProjectIDs: Set<ProjectID>?`（預設 nil）
  - `WorkspaceManager.isGroupCollapsed(_: ProjectID) -> Bool`、`setGroupCollapsed(_: ProjectID, _: Bool)`
  - `WorkspaceManager.groupID(of: WorkspaceID) -> ProjectID?`
  - `WorkspaceManager.moveWorkspaces(_ block: [WorkspaceID], before: WorkspaceID?)`

- [ ] **Step 1: 寫失敗的測試**

```swift
func testOldDocumentWithoutCollapsedFieldDecodes() { /* 舊版 JSON 沒有這個 key → 全部展開 */ }
func testNewMemberGoesToEndOfGroupAndShiftsLaterNumbers() { /* [g1,g2,x]，新建同 Project 的 g3 → [g1,g2,g3,x] */ }
func testTaskWorkspaceStaysAtEndWithProjectID() {
    let id = try manager.createWorkspace(name: "t", workingDirectory: "/a/l1-ems.worktrees/t", linkToProject: false, select: false, projectID: project.id)
    XCTAssertEqual(manager.workspaces.last?.id, id); XCTAssertEqual(manager.workspace(id)?.projectID, project.id)
    XCTAssertNil(manager.groupID(of: id))
}
func testLinkingExistingWorkspaceJoinsGroup() { /* [x,y,g1,g2] 的 x 關聯 → [y,g1,g2,x] */ }
func testUnlinkingMiddleMemberKeepsGroupAdjacent() { /* applySettings 解除 g2 的關聯 → g1,g3 相鄰 */ }
func testChangingDirectoryOutOfProjectLeavesGroup() { /* applySettings 把目錄改到 Project 外 */ }
func testLoadNormalizesAndKeepsAdjacentOrder() { /* normalizedForLaunch：不相鄰會靠攏，相鄰不動 */ }
func testCollapsedStateClearedWhenGroupDissolves() { /* 收合後刪到剩 1 個 → isGroupCollapsed false，且載入時也清 */ }
func testSelectingHiddenMemberKeepsGroupCollapsed() { /* selectWorkspace(atIndex:)、selectAdjacentWorkspace、revealSession 後仍 collapsed */ }
func testMoveWorkspaceToStillTakesDocumentIndex() { /* 既有語意不變，加文件註解 */ }
```

- [ ] **Step 2: 跑 `WorkspaceGroupingManagerTests`，確認失敗**

- [ ] **Step 3: 實作** — 順序操作後都 `commit([.list])`；`setGroupCollapsed` 走 `commit([.list])` 才會存檔。

- [ ] **Step 4: 跑 `WorkspaceGroupingManagerTests`、`WorkspaceManagerTests`，確認通過**

- [ ] **Step 5: Commit** — `Feat(Function): Keep workspace groups adjacent and remember collapse`

### Task 6: `SidebarLayout`

**Files:**
- Create: `Workspace/SidebarLayout.swift`
- Test: `Tests/SplexTests/SidebarLayoutTests.swift`

**Interfaces:**
- Consumes: `WorkspaceOrdering.groups`、`SessionStatus.summary`
- Produces：
  - `struct SidebarGroup: Equatable { projectID, name, memberCount: Int, firstMember: WorkspaceID, isCollapsed: Bool, shortcutRange: ClosedRange<Int>?, hiddenStatus: SessionStatus?, waitingCount: Int }`
  - `enum SidebarEntry: Equatable { case group(SidebarGroup); case workspace(WorkspaceID, group: ProjectID?, shortcut: Int?) }`（Task 15 加 `.ssh`）
  - `enum SidebarDrag: Equatable { case workspace(WorkspaceID); case group(ProjectID) }`
  - `struct SidebarDrop: Equatable { let row: Int; let before: WorkspaceID? }`
  - `SidebarLayout.entries(workspaces:projects:collapsed:selected:status:) -> [SidebarEntry]`，`status: (WorkspaceID) -> SessionStatus?`
  - `SidebarLayout.drop(proposedRow: Int, dragging: SidebarDrag, entries: [SidebarEntry], workspaces: [WorkspaceModel]) -> SidebarDrop?`

- [ ] **Step 1: 寫失敗的測試**

```swift
func testExpandedGroupListsAllMembersWithNoStatus() { /* group.hiddenStatus nil，五個成員都在，編號 3...7 */ }
func testCollapsedKeepsSelectedAndWaitingAndFailedMembers() { /* 其餘隱藏；留下的成員依文件順序 */ }
func testHiddenStatusSummarizesOnlyHiddenMembers() { /* 收合：隱藏的有 RUN 與 IDLE → .running */ }
func testShortcutsDoNotChangeWhenCollapsed() { /* 留下的成員編號和展開時相同 */ }
func testShortcutRangeExcludesMembersBeyondNine() { /* 成員 8～11 → 8...9；全部超過 → nil */ }
func testWaitingCountForSpokenLabel() { /* 收合時 waitingCount 算所有成員 */ }
func testDropMemberOnlyInsideOwnGroup() { /* 拖到群組外 → nil；群組內 → row 與 before 正確 */ }
func testDropOutsiderIntoGroupRetargetsAboveOrBelow() { /* 上半部 → 群組列上方；下半部 → 群組後 */ }
func testDropGroupIntoOwnRangeIsRejected() { /* nil */ }
func testDropAtEndHasNilBefore() { /* before nil */ }
func testDropBeforeCollapsedGroupUsesFirstMember() { /* before == group.firstMember */ }
```

- [ ] **Step 2: 跑 `SidebarLayoutTests`，確認失敗**

- [ ] **Step 3: 實作** — 名稱來自 Project；`shortcut` 是文件索引 +1，第 10 個以後 nil。

- [ ] **Step 4: 跑 `SidebarLayoutTests`，確認通過**

- [ ] **Step 5: Commit** — `Feat(Function): Compute visible sidebar rows and drop rules`

### Task 7: Sidebar 畫出群組列

**Files:**
- Modify: `UI/WorkspaceSidebarViewController.swift`（`Row`、`reload`、`applySelection`、`heightOfRow`、`viewFor`、`rowViewForRow`、新增 `shouldSelectRow`、`SidebarGroupRowView`）
- Test: `Tests/SplexTests/SidebarGroupRowTests.swift`

**Interfaces:**
- Consumes: `SidebarLayout.entries`、`WorkspaceManager.setGroupCollapsed`
- Produces：
  - `Row` 改成 `enum { case workspace(WorkspaceRow); case group(SidebarGroup) }`，`var id: RowID`（Task 15 加 `.ssh`）
  - `enum RowID: Hashable { case workspace(WorkspaceID); case group(ProjectID) }`
  - `WorkspaceRow`：原本的 `Row` struct 加 `isGrouped: Bool`

- [ ] **Step 1: 寫失敗的測試**

```swift
func testGroupRowIs28PointsAndShowsNameRangeAndChevron() { /* 高度 28；文字含 "l1-ems"、"⌘3–7" */ }
func testClickingGroupRowOnlyTogglesCollapse() { /* 透過 tableView.action；selectedWorkspace 不變 */ }
func testGroupRowCannotBeSelected() { XCTAssertFalse(delegate.tableView!(table, shouldSelectRow: groupRow)) }
func testExpandedGroupRowHidesStatusCollapsedShowsHiddenSummary() { /* badge */ }
func testMemberNameIndentedAndTruncatesMiddleWithTooltip() { /* lineBreakMode == .byTruncatingMiddle、toolTip 是完整名稱；未分組維持 .byTruncatingTail */ }
func testGroupRowSpokenLabelAndTooltip() { XCTAssertEqual(row.accessibilityLabel(), "l1-ems，群組，5 個 Workspace，1 個在等你，已收合"); /* tooltip：完整名稱與成員數 */ }
func testRowsShiftingAboveSelectionDoesNotChangeSelectedWorkspace() {
    // 收合、選取最後一個成員；前面被藏的成員響鈴，列出現在選取列上方
    fake.simulateAttention(.bell); sidebar.reload()
    XCTAssertEqual(manager.selectedWorkspace?.id, selected)
    XCTAssertEqual(table.selectedRow, rowIndex(of: selected))
}
func testHiddenMemberTurningWaitFlashesWhenItAppears() { /* 收合中的成員轉 WAIT：列出現時 badge 收到 previous == 轉變前的狀態 */ }
func testReloadWithSameRowsDoesNotReloadTable() { /* Row 相等時不呼叫 reloadData，防止 Sidebar 閃爍 */ }
```

- [ ] **Step 2: 跑 `SidebarGroupRowTests`、`SidebarContextMenuTests`，確認失敗**

- [ ] **Step 3: 實作**

`tableView.target/action` 處理群組列點擊。`reloadData` 用 `isApplyingSelection = true` 包住，避免選取事件在列變動時切換 Workspace。`previousStatuses` 要比對所有 Workspace 的上一輪狀態，不能只看可見列，否則被藏的成員轉 WAIT 時不會閃爍。`rowViewForRow` 群組列不畫卡片。狀態欄沿用 `StatusBadge` 完整版 52pt；展開時留寬但隱藏（The Fixed Column Rule）；成員名稱約束多內縮 8pt；chevron 用 SF Symbol `chevron.right`／`chevron.down`，放列尾，不做動畫。

- [ ] **Step 4: 跑 `SidebarGroupRowTests`、`SidebarContextMenuTests`、`MainWindowLayoutTests`，確認通過**

- [ ] **Step 5: Commit** — `Feat(Views): Show collapsible project groups in the sidebar`

### Task 8: 拖放與右鍵改用識別值

**Files:**
- Modify: `UI/WorkspaceSidebarViewController.swift:18,444-449,464-476,545-592`
- Test: `Tests/SplexTests/SidebarGroupRowTests.swift`、`Tests/SplexTests/SidebarContextMenuTests.swift`

**Interfaces:**
- Consumes: `SidebarLayout.drop`、`WorkspaceManager.moveWorkspaces`
- Produces: `contextMenuTarget: RowID?`（取代 `contextMenuRow`）、`draggingItem: SidebarDrag?`（`pasteboardWriterForRow` 設定，拖曳結束清掉；取代剪貼簿裡的列號）

- [ ] **Step 1: 寫失敗的測試**

```swift
func testRightClickActsOnOriginalWorkspaceAfterRowsShift() { /* prepareContextMenu 後列變動，動作仍作用在原 Workspace */ }
func testGroupRowDragMovesWholeBlock() { /* acceptDrop 後成員整段移動、順序不變 */ }
func testCollapsedMemberCannotBeDragged() { XCTAssertNil(writer(forRow: visibleMemberRow)) }
func testDropAtEndBeyondDocumentCountWorks() { /* 列號大於文件索引時放到尾端真的移動 */ }
func testTerminalTransferOntoGroupRowIsRejected() { /* validateDrop 回傳 [] */ }
func testGroupRowContextMenuOffersExpandCollapse() { /* 群組列：只有「展開」或「收合」 */ }
```

- [ ] **Step 2: 跑這兩個測試類別，確認失敗**

- [ ] **Step 3: 實作** — `prepareContextMenu` 依列的種類重建選單；計時器在 `.common` 模式，選單與拖曳期間列會變動，所以不能存列號（spec 7）。

- [ ] **Step 4: 跑同樣的測試，確認通過**

- [ ] **Step 5: Commit** — `Fix(Views): Track sidebar drags and menus by row identity`

### Task 9: 群組的鍵盤與選單

**Files:**
- Modify: `UI/WorkspaceSidebarViewController.swift:596-606`、`UI/MainMenu.swift:58-93`、`UI/MainWindowController.swift`
- Test: `Tests/SplexTests/SidebarGroupRowTests.swift`、`Tests/SplexTests/MainMenuShortcutTests.swift`

**Interfaces:**
- Consumes: `WorkspaceManager.groupID(of:)`、`setGroupCollapsed`
- Produces: `MainWindowController.toggleSelectedGroup(_:)`

- [ ] **Step 1: 寫失敗的測試**

```swift
func testLeftArrowCollapsesAndRightArrowExpandsSelectedMembersGroup() { /* keyCode 123／124 */ }
func testArrowsPassThroughWhenSelectionIsNotInAGroup() { /* 不改任何群組 */ }
func testWorkspaceMenuHasToggleGroupItem() { /* 「展開／收合目前的群組」存在；選取不在群組內時停用 */ }
```

- [ ] **Step 2: 跑這兩個測試類別，確認失敗**

- [ ] **Step 3: 實作** — `↑`／`↓` 維持表格原生行為，因為群組列不可選取，會自動略過。

- [ ] **Step 4: 跑同樣的測試，確認通過**

- [ ] **Step 5: Commit** — `Feat(Views): Toggle workspace groups from the keyboard and menu`

---

## 階段三：SSH 區段

依賴階段一、二。完成後走完 spec 9 的實機驗收。

### Task 10: `initial_input` 啟動（風險閘門）

這是 spec 第 3 節決定 13 的前提，對抗檢視只用模擬實驗驗證過。**整合測試失敗就停下來回報，不要往下做，也不要自行改回 `command`。**

**Files:**
- Modify: `Workspace/WorkspaceManager.swift:28-31,990-1008`、`Terminal/TerminalSession.swift:4-14`、`Terminal/Ghostty/GhosttyTerminalSession.swift:396-397`
- Test: `Tests/SplexTests/GhosttyTerminalIntegrationTests.swift`、`Tests/SplexTests/WorkspaceManagerTests.swift`

**Interfaces:**
- Produces: `SessionLaunch.command: String?`、`SessionLaunch.initialInput: String?`（預設 nil）；`TerminalSessionConfiguration.initialInput: String?`（預設 nil）

- [ ] **Step 1: 寫失敗的測試**

```swift
func testInitialInputRunsInDefaultShell() throws {
    let session = try startSession(TerminalSessionConfiguration(initialInput: "echo marker-$((40+2))\n"))
    waitForLine(in: session, timeout: 15, description: "輸入被執行") { $0 == "marker-42" }
}
func testInitialInputShellHasShellIntegration() throws {
    let session = try startSession(TerminalSessionConfiguration(initialInput: "cd /private/tmp\n"))
    waitUntil("OSC 7 回報", timeout: 15, condition: { session.workingDirectory == "/private/tmp" })
}
// WorkspaceManagerTests
func testInitialInputIsNotPersistedAndSkipsCommand() {
    let id = try manager.createWorkspace(name: "a", workingDirectory: "/work", linkToProject: false,
        firstLaunch: SessionLaunch(command: nil, environment: [:], initialInput: "ssh host\n"))
    XCTAssertNil(engine.createdSessions.last?.configuration.command)
    XCTAssertEqual(engine.createdSessions.last?.configuration.initialInput, "ssh host\n")
    XCTAssertNil(manager.workspace(id)?.sessions.values.first?.configuration.initialInput)
}
```

- [ ] **Step 2: 跑這兩個測試類別，確認失敗**

- [ ] **Step 3: 實作** — `startSession` 把 `launch.initialInput` 設到區域變數 `configuration`，不寫回 metadata；`makeSurface` 設 `surfaceConfig.initial_input = duplicate(configuration.initialInput)`。

- [ ] **Step 4: 跑同樣的測試，確認通過；失敗就停下來回報**

- [ ] **Step 5: Commit** — `Feat(Function): Start sessions with initial shell input`

### Task 11: 保存的連線

**Files:**
- Create: `Workspace/LossyArray.swift`
- Modify: `Workspace/Identifiers.swift`、`Workspace/WorkspaceModels.swift`、`Workspace/WorkspaceManager.swift`
- Test: `Tests/SplexTests/SSHConnectionTests.swift`

**Interfaces:**
- Consumes: `SSHCommand`
- Produces：
  - `SSHConnectionID`（`TypedID`）；`struct SSHConnection: Codable, Equatable, Identifiable, Sendable { let id; var name: String; var command: SSHCommand }`
  - `struct LossyArray<Element: Codable>: Codable, Equatable`，解碼壞掉的元素時丟棄並記錄
  - `WorkspaceModel.sshConnections: LossyArray<SSHConnection>?`；`SessionMetadata.sshConnectionID: SSHConnectionID?`
  - `enum SSHConnectionError: Error, Equatable { case workspaceNotFound, duplicate }`，`message`：「這個 Workspace 已不存在。」「這個 Workspace 已經有相同參數的連線。」
  - `WorkspaceManager.sshConnections(in: WorkspaceID) -> [SSHConnection]`
  - `addSSHConnection(name: String, command: SSHCommand, to: WorkspaceID) throws -> SSHConnectionID`（名稱空白用 `destination`）
  - `updateSSHConnection(_: SSHConnectionID, name: String, command: SSHCommand, in: WorkspaceID) throws`
  - `removeSSHConnection(_: SSHConnectionID, in: WorkspaceID)`

- [ ] **Step 1: 寫失敗的測試**

```swift
func testOldDocumentDecodes() { /* 舊 JSON 沒有新欄位 → sshConnections(in:) 空 */ }
func testBrokenConnectionIsDroppedOthersKept() { /* JSON 一筆 arguments 型別錯：只丟那一筆，Workspace 都還在 */ }
func testAddUsesDestinationWhenNameBlank() { /* "  " → "u@host" */ }
func testAddRejectsDuplicateArgumentsAndMissingWorkspace() { /* .duplicate、.workspaceNotFound */ }
func testUpdateAllowsKeepingOwnArguments() { /* 改名不算重複；改成別筆的參數算 */ }
func testConnectionsSurviveRoundTrip() { /* encode → decode 相等 */ }
```

- [ ] **Step 2: 跑 `SSHConnectionTests`，確認失敗**

- [ ] **Step 3: 實作** — 做法比照 `ProjectModel.checkSettings`：一筆壞掉不能讓 `VersionedJSONFile` 把整份 `workspaces.json` 當損毀。

- [ ] **Step 4: 跑 `SSHConnectionTests`，確認通過**

- [ ] **Step 5: Commit** — `Feat(Function): Store SSH connections per workspace`

### Task 12: 項目與窗格的對應

**Files:**
- Modify: `Workspace/WorkspaceManager.swift`（`refreshStatuses`、`reconcileAttention`、`transfer`、`removeSSHConnection`）
- Test: `Tests/SplexTests/SSHEntryMappingTests.swift`

**Interfaces:**
- Consumes: `TerminalSession.sshCommand`、`sshConnections(in:)`
- Produces：
  - `struct SSHEntry: Equatable { enum ID: Hashable { case saved(SSHConnectionID); case unsaved(SSHCommand) }; let id: ID; let name: String; let command: SSHCommand; let sessions: [SessionID]; var isConnected: Bool; var isSaved: Bool }`
  - `WorkspaceManager.sshEntries(in: WorkspaceID) -> [SSHEntry]`（保存的依清單順序在前，未保存的依窗格順序在後）
  - `WorkspaceManager.saveUnsavedSSH(_: SSHCommand, in: WorkspaceID) throws -> SSHConnectionID`（`containsSecretTool` 時丟 `SSHCommandError.secretTool`）
  - 執行期 `launchedSSH: [SessionID: LaunchedSSH]`，`LaunchedSSH { connection: SSHConnectionID?, command: SSHCommand, startedAt: Date, hasStarted: Bool }`（spec 5.2 的表加上判斷轉換需要的欄位）；`func markLaunched(_ session: SessionID, connection: SSHConnectionID?, command: SSHCommand)` 給 Task 13 用

- [ ] **Step 1: 寫失敗的測試**

```swift
func testSavedWithoutPanesIsDisconnected() { /* isConnected false */ }
func testManualSshWithSameArgumentsMapsToSavedAndFillsID() { /* sessions 含窗格；metadata.sshConnectionID == 該連線 */ }
func testDifferentArgumentsBecomeUnsavedAndClearStaleID() { /* ssh -p 22 a 和 ssh a -p 22 不同；舊 ID 清成 nil */ }
func testPanesWithSameUnsavedArgumentsMergeIntoOneEntry() { /* sessions.count == 2 */ }
func testUnsavedEntryDisappearsWhenSshEnds() { /* sshCommand nil 後 refresh → 不在清單 */ }
func testPendingLaunchCountsAsConnectedBeforeDetected() { /* markLaunched 後 sshCommand 還是 nil → isConnected */ }
func testPendingLaunchExpiresAfterTenSeconds() { /* 注入 now：+9 秒還在、+10 秒移除 */ }
func testLaunchedWithAliasArgumentsStaysMappedToConnection() { /* 啟動後 sshCommand 是 [-A, host]，保存的是 [host] → 仍屬該連線，沒有多一個未保存項目 */ }
func testLaunchedEntryClearedWhenSshEnds() { /* 開始過後讀到 nil → 移除；之後手打別的不會算到舊連線 */ }
func testClosingPaneDuringPendingLaunchRemovesEntry() { /* closePane 後 isConnected false，launchedSSH 清掉 */ }
func testTransferClearsIDAndLaunchedRecord() { /* 拖到別的 Workspace：在新處是未保存項目 */ }
func testRemovingConnectionKeepsPaneAsUnsaved() { /* 窗格不被結束；ID 與紀錄清掉 */ }
func testSaveUnsavedLinksLivePanesAndRejectsSecretTool() { /* 連線中的窗格對到新連線；含 sshpass → throw */ }
func testEditingConnectionKeepsLaunchedPanesMapped() { /* updateSSHConnection 後 Splex 開的窗格仍算這個連線 */ }
```

- [ ] **Step 2: 跑 `SSHEntryMappingTests`，確認失敗**

- [ ] **Step 3: 實作** — 對應順序照 spec 5.2；`refreshStatuses` 裡更新。只有值真的改變才 `mutateSession`，否則每 2 秒存一次檔。

- [ ] **Step 4: 跑 `SSHEntryMappingTests`，確認通過**

- [ ] **Step 5: Commit** — `Feat(Function): Map panes running ssh to connection entries`

### Task 13: 開啟與重連

**Files:**
- Modify: `Terminal/ProcessDetails.swift`、`Terminal/TerminalSession.swift`、`Terminal/Ghostty/GhosttyTerminalSession.swift`、`Tests/SplexTests/FakeTerminalEngine.swift`、`Workspace/WorkspaceManager.swift`（`split`、`addTab`、`restart`、`terminalSessionDidReceiveUserInput`、`agentPane`）、`UI/MainWindowController.swift`
- Test: `Tests/SplexTests/SSHOpenTests.swift`、`Tests/SplexTests/ProcessDetailsTests.swift`

**Interfaces:**
- Consumes: `SSHEntry`、`SSHCommand.launchInput`、`SessionLaunch.initialInput`、`LaunchedSSH`
- Produces：
  - `ProcessDetails.hasChildProcesses(pid: pid_t) -> Bool`（`proc_listchildpids`）
  - `TerminalSession.hasForegroundChildProcesses: Bool`；`FakeTerminalSession` 可寫
  - `enum SSHOpenMode { case jumpOrOpen, openAnother }`
  - `WorkspaceManager.openSSH(_: SSHEntry.ID, in: WorkspaceID, mode: SSHOpenMode) -> SessionID?`
  - `MainWindowController.openSSH(_: SSHEntry.ID, in: WorkspaceID, mode: SSHOpenMode)`
  - 執行期 `reconnectableSessions: Set<SessionID>`

- [ ] **Step 1: 寫失敗的測試**

```swift
func testSwitchesToWorkspaceFirst() { /* 目標不是目前的 Workspace */ }
func testJumpsToConnectedPaneAndCyclesThroughMany() { /* 兩個窗格：連點輪流；不新增 Session */ }
func testDoubleClickOpensOnlyOneConnection() { /* 連呼叫兩次 → createdSessions 只多一個 */ }
func testSplitsRightFromActivePane() { /* layout 多一個 pane；configuration.initialInput == launchInput；metadata.sshConnectionID 寫入 */ }
func testOpensNewTabWhenWorkspaceHasNoTabs() { /* tabs 從 0 到 1 */ }
func testIgnoresDefaultCommand() { /* settings.defaultCommand 有值：command 仍是 nil */ }
func testReusesPaneWhenAtPromptNoChildrenNoKeysAfterSshEnded() { /* 同一個 Pane，新 SessionID，舊 Session 被 close，Pane 沒被關掉 */ }
func testDoesNotReuseWhenShellHasChildProcesses() { /* hasForegroundChildProcesses true → 分割 */ }
func testDoesNotReuseAfterUserTypedSinceSshEnded() { /* simulateUserInput → 分割；沒有待處理提示時也要算 */ }
func testExitKeystrokeBeforeReturnToPromptDoesNotBlockReuse() { /* 按鍵發生在輪詢看到回到提示字元之前 → 仍可重用（N3） */ }
func testReuseCandidatesFollowAgentPaneOrder() { /* 目前 Tab 作用中窗格優先 */ }
func testRestartsStoppedPaneDirectly() { /* terminateSessions 後 Pane 停止 → 同一個 Pane 啟動，不分割 */ }
func testOpenAnotherSkipsJump() { /* 已連線仍開新的 */ }
func testOpenAnotherForUnsavedHasNoConnectionID() { /* launched.connection nil，metadata.sshConnectionID nil */ }
func testRelaunchDoesNotReconnectButReusesSamePaneOnClick() {
    // prepareForTermination → 新 manager → restoreSessionsFromLastRun
    XCTAssertNil(fake.configuration.initialInput)        // 沒有重連
    XCTAssertEqual(entry.isConnected, false)
    // isAtShellPrompt = true 之後 openSSH：同一個 Pane
}
func testRelaunchClickBeforeShellReadyOpensNewPane() { /* isAtShellPrompt false → 分割 */ }
func testDefaultCommandWorkspaceRelaunchOpensNewPane() { /* 重開跑 defaultCommand，第 3 步不成立 */ }
// MainWindowController
func testOpenFromCoveredWorkspaceClosesGitHistoryAndFocusesTerminal() { /* Git 歷史開著 → 收起；firstResponder 是終端機 */ }
// ProcessDetailsTests
func testHasChildProcessesReflectsRealChildren() { /* 自己 spawn /bin/sleep：getpid() true；sleep 的 pid false */ }
```

- [ ] **Step 2: 跑 `SSHOpenTests`、`ProcessDetailsTests`，確認失敗**

- [ ] **Step 3: 實作**

判斷順序照 spec 5.3。`split`、`addTab` 接受 `launch` 並回傳新的 `SessionID`。從 `agentPane(running:in:)` 抽出 `panesInSearchOrder(of:)` 共用。`restart` 加 `launch` 參數、複製 `sshConnectionID`，有 ID 時加入 `reconnectableSessions`（`restoreSessionsFromLastRun` 要用）；要換活著的 Session 就先 `sessions.terminate`（`close()` 把 `surface` 設 nil，回呼被 guard 擋掉，不會關 Pane）。`reconnectableSessions` 在輪詢第一次看到窗格從 `ssh` 回到提示字元時加入；`terminalSessionDidReceiveUserInput` 移除它的那一行要放在既有 `guard` 之前，否則沒有待處理提示時會被跳過。`MainWindowController.openSSH` 走和 `reveal` 相同的順序。

- [ ] **Step 4: 跑 `SSHOpenTests`、`ProcessDetailsTests`、`WorkspaceManagerTests`，確認通過**

- [ ] **Step 5: Commit** — `Feat(Function): Open and reconnect SSH panes`

### Task 14: 連線 Sheet

**Files:**
- Create: `Terminal/SSHConfigHosts.swift`、`UI/SSHConnectionSheet.swift`
- Test: `Tests/SplexTests/SSHConfigHostsTests.swift`、`Tests/SplexTests/SSHConnectionSheetTests.swift`

**Interfaces:**
- Consumes: `SSHCommand.parse`、`addSSHConnection`、`updateSSHConnection`
- Produces：
  - `SSHConfigHosts.hosts(fromConfigText: String) -> [String]`、`SSHConfigHosts.load(path: String = "~/.ssh/config") -> [String]`
  - `SSHConnectionSheet.present(workspaceID: WorkspaceID, editing: SSHConnectionID?, manager: WorkspaceManager, window: NSWindow, hosts: [String] = SSHConfigHosts.load())`

- [ ] **Step 1: 寫失敗的測試**

```swift
func testParsesCommonConfigForms() {
    let text = "# c\nHost a b\n  host\tc\nHost=d\nHost *\nHost e*\nHost !f\nHost g?\n  HostName x\n"
    XCTAssertEqual(SSHConfigHosts.hosts(fromConfigText: text), ["a","b","c","d"])
}
func testMissingFileReturnsEmpty() { XCTAssertEqual(SSHConfigHosts.load(path: "/no/such/file"), []) }
func testInvalidInputShowsReasonAndStaysOpen() { /* "host uptime"：顯示 SSHCommandError.notInteractive.message，sheet 沒關，清單沒變 */ }
func testValidInputAddsAndCloses() { /* "u@host -p 2222"，名稱空白 → 清單多一筆，名稱 u@host */ }
func testDuplicateShowsReason() { /* SSHConnectionError.duplicate.message */ }
func testEditingPrefillsAndUpdates() { /* 欄位帶入既有值；存檔後更新 */ }
func testComboBoxOffersConfigHosts() { /* 注入 hosts */ }
func testSavingAfterWorkspaceDeletedShowsErrorInsteadOfCrashing() { /* 開著時 deleteWorkspace → 顯示 workspaceNotFound.message */ }
```

- [ ] **Step 2: 跑這兩個測試類別，確認失敗**

- [ ] **Step 3: 實作** — 版面與結構比照 `UI/WorkspaceSettingsSheet.swift`。欄位標題「連線目標」「名稱」；按鈕「取消」「儲存」，Return 觸發儲存。

- [ ] **Step 4: 跑這兩個測試類別，確認通過**

- [ ] **Step 5: Commit** — `Feat(Views): Add and edit SSH connections in a sheet`

### Task 15: Sidebar 的 SSH 列

**Files:**
- Modify: `Workspace/SidebarLayout.swift`、`UI/WorkspaceSidebarViewController.swift`、`UI/MainWindowController.swift:146-160`
- Test: `Tests/SplexTests/SidebarLayoutTests.swift`、`Tests/SplexTests/SidebarSSHRowTests.swift`、`Tests/SplexTests/SidebarContextMenuTests.swift`

**Interfaces:**
- Consumes: `sshEntries(in:)`、`saveUnsavedSSH`、`removeSSHConnection`、`SSHConnectionSheet.present`、`MainWindowController.openSSH`
- Produces：
  - `SidebarEntry.ssh(WorkspaceID, SSHEntry)`；`SidebarLayout.entries` 加參數 `sshEntries: (WorkspaceID) -> [SSHEntry]`
  - `Row.ssh`；`RowID.ssh(WorkspaceID, SSHEntry.ID)`
  - `WorkspaceSidebarViewController.onOpenSSH: ((SSHEntry.ID, WorkspaceID, SSHOpenMode) -> Void)?`

- [ ] **Step 1: 寫失敗的測試**

```swift
// SidebarLayoutTests
func testSSHRowsFollowTheirWorkspaceAndHideWithHiddenMember() { /* 收合時隱藏的成員，SSH 列也隱藏；留下的成員，SSH 列留著 */ }
func testDropBetweenWorkspaceAndItsSSHRowsRetargetsAfterThem() { /* row 在 SSH 列之後 */ }
// SidebarSSHRowTests
func testSSHRowIs24PointsWithTokenAndName() { /* 高度 24；"SSH"、名稱；lineBreakMode .byTruncatingHead；沒有 [SSH]、連線中字樣 */ }
func testConnectedRowShowsBadgeDisconnectedRowIsDimmed() { /* 連線中 badge 符號版；未連線 badge 隱藏、名稱 secondaryLabelColor */ }
func testRemoteBellShowsWaitOnSSHRow() { /* 讀 status(of:) */ }
func testClickOpensEntry() { /* onOpenSSH 收到 .jumpOrOpen */ }
func testSSHRowCannotBeSelected() { /* shouldSelectRow false */ }
func testSaveButtonOnlyOnUnsavedAndOnlyWhileHovered() { /* 預設隱藏；滑過才出現；按下呼叫 saveUnsavedSSH */ }
func testTooltipAndSpokenLabel() {
    XCTAssertEqual(row.accessibilityLabel(), "autoserver，SSH，連線中，按下切換窗格")
    XCTAssertEqual(disconnected.accessibilityLabel(), "pj2603018-1，SSH，未連線，按下連線")
    // tooltip：完整指令、窗格數、狀態
}
func testTerminalDropOnSSHRowTargetsItsWorkspace() { /* validateDrop 成立，目標是所屬 Workspace */ }
func testSSHRowAppearingAboveSelectionKeepsSelection() { /* 選取在下方，上方 Workspace 手打 ssh */ }
func testUnchangedEntriesDoNotReloadTable() { /* 連續輪詢不呼叫 reloadData */ }
// SidebarContextMenuTests
func testContextMenuBySSHRowKind() {
    XCTAssertEqual(titles(forSaved), ["連線","再開一個區塊","編輯…","刪除"])
    XCTAssertEqual(titles(forUnsaved), ["保存","再開一個區塊"])
}
func testWorkspaceMenuAddsNewSSHConnection() { /* 既有項目加「新增 SSH 連線…」 */ }
```

- [ ] **Step 2: 跑這三個測試類別，確認失敗**

- [ ] **Step 3: 實作** — 新增 `SidebarSSHRowView`。狀態欄沿用固定 52pt，`StatusBadge` 只有符號版靠左；多個窗格取 `SessionStatus.summary`。保存按鈕用 `NSTrackingArea` 控制。`Row` 相等時不重載。

- [ ] **Step 4: 跑這三個測試類別，加上 `SidebarGroupRowTests`、`MainWindowLayoutTests`，確認通過**

- [ ] **Step 5: Commit** — `Feat(Views): List SSH connections under each workspace`

### Task 16: SSH 選單與 `⌥⌘S`

**Files:**
- Create: `UI/SSHMenuBuilder.swift`
- Modify: `UI/MainMenu.swift:137-167`、`UI/MainWindowController.swift`、`UI/WorkspaceSidebarViewController.swift`（`present`）、`UI/WorkspaceActions.swift:72-85`
- Test: `Tests/SplexTests/SSHMenuTests.swift`、`Tests/SplexTests/MainMenuShortcutTests.swift`

**Interfaces:**
- Consumes: `sshEntries(in:)`、`MainWindowController.openSSH`、`SSHConnectionSheet.present`
- Produces：
  - `SSHMenuBuilder.fill(_ menu: NSMenu, workspaceID: WorkspaceID?, activePaneEntry: SSHEntry?, target: AnyObject)`
  - `MainWindowController.presentSSHMenu(_:)`、`openSSHMenuItem(_:)`（`representedObject` 帶項目）、`saveActivePaneSSH(_:)`、`newSSHConnection(_:)`、`editSSHConnection(_:)`、`deleteSSHConnection(_:)`
  - `WorkspaceActions.sshDeletionNote(count: Int) -> String?`

- [ ] **Step 1: 寫失敗的測試**

```swift
func testOptionCommandSIsFreeAndAssigned() { /* 「終端機」選單有 ⌥⌘S，沒有其他項目衝突 */ }
func testTerminalMenuHasSSHSubmenu() { /* 「SSH 連線」子選單存在 */ }
func testMenuListsEntriesThenManagementItems() {
    XCTAssertEqual(titles(menu), ["autoserver","pj2603018-1","","保存目前窗格的連線","新增 SSH 連線…","編輯","刪除"])
}
func testHoldingOptionOffersOpenAnother() { /* 每個項目有 isAlternate、⌥、標題「再開一個區塊：名稱」，動作帶 .openAnother */ }
func testSaveItemEnabledOnlyForUnsavedActivePane() { /* 作用中窗格不是未保存項目時停用 */ }
func testEmptyListShowsDisabledHint() { /* 比照 makeProjectsMenu 的 disabledItem：「這個 Workspace 還沒有 SSH 連線」 */ }
func testSSHActionsAreNotTerminalActions() { /* 不在 MainWindowController.terminalActions，開著 Git 歷史仍可用 */ }
func testDeletionNote() { XCTAssertEqual(WorkspaceActions.sshDeletionNote(count: 3), "也會一併刪除 3 個 SSH 連線設定。"); XCTAssertNil(WorkspaceActions.sshDeletionNote(count: 0)) }
```

- [ ] **Step 2: 跑 `SSHMenuTests`、`MainMenuShortcutTests`，確認失敗**

- [ ] **Step 3: 實作**

「終端機」選單新增「SSH 連線」子選單（`menuNeedsUpdate` 時用 `SSHMenuBuilder.fill` 填內容）與 `⌥⌘S` 的「選擇 SSH 連線…」。彈出方式比照 `⇧⌘O` 的 `present(_:anchoredTo:)`：錨定選取的 Workspace 列，Sidebar 收起時在視窗中央。`deleteWorkspace` 與 `MainWindowController.discardTask` 的 detail 都接上 `sshDeletionNote`。

- [ ] **Step 4: 跑 `SSHMenuTests`、`MainMenuShortcutTests`，確認通過**

- [ ] **Step 5: Commit** — `Feat(Views): Reach SSH connections from the menu and keyboard`

### Task 17: 文件與全套驗證

**Files:**
- Modify: `DESIGN.md`、`PRODUCT.md`、`README.md`、`UI/StatusLegendWindowController.swift`、`Docs/specs/2026-11-07-workspace-groups-ssh-design.md:3`
- Test: `Tests/SplexTests/StatusLegendTests.swift`

**Interfaces:**
- Consumes: 全部前面 task 的成果

- [ ] **Step 1: 寫失敗的測試** — 說明面板包含群組列的編號範圍（`⌘3–7`）與 `SSH` 列的說明。

- [ ] **Step 2: 跑該測試，確認失敗**

- [ ] **Step 3: 更新說明面板與文件** — `DESIGN.md`：群組列 28pt、SSH 列 24pt、`SSH` 文字、灰字代表未連線。`PRODUCT.md` Capabilities。`README.md` 功能說明。spec 開頭的狀態改成「已實作」並寫 commit 範圍。

- [ ] **Step 4: 跑全部測試**

執行測試指令，不加 `-only-testing`。先確認螢幕亮著（螢幕關閉時 `MainWindowLayoutTests` 的動畫測試會失敗）。已知偶發：`GhosttyColorSchemeTests.testConditionalThemeFollowsSplexAppearance`、`WorkspaceIntegrationTests.testSwitchingWorkspacesKeepsShellRunningAndOnlyShowsSelectedWorkspace`，單獨重跑通過要照實回報跑了幾次。Expected: `** TEST SUCCEEDED **`。

- [ ] **Step 5: Commit** — `Docs(Project): Describe workspace groups and SSH connections`

- [ ] **Step 6: 交給使用者實機驗收** — 請使用者用 `./Scripts/dev.sh run` 走 spec 9 的 11 項。不要代為連線真實主機，也不要 push。
