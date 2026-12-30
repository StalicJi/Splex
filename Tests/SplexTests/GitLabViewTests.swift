import AppKit
import XCTest
@testable import Splex

private struct FailingTokenReader: GitLabTokenReading {
    let error: GitLabError
    func read() async throws(GitLabError) -> String { throw error }
}

/// 收到 GitLabActions 的假 responder，接在 view controller 後面，驗證按鈕沿 responder chain 送出的動作。
@MainActor
private final class RecordingActions: NSResponder, GitLabActions {
    var received: [Selector] = []
    func toggleGitLab(_ sender: Any?) { received.append(#selector(GitLabActions.toggleGitLab(_:))) }
    func refreshGitLab(_ sender: Any?) { received.append(#selector(GitLabActions.refreshGitLab(_:))) }
    func openGitLabItemInBrowser(_ sender: Any?) { received.append(#selector(GitLabActions.openGitLabItemInBrowser(_:))) }
    func copyGitLabLink(_ sender: Any?) { received.append(#selector(GitLabActions.copyGitLabLink(_:))) }
    func copyGitLabPrompt(_ sender: Any?) { received.append(#selector(GitLabActions.copyGitLabPrompt(_:))) }
    func openIssueTask(_ sender: Any?) { received.append(#selector(GitLabActions.openIssueTask(_:))) }
    func showIssueBotMenu(_ sender: Any?) { received.append(#selector(GitLabActions.showIssueBotMenu(_:))) }
}

@MainActor
private final class FixedScaleTestWindow: NSWindow {
    private let scale: CGFloat
    var mouseLocation: NSPoint?
    override var backingScaleFactor: CGFloat { scale }
    override var isKeyWindow: Bool { mouseLocation != nil || super.isKeyWindow }
    override var mouseLocationOutsideOfEventStream: NSPoint { mouseLocation ?? super.mouseLocationOutsideOfEventStream }

    init(contentRect: NSRect, scale: CGFloat) {
        self.scale = scale
        super.init(contentRect: contentRect, styleMask: [.titled], backing: .buffered, defer: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("FixedScaleTestWindow 不支援從 Interface Builder 建立")
    }
}

/// 清單與詳細內容：離屏視窗＋假環境（假 token、假傳輸層、假範圍探測器、獨立的 UserDefaults 與剪貼簿），
/// 不連網路、不執行 git 或 gh。
@MainActor
final class GitLabViewTests: XCTestCase {
    private static let webLocation = IssueLocation(directory: "/repo/web", isSSHPane: false)
    private static let apiLocation = IssueLocation(directory: "/repo/api-v2", isSSHPane: false)
    private static let demoLocation = IssueLocation(directory: "/repo/demo", isSSHPane: false)

    private var suiteName = ""
    private var defaults: UserDefaults!
    private var preferences: GitLabPreferences!
    private var transport: GitLabFakeTransport!
    private var board: GitLabBoard!
    private var gitHubTransport: GitLabFakeTransport!
    private var gitHubBoard: GitLabBoard!
    private var gitHubEnabled = true
    private var probe: ScopeFakeProbe!
    private var resolver: IssueScopeResolver!
    private var openSettingsCount = 0
    private var pasteboard: NSPasteboard!
    private var opened: [URL] = []
    private var controller: GitLabViewController!
    private var window: NSWindow!
    private var closeCount = 0
    private let splitFramesKey = "NSSplitView Subview Frames SplexGitLabSplit"

    private lazy var fetchedAt: Date = Calendar.current.date(bySettingHour: 10, minute: 42, second: 0, of: Date())!

    override func setUp() async throws {
        suiteName = "SplexTests-\(UUID())"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.set(IssueListFilter.related.rawValue, forKey: IssueListFilter.defaultsKey)
        transport = GitLabFakeTransport()
        transport.set("user", .respond(GitLabJSON.user))
        gitHubTransport = GitLabFakeTransport()
        gitHubTransport.set("user", .respond(GitHubTestJSON.user))
        gitHubEnabled = true
        probe = ScopeFakeProbe()
        probe.set("/repo/web", .url("http://gitlab.internal/group/web.git"))
        probe.set("/repo/api-v2", .url("http://gitlab.internal/group/api-v2.git"))
        probe.set("/repo/demo", .url("https://github.com/octo/demo.git"))
        resolver = IssueScopeResolver(probe: probe)
        pasteboard = NSPasteboard(name: .init("SplexTests-\(UUID())"))
        opened = []
        closeCount = 0
        openSettingsCount = 0
        UserDefaults.standard.removeObject(forKey: splitFramesKey)
        makeBoard(tokenReader: GitLabFakeTokenReader(counter: GitLabCallCounter()))
        makeGitHubBoard(tokenReader: GitLabFakeTokenReader(counter: GitLabCallCounter()))
    }

    override func tearDown() async throws {
        board?.cancelAll()
        gitHubBoard?.cancelAll()
        window?.orderOut(nil)
        controller = nil
        window = nil
        defaults.removePersistentDomain(forName: suiteName)
        pasteboard.releaseGlobally()
        UserDefaults.standard.removeObject(forKey: splitFramesKey)
    }

    // MARK: 測試用工具

    private func makeBoard(tokenReader: any GitLabTokenReading) {
        preferences = GitLabPreferences(defaults: defaults)
        preferences.save(URL(string: "http://gitlab.internal"))
        let fake = transport!
        board = GitLabBoard(environment: .gitLab(
            preferences: preferences,
            tokenReader: tokenReader,
            makeTransport: { fake },
            seenStore: GitLabSeenStore(defaults: defaults),
            now: { [unowned self] in fetchedAt }))
    }

    private func makeGitHubBoard(tokenReader: any GitLabTokenReading) {
        let fetchedAt = fetchedAt
        gitHubBoard = GitLabBoard(environment: .fakeGitHub(
            isEnabled: { [unowned self] in gitHubEnabled },
            tokenReader: tokenReader, transport: gitHubTransport, defaults: defaults, now: { fetchedAt }))
    }

    /// 建立畫面；有 `location` 時打開清單並等範圍判斷完成（預設是 GitLab 的 `group/web`）。
    private func makeController(
        width: CGFloat = 900, location: IssueLocation? = webLocation, backingScaleFactor: CGFloat? = nil
    ) async {
        controller = GitLabViewController(
            gitLabBoard: board, gitHubBoard: gitHubBoard, resolver: resolver,
            settings: { [unowned self] in
                IssueScopeSettings(gitLabBaseURL: preferences.baseURL, isGitHubEnabled: gitHubEnabled)
            },
            pasteboard: pasteboard, openURL: { [unowned self] in opened.append($0) },
            openSettings: { [unowned self] in openSettingsCount += 1 },
            pendingDelay: .milliseconds(50), defaults: defaults)
        controller.onClose = { [unowned self] in closeCount += 1 }
        controller.view.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        if let backingScaleFactor {
            window = FixedScaleTestWindow(contentRect: controller.view.frame, scale: backingScaleFactor)
        } else {
            window = NSWindow(contentRect: controller.view.frame, styleMask: [.titled], backing: .buffered, defer: true)
        }
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(NSSize(width: width, height: 600))
        layOut()
        guard let location else { return }
        controller.setLocation(location)
        controller.open()
        await waitUntil { !self.controller.isScopePending }
        layOut()
    }

    /// 換位置並等範圍判斷完成。
    private func show(_ location: IssueLocation) async {
        controller.setLocation(location)
        await waitUntil { !self.controller.isScopePending }
        layOut()
    }

    private func toolbarTexts() -> [String] {
        visibleTexts(in: controller.toolbarView).filter { !$0.isEmpty }
    }

    private func assertSectionHeaderStyle(
        _ label: NSTextField, file: StaticString = #filePath, line: UInt = #line
    ) {
        let attributes = label.attributedStringValue.attributes(at: 0, effectiveRange: nil)
        XCTAssertEqual(attributes[.font] as? NSFont, NSFont.systemFont(ofSize: 12, weight: .semibold),
                       label.stringValue, file: file, line: line)
        XCTAssertEqual(attributes[.kern] as? Double, 0.4, label.stringValue, file: file, line: line)
        XCTAssertEqual(attributes[.foregroundColor] as? NSColor, .secondaryLabelColor,
                       label.stringValue, file: file, line: line)
    }

    /// 標題列上看得到的來源標誌的語音名稱；沒有標誌時為 nil。
    private func toolbarSourceIcon() -> String? {
        toolbarSourceIconView()?.accessibilityLabel()
    }

    private func toolbarSourceIconView() -> NSImageView? {
        descendants(of: NSImageView.self, in: controller.toolbarView)
            .first { $0.identifier?.rawValue == "issueSourceIcon" && !$0.isHiddenOrHasHiddenAncestor && $0.image != nil }
    }

    /// 詳細內容的三顆動作按鈕（不論是否隱藏）。
    private func actionButtons(line: UInt = #line) -> [NSButton] {
        let buttons = descendants(of: NSButton.self, in: controller.detailView)
            .filter { ["拷貝成 prompt", "在瀏覽器開啟", "拷貝連結"].contains($0.title) }
        XCTAssertEqual(buttons.count, 3, line: line)
        return buttons
    }

    private func gitHubIssues(_ objects: [String]) {
        gitHubTransport.set("issues", .respond(GitHubJSON.list(objects)))
    }

    private func isFailed(_ board: GitLabBoard) -> Bool {
        if case .failed = board.state { return true }
        return false
    }

    private func layOut() {
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func issueJSON(
        id: Int, ref: String = "web#65", kind: String = "task", title: String = "標題",
        description: String? = nil, updated: Date = Date().addingTimeInterval(-300),
        labels: [String] = [], milestone: String? = nil, due: String? = nil, assigned: Bool = false,
        closedAt: Date? = nil, comments: Int = 0
    ) -> [String: Any] {
        var object: [String: Any] = [
            "id": id, "iid": id, "project_id": 42, "title": title, "issue_type": kind,
            "web_url": "http://gitlab.internal/group/web/-/issues/\(id)",
            "updated_at": ISO8601DateFormatter().string(from: updated),
            "author": ["id": 1, "username": "alice", "name": "小明"],
            "assignees": assigned ? [["id": 9, "username": "me", "name": "我"]] : [],
            "labels": labels,
            "references": ["full": "group/\(ref)"],
        ]
        if let description { object["description"] = description }
        object["user_notes_count"] = comments
        if let closedAt {
            object["state"] = "closed"
            object["closed_at"] = ISO8601DateFormatter().string(from: closedAt)
        }
        if let milestone { object["milestone"] = ["title": milestone] }
        if let due { object["due_date"] = due }
        return object
    }

    private func json(_ objects: [[String: Any]]) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: objects)) ?? Data(), as: UTF8.self)
    }

    private func serve(_ objects: [[String: Any]]) {
        transport.set("issues", .respond(json(objects)))
    }

    private func refreshAndWait() async {
        board.refresh()
        await waitUntil { !self.board.isLoading }
        layOut()
    }

    private func waitUntil(_ condition: () -> Bool, line: UInt = #line) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), line: line)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }

    private func visibleTexts(in root: NSView?) -> [String] {
        let fields = descendants(of: NSTextField.self, in: root)
            .filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
        let views = descendants(of: NSTextView.self, in: root)
            .filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.string)
        return fields + views
    }

    /// 依文字或語音名稱找按鈕；標題列的圖示與「關閉  esc」要用語音名稱找。
    private func findButton(_ title: String, in root: NSView?) -> NSButton? {
        descendants(of: NSButton.self, in: root).first {
            ($0.title == title || $0.accessibilityLabel() == title) && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    /// 視窗座標（原點在左下）：數值越大越上面。
    private func frameInWindow(_ view: NSView) -> NSRect {
        view.convert(view.bounds, to: nil)
    }

    private func button(_ title: String, in root: NSView?, line: UInt = #line) throws -> NSButton {
        try XCTUnwrap(findButton(title, in: root), "找不到按鈕「\(title)」", line: line)
    }

    private func keyEvent(_ keyCode: UInt16, characters: String) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode))
    }

    private func pressDown() throws {
        controller.listView.table.keyDown(with: try keyEvent(125, characters: String(UnicodeScalar(NSDownArrowFunctionKey)!)))
    }

    private func pressUp() throws {
        controller.listView.table.keyDown(with: try keyEvent(126, characters: String(UnicodeScalar(NSUpArrowFunctionKey)!)))
    }

    /// 單所在的列號（段標題與專案列也佔列）。
    private func itemRow(_ id: Int, line: UInt = #line) throws -> Int {
        try XCTUnwrap(controller.listView.row(ofItemID: id), "清單裡沒有 \(id)", line: line)
    }

    private func texts(ofRow row: Int) -> [NSTextField] {
        descendants(of: NSTextField.self, in: controller.listView.table.view(atColumn: 0, row: row, makeIfNecessary: true))
    }

    /// 兩張 Task（新到舊）與一張 Issue。
    private func serveTwoTasksAndAnIssue(updatedOffset: TimeInterval = 0) {
        let now = Date()
        serve([
            issueJSON(id: 1, ref: "web#1", title: "第一張", updated: now.addingTimeInterval(-60 + updatedOffset)),
            issueJSON(id: 2, ref: "web#2", title: "第二張", updated: now.addingTimeInterval(-120 + updatedOffset)),
            issueJSON(id: 3, ref: "web#3", kind: "issue", title: "第三張", updated: now.addingTimeInterval(-180 + updatedOffset)),
        ])
    }

    func testIssuesPaletteAndScreenshotsInDarkAndLight() async throws {
        serve([
            issueJSON(id: 1, ref: "web#1", title: "整理部署流程", description: "驗證部署後的服務狀態。"),
            issueJSON(id: 2, ref: "web#2", kind: "issue", title: "更新操作說明"),
        ])
        let note = GitLabJSON.note(id: 1, body: "測試環境的部署已完成。", created: fetchedAt.ISO8601Format())
        transport.set("discussions/1", .respond(GitLabJSON.discussion(id: "d1", notes: [note])))
        await makeController()
        await waitUntil {
            if case .loaded? = self.board.notesState(for: 1) { return true }
            return false
        }
        XCTAssertEqual(controller.selectedItem?.id, 1)

        for (name, appearanceName) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            window.appearance = appearance
            layOut()
            let root = controller.view
            try capturePaletteScreenshot(of: root, named: "issues-\(name)", in: self)
            appearance.performAsCurrentDrawingAppearance {
                root.updateLayer()
                let color = root.layer?.backgroundColor.flatMap(NSColor.init(cgColor:))
                let expected = appearanceName == .darkAqua
                    ? NSColor(srgbRed: 20 / 255, green: 20 / 255, blue: 20 / 255, alpha: 1)
                    : NSColor.windowBackgroundColor.resolvedSRGB
                XCTAssertEqual(color?.resolvedSRGB, expected, "\(name) 我的單背景")
            }
        }
    }

    // MARK: AI 草稿提示

    private func prepareSuggestion() async throws -> (button: NSButton, discussion: String) {
        board.isAutoDraftEnabled = { true }
        board.issueDrafter = IssueReplyDrafter(usage: { provider in
            AgentUsage(provider: provider, fiveHour: AgentUsageWindow(usedPercent: 20, resetsAt: nil),
                       weekly: nil, updatedAt: Date())
        }, run: { _, _ in #"{"body":"已收到","toConfirm":""}"# })
        serve([issueJSON(id: 1)])
        transport.set("discussions/1", .respond("[]"))
        await makeController()
        await waitUntil { self.board.selectedItem?.id == 1 && !self.board.isLoading }
        let note = GitLabJSON.note(id: 1, body: "請 @me 核對版本", created: fetchedAt.addingTimeInterval(1).ISO8601Format())
        let discussion = GitLabJSON.discussion(id: "d1", notes: [note])
        transport.set("discussions/1", .respond(discussion))
        serve([issueJSON(id: 1, comments: 1)])
        await refreshAndWait()
        await waitUntil { self.controller.canAdoptIssueSuggestion }
        let button = try XCTUnwrap(findButton("套用 AI 草稿", in: controller.detailView))
        return (button, discussion)
    }

    func testSuggestionTooltipWhileScopePending() async throws {
        let (button, _) = try await prepareSuggestion()
        probe.set("/slow-web", .url("http://gitlab.internal/group/web.git"), delay: .milliseconds(200))
        controller.setLocation(IssueLocation(directory: "/slow-web", isSSHPane: false))
        XCTAssertTrue(controller.isScopePending)
        XCTAssertFalse(button.isEnabled)
        XCTAssertEqual(button.toolTip, "正在確認這個 Workspace 對應的專案")
        await waitUntil { !self.controller.isScopePending && button.isEnabled }
        XCTAssertEqual(controller.selectedItem?.id, 1)
        XCTAssertEqual(button.toolTip, "帶入輸入框，確認後再送出")
    }

    func testSuggestionTooltipAfterNotesFailureAndRetry() async throws {
        let (button, discussion) = try await prepareSuggestion()
        transport.set("notes/1", .status(201))
        transport.set("discussions/1", .status(500))
        _ = await board.post("另一則留言", to: .newComment)
        await waitUntil {
            if case .failed? = self.board.notesState(for: 1) { return true }
            return false
        }
        XCTAssertFalse(button.isEnabled)
        XCTAssertEqual(button.toolTip, "留言讀取失敗，按「重試」後才能套用")
        transport.set("discussions/1", .hold)
        try self.button("重試", in: controller.detailView).performClick(nil)
        XCTAssertFalse(button.isEnabled)
        XCTAssertEqual(button.toolTip, "留言載入後才能套用")
        await waitUntil { self.transport.heldCount("discussions/1") == 1 }
        transport.release("discussions/1", json: discussion)
        await waitUntil { button.isEnabled }
        XCTAssertEqual(button.toolTip, "帶入輸入框，確認後再送出")
    }

    func testSuggestionTooltipWhenThreadGone() async throws {
        let (button, _) = try await prepareSuggestion()
        transport.set("notes/1", .status(201))
        transport.set("discussions/1", .respond("[]"))
        _ = await board.post("另一則留言", to: .newComment)
        await waitUntil { self.loadedThreadIDs(1) == [] }
        XCTAssertFalse(button.isEnabled)
        XCTAssertEqual(button.toolTip, "這個討論串已不在最近留言中，請在瀏覽器回覆")
    }

    func testSuggestionTooltipTracksDraftEditsAndNotesReload() async throws {
        let (button, discussion) = try await prepareSuggestion()
        controller.detailView.onDraftChange?(.thread("d1"), "回覆")
        XCTAssertFalse(button.isEnabled)
        XCTAssertEqual(button.toolTip, "輸入框已有草稿，送出或清空後才能套用")
        controller.detailView.onDraftChange?(.thread("d1"), "")
        XCTAssertTrue(button.isEnabled)
        XCTAssertEqual(button.toolTip, "帶入輸入框，確認後再送出")

        transport.set("notes/1", .status(201))
        transport.set("discussions/1", .hold)
        _ = await board.post("另一則留言", to: .newComment)
        await waitUntil { self.transport.heldCount("discussions/1") == 1 }
        XCTAssertFalse(button.isEnabled)
        XCTAssertEqual(button.toolTip, "留言載入後才能套用")
        transport.release("discussions/1", json: discussion)
        await waitUntil { button.isEnabled }
        XCTAssertEqual(button.toolTip, "帶入輸入框，確認後再送出")
    }

    // MARK: 版面與工具列

    func testIssueDetailAndDividerStartBelowToolbar() async throws {
        let title = "驗證部署與回滾流程"
        serve([issueJSON(id: 1, title: title)])
        transport.set("discussions/1", .respond("[]"))
        await makeController(width: 1200)
        await refreshAndWait()

        let split = controller.splitView
        let detail = controller.detailView
        let separator = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSBox }.first)
        let body = try XCTUnwrap(split.superview)
        let heading = try label(title, in: detail)
        for width: CGFloat in [260, 340, 480] {
            split.setPosition(width, ofDividerAt: 0)
            layOut()
            let clip = detail.scrollView.contentView
            clip.scroll(to: .zero)
            detail.scrollView.reflectScrolledClipView(clip)

            XCTAssertEqual(controller.listView.frame.width, width, accuracy: 0.5)
            XCTAssertFalse(split.isHidden)
            let separatorAlignment = separator.alignmentRect(forFrame: separator.frame)
            let top = controller.view.convert(separatorAlignment, to: nil).minY
            let bottom = frameInWindow(body).minY
            for pane in [split, detail] {
                XCTAssertEqual(frameInWindow(pane).maxY, top, accuracy: 0.5, "左欄寬 \(width)")
                XCTAssertEqual(frameInWindow(pane).minY, bottom, accuracy: 0.5, "左欄寬 \(width)")
            }
            XCTAssertEqual(frameInWindow(detail).maxY - frameInWindow(heading).maxY, 12, accuracy: 0.5)
        }
    }

    func testIssueControlsAndRowsReceiveClicksAcrossListWidths() async throws {
        let title = "驗證部署與回滾流程"
        serve([issueJSON(id: 1, title: title, assigned: true)])
        transport.set("discussions/1", .respond("[]"))
        await makeController(width: 1200, backingScaleFactor: 2)
        await refreshAndWait()

        let split = controller.splitView
        let body = try XCTUnwrap(split.superview)
        let list = controller.listView
        let searchField = list.searchField
        let filter = list.filterControl
        let heading = try label(title, in: controller.detailView)
        let filterPoints = [0.167, 0.5, 0.833]
        for width: CGFloat in [260, 340, 480] {
            split.setPosition(width, ofDividerAt: 0)
            layOut()
            let searchRect = frameInWindow(searchField)
            let filterRect = frameInWindow(filter)
            let scrollRect = frameInWindow(list.scrollView)
            XCTAssertGreaterThanOrEqual(searchRect.minY, filterRect.maxY)
            XCTAssertEqual(filterRect.minY - scrollRect.maxY, Spacing.small, accuracy: 0.5)
            XCTAssertEqual(list.controls.frame.width, list.frame.width, accuracy: 0.5)

            let row = list.table.rect(ofRow: try itemRow(1))
            let rowCenter = list.table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
            XCTAssertTrue(try XCTUnwrap(hit(in: body, at: rowCenter)).isDescendant(of: list.table))
            XCTAssertTrue(try XCTUnwrap(hit(in: body, at: centerInWindow(heading))).isDescendant(of: controller.detailView))

            let dividerX = frameInWindow(list).maxX + split.dividerThickness / 2
            for y in [filterRect.midY, rowCenter.y] {
                for offset: CGFloat in [-2, 0, 2] {
                    XCTAssertTrue(hit(in: body, at: NSPoint(x: dividerX + offset, y: y)) === split,
                                  "左欄寬 \(width)，\(y == filterRect.midY ? "篩選列" : "清單")，分隔線偏移 \(offset)")
                }
            }

            XCTAssertTrue(window.makeFirstResponder(nil))
            XCTAssertNil(searchField.currentEditor())
            let searchHit = hit(in: body, at: centerInWindow(searchField))
            XCTAssertTrue(searchHit?.isDescendant(of: searchField) == true)
            XCTAssertTrue(window.makeFirstResponder(searchField))
            let editor = try XCTUnwrap(searchField.currentEditor())
            XCTAssertTrue(hit(in: body, at: centerInWindow(searchField)) === editor)
            XCTAssertTrue(window.makeFirstResponder(list.table))
            for fraction in filterPoints {
                let point = NSPoint(x: filterRect.minX + filterRect.width * fraction, y: filterRect.midY)
                XCTAssertTrue(hit(in: body, at: point) === filter)
            }
        }

        let originalBounds = body.bounds.origin
        body.setBoundsOrigin(NSPoint(x: 17, y: 23))
        XCTAssertTrue(hit(in: body, at: centerInWindow(searchField))?.isDescendant(of: searchField) == true)
        XCTAssertTrue(hit(in: body, at: centerInWindow(filter)) === filter)
        body.setBoundsOrigin(originalBounds)

        let location = centerInWindow(filter)
        let target = try XCTUnwrap(hit(in: body, at: location))
        if target === filter {
            window.orderBack(nil)
            try XCTUnwrap(window as? FixedScaleTestWindow).mouseLocation = location
            let now = ProcessInfo.processInfo.systemUptime
            func mouseEvent(_ type: NSEvent.EventType, timestamp: TimeInterval) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [], timestamp: timestamp,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            }
            let down = try mouseEvent(.leftMouseDown, timestamp: now)
            let up = try mouseEvent(.leftMouseUp, timestamp: now + 0.05)
            window.postEvent(up, atStart: true)
            window.sendEvent(down)
            if let pendingUp = window.nextEvent(matching: .leftMouseUp, until: .distantPast,
                                                inMode: .default, dequeue: true) {
                window.sendEvent(pendingUp)
            }
        }
        XCTAssertEqual(controller.filter, .assignedToMe)
        search("找不到的內容")
        let message = try label("沒有符合「找不到的內容」的單。", in: list)
        XCTAssertFalse(message.isHiddenOrHasHiddenAncestor)
        XCTAssertLessThan(frameInWindow(message).maxY, frameInWindow(filter).minY)
    }

    private func centerInWindow(_ view: NSView) -> NSPoint {
        NSPoint(x: frameInWindow(view).midX, y: frameInWindow(view).midY)
    }

    private func hit(in body: NSView, at windowPoint: NSPoint) -> NSView? {
        body.hitTest(body.superview?.convert(windowPoint, from: nil) ?? windowPoint)
    }

    func testTruncatedIssueListRecoversAfterZeroHeight() async throws {
        serve([issueJSON(id: 1)])
        await makeController(width: 1200)
        await refreshAndWait()
        let split = controller.splitView
        let list = controller.listView
        let item = try XCTUnwrap(controller.selectedItem)
        list.apply(sections: GitLabSections.make([item]), collapsesClosed: { _ in true }, isTruncated: true,
                   selectedID: item.id, isFresh: { _ in false }, now: Date())
        layOut()
        let controlsFrame = frameInWindow(list.controls)
        let body = try XCTUnwrap(split.superview)
        let splitBottom = try XCTUnwrap(body.constraints.first {
            $0.firstItem === split && $0.firstAttribute == .bottom && $0.secondItem === body
        })
        splitBottom.isActive = false
        let zeroHeight = split.heightAnchor.constraint(equalToConstant: 0)
        zeroHeight.isActive = true
        layOut()
        XCTAssertEqual(split.frame.height, 0)
        XCTAssertEqual(list.frame.height, 0)
        XCTAssertEqual(frameInWindow(list.controls), controlsFrame)
        zeroHeight.isActive = false
        splitBottom.isActive = true
        layOut()

        let footer = try label(GitLabListView.truncatedNote, in: list)
        XCTAssertFalse(footer.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(frameInWindow(list.controls), controlsFrame)
        XCTAssertEqual(frameInWindow(list.scrollView).maxY, controlsFrame.minY, accuracy: 0.5)
        XCTAssertLessThan(frameInWindow(footer).maxY, frameInWindow(list.scrollView).minY)

        let standalone = GitLabListView(frame: NSRect(x: 0, y: 0, width: 340, height: 300))
        standalone.layoutSubtreeIfNeeded()
        XCTAssertEqual(frameInWindow(standalone.scrollView).maxY, frameInWindow(standalone).maxY, accuracy: 0.5)
    }

    func testLayoutMatchesSpec() async throws {
        serveTwoTasksAndAnIssue()
        await makeController()
        await refreshAndWait()

        XCTAssertEqual(controller.toolbarView.frame.height, 36, "和 Git 歷史的標題列同高")
        let split = controller.splitView
        XCTAssertEqual(split.autosaveName, "SplexGitLabSplit")
        XCTAssertEqual(controller.listView.frame.width, 340, accuracy: 0.5, "清單欄預設寬 340")

        let delegate = try XCTUnwrap(split.delegate)
        XCTAssertEqual(delegate.splitView?(split, constrainMinCoordinate: 0, ofSubviewAt: 0), 260)
        XCTAssertEqual(delegate.splitView?(split, constrainMaxCoordinate: 900, ofSubviewAt: 0), 480)
        let narrowMax = try XCTUnwrap(delegate.splitView?(split, constrainMaxCoordinate: 900, ofSubviewAt: 0))
        XCTAssertLessThanOrEqual(narrowMax, split.bounds.width - split.dividerThickness - 320, "右欄至少 320")
        XCTAssertEqual(delegate.splitView?(split, canCollapseSubview: split.subviews[0]), false)
    }

    func testToolbarTitleAndSummary() async throws {
        transport.set("issues", .hold)
        await makeController()
        let toolbarTexts = { self.visibleTexts(in: self.controller.toolbarView) }
        XCTAssertEqual(toolbarSourceIcon(), "GitLab", "來源用標誌表示")
        XCTAssertEqual(toolbarSourceIconView()?.image?.isTemplate, false, "GitLab 標誌是官方三色版，保留原色")
        XCTAssertNil(toolbarSourceIconView()?.contentTintColor, "不再整個染成一種顏色")
        XCTAssertFalse(toolbarTexts().contains("GITLAB"), "有標誌就不再寫來源名稱")
        XCTAssertFalse(toolbarTexts().contains("GitLab · 我的單"))

        layOut()
        XCTAssertTrue(board.isLoading, "打開清單就重新整理目前來源")
        XCTAssertTrue(toolbarTexts().contains("web · 讀取中…"))
        XCTAssertFalse(try button("重新整理", in: controller.toolbarView).isEnabled, "讀取中「重新整理」停用")
        await waitUntil { self.transport.heldCount("issues") > 0 }

        transport.release("issues", json: json([
            issueJSON(id: 1, title: "a"), issueJSON(id: 2, title: "b"), issueJSON(id: 3, kind: "issue", title: "c"),
        ]))
        await waitUntil { !self.board.isLoading }
        layOut()
        XCTAssertTrue(toolbarTexts().contains("web · Task 2 · Issue 1 · 10:42 更新"))
        let refresh = try button("重新整理", in: controller.toolbarView)
        XCTAssertTrue(refresh.isEnabled)
        XCTAssertNotNil(refresh.image, "重新整理是圖示按鈕")
        XCTAssertEqual(refresh.title, "")
        XCTAssertFalse(refresh.isBordered)
        XCTAssertEqual(refresh.toolTip, "重新整理（⌘R）")
        XCTAssertEqual(refresh.contentTintColor, .secondaryLabelColor)
        let close = try button("關閉", in: controller.toolbarView)
        XCTAssertNotNil(close.image, "關閉也是圖示按鈕（和 Git 歷史同一個元件）")
        XCTAssertEqual(close.title, "")
        XCTAssertFalse(close.isBordered)
        XCTAssertEqual(close.toolTip, "關閉（Esc）", "滑鼠移上去看得到快捷鍵")
        XCTAssertEqual(close.contentTintColor, .secondaryLabelColor)
    }

    func testUnresolvedToolbarUsesSectionHeaderStyle() async throws {
        await makeController(location: nil)
        XCTAssertEqual(controller.scope, .resolving)
        let heading = try XCTUnwrap(descendants(of: NSTextField.self, in: controller.toolbarView)
            .first { $0.stringValue == "我的單" && !$0.isHiddenOrHasHiddenAncestor })
        assertSectionHeaderStyle(heading)
    }

    /// 寬視窗置中保留閱讀寬度，窄視窗保留邊距；標題和動作都在描述之前。
    func testDetailReadingLayout() async throws {
        let topic = "四站情境：整理負載波動、逆送保護，以及發電機最小負載的驗證方式"
        serve([issueJSON(id: 1, ref: "web#1", title: topic, description: "第一段有 `code` 與 **粗體**\n\n- 項目")])
        transport.set("discussions/1", .respond("[]"))
        await makeController(width: 1600)
        await refreshAndWait()
        layOut()

        let detail = controller.detailView
        let title = try XCTUnwrap(descendants(of: NSTextField.self, in: detail).first { $0.stringValue == topic })
        XCTAssertEqual(title.font, NSFont.systemFont(ofSize: 18, weight: .semibold))

        let body = try XCTUnwrap(descendants(of: NSTextView.self, in: detail).first { $0.string.contains("第一段") })
        let storage = try XCTUnwrap(body.textStorage)
        let text = storage.string as NSString
        let plainFont = try XCTUnwrap(storage.attribute(.font, at: text.range(of: "第一段").location, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(plainFont.pointSize, 13)
        let codeFont = try XCTUnwrap(storage.attribute(.font, at: text.range(of: "code").location, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(codeFont.pointSize, 12)
        XCTAssertTrue(codeFont.fontDescriptor.symbolicTraits.contains(.monoSpace), "行內程式碼仍是等寬字")
        let boldFont = try XCTUnwrap(storage.attribute(.font, at: text.range(of: "粗體").location, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(boldFont.pointSize, 13)
        XCTAssertTrue(boldFont.fontDescriptor.symbolicTraits.contains(.bold), "放大後保留粗體")
        for word in ["第一段", "項目"] {
            let style = storage.attribute(.paragraphStyle, at: text.range(of: word).location, effectiveRange: nil) as? NSParagraphStyle
            XCTAssertEqual(style?.lineHeightMultiple, 1.35, "\(word) 的行距")
        }
        let listStyle = storage.attribute(.paragraphStyle, at: text.range(of: "項目").location, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertGreaterThan(listStyle?.headIndent ?? 0, 0, "加行距時保留清單縮排")

        let prompt = try button("拷貝成 prompt", in: detail)
        let reference = try XCTUnwrap(descendants(of: NSTextField.self, in: detail).first { $0.stringValue == "web#1" })
        let byline = try XCTUnwrap(descendants(of: NSTextField.self, in: detail).first { $0.stringValue.contains("未指派") })
        let descriptionTitle = try XCTUnwrap(descendants(of: NSTextField.self, in: detail).first { $0.stringValue == "描述" })
        XCTAssertGreaterThan(frameInWindow(prompt).minY, frameInWindow(descriptionTitle).maxY, "動作按鈕在描述上方")
        XCTAssertGreaterThan(frameInWindow(title).minY, frameInWindow(reference).maxY, "標題是第一行")
        XCTAssertGreaterThan(frameInWindow(byline).minX, frameInWindow(reference).maxX, "摘要接在單號旁")
        let task = try button("開任務…", in: detail)
        XCTAssertEqual(task.font, Typography.textEmphasized)
        XCTAssertTrue(task.isBordered)
        XCTAssertEqual(prompt.font, try button("在瀏覽器開啟", in: detail).font)
        XCTAssertEqual(prompt.font, try button("拷貝連結", in: detail).font)
        XCTAssertFalse(prompt.isBordered)
        XCTAssertFalse(try button("在瀏覽器開啟", in: detail).isBordered)
        XCTAssertFalse(try button("拷貝連結", in: detail).isBordered)

        XCTAssertGreaterThan(detail.frame.width, 760 + 24, "右欄要比上限寬，才驗得到上限")
        XCTAssertEqual(body.frame.width, 760, accuracy: 0.5, "內容寬度上限 760pt")
        // 捲軸固定顯示時佔用右側寬度，邊距與置中以實際可視範圍為準。
        let visible = try XCTUnwrap(body.enclosingScrollView).contentView
        XCTAssertEqual(frameInWindow(body).midX, frameInWindow(visible).midX, accuracy: 0.5, "寬視窗置中")

        let wideTitleHeight = title.frame.height
        window.setContentSize(NSSize(width: 660, height: 600))
        layOut()
        XCTAssertEqual(frameInWindow(body).minX - frameInWindow(visible).minX, 12, accuracy: 0.5, "窄視窗保留左邊距")
        XCTAssertEqual(frameInWindow(visible).maxX - frameInWindow(body).maxX, 12, accuracy: 0.5, "窄視窗保留右邊距")
        XCTAssertGreaterThan(title.frame.height, wideTitleHeight, "中文長標題隨窄視窗換行")
    }

    // MARK: 清單

    func testSectionsAndRows() async throws {
        serveTwoTasksAndAnIssue()
        await makeController()
        await refreshAndWait()

        let table = controller.listView.table
        XCTAssertEqual(table.numberOfRows, 5, "兩個段標題＋三張單")
        XCTAssertEqual(texts(ofRow: 0).map(\.stringValue), ["TASK", "2"])
        XCTAssertEqual(texts(ofRow: 3).map(\.stringValue), ["ISSUE", "1"])
        assertSectionHeaderStyle(try XCTUnwrap(texts(ofRow: 0).first))
        assertSectionHeaderStyle(try XCTUnwrap(texts(ofRow: 3).first))
        XCTAssertEqual(texts(ofRow: 0).last?.font, Typography.data, "張數用 Data 字型")
        XCTAssertEqual(try itemRow(1), 1)
        XCTAssertEqual(try itemRow(3), 4)

        let firstRow = texts(ofRow: try itemRow(1))
        let reference = try XCTUnwrap(firstRow.first { $0.stringValue == "#1" }, "單只寫編號")
        XCTAssertEqual(reference.font, Typography.data)
        let itemCell = table.view(atColumn: 0, row: try itemRow(1), makeIfNecessary: true)
        XCTAssertTrue((itemCell?.accessibilityLabel() ?? "").contains("web#1"), "語音名稱仍念完整單號")
        let title = try XCTUnwrap(firstRow.first { $0.stringValue == "第一張" })
        XCTAssertGreaterThan(frameInWindow(title).midY, frameInWindow(reference).midY, "標題在單號上方")
        XCTAssertEqual(title.maximumNumberOfLines, 2)
        XCTAssertEqual(title.cell?.truncatesLastVisibleLine, true, "超過兩行時結尾截斷")
        XCTAssertEqual(title.toolTip, "第一張")
        XCTAssertEqual(title.font, Typography.text)
        XCTAssertTrue(firstRow.contains { $0.stringValue == "1 分" }, "右側相對時間")
        let sectionTitle = try XCTUnwrap(texts(ofRow: 0).first)
        let leftEdge = { (field: NSTextField) in field.convert(field.bounds, to: table).minX }
        XCTAssertEqual(leftEdge(reference), leftEdge(sectionTitle) - Spacing.small + Spacing.tight, accuracy: 0.5, "單不縮排")
    }

    func testSectionHeadersHaveBandAndAreNotSelectable() async throws {
        serveTwoTasksAndAnIssue()
        await makeController()
        await refreshAndWait()

        let table = controller.listView.table
        let delegate = try XCTUnwrap(table.delegate)
        XCTAssertFalse(table.floatsGroupRows, "段標題不吸頂：吸住時系統會加橫幅與底線，和其他段標題不一致")
        XCTAssertEqual(delegate.tableView?(table, isGroupRow: 0), true)
        XCTAssertEqual(delegate.tableView?(table, isGroupRow: 3), true)
        XCTAssertEqual(delegate.tableView?(table, isGroupRow: try itemRow(1)), false)
        XCTAssertEqual(delegate.tableView?(table, shouldSelectRow: 0), false, "段標題不能選")
        XCTAssertEqual(table.rect(ofRow: 3).height, GitLabListView.sectionGap + GitLabListView.sectionBandHeight,
                       "段標題上方留空隙")
        XCTAssertEqual(table.rect(ofRow: 0).height, GitLabListView.sectionBandHeight, "第一段上面不留段落間距")
        let headerRowView = try XCTUnwrap(table.rowView(atRow: 3, makeIfNecessary: true))
        XCTAssertNotEqual(String(describing: type(of: headerRowView)), "NSTableRowView", "段標題用自繪灰底橫條的列")
    }

    /// 段標題的張數、單的相對時間，右緣對齊同一條線。
    func testRightColumnNumbersAlign() async throws {
        serveTwoTasksAndAnIssue()
        await makeController()
        await refreshAndWait()
        let table = controller.listView.table
        let sectionCount = try XCTUnwrap(texts(ofRow: 0).last)
        let time = try XCTUnwrap(texts(ofRow: try itemRow(1)).first { $0.stringValue == "1 分" })
        XCTAssertEqual(sectionCount.stringValue, "2")
        let edge = { (field: NSTextField) in field.convert(field.bounds, to: table).maxX }
        XCTAssertEqual(edge(sectionCount), edge(time), accuracy: 0.5, "段標題張數和時間對齊")
    }

    func testListAccessibilityLabel() async throws {
        await makeController()
        XCTAssertEqual(controller.listView.table.accessibilityLabel(), "我的單")
    }

    func testFreshRowIsBoldWithBlueDot() async throws {
        serveTwoTasksAndAnIssue()
        await makeController()
        await refreshAndWait()
        XCTAssertTrue(descendants(of: NSImageView.self, in: controller.listView.table).filter { $0.identifier == GitLabListView.freshDotIdentifier }.isEmpty,
                      "第一次抓取建立基準，沒有新動態")

        serveTwoTasksAndAnIssue(updatedOffset: 30)
        await refreshAndWait()

        let row = controller.listView.table.view(atColumn: 0, row: try itemRow(1), makeIfNecessary: true)
        let title = try XCTUnwrap(texts(ofRow: try itemRow(1)).first { $0.stringValue == "第一張" })
        XCTAssertEqual(title.font, Typography.textEmphasized)
        let dot = try XCTUnwrap(descendants(of: NSImageView.self, in: row).first { $0.identifier == GitLabListView.freshDotIdentifier })
        XCTAssertEqual(dot.contentTintColor, .systemBlue, "使用者 2026-11-16 改成藍色，比灰點明顯")
        XCTAssertFalse(dot.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(dot.frame.width, 8, accuracy: 0.5)
        XCTAssertTrue((row?.accessibilityLabel() ?? "").contains("有新動態"))
    }

    func testClickingSelectedFreshRowMarksItSeen() async throws {
        serveTwoTasksAndAnIssue()
        await makeController()
        await refreshAndWait()
        serveTwoTasksAndAnIssue(updatedOffset: 30)
        await refreshAndWait()

        let table = controller.listView.table
        let first = try XCTUnwrap(board.state.snapshotItems.first { $0.id == 1 })
        XCTAssertEqual(table.selectedRow, try itemRow(1))
        XCTAssertTrue(board.isFresh(first), "前提：自動選取的第一張還是新動態")
        XCTAssertTrue(try XCTUnwrap(texts(ofRow: try itemRow(1)).first { $0.stringValue == "第一張" }).font == Typography.textEmphasized)
        XCTAssertTrue(table.target === controller.listView)
        XCTAssertNotNil(table.action, "點擊動作已接上")

        controller.listView.confirmClick(onRow: try itemRow(1))

        XCTAssertFalse(board.isFresh(first), "點已選取的列算已讀")
        XCTAssertEqual(try XCTUnwrap(texts(ofRow: try itemRow(1)).first { $0.stringValue == "第一張" }).font, Typography.text, "不再粗體")
    }

    func testSelectionUsesSystemRow() async throws {
        serveTwoTasksAndAnIssue()
        await makeController()
        await refreshAndWait()

        let table = controller.listView.table
        XCTAssertEqual(table.selectedRow, try itemRow(1), "預設選第一張，段標題不選")
        let rowView = try XCTUnwrap(table.rowView(atRow: try itemRow(1), makeIfNecessary: true))
        rowView.isEmphasized = true
        XCTAssertFalse(rowView.isEmphasized, "非 key 視窗時系統不給強調色；先設成 true 才測得出來")
        XCTAssertEqual(table.selectionHighlightStyle, .regular)
        XCTAssertNil(rowView.layer?.cornerRadius.nonZero, "不畫自訂卡片")
    }

    func testListFooterNoteWhenTruncated() {
        let list = GitLabListView()
        let item = GitLabTestFixtures.item()
        list.apply(sections: GitLabSections.make([item]), collapsesClosed: { _ in true }, isTruncated: true,
                   selectedID: nil, isFresh: { _ in false }, now: Date())
        XCTAssertTrue(visibleTexts(in: list).contains("只列出最近更新的單，其餘請到網頁查看。"))
        list.apply(sections: GitLabSections.make([item]), collapsesClosed: { _ in true }, isTruncated: false,
                   selectedID: nil, isFresh: { _ in false }, now: Date())
        XCTAssertFalse(visibleTexts(in: list).contains("只列出最近更新的單，其餘請到網頁查看。"))
    }

    // MARK: 已關閉收合時的提示（使用者 2026-11-16 拍板）

    /// 一段開著 1 張、已關閉 3 張（id 2、3、4）；`fresh` 與 `comments` 指定哪些單有新動態與幾則未讀留言。
    private func standaloneList(
        collapsed: Bool, fresh: Set<Int> = [], comments: [Int: Int] = [:]
    ) -> GitLabListView {
        let closedAt = Date(timeIntervalSince1970: 500)
        let items = [GitLabTestFixtures.item(id: 1, iid: 1, ref: "web#1", title: "開著")]
            + (2...4).map { GitLabTestFixtures.item(id: $0, iid: $0, ref: "web#\($0)", title: "已關 \($0)",
                                                    isClosed: true, closedAt: closedAt) }
        let list = GitLabListView()
        list.frame = NSRect(x: 0, y: 0, width: 340, height: 600)
        list.apply(sections: GitLabSections.make(items), collapsesClosed: { _ in collapsed }, isTruncated: false,
                   selectedID: nil, isFresh: { fresh.contains($0.id) },
                   unreadCommentCount: { comments[$0.id] ?? 0 }, now: Date(timeIntervalSince1970: 1_000))
        return list
    }

    private func closedHeaderCell(in list: GitLabListView) throws -> NSView {
        let cells = (0..<list.table.numberOfRows).compactMap { list.table.view(atColumn: 0, row: $0, makeIfNecessary: true) }
        return try XCTUnwrap(cells.first { ($0.accessibilityLabel() ?? "").hasPrefix("已關閉") }, "找不到「已關閉」子標題")
    }

    func testCollapsedClosedHeaderShowsFreshCountWithBlueDot() throws {
        let header = try closedHeaderCell(in: standaloneList(collapsed: true, fresh: [2, 4]))

        XCTAssertTrue(visibleTexts(in: header).contains("2 張有新動態"))
        let dot = try XCTUnwrap(descendants(of: NSImageView.self, in: header).first { $0.identifier == GitLabListView.freshDotIdentifier })
        XCTAssertEqual(dot.contentTintColor, GitLabListView.freshDotColor)
        XCTAssertTrue((header.accessibilityLabel() ?? "").contains("2 張有新動態"))
    }

    func testCollapsedClosedHeaderPrefersUnreadCommentBadge() throws {
        let header = try closedHeaderCell(in: standaloneList(collapsed: true, fresh: [2, 3], comments: [2: 1, 3: 2]))

        let badge = try XCTUnwrap(descendants(of: GitLabUnreadBadge.self, in: header).first, "有未讀留言時用紅圈")
        XCTAssertEqual(descendants(of: NSTextField.self, in: badge).first?.stringValue, "3")
        XCTAssertTrue(visibleTexts(in: header).contains("則未讀留言"))
        XCTAssertFalse(visibleTexts(in: header).contains { $0.hasSuffix("張有新動態") }, "紅圈和藍點只顯示一種")
        XCTAssertTrue((header.accessibilityLabel() ?? "").contains("3 則未讀留言"))
    }

    func testClosedHeaderHasNoHintWhenExpandedOrNothingIsFresh() throws {
        let expanded = try closedHeaderCell(in: standaloneList(collapsed: false, fresh: [2], comments: [3: 1]))
        XCTAssertFalse(visibleTexts(in: expanded).contains { $0.contains("有新動態") || $0.contains("未讀留言") },
                       "展開後由每張單自己的點表示")
        XCTAssertTrue(descendants(of: GitLabUnreadBadge.self, in: expanded).isEmpty)

        let quiet = try closedHeaderCell(in: standaloneList(collapsed: true))
        XCTAssertEqual(visibleTexts(in: quiet), ["已關閉", "3"])
    }

    /// 已關閉的單標題是灰字；有新動態時改回一般文字色，才看得出哪張有動態。
    func testFreshClosedRowTitleUsesLabelColor() throws {
        let list = standaloneList(collapsed: false, fresh: [2])
        let rows = (0..<list.table.numberOfRows).compactMap { list.table.view(atColumn: 0, row: $0, makeIfNecessary: true) }
        let titles = rows.flatMap { descendants(of: NSTextField.self, in: $0) }

        XCTAssertEqual(titles.first { $0.stringValue == "已關 2" }?.textColor, .labelColor)
        XCTAssertEqual(titles.first { $0.stringValue == "已關 3" }?.textColor, .secondaryLabelColor)
    }

    // MARK: 已關閉與未讀留言

    private func badgeViews<View: NSView>(_ type: View.Type, ofRow row: Int) -> [View] {
        descendants(of: type, in: controller.listView.table.view(atColumn: 0, row: row, makeIfNecessary: true))
            .filter { !$0.isHiddenOrHasHiddenAncestor }
    }

    private func freshDots(ofRow row: Int) -> [NSImageView] {
        badgeViews(NSImageView.self, ofRow: row).filter { $0.identifier == GitLabListView.freshDotIdentifier }
    }

    /// 建立基準後再讓指定的單多出留言，造成未讀。
    private func serveUnreadComments(_ count: Int) async {
        // 先等打開清單時那次讀取結束；否則下面的 refresh 會被略過，第一次成功的抓取變成有留言的那次，基準就把留言當成已讀。
        await waitUntil { !self.board.isLoading }
        let now = Date()
        serve([issueJSON(id: 1, ref: "web#1", title: "第一張", updated: now.addingTimeInterval(-60), comments: 0)])
        await refreshAndWait()
        // 真實的 GitLab 有新留言時 updated_at 也會跟著更新，所以同時是新動態。
        serve([issueJSON(id: 1, ref: "web#1", title: "第一張", updated: now, comments: count)])
        await refreshAndWait()
    }

    func testClosedRowUsesGroupStatusAndGrayTitle() async throws {
        expandClosedGroup()
        let now = Date()
        serve([
            issueJSON(id: 1, ref: "web#1", title: "開著", updated: now.addingTimeInterval(-60)),
            issueJSON(id: 2, ref: "web#2", title: "已關", updated: now.addingTimeInterval(-30),
                      closedAt: now.addingTimeInterval(-86_400)),
        ])
        await makeController()
        await refreshAndWait()

        let closedRow = try itemRow(2)
        XCTAssertTrue(badgeViews(GitLabClosedBadge.self, ofRow: closedRow).isEmpty, "已關閉子標題已說明狀態")
        let title = try XCTUnwrap(texts(ofRow: closedRow).first { $0.stringValue == "已關" })
        XCTAssertEqual(title.textColor, .secondaryLabelColor, "已關閉的標題改灰")
        let cell = controller.listView.table.view(atColumn: 0, row: closedRow, makeIfNecessary: true)
        XCTAssertTrue((cell?.accessibilityLabel() ?? "").contains("已關閉"))

        let openRow = try itemRow(1)
        XCTAssertTrue(badgeViews(GitLabClosedBadge.self, ofRow: openRow).isEmpty)
        XCTAssertEqual(try XCTUnwrap(texts(ofRow: openRow).first { $0.stringValue == "開著" }).textColor, .labelColor)
    }

    /// Closed 膠囊只該有文字寬度加左右各 6pt 內距，不能被拉到幾乎整列寬。
    func testClosedBadgeHugsItsTextInDetail() async throws {
        expandClosedGroup()
        let now = Date()
        serve([issueJSON(id: 2, ref: "web#2", title: "已關", updated: now.addingTimeInterval(-30),
                         closedAt: now.addingTimeInterval(-86_400), comments: 0)])
        await makeController()
        await refreshAndWait()
        controller.detailView.layoutSubtreeIfNeeded()
        let detailBadge = try XCTUnwrap(descendants(of: GitLabClosedBadge.self, in: controller.detailView).first)
        let detailLabel = try XCTUnwrap(descendants(of: NSTextField.self, in: detailBadge).first)
        XCTAssertLessThanOrEqual(detailBadge.frame.width, detailLabel.intrinsicContentSize.width + 12 + 1,
                                 "詳細內容的 Closed 膠囊被拉寬")
    }

    private func detailHeading() throws -> NSStackView {
        try XCTUnwrap(descendants(of: NSStackView.self, in: controller.detailView).first { stack in
            stack.arrangedSubviews.contains { ($0 as? NSTextField)?.stringValue.contains(" 開的 · ") == true }
        })
    }

    private func textAlignmentFrameInWindow(_ label: NSTextField) -> NSRect {
        let frame = label.alignmentRect(forFrame: label.frame)
        return label.superview?.convert(frame, to: nil) ?? frame
    }

    private func firstBaselineY(_ label: NSTextField) -> CGFloat {
        textAlignmentFrameInWindow(label).maxY - label.firstBaselineOffsetFromTop
    }

    private func lastBaselineY(_ label: NSTextField) -> CGFloat {
        textAlignmentFrameInWindow(label).minY + label.lastBaselineOffsetFromBottom
    }

    private func assertClosedBadge(_ badge: GitLabClosedBadge, alignsWith label: NSTextField, scale: CGFloat,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let difference = firstBaselineY(badge.label) - firstBaselineY(label)
        XCTAssertLessThan(abs(difference), 0.25, "\(Int(scale))x Closed 與「\(label.stringValue)」的基線差 \(difference)pt",
                          file: file, line: line)
    }

    func testClosedBadgeAlignsWithDetailHeadingText() async throws {
        expandClosedGroup()
        serve([issueJSON(id: 1, ref: "web#1", title: "已關閉的單", updated: fetchedAt.addingTimeInterval(-300),
                         closedAt: fetchedAt.addingTimeInterval(-300))])
        for scale in [1, 2] as [CGFloat] {
            await makeController(backingScaleFactor: scale)
            await refreshAndWait()

            let heading = try detailHeading()
            let badge = try XCTUnwrap(heading.arrangedSubviews.compactMap { $0 as? GitLabClosedBadge }.first)
            let labels = heading.arrangedSubviews.compactMap { $0 as? NSTextField }
            XCTAssertEqual(labels.count, 3)
            let byline = try XCTUnwrap(labels.last)
            XCTAssertEqual(firstBaselineY(byline), lastBaselineY(byline), accuracy: 0.5, "開單資訊應放在同一行")
            for label in labels {
                assertClosedBadge(badge, alignsWith: label, scale: scale)
            }

            let badgeFrame = frameInWindow(badge)
            let headingFrame = frameInWindow(heading)
            XCTAssertGreaterThanOrEqual(badgeFrame.minY, headingFrame.minY - 0.5)
            XCTAssertLessThanOrEqual(badgeFrame.maxY, headingFrame.maxY + 0.5)
            for button in actionButtons() {
                XCTAssertGreaterThan(badgeFrame.minY, frameInWindow(button).maxY, "膠囊要在動作按鈕上方")
            }
        }

        try writeClosedDetailScreenshots()
    }

    func testClosedBadgeAlignsWithFirstLineOfWrappingByline() async throws {
        expandClosedGroup()
        var issue = issueJSON(id: 1, updated: fetchedAt.addingTimeInterval(-300),
                              closedAt: fetchedAt.addingTimeInterval(-300))
        issue["author"] = ["id": 1, "username": "alice", "name": "研究與設計團隊的開單人員小明"]
        serve([issue])
        for scale in [1, 2] as [CGFloat] {
            await makeController(width: 660, backingScaleFactor: scale)
            await refreshAndWait()

            let heading = try detailHeading()
            let badge = try XCTUnwrap(heading.arrangedSubviews.compactMap { $0 as? GitLabClosedBadge }.first)
            let byline = try XCTUnwrap(heading.arrangedSubviews.last as? NSTextField)
            XCTAssertGreaterThan(firstBaselineY(byline) - lastBaselineY(byline), 10, "開單資訊應至少換成兩行")
            assertClosedBadge(badge, alignsWith: byline, scale: scale)
        }
    }

    func testOpenDetailHeadingKeepsSingleLineHeightWithoutClosedBadge() async throws {
        serve([issueJSON(id: 1, ref: "web#1", updated: fetchedAt.addingTimeInterval(-300))])
        await makeController()
        await refreshAndWait()

        let heading = try detailHeading()
        XCTAssertTrue(descendants(of: GitLabClosedBadge.self, in: controller.detailView).isEmpty)
        let labels = heading.arrangedSubviews.compactMap { $0 as? NSTextField }
        XCTAssertEqual(labels.count, 3)
        let byline = try XCTUnwrap(labels.last)
        XCTAssertEqual(firstBaselineY(byline), lastBaselineY(byline), accuracy: 0.5)
        let textFrame = labels.map(textAlignmentFrameInWindow).reduce(NSRect.null) { $0.union($1) }
        XCTAssertEqual(frameInWindow(heading).height, textFrame.height, accuracy: 0.5, "摘要列維持一行文字的高度")
    }

    private func writeClosedDetailScreenshots() throws {
        guard let path = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"], !path.isEmpty else { return }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let root = controller.view
        let detail = controller.detailView

        for (filename, name) in [("issue-closed-dark.png", NSAppearance.Name.darkAqua), ("issue-closed-light.png", .aqua)] {
            window.appearance = try XCTUnwrap(NSAppearance(named: name))
            window.layoutIfNeeded()
            layOut()
            root.needsDisplay = true
            root.displayIfNeeded()
            let detailRect = detail.convert(detail.bounds, to: root)
            let bitmap = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: detailRect))
            root.effectiveAppearance.performAsCurrentDrawingAppearance {
                root.cacheDisplay(in: detailRect, to: bitmap)
            }
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent(filename), options: .atomic)
        }
    }

    func testUnreadBadgeKeepsItsFrameBesideReference() async throws {
        await makeController()
        await serveUnreadComments(2)
        let row = try itemRow(1)
        let reference = try XCTUnwrap(texts(ofRow: row).first { $0.stringValue == "#1" })
        let badge = try XCTUnwrap(badgeViews(GitLabUnreadBadge.self, ofRow: row).first)
        let badgeFrame = frameInWindow(badge)
        let referenceFrame = textAlignmentFrameInWindow(reference)
        XCTAssertEqual(badgeFrame.width, 16, accuracy: 0.5)
        XCTAssertEqual(badgeFrame.height, 16, accuracy: 0.5)
        XCTAssertEqual(badgeFrame.minX - referenceFrame.maxX, 4, accuracy: 0.5)
        XCTAssertEqual(badgeFrame.midY, referenceFrame.midY, accuracy: 0.5)
    }

    func testUnreadBadgeKeepsCircleWidthInRow() async throws {
        await makeController()
        await serveUnreadComments(2)
        let row = try itemRow(1)
        let cell = try XCTUnwrap(controller.listView.table.view(atColumn: 0, row: row, makeIfNecessary: true))
        cell.layoutSubtreeIfNeeded()
        let badge = try XCTUnwrap(badgeViews(GitLabUnreadBadge.self, ofRow: row).first)
        XCTAssertLessThanOrEqual(badge.frame.width, 24, "紅圈不能被拉寬")
        XCTAssertGreaterThanOrEqual(badge.frame.width, GitLabPillView.height)
    }

    func testUnreadCommentsShowRedBadgeInsteadOfDot() async throws {
        await makeController()
        await serveUnreadComments(3)

        let row = try itemRow(1)
        let badge = try XCTUnwrap(badgeViews(GitLabUnreadBadge.self, ofRow: row).first, "有未讀留言顯示紅圈")
        XCTAssertEqual(descendants(of: NSTextField.self, in: badge).first?.stringValue, "3")
        XCTAssertTrue(freshDots(ofRow: row).isEmpty, "紅圈取代灰點")
        XCTAssertEqual(badge.frame.height, 16, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(badge.frame.width, 16)
        let title = try XCTUnwrap(texts(ofRow: row).first { $0.stringValue == "第一張" })
        XCTAssertEqual(title.font, Typography.textEmphasized, "標題維持粗體")
        let cell = controller.listView.table.view(atColumn: 0, row: row, makeIfNecessary: true)
        XCTAssertTrue((cell?.accessibilityLabel() ?? "").contains("3 則未讀留言"))

        // 只有其他更新、沒有未讀留言：維持灰點
        let now = Date()
        serve([issueJSON(id: 1, ref: "web#1", title: "第一張", updated: now.addingTimeInterval(30), comments: 3)])
        board.select(1, byUser: true)
        serve([issueJSON(id: 1, ref: "web#1", title: "第一張", updated: now.addingTimeInterval(60), comments: 3)])
        await refreshAndWait()
        XCTAssertTrue(badgeViews(GitLabUnreadBadge.self, ofRow: try itemRow(1)).isEmpty)
        XCTAssertEqual(freshDots(ofRow: try itemRow(1)).count, 1, "未讀 0 但有新動態維持灰點")
    }

    func testUnreadOver99() async throws {
        await makeController()
        await serveUnreadComments(150)
        let badge = try XCTUnwrap(badgeViews(GitLabUnreadBadge.self, ofRow: try itemRow(1)).first)
        XCTAssertEqual(descendants(of: NSTextField.self, in: badge).first?.stringValue, "99+")
    }

    func testClosedRowKeepsUnreadBadgeBesideReference() async throws {
        expandClosedGroup()
        let now = Date()
        serve([issueJSON(id: 1, ref: "web#1", title: "第一張", updated: now.addingTimeInterval(-60),
                         closedAt: now.addingTimeInterval(-3_600), comments: 0)])
        await makeController()
        await refreshAndWait()
        serve([issueJSON(id: 1, ref: "web#1", title: "第一張", updated: now.addingTimeInterval(-60),
                         closedAt: now.addingTimeInterval(-3_600), comments: 2)])
        await refreshAndWait()

        let row = try itemRow(1)
        let cell = try XCTUnwrap(controller.listView.table.view(atColumn: 0, row: row, makeIfNecessary: true))
        let reference = try XCTUnwrap(texts(ofRow: row).first { $0.stringValue == "#1" })
        let unread = try XCTUnwrap(badgeViews(GitLabUnreadBadge.self, ofRow: row).first)
        let minX = { (view: NSView) in view.convert(view.bounds, to: cell).minX }
        XCTAssertLessThan(minX(reference), minX(unread))
        XCTAssertTrue(badgeViews(GitLabClosedBadge.self, ofRow: row).isEmpty)
    }

    func testSectionCountUsesOpenOnly() async throws {
        let now = Date()
        serve([
            issueJSON(id: 1, ref: "web#1", title: "開著", updated: now.addingTimeInterval(-60)),
            issueJSON(id: 2, ref: "web#2", title: "已關", updated: now.addingTimeInterval(-30),
                      closedAt: now.addingTimeInterval(-86_400)),
        ])
        expandClosedGroup()
        await makeController()
        await refreshAndWait()
        XCTAssertEqual(texts(ofRow: 0).map(\.stringValue), ["TASK", "1"], "段標題張數只算開著的")
        XCTAssertEqual(controller.listView.table.numberOfRows, 4, "展開時已關閉的單在「已關閉」子標題下")
    }

    func testDetailShowsClosedBadge() async throws {
        expandClosedGroup()
        let now = Date()
        serve([
            issueJSON(id: 1, ref: "web#1", title: "已關", updated: now.addingTimeInterval(-30),
                      closedAt: now.addingTimeInterval(-86_400)),
        ])
        await makeController()
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 1)
        XCTAssertEqual(descendants(of: GitLabClosedBadge.self, in: controller.detailView).count, 1)

        serve([issueJSON(id: 1, ref: "web#1", title: "又開了", updated: now)])
        await refreshAndWait()
        XCTAssertTrue(descendants(of: GitLabClosedBadge.self, in: controller.detailView).isEmpty)
    }

    func testSelectingClearsRedBadge() async throws {
        await makeController()
        await serveUnreadComments(3)
        XCTAssertEqual(badgeViews(GitLabUnreadBadge.self, ofRow: try itemRow(1)).count, 1, "前提：有紅圈")

        controller.listView.confirmClick(onRow: try itemRow(1))

        XCTAssertTrue(badgeViews(GitLabUnreadBadge.self, ofRow: try itemRow(1)).isEmpty, "使用者選取後紅圈消失")
    }

    // MARK: 詳細內容

    func testDueDateChipShowsFullTextAndIsWideEnough() async throws {
        serve([issueJSON(id: 1, ref: "web#65", title: "有期限的單", due: "2026-11-10", assigned: true)])
        transport.set("discussions/1", .respond("[]"))
        await makeController()
        await refreshAndWait()
        layOut()

        let chips = descendants(of: GitLabTagView.self, in: controller.detailView)
        XCTAssertEqual(chips.count, 1)
        let chip = try XCTUnwrap(chips.first)
        let label = try XCTUnwrap(descendants(of: NSTextField.self, in: chip).first)
        XCTAssertEqual(label.attributedStringValue.string, "期限 11/10")
        let fonts: [NSAttributedString.Key: Any] = [.font: Typography.text]
        let dataFonts: [NSAttributedString.Key: Any] = [.font: Typography.data]
        let minimumWidth = ("期限 " as NSString).size(withAttributes: fonts).width
            + ("11/10" as NSString).size(withAttributes: dataFonts).width
        XCTAssertGreaterThanOrEqual(label.frame.width, ceil(minimumWidth), "日期被截斷")
        XCTAssertGreaterThanOrEqual(chip.preferredSize.width, ceil(minimumWidth))
        // 儲存格實際繪製整段文字需要的寬度；標籤比它窄，尾端就會被截掉。
        let drawnWidth = try XCTUnwrap(label.cell?.cellSize.width)
        XCTAssertGreaterThanOrEqual(label.frame.width, drawnWidth, "標籤寬度小於文字實際繪製寬度，日期會被截斷")
    }

    func testDetailFieldsAndEmptyStates() async throws {
        let now = Date()
        serve([
            issueJSON(id: 1, ref: "web#65", title: "有欄位的單", description: "內文", updated: now.addingTimeInterval(-300),
                      labels: ["bug"], milestone: "v1", due: "2026-11-20", assigned: true),
            issueJSON(id: 2, ref: "web#66", kind: "issue", title: "光禿禿的單", updated: now.addingTimeInterval(-600)),
        ])
        transport.set("discussions/1", .respond("[]"))
        transport.set("discussions/2", .respond("[]"))
        await makeController()
        await refreshAndWait()
        await waitUntil { self.board.notesState(for: 1) != nil && self.board.notesState(for: 1) != .loading }
        layOut()

        let detail = controller.detailView
        var texts = visibleTexts(in: detail)
        XCTAssertTrue(texts.contains("web#65"))
        XCTAssertTrue(texts.contains(" · Task"))
        XCTAssertTrue(texts.contains("有欄位的單"))
        XCTAssertTrue(texts.contains("小明 開的 · 指派給你 · 5 分鐘前更新"))
        XCTAssertTrue(texts.contains("bug"))
        XCTAssertTrue(texts.contains("里程碑 v1"), "寫出里程碑，和標籤分得出來")
        XCTAssertTrue(texts.contains("期限 11/20"))
        XCTAssertTrue(texts.contains("內文"))
        XCTAssertTrue(texts.contains("描述"))
        XCTAssertTrue(texts.contains("最近留言"))
        XCTAssertTrue(texts.contains("還沒有留言。"))

        board.select(2, byUser: false)
        await waitUntil { self.board.notesState(for: 2) != nil && self.board.notesState(for: 2) != .loading }
        layOut()
        texts = visibleTexts(in: detail)
        XCTAssertTrue(texts.contains("沒有描述。"))
        XCTAssertFalse(texts.contains("bug"))
        XCTAssertFalse(texts.contains("里程碑 v1"))
        XCTAssertFalse(texts.contains { $0.hasPrefix("期限") }, "沒有期限就不顯示小標")
        XCTAssertTrue(texts.contains("小明 開的 · 未指派 · 10 分鐘前更新"))
    }

    /// 比照 GitLab：每則留言一張卡片（無彩底色、圓角），作者粗體；描述裡的標題依層級放大。
    func testNotesAreCardsAndHeadingsAreLarger() throws {
        let detail = GitLabDetailView(openURL: { _ in })
        detail.frame = NSRect(x: 0, y: 0, width: 600, height: 800)
        let item = GitLabTestFixtures.item(description: "# 一級\n\n## 二級\n\n內文")
        let base = URL(string: "http://gitlab.internal")!
        let now = Date()
        let notes = [1, 2].map {
            GitLabNote(id: $0, author: GitLabTestFixtures.bob, body: "留言 \($0)", createdAt: now.addingTimeInterval(-120), isSystem: false)
        }
        detail.show(item: item, me: nil, notes: .loaded(GitLabNotes(notes: notes, hasMore: false)), baseURL: base, now: now)

        let cards = descendants(of: InspectorGroupView.self, in: detail)
        XCTAssertEqual(cards.count, 2, "一則留言一張卡片")
        let meta = try XCTUnwrap(descendants(of: NSTextField.self, in: cards[0]).first { $0.stringValue == "小華 · 2 分鐘前" })
        let author = meta.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        XCTAssertEqual(author, Typography.textEmphasized, "作者粗體")

        let description = try XCTUnwrap(descendants(of: NSTextView.self, in: detail).first { $0.string.contains("二級") })
        let storage = try XCTUnwrap(description.textStorage)
        func size(_ needle: String) -> CGFloat? {
            let range = (storage.string as NSString).range(of: needle)
            return (storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)?.pointSize
        }
        XCTAssertEqual(size("一級"), 20)
        XCTAssertEqual(size("二級"), 17)
        XCTAssertEqual(size("內文"), 13)
    }

    func testNotesStates() throws {
        let detail = GitLabDetailView(openURL: { [unowned self] in opened.append($0) })
        var retried = 0
        detail.onRetryNotes = { retried += 1 }
        detail.frame = NSRect(x: 0, y: 0, width: 400, height: 500)
        let item = GitLabTestFixtures.item(description: "描述")
        let base = URL(string: "http://gitlab.internal")!
        let now = Date()
        let note = GitLabNote(id: 1, author: GitLabTestFixtures.bob, body: "留言內容", createdAt: now.addingTimeInterval(-120), isSystem: false)

        detail.show(item: item, me: nil, notes: .loading, baseURL: base, now: now)
        XCTAssertTrue(visibleTexts(in: detail).contains("讀取留言中…"))

        detail.show(item: item, me: nil, notes: .loaded(GitLabNotes(notes: [], hasMore: true)), baseURL: base, now: now)
        XCTAssertTrue(visibleTexts(in: detail).contains("最近 100 筆動態裡沒有留言。"))
        try button("在瀏覽器看全部留言", in: detail).performClick(nil)
        XCTAssertEqual(opened, [URL(string: item.webURL)!])

        detail.show(item: item, me: nil, notes: .loaded(GitLabNotes(notes: [note], hasMore: false)), baseURL: base, now: now)
        var texts = visibleTexts(in: detail)
        XCTAssertTrue(texts.contains("小華 · 2 分鐘前"))
        XCTAssertTrue(texts.contains("留言內容"))
        XCTAssertTrue(texts.contains("1"), "右側顯示的則數")
        XCTAssertFalse(descendants(of: NSButton.self, in: detail).contains { $0.title == "在瀏覽器看全部留言" })

        detail.show(item: item, me: nil, notes: .loaded(GitLabNotes(notes: [note], hasMore: true)), baseURL: base, now: now)
        _ = try button("在瀏覽器看全部留言", in: detail)

        detail.show(item: item, me: nil, notes: .failed(.forbidden), baseURL: base, now: now)
        texts = visibleTexts(in: detail)
        XCTAssertTrue(texts.contains(GitLabError.forbidden.message))
        XCTAssertTrue(texts.contains("描述"), "留言失敗不影響描述")
        try button("重試", in: detail).performClick(nil)
        XCTAssertEqual(retried, 1)
    }

    func testGitHubNotesFailureUsesGitHubPresentation() throws {
        let detail = GitLabDetailView(openURL: { _ in })
        detail.frame = NSRect(x: 0, y: 0, width: 400, height: 500)
        let item = GitLabTestFixtures.item(source: .gitHub, description: "描述")
        let base = URL(string: "https://github.com")!

        detail.show(item: item, me: nil, notes: .failed(.unreachable(host: "api.github.com")), baseURL: base, now: Date())
        let texts = visibleTexts(in: detail)
        XCTAssertTrue(texts.contains("連不上 GitHub（api.github.com）。"))
        XCTAssertFalse(texts.contains { $0.contains("VPN") || $0.contains("區域網路") || $0.contains("GitLab") })
    }

    func testLinksLookLikeLinksAndOpenThroughInjectedOpener() throws {
        let detail = GitLabDetailView(openURL: { [unowned self] in opened.append($0) })
        detail.frame = NSRect(x: 0, y: 0, width: 400, height: 500)
        let item = GitLabTestFixtures.item(description: "看[這裡](http://example.com/x)")
        detail.show(item: item, me: nil, notes: .loading, baseURL: URL(string: "http://gitlab.internal")!, now: Date())
        detail.layoutSubtreeIfNeeded()

        let textView = try XCTUnwrap(descendants(of: NSTextView.self, in: detail).first { $0.string.contains("這裡") })
        let storage = try XCTUnwrap(textView.textStorage)
        let linkLocation = (storage.string as NSString).range(of: "這裡").location
        let attributes = storage.attributes(at: linkLocation, effectiveRange: nil)
        XCTAssertNotNil(attributes[.link])
        XCTAssertEqual(attributes[.foregroundColor] as? NSColor, .linkColor, "連結不是一般文字色")
        XCTAssertEqual(textView.linkTextAttributes?[.foregroundColor] as? NSColor, .linkColor)

        let url = URL(string: "http://example.com/x")!
        XCTAssertTrue(try XCTUnwrap(textView.delegate?.textView?(textView, clickedOnLink: url, at: linkLocation)))
        XCTAssertEqual(opened, [url])
    }

    func testOnlyWebLinksAreOpened() throws {
        let detail = GitLabDetailView(openURL: { [unowned self] in opened.append($0) })
        detail.frame = NSRect(x: 0, y: 0, width: 400, height: 500)
        detail.show(item: GitLabTestFixtures.item(description: "看[這裡](http://example.com/x)"), me: nil, notes: .loading,
                    baseURL: URL(string: "http://gitlab.internal")!, now: Date())
        detail.layoutSubtreeIfNeeded()
        let textView = try XCTUnwrap(descendants(of: NSTextView.self, in: detail).first { $0.string.contains("這裡") })
        let delegate = try XCTUnwrap(textView.delegate)

        for blocked in ["file:///tmp/x", "smb://host/share", "vscode://file/x", "x-apple.systempreferences:com.apple.preference"] {
            let url = try XCTUnwrap(URL(string: blocked))
            XCTAssertTrue(try XCTUnwrap(delegate.textView?(textView, clickedOnLink: url, at: 0)), "吞掉：\(blocked)")
        }
        XCTAssertEqual(opened, [], "非網頁連結不開")

        let secure = try XCTUnwrap(URL(string: "HTTPS://example.com/a"))
        XCTAssertTrue(try XCTUnwrap(delegate.textView?(textView, clickedOnLink: secure, at: 0)))
        XCTAssertEqual(opened, [secure], "https（不分大小寫）照開")
    }

    func testDetailScrollsToTopOnSelection() async throws {
        let longDescription = (1...80).map { "第 \($0) 行" }.joined(separator: "\n\n")
        let now = Date()
        serve([
            issueJSON(id: 1, title: "長的", description: longDescription, updated: now.addingTimeInterval(-60)),
            issueJSON(id: 2, ref: "web#2", title: "短的", updated: now.addingTimeInterval(-120)),
        ])
        await makeController()
        await refreshAndWait()

        let clip = controller.detailView.scrollView.contentView
        let documentHeight = try XCTUnwrap(controller.detailView.scrollView.documentView).frame.height
        XCTAssertGreaterThan(documentHeight, clip.bounds.height, "內容要比可視範圍長才能驗證捲動")
        clip.scroll(to: NSPoint(x: 0, y: documentHeight - clip.bounds.height))
        controller.detailView.scrollView.reflectScrolledClipView(clip)
        XCTAssertGreaterThan(clip.bounds.origin.y, 0)

        board.select(2, byUser: true)
        layOut()
        XCTAssertEqual(clip.bounds.origin.y, 0, "換選取就捲回頂端")
    }

    // MARK: 錯誤與空狀態

    func testErrorStates() async throws {
        makeBoard(tokenReader: FailingTokenReader(error: .tokenNotFound))
        await makeController()
        await refreshAndWait()

        let texts = visibleTexts(in: controller.view)
        XCTAssertTrue(texts.contains("讀取失敗"), "從沒成功過：摘要寫讀取失敗")
        XCTAssertTrue(texts.contains("Keychain 裡找不到 gitlab-token。"))
        let hint = try XCTUnwrap(GitLabError.tokenNotFound.presentation(for: .gitLab).hint)
        XCTAssertTrue(texts.contains(hint.command))
        XCTAssertTrue(texts.contains(try XCTUnwrap(hint.note)))
        let command = try XCTUnwrap(descendants(of: NSTextField.self, in: controller.view).first { $0.stringValue == hint.command })
        XCTAssertEqual(command.font, Typography.data)
        XCTAssertFalse(descendants(of: NSButton.self, in: controller.view).contains { $0.title == "打開隱私權與安全性設定" })
        XCTAssertTrue(controller.splitView.isHidden, "失敗時清單與詳細內容的位置換成說明")
        _ = try button("重新整理", in: controller.view)
    }

    /// 連不上：多一顆打開隱私權設定的按鈕，並指出路徑。
    func testUnreachableOffersPrivacySettings() async throws {
        transport.set("issues", .fail(URLError(.cannotConnectToHost)))
        await makeController()
        await refreshAndWait()
        let texts = visibleTexts(in: controller.view)
        XCTAssertTrue(texts.contains(GitLabError.unreachable(host: "gitlab.internal").message))
        XCTAssertTrue(texts.contains("› 區域網路"))
        try button("打開隱私權與安全性設定", in: controller.view).performClick(nil)
        XCTAssertEqual(opened, [URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!])
    }

    func testFailureAfterSuccessKeepsListAndShowsFailMark() async throws {
        serveTwoTasksAndAnIssue()
        await makeController()
        await refreshAndWait()
        let rowCount = controller.listView.table.numberOfRows
        XCTAssertGreaterThan(rowCount, 0)

        transport.set("issues", .fail(URLError(.cannotConnectToHost)))
        await refreshAndWait()

        XCTAssertEqual(controller.listView.table.numberOfRows, rowCount, "保留清單")
        XCTAssertEqual(controller.listView.table.selectedRow, try itemRow(1), "保留選取")
        let summary = try XCTUnwrap(descendants(of: NSTextField.self, in: controller.toolbarView)
            .first { $0.stringValue.contains("更新失敗：") })
        XCTAssertEqual(summary.stringValue, "web · 更新失敗：連不上 GitLab（顯示 10:42 的資料）", "前面仍有專案名稱")
        XCTAssertEqual(summary.toolTip, GitLabError.unreachable(host: "gitlab.internal").message)
        let badge = try XCTUnwrap(descendants(of: StatusBadge.self, in: controller.toolbarView).first { !$0.isHiddenOrHasHiddenAncestor })
        XCTAssertEqual(badge.status, .failed)
    }

    func testEmptyListMessage() async throws {
        serve([])
        await makeController()
        await refreshAndWait()
        XCTAssertTrue(visibleTexts(in: controller.view).contains("這個專案沒有指派給你或你開的單。"))
    }

    func testFirstLoadShowsCenteredLoadingText() async throws {
        transport.set("issues", .hold)
        await makeController()
        layOut()
        let texts = visibleTexts(in: controller.view)
        XCTAssertTrue(texts.contains("讀取中…"), "中央")
        XCTAssertTrue(texts.contains("web · 讀取中…"), "摘要寫專案名稱")
        await waitUntil { self.transport.heldCount("issues") > 0 }
    }

    // MARK: 動作

    func testCopyActions() async throws {
        serveTwoTasksAndAnIssue()
        await makeController()
        await refreshAndWait()
        controller.detailView.copiedFeedbackDuration = 0.05
        XCTAssertEqual(GitLabDetailView.defaultCopiedFeedbackDuration, 1.5)
        let item = try XCTUnwrap(board.selectedItem)

        controller.copySelectedPrompt()
        XCTAssertEqual(pasteboard.string(forType: .string), GitLabPrompt.text(for: item))
        XCTAssertNotNil(findButton("已拷貝", in: controller.detailView))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(findButton("已拷貝", in: controller.detailView))
        _ = try button("拷貝成 prompt", in: controller.detailView)

        controller.copySelectedLink()
        XCTAssertEqual(pasteboard.string(forType: .string), item.webURL)
        XCTAssertNotNil(findButton("已拷貝", in: controller.detailView))
        try await Task.sleep(nanoseconds: 300_000_000)
        _ = try button("拷貝連結", in: controller.detailView)
    }

    func testOpenInBrowserUsesInjectedOpener() async throws {
        serveTwoTasksAndAnIssue()
        await makeController()
        await refreshAndWait()
        let item = try XCTUnwrap(board.selectedItem)
        controller.openSelectedInBrowser()
        XCTAssertEqual(opened, [URL(string: item.webURL)!])
    }

    func testListCopyCommandCopiesLink() async throws {
        serveTwoTasksAndAnIssue()
        await makeController()
        await refreshAndWait()
        let item = try XCTUnwrap(board.selectedItem)

        XCTAssertTrue(window.makeFirstResponder(controller.listView.table))
        XCTAssertTrue(try XCTUnwrap(window.firstResponder).tryToPerform(#selector(NSText.copy(_:)), with: nil))
        XCTAssertEqual(pasteboard.string(forType: .string), item.webURL)
    }

    func testEscapeInListCallsOnClose() async throws {
        serveTwoTasksAndAnIssue()
        await makeController()
        await refreshAndWait()
        controller.listView.table.keyDown(with: try keyEvent(53, characters: "\u{1b}"))
        XCTAssertEqual(closeCount, 1)
    }

    func testArrowKeysSelectByUser() async throws {
        serveTwoTasksAndAnIssue()
        await makeController()
        await refreshAndWait()
        serveTwoTasksAndAnIssue(updatedOffset: 30)
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 1)
        XCTAssertTrue(board.state.snapshotItems.allSatisfy { board.isFresh($0) }, "三張都有新動態")

        try pressDown()
        XCTAssertEqual(board.selectedID, 2)
        let second = try XCTUnwrap(board.state.snapshotItems.first { $0.id == 2 })
        XCTAssertFalse(board.isFresh(second), "方向鍵選取算使用者已讀")
        let secondRow = try itemRow(2)
        let dots = { self.descendants(of: NSImageView.self, in: self.controller.listView.table.view(atColumn: 0, row: secondRow, makeIfNecessary: true))
            .filter { $0.identifier == GitLabListView.freshDotIdentifier && !$0.isHiddenOrHasHiddenAncestor } }
        XCTAssertTrue(dots().isEmpty, "新動態圓點消失")

        try pressDown()
        XCTAssertEqual(board.selectedID, 3, "從 Task 段最後一張跳到 Issue 段第一張")
        XCTAssertEqual(controller.listView.table.selectedRow, try itemRow(3), "跳過段標題")

        try pressDown()
        XCTAssertEqual(board.selectedID, 3, "到底不動")
        try pressUp()
        XCTAssertEqual(board.selectedID, 2)
    }

    func testButtonsSendGitLabActions() async throws {
        serveTwoTasksAndAnIssue()
        await makeController()
        await refreshAndWait()
        let recorder = RecordingActions()
        controller.nextResponder = recorder

        let titles = ["重新整理", "關閉", "拷貝成 prompt", "在瀏覽器開啟", "拷貝連結", "開任務…", "交給 Bot"]
        for title in titles {
            let target = try button(title, in: controller.view)
            let action = try XCTUnwrap(target.action, title)
            XCTAssertTrue(GitLabViewController.buttonActions.contains(action), "\(title) 的 action 不在 buttonActions")
            XCTAssertNil(target.target, "\(title) 的 target 要是 nil")
        }
        XCTAssertEqual(GitLabViewController.buttonActions.count, 7)

        // nil target 的動作沿 responder chain 找人：從按鈕往上走，直到有人接。
        let promptButton = try button("拷貝成 prompt", in: controller.view)
        var responder: NSResponder? = promptButton
        while let current = responder, !current.responds(to: promptButton.action!) { responder = current.nextResponder }
        XCTAssertTrue(responder === recorder, "假 responder 在 view controller 後面")
        _ = responder?.perform(promptButton.action!, with: promptButton)
        XCTAssertEqual(recorder.received, [#selector(GitLabActions.copyGitLabPrompt(_:))])
    }

    // MARK: 範圍

    func testGitHubScopeShowsOnlyThatProject() async throws {
        gitHubIssues([
            GitHubJSON.issue(id: 101, number: 1, repo: "octo/demo"),
            GitHubJSON.issue(id: 102, number: 2, repo: "octo/demo"),
            GitHubJSON.issue(id: 103, number: 3, repo: "octo/other"),
        ])
        await makeController(location: Self.demoLocation)
        await waitUntil { self.gitHubBoard.state.snapshotItems.count == 3 && !self.gitHubBoard.isLoading }
        layOut()

        XCTAssertEqual(controller.scope, .project(.gitHub, path: "octo/demo"))
        XCTAssertTrue(controller.currentBoard === gitHubBoard)
        XCTAssertEqual(board.visibility, .hidden, "另一個來源一張都不看")
        XCTAssertEqual(controller.listView.table.numberOfRows, 3, "ISSUE 段＋2 張")
        XCTAssertEqual(texts(ofRow: 0).map(\.stringValue), ["ISSUE", "2"])
        XCTAssertEqual(toolbarSourceIcon(), "GitHub")
        XCTAssertEqual(toolbarSourceIconView()?.image?.isTemplate, true)
        XCTAssertEqual(toolbarSourceIconView()?.contentTintColor, .secondaryLabelColor, "GitHub 標誌維持單色")
        XCTAssertFalse(toolbarTexts().contains("GITHUB"))
        XCTAssertTrue(toolbarTexts().contains("demo · Issue 2 · 10:42 更新"))
    }

    func testGitLabScopeTitleSkipsZeroTypes() async throws {
        serve((1...7).map { issueJSON(id: $0, ref: "api-v2#\($0)") })
        await makeController(location: Self.apiLocation)
        await waitUntil { !self.board.isLoading && self.board.state != .idle }
        layOut()

        let summary = try XCTUnwrap(descendants(of: NSTextField.self, in: controller.toolbarView)
            .first { $0.stringValue == "api-v2 · Task 7 · 10:42 更新" }, "沒有 Issue 就不寫 Issue")
        let text = summary.attributedStringValue
        for offset in 0..<"api-v2".count {
            XCTAssertEqual(text.attribute(.font, at: offset, effectiveRange: nil) as? NSFont, Typography.text,
                           "專案名稱整段是 Text 字型（第 \(offset) 字）")
        }
        let count = (text.string as NSString).range(of: "7")
        XCTAssertEqual(text.attribute(.font, at: count.location, effectiveRange: nil) as? NSFont, Typography.data)
    }

    func testSwitchingProjectSelectsFirst() async throws {
        let now = Date()
        func serveBoth(offset: TimeInterval) {
            serve([
                issueJSON(id: 1, ref: "web#1", updated: now.addingTimeInterval(-60 + offset)),
                issueJSON(id: 2, ref: "web#2", updated: now.addingTimeInterval(-120 + offset)),
                issueJSON(id: 11, ref: "api-v2#11", updated: now.addingTimeInterval(-90 + offset)),
                issueJSON(id: 12, ref: "api-v2#12", updated: now.addingTimeInterval(-30 + offset)),
            ])
        }
        serveBoth(offset: 0)
        await makeController()
        await refreshAndWait()
        serveBoth(offset: 30)
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 1)
        let newest = try XCTUnwrap(board.state.snapshotItems.first { $0.id == 12 })
        XCTAssertTrue(board.isFresh(newest), "前提：B 的單有新動態")

        await show(Self.apiLocation)

        XCTAssertEqual(controller.scope, .project(.gitLab, path: "group/api-v2"))
        XCTAssertEqual(controller.selectedItem?.id, 12, "選 B 的第一張")
        XCTAssertEqual(controller.listView.table.selectedRow, try itemRow(12))
        XCTAssertTrue(board.isFresh(newest), "自動選取不算已讀")
    }

    func testScopeMessages() async throws {
        probe.set("/nr", .notRepository)
        probe.set("/no", .noOrigin)
        probe.set("/gu", .gitUnavailable)
        probe.set("/bb", .url("https://bitbucket.org/team/app.git"))
        probe.set("/local", .url("/srv/git/app.git"))
        probe.set("/fail", .failed("fatal: detected dubious ownership"))
        await makeController(location: nil)
        controller.open()
        await waitUntil { !self.controller.isScopePending }

        let location = { (directory: String) in IssueLocation(directory: directory, isSSHPane: false) }
        let cases: [(IssueLocation, IssueScope, String, String?)] = [
            (IssueLocation(directory: nil, isSSHPane: false), .noWorkspace, "還沒有任何 Workspace。", nil),
            (IssueLocation(directory: "/repo/web", isSSHPane: true), .sshPane,
             "SSH 窗格裡的專案不支援，請切到本機的終端機。", nil),
            (location("/nr"), .notRepository, "檢查的資料夾 /nr 不是 git repository。", "Workspace 設定…"),
            (location("/no"), .noOrigin, "這個 repository 沒有 origin remote。", nil),
            (location("/gu"), .gitUnavailable, "找不到可用的 git（需要 Xcode Command Line Tools）。", nil),
            (location("/bb"), .unsupportedHost(host: "bitbucket.org", path: "team/app"),
             "origin 在 bitbucket.org/team/app，不是 GitHub，也不是設定的 GitLab（gitlab.internal）。", "打開設定"),
            (location("/local"), .unparsableOrigin("/srv/git/app.git"), "看不懂 origin 的網址：/srv/git/app.git。", nil),
            (location("/fail"), .failed(reason: "fatal: detected dubious ownership"),
             "讀取 git remote 失敗：fatal: detected dubious ownership", "重試"),
        ]
        for (location, scope, message, buttonTitle) in cases {
            await show(location)
            XCTAssertEqual(controller.scope, scope)
            XCTAssertTrue(visibleTexts(in: controller.view).contains(message), "\(scope) 的說明")
            XCTAssertEqual(toolbarTexts(), ["我的單"], "\(scope)：標題是「我的單」、摘要空白")
            XCTAssertNil(toolbarSourceIcon(), "\(scope)：還不知道來源，不顯示標誌")
            XCTAssertTrue(controller.splitView.isHidden)
            XCTAssertNil(controller.currentBoard)
            for title in ["打開設定", "重試", "Workspace 設定…"] {
                XCTAssertEqual(findButton(title, in: controller.view) != nil, title == buttonTitle, "\(scope) 的「\(title)」")
            }
        }

        // 「重試」等同 ↻：清掉快取重新判斷。
        try button("重試", in: controller.view).performClick(nil)
        await waitUntil { self.probe.startedCount("/fail") == 2 }

        await show(location("/bb"))
        let hostLabel = try XCTUnwrap(descendants(of: NSTextField.self, in: controller.view)
            .first { $0.stringValue.hasPrefix("origin 在") && !$0.isHiddenOrHasHiddenAncestor })
        let hostText = hostLabel.attributedStringValue
        let hostRange = (hostText.string as NSString).range(of: "bitbucket.org/team/app")
        XCTAssertEqual(hostText.attribute(.font, at: hostRange.location, effectiveRange: nil) as? NSFont, Typography.data,
                       "host/路徑用 Data 字型")
        try button("打開設定", in: controller.view).performClick(nil)
        XCTAssertEqual(openSettingsCount, 1)

        preferences.save(nil)
        controller.settingsDidChange()
        await waitUntil { !self.controller.isScopePending }
        layOut()
        XCTAssertTrue(visibleTexts(in: controller.view).contains(
            "origin 在 bitbucket.org/team/app，不是 GitHub，也還沒開啟 GitLab。"))

        gitHubEnabled = false
        await show(Self.demoLocation)
        XCTAssertEqual(controller.scope, .gitHubDisabled(path: "octo/demo"))
        XCTAssertTrue(visibleTexts(in: controller.view).contains("這是 GitHub 專案，GitHub 尚未開啟。"))
        XCTAssertEqual(toolbarTexts(), ["我的單"])
        try button("打開設定", in: controller.view).performClick(nil)
        XCTAssertEqual(openSettingsCount, 2)
    }

    private static let notRepositoryHint = "切到專案資料夾後會自動更新；在原地建立 repository 後請按 ⌘R。"

    private func notRepositoryMessage(for path: String) -> String {
        "檢查的資料夾 \(path) 不是 git repository。"
    }

    private func messageLabel(_ text: String) throws -> NSTextField {
        try XCTUnwrap(descendants(of: NSTextField.self, in: controller.view).first {
            $0.stringValue == text && !$0.isHiddenOrHasHiddenAncestor
        }, text)
    }

    func testNotRepositoryMessageUsesDataFontAndAbbreviatesHome() async throws {
        let homePath = NSHomeDirectory() + "/splex-test/plain"
        let outsidePath = "/work/plain"
        await makeController(location: nil)
        controller.open()

        for (directory, displayPath) in [(homePath, "~/splex-test/plain"), (outsidePath, outsidePath)] {
            probe.set(directory, .notRepository)
            await show(IssueLocation(directory: directory, isSSHPane: false))
            let text = try messageLabel(notRepositoryMessage(for: displayPath)).attributedStringValue
            let range = (text.string as NSString).range(of: displayPath)
            var fontRange = NSRange()
            XCTAssertEqual(text.attribute(.font, at: range.location, effectiveRange: &fontRange) as? NSFont, Typography.data)
            XCTAssertEqual(fontRange, range)
            _ = try messageLabel(Self.notRepositoryHint)
            XCTAssertTrue(try button("Workspace 設定…", in: controller.view).isEnabled)
        }
    }

    func testNotRepositoryMessageKeepsAppliedPathDuringUncachedSwitch() async throws {
        let first = IssueLocation(directory: "/plain/first", isSSHPane: false)
        let second = IssueLocation(directory: "/plain/second", isSSHPane: false)
        await makeController(location: first)

        XCTAssertNil(controller.cachedScope(for: second))
        controller.setLocation(second)
        board.onChange?()
        XCTAssertTrue(controller.isScopePending)
        _ = try messageLabel(notRepositoryMessage(for: "/plain/first"))
        XCTAssertTrue(try button("Workspace 設定…", in: controller.view).isEnabled)

        await waitUntil { !self.controller.isScopePending }
        _ = try messageLabel(notRepositoryMessage(for: "/plain/second"))
    }

    func testNotRepositoryMessageUpdatesImmediatelyOnCacheHit() async throws {
        let first = IssueLocation(directory: "/plain/first", isSSHPane: false)
        let second = IssueLocation(directory: "/plain/second", isSSHPane: false)
        await makeController(location: first)
        let cached = await controller.scope(for: second)
        XCTAssertEqual(cached, .notRepository)

        controller.setLocation(second)

        XCTAssertFalse(controller.isScopePending)
        _ = try messageLabel(notRepositoryMessage(for: "/plain/second"))
    }

    func testNotRepositoryMessageFollowsBackgroundRecheckAndRefresh() async throws {
        await makeController(location: IssueLocation(directory: "/plain/first", isSSHPane: false))
        let cached = await controller.scope(for: Self.webLocation)
        XCTAssertEqual(cached, .project(.gitLab, path: "group/web"))
        probe.set("/repo/web", .notRepository)

        controller.setLocation(Self.webLocation)
        XCTAssertEqual(controller.scope, cached)
        await waitUntil { self.controller.scope == .notRepository }
        _ = try messageLabel(notRepositoryMessage(for: "/repo/web"))

        // 模擬在原地 git init 後按 ⌘R，目錄相同但已有 repository。
        probe.set("/repo/web", .noOrigin)
        controller.refresh()
        await waitUntil { !self.controller.isScopePending }
        XCTAssertEqual(controller.scope, .noOrigin)
        _ = try messageLabel("這個 repository 沒有 origin remote。")
        XCTAssertNil(findButton("Workspace 設定…", in: controller.view))
    }

    func testNotRepositoryLongPathFitsInDarkAndLight() async throws {
        let path = "/work" + String(repeating: "/workspace-with-a-long-folder-name", count: 5)
        await makeController(width: 660, location: IssueLocation(directory: path, isSSHPane: false), backingScaleFactor: 2)
        let explanation = try messageLabel(notRepositoryMessage(for: path))
        let hint = try messageLabel(Self.notRepositoryHint)
        let settingsButton = try button("Workspace 設定…", in: controller.view)
        let root = controller.view

        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            window.appearance = try XCTUnwrap(NSAppearance(named: appearance))
            layOut()

            let frames = [explanation, hint, settingsButton].map { $0.convert($0.bounds, to: root) }
            for frame in frames {
                XCTAssertFalse(frame.isEmpty, name)
                XCTAssertTrue(root.bounds.contains(frame), name)
            }
            XCTAssertGreaterThan(frames[0].height, frames[1].height, "\(name) 路徑應換行")
            XCTAssertGreaterThan(frames[0].minY, frames[1].maxY, name)
            XCTAssertGreaterThan(frames[1].minY, frames[2].maxY, name)
            let bitmap = try capturePaletteScreenshot(of: root, named: "not-repo-message-\(name)", in: self)
            XCTAssertEqual(bitmap.pixelsWide, Int(root.bounds.width * 2))
            XCTAssertEqual(bitmap.pixelsHigh, Int(root.bounds.height * 2))
        }
    }

    func testNotRepositoryMessageFitsInNarrowContentAfterResizing() async throws {
        let path = "/work" + String(repeating: "/workspace-with-a-long-folder-name", count: 5)
        await makeController(width: 280, location: IssueLocation(directory: path, isSSHPane: false))
        let explanation = try messageLabel(notRepositoryMessage(for: path))
        let hint = try messageLabel(Self.notRepositoryHint)
        let settingsButton = try button("Workspace 設定…", in: controller.view)
        let root = controller.view

        for width: CGFloat in [280, 660, 280] {
            window.setContentSize(NSSize(width: width, height: 600))
            layOut()
            XCTAssertEqual(root.bounds.width, width, accuracy: 0.5)
            if width == 660 {
                XCTAssertGreaterThan(explanation.bounds.width, 280, "內容區放寬時長路徑也應展開")
            }

            for label in [explanation, hint] {
                let cell = try XCTUnwrap(label.cell)
                let textBounds = NSRect(x: 0, y: 0, width: label.bounds.width, height: root.bounds.height)
                let wrappedHeight = cell.cellSize(forBounds: textBounds).height
                XCTAssertGreaterThanOrEqual(label.bounds.height + 0.5, wrappedHeight,
                                            "\(width) pt 應顯示完整文字：\(label.stringValue)")
                XCTAssertTrue(root.bounds.contains(label.convert(label.bounds, to: root)))
            }

            XCTAssertTrue(root.bounds.contains(settingsButton.convert(settingsButton.bounds, to: root)))
            XCTAssertGreaterThan(frameInWindow(explanation).minY, frameInWindow(hint).maxY)
            XCTAssertGreaterThan(frameInWindow(hint).minY, frameInWindow(settingsButton).maxY)
        }
    }

    func testEmptyProjectAndTruncationNote() async throws {
        let truncationNote = "已載入的部分沒有符合的單，結果沒有全部列出。"
        serve([issueJSON(id: 1, ref: "web#1")])
        await makeController(location: Self.apiLocation)
        await waitUntil { !self.board.isLoading && self.board.state != .idle }
        layOut()
        var texts = visibleTexts(in: controller.view)
        XCTAssertTrue(texts.contains("這個專案沒有指派給你或你開的單。"), "來源有單，但這個專案沒有")
        XCTAssertFalse(texts.contains(truncationNote))
        XCTAssertTrue(controller.splitView.isHidden)
        XCTAssertTrue(toolbarTexts().contains("api-v2 · 10:42 更新"), "沒有單時專案名稱取 origin 路徑")

        transport.set("issues", .respondWithHeaders(json([issueJSON(id: 1, ref: "web#1")]), ["x-next-page": "2"]))
        await refreshAndWait()
        texts = visibleTexts(in: controller.view)
        XCTAssertFalse(texts.contains("這個專案沒有指派給你或你開的單。"))
        XCTAssertTrue(texts.contains(truncationNote))
    }

    func testSwitchingBackRechecksOriginAndFollowsNewRemote() async throws {
        serve([issueJSON(id: 1, ref: "web#1"), issueJSON(id: 11, ref: "api-v2#11")])
        gitHubIssues([GitHubJSON.issue(id: 101, number: 1)])
        await makeController()
        await show(Self.apiLocation)
        // 人在別的 Workspace 時，/repo/web 的 origin 改指到 GitHub。
        probe.set("/repo/web", .url("https://github.com/octo/demo.git"))

        controller.setLocation(Self.webLocation)
        XCTAssertEqual(controller.scope, .project(.gitLab, path: "group/web"), "先用快取顯示，畫面不閃")
        XCTAssertFalse(controller.isScopePending)

        await waitUntil { self.controller.scope == .project(.gitHub, path: "octo/demo") }
        await waitUntil { !self.gitHubBoard.isLoading && self.gitHubBoard.state != .idle }
        layOut()
        XCTAssertEqual(board.visibility, .hidden)
        XCTAssertEqual(gitHubBoard.visibility, .project("octo/demo"))
        XCTAssertEqual(toolbarSourceIcon(), "GitHub")
    }

    func testOpeningRechecksOriginOfCachedLocation() async throws {
        serve([issueJSON(id: 1, ref: "web#1")])
        gitHubIssues([GitHubJSON.issue(id: 101, number: 1)])
        await makeController()
        controller.close()
        probe.set("/repo/web", .url("https://github.com/octo/demo.git"))

        controller.open()

        await waitUntil { self.controller.scope == .project(.gitHub, path: "octo/demo") }
        XCTAssertEqual(probe.startedCount("/repo/web"), 2)
    }

    func testRecheckWithUnchangedOriginDoesNotRefetch() async throws {
        serve([issueJSON(id: 1, ref: "web#1"), issueJSON(id: 11, ref: "api-v2#11")])
        await makeController()
        await waitUntil { !self.board.isLoading }
        await show(Self.apiLocation)
        let requests = transport.requestCount("issues")

        controller.setLocation(Self.webLocation)
        await waitUntil { self.probe.finishedCount("/repo/web") == 2 }
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(controller.scope, .project(.gitLab, path: "group/web"))
        XCTAssertEqual(transport.requestCount("issues"), requests, "origin 沒變就不重抓單")
    }

    func testStaleRecheckIsNotApplied() async throws {
        serve([issueJSON(id: 1, ref: "web#1"), issueJSON(id: 11, ref: "api-v2#11")])
        await makeController()
        await show(Self.apiLocation)
        probe.set("/repo/web", .url("https://github.com/octo/demo.git"), delay: .milliseconds(150))

        controller.setLocation(Self.webLocation)
        controller.setLocation(Self.apiLocation)
        await waitUntil { self.probe.finishedCount("/repo/web") == 2 }
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(controller.scope, .project(.gitLab, path: "group/api-v2"), "已經切走，晚到的結果不改畫面")
        XCTAssertEqual(gitHubBoard.visibility, .hidden)
    }

    func testStaleScopeResultIsNotApplied() async throws {
        let slowLocation = IssueLocation(directory: "/slow", isSSHPane: false)
        probe.set("/slow", .url("https://github.com/octo/demo.git"), delay: .milliseconds(200))
        serve([issueJSON(id: 11, ref: "api-v2#11")])
        await makeController()

        controller.setLocation(slowLocation)
        controller.setLocation(Self.apiLocation)
        await waitUntil { self.controller.scope == .project(.gitLab, path: "group/api-v2") }
        let settings = IssueScopeSettings(gitLabBaseURL: preferences.baseURL, isGitHubEnabled: true)
        await waitUntil { self.resolver.cachedScope(for: slowLocation, settings: settings) != nil }
        try await Task.sleep(for: .milliseconds(50))
        layOut()

        XCTAssertEqual(controller.scope, .project(.gitLab, path: "group/api-v2"), "A 晚到不改畫面")
        XCTAssertFalse(controller.isScopePending)
        XCTAssertEqual(gitHubBoard.visibility, .hidden)
        XCTAssertEqual(gitHubTransport.requestCount("issues"), 0, "沒有替舊位置抓 GitHub")
        XCTAssertEqual(toolbarSourceIcon(), "GitLab")
    }

    func testPendingScopeDisablesActions() async throws {
        let slowLocation = IssueLocation(directory: "/slow-api-v2", isSSHPane: false)
        probe.set("/slow-api-v2", .url("http://gitlab.internal/group/api-v2.git"), delay: .milliseconds(200))
        serve([issueJSON(id: 1, ref: "web#1"), issueJSON(id: 11, ref: "api-v2#11")])
        await makeController()
        await waitUntil { !self.board.isLoading && self.board.selectedItem != nil }
        layOut()
        XCTAssertTrue(actionButtons().allSatisfy(\.isEnabled), "前提：按鈕可按")

        controller.setLocation(slowLocation)
        layOut()
        XCTAssertTrue(controller.isScopePending)
        XCTAssertEqual(controller.scope, .project(.gitLab, path: "group/web"), "待定時間內仍顯示 A")
        XCTAssertFalse(controller.splitView.isHidden)
        XCTAssertNotNil(controller.listView.row(ofItemID: 1))
        XCTAssertNil(controller.selectedItem)
        XCTAssertTrue(actionButtons().allSatisfy { !$0.isEnabled }, "待定期間三顆按鈕停用")

        await waitUntil { self.controller.scope == .resolving }
        layOut()
        XCTAssertTrue(visibleTexts(in: controller.view).contains("讀取中…"))
        XCTAssertEqual(toolbarTexts(), ["我的單", "讀取中…"])
        XCTAssertNil(controller.selectedItem)
        XCTAssertTrue(actionButtons().allSatisfy { !$0.isEnabled })

        await waitUntil { !self.controller.isScopePending }
        layOut()
        XCTAssertEqual(controller.scope, .project(.gitLab, path: "group/api-v2"))
        XCTAssertEqual(controller.selectedItem?.id, 11)
        XCTAssertTrue(actionButtons().allSatisfy(\.isEnabled), "結果回來後恢復")
    }

    func testFirstOpenDefaultsToAllAndRequestsProjectIssues() async {
        defaults.removeObject(forKey: IssueListFilter.defaultsKey)
        transport.set("issues", .respond("[]"))
        transport.set("project-issues/group/web", .respond("[]"))
        await makeController()
        await waitUntil { !self.board.isLoading && !self.board.isProjectLoading }
        XCTAssertTrue(descendants(of: NSSegmentedControl.self, in: controller.view).contains { control in
            return control.selectedSegment == 0
                && (0..<control.segmentCount).map { control.label(forSegment: $0) } == ["全部", "指派給我", "與我有關"]
        })
        XCTAssertEqual(transport.requestCount("project-issues/group/web"), 2, "應另外抓取專案清單")
    }

    func testOpenRefreshesOnlyCurrentSource() async throws {
        gitHubIssues([GitHubJSON.issue(id: 101, number: 1)])
        serveTwoTasksAndAnIssue()
        await makeController(location: Self.demoLocation)
        await waitUntil { !self.gitHubBoard.isLoading && self.gitHubBoard.state != .idle }
        let gitHubRequests = gitHubTransport.requestCount("issues")
        XCTAssertGreaterThan(gitHubRequests, 0)
        XCTAssertEqual(transport.requestCount("issues"), 0, "GitLab 不抓")

        controller.close()
        controller.open()
        await waitUntil { self.gitHubTransport.requestCount("issues") > gitHubRequests }
        await waitUntil { !self.gitHubBoard.isLoading }
        XCTAssertEqual(transport.requestCount("issues"), 0, "重新打開也只抓目前來源")
    }

    func testCloseCancelsBothBoards() async throws {
        transport.set("issues", .hold)
        gitHubTransport.set("issues", .hold)
        await makeController()
        gitHubBoard.refresh()
        XCTAssertTrue(board.isLoading)
        XCTAssertTrue(gitHubBoard.isLoading)

        controller.close()

        XCTAssertFalse(board.isLoading)
        XCTAssertFalse(gitHubBoard.isLoading)
        transport.release("issues", json: "[]")
        gitHubTransport.release("issues", json: "[]")
    }

    func testGitHubUnreachableHasNoPrivacyButton() async throws {
        gitHubTransport.set("issues", .fail(URLError(.cannotConnectToHost)))
        await makeController(location: Self.demoLocation)
        await waitUntil { self.isFailed(self.gitHubBoard) }
        layOut()
        let texts = visibleTexts(in: controller.view)
        XCTAssertTrue(texts.contains("連不上 GitHub（api.github.com）。"))
        XCTAssertFalse(texts.contains("› 區域網路"))
        XCTAssertNil(findButton("打開隱私權與安全性設定", in: controller.view))
        XCTAssertEqual(toolbarSourceIcon(), "GitHub")
        XCTAssertFalse(toolbarTexts().contains("GITHUB"))
    }

    func testGhNotLoggedInShowsCommand() async throws {
        makeGitHubBoard(tokenReader: FailingTokenReader(error: .ghNotLoggedIn))
        await makeController(location: Self.demoLocation)
        await waitUntil { self.isFailed(self.gitHubBoard) }
        layOut()
        let texts = visibleTexts(in: controller.view)
        XCTAssertTrue(texts.contains("gh 尚未登入。請在終端機執行："))
        let command = try XCTUnwrap(descendants(of: NSTextField.self, in: controller.view)
            .first { $0.stringValue == "gh auth login" && !$0.isHiddenOrHasHiddenAncestor }, "指令列可見")
        XCTAssertEqual(command.font, Typography.data)
        XCTAssertNil(findButton("打開隱私權與安全性設定", in: controller.view))
    }

    func testGitLabUploadLinksUseProjectIDRoute() async throws {
        serve([issueJSON(id: 1, description: "[a.md](/uploads/abc/a.md)")])
        await makeController()
        await waitUntil { self.board.selectedItem != nil }
        layOut()
        let textView = try XCTUnwrap(descendants(of: NSTextView.self, in: controller.detailView).first { $0.string == "a.md" })
        let link = textView.textStorage?.attribute(.link, at: 0, effectiveRange: nil) as? URL
        XCTAssertEqual(link, URL(string: "http://gitlab.internal/-/project/42/uploads/abc/a.md"), "照 GitLab 自己的附件網址")
    }

    func testGitHubMarkdownUsesGitHubBase() async throws {
        gitHubIssues([GitHubJSON.issue(id: 101, number: 1, body: "[x](/octo/demo/blob/main/a.md)")])
        await makeController(location: Self.demoLocation)
        await waitUntil { self.gitHubBoard.selectedItem != nil }
        layOut()
        let textView = try XCTUnwrap(descendants(of: NSTextView.self, in: controller.detailView).first { $0.string == "x" })
        let link = textView.textStorage?.attribute(.link, at: 0, effectiveRange: nil) as? URL
        XCTAssertEqual(link, URL(string: "https://github.com/octo/demo/blob/main/a.md"))
    }

    // MARK: 已關閉收合與搜尋

    private static let legacyClosedCollapsedKey = "SplexIssueClosedCollapsed"
    private static let closedCollapsedByKindKey = "SplexIssueClosedCollapsedByKind"

    /// 用舊的全域值把所有段展開（遷移規則：沒有該段紀錄時用舊值）。
    private func expandClosedGroup() {
        defaults.set(false, forKey: Self.legacyClosedCollapsedKey)
    }

    private func storedClosedCollapsed() -> [String: Bool]? {
        defaults.dictionary(forKey: Self.closedCollapsedByKindKey) as? [String: Bool]
    }

    /// TASK：開著 #1「登入頁」、#2「報表匯出」，已關閉 #3「舊的登入錯誤」、#4「舊的報表」；
    /// ISSUE：開著 #5「部署腳本」，已關閉 #68「API 逾時」（標籤 Backend）。
    private func serveOpenAndClosed(updatedOffset: TimeInterval = 0) {
        let now = Date()
        let closedAt = now.addingTimeInterval(-86_400)
        let updated = { (seconds: TimeInterval) in now.addingTimeInterval(seconds + updatedOffset) }
        serve([
            issueJSON(id: 1, ref: "web#1", title: "登入頁", updated: updated(-60)),
            issueJSON(id: 2, ref: "web#2", title: "報表匯出", updated: updated(-120)),
            issueJSON(id: 3, ref: "web#3", title: "舊的登入錯誤", updated: updated(-30), closedAt: closedAt),
            issueJSON(id: 4, ref: "web#4", title: "舊的報表", updated: updated(-40), closedAt: closedAt),
            issueJSON(id: 5, ref: "web#5", kind: "issue", title: "部署腳本", updated: updated(-180)),
            issueJSON(id: 68, ref: "web#68", kind: "issue", title: "API 逾時", updated: updated(-50),
                      labels: ["Backend"], closedAt: closedAt),
        ])
    }

    /// 「已關閉 N」子標題所在的列。
    private func closedHeaderRows() -> [Int] {
        (0..<controller.listView.table.numberOfRows).filter { texts(ofRow: $0).first?.stringValue == "已關閉" }
    }

    private func search(_ text: String) {
        let field = controller.listView.searchField
        field.stringValue = text
        XCTAssertTrue(field.sendAction(field.action, to: field.target), "搜尋框的動作已接上")
        layOut()
    }

    private func searchFieldCommand(_ selector: Selector) -> Bool {
        let field = controller.listView.searchField
        return controller.listView.control(field, textView: NSTextView(), doCommandBy: selector)
    }

    func testClosedGroupCollapsedByDefault() async throws {
        serveOpenAndClosed()
        await makeController()
        await refreshAndWait()

        let table = controller.listView.table
        XCTAssertTrue(controller.isClosedCollapsed(for: .task), "沒有存過時預設收合")
        XCTAssertTrue(controller.isClosedCollapsed(for: .issue))
        XCTAssertEqual(table.numberOfRows, 7, "TASK＋2 張＋已關閉、ISSUE＋1 張＋已關閉")
        XCTAssertEqual(closedHeaderRows(), [3, 6])
        XCTAssertEqual(texts(ofRow: 3).map(\.stringValue), ["已關閉", "2"])
        XCTAssertEqual(texts(ofRow: 6).map(\.stringValue), ["已關閉", "1"])
        XCTAssertEqual(texts(ofRow: 3).last?.font, Typography.data, "張數用 Data 字型")
        XCTAssertNil(controller.listView.row(ofItemID: 3), "收合時已關閉的單不在列表裡")
        XCTAssertNil(controller.listView.row(ofItemID: 68))
        XCTAssertEqual(texts(ofRow: 0).map(\.stringValue), ["TASK", "2"], "段標題仍只算開著的")

        let delegate = try XCTUnwrap(table.delegate)
        XCTAssertEqual(delegate.tableView?(table, shouldSelectRow: 3), false, "子標題不能選")
        XCTAssertEqual(delegate.tableView?(table, isGroupRow: 3), false, "子標題不是段標題")
        XCTAssertEqual(table.rect(ofRow: 3).height, 26, accuracy: 0.5)
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: 3, makeIfNecessary: true))
        let chevron = try XCTUnwrap(descendants(of: NSImageView.self, in: cell).first, "左側有 chevron")
        XCTAssertEqual(chevron.contentTintColor, .secondaryLabelColor)
        XCTAssertEqual(chevron.image?.accessibilityDescription, "已收合")
        XCTAssertTrue((cell.accessibilityLabel() ?? "").contains("已關閉 2 張"))
    }

    func testClickingClosedHeaderExpands() async throws {
        serveOpenAndClosed()
        await makeController()
        await refreshAndWait()

        controller.listView.handleClick(onRow: 3)
        layOut()

        let table = controller.listView.table
        XCTAssertFalse(controller.isClosedCollapsed(for: .task))
        XCTAssertTrue(controller.isClosedCollapsed(for: .issue), "只展開被點的那一段")
        XCTAssertEqual(storedClosedCollapsed(), ["Task": false], "展開狀態依類型存進 UserDefaults")
        XCTAssertEqual(table.numberOfRows, 9)
        XCTAssertEqual(try itemRow(3), 4, "已關閉的單接在子標題下面")
        XCTAssertNil(controller.listView.row(ofItemID: 68))
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: 3, makeIfNecessary: true))
        XCTAssertEqual(descendants(of: NSImageView.self, in: cell).first?.image?.accessibilityDescription, "已展開")

        controller.listView.handleClick(onRow: 3)
        layOut()
        XCTAssertTrue(controller.isClosedCollapsed(for: .task))
        XCTAssertEqual(storedClosedCollapsed(), ["Task": true])
        XCTAssertEqual(table.numberOfRows, 7)
    }

    func testCollapsingTaskClosedKeepsIssueClosedExpanded() async throws {
        serveOpenAndClosed()
        await makeController()
        await refreshAndWait()
        controller.listView.handleClick(onRow: 3)
        layOut()
        controller.listView.handleClick(onRow: try XCTUnwrap(closedHeaderRows().last))
        layOut()
        XCTAssertEqual(controller.listView.table.numberOfRows, 10, "前提：兩段都展開")
        XCTAssertEqual(storedClosedCollapsed(), ["Task": false, "Issue": false])

        controller.listView.handleClick(onRow: 3)
        layOut()

        XCTAssertTrue(controller.isClosedCollapsed(for: .task))
        XCTAssertFalse(controller.isClosedCollapsed(for: .issue), "收合 TASK 不影響 ISSUE")
        XCTAssertEqual(storedClosedCollapsed(), ["Task": true, "Issue": false], "各自狀態持久化")
        XCTAssertNil(controller.listView.row(ofItemID: 3))
        XCTAssertNotNil(controller.listView.row(ofItemID: 68))
    }

    func testLegacyCollapsedValueSeedsEachSection() async throws {
        expandClosedGroup()
        serveOpenAndClosed()
        await makeController()
        await refreshAndWait()
        XCTAssertFalse(controller.isClosedCollapsed(for: .task))
        XCTAssertFalse(controller.isClosedCollapsed(for: .issue))
        XCTAssertEqual(controller.listView.table.numberOfRows, 11 - 1, "兩段都依舊值展開")

        controller.listView.handleClick(onRow: 3)
        layOut()
        XCTAssertTrue(controller.isClosedCollapsed(for: .task), "有紀錄的段用自己的值")
        XCTAssertFalse(controller.isClosedCollapsed(for: .issue), "沒紀錄的段仍用舊值")
        XCTAssertEqual(defaults.object(forKey: Self.legacyClosedCollapsedKey) as? Bool, false, "不刪舊 key")
    }

    /// 選單「顯示已關閉的單」走的就是 toggleAllClosedCollapsed／areAllClosedExpanded（勾選條件）。
    func testMenuTogglesAllSections() async throws {
        serveOpenAndClosed()
        await makeController()
        await refreshAndWait()
        XCTAssertFalse(controller.areAllClosedExpanded, "全部收合：不打勾")
        controller.listView.handleClick(onRow: 3)
        layOut()
        XCTAssertFalse(controller.areAllClosedExpanded, "只有一段展開：不打勾")

        controller.toggleAllClosedCollapsed()
        layOut()
        XCTAssertTrue(controller.areAllClosedExpanded, "有一段收合時按選單：全部展開")
        XCTAssertEqual(controller.listView.table.numberOfRows, 10)
        XCTAssertEqual(storedClosedCollapsed(), ["Task": false, "Issue": false])

        controller.toggleAllClosedCollapsed()
        layOut()
        XCTAssertFalse(controller.areAllClosedExpanded)
        XCTAssertEqual(controller.listView.table.numberOfRows, 7, "全部展開時按選單：全部收合")
        XCTAssertEqual(storedClosedCollapsed(), ["Task": true, "Issue": true])
    }

    func testCollapsingOneSectionMovesSelectionOnlyFromThatSection() async throws {
        expandClosedGroup()
        serveOpenAndClosed()
        await makeController()
        await refreshAndWait()
        board.select(68, byUser: true)
        XCTAssertEqual(board.selectedID, 68)

        controller.listView.handleClick(onRow: try XCTUnwrap(closedHeaderRows().first))
        layOut()
        XCTAssertEqual(board.selectedID, 68, "收合 TASK 不動 ISSUE 已關閉單的選取")

        controller.listView.handleClick(onRow: try XCTUnwrap(closedHeaderRows().last))
        layOut()
        XCTAssertEqual(board.selectedID, 1, "收合自己那一段才改選第一張開著的單")
    }

    func testCollapsingMovesSelectionToOpen() async throws {
        expandClosedGroup()
        serveOpenAndClosed()
        await makeController()
        await refreshAndWait()
        serveOpenAndClosed(updatedOffset: 30)
        await refreshAndWait()
        board.select(3, byUser: true)
        XCTAssertEqual(board.selectedID, 3, "前提：選了已關閉的單")
        let first = try XCTUnwrap(board.state.snapshotItems.first { $0.id == 1 })
        XCTAssertTrue(board.isFresh(first), "前提：第一張開著的單有新動態")

        controller.listView.handleClick(onRow: try XCTUnwrap(closedHeaderRows().first))
        layOut()

        XCTAssertEqual(board.selectedID, 1, "改選第一張開著的單")
        XCTAssertEqual(controller.listView.table.selectedRow, try itemRow(1))
        XCTAssertTrue(board.isFresh(first), "自動改選不算已讀")
    }

    func testArrowKeysSkipClosedHeader() async throws {
        serveOpenAndClosed()
        await makeController()
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 1)

        try pressDown()
        XCTAssertEqual(board.selectedID, 2)
        try pressDown()
        XCTAssertEqual(board.selectedID, 5, "收合時跳過「已關閉」子標題與下一段的段標題")
        try pressUp()
        XCTAssertEqual(board.selectedID, 2)

        controller.listView.handleClick(onRow: 3)
        layOut()
        try pressDown()
        XCTAssertEqual(board.selectedID, 3, "展開時跳過子標題，選到第一張已關閉的單")
        XCTAssertEqual(controller.listView.table.selectedRow, try itemRow(3))
        try pressUp()
        XCTAssertEqual(board.selectedID, 2)
    }

    func testSearchFiltersAndExpandsClosed() async throws {
        serveOpenAndClosed()
        await makeController()
        await refreshAndWait()
        let field = controller.listView.searchField
        XCTAssertEqual(field.placeholderString, "搜尋標題、編號或標籤")
        XCTAssertGreaterThan(frameInWindow(field).minY, frameInWindow(controller.listView.scrollView).maxY - 1,
                             "搜尋框在段標題之上")
        XCTAssertTrue(controller.isClosedCollapsed(for: .task), "前提：收合")

        search("登入")
        let table = controller.listView.table
        XCTAssertEqual(table.numberOfRows, 4, "TASK＋#1＋已關閉＋#3")
        XCTAssertEqual(texts(ofRow: 0).map(\.stringValue), ["TASK", "1"], "段標題張數是篩選後的數字")
        XCTAssertEqual(texts(ofRow: 2).map(\.stringValue), ["已關閉", "1"])
        XCTAssertEqual(try itemRow(3), 3, "收合狀態下搜尋到的已關閉單也看得到")
        XCTAssertTrue(controller.isClosedCollapsed(for: .task), "搜尋不改存的狀態")
        XCTAssertNil(storedClosedCollapsed())
        XCTAssertEqual(board.selectedID, 1, "原選取還在就保留")

        search("#68")
        XCTAssertEqual(table.numberOfRows, 3, "ISSUE＋已關閉＋#68")
        XCTAssertEqual(texts(ofRow: 0).map(\.stringValue), ["ISSUE", "0"])
        XCTAssertEqual(board.selectedID, 68, "原選取被篩掉、沒有開著的單時選第一張已關閉")
        search("68")
        XCTAssertEqual(controller.listView.row(ofItemID: 68), 2, "不帶 # 的數字也找得到")
        search("backend")
        XCTAssertEqual(controller.listView.row(ofItemID: 68), 2, "標籤不分大小寫")
        search("舊的 報表")
        XCTAssertNotNil(controller.listView.row(ofItemID: 4))
        XCTAssertNil(controller.listView.row(ofItemID: 3), "多個關鍵字要全部符合")
        search("部署")
        XCTAssertEqual(board.selectedID, 5, "改選篩選後第一張開著的單")

        search("")
        XCTAssertEqual(table.numberOfRows, 7, "清空後恢復收合")
        XCTAssertNil(controller.listView.row(ofItemID: 3))
    }

    /// 搜尋中子標題被強制展開，點它看不出效果，所以不改存的收合狀態。
    func testClosedHeaderClickIgnoredWhileSearching() async throws {
        serveOpenAndClosed()
        await makeController()
        await refreshAndWait()
        search("登入")
        let header = try XCTUnwrap(closedHeaderRows().first)

        controller.listView.handleClick(onRow: header)
        controller.toggleClosedCollapsed(for: .task)
        controller.toggleAllClosedCollapsed()
        layOut()

        XCTAssertTrue(controller.isClosedCollapsed(for: .task), "搜尋中不翻轉存的狀態")
        XCTAssertNil(storedClosedCollapsed(), "沒有寫進 UserDefaults")
        XCTAssertTrue(controller.isSearching)
        search("")
        XCTAssertEqual(controller.listView.table.numberOfRows, 7, "清空後仍是收合")
    }

    func testSearchNoResultsMessage() async throws {
        serveOpenAndClosed()
        await makeController()
        await refreshAndWait()

        search("不存在")

        XCTAssertEqual(controller.listView.table.numberOfRows, 0)
        XCTAssertTrue(visibleTexts(in: controller.listView).contains("沒有符合「不存在」的單。"))
        XCTAssertFalse(controller.listView.searchField.isHiddenOrHasHiddenAncestor, "搜尋框還在")
        XCTAssertNil(board.selectedID)
        XCTAssertTrue(visibleTexts(in: controller.detailView).isEmpty, "詳細內容保留空白")

        search("登入")
        XCTAssertFalse(visibleTexts(in: controller.listView).contains { $0.hasPrefix("沒有符合") })
        XCTAssertEqual(board.selectedID, 1)
    }

    func testSearchClearsOnScopeChange() async throws {
        serveOpenAndClosed()
        await makeController()
        await refreshAndWait()
        search("登入")

        await show(Self.apiLocation)

        XCTAssertEqual(controller.listView.searchField.stringValue, "", "換範圍時清空搜尋文字")
    }

    func testEscapeClearsSearchFirst() async throws {
        serveOpenAndClosed()
        await makeController()
        await refreshAndWait()
        search("登入")

        XCTAssertTrue(searchFieldCommand(#selector(NSResponder.cancelOperation(_:))))
        layOut()
        XCTAssertEqual(controller.listView.searchField.stringValue, "", "有文字先清空")
        XCTAssertEqual(controller.listView.table.numberOfRows, 7, "清單跟著恢復")
        XCTAssertEqual(closeCount, 0)

        XCTAssertTrue(searchFieldCommand(#selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(closeCount, 1, "沒文字才關閉清單")
    }

    func testDownArrowInSearchFieldFocusesList() async throws {
        serveOpenAndClosed()
        await makeController()
        await refreshAndWait()
        controller.focusSearchField()
        XCTAssertNotNil(controller.listView.searchField.currentEditor(), "⌘F 的動作：焦點在搜尋框")

        XCTAssertTrue(searchFieldCommand(#selector(NSResponder.moveDown(_:))))
        XCTAssertTrue(window.firstResponder === controller.listView.table)
    }

    // MARK: 討論串、回覆與草稿

    private let base = URL(string: "http://gitlab.internal")!

    /// 單獨的詳細內容放進離屏視窗，才量得到位置、也能設焦點。
    private func hostDetail(width: CGFloat = 600) -> GitLabDetailView {
        let detail = GitLabDetailView(openURL: { [unowned self] in opened.append($0) })
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900),
                          styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = detail
        return detail
    }

    private func note(_ id: Int, _ author: GitLabUser, _ body: String, minutesAgo: Double, now: Date) -> GitLabNote {
        GitLabNote(id: id, author: author, body: body, createdAt: now.addingTimeInterval(-minutesAgo * 60), isSystem: false)
    }

    private func label(_ text: String, in root: NSView?, line: UInt = #line) throws -> NSTextField {
        try XCTUnwrap(descendants(of: NSTextField.self, in: root).first { $0.stringValue == text },
                      "找不到「\(text)」", line: line)
    }

    private func shownComposers(in root: NSView?) -> [IssueComposerView] {
        descendants(of: IssueComposerView.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }
    }

    /// 回覆框有「取消」，新增留言框沒有。
    private func replyComposers(in root: NSView?) -> [IssueComposerView] {
        shownComposers(in: root).filter { $0.cancelButton != nil }
    }

    private func newCommentComposer(in root: NSView?, line: UInt = #line) throws -> IssueComposerView {
        let found = shownComposers(in: root).filter { $0.cancelButton == nil }
        XCTAssertEqual(found.count, 1, "新增留言框只有一個", line: line)
        return try XCTUnwrap(found.first, line: line)
    }

    private func card(containing text: String, in root: NSView?, line: UInt = #line) throws -> InspectorGroupView {
        try XCTUnwrap(descendants(of: InspectorGroupView.self, in: root).first { card in
            descendants(of: NSTextView.self, in: card).contains { $0.string == text }
        }, "找不到內容是「\(text)」的卡片", line: line)
    }

    private func replyButton(in card: NSView, line: UInt = #line) throws -> GitLabTextButton {
        try XCTUnwrap(replyButtons(in: card).first, "卡片沒有「回覆」", line: line)
    }

    private func replyButtons(in root: NSView?) -> [GitLabTextButton] {
        descendants(of: GitLabTextButton.self, in: root).filter { $0.title == "回覆" && !$0.isHiddenOrHasHiddenAncestor }
    }

    /// 模擬使用者打字（會觸發 `onTextChange`，和程式設定 `text` 不同）。
    private func typeText(_ text: String, into composer: IssueComposerView) {
        window.makeFirstResponder(composer.textView)
        composer.textView.insertText(text, replacementRange: composer.textView.selectedRange())
    }

    private func discussions(_ threads: [(id: String, bodies: [String])]) -> String {
        var noteID = 0
        let objects = threads.map { thread in
            GitLabJSON.thread(id: thread.id, notes: thread.bodies.map { body in
                noteID += 1
                return GitLabJSON.note(id: noteID, body: body)
            })
        }
        return "[" + objects.joined(separator: ",") + "]"
    }

    private func loadedThreadIDs(_ itemID: Int, on board: GitLabBoard? = nil) -> [String?]? {
        guard case .loaded(let notes) = (board ?? self.board).notesState(for: itemID) else { return nil }
        return notes.threads.map(\.id)
    }

    /// 一張單（id 1），留言是指定的討論串；打開清單並等留言讀完。
    private func showItemWithThreads(_ threads: [(id: String, bodies: [String])]) async {
        serve([issueJSON(id: 1, ref: "web#1", title: "第一張")])
        transport.set("discussions/1", .respond(discussions(threads)))
        await makeController()
        await refreshAndWait()
        await waitUntil { self.loadedThreadIDs(1) == threads.map(\.id) }
        layOut()
    }

    /// 重新整理清單（背景更新也是這條路）：留言快取被丟掉、重新讀取。
    private func refreshAndWaitForThreads(_ ids: [String]) async {
        await refreshAndWait()
        await waitUntil { self.loadedThreadIDs(1) == ids }
        layOut()
    }

    func testGitLabThreadCardShowsRepliesIndented() throws {
        let detail = hostDetail()
        let now = Date()
        let thread = IssueThread(id: "d1", notes: [
            note(1, GitLabTestFixtures.alice, "開頭", minutesAgo: 10, now: now),
            note(2, GitLabTestFixtures.bob, "回覆一", minutesAgo: 5, now: now),
            note(3, GitLabTestFixtures.alice, "回覆二", minutesAgo: 2, now: now),
        ], hiddenReplyCount: 0)
        detail.show(item: GitLabTestFixtures.item(), me: nil,
                    notes: .loaded(GitLabNotes(threads: [thread], hasMore: false)), baseURL: base, now: now)
        detail.layoutSubtreeIfNeeded()

        let cards = descendants(of: InspectorGroupView.self, in: detail)
        XCTAssertEqual(cards.count, 1, "一個討論串一張卡片")
        let card = try XCTUnwrap(cards.first)
        let opening = frameInWindow(try label("小明 · 10 分鐘前", in: card))
        let first = frameInWindow(try label("小華 · 5 分鐘前", in: card))
        let second = frameInWindow(try label("小明 · 2 分鐘前", in: card))
        XCTAssertEqual(first.minX - opening.minX, 12, accuracy: 0.5, "回覆內縮 12pt")
        XCTAssertEqual(second.minX, first.minX, accuracy: 0.5)
        XCTAssertGreaterThan(opening.minY, first.maxY, "開頭在上")
        XCTAssertGreaterThan(first.minY, second.maxY, "回覆由舊到新")
        let separators = descendants(of: NSBox.self, in: card).filter { $0.boxType == .separator }
        XCTAssertTrue(separators.contains { separator in
            let y = frameInWindow(separator).midY
            return y < first.minY && y > second.maxY
        }, "回覆之間有分隔線")
        XCTAssertEqual(replyButtons(in: card).count, 1, "卡片有「回覆」")
    }

    func testHiddenRepliesLineOpensBrowser() throws {
        let detail = hostDetail()
        let now = Date()
        let item = GitLabTestFixtures.item()
        let thread = IssueThread(id: "d1", notes: [
            note(1, GitLabTestFixtures.alice, "開頭", minutesAgo: 10, now: now),
            note(2, GitLabTestFixtures.bob, "最新的回覆", minutesAgo: 1, now: now),
        ], hiddenReplyCount: 3)
        detail.show(item: item, me: nil, notes: .loaded(GitLabNotes(threads: [thread], hasMore: false)), baseURL: base, now: now)

        try button("還有 3 則較早的回覆", in: detail).performClick(nil)
        XCTAssertEqual(opened, [URL(string: item.webURL)!])
    }

    func testGitHubCardsHaveNoReplyButton() throws {
        let detail = hostDetail()
        let now = Date()
        let notes = [note(1, GitLabTestFixtures.alice, "甲", minutesAgo: 3, now: now),
                     note(2, GitLabTestFixtures.bob, "乙", minutesAgo: 2, now: now)]
        detail.show(item: GitLabTestFixtures.item(source: .gitHub), me: nil,
                    notes: .loaded(GitLabNotes(notes: notes, hasMore: false)), baseURL: URL(string: "https://github.com")!, now: now)

        XCTAssertEqual(descendants(of: InspectorGroupView.self, in: detail).count, 2, "一則一張卡片")
        XCTAssertTrue(replyButtons(in: detail).isEmpty)
        _ = try newCommentComposer(in: detail)
    }

    func testHeaderCountsThreadsAndReplyBoxIsLabelled() throws {
        let detail = hostDetail()
        let now = Date()
        let alice = GitLabTestFixtures.alice, bob = GitLabTestFixtures.bob
        let threads = [
            IssueThread(id: "d1", notes: [note(1, alice, "甲", minutesAgo: 9, now: now), note(2, bob, "乙", minutesAgo: 8, now: now),
                                          note(3, alice, "丙", minutesAgo: 7, now: now)], hiddenReplyCount: 0),
            IssueThread(id: "d2", notes: [note(4, bob, "丁", minutesAgo: 6, now: now), note(5, alice, "戊", minutesAgo: 5, now: now)],
                        hiddenReplyCount: 0),
            IssueThread(id: "d3", notes: [note(6, bob, "己", minutesAgo: 4, now: now), note(7, alice, "庚", minutesAgo: 3, now: now)],
                        hiddenReplyCount: 0),
        ]
        detail.show(item: GitLabTestFixtures.item(), me: nil,
                    notes: .loaded(GitLabNotes(threads: threads, hasMore: false)), baseURL: base, now: now)
        let texts = visibleTexts(in: detail)
        XCTAssertTrue(texts.contains("3"), "右側是討論串數")
        XCTAssertFalse(texts.contains("7"), "不是留言則數")

        XCTAssertTrue(replyComposers(in: detail).isEmpty, "預設沒有展開")
        detail.applyReplies(IssueReplyContext(expandedThreadID: "d1", drafts: [:], states: [:], canPost: true))
        let reply = try XCTUnwrap(replyComposers(in: detail).first)
        XCTAssertTrue(reply.isDescendant(of: try card(containing: "甲", in: detail)))
        XCTAssertEqual(reply.textView.accessibilityLabel(), "回覆 小明 開頭的討論串")
        XCTAssertTrue(replyButtons(in: try card(containing: "甲", in: detail)).isEmpty, "回覆框取代「回覆」按鈕")
    }

    func testOnlyOneReplyBoxExpanded() async throws {
        await showItemWithThreads([("dA", ["甲串"]), ("dB", ["乙串"])])
        let detail = controller.detailView

        try replyButton(in: card(containing: "甲串", in: detail)).performClick(nil)
        layOut()
        let reply = try XCTUnwrap(replyComposers(in: detail).first)
        XCTAssertTrue(window.firstResponder === reply.textView, "按下「回覆」後焦點進到輸入框")
        typeText("甲的草稿", into: reply)

        try replyButton(in: card(containing: "乙串", in: detail)).performClick(nil)
        layOut()
        let shown = replyComposers(in: detail)
        XCTAssertEqual(shown.count, 1, "同一時間只展開一個")
        XCTAssertTrue(try XCTUnwrap(shown.first).isDescendant(of: try card(containing: "乙串", in: detail)))
        XCTAssertEqual(shown.first?.text, "")
        XCTAssertEqual(replyButtons(in: try card(containing: "甲串", in: detail)).count, 1, "前一個收起、換回按鈕")

        try replyButton(in: card(containing: "甲串", in: detail)).performClick(nil)
        layOut()
        XCTAssertEqual(replyComposers(in: detail).first?.text, "甲的草稿", "收起時草稿保留")
    }

    func testNewCommentBoxAtBottomForBothSources() async throws {
        serve([issueJSON(id: 1, ref: "web#1", title: "第一張")])
        transport.set("discussions/1", .hold)
        await makeController()
        await refreshAndWait()
        await waitUntil { self.transport.heldCount("discussions/1") >= 1 }
        layOut()
        let loading = try newCommentComposer(in: controller.detailView)
        XCTAssertTrue((loading.superview as? NSStackView)?.arrangedSubviews.last === loading, "固定在留言區最下面")
        XCTAssertTrue(loading.textView.isEditable, "讀取中可以打字")
        typeText("先寫著", into: loading)
        XCTAssertFalse(loading.sendButton.isEnabled, "讀取中不能送出")

        transport.release("discussions/1", json: discussions([("d1", ["甲串"])]))
        await waitUntil { self.loadedThreadIDs(1) == ["d1"] }
        layOut()
        let gitLabComposer = try newCommentComposer(in: controller.detailView)
        XCTAssertTrue(gitLabComposer === loading, "同一個輸入框")
        XCTAssertTrue((gitLabComposer.superview as? NSStackView)?.arrangedSubviews.last === gitLabComposer)
        XCTAssertLessThan(frameInWindow(gitLabComposer).maxY,
                          frameInWindow(try card(containing: "甲串", in: controller.detailView)).minY, "在卡片下面")
        XCTAssertTrue(gitLabComposer.sendButton.isEnabled, "讀完就能送出")

        gitHubIssues([GitHubJSON.issue(id: 101, number: 12)])
        gitHubTransport.set("/repos/octo/demo/issues/12/comments", .respond(GitHubJSON.list([GitHubJSON.comment(id: 1)])))
        await show(Self.demoLocation)
        await waitUntil { self.loadedThreadIDs(101, on: self.gitHubBoard) != nil }
        layOut()
        let gitHubComposer = try newCommentComposer(in: controller.detailView)
        XCTAssertTrue((gitHubComposer.superview as? NSStackView)?.arrangedSubviews.last === gitHubComposer)
        XCTAssertLessThan(frameInWindow(gitHubComposer).maxY,
                          frameInWindow(try card(containing: "留言1", in: controller.detailView)).minY)
        XCTAssertTrue(replyButtons(in: controller.detailView).isEmpty, "GitHub 沒有「回覆」")
    }

    func testDraftsAreKeptPerSourceItemAndTarget() async throws {
        serve([issueJSON(id: 5, ref: "web#5", title: "GitLab 的單")])
        transport.set("discussions/5", .respond("[]"))
        gitHubIssues([GitHubJSON.issue(id: 5, number: 5)])
        gitHubTransport.set("/repos/octo/demo/issues/5/comments", .respond("[]"))
        await makeController()
        await refreshAndWait()
        typeText("GitLab 的草稿", into: try newCommentComposer(in: controller.detailView))

        await show(Self.demoLocation)
        await waitUntil { self.gitHubBoard.selectedItem?.id == 5 }
        layOut()
        let gitHubComposer = try newCommentComposer(in: controller.detailView)
        XCTAssertEqual(gitHubComposer.text, "", "GitLab 的草稿不會跑到 GitHub 同號的單")
        typeText("GitHub 的草稿", into: gitHubComposer)

        await show(Self.webLocation)
        await waitUntil { self.board.selectedItem?.id == 5 }
        layOut()
        XCTAssertEqual(try newCommentComposer(in: controller.detailView).text, "GitLab 的草稿")

        await show(Self.demoLocation)
        await waitUntil { self.gitHubBoard.selectedItem?.id == 5 }
        layOut()
        XCTAssertEqual(try newCommentComposer(in: controller.detailView).text, "GitHub 的草稿")
    }

    func testExpandedThreadThatDisappearsCollapses() async throws {
        await showItemWithThreads([("dA", ["甲串"])])
        let detail = controller.detailView
        try replyButton(in: card(containing: "甲串", in: detail)).performClick(nil)
        typeText("甲的草稿", into: try XCTUnwrap(replyComposers(in: detail).first))

        transport.set("discussions/1", .respond(discussions([("dB", ["乙串"])])))
        await refreshAndWaitForThreads(["dB"])
        XCTAssertTrue(replyComposers(in: detail).isEmpty, "討論串不見了就收起")

        transport.set("discussions/1", .respond(discussions([("dA", ["甲串"]), ("dB", ["乙串"])])))
        await refreshAndWaitForThreads(["dA", "dB"])
        XCTAssertTrue(replyComposers(in: detail).isEmpty, "回來時不會自己展開")
        try replyButton(in: card(containing: "甲串", in: detail)).performClick(nil)
        XCTAssertEqual(replyComposers(in: detail).first?.text, "甲的草稿", "草稿還在控制器裡")
    }

    func testSuccessClearsDraft() async throws {
        await showItemWithThreads([("dA", ["甲串"])])
        let detail = controller.detailView
        transport.set("discussions/1/dA/notes", .status(201))
        transport.set("notes/1", .status(201))

        try replyButton(in: card(containing: "甲串", in: detail)).performClick(nil)
        let reply = try XCTUnwrap(replyComposers(in: detail).first)
        typeText("收到", into: reply)
        reply.sendButton.performClick(nil)
        await waitUntil { self.replyComposers(in: detail).isEmpty }
        XCTAssertEqual(transport.postCount("discussions/1/dA/notes"), 1)
        await waitUntil { self.loadedThreadIDs(1) == ["dA"] }
        layOut()
        try replyButton(in: card(containing: "甲串", in: detail)).performClick(nil)
        XCTAssertEqual(replyComposers(in: detail).first?.text, "", "成功後草稿清空")

        let composer = try newCommentComposer(in: detail)
        typeText("新留言", into: composer)
        composer.sendButton.performClick(nil)
        await waitUntil { self.transport.postCount("notes/1") == 1 && composer.text.isEmpty }
        XCTAssertEqual(composer.text, "")
    }

    func testEscapeIgnoredWhileSending() async throws {
        await showItemWithThreads([("dA", ["甲串"])])
        let detail = controller.detailView
        transport.set("discussions/1/dA/notes", .hold)
        try replyButton(in: card(containing: "甲串", in: detail)).performClick(nil)
        let reply = try XCTUnwrap(replyComposers(in: detail).first)
        typeText("收到", into: reply)
        reply.sendButton.performClick(nil)
        await waitUntil { self.transport.heldCount("discussions/1/dA/notes") == 1 }
        reply.textView.cancelOperation(nil)
        XCTAssertEqual(replyComposers(in: detail).count, 1, "送出中按 Esc 不收起")
        transport.release("discussions/1/dA/notes", json: "{}")
        await waitUntil { reply.textView.isEditable }
    }

    func testNewCommentEscapeReturnsFocusToList() async throws {
        await showItemWithThreads([("dA", ["甲串"])])
        XCTAssertTrue(controller.canAddComment)
        controller.focusNewComment()
        let composer = try newCommentComposer(in: controller.detailView)
        XCTAssertTrue(window.firstResponder === composer.textView, "選單的「新增留言…」把焦點放進輸入框")
        typeText("還沒寫完", into: composer)

        composer.textView.cancelOperation(nil)
        XCTAssertTrue(window.firstResponder === controller.listView.table, "Esc 讓焦點回到清單")
        XCTAssertEqual(composer.text, "還沒寫完")
        XCTAssertEqual(closeCount, 0)
        controller.listView.table.keyDown(with: try keyEvent(53, characters: "\u{1b}"))
        XCTAssertEqual(closeCount, 1, "再按一次 Esc 照舊關閉我的單")
    }

    /// 回覆框收起後焦點不能掉在視窗上（鍵盤就沒人接），回到清單。
    func testCancellingReplyReturnsFocusToList() async throws {
        await showItemWithThreads([("dA", ["甲串"])])
        let detail = controller.detailView
        try replyButton(in: card(containing: "甲串", in: detail)).performClick(nil)
        let reply = try XCTUnwrap(replyComposers(in: detail).first)
        typeText("還沒寫完", into: reply)

        reply.textView.cancelOperation(nil)
        XCTAssertTrue(replyComposers(in: detail).isEmpty, "Esc 收起回覆框")
        XCTAssertTrue(window.firstResponder === controller.listView.table, "Esc 後焦點回到清單")

        try replyButton(in: card(containing: "甲串", in: detail)).performClick(nil)
        try XCTUnwrap(replyComposers(in: detail).first?.cancelButton).performClick(nil)
        XCTAssertTrue(replyComposers(in: detail).isEmpty, "「取消」收起回覆框")
        XCTAssertTrue(window.firstResponder === controller.listView.table, "「取消」後焦點回到清單")
        XCTAssertEqual(closeCount, 0)
    }

    /// 留言從頭重讀、畫面顯示「讀取留言中…」期間（送出結果不確定後的重讀）回覆框不離開視窗，焦點與打到一半的字都不變。
    /// 清單自動更新與 ⌘R 的背景重讀則一直顯示舊的卡片（testBackgroundReloadKeepsShownNotes）。
    func testReplyBoxStaysInWindowWhileNotesReload() async throws {
        await showItemWithThreads([("dA", ["甲串"])])
        let detail = controller.detailView
        try replyButton(in: card(containing: "甲串", in: detail)).performClick(nil)
        let reply = try XCTUnwrap(replyComposers(in: detail).first)
        typeText("回覆打字中", into: reply)

        transport.set("discussions/1", .hold)
        transport.set("discussions/1/dA/notes", .fail(URLError(.timedOut)))
        reply.sendButton.performClick(nil)
        await waitUntil { self.transport.heldCount("discussions/1") >= 1 }
        layOut()
        XCTAssertTrue(visibleTexts(in: detail).contains("讀取留言中…"))
        XCTAssertNotNil(reply.textView.window, "讀取中回覆框留在畫面上")
        XCTAssertTrue(window.firstResponder === reply.textView, "讀取中焦點不變")
        XCTAssertEqual(reply.text, "回覆打字中")

        transport.release("discussions/1", json: discussions([("dA", ["甲串"])]))
        await waitUntil { self.loadedThreadIDs(1) == ["dA"] }
        layOut()
        XCTAssertTrue(reply.isDescendant(of: try card(containing: "甲串", in: detail)), "讀完放回卡片")
        XCTAssertTrue(window.firstResponder === reply.textView)
        XCTAssertEqual(reply.text, "回覆打字中")
    }

    /// 每個 Workspace 有自己的「我的單」畫面，但 board 共用；草稿與展開中的討論串跟著 board 走（spec 5.5 換 Workspace 不會丟）。
    func testDraftsAreSharedAcrossWorkspaces() async throws {
        await showItemWithThreads([("dA", ["甲串"])])
        try replyButton(in: card(containing: "甲串", in: controller.detailView)).performClick(nil)
        typeText("回覆草稿", into: try XCTUnwrap(replyComposers(in: controller.detailView).first))
        typeText("新留言草稿", into: try newCommentComposer(in: controller.detailView))

        let other = GitLabViewController(
            gitLabBoard: board, gitHubBoard: gitHubBoard, resolver: resolver,
            settings: { [unowned self] in
                IssueScopeSettings(gitLabBaseURL: preferences.baseURL, isGitHubEnabled: gitHubEnabled)
            },
            pasteboard: pasteboard, openURL: { _ in }, pendingDelay: .milliseconds(50), defaults: defaults)
        other.view.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        let otherWindow = NSWindow(contentRect: other.view.frame, styleMask: [.titled], backing: .buffered, defer: true)
        otherWindow.isReleasedWhenClosed = false
        otherWindow.contentViewController = other
        defer { otherWindow.orderOut(nil) }
        other.setLocation(Self.webLocation)
        other.open()
        await waitUntil { !other.isScopePending && !self.board.isLoading && self.loadedThreadIDs(1) == ["dA"] }
        otherWindow.contentView?.layoutSubtreeIfNeeded()

        XCTAssertEqual(try newCommentComposer(in: other.detailView).text, "新留言草稿")
        XCTAssertEqual(replyComposers(in: other.detailView).first?.text, "回覆草稿", "展開的討論串也跟著")
    }

    private func replyCount(inThread id: String, of itemID: Int) -> Int? {
        guard case .loaded(let notes) = board.notesState(for: itemID) else { return nil }
        return notes.threads.first { $0.id == id }.map { $0.notes.count - 1 }
    }

    /// 回覆框在注音組字中時，留言重讀不重建卡片：重建會把回覆框搬到新卡片，焦點掉到視窗、組字就斷了。
    /// 字送出（確定）後才補做重建，回覆框放進新卡片、焦點還在。
    func testNotesRebuildWaitsForReplyComposition() async throws {
        await showItemWithThreads([("dA", ["甲串"])])
        let detail = controller.detailView
        try replyButton(in: card(containing: "甲串", in: detail)).performClick(nil)
        let reply = try XCTUnwrap(replyComposers(in: detail).first)
        typeText("你", into: reply)
        reply.textView.setMarkedText("ㄏㄠˇ", selectedRange: NSRange(location: 3, length: 0),
                                     replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(window.firstResponder === reply.textView)
        let parent = reply.superview

        transport.set("discussions/1", .respond(discussions([("dA", ["甲串", "新回覆"])])))
        await refreshAndWait()
        await waitUntil { self.replyCount(inThread: "dA", of: 1) == 1 }
        layOut()
        XCTAssertTrue(reply.superview === parent, "組字中回覆框不搬家")
        XCTAssertTrue(reply.textView.hasMarkedText(), "組字還在")
        XCTAssertTrue(window.firstResponder === reply.textView)
        XCTAssertTrue(detail.hasDeferredNotesRebuild)
        XCTAssertFalse(visibleTexts(in: detail).contains("新回覆"), "還沒重建")

        reply.textView.insertText("好", replacementRange: NSRange(location: NSNotFound, length: 0))
        await waitUntil { !detail.hasDeferredNotesRebuild }
        layOut()
        XCTAssertTrue(visibleTexts(in: detail).contains("新回覆"), "送字後補做重建")
        XCTAssertTrue(reply.isDescendant(of: try card(containing: "甲串", in: detail)))
        XCTAssertTrue(window.firstResponder === reply.textView, "回覆框仍有焦點")
        XCTAssertEqual(reply.text, "你好")
    }

    /// 背景重讀（清單自動更新、⌘R）期間，已讀好的留言照常顯示、照常能送出，不閃成「讀取留言中…」。
    func testBackgroundReloadKeepsShownNotes() async throws {
        await showItemWithThreads([("dA", ["甲串"])])
        let detail = controller.detailView
        transport.set("discussions/1", .hold)
        await refreshAndWait()
        await waitUntil { self.transport.heldCount("discussions/1") >= 1 }
        layOut()
        XCTAssertNoThrow(try card(containing: "甲串", in: detail), "舊的卡片還在")
        XCTAssertFalse(visibleTexts(in: detail).contains("讀取留言中…"))
        let composer = try newCommentComposer(in: detail)
        typeText("嗨", into: composer)
        XCTAssertTrue(composer.sendButton.isEnabled, "重讀期間仍可送出")

        transport.release("discussions/1", json: discussions([("dA", ["甲串"]), ("dB", ["乙串"])]))
        await waitUntil { self.loadedThreadIDs(1) == ["dA", "dB"] }
        layOut()
        XCTAssertNoThrow(try card(containing: "乙串", in: detail), "新的回來才換掉")
    }

    /// 每跨一分鐘不必重建留言卡片，只有畫面上的相對時間字串真的變了才重建。
    func testNotesRebuildOnlyWhenRelativeTimeTextChanges() throws {
        let detail = hostDetail()
        let now = Date()
        let item = GitLabTestFixtures.item()
        let old = IssueThread(id: "d1", notes: [note(1, GitLabTestFixtures.alice, "很久以前", minutesAgo: 3 * 24 * 60, now: now)],
                              hiddenReplyCount: 0)
        let notes = GitLabBoard.NotesState.loaded(GitLabNotes(threads: [old], hasMore: false))
        detail.show(item: item, me: nil, notes: notes, baseURL: base, now: now)
        let first = try card(containing: "很久以前", in: detail)

        detail.show(item: item, me: nil, notes: notes, baseURL: base, now: now.addingTimeInterval(120))
        XCTAssertTrue(try card(containing: "很久以前", in: detail) === first, "「3 天前」沒變就不重建")

        let fresh = IssueThread(id: "d1", notes: [note(1, GitLabTestFixtures.alice, "剛寫的", minutesAgo: 0.5, now: now)],
                                hiddenReplyCount: 0)
        let freshNotes = GitLabBoard.NotesState.loaded(GitLabNotes(threads: [fresh], hasMore: false))
        detail.show(item: item, me: nil, notes: freshNotes, baseURL: base, now: now)
        let freshCard = try card(containing: "剛寫的", in: detail)
        detail.show(item: item, me: nil, notes: freshNotes, baseURL: base, now: now.addingTimeInterval(5))
        XCTAssertTrue(try card(containing: "剛寫的", in: detail) === freshCard, "還是「剛剛」")
        detail.show(item: item, me: nil, notes: freshNotes, baseURL: base, now: now.addingTimeInterval(60))
        XCTAssertFalse(try card(containing: "剛寫的", in: detail) === freshCard, "變成「1 分鐘前」要重建")
        XCTAssertNoThrow(try label("小明 · 1 分鐘前", in: detail))
    }

    func testTypingSurvivesBoardRefresh() async throws {
        await showItemWithThreads([("dA", ["甲串"])])
        let detail = controller.detailView
        let composer = try newCommentComposer(in: detail)
        let textView = composer.textView
        typeText("打字中", into: composer)
        await refreshAndWaitForThreads(["dA"])
        XCTAssertTrue(try newCommentComposer(in: detail).textView === textView, "同一個輸入框")
        XCTAssertEqual(textView.string, "打字中")
        XCTAssertTrue(window.firstResponder === textView, "焦點不變")

        try replyButton(in: card(containing: "甲串", in: detail)).performClick(nil)
        let reply = try XCTUnwrap(replyComposers(in: detail).first)
        typeText("回覆打字中", into: reply)
        await refreshAndWaitForThreads(["dA"])
        let afterRefresh = try XCTUnwrap(replyComposers(in: detail).first)
        XCTAssertTrue(afterRefresh.textView === reply.textView, "討論串重建後放回同一個回覆框")
        XCTAssertEqual(afterRefresh.text, "回覆打字中")
        XCTAssertTrue(window.firstResponder === reply.textView, "回覆框的焦點也不變")
    }
}

private extension CGFloat {
    var nonZero: CGFloat? { self == 0 ? nil : self }
}

private extension GitLabBoard.ListState {
    var snapshotItems: [GitLabItem] {
        switch self {
        case .loaded(let snapshot): return snapshot.items
        case .loading(let previous), .failed(_, let previous): return previous?.items ?? []
        case .idle: return []
        }
    }
}

extension GitLabViewTests {
    private func selectFilter(_ filter: IssueListFilter) {
        let control = controller.listView.filterControl
        control.selectedSegment = filter.rawValue
        XCTAssertTrue(control.sendAction(control.action, to: control.target))
        layOut()
    }

    private func searchIssues(_ query: String) {
        let field = controller.listView.searchField
        field.stringValue = query
        XCTAssertTrue(field.sendAction(field.action, to: field.target))
        layOut()
    }

    private func assertIssueControlsVisible(line: UInt = #line) {
        XCTAssertFalse(controller.listView.searchField.isHiddenOrHasHiddenAncestor, line: line)
        XCTAssertFalse(controller.listView.filterControl.isHiddenOrHasHiddenAncestor, line: line)
    }

    func testIssueFiltersSearchAndCountOnlyMatchingProjectIssues() async throws {
        let assigned = issueJSON(id: 1, ref: "web#1", title: "共用 測試", assigned: true)
        let authored = issueJSON(id: 2, ref: "web#2", title: "我的單")
        let external = issueJSON(id: 3, ref: "web-new#3", title: "共用 規格")
        let closed = issueJSON(id: 4, ref: "web-new#4", title: "共用 結案", closedAt: Date().addingTimeInterval(-60))
        serve([assigned, authored, issueJSON(id: 9, ref: "api-v2#9", title: "共用 其他專案")])
        transport.set("project-issues/group/web", .respond(json([assigned, external, closed])))
        await makeController()
        await waitUntil { !self.board.isLoading }
        selectFilter(.all)
        await waitUntil { !self.board.isProjectLoading }
        XCTAssertEqual(Set(board.visibleItems.map(\.id)), [1, 2, 3, 4])
        XCTAssertEqual(board.visibleItems.count, 4)
        XCTAssertTrue(toolbarTexts().contains { $0.contains("Task 3") })
        XCTAssertNil(controller.listView.row(ofItemID: 9))
        XCTAssertNotNil(controller.listView.row(ofItemID: 3))
        XCTAssertNil(controller.listView.row(ofItemID: 4), "預設收合已關閉的單")

        let header = try closedHeaderCell(in: controller.listView)
        XCTAssertTrue(visibleTexts(in: header).contains("1"))
        XCTAssertFalse(visibleTexts(in: header).contains { $0.contains("新動態") || $0.contains("未讀") })
        XCTAssertTrue(descendants(of: GitLabUnreadBadge.self, in: header).isEmpty)

        searchIssues("共用")
        XCTAssertNotNil(controller.listView.row(ofItemID: 1))
        XCTAssertNil(controller.listView.row(ofItemID: 2))
        XCTAssertNotNil(controller.listView.row(ofItemID: 3))
        XCTAssertNotNil(controller.listView.row(ofItemID: 4))
        XCTAssertNil(controller.listView.row(ofItemID: 9))
        board.select(3, byUser: true)
        let projectOnlyURL = try XCTUnwrap(controller.selectedItem?.webURL)
        controller.copySelectedLink()
        XCTAssertEqual(pasteboard.string(forType: .string), projectOnlyURL)
        controller.openSelectedInBrowser()
        XCTAssertEqual(opened.map(\.absoluteString), [projectOnlyURL])

        selectFilter(.assignedToMe)
        XCTAssertEqual(board.visibleItems.map(\.id), [1])
        XCTAssertTrue(toolbarTexts().contains { $0.contains("Task 1") })
        searchIssues("規格")
        XCTAssertNil(controller.listView.row(ofItemID: 1))
        XCTAssertTrue(visibleTexts(in: controller.view).contains("沒有符合「規格」的單。"))
        searchIssues("共用")
        XCTAssertNotNil(controller.listView.row(ofItemID: 1))

        selectFilter(.related)
        XCTAssertEqual(Set(board.visibleItems.map(\.id)), [1, 2])
        XCTAssertTrue(toolbarTexts().contains { $0.contains("Task 2") })
        XCTAssertNil(controller.listView.row(ofItemID: 2), "切換保留搜尋文字")
        searchIssues("我的單")
        XCTAssertNotNil(controller.listView.row(ofItemID: 2))
        XCTAssertNil(controller.listView.row(ofItemID: 1))
        XCTAssertEqual(transport.requestCount("project-issues/group/web"), 2)
        XCTAssertEqual(transport.requestCount("issues"), 4)
    }

    func testAllProjectLoadingAndFailuresKeepAvailableRowsAndUseOldestTime() async throws {
        serve([issueJSON(id: 1, ref: "web#1")])
        transport.set("project-issues/group/web", .hold)
        await makeController()
        await waitUntil { !self.board.isLoading }
        selectFilter(.all)
        await waitUntil { self.transport.heldCount("project-issues/group/web") == 1 }
        XCTAssertTrue(toolbarTexts().contains("web · 讀取中…"))
        XCTAssertNotNil(controller.listView.row(ofItemID: 1))
        assertIssueControlsVisible()

        transport.release("project-issues/group/web", json: "{}", status: 500)
        await waitUntil { !self.board.isProjectLoading }
        XCTAssertNotNil(controller.listView.row(ofItemID: 1))
        XCTAssertTrue(toolbarTexts().contains { $0.hasPrefix("全部的單讀取失敗：") && $0.hasSuffix("，目前只列出與你有關的單") })
        assertIssueControlsVisible()

        transport.set("project-issues/group/web", .respond(json([issueJSON(id: 2, ref: "web#2")])))
        controller.refresh()
        await waitUntil { self.board.projectState.snapshot != nil && !self.board.isLoading }
        XCTAssertNotNil(controller.listView.row(ofItemID: 2))
        board.select(2, byUser: true)
        let originalTime = GitLabDisplayText.clockTime(fetchedAt)

        fetchedAt = fetchedAt.addingTimeInterval(600)
        let newTime = GitLabDisplayText.clockTime(fetchedAt)
        await refreshAndWait()
        XCTAssertTrue(toolbarTexts().contains { $0.contains("\(originalTime) 更新") })
        XCTAssertFalse(toolbarTexts().contains { $0.contains("\(newTime) 更新") })

        transport.set("project-issues/group/web", .status(500))
        controller.refresh()
        await waitUntil { self.board.projectState.error != nil && !self.board.isLoading }
        XCTAssertNotNil(controller.listView.row(ofItemID: 2))
        XCTAssertEqual(controller.selectedItem?.id, 2)
        XCTAssertTrue(toolbarTexts().contains { $0.contains("更新失敗：") && $0.contains("顯示 \(originalTime) 的資料") })
        assertIssueControlsVisible()

        selectFilter(.related)
        XCTAssertNil(controller.listView.row(ofItemID: 2))
        XCTAssertTrue(toolbarTexts().contains { $0.contains("\(newTime) 更新") })
        XCTAssertFalse(toolbarTexts().contains { $0.contains("失敗") })
    }

    func testAssignedEmptyAndMissingAccountLeaveControlsVisible() async {
        defaults.set(IssueListFilter.assignedToMe.rawValue, forKey: IssueListFilter.defaultsKey)
        transport.set("user", .status(500))
        serve([])
        await makeController()
        await waitUntil { !self.board.isLoading }
        XCTAssertTrue(visibleTexts(in: controller.view).contains("無法確認登入帳號，請按 ⌘R 重試。"))
        assertIssueControlsVisible()
        XCTAssertEqual(transport.requestCount("project-issues/group/web"), 0)

        transport.set("user", .respond(GitLabJSON.user))
        await refreshAndWait()
        XCTAssertTrue(visibleTexts(in: controller.view).contains("這個專案沒有指派給你的單。"))
        assertIssueControlsVisible()
    }

    func testAllTruncationUsesOnlyProjectResult() async {
        defaults.set(IssueListFilter.all.rawValue, forKey: IssueListFilter.defaultsKey)
        transport.set("issues", .respondWithHeaders("[]", ["x-next-page": "2"]))
        transport.set("project-issues/group/web", .respond("[]"))
        await makeController()
        await waitUntil { !self.board.isLoading && !self.board.isProjectLoading }
        let allEmpty = "這個專案沒有開著或最近關閉的單。"
        XCTAssertTrue(visibleTexts(in: controller.view).contains(allEmpty))
        assertIssueControlsVisible()

        serve([])
        transport.set("project-issues/group/web", .respondWithHeaders("[]", ["x-next-page": "2"]))
        controller.refresh()
        await waitUntil { self.board.visibleListIsTruncated && !self.board.isLoading }
        let truncatedEmpty = "已載入的部分沒有符合的單，結果沒有全部列出。"
        XCTAssertTrue(visibleTexts(in: controller.view).contains(truncatedEmpty))
        XCTAssertFalse(visibleTexts(in: controller.view).contains(allEmpty))
        assertIssueControlsVisible()

        transport.set("project-issues/group/web", .respondWithHeaders(json([issueJSON(id: 2)]), ["x-next-page": "2"]))
        controller.refresh()
        await waitUntil { !self.board.isProjectLoading && self.board.visibleItems.map(\.id) == [2] }
        searchIssues("搜尋不到的單")
        XCTAssertTrue(visibleTexts(in: controller.view).contains(truncatedEmpty))
        XCTAssertTrue(controller.splitView.isHidden)
        assertIssueControlsVisible()
        selectFilter(.related)
        XCTAssertFalse(visibleTexts(in: controller.view).contains(truncatedEmpty))
    }

    func testRefreshCanLoadProjectWhileRelatedListIsBusyAndSkipsBusyProject() async {
        defaults.set(IssueListFilter.all.rawValue, forKey: IssueListFilter.defaultsKey)
        transport.set("issues", .hold)
        transport.set("project-issues/group/web", .respond("[]"))
        await makeController()
        await waitUntil {
            self.transport.heldCount("issues") == 1 && self.board.projectState.snapshot != nil
        }
        XCTAssertTrue(controller.canRefresh)
        transport.set("project-issues/group/web", .hold)
        controller.refresh()
        await waitUntil { self.transport.heldCount("project-issues/group/web") == 1 }
        XCTAssertFalse(controller.canRefresh)
        XCTAssertEqual(transport.requestCount("issues"), 1)

        transport.release("issues", json: "[]")
        await waitUntil { !self.board.isLoading }
        XCTAssertTrue(controller.canRefresh)
        transport.set("issues", .hold)
        controller.refresh()
        await waitUntil { self.transport.heldCount("issues") == 1 }
        XCTAssertEqual(transport.requestCount("project-issues/group/web"), 3)
        XCTAssertFalse(controller.canRefresh)
        transport.release("issues", json: "[]")
        transport.release("project-issues/group/web", json: "[]")
    }

    func testFilterPersistsAcrossProjectsSourcesAndNewController() async {
        serve([issueJSON(id: 1, assigned: true)])
        gitHubIssues([GitHubJSON.issue(id: 101, number: 1)])
        await makeController()
        selectFilter(.assignedToMe)
        await show(Self.apiLocation)
        XCTAssertEqual(controller.listView.filterControl.selectedSegment, IssueListFilter.assignedToMe.rawValue)
        await show(Self.demoLocation)
        XCTAssertEqual(controller.listView.filterControl.selectedSegment, IssueListFilter.assignedToMe.rawValue)
        XCTAssertEqual(gitHubTransport.requestCount("project-issues/octo/demo"), 0)

        controller.close()
        await makeController()
        XCTAssertEqual(controller.filter, .assignedToMe)
        XCTAssertEqual(controller.listView.filterControl.selectedSegment, IssueListFilter.assignedToMe.rawValue)
        XCTAssertEqual(transport.requestCount("project-issues/group/web"), 0)
    }
}

extension GitLabViewTests {
    func testRefreshSkipsRelatedListThatFinishesWhileOriginIsBeingChecked() async {
        defaults.set(IssueListFilter.all.rawValue, forKey: IssueListFilter.defaultsKey)
        transport.set("issues", .hold)
        transport.set("project-issues/group/web", .respond("[]"))
        await makeController()
        await waitUntil { self.transport.heldCount("issues") == 1 && self.board.projectState.snapshot != nil }
        probe.set("/repo/web", .url("http://gitlab.internal/group/web.git"), delay: .milliseconds(250))
        controller.refresh()
        XCTAssertTrue(controller.isScopePending)
        transport.release("issues", json: "[]")
        await board.waitForRefresh()

        await waitUntil {
            !self.controller.isScopePending && self.transport.requestCount("project-issues/group/web") == 4
                && !self.board.isProjectLoading
        }
        XCTAssertEqual(transport.requestCount("issues"), 4, "已在讀取的相關清單只完成原本的請求")
    }
}

extension GitLabViewTests {
    private func openProjectOnlyIssue(notes: GitLabFakeTransport.Rule) async {
        defaults.set(IssueListFilter.all.rawValue, forKey: IssueListFilter.defaultsKey)
        serve([])
        transport.set("discussions/2", notes)
        transport.set("project-issues/group/web", .respond(json([issueJSON(id: 2, ref: "web#2")])))
        await makeController()
        await waitUntil { self.board.notesState(for: 2) != nil && self.board.notesState(for: 2) != .loading }
        XCTAssertEqual(board.selectedID, 2)
    }

    func testManualRefreshAndReopeningReloadProjectOnlyNotesWithoutHidingOldNotes() async {
        let key = "discussions/2"
        await openProjectOnlyIssue(notes: .respond(GitLabJSON.discussions("第一版留言")))
        for (oldBody, newBody, reopens) in [("第一版留言", "重新整理後的留言", false), ("重新整理後的留言", "重新打開後的留言", true)] {
            let before = transport.requestCount(key)
            transport.set(key, .hold)
            if reopens {
                controller.close()
                controller.open()
            } else {
                controller.refresh()
            }
            await waitUntil { self.transport.heldCount(key) == 1 }
            XCTAssertEqual(board.selectedID, 2)
            XCTAssertTrue(visibleTexts(in: controller.detailView).contains(oldBody), "重讀完成前保留舊留言")
            transport.release(key, json: GitLabJSON.discussions(newBody))
            await waitUntil { self.visibleTexts(in: self.controller.detailView).contains(newBody) }
            XCTAssertEqual(transport.requestCount(key), before + 1)
        }
    }

    func testManualRefreshRetriesFailedProjectOnlyNotes() async {
        await openProjectOnlyIssue(notes: .status(500))
        guard case .failed? = board.notesState(for: 2) else {
            return XCTFail("前提：首次留言讀取失敗")
        }
        transport.set("discussions/2", .respond(GitLabJSON.discussions("重試讀到的留言")))
        controller.refresh()
        await waitUntil { self.visibleTexts(in: self.controller.detailView).contains("重試讀到的留言") }
        XCTAssertEqual(transport.requestCount("discussions/2"), 2)
    }

    func testRefreshingSuccessfulEmptyListsKeepsMessageInEveryFilter() async {
        defaults.set(IssueListFilter.all.rawValue, forKey: IssueListFilter.defaultsKey)
        let projectKey = "project-issues/group/web"
        serve([])
        transport.set(projectKey, .respond("[]"))
        await makeController()
        await waitUntil { self.board.state.snapshot != nil && self.board.projectState.snapshot != nil }

        let emptyMessages: [(IssueListFilter, String)] = [
            (.all, "這個專案沒有開著或最近關閉的單。"),
            (.assignedToMe, "這個專案沒有指派給你的單。"),
            (.related, "這個專案沒有指派給你或你開的單。"),
        ]
        for (filter, message) in emptyMessages {
            selectFilter(filter)
            XCTAssertTrue(visibleTexts(in: controller.view).contains(message))
            transport.set("issues", .hold)
            if filter == .all { transport.set(projectKey, .hold) }
            controller.refresh()
            await waitUntil {
                self.transport.heldCount("issues") == 1
                    && (filter != .all || self.transport.heldCount(projectKey) == 1)
            }
            XCTAssertTrue(visibleTexts(in: controller.view).contains(message), filter.title)
            XCTAssertFalse(visibleTexts(in: controller.view).contains("讀取中…"), filter.title)
            XCTAssertTrue(toolbarTexts().contains("web · 讀取中…"), filter.title)
            assertIssueControlsVisible()
            transport.release("issues", json: "[]")
            if filter == .all { transport.release(projectKey, json: "[]") }
            await waitUntil { !self.board.isLoading && !self.board.isProjectLoading }
        }
    }

    func testSwitchingProjectHidesPreviousRowsWhileLoadingAndOnFailure() async {
        defaults.set(IssueListFilter.all.rawValue, forKey: IssueListFilter.defaultsKey)
        let previousTitle = "只存在於 Web 專案的單"
        serve([])
        transport.set("discussions/2", .respond("[]"))
        transport.set("project-issues/group/web", .respond(json([issueJSON(id: 2, ref: "web#2", title: previousTitle)])))
        transport.set("project-issues/group/api-v2", .hold)
        await makeController()
        await waitUntil { self.board.visibleItems.map(\.id) == [2] && !self.board.isLoading }
        XCTAssertTrue(visibleTexts(in: controller.detailView).contains(previousTitle))

        await show(Self.apiLocation)
        await waitUntil { self.transport.heldCount("project-issues/group/api-v2") == 1 }
        XCTAssertTrue(board.visibleItems.isEmpty)
        XCTAssertNil(board.projectState.snapshot)
        XCTAssertTrue(controller.splitView.isHidden)
        XCTAssertFalse(visibleTexts(in: controller.view).contains(previousTitle))

        transport.release("project-issues/group/api-v2", json: "{}", status: 500)
        await waitUntil { self.board.projectState.error != nil }
        XCTAssertTrue(board.visibleItems.isEmpty)
        XCTAssertNil(board.projectState.snapshot)
        XCTAssertTrue(controller.splitView.isHidden)
        XCTAssertFalse(visibleTexts(in: controller.view).contains(previousTitle))
        XCTAssertTrue(toolbarTexts().contains { $0.hasPrefix("全部的單讀取失敗：") })
    }
}
