import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotDiscussionTests: XCTestCase {
    func testSimulatedRepliesAcrossNonGitProjectsAndAgentCombinations() async throws {
        for agents: [TaskAgent] in [[.claude, .codex], [.claude, .claude], [.codex, .codex],
                                    [.claude, .codex, .claude, .codex, .claude, .codex]] {
            let f = try BotDiscussionFixture()
            let bots = try agents.enumerated().map { try f.bot("成員\($0.offset)", agent: $0.element) }
            let controller = try f.window(self)
            controller.groupBotAction(try groupAction(.createDiscussion))
            let sheet = try XCTUnwrap(controller.window?.attachedSheet?.windowController as? BotDiscussionSheet)
            sheet.name.stringValue = "規格討論"
            for bot in bots { try botButton(bot.name, in: sheet.window?.contentView).performClick(nil) }
            sheet.saveSheet()
            let group = try XCTUnwrap(sheet.savedGroup)
            try await f.wait { controller.botChat?.discussionID == group.id }
            XCTAssertEqual(group.hostID, bots[0].id)
            XCTAssertEqual(group.members.map(\.botID), bots.map(\.id))
            let chat = try XCTUnwrap(controller.botChat)
            for index in 0..<2 {
                let recipient = bots[index]
                let content = index == 0 ? "請說明" : "@\(recipient.name) 請回覆"
                chat.composer.string = content
                chat.textDidChange(Notification(name: NSText.didChangeNotification))
                XCTAssertTrue(botViews(NSTextField.self, in: chat).contains { $0.stringValue == "\(recipient.name)先回覆" })
                chat.send()
                let request = try await f.request(index)
                XCTAssertEqual(request.agent, recipient.agent)
                XCTAssertEqual(request.permission, .readOnly)
                XCTAssertEqual(request.directory.path, group.members[index].projectRoot)
                for bot in bots {
                    XCTAssertTrue(request.prompt.contains(bot.name))
                    XCTAssertTrue(request.prompt.contains(bot.responsibility))
                    XCTAssertTrue(request.prompt.contains(try XCTUnwrap(f.manager.project(bot.projectID)?.name)))
                }
                if index == 1 { XCTAssertTrue(request.prompt.contains("模擬第 0 則回覆")) }
                try f.runners[index].handoff("模擬第 \(index) 則回覆")
                try await f.wait { f.discussion.state(group.id) == .idle }
            }
        }
    }

    func testSimulatedLeadReplyAndRetryCannotDispatchOrWriteMemory() async throws {
        let work = try await BotWorkFixture()
        let host = try work.makeBot("規格助理")
        let other = try work.makeBot("核對助理", agent: .claude)
        let runner = BotFakeRunner()
        let retry = BotFakeRunner()
        let sender = BotFakeRunner()
        let receiver = BotFakeRunner()
        let final = BotFakeRunner()
        var runners = [runner, retry, sender, receiver, final]
        try work.center.rewriteMemory(host.id, memory: "回答者的合成記憶")
        try work.center.rewriteMemory(other.id, memory: "成員的合成記憶")
        let store = BotDiscussionStore(fileURL: work.directory.url.appendingPathComponent("bot-discussions.json"))
        let discussion = BotDiscussionCoordinator(center: work.center, store: store, project: work.workspaces.project,
                                                  makeRunner: { runners.removeFirst() })
        let group = try discussion.create(name: "隔離討論", members: [host.id, other.id], hostID: host.id)
        let oldBranches = try await work.run("branch", "--list")
        let oldWorktrees = try await work.run("worktree", "list")
        let id = try discussion.send("派工並請記住", in: group.id)
        try await work.wait { runner.request != nil }
        runner.finish(.failed("模擬失敗"))
        try await work.wait { discussion.state(group.id) == .retryable }
        try discussion.perform(.retry(id), in: group.id)
        try await work.wait { retry.request != nil }
        let brief = BotWorkTestSupport.brief
        let reply = BotLeadReply(reply: "模擬討論回覆", remember: "不要寫入的模擬文字", work: brief, plans: [brief])
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(reply)) as? [String: Any])
        payload["next"] = NSNull()
        let data = try JSONSerialization.data(withJSONObject: payload)
        for run in [runner, retry] {
            let request = try XCTUnwrap(run.request)
            XCTAssertEqual(request.permission, .readOnly)
            XCTAssertTrue(request.schema.accepts(data))
            XCTAssertFalse(request.schema.json.contains("plans"))
            XCTAssertTrue(request.prompt.contains("回答者的合成記憶"))
            XCTAssertFalse(request.prompt.contains("成員的合成記憶"))
        }
        retry.finish(.completed(data))
        try await work.wait { discussion.state(group.id) == .idle }
        XCTAssertEqual(discussion.messages(group.id).last?.reply, reply.reply)
        XCTAssertTrue(discussion.messages(group.id).last?.note?.contains("討論小組不會自動加到記憶") == true)
        try discussion.send("請把資料交接給核對助理", in: group.id)
        try await work.wait { sender.request != nil }
        XCTAssertEqual(sender.request?.permission, .readOnly)
        try sender.handoff("規格已備妥", to: other.name, message: "請核對")
        try await work.wait { receiver.request != nil }
        XCTAssertEqual(receiver.request?.permission, .readOnly)
        payload["next"] = ["to": host.name, "message": "請總結"]
        let handoff = try JSONSerialization.data(withJSONObject: payload)
        XCTAssertTrue(receiver.request?.schema.accepts(handoff) == true)
        receiver.finish(.completed(handoff))
        try await work.wait { final.request != nil }
        XCTAssertEqual(final.request?.permission, .readOnly)
        XCTAssertEqual(discussion.messages(group.id).dropLast().last?.reply, reply.reply)
        XCTAssertEqual(discussion.messages(group.id).last?.sender.name, other.name)
        XCTAssertEqual(discussion.messages(group.id).last?.botID, host.id)
        try final.handoff("總結完成")
        try await work.wait { discussion.state(group.id) == .idle }
        XCTAssertTrue(work.tasks.tasks.isEmpty)
        XCTAssertTrue(work.center.works.isEmpty)
        XCTAssertEqual(work.workspaces.selectedWorkspace?.id, work.selected)
        XCTAssertEqual(work.center.bots.first { $0.id == host.id }?.memory, "回答者的合成記憶")
        XCTAssertEqual(work.center.bots.first { $0.id == other.id }?.memory, "成員的合成記憶")
        let branches = try await work.run("branch", "--list")
        let worktrees = try await work.run("worktree", "list")
        XCTAssertEqual(branches, oldBranches)
        XCTAssertEqual(worktrees, oldWorktrees)
        try work.center.send("請記住", to: host.id)
        try await work.runner(0).reply("收到", remember: "單獨對話可以更新")
        try await work.wait { work.center.bots.first { $0.id == host.id }?.memory.contains("單獨對話可以更新") == true }
    }

    func testEveryDiscussionWriteIsAtomicAndFailedResultsStayLocal() async throws {
        let f = try BotDiscussionFixture()
        let bots = try [f.bot("甲"), f.bot("乙")]
        f.failWrite = true
        XCTAssertThrowsError(try f.create(bots))
        XCTAssertTrue(f.discussion.groups.isEmpty)
        XCTAssertEqual(f.writes, [])
        f.failWrite = false
        let group = try f.create(bots)
        let other = try f.create([f.bot("丙"), f.bot("丁")])
        let chat = BotChatView(center: f.center)
        chat.show(group, in: f.discussion)
        chat.composer.string = "草稿保留"
        chat.textDidChange(Notification(name: NSText.didChangeNotification))
        f.failWrite = true
        chat.send()
        XCTAssertEqual(chat.composer.string, "草稿保留")
        XCTAssertEqual(f.writes.count, 2)
        XCTAssertTrue(f.runners.isEmpty)
        XCTAssertTrue(f.discussion.messages(group.id).isEmpty)
        XCTAssertNotNil(f.discussion.persistenceError(group.id))
        XCTAssertThrowsError(try f.discussion.perform(.toggle, in: group.id))
        XCTAssertFalse(try XCTUnwrap(f.discussion.group(group.id)).collapsed)
        XCTAssertThrowsError(try f.discussion.perform(.delete, in: group.id))
        XCTAssertEqual(f.discussion.groups.count, 2)

        f.failWrite = false
        chat.send()
        XCTAssertTrue(chat.composer.string.isEmpty)
        _ = try await f.request(0)
        XCTAssertEqual(f.disk.discussions[0].round?.used, 1)
        XCTAssertEqual(f.disk.discussions[0].messages.last?.message.state, .working)
        XCTAssertEqual(f.writes.count, 3)
        f.failWrite = true
        try f.runners[0].handoff("還沒存好的回答")
        try await f.wait { f.discussion.state(group.id) == .unsaved }
        XCTAssertEqual(f.discussion.statusText(group.id), "回覆還沒存好")
        XCTAssertNil(f.discussion.messages(group.id).last?.reply)
        XCTAssertThrowsError(try f.discussion.perform(.saveAgain, in: group.id))
        XCTAssertEqual(f.writes.count, 3)
        f.failWrite = false
        try f.discussion.send("另一組的訊息", in: other.id)
        _ = try await f.request(1)
        try f.runners[1].handoff("另一組成功")
        try await f.wait { f.discussion.state(other.id) == .idle }
        XCTAssertNil(f.disk.discussions[0].messages.last?.message.reply)
        XCTAssertEqual(f.disk.discussions[1].messages.last?.message.reply, "另一組成功")
        try f.discussion.perform(.saveAgain, in: group.id)
        XCTAssertEqual(f.writes.count, 6)
        XCTAssertEqual(f.runners.count, 2)
        XCTAssertEqual(f.disk.discussions[0].messages.map { $0.message.id }, f.discussion.messages(group.id).map(\.id))
        XCTAssertEqual(f.disk.discussions[0].messages.last?.message.reply, f.discussion.messages(group.id).last?.reply)

        let id = try f.discussion.send("停止後存檔失敗", in: group.id)
        _ = try await f.request(2)
        try f.discussion.perform(.stop, in: group.id)
        f.failWrite = true
        try f.runners[2].handoff("停止後回覆必須丟掉")
        try await f.wait { f.discussion.state(group.id) == .unsaved }
        XCTAssertEqual(f.disk.discussions[0].messages.last?.message.state, .working)
        f.failWrite = false
        try f.discussion.perform(.saveAgain, in: group.id)
        XCTAssertEqual(f.disk.discussions[0].messages.last?.message.state, .stopped)
        XCTAssertNil(f.disk.discussions[0].messages.last?.message.reply)
        f.failWrite = true
        XCTAssertThrowsError(try f.discussion.perform(.retry(id), in: group.id))
        XCTAssertEqual(f.discussion.group(group.id)?.round?.used, 1)
        XCTAssertEqual(f.runners.count, 3)
        f.failWrite = false
        try f.discussion.perform(.delete, in: group.id)
        let restored = f.makeDiscussion(center: f.oldCenter())
        XCTAssertEqual(restored.groups.map(\.id), [other.id])
        XCTAssertNil(f.center.discussionMembership?(bots[0].id))
    }

    func testRoutingPrefersLongestCurrentNameAndExactIdentity() async throws {
        let f = try BotDiscussionFixture()
        let first = try f.bot("主程")
        let host = try f.bot("主程二")
        let third = try f.bot("主程二號")
        let deleted = try f.bot("重名")
        let group = try f.create([first, host, third, deleted], host: host)
        let old = f.oldCenter()
        try old.delete(deleted.id)
        let new = try old.create(deleted.configuration)
        let discussion = f.makeDiscussion(center: f.oldCenter())
        for (text, expected) in [("@主程", first.id), ("@主程二", host.id), ("@主程二號", third.id),
                                 ("@主程幫我看", first.id), ("@主程三", first.id), ("@沒有這個人", host.id),
                                 ("中間的 @主程", host.id)] {
            XCTAssertEqual(try discussion.recipient(text, in: group.id).id, expected)
        }
        XCTAssertThrowsError(try discussion.recipient("@重名", in: group.id))
        XCTAssertThrowsError(try discussion.recipient("@重名", in: group.id, preferred: deleted.id))
        XCTAssertThrowsError(try discussion.recipient("@重名", in: group.id, preferred: new.id))
        try old.delete(new.id)
        var sameName = third.configuration
        sameName.name = deleted.name
        try old.edit(third.id, configuration: sameName)
        let bothNames = f.makeDiscussion(center: f.oldCenter())
        XCTAssertEqual(try bothNames.recipient("@重名", in: group.id).id, third.id)
        XCTAssertThrowsError(try bothNames.recipient("@重名", in: group.id, preferred: deleted.id))
        let id = try f.discussion.send("原訊息", in: group.id, preferred: third.id)
        _ = try await f.request(0)
        f.runners[0].finish(.failed("模擬錯誤"))
        try await f.wait { f.discussion.state(group.id) == .retryable }
        var config = third.configuration
        config.name = "新名字"
        try f.center.edit(third.id, configuration: config)
        try f.discussion.perform(.retry(id), in: group.id)
        let request = try await f.request(1)
        XCTAssertTrue(request.prompt.contains("新名字"))
        XCTAssertEqual(f.discussion.messages(group.id).last?.botID, third.id)
        try f.runners[1].handoff("完成")
        try await f.wait { f.discussion.state(group.id) == .idle }
    }

    func testPausedHostRoutesForwardInMemberOrderThenWraps() async throws {
        for wraps in [false, true] {
            let f = try BotDiscussionFixture()
            let first = try f.bot("甲")
            let host = try f.bot("乙")
            let next = try f.bot("丙")
            let bots = wraps ? try [first, f.bot("丁"), host, next] : [first, host, next]
            let group = try f.create(bots, host: host)
            let expected = wraps ? first : next
            for bot in wraps ? [host, next] : [host] {
                let project = try XCTUnwrap(f.manager.project(bot.projectID))
                try FileManager.default.moveItem(atPath: project.rootDirectory, toPath: project.rootDirectory + "-移走")
            }

            let controller = try f.window(self)
            controller.showBotDiscussion(group.id)
            let chat = try XCTUnwrap(controller.botChat)
            chat.composer.string = "請先回答"
            chat.textDidChange(Notification(name: NSText.didChangeNotification))
            XCTAssertTrue(botViews(NSTextField.self, in: chat).contains { $0.stringValue == "\(expected.name)先回覆" })
            XCTAssertTrue(chat.sendButton.isEnabled)
            chat.send()
            let request = try await f.request(0)
            XCTAssertEqual(f.discussion.messages(group.id).last?.botID, expected.id)
            XCTAssertEqual(request.directory.path, group.members.first { $0.botID == expected.id }?.projectRoot)
            try f.runners[0].handoff("模擬完成")
            try await f.wait { f.discussion.state(group.id) == .idle }
        }
    }

    func testStopWaitsForCleanupAndSixAttemptsExhaustTheRound() async throws {
        let f = try BotDiscussionFixture()
        let group = try f.create([f.bot("甲"), f.bot("乙")])
        var id = try f.discussion.send("原訊息", in: group.id)
        for index in 0..<6 {
            _ = try await f.request(index)
            let runner = f.runners[index]
            assertActions(f.discussion, group.id, send: false, stop: true, retry: false, save: false, delete: false)
            if index == 0 {
                try f.discussion.perform(.stop, in: group.id)
                XCTAssertEqual(runner.stops, [false])
                XCTAssertEqual(f.discussion.state(group.id), .stopping)
                assertActions(f.discussion, group.id, send: false, stop: false, retry: false, save: false, delete: false)
                XCTAssertThrowsError(try f.discussion.perform(.stop, in: group.id))
                try f.discussion.perform(.toggle, in: group.id)
                try runner.handoff("收尾才收到的回覆")
            } else {
                runner.timeOut()
                XCTAssertEqual(f.discussion.state(group.id), .answering)
                XCTAssertThrowsError(try f.discussion.perform(.retry(id), in: group.id))
                runner.finish(.failed("CLI 回覆逾時。"))
            }
            try await f.wait { f.discussion.state(group.id) == (index == 5 ? .exhausted : .retryable) }
            XCTAssertEqual(f.discussion.messages(group.id).last?.state, index == 0 ? .stopped : .failed)
            XCTAssertNil(f.discussion.messages(group.id).last?.reply)
            if index < 5 {
                assertActions(f.discussion, group.id, send: true, stop: false, retry: true, save: false, delete: true)
                try f.discussion.perform(.retry(id), in: group.id)
                id = try XCTUnwrap(f.discussion.messages(group.id).last?.id)
            }
        }
        assertActions(f.discussion, group.id, send: true, stop: false, retry: false, save: false, delete: true)
        XCTAssertEqual(f.discussion.statusText(group.id), "已達 6 次，可以繼續討論")
        XCTAssertThrowsError(try f.discussion.perform(.retry(id), in: group.id))
        for old in f.discussion.messages(group.id).dropLast() {
            XCTAssertThrowsError(try f.discussion.perform(.retry(old.id), in: group.id))
        }
        XCTAssertEqual(f.disk.discussions[0].round?.used, 6)
        XCTAssertEqual(f.runners.count, 6)
        try f.discussion.send("重開一組", in: group.id)
        _ = try await f.request(6)
        try f.runners[6].handoff("完成")
        try await f.wait { f.discussion.state(group.id) == .idle }
        XCTAssertThrowsError(try f.discussion.perform(.stop, in: group.id))
        assertActions(f.discussion, group.id, send: true, stop: false, retry: false, save: false, delete: true)
    }

    func testQuitAndCrashRecoverWorkingTurnsWithoutSavingOrRestarting() async throws {
        let f = try BotDiscussionFixture()
        let first = try f.create([f.bot("甲"), f.bot("乙")])
        let second = try f.create([f.bot("丙"), f.bot("丁")])
        let third = try f.create([f.bot("戊"), f.bot("己")])
        for (index, group) in [first, second, third].enumerated() {
            try f.discussion.send("回答中", in: group.id)
            _ = try await f.request(index)
        }
        try f.discussion.perform(.stop, in: second.id)
        f.failWrite = true
        try f.runners[2].handoff("結束後消失")
        try await f.wait { f.discussion.state(third.id) == .unsaved }
        assertActions(f.discussion, third.id, send: false, stop: false, retry: false, save: true, delete: false)
        let delegate = AppDelegate(terminalEngine: FakeTerminalEngine(), botCenter: f.center, discussion: f.discussion)
        XCTAssertEqual(delegate.confirmTermination { alert in
            XCTAssertTrue(alert.informativeText.contains("回答中或停止中"))
            XCTAssertTrue(alert.informativeText.contains("這些回覆會不見"))
            return false
        }, .terminateCancel)
        XCTAssertTrue(f.runners[0].stops.isEmpty)
        XCTAssertEqual(delegate.confirmTermination { _ in true }, .terminateNow)
        XCTAssertThrowsError(try f.discussion.perform(.saveAgain, in: third.id))
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        XCTAssertEqual(f.runners.map(\.stops), [[true], [false, true], []])
        for runner in f.runners.prefix(2) { runner.finish(.stopped) }
        let disk = f.disk
        XCTAssertTrue(disk.discussions.allSatisfy { $0.messages.last?.message.state == .working })
        let restored = f.makeDiscussion(center: f.oldCenter())
        for group in restored.groups {
            XCTAssertEqual(restored.state(group.id), .retryable)
            XCTAssertEqual(restored.messages(group.id).last?.state, .interrupted)
            XCTAssertEqual(group.round?.used, 1)
        }
        XCTAssertEqual(f.disk, disk)
        XCTAssertEqual(f.runners.count, 3)
    }

    func testQuitConfirmsAgainWhenAnotherReplyFailsToSaveDuringFirstConfirmation() {
        let first = BotMessageID()
        let second = BotMessageID()
        var unsaved: Set<BotMessageID> = []
        var prompts: [String] = []
        let approved = AppDelegate.confirmQuit(hasTerminals: false, hasBots: true, discussions: { (true, unsaved) }) { alert in
            prompts.append(alert.informativeText)
            if prompts.count == 1 { unsaved.insert(first) }
            if prompts.count == 2 { unsaved.insert(second) }
            return prompts.count < 3
        }
        XCTAssertFalse(approved)
        XCTAssertEqual(prompts.count, 3)
        XCTAssertFalse(prompts.first?.contains("回覆會不見") == true)
        XCTAssertTrue(prompts.dropFirst().allSatisfy { $0.contains("回覆會不見") })
    }

    private func assertActions(_ discussion: BotDiscussionCoordinator, _ id: BotDiscussionID,
                               send: Bool, stop: Bool, retry: Bool, save: Bool, delete: Bool, line: UInt = #line) {
        let last = discussion.messages(id).last?.id ?? BotMessageID()
        XCTAssertEqual((try? discussion.recipient("下一則", in: id)) != nil, send, line: line)
        for (action, allowed) in [(BotDiscussionCoordinator.Action.stop, stop), (.retry(last), retry),
                                  (.saveAgain, save), (.delete, delete), (.toggle, true)] {
            XCTAssertEqual(discussion.restriction(action, in: id) == nil, allowed, "\(action)", line: line)
        }
    }
}

@MainActor
final class BotDiscussionFixture {
    let directory: BotTemporaryDirectory
    let manager: WorkspaceManager
    let botStore: BotRepository
    let store: BotDiscussionStore
    var failWrite = false
    var didWrite: ((URL) -> Void)?
    var writes: [BotDiscussionDocument] = []
    var runners: [BotFakeRunner] = []
    var starts: [BotDiscussionDocument] = []
    lazy var center = oldCenter()
    lazy var discussion = makeDiscussion(center: center)

    init() throws {
        directory = try BotTemporaryDirectory()
        manager = WorkspaceManager(document: .init(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
                                   autosaver: nil, locateConversation: { _ in nil })
        botStore = BotRepository(fileURL: directory.url.appendingPathComponent("bots.json"))
        store = BotDiscussionStore(fileURL: directory.url.appendingPathComponent("bot-discussions.json"))
    }

    var disk: BotDiscussionDocument { store.load().document }

    func oldCenter() -> BotCenter {
        BotCenter(repository: botStore, projectDirectory: { [manager] id in
            manager.project(id).map { URL(fileURLWithPath: $0.rootDirectory) }
        })
    }

    func makeDiscussion(center: BotCenter, store: BotDiscussionStore? = nil,
                        runner: (() -> any BotTurnRunning)? = nil) -> BotDiscussionCoordinator {
        let store = store ?? self.store
        return BotDiscussionCoordinator(center: center, store: store, project: manager.project, makeRunner: runner ?? { [unowned self] in
            let runner = BotFakeRunner { [weak self] in
                if let self { starts.append(disk) }
            }
            runners.append(runner)
            return runner
        }, save: { [unowned self] document in
            if failWrite { throw CocoaError(.fileWriteNoPermission) }
            try store.save(document)
            writes.append(document)
            didWrite?(store.file.fileURL)
        })
    }

    func bot(_ name: String, agent: TaskAgent = .claude, folder: URL? = nil) throws -> Bot {
        let root = folder ?? directory.url.appendingPathComponent("\(name)的專案")
        if folder == nil { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false) }
        return try center.create(.init(name: name, responsibility: "\(name)負責規格", agent: agent,
                                      projectID: manager.saveCheckSettings(.init(), forRepository: root.path)))
    }

    func create(_ bots: [Bot], host: Bot? = nil) throws -> BotDiscussion {
        try discussion.create(name: "討論", members: bots.map(\.id), hostID: host?.id ?? bots.first?.id)
    }

    func wait(_ predicate: () -> Bool) async throws {
        guard await botEventually(predicate) else { throw BotActionError.forbidden("等待模擬 runner 逾時。") }
    }

    func request(_ index: Int) async throws -> BotTurnRequest {
        try await wait { runners.indices.contains(index) && runners[index].request != nil }
        return try XCTUnwrap(runners[index].request)
    }

    func window(_ test: XCTestCase) throws -> MainWindowController {
        if manager.workspaces.isEmpty {
            _ = try manager.createWorkspace(name: "另一個 Workspace", workingDirectory: directory.url.path, linkToProject: false)
        }
        let issues = test.makeIssueListDoubles(isGitHubEnabled: false)
        let controller = MainWindowController(manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources,
                                              botCenter: center, discussion: discussion, git: FakeTaskGit(),
                                              logRoot: directory.url.appendingPathComponent("checks"), gitLab: issues.gitLab,
                                              gitHub: issues.gitHub, scopeResolver: issues.scopeResolver,
                                              issueListDefaults: issues.defaults)
        let window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1180, height: 720))
        window.contentView?.layoutSubtreeIfNeeded()
        test.addTeardownBlock { @MainActor [controller] in
            if let window = controller.window {
                if let sheet = window.attachedSheet { window.endSheet(sheet) }
                window.orderOut(nil)
            }
        }
        return controller
    }
}
