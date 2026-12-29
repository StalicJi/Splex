import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotSheetTests: XCTestCase {
    func testNewBotSheetTabOrderAndAvatarSelectionUseKeyboardEvents() throws {
        let f = try BotCenterFixture()
        let host = try botTestWindow(center: f.center, projects: [
            ProjectModel(id: f.projectID, name: "模擬專案", rootDirectory: f.directory.url.path),
        ])
        host.window.orderFront(nil)
        host.controller.newBot(nil)
        let sheet = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotConfigurationSheet)
        let window = try XCTUnwrap(sheet.window)

        func press(_ code: UInt16, _ text: String, flags: NSEvent.ModifierFlags = []) throws {
            window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
        }
        let choices = avatarButtons(in: sheet)
        let square = try XCTUnwrap(choices.first { $0.accessibilityLabel() == "方頭機器人" })
        let visor = try XCTUnwrap(choices.first { $0.accessibilityLabel() == "面罩機器人" })
        waitUntil("新增表單聚焦名字") { sheet.name.currentEditor() != nil }
        try press(48, "\t")
        XCTAssertTrue(window.firstResponder === sheet.responsibility)
        try press(48, "\t")
        XCTAssertTrue(window.firstResponder === square)
        try press(124, "\u{F703}", flags: [.numericPad, .function])
        XCTAssertTrue(window.firstResponder === visor)
        let development = try XCTUnwrap(choices.first { $0.accessibilityLabel() == "開發圖示" })
        try press(125, "\u{F701}", flags: [.numericPad, .function])
        XCTAssertTrue(window.firstResponder === development)
        try press(126, "\u{F700}", flags: [.numericPad, .function])
        XCTAssertTrue(window.firstResponder === visor)
        XCTAssertEqual(square.state, .on)
        try press(49, " ")
        XCTAssertEqual(visor.state, .on)
        try press(48, "\t")
        XCTAssertTrue(window.firstResponder === sheet.agent)
        try press(48, "\u{19}", flags: .shift)
        XCTAssertTrue(window.firstResponder === visor)
        try press(48, "\t")
        try press(48, "\t")
        XCTAssertTrue(window.firstResponder === sheet.project)
        try press(48, "\t")
        XCTAssertTrue(window.firstResponder === (try botButton("取消", in: window.contentView)))
        try press(48, "\t")
        XCTAssertTrue(window.firstResponder === sheet.save)
        try press(48, "\t")
        XCTAssertTrue(window.firstResponder === sheet.name.currentEditor())
        try press(48, "\u{19}", flags: .shift)
        XCTAssertTrue(window.firstResponder === sheet.save)
        sheet.name.stringValue = "鍵盤選頭像"
        sheet.save.performClick(nil)
        XCTAssertEqual(f.center.bots.first?.avatar, .visor)
    }

    func testMarkedNameAndResponsibilityKeepFocusForCompositionKeys() throws {
        let f = try BotCenterFixture()
        let host = try botTestWindow(center: f.center, projects: [
            ProjectModel(id: f.projectID, name: "模擬專案", rootDirectory: f.directory.url.path),
        ])
        host.window.orderFront(nil)
        host.controller.newBot(nil)
        let sheet = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotConfigurationSheet)
        let window = try XCTUnwrap(sheet.window)
        waitUntil("新增表單聚焦名字") { sheet.name.currentEditor() != nil }

        let keys: [(String, UInt16, String, NSEvent.ModifierFlags)] = [
            ("Tab", 48, "\t", []), ("Shift+Tab", 48, "\u{19}", .shift), ("空白", 49, " ", []),
            ("左", 123, "\u{F702}", [.numericPad, .function]), ("右", 124, "\u{F703}", [.numericPad, .function]),
            ("下", 125, "\u{F701}", [.numericPad, .function]), ("上", 126, "\u{F700}", [.numericPad, .function]),
        ]
        for (field, control): (String, NSView) in [("名字", sheet.name), ("職責", sheet.responsibility)] {
            for (key, code, text, flags) in keys {
                XCTAssertTrue(window.makeFirstResponder(control))
                let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
                editor.setMarkedText("ㄓ", selectedRange: NSRange(location: 1, length: 0),
                                     replacementRange: NSRange(location: NSNotFound, length: 0))
                XCTAssertTrue(editor.hasMarkedText(), "\(field)正在組字")
                window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: text,
                    charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
                XCTAssertTrue(window.firstResponder === editor, "\(field)組字時按 \(key)")
                editor.unmarkText()
            }
        }
    }

    func testAvatarOutlineFitsItsDrawingContainer() throws {
        let f = try BotCenterFixture()
        let sheet = BotConfigurationSheet(bot: nil, projects: [], save: f.center.create)
        let content = try XCTUnwrap(sheet.window?.contentView)
        let choices = avatarButtons(in: sheet)

        func visibleOutline(in view: NSView) -> CAShapeLayer? {
            if let outline = view.layer?.sublayers?.compactMap({ $0 as? CAShapeLayer }).first(where: {
                !$0.isHidden && $0.lineWidth == 2 && $0.path != nil
            }) { return outline }
            return view.subviews.lazy.compactMap(visibleOutline).first
        }

        for choice in choices {
            choice.performClick(nil)
            content.layoutSubtreeIfNeeded()
            let outline = try XCTUnwrap(visibleOutline(in: content))
            let stroke = try XCTUnwrap(outline.path).boundingBoxOfPath.insetBy(dx: -1, dy: -1)
            XCTAssertTrue(outline.bounds.contains(stroke), "\(choice.accessibilityLabel() ?? "")外框超出繪製範圍")
            let container = try XCTUnwrap(outline.superlayer)
            XCTAssertTrue(container.bounds.contains(outline.convert(stroke, to: container)))
            XCTAssertEqual(stroke.size, NSSize(width: 46, height: 46))
            XCTAssertEqual(choice.bounds.size, NSSize(width: 40, height: 40))
        }
        let frames = choices.map { $0.convert($0.bounds, to: content) }
        XCTAssertEqual(frames[1].minX - frames[0].maxX, Spacing.tight)
        XCTAssertEqual(abs(frames[8].minY - frames[0].minY) - frames[0].height, Spacing.tight)
    }

    func testLightAvatarSelectionOutlineContrastsWithItsSurroundingSurface() throws {
        let f = try BotCenterFixture()
        let form = BotConfigurationSheet(bot: nil, projects: [], save: f.center.create)
        let window = try XCTUnwrap(form.window)
        window.appearance = try XCTUnwrap(NSAppearance(named: .aqua))
        let content = try XCTUnwrap(window.contentView)
        for choice in avatarButtons(in: form) {
            choice.performClick(nil)
            let image = try botBitmap(content, scale: 2)
            let rect = choice.convert(choice.bounds, to: content)
            let y = image.pixelsHigh - 1 - Int(2 * rect.midY)
            func pixel(_ dx: Int) throws -> NSColor {
                try XCTUnwrap(image.colorAt(x: Int(2 * rect.minX) + dx, y: y))
            }
            let outline = try pixel(-4)
            XCTAssertGreaterThanOrEqual(outline.contrastRatio(with: try pixel(-1)), 3, choice.accessibilityLabel() ?? "")
        }
    }

    func testAvatarOnlyEditRefreshesSameWindowWhileProviderIsLocked() async throws {
        let f = try BotCenterFixture()
        let bot = try f.createBot("小組負責人")
        let peer = try f.createBot("小組開發者")
        try f.center.insertGroup(.init(id: BotGroupID(), name: "測試小組", leadID: bot.id, developerID: peer.id,
                                       projectID: f.projectID))
        let host = try botTestWindow(center: f.center, projects: [
            ProjectModel(id: f.projectID, name: "原專案", rootDirectory: f.directory.url.path),
        ])
        let sidebar = try XCTUnwrap(botViews(BotSidebarView.self, in: host.window.contentView).first)
        func botRow() throws -> NSButton {
            try XCTUnwrap(botViews(NSButton.self, in: sidebar).first {
                $0.accessibilityLabel()?.hasPrefix(bot.name + "，") == true
            })
        }
        try botRow().performClick(nil)
        let chat = try XCTUnwrap(host.controller.botChat)
        chat.composer.string = "檢查模擬資料"
        chat.textDidChange(Notification(name: NSText.didChangeNotification))
        chat.sendButton.performClick(nil)
        let runner = try await f.runner(0)
        defer { runner.finish(.stopped) }

        try botButton("編輯", in: chat).performClick(nil)
        let sheet = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotConfigurationSheet)
        let choices = avatarButtons(in: sheet)
        XCTAssertEqual(choices.count, 12)
        XCTAssertEqual(Set(choices.compactMap { $0.accessibilityLabel() }).count, 12)
        let disabled = try XCTUnwrap(choices.first { $0.accessibilityLabel() == peer.avatar.spokenName })
        XCTAssertFalse(disabled.isEnabled)
        XCTAssertEqual(disabled.toolTip, "小組開發者正在使用")
        XCTAssertFalse(sheet.agent.isEnabled || sheet.project.isEnabled)

        let testing = try XCTUnwrap(choices.first { $0.accessibilityLabel() == "測試圖示" })
        XCTAssertTrue(try XCTUnwrap(sheet.window).makeFirstResponder(testing))
        testing.performClick(nil)
        XCTAssertEqual(testing.accessibilityValue() as? String, "已選取")
        XCTAssertEqual(choices.filter { $0.state == .on }.count, 1)
        var occupied = peer.configuration
        occupied.avatar = .testing
        try f.center.edit(peer.id, configuration: occupied)
        sheet.save.performClick(nil)
        XCTAssertTrue(sheet.error.stringValue.contains("小組開發者正在使用"))
        try f.center.edit(peer.id, configuration: peer.configuration)
        sheet.save.performClick(nil)
        let refreshed = await botEventually {
            let inspector = self.botViews(BotInspectorView.self, in: host.window.contentView).first
            return (try? self.botViews(BotAvatar.self, in: botRow()).map(\.style)) == [.testing]
                && self.botViews(BotAvatar.self, in: chat.history.documentView).map(\.style) == [.testing]
                && self.botViews(BotAvatar.self, in: inspector).map(\.style) == [.testing]
        }
        XCTAssertTrue(refreshed)
        XCTAssertTrue(host.controller.botChat === chat)
        XCTAssertEqual(f.makeCenter().bots.first?.configuration.avatar, .testing)

        waitUntil("表單關閉", timeout: 2) { host.window.attachedSheet == nil }
        try botButton("編輯", in: chat).performClick(nil)
        let rename = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotConfigurationSheet)
        rename.name.stringValue = "改名後"
        rename.save.performClick(nil)
        XCTAssertEqual(f.center.bots.first?.name, "改名後")
        XCTAssertEqual(f.center.bots.first?.avatar, .testing)
    }

    func testCreationPreviewDoesNotReserveAvatarAndExplicitChoicePersists() async throws {
        let f = try BotCenterFixture()
        let host = try botTestWindow(center: f.center, projects: [
            ProjectModel(id: f.projectID, name: "模擬專案", rootDirectory: f.directory.url.path),
        ])
        host.controller.newBot(nil)
        let first = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotConfigurationSheet)
        XCTAssertEqual(avatarButtons(in: first).first { $0.state == .on }?.accessibilityLabel(), "方頭機器人")
        _ = try f.createBot("先用掉預覽頭像")
        first.name.stringValue = "照自動配"
        first.save.performClick(nil)
        XCTAssertEqual(first.savedBot?.configuration.avatar, .visor)
        waitUntil("表單關閉", timeout: 2) { host.window.attachedSheet == nil }

        host.controller.newBot(nil)
        let second = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotConfigurationSheet)
        try XCTUnwrap(avatarButtons(in: second).first { $0.accessibilityLabel() == "測試圖示" }).performClick(nil)
        second.name.stringValue = "自選頭像"
        second.save.performClick(nil)
        XCTAssertEqual(f.makeCenter().bots.last?.configuration.avatar, .testing)
    }

    private func avatarButtons(in sheet: BotConfigurationSheet) -> [NSButton] {
        let names = Set(BotAvatarStyle.allCases.map(\.spokenName))
        return botViews(NSButton.self, in: sheet.window?.contentView).filter {
            $0.accessibilityLabel().map(names.contains) == true
        }
    }

    func testCreateValidatesNameShowsAgentPrivacyAndOpensChat() async throws {
        let fixture = try BotCenterFixture()
        try fixture.createBot("現有 Bot")
        let secondProjectID = ProjectID()
        let host = try botTestWindow(center: fixture.center, projects: [
            ProjectModel(id: fixture.projectID, name: "專案一", rootDirectory: fixture.directory.url.path),
            ProjectModel(id: secondProjectID, name: "專案二", rootDirectory: "/work/2"),
        ])
        host.controller.newBot(nil)
        let panel = try XCTUnwrap(host.window.attachedSheet)
        let sheet = try XCTUnwrap(panel.windowController as? BotConfigurationSheet)
        XCTAssertEqual(sheet.project.itemTitles, ["專案一", "專案二"])
        XCTAssertTrue(sheet.privacy.stringValue.contains("Anthropic"))
        sheet.agent.selectItem(at: 1)
        sheet.updatePrivacy()
        XCTAssertEqual(sheet.privacy.stringValue, "對話會傳給 OpenAI，使用你的訂閱額度。它不能改檔，但讀得到你電腦上的其他檔案。")
        for (name, error) in [(" ", BotActionError.emptyName), ("現有 Bot", .duplicateName)] {
            sheet.name.stringValue = name
            sheet.saveSheet()
            XCTAssertEqual(sheet.nameError.stringValue, error.localizedDescription)
            XCTAssertFalse(sheet.nameError.isHidden)
            XCTAssertEqual(fixture.center.bots.count, 1)
            XCTAssertTrue(host.window.attachedSheet === panel)
        }
        sheet.name.stringValue = "模擬助理"
        sheet.responsibility.string = "核對資料"
        sheet.project.selectItem(at: 1)
        sheet.saveSheet()
        let created = try XCTUnwrap(fixture.center.bots.last)
        XCTAssertEqual(created.projectID, secondProjectID)
        XCTAssertEqual(created.agent, .codex)
        XCTAssertEqual(created.responsibility, "核對資料")
        let id = created.id
        let opened = await botEventually { host.controller.botChat?.botID == id }
        XCTAssertTrue(opened)
        let sidebar = try XCTUnwrap(botViews(BotSidebarView.self, in: host.window.contentView).first)
        XCTAssertTrue(botViews(NSButton.self, in: sidebar).contains { $0.accessibilityLabel()?.contains("模擬助理") == true })
        XCTAssertTrue(host.window.firstResponder === host.controller.botChat?.composer)
    }

    func testNoProjectExplainsHowToEnableCreation() throws {
        let fixture = try BotCenterFixture()
        let host = try botTestWindow(center: fixture.center)
        host.controller.newBot(nil)
        let sheet = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotConfigurationSheet)
        XCTAssertFalse(sheet.save.isEnabled)
        XCTAssertEqual(sheet.projectError.stringValue, "請先建立 Workspace 並關聯 Project。")
        sheet.saveSheet()
        XCTAssertTrue(fixture.center.bots.isEmpty)
    }

    func testMemoryEditAndCancelChangeInspectorAndNextPrompt() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let host = try botTestWindow(center: fixture.center)
        host.controller.showBot(bot.id)
        try fixture.center.send("記住", to: bot.id)
        try await fixture.runner(0).reply("好", remember: "原本的記憶")
        let stored = await botEventually { fixture.center.bots.first?.memory == "原本的記憶" }
        XCTAssertTrue(stored)
        let chat = try XCTUnwrap(host.controller.botChat)
        XCTAssertTrue(botViews(NSTextField.self, in: chat.history.documentView).contains { $0.stringValue == "已加到記憶" })
        let panel = try XCTUnwrap(botViews(BotInspectorView.self, in: host.window.contentView).first)
        try botButton("查看與修改…", in: panel).performClick(nil)
        let sheet = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotMemorySheet)
        XCTAssertEqual(sheet.textView.string, "原本的記憶")
        sheet.textView.string = "改過的記憶"
        sheet.textDidChange(Notification(name: NSText.didChangeNotification))
        XCTAssertTrue(sheet.countLabel.stringValue.hasPrefix("5 / "))
        sheet.saveSheet()
        let closed = await botEventually { host.window.attachedSheet == nil }
        XCTAssertTrue(closed)
        XCTAssertTrue(botViews(NSTextField.self, in: panel).contains { $0.stringValue == "改過的記憶" })

        host.controller.editBotMemory(nil)
        let cancelled = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotMemorySheet)
        cancelled.textView.string = "不要存這次"
        cancelled.cancelSheet()
        try fixture.center.send("下一輪", to: bot.id)
        let runner = try await fixture.runner(1)
        defer { runner.finish(.stopped) }
        XCTAssertTrue(runner.request?.prompt.contains("改過的記憶") == true)
        XCTAssertFalse(runner.request?.prompt.contains("不要存這次") == true)
        XCTAssertFalse(runner.request?.prompt.contains("原本的記憶") == true)
    }
}

extension BotSheetTests {
    func testAllBotMutationsShowSaveFailureEvenWithConversationClosed() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let host = try botTestWindow(center: fixture.center, projects: [
            ProjectModel(id: fixture.projectID, name: "模擬專案", rootDirectory: fixture.directory.url.path),
        ])
        let path = fixture.repository.fileURL
        try FileManager.default.moveItem(at: path, to: path.appendingPathExtension("original"))
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)

        func checkAndDismissWarning(_ action: String) async {
            let reason = fixture.center.persistenceError ?? ""
            XCTAssertTrue(reason.contains("無法儲存 bots.json"))
            let showsReason = await botEventually {
                self.botViews(NSTextField.self, in: host.window.attachedSheet?.contentView).contains {
                    $0.stringValue.contains(reason)
                }
            }
            XCTAssertTrue(showsReason, "\(action)後應用提示視窗顯示存檔原因")
            if let alert = host.window.attachedSheet { host.window.endSheet(alert) }
        }

        let list = try XCTUnwrap(botViews(BotSidebarView.self, in: host.window.contentView).first)
        let row = try XCTUnwrap(botViews(NSButton.self, in: list).first { $0.menu != nil })
        let context = try XCTUnwrap(row.menu)
        context.performActionForItem(at: 0)
        let edit = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotConfigurationSheet)
        edit.name.stringValue = "已編輯"
        edit.saveSheet()
        await checkAndDismissWarning("編輯")
        XCTAssertNil(host.controller.botChat?.botID)

        host.controller.newBot(nil)
        let create = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotConfigurationSheet)
        create.name.stringValue = "新 Bot"
        create.saveSheet()
        await checkAndDismissWarning("新增")

        host.controller.showBot(bot.id)
        host.controller.editBotMemory(nil)
        let memory = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotMemorySheet)
        memory.textView.string = "模擬記憶"
        memory.saveSheet()
        await checkAndDismissWarning("改記憶")

        host.controller.toggleBot(nil)
        let currentRow = try XCTUnwrap(botViews(NSButton.self, in: list).first { $0.menu != nil })
        currentRow.menu?.performActionForItem(at: 1)
        let confirmation = try XCTUnwrap(host.window.attachedSheet)
        try botButton("刪除", in: confirmation.contentView).performClick(nil)
        await checkAndDismissWarning("刪除")
        XCTAssertNil(host.controller.botChat?.botID)
    }

    func testMemoryConflictKeepsDraftAndShowsLatestBeforeExplicitOverwrite() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        try fixture.center.rewriteMemory(bot.id, memory: "原始記憶")
        let host = try botTestWindow(center: fixture.center)
        host.controller.showBot(bot.id)
        host.controller.editBotMemory(nil)
        let sheet = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotMemorySheet)
        sheet.textView.string = "我的草稿"
        try fixture.center.send("請記住新資料", to: bot.id)
        try await fixture.runner(0).reply("好", remember: "新資料")
        let updated = await botEventually { fixture.center.bots.first?.memory == "原始記憶\n新資料" }
        XCTAssertTrue(updated)
        sheet.saveSheet()

        XCTAssertEqual(fixture.center.bots.first?.memory, "原始記憶\n新資料")
        XCTAssertTrue(host.window.attachedSheet === sheet.window)
        XCTAssertEqual(sheet.textView.string, "我的草稿")
        XCTAssertTrue(sheet.error.stringValue.contains("記憶已經有新內容"))
        XCTAssertTrue(botViews(NSTextView.self, in: sheet.window?.contentView).contains {
            !$0.isHiddenOrHasHiddenAncestor && !$0.isEditable && $0.string == "原始記憶\n新資料"
        })
        let overwrite = try botButton("確認覆寫", in: sheet.window?.contentView)
        try fixture.center.rewriteMemory(bot.id, memory: "還有更新")
        overwrite.performClick(nil)
        XCTAssertEqual(fixture.center.bots.first?.memory, "還有更新")
        XCTAssertEqual(sheet.textView.string, "我的草稿")
        overwrite.performClick(nil)
        XCTAssertEqual(fixture.center.bots.first?.memory, "我的草稿")
    }

    func testBusyOrQueuedBotLocksProviderAndProjectWhileOtherFieldsSave() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let host = try botTestWindow(center: fixture.center, projects: [
            ProjectModel(id: fixture.projectID, name: "原專案", rootDirectory: fixture.directory.url.path),
            ProjectModel(id: ProjectID(), name: "另一專案", rootDirectory: "/work/other"),
        ])
        host.controller.showBot(bot.id)
        host.controller.editBot(nil)
        let sheet = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotConfigurationSheet)
        XCTAssertTrue(sheet.agent.isEnabled && sheet.project.isEnabled)
        sheet.agent.selectItem(at: 0)
        sheet.project.selectItem(at: 1)

        try fixture.center.send("一則工作中", to: bot.id)
        let runner = try await fixture.runner(0)
        defer { runner.finish(.stopped) }
        XCTAssertFalse(sheet.agent.isEnabled || sheet.project.isEnabled)
        XCTAssertEqual(sheet.agent.titleOfSelectedItem, "Codex")
        XCTAssertEqual(sheet.project.titleOfSelectedItem, "原專案")

        fixture.center.stop(bot.directConversationID)
        try fixture.center.send("正在等程序收尾", to: bot.id)
        let status = fixture.center.status(in: bot.directConversationID)
        XCTAssertFalse(status.isWorking)
        XCTAssertTrue(status.hasQueuedMessage)
        XCTAssertFalse(sheet.agent.isEnabled || sheet.project.isEnabled)
        XCTAssertTrue(botViews(NSTextField.self, in: sheet.window?.contentView).contains {
            !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.contains("不能變更 AI 與專案")
        })
        sheet.name.stringValue = "已編輯"
        sheet.responsibility.string = "改過的職責\n第二行"
        sheet.saveSheet()

        let current = try XCTUnwrap(fixture.center.bots.first)
        XCTAssertEqual(current.name, "已編輯")
        XCTAssertEqual(current.responsibility, "改過的職責\n第二行")
        XCTAssertEqual(current.agent, bot.agent)
        XCTAssertEqual(current.projectID, bot.projectID)
        fixture.center.stop(bot.directConversationID)
    }

    func testConfigurationSheetUsesMultilineResponsibilityAndCreationAction() throws {
        let fixture = try BotCenterFixture()
        let host = try botTestWindow(center: fixture.center, projects: [
            ProjectModel(id: fixture.projectID, name: "原專案", rootDirectory: fixture.directory.url.path),
        ])
        host.controller.newBot(nil)
        let creation = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotConfigurationSheet)
        let root = try XCTUnwrap(creation.window?.contentView)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(creation.save.title, "新增")
        let responsibility = try XCTUnwrap(botViews(NSTextView.self, in: root).first { $0.accessibilityLabel() == "職責" })
        let font = try XCTUnwrap(responsibility.font)
        let lineHeight = try XCTUnwrap(responsibility.layoutManager).defaultLineHeight(for: font)
        XCTAssertGreaterThanOrEqual(responsibility.visibleRect.height - 2 * responsibility.textContainerInset.height,
                                    lineHeight * 4 - 1)
        let beforeError = root.bounds.height
        creation.saveSheet()
        root.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(root.bounds.height, beforeError)
    }

    func testInspectorShowsBotIdentityProjectAndResponsibility() throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot("模擬資料助理")
        let host = try botTestWindow(center: fixture.center, projects: [
            ProjectModel(id: fixture.projectID, name: "樣本專案", rootDirectory: fixture.directory.url.path),
        ])
        host.controller.showBot(bot.id)
        let panel = try XCTUnwrap(botViews(BotInspectorView.self, in: host.window.contentView).first)
        XCTAssertEqual(botViews(BotAvatar.self, in: panel).count, 1)
        let texts = botViews(NSTextField.self, in: panel).map(\.stringValue).joined(separator: "\n")
        for value in [bot.name, "Codex", "樣本專案", bot.responsibility] { XCTAssertTrue(texts.contains(value), value) }
    }
}

extension BotSheetTests {
    func testSuccessfulPartialRecoveryDoesNotPresentSaveFailure() async throws {
        let fixture = try BotCenterFixture()
        let raw = Data(#"{"schemaVersion":1,"bots":[{"memory":"缺少識別碼"}],"conversations":{}}"#.utf8)
        try fixture.repository.write(raw)
        let center = fixture.center
        let host = try botTestWindow(center: center, projects: [
            ProjectModel(id: fixture.projectID, name: "模擬專案", rootDirectory: fixture.directory.url.path),
        ])
        host.controller.newBot(nil)
        let sheet = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotConfigurationSheet)
        sheet.name.stringValue = "復原後新增"
        sheet.saveSheet()
        let opened = await botEventually { host.controller.botChat?.botID == center.bots.first?.id }
        XCTAssertTrue(opened)
        XCTAssertTrue(center.persistenceError?.contains("原檔已備份") == true)
        guard case .loaded(let saved) = fixture.repository.load() else { return XCTFail("Bot 沒有存檔") }
        XCTAssertEqual(saved.bots.map(\.name), ["復原後新增"])
        XCTAssertNil(host.window.attachedSheet)
    }
}

extension BotSheetTests {
    func testResponsibilityAndMemoryEditorsAllowUndo() throws {
        let f = try BotCenterFixture()
        let bot = try f.createBot()
        let host = try botTestWindow(center: f.center, projects: [
            ProjectModel(id: f.projectID, name: "模擬專案", rootDirectory: f.directory.url.path),
        ])
        host.controller.showBot(bot.id)
        host.controller.editBot(nil)
        let configuration = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotConfigurationSheet)
        configuration.window?.makeFirstResponder(configuration.responsibility)
        let responsibility = configuration.responsibility.string
        configuration.responsibility.insertText("模擬職責", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(configuration.responsibility.undoManager?.canUndo, true)
        configuration.responsibility.undoManager?.undo()
        XCTAssertEqual(configuration.responsibility.string, responsibility)
        configuration.cancelSheet()

        host.controller.editBotMemory(nil)
        let memory = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotMemorySheet)
        memory.window?.makeFirstResponder(memory.textView)
        memory.textView.insertText("模擬記憶", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(memory.textView.undoManager?.canUndo, true)
        memory.textView.undoManager?.undo()
        XCTAssertEqual(memory.textView.string, bot.memory)
    }
}
