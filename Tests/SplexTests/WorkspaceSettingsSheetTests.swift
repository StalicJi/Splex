import AppKit
import XCTest
@testable import Splex

/// 設定 sheet 的實際操作：格式錯誤留在 sheet 內顯示，儲存後關閉並套用設定。
/// 使用假引擎，不啟動 Shell；透過 View 階層找到表單元件來操作。
@MainActor
final class WorkspaceSettingsSheetTests: XCTestCase {
    private var controller: MainWindowController?

    override func tearDown() async throws {
        if let window = controller?.window {
            window.attachedSheet.map(window.endSheet)
            window.orderOut(nil)
        }
        controller = nil
        try await super.tearDown()
    }

    func testInvalidEnvironmentKeepsSheetOpenAndValidInputIsSaved() throws {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil,
            directoryExists: { $0 == "/work/a" }, locateConversation: { _ in nil })
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        let window = try XCTUnwrap(controller.window)

        controller.editWorkspaceSettings(nil)
        let sheet = try XCTUnwrap(window.attachedSheet, "應以 sheet 顯示設定")
        XCTAssertGreaterThan(sheet.frame.width, 400, "sheet 大小應依內容計算")
        XCTAssertGreaterThan(sheet.frame.height, 300)
        let grid = try XCTUnwrap(descendants(of: NSGridView.self, in: sheet.contentView).first)
        let gridFrame = grid.convert(grid.bounds, to: sheet.contentView)
        XCTAssertEqual(try XCTUnwrap(sheet.contentView).bounds.width - gridFrame.maxX, 20, accuracy: 0.5,
                       "表單右側要留 20pt，不能貼齊 sheet 邊緣")

        controller.editWorkspaceSettings(nil)
        XCTAssertTrue(window.attachedSheet === sheet, "已開啟時不會重複開啟")

        // 取得焦點的文字欄位會把 field editor（也是 NSTextView）放進 View 階層，要排除。
        let environmentEditor = try XCTUnwrap(
            descendants(of: NSTextView.self, in: sheet.contentView).first { !$0.isFieldEditor })
        environmentEditor.string = "API_URL=https://example.com\nBROKEN"
        try button("儲存", in: sheet).performClick(nil)

        XCTAssertTrue(window.attachedSheet === sheet, "格式錯誤時不關閉")
        XCTAssertTrue(labels(in: sheet).contains { !$0.isHidden && $0.stringValue.contains("第 2 行") },
                      "顯示含行號的錯誤訊息")
        XCTAssertEqual(manager.workspace(id)?.settings.environment, [:], "格式錯誤時不套用任何設定")

        environmentEditor.string = "API_URL=https://example.com"
        sheet.makeFirstResponder(environmentEditor)
        environmentEditor.setSelectedRange(NSRange(location: (environmentEditor.string as NSString).length, length: 0))
        // 走完整的事件派送，不直接呼叫 performKeyEquivalent：sheet 是 key window 時「儲存」的 \r 快捷鍵有效，
        // 直接呼叫會被它接走；真實按鍵會先交給取得焦點的文字區。App 在背景時 AppKit 會停用這個快捷鍵，
        // 所以直接呼叫只有在背景時才會通過。
        sheet.sendEvent(try returnKeyEvent(in: sheet))
        XCTAssertEqual(environmentEditor.string, "API_URL=https://example.com\n", "在環境變數區按 Return 是換行")
        XCTAssertTrue(window.attachedSheet === sheet)
        XCTAssertEqual(manager.workspace(id)?.settings.environment, [:], "Return 不會儲存")
        environmentEditor.string = "API_URL=https://example.com"

        try button("儲存", in: sheet).performClick(nil)

        XCTAssertNil(window.attachedSheet, "儲存成功後關閉")
        XCTAssertEqual(manager.workspace(id)?.settings.environment, ["API_URL": "https://example.com"])
    }

    func testRelinkToExistingProjectByDirectorySymlinkOrSubdirectory() throws {
        try withDirectories { dirs in
            let alias = try dirs.symlink("B-link", to: dirs.b)
            let child = try dirs.directory("B/src")
            for input in [dirs.b, alias, child] {
                let fixture = try makeRelinkFixture(dirs, existingB: true)
                let sheet = try openSettings(fixture.manager)
                try changeDirectory(to: input.path, in: sheet)

                let checkbox = try relinkCheckbox(in: sheet)
                XCTAssertFalse(checkbox.isHiddenOrHasHiddenAncestor)
                XCTAssertEqual(checkbox.state, .on)
                XCTAssertEqual(checkbox.title, "改關聯到「專案 B」的 Project")
                XCTAssertEqual(try projectEditor(in: sheet).string, "FROM_B=2")
                try button("儲存", in: sheet).performClick(nil)
                let manager = fixture.manager
                XCTAssertEqual(manager.workspace(fixture.workspace)?.projectID, fixture.bProject)
                XCTAssertEqual(manager.workspace(fixture.workspace)?.workingDirectory, input.path)
                XCTAssertEqual(manager.projects.count, 2)
                XCTAssertEqual(manager.project(fixture.aProject.id), fixture.aProject)
                XCTAssertEqual(try environmentForNewTerminal(in: fixture), ["FROM_B": "2"])
            }
        }
    }

    func testRelinkChoosesLongestMatchingProjectRoot() throws {
        try withDirectories { dirs in
            let fixture = try makeRelinkFixture(dirs, existingB: true)
            let inner = try dirs.directory("B/inner")
            let child = try dirs.directory("B/inner/child")
            let innerWorkspace = try fixture.manager.createWorkspace(
                name: "Inner", workingDirectory: inner.path, linkToProject: true, select: false)
            let sheet = try openSettings(fixture.manager)

            try changeDirectory(to: child.path, in: sheet)
            XCTAssertEqual(try relinkCheckbox(in: sheet).title, "改關聯到「inner」的 Project")
            try button("儲存", in: sheet).performClick(nil)
            XCTAssertEqual(fixture.manager.workspace(fixture.workspace)?.projectID,
                           fixture.manager.workspace(innerWorkspace)?.projectID)
        }
    }

    func testRelinkCanBeDeclinedOrCancelled() throws {
        try withDirectories { dirs in
            let fixture = try makeRelinkFixture(dirs, existingB: false)
            let manager = fixture.manager
            let before = try XCTUnwrap(manager.workspace(fixture.workspace))
            var sheet = try openSettings(manager)
            try changeDirectory(to: dirs.b.path, in: sheet)
            try projectEditor(in: sheet).string = "UNSAVED=1"
            try button("取消", in: sheet).performClick(nil)
            XCTAssertEqual(manager.workspace(fixture.workspace), before)
            XCTAssertEqual(manager.projects, [fixture.aProject])

            sheet = try openSettings(manager)
            try changeDirectory(to: dirs.b.path, in: sheet)
            XCTAssertEqual(try projectEditor(in: sheet).string, "", "關閉 sheet 後丟棄輸入")
            try relinkCheckbox(in: sheet).performClick(nil)
            try button("儲存", in: sheet).performClick(nil)
            XCTAssertEqual(manager.workspace(fixture.workspace)?.workingDirectory, dirs.b.path)
            XCTAssertEqual(manager.workspace(fixture.workspace)?.projectID, fixture.aProject.id)
            XCTAssertEqual(manager.projects, [fixture.aProject])
        }
    }

    func testRelinkWarningUsesProjectMembershipAndRequiresExistingDirectoryAndLink() throws {
        try withDirectories { dirs in
            let fixture = try makeRelinkFixture(dirs, existingB: false)
            let aChild = try dirs.directory("A/src")
            let worktree = try dirs.directory("A.worktrees/task")
            let aAlias = try dirs.symlink("A-link", to: dirs.a)
            for input in [aChild, worktree, aAlias] {
                let sheet = try openSettings(fixture.manager)
                try changeDirectory(to: input.path, in: sheet)
                XCTAssertTrue(try relinkCheckbox(in: sheet).isHiddenOrHasHiddenAncestor, input.path)
                try button("儲存", in: sheet).performClick(nil)
                XCTAssertEqual(fixture.manager.workspace(fixture.workspace)?.projectID, fixture.aProject.id)
            }

            try FileManager.default.removeItem(at: worktree.deletingLastPathComponent())
            let storage = try dirs.directory("worktree-storage/task").deletingLastPathComponent()
            let worktrees = try dirs.symlink("A.worktrees", to: storage)
            let sheet = try openSettings(fixture.manager)
            try changeDirectory(to: worktrees.appendingPathComponent("task").path, in: sheet)
            XCTAssertTrue(try relinkCheckbox(in: sheet).isHiddenOrHasHiddenAncestor)
            try button("儲存", in: sheet).performClick(nil)
            XCTAssertEqual(fixture.manager.workspace(fixture.workspace)?.projectID, fixture.aProject.id)

            let prefix = try dirs.directory("A-other")
            let reopened = try openSettings(fixture.manager)
            try changeDirectory(to: prefix.path, in: reopened)
            XCTAssertFalse(try relinkCheckbox(in: reopened).isHiddenOrHasHiddenAncestor)
            try changeDirectory(to: dirs.root.appendingPathComponent("missing").path, in: reopened)
            XCTAssertTrue(try relinkCheckbox(in: reopened).isHiddenOrHasHiddenAncestor)
            try changeDirectory(to: prefix.path, in: reopened)
            try button("關聯 Project", in: reopened).performClick(nil)
            XCTAssertTrue(try relinkCheckbox(in: reopened).isHiddenOrHasHiddenAncestor)
        }
    }

    func testRelinkRefreshesAfterTypingAndDirectorySelectionAndKeepsManualChoice() throws {
        try withDirectories { dirs in
            let fixture = try makeRelinkFixture(dirs, existingB: false)
            let sheet = try openSettings(fixture.manager)
            let checkbox = try relinkCheckbox(in: sheet)
            XCTAssertTrue(checkbox.isHiddenOrHasHiddenAncestor)

            try changeDirectory(to: dirs.b.path, in: sheet)
            XCTAssertFalse(checkbox.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(checkbox.state, .on)
            try changeDirectory(to: dirs.a.path, in: sheet)
            XCTAssertTrue(checkbox.isHiddenOrHasHiddenAncestor)

            let delegate = try XCTUnwrap(try directoryField(in: sheet).delegate as? WorkspaceSettingsSheet)
            delegate.applyDirectorySelection(dirs.b)
            XCTAssertEqual(try directoryField(in: sheet).stringValue, dirs.b.path)
            XCTAssertFalse(checkbox.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(checkbox.state, .on)
            checkbox.performClick(nil)
            delegate.applyDirectorySelection(dirs.c)
            XCTAssertEqual(checkbox.state, .off)
            delegate.applyDirectorySelection(dirs.a)
            XCTAssertTrue(checkbox.isHiddenOrHasHiddenAncestor)
        }
    }

    func testInitiallyOutsideProjectShowsWarningWithoutSelectingRelink() throws {
        try withDirectories { dirs in
            let fixture = try makeRelinkFixture(dirs, existingB: false)
            let manager = fixture.manager
            var draft = try XCTUnwrap(manager.settingsDraft(for: fixture.workspace))
            draft.workingDirectory = dirs.b.path
            try manager.applySettings(draft, to: fixture.workspace)

            let sheet = try openSettings(manager)
            let checkbox = try relinkCheckbox(in: sheet)
            XCTAssertFalse(checkbox.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(checkbox.state, .off)
            try XCTUnwrap(fields(in: sheet).first).stringValue = "新名稱"
            try button("儲存", in: sheet).performClick(nil)

            XCTAssertEqual(manager.workspace(fixture.workspace)?.name, "新名稱")
            XCTAssertEqual(manager.workspace(fixture.workspace)?.projectID, fixture.aProject.id)
            XCTAssertEqual(manager.projects, [fixture.aProject])
        }
    }

    func testProjectFieldsKeepSeparateDraftsAndValidateOnlySelectedTarget() throws {
        try withDirectories { dirs in
            let fixture = try makeRelinkFixture(dirs, existingB: true)
            let bChild = try dirs.directory("B/src")
            let sheet = try openSettings(fixture.manager)
            let editor = try projectEditor(in: sheet)
            let name = try projectNameField(in: sheet)
            let checkbox = try relinkCheckbox(in: sheet)
            XCTAssertTrue(visibleText(in: sheet, contains: "也被「A 共用」使用"))
            name.stringValue = "A 草稿"
            editor.string = "A_INVALID"

            try changeDirectory(to: dirs.b.path, in: sheet)
            XCTAssertEqual(name.stringValue, "專案 B")
            XCTAssertEqual(editor.string, "FROM_B=2")
            XCTAssertTrue(visibleText(in: sheet, contains: "也被「B 共用」使用"))
            name.stringValue = "B 草稿"
            editor.string = "B_INVALID"

            checkbox.performClick(nil)
            XCTAssertEqual(name.stringValue, "A 草稿")
            XCTAssertEqual(editor.string, "A_INVALID")
            XCTAssertTrue(visibleText(in: sheet, contains: "也被「A 共用」使用"))
            checkbox.performClick(nil)
            try changeDirectory(to: bChild.path, in: sheet)
            XCTAssertEqual(name.stringValue, "B 草稿")
            XCTAssertEqual(editor.string, "B_INVALID")

            try changeDirectory(to: dirs.c.path, in: sheet)
            XCTAssertEqual(name.stringValue, "C")
            XCTAssertEqual(editor.string, "")
            XCTAssertFalse(visibleText(in: sheet, contains: "也被「"))
            name.stringValue = "C 草稿"
            editor.string = "C_INVALID"
            try changeDirectory(to: dirs.b.path, in: sheet)
            XCTAssertEqual(name.stringValue, "B 草稿")
            XCTAssertEqual(editor.string, "B_INVALID")

            let manager = fixture.manager
            let projectsBefore = manager.projects
            let workspaceBefore = manager.workspace(fixture.workspace)
            try button("儲存", in: sheet).performClick(nil)
            XCTAssertTrue(controller?.window?.attachedSheet === sheet)
            XCTAssertTrue(visibleText(in: sheet, contains: "第 1 行"))
            XCTAssertEqual(manager.projects, projectsBefore)
            XCTAssertEqual(manager.workspace(fixture.workspace), workspaceBefore)

            editor.string = "FROM_B=edited"
            try button("儲存", in: sheet).performClick(nil)
            XCTAssertNil(controller?.window?.attachedSheet)
            XCTAssertEqual(manager.workspace(fixture.workspace)?.projectID, fixture.bProject)
            XCTAssertEqual(manager.project(fixture.bProject)?.name, "B 草稿")
            XCTAssertEqual(manager.project(fixture.bProject)?.environment, ["FROM_B": "edited"])
            XCTAssertEqual(manager.project(fixture.aProject.id), fixture.aProject)
            XCTAssertEqual(manager.projects.count, 2)
        }
    }

    func testTaskWorkspaceCannotRelinkFromMainWindowOrSidebar() throws {
        try withDirectories { dirs in
            for openFromSidebar in [false, true] {
                let manager = makeManager()
                let id = try manager.createWorkspace(name: "任務", workingDirectory: dirs.a.path, linkToProject: true)
                let project = try XCTUnwrap(manager.project(manager.workspace(id)?.projectID))
                let task = taskRecord(for: id, root: dirs.a.path, worktree: dirs.a.path)
                let tasks = makeTasks(manager, records: [task])
                let controller = makeController(manager, tasks: tasks)
                let window = try XCTUnwrap(controller.window)
                if openFromSidebar {
                    let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
                    let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? WorkspaceSidebarViewController)
                    let table = try XCTUnwrap(descendants(of: NSTableView.self, in: sidebar.view).first)
                    let menu = try XCTUnwrap(table.menu)
                    sidebar.prepareContextMenu(menu, forRow: 0)
                    let item = try XCTUnwrap(menu.items.first { $0.title == "Workspace 設定…" })
                    XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
                } else {
                    controller.editWorkspaceSettings(nil)
                }
                let sheet = try XCTUnwrap(window.attachedSheet)
                try changeDirectory(to: dirs.b.path, in: sheet)
                XCTAssertTrue(try relinkCheckbox(in: sheet).isHiddenOrHasHiddenAncestor)
                XCTAssertFalse(visibleText(in: sheet, contains: "工作目錄不在 Project"))
                try button("儲存", in: sheet).performClick(nil)

                XCTAssertNil(window.attachedSheet)
                XCTAssertEqual(manager.workspace(id)?.workingDirectory, dirs.b.path)
                XCTAssertEqual(manager.workspace(id)?.projectID, project.id)
                XCTAssertEqual(manager.projects, [project])
            }
        }
    }

    func testRelinkOnlyBackfillsTasksWhenCreatingProjectEvenThroughSymlink() throws {
        try withDirectories { dirs in
            let alias = try dirs.symlink("B-link", to: dirs.b)
            let bWorktree = try dirs.directory("B.worktrees/task")
            let cWorktree = try dirs.directory("C.worktrees/task")
            for (input, existingB) in [(dirs.b, false), (alias, false), (dirs.b, true)] {
                let fixture = try makeRelinkFixture(dirs, existingB: existingB)
                let manager = fixture.manager
                let bTask = try manager.createWorkspace(
                    name: "B 任務", workingDirectory: bWorktree.path, linkToProject: false, select: false)
                let cTask = try manager.createWorkspace(
                    name: "C 任務", workingDirectory: cWorktree.path, linkToProject: false, select: false)
                let tasks = makeTasks(manager, records: [
                    taskRecord(for: bTask, root: WorkspaceManager.canonicalPath(dirs.b.path), worktree: bWorktree.path),
                    taskRecord(for: cTask, root: WorkspaceManager.canonicalPath(dirs.c.path), worktree: cWorktree.path),
                ])
                let sheet = try openSettings(manager, tasks: tasks)
                try changeDirectory(to: input.path, in: sheet)
                XCTAssertEqual(try relinkCheckbox(in: sheet).state, .on)
                if !existingB {
                    XCTAssertEqual(try projectNameField(in: sheet).stringValue, input.lastPathComponent)
                }
                try projectEditor(in: sheet).string = "CHECK_VALUE=from-b"
                try button("儲存", in: sheet).performClick(nil)

                XCTAssertNil(controller?.window?.attachedSheet)
                let bProject = try XCTUnwrap(manager.project(forRepository: dirs.b.path))
                XCTAssertEqual(manager.workspace(fixture.workspace)?.projectID, bProject.id)
                XCTAssertEqual(manager.projects.count, 2)
                XCTAssertEqual(manager.project(fixture.aProject.id), fixture.aProject)
                XCTAssertEqual(try environmentForNewTerminal(in: fixture), ["CHECK_VALUE": "from-b"])
                XCTAssertEqual(manager.workspace(bTask)?.projectID, existingB ? nil : bProject.id, input.path)
                XCTAssertEqual(manager.checkEnvironment(forWorkspace: bTask), existingB ? [:] : ["CHECK_VALUE": "from-b"], input.path)
                XCTAssertNil(manager.workspace(cTask)?.projectID)
                XCTAssertEqual(manager.checkEnvironment(forWorkspace: cTask), [:])
            }
        }
    }

    func testRelinkBackfillPreservesTaskAlreadyLinkedToAnotherProject() throws {
        try withDirectories { dirs in
            let fixture = try makeRelinkFixture(dirs, existingB: false)
            let manager = fixture.manager
            let unlinkedDirectory = try dirs.directory("B.worktrees/unlinked")
            let linkedDirectory = try dirs.directory("B.worktrees/linked")
            let unlinked = try manager.createWorkspace(
                name: "尚未關聯的任務", workingDirectory: unlinkedDirectory.path, linkToProject: false, select: false)
            let linked = try manager.createWorkspace(
                name: "已關聯 A 的任務", workingDirectory: linkedDirectory.path, linkToProject: false, select: false,
                projectID: fixture.aProject.id)
            let repository = WorkspaceManager.canonicalPath(dirs.b.path)
            let tasks = makeTasks(manager, records: [
                taskRecord(for: unlinked, root: repository, worktree: unlinkedDirectory.path),
                taskRecord(for: linked, root: repository, worktree: linkedDirectory.path),
            ])
            let sheet = try openSettings(manager, tasks: tasks)
            try changeDirectory(to: dirs.b.path, in: sheet)
            try projectEditor(in: sheet).string = "FROM_B=2"
            try button("儲存", in: sheet).performClick(nil)

            XCTAssertNil(controller?.window?.attachedSheet)
            let bProject = try XCTUnwrap(manager.project(forRepository: dirs.b.path))
            XCTAssertEqual(manager.workspace(fixture.workspace)?.projectID, bProject.id)
            XCTAssertEqual(manager.workspace(unlinked)?.projectID, bProject.id)
            XCTAssertEqual(manager.checkEnvironment(forWorkspace: unlinked), ["FROM_B": "2"])
            XCTAssertEqual(manager.workspace(linked)?.projectID, fixture.aProject.id)
            XCTAssertEqual(manager.checkEnvironment(forWorkspace: linked), ["FROM_A": "1"])
        }
    }

    func testRelinkSaveRejectsProjectCreatedAfterTargetWasSelected() throws {
        try withDirectories { dirs in
            let alias = try dirs.symlink("B-link", to: dirs.b)
            for input in [dirs.b, alias] {
                let fixture = try makeRelinkFixture(dirs, existingB: false)
                let manager = fixture.manager
                let sheet = try openSettings(manager)
                try changeDirectory(to: input.path, in: sheet)
                XCTAssertEqual(try relinkCheckbox(in: sheet).state, .on)
                XCTAssertNil(manager.project(forRepository: dirs.b.path))
                try projectNameField(in: sheet).stringValue = "設定畫面草稿"
                try projectEditor(in: sheet).string = "FROM_DRAFT=2"

                let other = try manager.createWorkspace(
                    name: "另一個 Workspace", workingDirectory: dirs.b.path, linkToProject: true, select: false)
                var otherDraft = try XCTUnwrap(manager.settingsDraft(for: other))
                otherDraft.project = ProjectSettingsDraft(name: "別處建立的 B", environment: ["FROM_B": "1"])
                try manager.applySettings(otherDraft, to: other)
                let projectsBefore = manager.projects
                let workspacesBefore = manager.workspaces
                try button("儲存", in: sheet).performClick(nil)

                XCTAssertTrue(controller?.window?.attachedSheet === sheet)
                XCTAssertTrue(visibleText(in: sheet, contains: "要改關聯的 Project 已變動"))
                XCTAssertEqual(manager.workspaces, workspacesBefore)
                XCTAssertEqual(manager.projects, projectsBefore)
                try button("取消", in: sheet).performClick(nil)
            }
        }
    }

    func testLongRelinkWarningFitsSheetInBothAppearances() throws {
        try withDirectories { dirs in
            let longComponent = String(repeating: "workspace-directory-", count: 4)
            let longRoot = try dirs.directory("\(longComponent)/\(longComponent)/原本的專案")
            let manager = makeManager()
            _ = try manager.createWorkspace(name: "長路徑", workingDirectory: longRoot.path, linkToProject: true)
            let sheet = try openSettings(manager)
            try changeDirectory(to: dirs.b.path, in: sheet)
            let root = try XCTUnwrap(sheet.contentView)
            let grid = try XCTUnwrap(descendants(of: NSGridView.self, in: root).first)
            let warning = try XCTUnwrap(labels(in: sheet).first { $0.stringValue.hasPrefix("工作目錄不在 Project") })
            let note = try XCTUnwrap(labels(in: sheet).first { $0.stringValue.hasPrefix("已開啟的終端機") })
            XCTAssertTrue(warning.stringValue.contains(longRoot.lastPathComponent))
            let views: [NSView] = [warning, try relinkCheckbox(in: sheet), note, try projectNameField(in: sheet),
                                   try XCTUnwrap(projectEditor(in: sheet).enclosingScrollView)]
            let backdrop = ScreenshotBackground(frame: root.bounds)
            sheet.makeFirstResponder(nil)
            sheet.contentView = backdrop
            root.frame = backdrop.bounds
            backdrop.addSubview(root)

            for (suffix, appearanceName) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
                sheet.appearance = appearance
                root.layoutSubtreeIfNeeded()
                let frames = views.map { $0.convert($0.bounds, to: root) }
                for (index, frame) in frames.enumerated() {
                    XCTAssertFalse(frame.isEmpty)
                    XCTAssertTrue(root.bounds.contains(frame))
                    XCTAssertGreaterThanOrEqual(root.bounds.maxX - frame.maxX, 19.5, "欄位 \(index + 1) 的右側留白")
                    XCTAssertFalse(frames.dropFirst(index + 1).contains { frame.intersects($0) })
                }
                XCTAssertGreaterThan(warning.frame.height, warning.font?.pointSize ?? 11)
                XCTAssertEqual(root.bounds.maxX - grid.convert(grid.bounds, to: root).maxX, 20, accuracy: 0.5)
                try capture(backdrop, appearance: appearance, filename: "project-relink-\(suffix).png")
            }
        }
    }

    // MARK: - 輔助

    private struct Directories {
        let root: URL
        let a: URL
        let b: URL
        let c: URL

        func directory(_ path: String) throws -> URL {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        func symlink(_ path: String, to target: URL) throws -> URL {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
            return url
        }
    }

    private func withDirectories(_ run: (Directories) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = ["A", "B", "C"].map { root.appendingPathComponent($0) }
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        try run(Directories(root: root, a: folders[0], b: folders[1], c: folders[2]))
    }

    private struct RelinkFixture {
        let manager: WorkspaceManager
        let engine: FakeTerminalEngine
        let workspace: WorkspaceID
        let aProject: ProjectModel
        let bProject: ProjectID?
    }

    private func makeManager(engine: FakeTerminalEngine = FakeTerminalEngine()) -> WorkspaceManager {
        WorkspaceManager(document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine),
                         autosaver: nil, locateConversation: { _ in nil })
    }

    private func makeRelinkFixture(_ dirs: Directories, existingB: Bool) throws -> RelinkFixture {
        let engine = FakeTerminalEngine()
        let manager = makeManager(engine: engine)
        let id = try manager.createWorkspace(name: "Workspace", workingDirectory: dirs.a.path, linkToProject: true)
        _ = try manager.createWorkspace(name: "A 共用", workingDirectory: dirs.a.path, linkToProject: true, select: false)
        var a = try XCTUnwrap(manager.settingsDraft(for: id))
        a.project = ProjectSettingsDraft(name: "專案 A", environment: ["FROM_A": "1"])
        try manager.applySettings(a, to: id)
        let aProject = try XCTUnwrap(manager.project(manager.workspace(id)?.projectID))
        var bProject: ProjectID?
        if existingB {
            let b = try manager.createWorkspace(name: "B 共用", workingDirectory: dirs.b.path, linkToProject: true, select: false)
            var draft = try XCTUnwrap(manager.settingsDraft(for: b))
            draft.project = ProjectSettingsDraft(name: "專案 B", environment: ["FROM_B": "2"])
            try manager.applySettings(draft, to: b)
            bProject = try XCTUnwrap(manager.workspace(b)?.projectID)
        }
        return RelinkFixture(manager: manager, engine: engine, workspace: id, aProject: aProject, bProject: bProject)
    }

    private func environmentForNewTerminal(in fixture: RelinkFixture) throws -> [String: String] {
        let pane = try XCTUnwrap(fixture.manager.workspace(fixture.workspace)?.selectedTab?.activePaneID)
        let before = fixture.engine.createdSessions.count
        fixture.manager.split(pane, placement: .right, in: fixture.workspace)
        XCTAssertEqual(fixture.engine.createdSessions.count, before + 1)
        return try XCTUnwrap(fixture.engine.createdSessions.last).configuration.environment
    }

    private func taskRecord(for workspace: WorkspaceID, root: String, worktree: String) -> TaskModel {
        TaskModel(id: TaskID(), name: "任務", prompt: "", repositoryRoot: root, baseBranch: "main",
                  baseCommit: "abc123", branch: "task/example", worktreePath: worktree,
                  workspaceID: workspace, state: .working, createdAt: Date())
    }

    private func makeTasks(_ manager: WorkspaceManager, records: [TaskModel]) -> TaskManager {
        TaskManager(workspaces: manager, git: TaskGitCLI(), document: TaskDocument(tasks: records), save: { _ in })
    }

    private func makeController(_ manager: WorkspaceManager, tasks: TaskManager?) -> MainWindowController {
        controller?.window?.orderOut(nil)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, tasks: tasks,
            logRoot: TestCheckLogs.root, gitLab: issueList.gitLab, gitHub: issueList.gitHub,
            scopeResolver: issueList.scopeResolver)
        self.controller = controller
        return controller
    }

    private func openSettings(_ manager: WorkspaceManager, tasks: TaskManager? = nil) throws -> NSWindow {
        let controller = makeController(manager, tasks: tasks)
        controller.editWorkspaceSettings(nil)
        return try XCTUnwrap(controller.window?.attachedSheet)
    }

    private func fields(in sheet: NSWindow) -> [NSTextField] {
        descendants(of: NSTextField.self, in: sheet.contentView).filter(\.isEditable)
    }

    private func directoryField(in sheet: NSWindow) throws -> NSTextField {
        try XCTUnwrap(fields(in: sheet).dropFirst().first)
    }

    private func projectNameField(in sheet: NSWindow) throws -> NSTextField {
        try XCTUnwrap(fields(in: sheet).last)
    }

    private func changeDirectory(to path: String, in sheet: NSWindow) throws {
        let field = try directoryField(in: sheet)
        field.stringValue = path
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
    }

    private func relinkCheckbox(in sheet: NSWindow) throws -> NSButton {
        try XCTUnwrap(descendants(of: NSButton.self, in: sheet.contentView).first {
            $0.action == NSSelectorFromString("relinkChoiceChanged")
        })
    }

    private func projectEditor(in sheet: NSWindow) throws -> NSTextView {
        try XCTUnwrap(descendants(of: NSTextView.self, in: sheet.contentView).last { !$0.isFieldEditor })
    }

    private func visibleText(in sheet: NSWindow, contains fragment: String) -> Bool {
        labels(in: sheet).contains { !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.contains(fragment) }
    }

    private final class ScreenshotBackground: NSView {
        override var isOpaque: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(rect: dirtyRect).fill()
        }
    }

    private func capture(_ root: NSView, appearance: NSAppearance, filename: String) throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(ceil(root.bounds.width * 2)), pixelsHigh: Int(ceil(root.bounds.height * 2)),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = root.bounds.size
        appearance.performAsCurrentDrawingAppearance { root.cacheDisplay(in: root.bounds, to: bitmap) }
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = filename
        attachment.lifetime = .keepAlways
        add(attachment)
        if let path = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"], !path.isEmpty {
            try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(filename), options: .atomic)
        }
    }

    private func returnKeyEvent(in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }

    private func button(_ title: String, in sheet: NSWindow) throws -> NSButton {
        try XCTUnwrap(descendants(of: NSButton.self, in: sheet.contentView).first { $0.title == title })
    }

    private func labels(in sheet: NSWindow) -> [NSTextField] {
        descendants(of: NSTextField.self, in: sheet.contentView).filter { !$0.isEditable }
    }
}
