import AppKit
import XCTest
@testable import Splex

/// 假的 GitLab 查詢：不碰真的 GitLab、git 或 Keychain。
private struct SheetFakeGitLabLookup: SupervisorGitLabLookup {
    var gitLabURL: URL? = URL(string: "https://gitlab.example.com")
    var projectPath: String? = "group/app"
    var username: String? = "alice"

    func baseURL() -> URL? { gitLabURL }
    func projectPath(forRepository root: String) async -> String? { projectPath }
    func currentUsername() async -> String? { username }
}

/// 主管設定表單：預填、還原預設、檢查警告、建立與儲存、驗證錯誤留在 sheet 內。
@MainActor
final class SupervisorSheetTests: XCTestCase {
    private let repositoryRoot = "/work/app"
    private var window: NSWindow!
    private var folderRoot: URL!
    private var workspaces: WorkspaceManager!
    private var tasks: TaskManager!
    private var supervisors: SupervisorManager!
    private var engine = FakeTerminalEngine()

    override func setUp() async throws {
        folderRoot = FileManager.default.temporaryDirectory.appendingPathComponent("SupervisorSheetTests-\(UUID())")
        try FileManager.default.createDirectory(at: folderRoot, withIntermediateDirectories: true)
        let root = folderRoot!
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
                          backing: .buffered, defer: true)
        window.orderFront(nil)
    }

    override func tearDown() async throws {
        window.attachedSheet.map(window.endSheet)
        window.orderOut(nil)
        window = nil
        try await super.tearDown()
    }

    private func makeManagers(lookup: SheetFakeGitLabLookup = SheetFakeGitLabLookup(), checks: [String] = ["make test"]) {
        let settings = ProjectCheckSettings(checks: checks.map { ProjectCheck(id: CheckID(), name: $0, command: $0) })
        let project = ProjectModel(id: ProjectID(), name: "app", rootDirectory: repositoryRoot, checkSettings: settings)
        workspaces = WorkspaceManager(
            document: WorkspaceDocument(projects: [project]),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil, directoryExists: { _ in true })
        tasks = TaskManager(workspaces: workspaces, git: FakeTaskGit(), document: TaskDocument(), save: { _ in })
        supervisors = SupervisorManager(workspaces: workspaces, tasks: tasks, gitLab: lookup, folderRoot: folderRoot)
    }

    /// 開 sheet 並等草稿載入完成（表單出現或訊息出現）。
    private func presentSheet(restart: ((String) throws -> Void)? = nil) async throws -> NSWindow {
        SupervisorSheet.present(
            repositoryRoot: repositoryRoot, on: window, supervisors: supervisors, workspaces: workspaces, tasks: tasks,
            restart: restart)
        let sheet = try XCTUnwrap(window.attachedSheet, "以 sheet 顯示")
        for _ in 0..<300 {
            if !texts(in: sheet).contains("載入中…") { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return sheet
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }

    private func texts(in sheet: NSWindow) -> [String] {
        descendants(of: NSTextField.self, in: sheet.contentView)
            .filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func textView(_ label: String, in sheet: NSWindow) throws -> NSTextView {
        try XCTUnwrap(descendants(of: NSTextView.self, in: sheet.contentView).first { $0.accessibilityLabel() == label }, label)
    }

    private func field(_ label: String, in sheet: NSWindow) throws -> NSTextField {
        try XCTUnwrap(descendants(of: NSTextField.self, in: sheet.contentView).first { $0.accessibilityLabel() == label }, label)
    }

    private func button(_ title: String, in sheet: NSWindow) throws -> NSButton {
        try XCTUnwrap(descendants(of: NSButton.self, in: sheet.contentView).first {
            $0.title == title || $0.accessibilityLabel() == title
        }, title)
    }

    private func hasButton(_ title: String, in sheet: NSWindow) -> Bool {
        descendants(of: NSButton.self, in: sheet.contentView).contains {
            ($0.title == title || $0.accessibilityLabel() == title) && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    /// 程式改文字不會觸發 delegate，補送與打字相同的通知。
    private func type(_ text: String, into view: NSTextView) {
        view.string = text
        view.delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: view))
    }

    // MARK: - 測試

    func testPrefillsDefaults() async throws {
        makeManagers()
        let sheet = try await presentSheet()
        XCTAssertTrue(texts(in: sheet).contains("group/app"), "GitLab 專案唯讀顯示")
        XCTAssertEqual(try textView("白名單作者", in: sheet).string, "alice")
        XCTAssertEqual(try field("輪詢間隔", in: sheet).stringValue, "5")
        XCTAssertEqual(try field("並行上限", in: sheet).stringValue, "2")
        XCTAssertEqual(try field("檢查失敗重試", in: sheet).stringValue, "2")
        XCTAssertEqual(try textView("工作規則", in: sheet).string, SupervisorDefaults.rules)
        XCTAssertEqual(try textView("主管允許清單", in: sheet).string,
                       SupervisorDefaults.supervisorAllow.joined(separator: "\n"))
        XCTAssertEqual(try textView("工作 agent 允許清單", in: sheet).string,
                       SupervisorDefaults.workerAllow(checkCommands: ["make test"]).joined(separator: "\n"))
        XCTAssertTrue(hasButton("建立", in: sheet))
    }

    /// 表單放在捲動區裡：內容要撐滿表單寬度，不能被擠成 0 寬（標籤截斷、欄位變細線）。
    func testFormLaysOutAtFullWidth() async throws {
        makeManagers()
        let sheet = try await presentSheet()
        let content = try XCTUnwrap(sheet.contentView)
        content.layoutSubtreeIfNeeded()
        let rulesArea = try XCTUnwrap(try textView("工作規則", in: sheet).enclosingScrollView)
        let formScroll = try XCTUnwrap(rulesArea.enclosingScrollView, "工作規則在表單捲動區裡")
        let document = try XCTUnwrap(formScroll.documentView)
        XCTAssertGreaterThanOrEqual(document.frame.width, 540, "捲動內容要撐滿表單寬度")
        XCTAssertEqual(rulesArea.frame.width, 540, accuracy: 0.5, "多行欄位維持表單寬度")
        let rulesFrame = rulesArea.convert(rulesArea.bounds, to: content)
        XCTAssertGreaterThanOrEqual(rulesFrame.minX, 0, "欄位不能被推到可視範圍外")
        let caption = try XCTUnwrap(descendants(of: NSTextField.self, in: content).first { $0.stringValue == "GitLab 專案" })
        XCTAssertGreaterThanOrEqual(caption.frame.width, caption.intrinsicContentSize.width - 0.5, "標籤不能被截斷")
    }

    /// 作者與兩份允許清單是多行欄位：Tab／Shift-Tab 換欄位、不插入 tab；工作規則是大段文字，保留 Tab 插入。
    func testTabMovesFocusOutOfListAreasButIndentsRules() async throws {
        makeManagers()
        let sheet = try await presentSheet()
        for label in ["白名單作者", "主管允許清單", "工作 agent 允許清單"] {
            let area = try textView(label, in: sheet)
            let before = area.string
            for command in [#selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:))] {
                XCTAssertTrue(sheet.makeFirstResponder(area), label)
                area.doCommand(by: command)
                XCTAssertEqual(area.string, before, label)
                XCTAssertFalse(sheet.firstResponder === area, "\(label)：\(command) 後焦點要離開")
            }
        }
        let rules = try textView("工作規則", in: sheet)
        XCTAssertTrue(sheet.makeFirstResponder(rules))
        rules.setSelectedRange(NSRange(location: 0, length: 0))
        rules.doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertTrue(rules.string.hasPrefix("\t"), "規則欄保留 Tab 縮排")
        XCTAssertTrue(sheet.firstResponder === rules)
    }

    func testRestoreDefaultRulesOnlyResetsRules() async throws {
        makeManagers()
        let sheet = try await presentSheet()
        type("我改過的規則", into: try textView("工作規則", in: sheet))
        type("bob", into: try textView("白名單作者", in: sheet))
        type("Read", into: try textView("主管允許清單", in: sheet))

        try button("還原工作規則", in: sheet).performClick(nil)
        XCTAssertEqual(try textView("工作規則", in: sheet).string, SupervisorDefaults.rules)
        XCTAssertEqual(try textView("白名單作者", in: sheet).string, "bob")
        XCTAssertEqual(try textView("主管允許清單", in: sheet).string, "Read")

        try button("還原主管允許清單", in: sheet).performClick(nil)
        XCTAssertEqual(try textView("主管允許清單", in: sheet).string,
                       SupervisorDefaults.supervisorAllow.joined(separator: "\n"))
    }

    func testShowsChecksWarningWhenProjectHasNoChecks() async throws {
        makeManagers(checks: [])
        var sheet = try await presentSheet()
        XCTAssertTrue(texts(in: sheet).contains { $0.contains("還沒有設定檢查") })
        XCTAssertTrue(hasButton("編輯檢查", in: sheet))
        window.endSheet(sheet)

        makeManagers(checks: ["make test"])
        sheet = try await presentSheet()
        XCTAssertFalse(texts(in: sheet).contains { $0.contains("還沒有設定檢查") })
        XCTAssertFalse(hasButton("編輯檢查", in: sheet))
    }

    func testCreateCallsManagerAndCloses() async throws {
        makeManagers()
        let sheet = try await presentSheet()
        try button("建立", in: sheet).performClick(nil)
        XCTAssertNotNil(supervisors.binding(forRepository: repositoryRoot), "建立了主管")
        XCTAssertNil(window.attachedSheet, "建立後關閉")
    }

    func testInvalidConfigShowsErrorAndStaysOpen() async throws {
        makeManagers()
        let sheet = try await presentSheet()
        type("", into: try textView("白名單作者", in: sheet))
        try button("建立", in: sheet).performClick(nil)
        XCTAssertTrue(texts(in: sheet).contains("至少要有一位白名單作者。"))
        XCTAssertNotNil(window.attachedSheet, "留在 sheet 內")
        XCTAssertNil(supervisors.binding(forRepository: repositoryRoot))

        try field("輪詢間隔", in: sheet).stringValue = "abc"
        type("alice", into: try textView("白名單作者", in: sheet))
        try button("建立", in: sheet).performClick(nil)
        XCTAssertTrue(texts(in: sheet).contains { $0.contains("輪詢間隔") }, "不是整數也當成範圍錯誤")
        XCTAssertNotNil(window.attachedSheet)
    }

    func testSaveButtonSaysRestartWhenSupervisorAllowEdited() async throws {
        makeManagers()
        let draft = try await supervisors.makeDraft(forRepository: repositoryRoot)
        try supervisors.create(draft, forRepository: repositoryRoot)
        let sheet = try await presentSheet()
        XCTAssertTrue(hasButton("儲存", in: sheet))

        let allow = try textView("主管允許清單", in: sheet)
        let original = allow.string
        type(original + "\nBash(ls:*)", into: allow)
        XCTAssertTrue(hasButton("儲存並重新啟動主管", in: sheet))
        XCTAssertFalse(hasButton("儲存", in: sheet))

        type(original, into: allow)
        XCTAssertTrue(hasButton("儲存", in: sheet), "改回原樣就不必重啟")

        type("alice\nbob", into: try textView("白名單作者", in: sheet))
        XCTAssertTrue(hasButton("儲存", in: sheet), "只改作者不必重啟")
        try button("儲存", in: sheet).performClick(nil)
        XCTAssertNil(window.attachedSheet)
        let saved = try await supervisors.makeDraft(forRepository: repositoryRoot)
        XCTAssertEqual(saved.config.allowedAuthors, ["alice", "bob"])
    }

    func testSaveAndRestartRelaunchesSupervisor() async throws {
        makeManagers()
        let draft = try await supervisors.makeDraft(forRepository: repositoryRoot)
        try supervisors.create(draft, forRepository: repositoryRoot)
        let sessionsBefore = engine.createdSessions.count
        let sheet = try await presentSheet()

        let allow = try textView("主管允許清單", in: sheet)
        type(allow.string + "\nBash(ls:*)", into: allow)
        try button("儲存並重新啟動主管", in: sheet).performClick(nil)

        XCTAssertEqual(engine.createdSessions.count, sessionsBefore + 1, "主管窗格重新啟動")
        XCTAssertNil(window.attachedSheet)
    }

    func testRestartFailureKeepsSheetOpenAndRetries() async throws {
        makeManagers()
        let draft = try await supervisors.makeDraft(forRepository: repositoryRoot)
        try supervisors.create(draft, forRepository: repositoryRoot)
        var restartCalls = 0
        var restartFails = true
        let sheet = try await presentSheet(restart: { _ in
            restartCalls += 1
            if restartFails { throw SupervisorError.folderMissing }
        })

        let allow = try textView("主管允許清單", in: sheet)
        type(allow.string + "\nBash(ls:*)", into: allow)
        try button("儲存並重新啟動主管", in: sheet).performClick(nil)
        XCTAssertEqual(restartCalls, 1)
        XCTAssertNotNil(window.attachedSheet, "重啟失敗留在 sheet 內")
        XCTAssertTrue(texts(in: sheet).contains { $0.contains("設定已儲存") })
        XCTAssertTrue(hasButton("儲存並重新啟動主管", in: sheet), "按鈕文字維持")

        // 第二次 save 回 .saved，仍要重試重啟。
        restartFails = false
        try button("儲存並重新啟動主管", in: sheet).performClick(nil)
        XCTAssertEqual(restartCalls, 2)
        XCTAssertNil(window.attachedSheet)
    }

    func testNonGitLabRepositoryShowsMessage() async throws {
        makeManagers(lookup: SheetFakeGitLabLookup(projectPath: nil))
        let sheet = try await presentSheet()
        XCTAssertTrue(texts(in: sheet).contains("這個 repo 的 origin 不是設定的 GitLab，不能設定主管"))
        XCTAssertTrue(hasButton("關閉", in: sheet))
        XCTAssertFalse(hasButton("建立", in: sheet))
        try button("關閉", in: sheet).performClick(nil)
        XCTAssertNil(window.attachedSheet)
    }
}
