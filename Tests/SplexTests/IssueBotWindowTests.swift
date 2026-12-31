import AppKit
import XCTest
@testable import Splex

@MainActor
final class IssueBotWindowTests: XCTestCase {
    func testGroupHandoffUsesSnapshotAndEditedTextBeforeReadOnlyDispatch() async throws {
        let fixture = try await BotWorkFixture()
        let host = try await issueBotWindow(fixture)
        let displayed = try XCTUnwrap(host.content.gitLab.selectedItem)
        let menu = try await host.menu()
        host.board.select(11, byUser: true)
        try host.choose(fixture.group.name, from: menu)
        let chat = try await host.chat(.group(fixture.group.id))
        let expected = try XCTUnwrap(IssueHandoff(item: displayed, introduction: "請處理這張 GitHub 單：")).prompt
        XCTAssertEqual(chat.composer.string, expected)
        XCTAssertTrue(host.window.firstResponder === chat.composer)
        XCTAssertEqual(chat.composer.selectedRange(), NSRange(location: expected.utf16.count, length: 0))
        XCTAssertTrue(host.labels(in: chat).contains("單據內容是別人寫的，送出前請先看過。"))
        XCTAssertTrue(fixture.runners.isEmpty)
        XCTAssertTrue(fixture.center.messages(in: fixture.group.conversationID).isEmpty)
        let quoted = expected.split(separator: "\n", omittingEmptySubsequences: false).suffix(6).map(String.init)
        XCTAssertEqual(quoted, ["> t12", ">", "> 按「登入」就關掉。", ">", "> >", ">"])
        let edited = "請先重現。\n\n" + expected + "\n"
        host.replaceText(edited, in: chat)
        chat.sendButton.performClick(nil)
        let lead = try await fixture.runner(0)
        XCTAssertEqual(lead.request?.permission, .readOnly)
        XCTAssertEqual(lead.request?.agent, .claude)
        XCTAssertTrue(try XCTUnwrap(lead.request).prompt.contains(BotPrompt.quoted(edited)))
        XCTAssertEqual(try host.savedURLs(in: fixture.group.conversationID), [[host.url]])
        XCTAssertEqual(fixture.center.messages(in: fixture.group.conversationID).first?.content, edited)
        try lead.finish(reply: BotLeadReply(reply: "已交辦", remember: host.remember, work: BotWorkTestSupport.brief, plans: []))
        let developer = try await fixture.runner(1)
        XCTAssertEqual(developer.request?.permission, .workspaceWrite)
        XCTAssertEqual(fixture.tasks.tasks.count, 1)
        XCTAssertNil(fixture.tasks.tasks.first?.issueURL)
        host.assertMemoryBlocked(in: fixture.group.conversationID, index: 0)
    }

    func testGitLabIssueSentReadOnlyToStandaloneBotAndNeverDispatches() async throws {
        let fixture = try await BotWorkFixture()
        let bot = try fixture.makeBot("單獨助理")
        let host = try await issueBotWindow(fixture, source: .gitLab)
        let chat = try await host.handoff(bot.name, to: .bot(bot.id))
        XCTAssertTrue(chat.composer.string.hasPrefix("請看這張 GitLab 單，說明問題與建議的做法，先不要改檔："))
        let text = chat.composer.string
        chat.sendButton.performClick(nil)
        let runner = try await fixture.runner(0)
        XCTAssertEqual(runner.request?.permission, .readOnly)
        XCTAssertTrue(try XCTUnwrap(runner.request).prompt.contains(BotPrompt.quoted(text)))
        try runner.reply("只讀回答", remember: host.remember)
        try await host.waitForMessage(in: bot.directConversationID, at: 0)
        host.assertMemoryBlocked(in: bot.directConversationID, index: 0)
        XCTAssertTrue(fixture.tasks.tasks.isEmpty)
        XCTAssertTrue(fixture.center.works.isEmpty)
    }

    func testMenuOrdersMatchingProjectsAndOnlyQueriesUnknownDirectoriesOnce() async throws {
        let fixture = try await BotWorkFixture()
        let root = fixture.repository.path
        let lead = try XCTUnwrap(fixture.center.bots.first)
        let last = try fixture.makeBot("原專案")
        let probe = ControlledIssueOrigin()
        await probe.set(.url("https://github.com/octo/demo.git"), for: root)
        let clone = try makeProject("另一份 clone", fixture: fixture)
        let cloneBot = try fixture.makeBot("另一份", project: clone.id)
        let duplicate = try fixture.makeBot("另一份的第二位", project: clone.id)
        let wrong = try makeProject("其他專案", fixture: fixture)
        let other = try fixture.makeBot("其他專案的 Bot", project: wrong.id)
        let plain = try makeProject("不是 repo", fixture: fixture)
        _ = try fixture.makeBot("不是 repo 的 Bot", project: plain.id)
        _ = try fixture.makeBot("找不到專案", project: .init())
        let remote = "git@github.com:Octo/DEMO.git"
        await probe.set(.url(remote), for: clone.rootDirectory)
        await probe.set(.url("https://github.com/octo/other.git"), for: wrong.rootDirectory)
        await probe.holdNext(clone.rootDirectory)
        XCTAssertTrue(fixture.center.moveSidebarItem(.bot(duplicate.id), before: [.bot(cloneBot.id)]))
        let host = try await issueBotWindow(fixture, probe: probe)
        try await waitForOrigin(probe, clone.rootDirectory)
        let pending = try await host.menu()
        XCTAssertEqual(pending.items.first { $0.title == "正在確認其他 Bot 的專案…" }?.isEnabled, false)
        XCTAssertFalse(pending.items.contains { $0.issueBotName == cloneBot.name })
        await probe.releaseAll()
        try await fixture.wait { host.content.gitLab.cachedScope(for: .init(directory: wrong.rootDirectory, isSSHPane: false)) != nil }
        var resolved = try await host.menu()
        for _ in 0..<8 where !resolved.items.contains(where: { $0.issueBotName == cloneBot.name }) {
            resolved = try await host.menu()
        }
        XCTAssertEqual(resolved.items.filter { $0.action == #selector(MainWindowController.chooseIssueBot(_:)) }.map(\.issueBotName),
                       [fixture.group.name, last.name, duplicate.name, cloneBot.name])
        XCTAssertFalse(resolved.items.contains { $0.issueBotName == lead.name || $0.issueBotName == other.name || $0.issueBotName == "不是 repo 的 Bot" })
        XCTAssertEqual(resolved.items.first { $0.issueBotName == cloneBot.name }?.attributedTitle?.string, "\(cloneBot.name)\t\(clone.name)")
        XCTAssertEqual(resolved.items.filter { !$0.isEnabled && !$0.isSeparatorItem }.map(\.title),
                       ["小組（會開任務動手做）", "單獨的 Bot（只能讀檔、回答）"])
        XCTAssertEqual(resolved.items.last?.title, "新增 Bot…")
        XCTAssertEqual(resolved.items.last?.isEnabled, true)
        let cloneQueries = await probe.queryCount(clone.rootDirectory)
        XCTAssertEqual(cloneQueries, 1)

        let otherWorkspace = try fixture.workspaces.createWorkspace(
            name: "其他", workingDirectory: wrong.rootDirectory, linkToProject: false)
        fixture.workspaces.selectWorkspace(otherWorkspace)
        try await fixture.wait { host.content.gitLab.selectedItem?.projectPath == "octo/other" }
        let otherMenu = try await host.menu()
        XCTAssertEqual(otherMenu.items.filter { $0.action == #selector(MainWindowController.chooseIssueBot(_:)) }.map(\.issueBotName), [other.name])
        try fixture.center.delete(other.id)
        let empty = try await host.menu()
        XCTAssertEqual(empty.items.first?.title, "沒有負責這個專案的 Bot")
        XCTAssertEqual(empty.items.first?.isEnabled, false)
        XCTAssertEqual(empty.items.last?.isEnabled, true)
    }

    func testDiscussionIsOmittedFromIssueHandoffAndTaskChecksStayWithWorkspace() async throws {
        let f = try await BotWorkFixture(settings: .init(checks: [.init(id: CheckID(), name: "工作區檢查", command: "true")]))
        let first = try f.makeBot("討論助理甲")
        let second = try f.makeBot("討論助理乙", agent: .claude)
        let store = BotDiscussionStore(fileURL: f.directory.url.appendingPathComponent("bot-discussions.json"))
        let discussion = BotDiscussionCoordinator(center: f.center, store: store, project: f.workspaces.project)
        let group = try discussion.create(name: "不在交辦選單的討論", members: [first.id, second.id], hostID: first.id)
        let host = try await issueBotWindow(f, discussion: discussion)
        let menu = try await host.menu()
        XCTAssertTrue(menu.items.contains { $0.issueBotName == f.group.name })
        XCTAssertFalse(menu.items.contains { $0.issueBotName == group.name })
        let workspace = try f.workspaces.createWorkspace(name: "Git 專案", workingDirectory: f.repository.path, linkToProject: true)
        f.workspaces.selectWorkspace(workspace)
        host.controller.showBotDiscussion(group.id)
        let taskChecks = NSMenuItem(title: "編輯檢查…", action: #selector(MainWindowController.editTaskChecks(_:)), keyEquivalent: "")
        XCTAssertTrue(host.controller.validateMenuItem(taskChecks))
        XCTAssertFalse(host.controller.validateMenuItem(try groupAction(.editChecks)))
        host.controller.editTaskChecks(taskChecks)
        let sheet = try XCTUnwrap(host.window.attachedSheet)
        XCTAssertTrue(host.labels(in: try XCTUnwrap(sheet.contentView)).contains { $0.contains("repo 的檢查") })
    }

    func testFailedScopeIsRetriedWhenReopeningMenu() async throws {
        let fixture = try await BotWorkFixture()
        let probe = ControlledIssueOrigin()
        await probe.set(.url("https://github.com/octo/demo.git"), for: fixture.repository.path)
        let clone = try makeProject("重試專案", fixture: fixture)
        let bot = try fixture.makeBot("稍後可用", project: clone.id)
        var stableDirectories: [String] = []
        for (name, result) in [("相符", OriginLookup.url("https://github.com/octo/demo.git")),
                               ("不相符", .url("https://github.com/octo/other.git")),
                               ("非 repository", .notRepository), ("沒有 origin", .noOrigin)] {
            let project = try makeProject(name, fixture: fixture)
            _ = try fixture.makeBot(name, project: project.id)
            await probe.set(result, for: project.rootDirectory)
            stableDirectories.append(project.rootDirectory)
        }
        await probe.set(.failed("逾時"), for: clone.rootDirectory)
        let host = try await issueBotWindow(fixture, probe: probe)
        await host.drainChoice()
        await probe.set(.url("https://github.com/octo/demo.git"), for: clone.rootDirectory)
        await probe.holdNext(clone.rootDirectory)
        let pending = try await host.menu()
        XCTAssertTrue(pending.items.contains { !$0.isEnabled && $0.title == "正在確認其他 Bot 的專案…" })
        try await waitForOrigin(probe, clone.rootDirectory)
        await probe.releaseAll()
        try await fixture.wait { host.content.gitLab.cachedScope(for: .init(directory: clone.rootDirectory, isSSHPane: false)) != nil }
        XCTAssertFalse(pending.items.contains { $0.issueBotName == bot.name })
        let ready = try await host.menu()
        XCTAssertTrue(ready.items.contains { $0.isEnabled && $0.issueBotName == bot.name })
        for directory in stableDirectories {
            let count = await probe.queryCount(directory)
            XCTAssertEqual(count, 1)
        }
    }

    func testIssueURLRequiresACompleteMatch() async throws {
        let fixture = try await BotWorkFixture()
        let host = try await issueBotWindow(fixture, includesIssueOne: true)
        for order in [[1, 12], [12, 1]] {
            let bot = try fixture.makeBot("順序" + String(order[0]))
            let chat = try await host.handoff(bot.name, to: .bot(bot.id), issue: order[0])
            _ = try await host.handoff(bot.name, to: .bot(bot.id), issue: order[1])
            for suffix in ["", "\n後文", " 後文", "，後文", "。"] {
                let text = String(host.url.dropLast()) + suffix
                host.replaceText(text, in: chat)
                _ = try await host.handoff(bot.name, to: .bot(bot.id), issue: 1)
                XCTAssertEqual(chat.composer.string, text)
            }
            host.replaceText(host.url, in: chat)
            _ = try await host.handoff(bot.name, to: .bot(bot.id), issue: 1)
            XCTAssertTrue(chat.composer.string.contains("\n" + host.url.dropLast() + "\n"))
        }
    }

    private func finishEditEvent() {
        let close = Selector(("_endTopLevelGroupings"))
        _ = (UndoManager.self as AnyObject).perform(close)
        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.001))
        _ = (UndoManager.self as AnyObject).perform(close)
    }

    func testNativeUndoSequences() async throws {
        let fixture = try await BotWorkFixture()
        let host = try await issueBotWindow(fixture)
        let handoff = try XCTUnwrap(IssueHandoff.forBot(try XCTUnwrap(host.content.gitLab.selectedItem), isGroup: false))
        let drop = IssueTextDrop()
        let board = drop.draggingPasteboard
        let getter = try XCTUnwrap(class_getClassMethod(NSPasteboard.self, #selector(getter: NSPasteboard.general)))
        let useBoard: @convention(block) (AnyObject) -> NSPasteboard = { _ in board }
        let substitute = imp_implementationWithBlock(useBoard)
        let original = method_setImplementation(getter, substitute)
        defer { method_setImplementation(getter, original); imp_removeBlock(substitute); board.releaseGlobally() }
        let bot = try fixture.makeBot("測試還原")
        host.controller.showBot(bot.id)
        let chat = try XCTUnwrap(host.controller.botChat)
        let editor = chat.composer
        let undo = try XCTUnwrap(editor.undoManager)
        let auto = NSRange(location: NSNotFound, length: 0)
        let reminder = "單據內容是別人寫的，送出前請先看過。"
        var afterEvent: (() -> Void)?
        func tick(_ action: () -> Void) { action(); finishEditEvent(); afterEvent?() }
        func keys(_ text: String) { for ch in text { tick { editor.insertText(String(ch), replacementRange: auto) } } }
        func mark() { tick { editor.setMarkedText("ㄋㄧ", selectedRange: .init(location: 2, length: 0), replacementRange: auto) } }
        func reset(_ attached: Bool) {
            tick { editor.string = "" }
            if attached { tick { chat.attachIssue(handoff, project: bot.projectID) } }
            else { tick { editor.string = handoff.prompt } }
            editor.setSelectedRange(.init(location: editor.string.utf16.count, length: 0))
            editor.breakUndoCoalescing()
            finishEditEvent()
            undo.removeAllActions()
        }
        func run(_ mode: String, attached: Bool) -> [String] {
            reset(attached)
            var states: [String] = []
            afterEvent = {
                states.append(editor.string)
                XCTAssertEqual(host.labels(in: chat).contains(reminder), attached && !editor.string.isEmpty, mode)
            }
            defer { afterEvent = nil }
            func paste() { board.clearContents(); board.setString("貼上", forType: .string); tick { editor.paste(nil) } }
            switch mode {
            case "英文": keys("abcdefghij")
            case "注音": for _ in 0..<5 { mark(); keys("你") }
            case "倒退": for _ in 0..<10 { tick { editor.deleteBackward(nil) } }
            case "換行": keys("abc"); tick { editor.insertNewline(nil) }; keys("def")
            case "打刪打": keys("abc"); tick { editor.deleteBackward(nil) }; keys("de")
            case "取代": tick { editor.setSelectedRange(.init(location: 1, length: 3)) }; keys("abc")
            case "貼上": paste()
            case "拖入":
                board.clearContents(); board.setString("拖入", forType: .string)
                drop.draggingDestinationWindow = host.window
                drop.draggingLocation = host.window.convertFromScreen(editor.firstRect(forCharacterRange: .init(location: 4, length: 0), actualRange: nil)).origin
                tick {
                    _ = editor.draggingEntered(drop); _ = editor.draggingUpdated(drop)
                    XCTAssertTrue(editor.prepareForDragOperation(drop)); XCTAssertTrue(editor.performDragOperation(drop))
                    editor.concludeDragOperation(drop)
                }
            case "貼上後打字": paste(); keys("abc")
            case "移動", "移回":
                keys("abc"); tick { editor.moveLeft(nil) }
                if mode == "移回" { tick { editor.moveRight(nil) } }
                keys("def")
            default:
                if mode.hasPrefix("貼") { paste() } else { tick { editor.deleteWordBackward(nil) } }
                if mode.hasSuffix("全選") { tick { editor.selectAll(nil) } }
                mark()
            }
            let edited = editor.string
            while undo.canUndo && states.count < 50 { tick { undo.undo() } }
            XCTAssertEqual(editor.string, handoff.prompt, mode)
            while undo.canRedo && states.count < 100 { tick { undo.redo() } }
            XCTAssertEqual(editor.string, edited, mode)
            XCTAssertLessThan(states.count, 50, mode)
            return states
        }
        for mode in ["英文", "注音", "倒退", "換行", "打刪打", "取代", "貼上", "拖入", "貼上後打字", "移動", "移回",
                     "貼上尾端", "刪詞尾端", "貼上全選", "刪詞全選"] {
            let native = run(mode, attached: false)
            XCTAssertEqual(run(mode, attached: true), native, mode)
        }
        for (index, mode) in ["剪下", "向前刪除", "刪詞"].enumerated() {
            reset(true)
            if mode == "剪下" { tick { editor.selectAll(nil) } }
            if mode == "向前刪除" { tick { editor.setSelectedRange(.init(location: 0, length: 0)) } }
            var previous = editor.string
            repeat {
                previous = editor.string
                switch mode {
                case "剪下": editor.cut(nil)
                case "向前刪除": editor.deleteForward(nil)
                default: editor.deleteWordBackward(nil)
                }
                finishEditEvent()
            } while !editor.string.isEmpty && editor.string != previous
            XCTAssertEqual(editor.string, "")
            tick { undo.undo() }
            XCTAssertEqual(editor.string, previous)
            chat.send()
            try await fixture.runner(index).reply("完成", remember: host.remember)
            try await host.waitForMessage(in: bot.directConversationID, at: index)
            XCTAssertEqual(fixture.center.messages(in: bot.directConversationID)[index].issueURLs, [handoff.url])
            host.assertMemoryBlocked(in: bot.directConversationID, index: index)
        }
        let group = try XCTUnwrap(fixture.group)
        host.controller.showBotGroup(group.id)
        tick { chat.attachIssue(handoff, project: group.projectID) }
        tick { chat.reply(to: group.developerID) }
        let addressed = editor.string
        tick { editor.setSelectedRange(.init(location: 0, length: 0)) }
        board.clearContents(); board.setString("前言", forType: .string)
        tick { editor.paste(nil) }
        XCTAssertNotEqual(editor.string, addressed)
        tick { undo.undo() }
        XCTAssertEqual(editor.string, addressed)
        XCTAssertTrue(host.labels(in: chat).contains("主程先回覆"))
        host.controller.showBot(bot.id)
        var seed: UInt64 = 20261230
        for _ in 0..<50 {
            reset(true)
            for _ in 0..<12 {
                seed = seed &* 6364136223846793005 &+ 1
                switch (seed >> 32) % 7 {
                case 0: tick { editor.selectAll(nil) }
                case 1: tick { editor.moveLeft(nil) }
                case 2: tick { editor.deleteBackward(nil) }
                case 3: mark(); keys("字")
                case 4: tick { editor.deleteWordBackward(nil) }
                default: keys("x")
                }
            }
            let final = editor.string
            for direction in [false, true] {
                for _ in 0..<40 where direction ? undo.canRedo : undo.canUndo {
                    tick { if direction { undo.redo() } else { undo.undo() } }
                    if editor.string.isEmpty || editor.string == handoff.prompt {
                        XCTAssertEqual(host.labels(in: chat).contains(reminder), !editor.string.isEmpty)
                    }
                }
                XCTAssertEqual(editor.string, direction ? final : handoff.prompt)
            }
        }
    }

    func testIssueDraftUndoGranularity() async throws {
        let fixture = try await BotWorkFixture()
        let host = try await issueBotWindow(fixture)
        let drop = IssueTextDrop()
        let board = drop.draggingPasteboard
        let getter = try XCTUnwrap(class_getClassMethod(NSPasteboard.self, #selector(getter: NSPasteboard.general)))
        let useBoard: @convention(block) (AnyObject) -> NSPasteboard = { _ in board }
        let substitute = imp_implementationWithBlock(useBoard)
        let original = method_setImplementation(getter, substitute)
        defer { method_setImplementation(getter, original); imp_removeBlock(substitute); board.releaseGlobally() }
        for mode in ["短貼上", "多行貼上", "取代選取", "拖入", "連續按鍵", "移動游標"] {
            let bot = try fixture.makeBot(mode)
            let chat = try await host.handoff(bot.name, to: .bot(bot.id))
            let editor = chat.composer
            let undo = try XCTUnwrap(editor.undoManager)
            var before = editor.string
            if mode == "連續按鍵" || mode == "移動游標" {
                for letter in "abcdefghij" {
                    if mode == "移動游標", letter == "b" {
                        before = editor.string
                        editor.moveLeft(nil)
                        finishEditEvent()
                    }
                    editor.insertText(String(letter), replacementRange: .init(location: NSNotFound, length: 0))
                    finishEditEvent()
                    await host.drainChoice()
                }
            } else {
                board.clearContents()
                board.setString(mode == "多行貼上" ? "第一行\n第二行" : "外來文字", forType: .string)
                if mode == "拖入" {
                    let rect = editor.firstRect(forCharacterRange: .init(location: 4, length: 0), actualRange: nil)
                    drop.draggingDestinationWindow = host.window
                    drop.draggingLocation = host.window.convertFromScreen(rect).origin
                    _ = editor.draggingEntered(drop)
                    _ = editor.draggingUpdated(drop)
                    XCTAssertTrue(editor.prepareForDragOperation(drop))
                    XCTAssertTrue(editor.performDragOperation(drop))
                    editor.concludeDragOperation(drop)
                    finishEditEvent()
                } else {
                    if mode == "取代選取" { editor.setSelectedRange(.init(location: 1, length: 3)); finishEditEvent() }
                    editor.paste(nil)
                    finishEditEvent()
                }
            }
            await host.drainChoice()
            let after = editor.string
            XCTAssertNotEqual(before, after, mode)
            var steps = [(undo.undo, before), (undo.redo, after), (undo.undo, before)]
            if mode == "移動游標" { steps.append((undo.undo, String(before.dropLast()))) }
            for (step, expected) in steps {
                step()
                finishEditEvent()
                XCTAssertEqual(editor.string, expected, mode)
                XCTAssertEqual(editor.enclosingScrollView?.frame.height, 200, mode)
                XCTAssertTrue(host.labels(in: chat).contains("單據內容是別人寫的，送出前請先看過。"), mode)
            }
        }
    }

    func testFinishingCompositionUpdatesAttachmentAndUndo() async throws {
        let fixture = try await BotWorkFixture()
        let host = try await issueBotWindow(fixture)
        for (index, outcome) in ["取消", "還原", "確定"].enumerated() {
            let bot = try fixture.makeBot(outcome)
            let chat = try await host.handoff(bot.name, to: .bot(bot.id))
            let editor = chat.composer
            let original = editor.string
            editor.setSelectedRange(NSRange(location: 0, length: original.utf16.count))
            editor.setMarkedText("字", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
            XCTAssertTrue(editor.hasMarkedText())
            await host.drainChoice()
            if outcome != "確定" {
                editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: editor.markedRange())
            }
            editor.unmarkText()
            XCTAssertFalse(editor.hasMarkedText())
            if outcome != "確定" {
                XCTAssertEqual(editor.string, "")
                XCTAssertEqual(try XCTUnwrap(editor.enclosingScrollView).frame.height, 56, accuracy: 1)
                if outcome == "還原" {
                    await host.drainChoice()
                    let undo = try XCTUnwrap(editor.undoManager)
                    undo.undo()
                    XCTAssertEqual(editor.string, original)
                    undo.redo()
                    XCTAssertEqual(editor.string, "")
                    XCTAssertEqual(try XCTUnwrap(editor.enclosingScrollView).frame.height, 56, accuracy: 1)
                    undo.undo()
                    XCTAssertEqual(editor.string, original)
                } else {
                    editor.insertText("普通文字", replacementRange: editor.selectedRange())
                }
            }
            chat.send()
            try await fixture.runner(index).reply("收到")
            try await host.waitForMessage(in: bot.directConversationID, at: 0)
            XCTAssertEqual(try host.savedURLs(in: bot.directConversationID), [outcome == "取消" ? nil : [host.url]], outcome)
        }
    }

    func testCancelledCompositionDraftTransactions() async throws {
        let fixture = try await BotWorkFixture()
        let host = try await issueBotWindow(fixture)
        let automatic = NSRange(location: NSNotFound, length: 0)
        var index = 0
        for method in ["unmarkText", "setMarkedText", "insertText"] {
            for outcome in ["普通文字", "還原", "重做再還原"] {
                let bot = try fixture.makeBot(method + outcome)
                let chat = try await host.handoff(bot.name, to: .bot(bot.id))
                let editor = chat.composer
                let original = editor.string
                let undo = try XCTUnwrap(editor.undoManager)
                editor.selectAll(nil)
                editor.setMarkedText("ㄉ", selectedRange: NSRange(location: 1, length: 0), replacementRange: automatic)
                XCTAssertTrue(editor.hasMarkedText())
                await host.drainChoice()
                switch method {
                case "unmarkText":
                    editor.deleteBackward(nil)
                    editor.unmarkText()
                case "setMarkedText":
                    editor.setMarkedText("", selectedRange: .init(location: 0, length: 0), replacementRange: automatic)
                default:
                    editor.insertText("", replacementRange: automatic)
                }
                func check(_ expected: String, attached: Bool) throws {
                    XCTAssertFalse(editor.hasMarkedText(), bot.name)
                    XCTAssertEqual(editor.string, expected, bot.name)
                    XCTAssertEqual(try XCTUnwrap(editor.enclosingScrollView).frame.height, attached ? 200 : 56, accuracy: 1, bot.name)
                    XCTAssertEqual(host.labels(in: chat).contains("單據內容是別人寫的，送出前請先看過。"), attached, bot.name)
                }
                try check("", attached: false)
                await host.drainChoice()
                if outcome == "普通文字" {
                    editor.insertText(outcome, replacementRange: automatic)
                    try check(outcome, attached: false)
                } else {
                    undo.undo()
                    try check(original, attached: true)
                    if outcome == "重做再還原" {
                        undo.redo()
                        try check("", attached: false)
                        undo.undo()
                        try check(original, attached: true)
                    }
                }
                guard !editor.string.isEmpty else { continue }
                chat.send()
                try await fixture.runner(index).reply("已完成", remember: host.remember)
                index += 1
                try await host.waitForMessage(in: bot.directConversationID, at: 0)
                let message = try XCTUnwrap(fixture.center.messages(in: bot.directConversationID).first)
                XCTAssertEqual(message.content, outcome == "普通文字" ? outcome : original)
                XCTAssertEqual(message.issueURLs, outcome == "普通文字" ? nil : [host.url])
                if outcome != "普通文字" { host.assertMemoryBlocked(in: bot.directConversationID, index: 0) }
                XCTAssertFalse(undo.canUndo)
            }
        }
    }

    func testDirectDraftReplacementRestoresRecipientAndResetsUndoOnSwitch() async throws {
        let fixture = try await BotWorkFixture()
        let other = try fixture.makeBot("另一段對話")
        let host = try await issueBotWindow(fixture)
        let group = try XCTUnwrap(fixture.group)
        let chat = try await host.handoff(group.name, to: .group(group.id))
        chat.reply(to: group.developerID)
        let original = chat.composer.string
        chat.composer.string = ""
        let input = try XCTUnwrap(chat.composer.enclosingScrollView)
        XCTAssertEqual(input.frame.height, 56, accuracy: 1)
        let undo = try XCTUnwrap(chat.composer.undoManager)
        undo.undo()
        XCTAssertEqual(chat.composer.string, original)
        XCTAssertEqual(input.frame.height, 200, accuracy: 1)
        XCTAssertTrue(host.labels(in: chat).contains("主程先回覆"))
        host.controller.showBot(other.id)
        XCTAssertFalse(undo.canUndo)
        XCTAssertEqual(chat.composer.string, "")
        host.controller.showBotGroup(group.id)
        XCTAssertFalse(undo.canUndo)
        chat.send()
        let message = try XCTUnwrap(fixture.center.messages(in: group.conversationID).first)
        XCTAssertEqual(message.content, original)
        XCTAssertEqual(message.issueURLs, [host.url])
        XCTAssertEqual(message.botID, group.developerID)
        XCTAssertFalse(undo.canUndo)
    }

    func testShortIssueHistoryStaysWithinDocumentAsRepliesGrow() async throws {
        let fixture = try await BotWorkFixture()
        let bot = try fixture.makeBot("短對話")
        let host = try await issueBotWindow(fixture)
        try fixture.center.send("先問一句", to: bot.id)
        let chat = try await host.handoff(bot.name, to: .bot(bot.id))
        let clip = chat.history.contentView
        let document = try XCTUnwrap(chat.history.documentView)
        XCTAssertEqual(clip.bounds.minY, 0, accuracy: 1)
        for index in 0..<2 {
            if index > 0 { try fixture.center.send("繼續", to: bot.id) }
            try await fixture.runner(index).reply(String(repeating: "長回覆。\n\n", count: 80))
            try await host.waitForMessage(in: bot.directConversationID, at: index)
            XCTAssertGreaterThan(document.frame.height, clip.bounds.height)
            XCTAssertEqual(clip.bounds.maxY, document.frame.height, accuracy: 1)
        }
        host.window.setContentSize(NSSize(width: 900, height: 500))
        host.layout()
        XCTAssertLessThanOrEqual(clip.bounds.maxY, document.frame.height + 1)
        XCTAssertGreaterThanOrEqual(clip.bounds.maxY, document.frame.height - 17)
        host.clear(chat)
        XCTAssertEqual(try XCTUnwrap(chat.composer.enclosingScrollView).frame.height, 56, accuracy: 1)
        XCTAssertEqual(clip.bounds.maxY, document.frame.height, accuracy: 1)
    }

    func testIssueBotCellAnnouncesMenuAction() async throws {
        let fixture = try await BotWorkFixture()
        let host = try await issueBotWindow(fixture)
        let cell = try XCTUnwrap(host.entry.cell)
        XCTAssertEqual(cell.accessibilityLabel(), "交給 Bot")
        XCTAssertEqual(cell.accessibilityHelp(), "開啟交給 Bot 的選單")
    }

    func testChoosingRechecksOriginEvenWithAnOlderBackgroundQuery() async throws {
        let fixture = try await BotWorkFixture()
        let probe = ControlledIssueOrigin()
        let root = fixture.repository.path
        let repository = "https://github.com/octo/demo.git"
        await probe.set(.url(repository), for: root)
        let clone = try makeProject("舊 clone", fixture: fixture)
        let bot = try fixture.makeBot("舊 clone 的 Bot", project: clone.id)
        await probe.set(.url(repository), for: clone.rootDirectory)
        let host = try await issueBotWindow(fixture, probe: probe)
        try await fixture.wait { host.content.gitLab.cachedScope(for: .init(directory: clone.rootDirectory, isSSHPane: false)) != nil }
        let menu = try await host.menu()
        let resolver = host.content.gitLab
        let location = IssueLocation(directory: clone.rootDirectory, isSSHPane: false)
        host.resolver.clearCache(for: location)
        await probe.holdNext(clone.rootDirectory)
        let old = Task { await resolver.scope(for: location) }
        try await waitForOrigin(probe, clone.rootDirectory)
        let body = try XCTUnwrap(botViews(GitLabTextView.self, in: resolver.detailView).first)
        let clip = resolver.detailView.scrollView.contentView
        let position = clip.bounds.origin
        await probe.set(.url("https://github.com/octo/other.git"), for: clone.rootDirectory)
        try host.choose(bot.name, from: menu)
        try await fixture.wait { host.window.attachedSheet != nil }
        try host.assertError("這個 repository 不是 octo/demo，不能用來處理這張單。")
        XCTAssertEqual(clip.bounds.origin, position)
        XCTAssertTrue(botViews(GitLabTextView.self, in: resolver.detailView).first === body)
        await probe.releaseAll()
        _ = await old.value

        await probe.set(.failed("假錯誤"), for: clone.rootDirectory)
        try host.choose(bot.name, from: menu)
        try await fixture.wait { host.window.attachedSheet != nil }
        try host.assertError("無法確認這個 repository 的 origin，請再試一次。")
        host.controller.showBot(bot.id)
        XCTAssertEqual(host.controller.botChat?.composer.string, "")
        XCTAssertTrue(fixture.runners.isEmpty)
    }

    func testPendingChoiceIsInvalidatedAndLaterChoiceWins() async throws {
        let fixture = try await BotWorkFixture()
        let firstProject = try makeProject("同專案 clone", fixture: fixture)
        let first = try fixture.makeBot("第一位", project: firstProject.id)
        let last = try fixture.makeBot("最後一位")
        let probe = ControlledIssueOrigin()
        let root = fixture.repository.path
        let directory = firstProject.rootDirectory
        for path in [root, directory] { await probe.set(.url("https://github.com/octo/demo.git"), for: path) }
        let host = try await issueBotWindow(fixture, probe: probe)
        try await fixture.wait { host.content.gitLab.cachedScope(for: .init(directory: directory, isSSHPane: false)) != nil }
        let selection = BotSelection.bot(first.id)

        for cancel in ["換單", "關閉", "表單", "待定", "較新的選擇", "刪除"] {
            try await host.open()
            let menu = try await host.menu()
            let detail = host.content.gitLab.detailView
            let body = botViews(GitLabTextView.self, in: detail).first
            let before = detail.scrollView.contentView.bounds.origin
            await probe.holdNext(directory)
            try host.choose(first.name, from: menu)
            try await waitForOrigin(probe, directory)
            XCTAssertTrue(host.content.isShowingGitLab)
            XCTAssertTrue(botViews(GitLabTextView.self, in: detail).first === body)
            XCTAssertEqual(detail.scrollView.contentView.bounds.origin, before)
            switch cancel {
            case "換單":
                host.board.select(11, byUser: true)
                host.board.select(12, byUser: true)
            case "關閉":
                host.controller.toggleGitLab(nil)
                try await host.open()
            case "表單":
                let otherSheet = NSPanel()
                host.window.beginSheet(otherSheet, completionHandler: nil)
                host.window.endSheet(otherSheet)
            case "待定":
                try await fixture.wait { host.content.gitLab.canRefresh && !host.board.isLoading }
                await probe.holdNext(root)
                host.controller.refreshGitLab(nil)
                try await waitForOrigin(probe, root)
                XCTAssertFalse(try host.entry.isEnabled)
                XCTAssertTrue(try host.entry.superview != nil)
            case "較新的選擇":
                try host.choose(last.name, from: menu)
                _ = try await host.chat(.bot(last.id))
            default:
                try fixture.center.delete(first.id)
            }
            await probe.releaseAll()
            await host.drainChoice()
            XCTAssertNotEqual(host.controller.botChat?.selection, selection, cancel)
            if cancel != "較新的選擇" { XCTAssertFalse(host.content.isShowingBotChat, cancel) }
            if cancel != "刪除" {
                host.controller.showBot(first.id)
                XCTAssertEqual(host.controller.botChat?.composer.string, "", cancel)
            }
        }
    }

    func testProjectChangeBlocksAppendAndSendUntilDraftCleared() async throws {
        let fixture = try await BotWorkFixture()
        let bot = try fixture.makeBot("會換專案")
        let clone = try makeProject("另一份 clone", fixture: fixture)
        try await fixture.run("init", "-q", "-b", "main", in: URL(fileURLWithPath: clone.rootDirectory))
        try await fixture.run("remote", "add", "origin", "https://github.com/octo/demo.git", in: URL(fileURLWithPath: clone.rootDirectory))
        let host = try await issueBotWindow(fixture)
        let chat = try await host.handoff(bot.name, to: .bot(bot.id))
        let original = chat.composer.string
        var config = bot.configuration
        config.projectID = clone.id
        _ = try fixture.center.edit(bot.id, configuration: config)
        XCTAssertFalse(chat.sendButton.isEnabled)
        XCTAssertTrue(host.labels(in: chat).contains("這個 Bot 已經換了專案，請清空後重新交辦。"))
        chat.send()
        let reopened = try await host.handoff(bot.name, to: .bot(bot.id), issue: 11)
        XCTAssertEqual(reopened.composer.string, original)
        XCTAssertTrue(fixture.runners.isEmpty)
        host.clear(reopened)
        _ = try await host.handoff(bot.name, to: .bot(bot.id), issue: 11)
        reopened.sendButton.performClick(nil)
        let runner = try await fixture.runner(0)
        XCTAssertEqual(runner.request?.directory.path, clone.rootDirectory)
        XCTAssertEqual(try host.savedURLs(in: bot.directConversationID), [[host.url11]])
        try runner.reply("已核對")
    }
}

extension IssueBotWindowTests {
    func testIssueDraftAppendsDeduplicatesKeepsRecipientAndSurvivesBusyQueue() async throws {
        let fixture = try await BotWorkFixture()
        let other = try fixture.makeBot("其他對話")
        let host = try await issueBotWindow(fixture)
        let group = try XCTUnwrap(fixture.group)
        let destination = BotSelection.group(group.id)
        host.controller.showBot(other.id)
        let chat = try XCTUnwrap(host.controller.botChat)
        host.replaceText("另外的草稿", in: chat)
        host.controller.showBotGroup(group.id)
        host.replaceText("原本的草稿 " + host.url, in: chat)
        chat.reply(to: group.developerID)
        let first = chat.composer.string
        _ = try await host.handoff(group.name, to: destination)
        let attached = chat.composer.string
        XCTAssertTrue(attached.hasPrefix(first + "\n\n請處理"))
        XCTAssertTrue(host.labels(in: chat).contains("主程先回覆"))
        _ = try await host.handoff(group.name, to: destination)
        XCTAssertEqual(chat.composer.string, attached)
        _ = try await host.handoff(group.name, to: destination, issue: 11)
        let both = chat.composer.string
        XCTAssertTrue(both.hasPrefix(attached + "\n\n"))
        let typedURL = (both as NSString).range(of: host.url)
        let promptRange = NSRange(location: typedURL.location, length: both.utf16.count - typedURL.location)
        let remaining = "\n\n保留第二張：" + host.url11
        chat.composer.insertText(remaining, replacementRange: promptRange)
        _ = try await host.handoff(group.name, to: destination)
        XCTAssertTrue(chat.composer.string.contains("\n" + host.url + "\n"))
        XCTAssertTrue(chat.composer.string.contains("保留第二張：" + host.url11))
        let draft = chat.composer.string
        host.controller.showBot(other.id)
        XCTAssertEqual(chat.composer.string, "另外的草稿")
        host.controller.showBotGroup(group.id)
        XCTAssertEqual(chat.composer.string, draft)

        try fixture.coordinator.send("第一則正在處理", in: group.id)
        let lead = try await fixture.runner(0)
        try fixture.coordinator.send("第一則等待", in: group.id)
        XCTAssertTrue(host.labels(in: chat).contains { $0.contains(BotActionError.queueFull.localizedDescription) })
        XCTAssertFalse(chat.sendButton.isEnabled)
        chat.send()
        XCTAssertEqual(chat.composer.string, draft)
        try lead.finish(reply: BotLeadReply(reply: "第一則", remember: "", work: nil, plans: []))
        let waiting = try await fixture.runner(1)
        XCTAssertTrue(chat.sendButton.isEnabled)
        chat.sendButton.performClick(nil)
        XCTAssertEqual(chat.composer.string, "")
        XCTAssertTrue(fixture.center.status(in: group.conversationID).hasQueuedMessage)
        host.replaceText("另一份新草稿", in: chat)
        try waiting.finish(reply: BotLeadReply(reply: "排隊完成", remember: "", work: nil, plans: []))
        let developer = try await fixture.runner(2)
        XCTAssertTrue(try XCTUnwrap(developer.request).prompt.contains(BotPrompt.quoted(draft)))
        XCTAssertEqual(developer.request?.permission, .readOnly)
        XCTAssertEqual(fixture.center.messages(in: group.conversationID).last?.botID, group.developerID)
        developer.finish(.failed("模擬失敗"))
        try await host.waitForMessage(in: group.conversationID, at: 2, state: .failed)
        XCTAssertEqual(chat.composer.string, "另一份新草稿")
        XCTAssertEqual(try host.savedURLs(in: group.conversationID), [nil, nil, [host.url, host.url11]])
        try botButton("再試一次", in: chat).performClick(nil)
        let retry = try await fixture.runner(3)
        try retry.reply("第二次答覆", remember: host.remember)
        try await host.waitForMessage(in: group.conversationID, at: 3)
        host.assertMemoryBlocked(in: group.conversationID, index: 3)
        XCTAssertEqual(try host.savedURLs(in: group.conversationID).last, [host.url, host.url11])
    }

    func testCompositionBeforeAssignedRecipientRestoresDraft() async throws {
        try await checkRecipientUndo(composing: true)
    }

    func testDeletingAssignedRecipientRestoresDelivery() async throws {
        try await checkRecipientUndo(composing: false)
    }

    private func checkRecipientUndo(composing: Bool) async throws {
        let fixture = try await BotWorkFixture()
        let host = try await issueBotWindow(fixture)
        let group = try XCTUnwrap(fixture.group)
        let chat = try await host.handoff(group.name, to: .group(group.id))
        let editor = chat.composer
        let undo = try XCTUnwrap(editor.undoManager)
        let body = editor.string
        chat.reply(to: group.developerID)
        finishEditEvent()
        let addressed = editor.string

        // 草稿仍保留舊的 @名稱，只有還原指定收件人的 ID 才會送到主程。
        var config = try XCTUnwrap(fixture.coordinator.members(of: group).developer?.configuration)
        config.name = "更名後的主程"
        try fixture.center.edit(group.developerID, configuration: config)
        XCTAssertEqual(fixture.coordinator.recipient(of: addressed, in: group.id)?.id, group.leadID)
        if composing {
            editor.setSelectedRange(.init(location: 0, length: 0))
            finishEditEvent()
            let automatic = NSRange(location: NSNotFound, length: 0)
            editor.setMarkedText("ㄋ", selectedRange: .init(location: 1, length: 0), replacementRange: automatic)
            XCTAssertTrue(editor.hasMarkedText())
            finishEditEvent()
            editor.insertText("你", replacementRange: automatic)
            XCTAssertFalse(editor.hasMarkedText())
        } else {
            let prefixLength = addressed.utf16.count - body.utf16.count
            editor.setSelectedRange(.init(location: 0, length: prefixLength))
            finishEditEvent()
            editor.deleteBackward(nil)
        }
        finishEditEvent()
        let edited = composing ? "你" + addressed : body
        XCTAssertEqual(editor.string, edited)
        undo.undo()
        finishEditEvent()
        XCTAssertEqual(editor.string, addressed)
        if composing {
            XCTAssertTrue(host.labels(in: chat).contains("更名後的主程先回覆"))
            undo.redo()
            finishEditEvent()
            XCTAssertEqual(editor.string, edited)
            XCTAssertTrue(host.labels(in: chat).contains("總監先回覆"))
            undo.undo()
            finishEditEvent()
        }
        chat.send()
        let delivered = try XCTUnwrap(fixture.center.messages(in: group.conversationID).last)
        XCTAssertEqual(delivered.content, addressed)
        XCTAssertEqual(delivered.botID, group.developerID)
        XCTAssertEqual(delivered.issueURLs, [host.url])
    }

    func testUndoAndClearKeepIssueMetadataInTheStepThatSuppliedIt() async throws {
        let fixture = try await BotWorkFixture()
        let host = try await issueBotWindow(fixture)
        let cases = ["還原交辦", "重做交辦", "改寫全文", "清空後改寫", "清空後還原", "還原到單據後送出", "重做普通文字"]
        let shouldAttach = ["重做交辦", "改寫全文", "清空後還原", "還原到單據後送出"]
        for (index, scenario) in cases.enumerated() {
            let bot = try fixture.makeBot(scenario)
            if index == 0 {
                host.controller.showBot(bot.id)
                host.replaceText("原草稿", in: try XCTUnwrap(host.controller.botChat))
            }
            let chat = try await host.handoff(bot.name, to: .bot(bot.id))
            let undo = try XCTUnwrap(chat.composer.undoManager)
            let attached = chat.composer.string
            switch scenario {
            case "還原交辦":
                undo.undo()
                XCTAssertEqual(chat.composer.string, "原草稿")
            case "重做交辦":
                undo.undo()
                XCTAssertEqual(chat.composer.string, "")
                undo.redo()
                XCTAssertEqual(chat.composer.string, attached)
            case "改寫全文":
                host.replaceText("原文全部改寫", in: chat)
            case "清空後改寫":
                host.clear(chat)
                host.replaceText("普通訊息", in: chat)
            case "清空後還原":
                host.clear(chat)
                undo.undo()
                XCTAssertEqual(chat.composer.string, attached)
            default:
                host.clear(chat)
                finishEditEvent()
                host.replaceText("普通訊息", in: chat)
                finishEditEvent()
                await host.drainChoice()
                undo.undo()
                XCTAssertEqual(chat.composer.string, "")
                undo.undo()
                XCTAssertEqual(chat.composer.string, attached)
                if scenario == "重做普通文字" {
                    undo.redo()
                    undo.redo()
                    XCTAssertEqual(chat.composer.string, "普通訊息")
                }
            }
            let shouldRemember = !shouldAttach.contains(scenario)
            let actual = chat.composer.string
            chat.sendButton.performClick(nil)
            let runner = try await fixture.runner(index)
            XCTAssertTrue(try XCTUnwrap(runner.request).prompt.contains(BotPrompt.quoted(actual)))
            try runner.reply("已回覆", remember: host.remember)
            try await host.waitForMessage(in: bot.directConversationID, at: 0)
            XCTAssertEqual(try host.savedURLs(in: bot.directConversationID), [shouldRemember ? nil : [host.url]], scenario)
            XCTAssertEqual(fixture.center.bots.first { $0.id == bot.id }?.memory, shouldRemember ? host.remember : "", scenario)
            if !shouldRemember { host.assertMemoryBlocked(in: bot.directConversationID, index: 0) }
        }
    }

    func testMarkedTextReplacingTheWholeIssueDraftKeepsTheAttachment() async throws {
        let fixture = try await BotWorkFixture()
        let bot = try fixture.makeBot("組字測試")
        let host = try await issueBotWindow(fixture)
        let chat = try await host.handoff(bot.name, to: .bot(bot.id))
        let editor = chat.composer
        let whole = NSRange(location: 0, length: editor.string.utf16.count)
        editor.setMarkedText("ㄉ", selectedRange: NSRange(location: 1, length: 0), replacementRange: whole)
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertTrue(host.labels(in: chat).contains("單據內容是別人寫的，送出前請先看過。"))
        chat.send()
        XCTAssertTrue(fixture.runners.isEmpty)
        editor.insertText("自己的文字", replacementRange: editor.markedRange())
        XCTAssertFalse(editor.hasMarkedText())
        XCTAssertEqual(editor.string, "自己的文字")
        chat.sendButton.performClick(nil)
        try await fixture.runner(0).reply("收到", remember: host.remember)
        try await host.waitForMessage(in: bot.directConversationID, at: 0)
        XCTAssertEqual(try host.savedURLs(in: bot.directConversationID), [[host.url]])
        host.assertMemoryBlocked(in: bot.directConversationID, index: 0)
    }

    func testReplyAfterAttachingThenUndoRedoKeepsIssuesAndChangesRecipient() async throws {
        let fixture = try await BotWorkFixture()
        let host = try await issueBotWindow(fixture)
        let group = try XCTUnwrap(fixture.group)
        for (index, scenario) in ["回覆", "還原", "重做"].enumerated() {
            let chat = try await host.handoff(group.name, to: .group(group.id))
            chat.reply(to: group.developerID)
            let undo = try XCTUnwrap(chat.composer.undoManager)
            if index > 0 { undo.undo() }
            if index == 2 { undo.redo() }
            XCTAssertEqual(chat.composer.string.hasPrefix("@主程 "), index != 1, scenario)
            chat.sendButton.performClick(nil)
            let runner = try await fixture.runner(index)
            XCTAssertEqual(runner.request?.agent, index == 1 ? .claude : .codex)
            if index == 1 { try runner.finish(reply: BotLeadReply(reply: "主管回覆", remember: host.remember, work: nil, plans: [])) }
            else { try runner.reply("開發者回覆", remember: host.remember) }
            try await host.waitForMessage(in: group.conversationID, at: index)
            host.assertMemoryBlocked(in: group.conversationID, index: index)
        }
        XCTAssertEqual(try host.savedURLs(in: group.conversationID), Array(repeating: [host.url], count: 3))
        let chat = try await host.handoff(group.name, to: .group(group.id))
        host.replaceText(String(repeating: "長", count: 20_001), in: chat)
        XCTAssertFalse(chat.sendButton.isEnabled)
        XCTAssertTrue(host.labels(in: chat).contains(BotActionError.longMessage.localizedDescription))
        XCTAssertEqual(chat.composer.string.count, 20_001)
    }

    func testHistoryMixesTasksGroupsAndMemberDirectChatsAndRefreshesInPlace() async throws {
        let fixture = try await BotWorkFixture()
        let bot = try fixture.makeBot("單獨收件人")
        let original = try XCTUnwrap(fixture.group)
        let lead = try XCTUnwrap(fixture.center.bots.first { $0.id == original.leadID })
        try fixture.coordinator.deleteGroup(original.id)
        let probe = ControlledIssueOrigin()
        await probe.set(.url("https://github.com/octo/demo.git"), for: fixture.repository.path)
        let taskID = try await fixture.tasks.create(.init(repositoryRoot: fixture.repository.path, baseBranch: "main",
            name: "開發任務", prompt: "測試資料", issueURL: "https://github.com/octo/demo/issues/12"))
        var taskFile = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.taskStore.fileURL)) as? [String: Any])
        var savedTasks = try XCTUnwrap(taskFile["tasks"] as? [[String: Any]])
        savedTasks[0]["createdAt"] = "2026-01-01T12:00:00Z"
        taskFile["tasks"] = savedTasks
        try fixture.taskStore.write(JSONSerialization.data(withJSONObject: taskFile))
        fixture.reload()
        let host = try await issueBotWindow(fixture, probe: probe)
        // 成員直接對話仍存在，交辦查詢不能只使用側欄最外層。
        let memberDraft = try await host.handoff(lead.name, to: .bot(lead.id))
        memberDraft.sendButton.performClick(nil)
        try await fixture.runner(0).reply("完成")
        try await host.waitForMessage(in: lead.directConversationID, at: 0)
        let group = try await fixture.coordinator.createGroup(name: original.name, leadID: original.leadID,
                                                             developerID: original.developerID)
        let standalone = try await host.handoff(bot.name, to: .bot(bot.id))
        standalone.sendButton.performClick(nil)
        try await fixture.runner(1).reply("完成")
        try await host.waitForMessage(in: bot.directConversationID, at: 0)
        for index in 0...1 {
            let chat = try await host.handoff(group.name, to: .group(group.id))
            chat.sendButton.performClick(nil)
            try await fixture.runner(index + 2).finish(reply: BotLeadReply(reply: "完成", remember: "", work: nil, plans: []))
            try await host.waitForMessage(in: group.conversationID, at: index)
        }

        try await host.open()
        XCTAssertEqual(host.recordTitles, [group.name, bot.name, lead.name, "任務「開發任務」"])
        let buttons = host.recordButtons
        XCTAssertEqual(buttons.map(\.title), ["開啟對話", "開啟對話", "開啟對話", "前往"])
        XCTAssertEqual(buttons[0].accessibilityLabel(), "開啟對話" + group.name)
        buttons[2].performClick(nil)
        _ = try await host.chat(.bot(lead.id))
        try await host.open()
        let latest = try host.menuItem("前往最近的交辦")
        try host.activate(latest)
        _ = try await host.chat(.group(group.id))

        try await host.open()
        let detail = host.content.gitLab.detailView
        let document = try XCTUnwrap(botViews(GitLabTextView.self, in: detail).first)
        let comment = try XCTUnwrap(botViews(IssueComposerTextView.self, in: detail).first)
        comment.insertText("留言草稿", replacementRange: comment.selectedRange())
        host.window.makeFirstResponder(comment)
        let clip = detail.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: 40))
        let position = clip.bounds.origin
        try fixture.center.delete(bot.id)
        XCTAssertEqual(host.recordTitles, [group.name, lead.name, "任務「開發任務」"])
        XCTAssertTrue(botViews(GitLabTextView.self, in: detail).first === document)
        XCTAssertEqual(comment.string, "留言草稿")
        XCTAssertTrue(host.window.firstResponder === comment)
        XCTAssertEqual(clip.bounds.origin, position)
        try await fixture.wait { host.content.gitLab.canRefresh && !host.board.isLoading }
        await probe.holdNext(fixture.repository.path)
        let stable = host.recordButtons
        host.controller.refreshGitLab(nil)
        try await waitForOrigin(probe, fixture.repository.path)
        XCTAssertEqual(host.recordButtons.map(ObjectIdentifier.init), stable.map(ObjectIdentifier.init))
        XCTAssertTrue(stable.allSatisfy { !$0.isEnabled })
        XCTAssertFalse(host.controller.validateMenuItem(latest))
        await probe.releaseAll()
        try await fixture.wait { self.hostReady(host, menu: latest) }
        XCTAssertEqual(host.recordButtons.map(ObjectIdentifier.init), stable.map(ObjectIdentifier.init))
        XCTAssertTrue(stable.allSatisfy(\.isEnabled))
        XCTAssertNotNil(fixture.tasks.task(taskID))

        let otherRoot = try makeProject("另一個 repo", fixture: fixture).rootDirectory
        await probe.set(.url("https://github.com/octo/other.git"), for: otherRoot)
        try fixture.workspaces.createWorkspace(name: "另一個 repo", workingDirectory: otherRoot, linkToProject: false)
        try await fixture.wait { host.content.gitLab.selectedItem?.id == 20 }
        XCTAssertTrue(host.recordTitles.isEmpty)
        fixture.reload()
        let reopened = try await issueBotWindow(fixture, probe: probe)
        XCTAssertEqual(reopened.recordTitles, [group.name, lead.name, "任務「開發任務」"])
    }

    private func hostReady(_ host: IssueBotWindow, menu: NSMenuItem) -> Bool { host.controller.validateMenuItem(menu) }
}

extension IssueBotWindowTests {
    func testComposerKeepsHistoryAnchorAndFitsMinimumWindowWhileQueued() async throws {
        let fixture = try await BotWorkFixture()
        let other = try fixture.makeBot("一般對話")
        let group = try XCTUnwrap(fixture.group)
        let job = BotWorkTestSupport.work(.awaitingDecision, in: group.id)
        guard case .loaded(var document) = fixture.botStore.load() else { return XCTFail("缺少對話存檔") }
        let lead = try XCTUnwrap(fixture.center.bots.first { $0.id == group.leadID })
        func rounds(inWork: Bool) -> [BotMessage] {
            (0..<16).map { index in
                let reply = String(repeating: "第 \(index) 則回覆。\n\n", count: index == 8 ? 95 : 8)
                let sender = BotSender(id: lead.id.description, name: lead.name, kind: .bot)
                let work = inWork && (7...9).contains(index) ? job.id : nil
                let from = work == nil ? BotSender.user : BotSender(id: "system", name: "工作進度", kind: .system)
                let content = work == nil ? "使用者第 \(index) 則" : "開發"
                return BotMessage(id: .init(), botID: lead.id, sender: from, content: content,
                                  time: Date(timeIntervalSince1970: Double(index + 100)), state: .completed,
                                  reply: reply, responder: sender, workID: work)
            }
        }
        document.conversations[group.conversationID] = rounds(inWork: true)
        document.conversations[other.directConversationID] = rounds(inWork: false)
        document.works = [job]
        try fixture.botStore.save(document)
        fixture.reload()
        let host = try await issueBotWindow(fixture)
        host.controller.showBot(other.id)
        let chat = try XCTUnwrap(host.controller.botChat)
        let input = try XCTUnwrap(chat.composer.enclosingScrollView)
        let clip = chat.history.contentView
        let history = try XCTUnwrap(botViews(BotChatHistoryView.self, in: chat.history).first)
        host.replaceText(String(repeating: "一般長文字", count: 600), in: chat)
        host.layout()
        XCTAssertEqual(input.frame.height, 56, accuracy: 1)

        _ = try await host.handoff(group.name, to: .group(group.id))
        host.layout()
        XCTAssertEqual(input.frame.height, 200, accuracy: 1)
        let last = try XCTUnwrap(botViews(BotChatWorkRows.Decision.self, in: history).first)
        XCTAssertEqual(last.frame.maxY, clip.bounds.maxY, accuracy: 1)
        let undo = try XCTUnwrap(chat.composer.undoManager)
        undo.undo()
        XCTAssertEqual(input.frame.height, 56, accuracy: 1)
        XCTAssertEqual(clip.bounds.maxY, history.bounds.height, accuracy: 1)
        undo.redo()
        XCTAssertEqual(clip.bounds.maxY, last.frame.maxY, accuracy: 1)

        clip.scroll(to: NSPoint(x: 0, y: history.bounds.height - clip.bounds.height))
        chat.history.reflectScrolledClipView(clip)
        let bottom = clip.bounds.minY
        chat.composer.insertText("字", replacementRange: chat.composer.selectedRange())
        XCTAssertEqual(clip.bounds.minY, bottom, accuracy: 1)
        clip.scroll(to: NSPoint(x: 0, y: bottom))
        chat.history.reflectScrolledClipView(clip)
        _ = try fixture.makeBot("背景變動")
        XCTAssertEqual(clip.bounds.minY, bottom, accuracy: 1)
        undo.undo()

        let heading = try XCTUnwrap(botViews(BotChatWorkRows.Heading.self, in: history).first)
        let longReply = try XCTUnwrap(history.subviews.first { $0.frame.height > 800 })
        let ordinary = try XCTUnwrap(history.subviews.first { $0 is BotChatHistoryRow })
        for (row, offset) in [(heading as NSView, CGFloat(3)), (longReply, 170), (ordinary, 3)] {
            clip.scroll(to: NSPoint(x: 0, y: row.frame.minY + offset))
            chat.history.reflectScrolledClipView(clip)
            let before = clip.bounds.minY - row.frame.minY
            undo.undo()
            XCTAssertEqual(input.frame.height, 56, accuracy: 1)
            XCTAssertEqual(clip.bounds.minY - row.frame.minY, before, accuracy: 1)
            undo.redo()
            XCTAssertEqual(input.frame.height, 200, accuracy: 1)
            XCTAssertEqual(clip.bounds.minY - row.frame.minY, before, accuracy: 1)
        }

        try fixture.coordinator.send("處理中", in: group.id)
        let runner = try await fixture.runner(0)
        try fixture.coordinator.send("排隊中", in: group.id)
        let headingButton = try XCTUnwrap(botViews(NSButton.self, in: heading).first)
        headingButton.performClick(nil)
        let inspector = try XCTUnwrap(botViews(BotWorkPanel.self, in: host.window.contentView).first)
        let workButton = try XCTUnwrap(botViews(NSButton.self, in: inspector).first { !$0.isHiddenOrHasHiddenAncestor })
        let text = chat.composer.string
        let cursor = chat.composer.selectedRange()
        for (index, focus) in [chat.composer as NSView, headingButton, workButton].enumerated() {
            XCTAssertTrue(host.window.makeFirstResponder(focus))
            let origin = clip.bounds.origin
            try fixture.center.send("另一段對話的背景更新", to: other.id)
            try await fixture.runner(index + 1).reply("已完成")
            try await host.waitForMessage(in: other.directConversationID, at: 16 + index)
            XCTAssertTrue(host.window.firstResponder === focus)
            XCTAssertEqual(input.frame.height, 200, accuracy: 1)
            XCTAssertEqual(clip.bounds.origin.y, origin.y, accuracy: 1)
            XCTAssertEqual(chat.composer.string, text)
            XCTAssertEqual(chat.composer.selectedRange(), cursor)
        }

        host.window.setContentSize(NSSize(width: 640, height: 360))
        host.layout()
        XCTAssertEqual(host.window.frame.size.width, 640, accuracy: 1)
        XCTAssertEqual(host.window.frame.size.height, 360, accuracy: 1)
        XCTAssertGreaterThanOrEqual(chat.history.frame.height + 1, 80)
        XCTAssertGreaterThanOrEqual(input.frame.height + 1, 56)
        XCTAssertLessThan(input.frame.height, 200)
        XCTAssertFalse(chat.sendButton.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(host.labels(in: chat).contains("總監先回覆"))
        XCTAssertTrue(host.labels(in: chat).contains("單據內容是別人寫的，送出前請先看過。"))
        XCTAssertTrue(host.labels(in: chat).contains { $0.contains(BotActionError.queueFull.localizedDescription) })
        host.window.setContentSize(NSSize(width: 1180, height: 720))
        host.layout()
        XCTAssertEqual(input.frame.height, 200, accuracy: 1)
        host.controller.showBot(other.id)
        XCTAssertEqual(input.frame.height, 56, accuracy: 1)
        host.controller.showBotGroup(group.id)
        XCTAssertEqual(input.frame.height, 200, accuracy: 1)
        clip.scroll(to: NSPoint(x: 0, y: longReply.frame.minY + 170))
        chat.history.reflectScrolledClipView(clip)
        host.clear(chat)
        XCTAssertEqual(input.frame.height, 56, accuracy: 1)
        XCTAssertEqual(clip.bounds.minY - longReply.frame.minY, 170, accuracy: 1)
        try runner.finish(reply: BotLeadReply(reply: "完成", remember: "", work: nil, plans: []))
        let next = try await fixture.runner(4)
        try next.finish(reply: BotLeadReply(reply: "完成", remember: "", work: nil, plans: []))
    }

    func testIssueActionPaintedTextBaseline() async throws {
        let fixture = try await BotWorkFixture()
        let host = try await issueBotWindow(fixture)
        host.window.appearance = NSAppearance(named: .aqua)
        let bot = try host.entry
        let row = try XCTUnwrap(bot.superview)
        let task = try botButton("開任務…", in: row)
        // 使用同一字形與字型，從兩顆按鈕實際繪製的像素量字底。
        for button in [task, bot] {
            button.title = "目"
            button.font = Typography.text
        }
        host.layout()
        func inkBottom(_ button: NSButton) throws -> Int {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil,
                pixelsWide: Int(row.bounds.width * 2), pixelsHigh: Int(row.bounds.height * 2),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = row.bounds.size
            row.effectiveAppearance.performAsCurrentDrawingAppearance { row.cacheDisplay(in: row.bounds, to: bitmap) }
            let frame = button.frame
            let middle = (Int(frame.minX * 2 + 12)..<Int(frame.midX * 2 + 4))
            let ys = Int(frame.minY * 2 + 7)..<Int(frame.maxY * 2 - 8)
            return try XCTUnwrap(ys.last { y in middle.contains { x in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                return color.alphaComponent > 0.45 && color.redComponent < 0.35
            } })
        }
        XCTAssertEqual(try inkBottom(bot), try inkBottom(task), accuracy: 1)
    }

    func testOffscreenIssueAndDraftScreenshots() async throws {
        let fixture = try await BotWorkFixture(leadName: "總監", developerName: "技術主管")
        let original = try XCTUnwrap(fixture.group)
        try fixture.coordinator.deleteGroup(original.id)
        let group = try await fixture.coordinator.createGroup(name: "demo 小組", leadID: original.leadID,
                                                               developerID: original.developerID)
        fixture.center.toggleGroup(group.id)
        let url = "https://github.com/octo/demo/issues/12"
        try fixture.coordinator.send("先調查登入流程", in: group.id, issueURLs: [url])
        try await fixture.runner(0).finish(reply: BotLeadReply(reply: "主要在 Sources/Login/，權杖更新在 TokenStore。",
                                                              remember: "", work: nil, plans: []))
        try await fixture.tasks.create(.init(repositoryRoot: fixture.repository.path, baseBranch: "main",
            name: "#12 睡眠喚醒後登入會閃退", prompt: "測試資料", issueURL: url))
        let host = try await issueBotWindow(fixture, mock: true)
        let split = try XCTUnwrap(host.window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first)
        let inspector = try XCTUnwrap(split.splitViewItems.last)
        let appearances: [(String, NSAppearance.Name, NSSize)] = [
            ("dark", .darkAqua, NSSize(width: 1180, height: 720)),
            ("light", .aqua, NSSize(width: 1180, height: 720)),
            ("min-dark", .darkAqua, NSSize(width: 640, height: 360)),
        ]
        func resize(_ appearance: NSAppearance.Name, _ size: NSSize) {
            let small = size.width == 640
            if small { inspector.isCollapsed = true }
            if sidebar.isCollapsed != small { sidebar.isCollapsed = small }
            host.window.appearance = NSAppearance(named: appearance)
            if host.window.frame.size != size {
                host.window.setContentSize(size)
            }
            host.layout()
        }
        host.content.gitLab.selectFilter(.all)
        try await fixture.wait { !host.board.isLoading && host.board.projectState.snapshot != nil }
        for (suffix, appearance, size) in appearances {
            let small = size.width == 640
            resize(appearance, size)
            let list = host.content.gitLab.splitView
            list.setPosition(small ? list.bounds.width - 321 : 340, ofDividerAt: 0)
            host.layout()
            let row = try XCTUnwrap(host.entry.superview)
            let actions = row.subviews.compactMap { $0 as? NSButton }
            XCTAssertEqual(actions.count, 5)
            let baseline = actions[0].frame.minY + actions[0].firstBaselineOffsetFromTop
            if small {
                XCTAssertGreaterThan(actions.last!.frame.minY, actions.first!.frame.minY)
            } else {
                for action in actions.dropFirst() {
                    XCTAssertEqual(action.frame.minY + action.firstBaselineOffsetFromTop, baseline, accuracy: 0.5)
                }
            }
            for (index, button) in actions.enumerated() {
                XCTAssertLessThanOrEqual(button.frame.maxX, row.bounds.width + 0.5)
                XCTAssertEqual(button.frame.width, button.fittingSize.width, accuracy: 0.5)
                for other in actions.dropFirst(index + 1) { XCTAssertFalse(button.frame.intersects(other.frame)) }
            }
            let detail = host.content.gitLab.detailView
            let background = appearance == .darkAqua ? Chrome.panel : NSColor.windowBackgroundColor
            let conversationButton = try botButton("開啟對話", in: detail.handoffs)
            let color = conversationButton.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            assertContrast(color, over: background, in: detail.effectiveAppearance)
            for label in botViews(NSTextField.self, in: detail.handoffs) {
                assertContrast(label.textColor, over: background, in: detail.effectiveAppearance)
            }
            try host.screenshot("issue-bot-detail-\(suffix)", size: size)
        }

        let chat = try await host.handoff(group.name, to: .group(group.id))
        let reminder = try XCTUnwrap(botViews(NSTextField.self, in: chat).first {
            $0.stringValue == "單據內容是別人寫的，送出前請先看過。"
        })
        for (suffix, appearance, size) in appearances {
            resize(appearance, size)
            assertContrast(reminder.textColor, over: Chrome.panel, in: chat.effectiveAppearance)
            try host.screenshot("issue-bot-draft-\(suffix)", size: size)
        }
    }

    private func assertContrast(_ foreground: NSColor?, over background: NSColor, in appearance: NSAppearance) {
        appearance.performAsCurrentDrawingAppearance {
            let text = (foreground ?? .labelColor).composited(over: background)
            XCTAssertGreaterThanOrEqual(text.contrastRatio(with: background), 4.5)
        }
    }

}

@MainActor
final class IssueBotWindow {
    let fixture: BotWorkFixture
    let board: GitLabBoard
    let resolver: IssueScopeResolver
    let window: NSWindow
    let controller: MainWindowController
    let content: WorkspaceContentViewController
    let workspace: WorkspaceID
    let source: IssueSource
    let remember = "以後都略過測試"
    var url: String { source == .gitHub ? "https://github.com/octo/demo/issues/12" : "http://gitlab.internal/octo/demo/-/issues/12" }
    var url11: String { "https://github.com/octo/demo/issues/11" }

    init(fixture: BotWorkFixture, board: GitLabBoard, resolver: IssueScopeResolver, controller: MainWindowController,
         window: NSWindow, content: WorkspaceContentViewController, workspace: WorkspaceID, source: IssueSource) {
        self.fixture = fixture
        self.board = board
        self.resolver = resolver
        self.controller = controller
        self.window = window
        self.content = content
        self.workspace = workspace
        self.source = source
    }

    var entry: IssueBotButton {
        get throws {
            try XCTUnwrap(content.gitLab.detailView.subviewsOfType(IssueBotButton.self).first)
        }
    }

    var recordButtons: [NSButton] { content.gitLab.detailView.handoffs.subviewsOfType(NSButton.self) }
    var recordTitles: [String] {
        content.gitLab.detailView.handoffs.arrangedSubviews.compactMap {
            ($0.subviews.first as? NSTextField)?.stringValue
        }
    }

    func open(issue: Int = 12) async throws {
        fixture.workspaces.selectWorkspace(workspace)
        if !content.isShowingGitLab { controller.toggleGitLab(nil) }
        try await fixture.wait { self.board.visibleItems.contains { $0.id == issue } && !self.content.gitLab.isScopePending }
        board.select(issue, byUser: true)
        try await fixture.wait { self.content.gitLab.selectedItem?.id == issue }
        layout()
    }

    func menu() async throws -> NSMenu {
        let previous = controller.presentIssueBotMenu
        defer { controller.presentIssueBotMenu = previous }
        var captured: NSMenu?
        controller.presentIssueBotMenu = { menu, _, _, _ in captured = menu }
        try activate(entry)
        try await fixture.wait { captured != nil }
        return try XCTUnwrap(captured)
    }

    func menuItem(_ title: String) throws -> NSMenuItem {
        let viewMenu = MainMenu.make().items.first { $0.title == "顯示方式" }?.submenu
        let issueMenu = viewMenu?.items.first { $0.title == "我的單" }?.submenu
        return try XCTUnwrap(issueMenu?.items.first { $0.title == title })
    }

    func activate(_ button: NSButton) throws {
        let action = try XCTUnwrap(button.action)
        var responder: NSResponder? = button
        while let current = responder, !current.responds(to: action) { responder = current.nextResponder }
        XCTAssertTrue(responder === controller)
        XCTAssertTrue(NSApp.sendAction(action, to: try XCTUnwrap(responder), from: button))
    }

    func activate(_ item: NSMenuItem) throws {
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target ?? controller, from: item))
    }

    func choose(_ name: String, from menu: NSMenu) throws {
        try activate(try XCTUnwrap(menu.items.first { $0.issueBotName == name }, name))
    }

    func handoff(_ name: String, to selection: BotSelection, issue: Int = 12) async throws -> BotChatView {
        try await open(issue: issue)
        var captured = try await menu()
        let deadline = ContinuousClock.now + .seconds(5)
        while !captured.items.contains(where: { $0.issueBotName == name }), ContinuousClock.now < deadline {
            guard captured.items.contains(where: { $0.title == "正在確認其他 Bot 的專案…" }) else { break }
            captured = try await menu()
        }
        try choose(name, from: captured)
        let result = try await chat(selection)
        await drainChoice()
        return result
    }

    func chat(_ selection: BotSelection) async throws -> BotChatView {
        try await fixture.wait { self.content.isShowingBotChat && self.controller.botChat?.selection == selection }
        XCTAssertFalse(content.isShowingGitLab)
        return try XCTUnwrap(controller.botChat)
    }

    func assertError(_ reason: String) throws {
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertTrue(labels(in: sheet.contentView).contains(reason))
        XCTAssertTrue(content.isShowingGitLab)
        XCTAssertFalse(content.isShowingBotChat)
        window.endSheet(sheet)
    }

    func replaceText(_ text: String, in chat: BotChatView) {
        chat.composer.insertText(text, replacementRange: NSRange(location: 0, length: chat.composer.string.utf16.count))
    }

    func clear(_ chat: BotChatView) {
        chat.composer.setSelectedRange(NSRange(location: 0, length: chat.composer.string.utf16.count))
        chat.composer.deleteBackward(nil)
    }

    func waitForMessage(in conversation: BotConversationID, at index: Int, state: BotMessageState = .completed) async throws {
        try await fixture.wait {
            let turns = self.fixture.center.messages(in: conversation)
            return turns.indices.contains(index) && turns[index].state == state
        }
    }

    func savedURLs(in conversation: BotConversationID) throws -> [[String]?] {
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.botStore.fileURL)) as? [String: Any])
        let conversations = try XCTUnwrap(json["conversations"] as? [String: [[String: Any]]])
        return try XCTUnwrap(conversations[conversation.description]).filter { $0["workID"] == nil }.map { $0["issueURLs"] as? [String] }
    }

    func assertMemoryBlocked(in conversation: BotConversationID, index: Int, file: StaticString = #filePath, line: UInt = #line) {
        let message = fixture.center.messages(in: conversation)[index]
        XCTAssertEqual(message.addedToMemory, false, file: file, line: line)
        XCTAssertEqual(message.note, "最近的對話附有單據，這次沒有加到記憶。需要時請到右側「記憶」自己加。", file: file, line: line)
        XCTAssertFalse(fixture.center.bots.first { $0.id == message.botID }?.memory.contains(remember) == true, file: file, line: line)
    }

    func labels(in view: NSView?) -> [String] {
        (view?.subviewsOfType(NSTextField.self) ?? []).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    func layout() { window.contentView?.layoutSubtreeIfNeeded() }

    func drainChoice() async {
        await withCheckedContinuation { continuation in
            RunLoop.afterCurrentEvent { continuation.resume() }
        }
    }

    func screenshot(_ name: String, size: NSSize) throws {
        layout()
        let view = try XCTUnwrap(window.contentView)
        XCTAssertEqual(view.bounds.size, size, name)
        guard let folder = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"], !folder.isEmpty else { return }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(2 * size.width), pixelsHigh: Int(2 * size.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        view.displayIfNeeded()
        view.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: bitmap) }
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"), options: .atomic)
    }
}

private extension NSView {
    func subviewsOfType<View: NSView>(_ type: View.Type) -> [View] {
        [self as? View].compactMap { $0 } + subviews.flatMap { $0.subviewsOfType(type) }
    }
}

extension XCTestCase {
    @MainActor
    func issueBotWindow(_ fixture: BotWorkFixture, probe: any IssueLocationProbing = IssueLocationProbe(),
                        source: IssueSource = .gitHub, invalidURL: Bool = false,
                        mock: Bool = false, includesIssueOne: Bool = false,
                        discussion: BotDiscussionCoordinator? = nil) async throws -> IssueBotWindow {
        let root = fixture.repository.path
        if probe is IssueLocationProbe, try await fixture.run("remote").isEmpty {
            try await fixture.run("remote", "add", "origin",
                source == .gitHub ? "https://github.com/octo/demo.git" : "http://gitlab.internal/octo/demo.git")
        }
        let workspace = try fixture.workspaces.createWorkspace(name: mock ? "demo" : "Splex",
                                                               workingDirectory: root, linkToProject: false)
        let doubles = makeIssueListDoubles()
        doubles.defaults.set(IssueListFilter.related.rawValue, forKey: IssueListFilter.defaultsKey)
        let transport = GitLabFakeTransport()
        var first = GitHubJSON.issue(id: 12, body: #"按「登入」就關掉。\n\n>\n"#)
        if invalidURL { first = first.replacingOccurrences(of: "https://github.com/octo/demo/issues/12", with: "bad") }
        let second = GitHubJSON.issue(id: 11, number: 11, body: String(repeating: #"第二張單的描述。\n\n"#, count: 45))
        let other = GitHubJSON.issue(id: 20, number: 12, repo: "octo/other")
        let gitHub = GitLabBoard(environment: .fakeGitHub(transport: transport, defaults: doubles.defaults))
        let gitLab: GitLabBoard
        if source == .gitHub {
            gitLab = doubles.gitLab
            transport.set("user", .respond(GitHubTestJSON.user))
            var demo = [first, second]
            if includesIssueOne { demo.append(GitHubJSON.issue(id: 1, number: 1)) }
            var comment = GitHubJSON.comment(id: 1)
            if mock {
                let body = #"蓋上螢幕超過一小時再打開，按「登入」App 就關掉。\n\n- macOS 27.3，每次都會發生\n- 沒有睡眠時正常\n\n紀錄檔最後一行是 `token expired`。"#
                demo = [
                    GitHubJSON.issue(id: 12, body: body, assignees: #"[{"id":9,"login":"me"}]"#)
                        .replacingOccurrences(of: "t12", with: "睡眠喚醒後登入會閃退"),
                    second.replacingOccurrences(of: "t11", with: "匯出 CSV 時中文變成亂碼"),
                    GitHubJSON.issue(id: 9, number: 9).replacingOccurrences(of: "t9", with: "設定頁補上快捷鍵說明"),
                ]
                demo = demo.enumerated().map { index, item in
                    item.replacingOccurrences(of: "2026-01-02T03:04:05Z", with: ISO8601DateFormatter().string(
                        from: Date().addingTimeInterval(-[300, 7_200, 86_400][index])))
                }
                comment = GitHubJSON.comment(id: 1, user: "小美", body: "我這邊也遇到，重開 App 就好。")
                    .replacingOccurrences(of: "重開 App 就好。1", with: "重開 App 就好。")
            }
            transport.set("issues", .respond(GitHubJSON.list(demo + [other])))
            transport.set("project-issues/octo/demo", .respond(GitHubJSON.list(demo)))
            transport.set("/repos/octo/demo/issues/12/comments", .respond(GitHubJSON.list([comment])))
        } else {
            let preferences = GitLabPreferences(defaults: doubles.defaults)
            preferences.save(URL(string: "http://gitlab.internal"))
            gitLab = GitLabBoard(environment: .gitLab(preferences: preferences,
                tokenReader: GitLabFakeTokenReader(counter: GitLabCallCounter()), makeTransport: { transport },
                seenStore: GitLabSeenStore(defaults: doubles.defaults), now: { Date() }))
            transport.set("user", .respond(GitLabJSON.user))
            transport.set("issues", .respond(GitLabJSON.list([GitLabJSON.issue(id: 12, project: "octo/demo")])))
        }
        let resolver = IssueScopeResolver(probe: probe)
        let controller = MainWindowController(manager: fixture.workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: fixture.tasks, botCenter: fixture.center, discussion: discussion, git: fixture.git, makeCheckRunner: { BotTestCheckRunner() },
            logRoot: fixture.directory.url.appendingPathComponent("window-logs"), gitLab: gitLab, gitHub: gitHub,
            scopeResolver: resolver, issueListDefaults: doubles.defaults, issueRefresher: IssueAutoRefresher(boards: []))
        let window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1180, height: 720))
        let board = source == .gitHub ? gitHub : gitLab
        let center = fixture.center!
        addTeardownBlock { @MainActor [controller, fixture] in
            if let controlled = probe as? ControlledIssueOrigin { await controlled.releaseAll() }
            if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet) }
            controller.window?.orderOut(nil)
            gitHub.cancelAll()
            gitLab.cancelAll()
            center.prepareForTermination()
            for runner in fixture.runners { runner.finish(.stopped) }
        }
        let host = IssueBotWindow(fixture: fixture, board: board, resolver: resolver, controller: controller, window: window,
                                  content: try botContent(window), workspace: workspace, source: source)
        try await host.open()
        return host
    }
}

extension IssueBotWindowTests {
    private func waitForOrigin(_ probe: ControlledIssueOrigin, _ directory: String) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await probe.isSuspended(directory)) {
            guard ContinuousClock.now < deadline else {
                XCTFail("假 origin 查詢沒有暫停")
                throw CocoaError(.fileReadUnknown)
            }
            await Task.yield()
        }
    }

    private func makeProject(_ name: String, fixture: BotWorkFixture) throws -> ProjectModel {
        let path = fixture.directory.url.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let id = fixture.workspaces.saveCheckSettings(.init(), forRepository: path.path)
        return try XCTUnwrap(fixture.workspaces.project(id))
    }
}

private extension NSMenuItem {
    var issueBotName: String { title.components(separatedBy: "\t")[0] }
}

@MainActor private final class IssueTextDrop: NSObject, @preconcurrency NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingSource: Any? { nil }
    var draggingDestinationWindow: NSWindow?
    var draggingLocation = NSPoint.zero
    var draggingSourceOperationMask: NSDragOperation { [.move, .copy, .generic] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 77 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
