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
}

/// GitLab 清單與詳細內容：離屏視窗＋假環境（假 token、假傳輸層、獨立的 UserDefaults 與剪貼簿），不連網路。
@MainActor
final class GitLabViewTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var transport: GitLabFakeTransport!
    private var board: GitLabBoard!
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
        transport = GitLabFakeTransport()
        transport.set("user", .respond(GitLabJSON.user))
        pasteboard = NSPasteboard(name: .init("SplexTests-\(UUID())"))
        opened = []
        closeCount = 0
        UserDefaults.standard.removeObject(forKey: splitFramesKey)
        makeBoard(tokenReader: GitLabFakeTokenReader(counter: GitLabCallCounter()))
    }

    override func tearDown() async throws {
        board?.cancelAll()
        window?.orderOut(nil)
        controller = nil
        window = nil
        defaults.removePersistentDomain(forName: suiteName)
        pasteboard.releaseGlobally()
        UserDefaults.standard.removeObject(forKey: splitFramesKey)
    }

    // MARK: 測試用工具

    private func makeBoard(tokenReader: any GitLabTokenReading) {
        let preferences = GitLabPreferences(defaults: defaults)
        preferences.save(URL(string: "http://gitlab.internal"))
        let fake = transport!
        let fetchedAt = fetchedAt
        board = GitLabBoard(environment: GitLabEnvironment(
            preferences: preferences,
            tokenReader: tokenReader,
            makeTransport: { fake },
            seenStore: GitLabSeenStore(defaults: defaults),
            now: { fetchedAt }))
    }

    private func makeController(width: CGFloat = 900) {
        controller = GitLabViewController(board: board, pasteboard: pasteboard, openURL: { [unowned self] in opened.append($0) })
        controller.onClose = { [unowned self] in closeCount += 1 }
        controller.view.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        window = NSWindow(contentRect: controller.view.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(NSSize(width: width, height: 600))
        layOut()
    }

    private func layOut() {
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func issueJSON(
        id: Int, ref: String = "web#65", kind: String = "task", title: String = "標題",
        description: String? = nil, updated: Date = Date().addingTimeInterval(-300),
        labels: [String] = [], milestone: String? = nil, due: String? = nil, assigned: Bool = false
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
            issueJSON(id: 3, ref: "api#3", kind: "issue", title: "第三張", updated: now.addingTimeInterval(-180 + updatedOffset)),
        ])
    }

    // MARK: 版面與工具列

    func testLayoutMatchesSpec() async throws {
        serveTwoTasksAndAnIssue()
        makeController()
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
        transport.set("issues", .hold)
        makeController()
        let toolbarTexts = { self.visibleTexts(in: self.controller.toolbarView) }
        XCTAssertTrue(toolbarTexts().contains("GITLAB"), "和「GIT 歷史」同樣是 Section Header")
        XCTAssertFalse(toolbarTexts().contains("GitLab · 我的單"))

        board.refresh()
        layOut()
        XCTAssertTrue(toolbarTexts().contains("讀取中…"))
        XCTAssertFalse(try button("重新整理", in: controller.toolbarView).isEnabled, "讀取中「重新整理」停用")
        await waitUntil { self.transport.heldCount("issues") > 0 }

        transport.release("issues", json: json([
            issueJSON(id: 1, title: "a"), issueJSON(id: 2, title: "b"), issueJSON(id: 3, kind: "issue", title: "c"),
        ]))
        await waitUntil { !self.board.isLoading }
        layOut()
        XCTAssertTrue(toolbarTexts().contains("Task 2 · Issue 1 · 10:42 更新"))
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

    /// 閱讀區：標題 15pt、內文 13pt（行距 1.35）、等寬 12pt；動作按鈕在描述上方；內容寬度上限 760pt。
    func testDetailReadingLayout() async throws {
        serve([issueJSON(id: 1, title: "很長的標題", description: "第一段有 `code` 與 **粗體**\n\n- 項目")])
        transport.set("notes/1", .respond("[]"))
        makeController(width: 1600)
        await refreshAndWait()
        layOut()

        let detail = controller.detailView
        let title = try XCTUnwrap(descendants(of: NSTextField.self, in: detail).first { $0.stringValue == "很長的標題" })
        XCTAssertEqual(title.font?.pointSize, 15)
        XCTAssertEqual(title.font, NSFont.systemFont(ofSize: 15, weight: .semibold))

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
        let descriptionTitle = try XCTUnwrap(descendants(of: NSTextField.self, in: detail).first { $0.stringValue == "描述" })
        XCTAssertGreaterThan(frameInWindow(prompt).minY, frameInWindow(descriptionTitle).maxY, "動作按鈕在描述上方")
        XCTAssertGreaterThan(frameInWindow(title).minY, frameInWindow(prompt).maxY, "動作按鈕在標題下方")

        XCTAssertGreaterThan(detail.frame.width, 760 + 24, "右欄要比上限寬，才驗得到上限")
        XCTAssertLessThanOrEqual(body.frame.width, 760.5, "內容寬度上限 760pt")
        XCTAssertEqual(frameInWindow(body).minX - frameInWindow(detail).minX, 12, accuracy: 0.5, "靠左，左邊距 12pt")
    }

    // MARK: 清單

    func testSectionsAndRows() async throws {
        serveTwoTasksAndAnIssue()
        makeController()
        await refreshAndWait()

        let table = controller.listView.table
        XCTAssertEqual(table.numberOfRows, 7, "兩個段標題＋兩個專案列＋三張單")
        XCTAssertEqual(texts(ofRow: 0).map(\.stringValue), ["TASK", "2"])
        XCTAssertEqual(texts(ofRow: 1).map(\.stringValue), ["web", "2"], "專案列：名稱與張數")
        XCTAssertEqual(texts(ofRow: 4).map(\.stringValue), ["ISSUE", "1"])
        XCTAssertEqual(texts(ofRow: 5).map(\.stringValue), ["api", "1"])
        XCTAssertEqual(texts(ofRow: 0).last?.font, Typography.data, "張數用 Data 字型")
        XCTAssertEqual(texts(ofRow: 1).first?.font, Typography.textEmphasized, "專案名稱粗體")
        XCTAssertEqual(try itemRow(1), 2)
        XCTAssertEqual(try itemRow(3), 6)

        let firstRow = texts(ofRow: try itemRow(1))
        let reference = try XCTUnwrap(firstRow.first { $0.stringValue == "#1" }, "專案名稱在專案列，單只寫編號")
        XCTAssertEqual(reference.font, Typography.data)
        let itemCell = table.view(atColumn: 0, row: try itemRow(1), makeIfNecessary: true)
        XCTAssertTrue((itemCell?.accessibilityLabel() ?? "").contains("web#1"), "語音名稱仍念完整單號")
        let title = try XCTUnwrap(firstRow.first { $0.stringValue == "第一張" })
        XCTAssertEqual(title.maximumNumberOfLines, 2)
        XCTAssertEqual(title.cell?.truncatesLastVisibleLine, true, "超過兩行時結尾截斷")
        XCTAssertEqual(title.toolTip, "第一張")
        XCTAssertEqual(title.font, Typography.text)
        XCTAssertTrue(firstRow.contains { $0.stringValue == "1 分" }, "右側相對時間")
    }

    func testSectionHeadersHaveBandAndProjectRowsAreNotSelectable() async throws {
        serveTwoTasksAndAnIssue()
        makeController()
        await refreshAndWait()

        let table = controller.listView.table
        let delegate = try XCTUnwrap(table.delegate)
        XCTAssertFalse(table.floatsGroupRows, "段標題不吸頂：吸住時系統會加橫幅與底線，和其他段標題不一致")
        XCTAssertEqual(delegate.tableView?(table, isGroupRow: 0), true)
        XCTAssertEqual(delegate.tableView?(table, isGroupRow: 4), true)
        XCTAssertEqual(delegate.tableView?(table, isGroupRow: 1), false, "專案列不是 group row")
        XCTAssertEqual(delegate.tableView?(table, isGroupRow: try itemRow(1)), false)
        XCTAssertEqual(delegate.tableView?(table, shouldSelectRow: 1), false, "專案列不能選")
        XCTAssertEqual(delegate.tableView?(table, shouldSelectRow: 0), false, "段標題不能選")
        XCTAssertEqual(table.rect(ofRow: 4).height, GitLabListView.sectionGap + GitLabListView.sectionBandHeight,
                       "段標題上方留空隙")
        XCTAssertEqual(table.rect(ofRow: 0).height, GitLabListView.sectionBandHeight, "第一段上面不留段落間距")
        let headerRowView = try XCTUnwrap(table.rowView(atRow: 4, makeIfNecessary: true))
        XCTAssertNotEqual(String(describing: type(of: headerRowView)), "NSTableRowView", "段標題用自繪灰底橫條的列")

        let projectIcon = try XCTUnwrap(descendants(of: NSImageView.self, in: table.view(atColumn: 0, row: 1, makeIfNecessary: true)).first)
        XCTAssertEqual(projectIcon.contentTintColor, .secondaryLabelColor, "資料夾圖示不上色")
    }

    /// 段標題的張數、專案列的張數、單的相對時間，右緣對齊同一條線。
    func testRightColumnNumbersAlign() async throws {
        serveTwoTasksAndAnIssue()
        makeController()
        await refreshAndWait()
        let table = controller.listView.table
        let sectionCount = try XCTUnwrap(texts(ofRow: 0).last)
        let projectCount = try XCTUnwrap(texts(ofRow: 1).last)
        let time = try XCTUnwrap(texts(ofRow: try itemRow(1)).first { $0.stringValue == "1 分" })
        XCTAssertEqual(sectionCount.stringValue, "2")
        XCTAssertEqual(projectCount.stringValue, "2")
        let edge = { (field: NSTextField) in field.convert(field.bounds, to: table).maxX }
        XCTAssertEqual(edge(sectionCount), edge(time), accuracy: 0.5, "段標題張數和時間對齊")
        XCTAssertEqual(edge(projectCount), edge(time), accuracy: 0.5, "專案張數和時間對齊")
    }

    func testFreshRowIsBoldWithGrayDot() async throws {
        serveTwoTasksAndAnIssue()
        makeController()
        await refreshAndWait()
        XCTAssertTrue(descendants(of: NSImageView.self, in: controller.listView.table).filter { $0.identifier == GitLabListView.freshDotIdentifier }.isEmpty,
                      "第一次抓取建立基準，沒有新動態")

        serveTwoTasksAndAnIssue(updatedOffset: 30)
        await refreshAndWait()

        let row = controller.listView.table.view(atColumn: 0, row: try itemRow(1), makeIfNecessary: true)
        let title = try XCTUnwrap(texts(ofRow: try itemRow(1)).first { $0.stringValue == "第一張" })
        XCTAssertEqual(title.font, Typography.textEmphasized)
        let dot = try XCTUnwrap(descendants(of: NSImageView.self, in: row).first { $0.identifier == GitLabListView.freshDotIdentifier })
        XCTAssertEqual(dot.contentTintColor, .secondaryLabelColor)
        XCTAssertFalse(dot.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(dot.frame.width, 6, accuracy: 0.5)
        XCTAssertTrue((row?.accessibilityLabel() ?? "").contains("有新動態"))
    }

    func testClickingSelectedFreshRowMarksItSeen() async throws {
        serveTwoTasksAndAnIssue()
        makeController()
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
        makeController()
        await refreshAndWait()

        let table = controller.listView.table
        XCTAssertEqual(table.selectedRow, try itemRow(1), "預設選第一張，段標題與專案列不選")
        let rowView = try XCTUnwrap(table.rowView(atRow: try itemRow(1), makeIfNecessary: true))
        rowView.isEmphasized = true
        XCTAssertFalse(rowView.isEmphasized, "非 key 視窗時系統不給強調色；先設成 true 才測得出來")
        XCTAssertEqual(table.selectionHighlightStyle, .regular)
        XCTAssertNil(rowView.layer?.cornerRadius.nonZero, "不畫自訂卡片")
    }

    func testListFooterNoteWhenTruncated() {
        let list = GitLabListView()
        let item = GitLabTestFixtures.item()
        list.apply(sections: GitLabSections.make([item]), isTruncated: true,
                   selectedID: nil, isFresh: { _ in false }, now: Date())
        XCTAssertTrue(visibleTexts(in: list).contains("只顯示最近更新的 100 張，其餘請到網頁查看。"))
        list.apply(sections: GitLabSections.make([item]), isTruncated: false,
                   selectedID: nil, isFresh: { _ in false }, now: Date())
        XCTAssertFalse(visibleTexts(in: list).contains("只顯示最近更新的 100 張，其餘請到網頁查看。"))
    }

    // MARK: 詳細內容

    func testDueDateChipShowsFullTextAndIsWideEnough() async throws {
        serve([issueJSON(id: 1, ref: "web#65", title: "有期限的單", due: "2026-11-10", assigned: true)])
        transport.set("notes/1", .respond("[]"))
        makeController()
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
        transport.set("notes/1", .respond("[]"))
        transport.set("notes/2", .respond("[]"))
        makeController()
        await refreshAndWait()
        await waitUntil { self.board.notesState(for: 1) != nil && self.board.notesState(for: 1) != .loading }
        layOut()

        let detail = controller.detailView
        var texts = visibleTexts(in: detail)
        XCTAssertTrue(texts.contains("web#65"))
        XCTAssertTrue(texts.contains(" · Task"))
        XCTAssertTrue(texts.contains("有欄位的單"))
        XCTAssertTrue(texts.contains("小明 開的 · 指派給你 · 5 分前更新"))
        XCTAssertTrue(texts.contains("bug"))
        XCTAssertTrue(texts.contains("v1"))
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
        XCTAssertFalse(texts.contains("v1"))
        XCTAssertFalse(texts.contains { $0.hasPrefix("期限") }, "沒有期限就不顯示小標")
        XCTAssertTrue(texts.contains("小明 開的 · 未指派 · 10 分前更新"))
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
        XCTAssertTrue(texts.contains("小華 · 2 分"))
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
        makeController()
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
        makeController()
        await refreshAndWait()

        let texts = visibleTexts(in: controller.view)
        XCTAssertTrue(texts.contains("讀取失敗"), "從沒成功過：摘要寫讀取失敗")
        XCTAssertTrue(texts.contains("Keychain 裡找不到 gitlab-token。"))
        let hint = try XCTUnwrap(GitLabError.tokenNotFound.tokenHint)
        XCTAssertTrue(texts.contains(hint.command))
        XCTAssertTrue(texts.contains(hint.note))
        let command = try XCTUnwrap(descendants(of: NSTextField.self, in: controller.view).first { $0.stringValue == hint.command })
        XCTAssertEqual(command.font, Typography.data)
        XCTAssertFalse(descendants(of: NSButton.self, in: controller.view).contains { $0.title == "打開隱私權與安全性設定" })
        XCTAssertTrue(controller.splitView.isHidden, "失敗時清單與詳細內容的位置換成說明")
        _ = try button("重新整理", in: controller.view)
    }

    /// 連不上：多一顆打開隱私權設定的按鈕，並指出路徑。
    func testUnreachableOffersPrivacySettings() async throws {
        transport.set("issues", .fail(URLError(.cannotConnectToHost)))
        makeController()
        await refreshAndWait()
        let texts = visibleTexts(in: controller.view)
        XCTAssertTrue(texts.contains(GitLabError.unreachable(host: "gitlab.internal").message))
        XCTAssertTrue(texts.contains("› 區域網路"))
        try button("打開隱私權與安全性設定", in: controller.view).performClick(nil)
        XCTAssertEqual(opened, [URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!])
    }

    func testFailureAfterSuccessKeepsListAndShowsFailMark() async throws {
        serveTwoTasksAndAnIssue()
        makeController()
        await refreshAndWait()
        let rowCount = controller.listView.table.numberOfRows
        XCTAssertGreaterThan(rowCount, 0)

        transport.set("issues", .fail(URLError(.cannotConnectToHost)))
        await refreshAndWait()

        XCTAssertEqual(controller.listView.table.numberOfRows, rowCount, "保留清單")
        XCTAssertEqual(controller.listView.table.selectedRow, try itemRow(1), "保留選取")
        let summary = try XCTUnwrap(descendants(of: NSTextField.self, in: controller.toolbarView)
            .first { $0.stringValue.hasPrefix("更新失敗：") })
        XCTAssertEqual(summary.stringValue, "更新失敗：連不上 GitLab（顯示 10:42 的資料）")
        XCTAssertEqual(summary.toolTip, GitLabError.unreachable(host: "gitlab.internal").message)
        let badge = try XCTUnwrap(descendants(of: StatusBadge.self, in: controller.toolbarView).first { !$0.isHiddenOrHasHiddenAncestor })
        XCTAssertEqual(badge.style, .glyph)
        XCTAssertEqual(badge.status, .failed)
    }

    func testEmptyListMessage() async throws {
        serve([])
        makeController()
        await refreshAndWait()
        XCTAssertTrue(visibleTexts(in: controller.view).contains("沒有指派給你或你開的單。"))
    }

    func testFirstLoadShowsCenteredLoadingText() async throws {
        transport.set("issues", .hold)
        makeController()
        board.refresh()
        layOut()
        XCTAssertGreaterThanOrEqual(visibleTexts(in: controller.view).filter { $0 == "讀取中…" }.count, 2, "摘要與中央各一個")
        await waitUntil { self.transport.heldCount("issues") > 0 }
    }

    // MARK: 動作

    func testCopyActions() async throws {
        serveTwoTasksAndAnIssue()
        makeController()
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
        makeController()
        await refreshAndWait()
        let item = try XCTUnwrap(board.selectedItem)
        controller.openSelectedInBrowser()
        XCTAssertEqual(opened, [URL(string: item.webURL)!])
    }

    func testListCopyCommandCopiesLink() async throws {
        serveTwoTasksAndAnIssue()
        makeController()
        await refreshAndWait()
        let item = try XCTUnwrap(board.selectedItem)

        XCTAssertTrue(window.makeFirstResponder(controller.listView.table))
        XCTAssertTrue(try XCTUnwrap(window.firstResponder).tryToPerform(#selector(NSText.copy(_:)), with: nil))
        XCTAssertEqual(pasteboard.string(forType: .string), item.webURL)
    }

    func testEscapeInListCallsOnClose() async throws {
        serveTwoTasksAndAnIssue()
        makeController()
        await refreshAndWait()
        controller.listView.table.keyDown(with: try keyEvent(53, characters: "\u{1b}"))
        XCTAssertEqual(closeCount, 1)
    }

    func testArrowKeysSelectByUser() async throws {
        serveTwoTasksAndAnIssue()
        makeController()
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
        XCTAssertEqual(controller.listView.table.selectedRow, try itemRow(3), "跳過段標題與專案列")

        try pressDown()
        XCTAssertEqual(board.selectedID, 3, "到底不動")
        try pressUp()
        XCTAssertEqual(board.selectedID, 2)
    }

    func testButtonsSendGitLabActions() async throws {
        serveTwoTasksAndAnIssue()
        makeController()
        await refreshAndWait()
        let recorder = RecordingActions()
        controller.nextResponder = recorder

        let titles = ["重新整理", "關閉", "拷貝成 prompt", "在瀏覽器開啟", "拷貝連結"]
        for title in titles {
            let target = try button(title, in: controller.view)
            let action = try XCTUnwrap(target.action, title)
            XCTAssertTrue(GitLabViewController.buttonActions.contains(action), "\(title) 的 action 不在 buttonActions")
            XCTAssertNil(target.target, "\(title) 的 target 要是 nil")
        }
        XCTAssertEqual(GitLabViewController.buttonActions.count, 5)

        // nil target 的動作沿 responder chain 找人：從按鈕往上走，直到有人接。
        let promptButton = try button("拷貝成 prompt", in: controller.view)
        var responder: NSResponder? = promptButton
        while let current = responder, !current.responds(to: promptButton.action!) { responder = current.nextResponder }
        XCTAssertTrue(responder === recorder, "假 responder 在 view controller 後面")
        _ = responder?.perform(promptButton.action!, with: promptButton)
        XCTAssertEqual(recorder.received, [#selector(GitLabActions.copyGitLabPrompt(_:))])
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
