import Foundation

@MainActor
final class BotCenter {
    var onChange: (() -> Void)?
    var editRestriction: ((Bot) -> String?)?
    var discussionMembership: ((BotID) -> String?)?
    var discussionLocks: ((BotID) -> Bool)?
    var deleteRestriction: ((Bot) -> String?)?
    private(set) var persistenceError: String?
    private(set) var loadedWithoutRecovery = false

    var bots: [Bot] { document.bots }
    var groups: [BotGroup] { document.groups }
    var works: [BotWork] { document.works }
    var sidebarSelections: [BotSelection] { document.sidebarSelections }

    @discardableResult
    func moveSidebarItem(_ item: BotSelection, before candidates: [BotSelection]) -> Bool {
        let current = sidebarSelections
        guard isAcceptingTurns, let index = current.firstIndex(of: item) else { return false }
        var next = current
        next.remove(at: index)
        let destination = candidates.lazy.compactMap { next.firstIndex(of: $0) }.first
        next.insert(item, at: destination ?? next.endIndex)
        guard current != next else { return false }
        document.sidebarOrder = next.map(\.uuid)
        publish()
        return true
    }

    var isAcceptingTurns: Bool { !terminating }

    func group(containing id: BotID) -> BotGroup? {
        groups.first { $0.leadID == id || $0.developerID == id }
    }

    func isGroupCollapsed(_ id: BotGroupID) -> Bool {
        document.collapsedGroupIDs?.contains(id) == true
    }

    func toggleGroup(_ id: BotGroupID) {
        guard isAcceptingTurns, groups.contains(where: { $0.id == id }) else { return }
        if isGroupCollapsed(id) {
            forgetGroupCollapse(id)
        } else {
            document.collapsedGroupIDs = (document.collapsedGroupIDs ?? []) + [id]
        }
        publish()
    }

    private func forgetGroupCollapse(_ id: BotGroupID) {
        document.collapsedGroupIDs?.removeAll { $0 == id }
        if document.collapsedGroupIDs?.isEmpty == true { document.collapsedGroupIDs = nil }
    }

    func insertGroup(_ group: BotGroup) throws {
        try ensureOpen()
        document.groups.append(group)
        resolveAvatarCollision(in: group)
        publish()
    }

    @discardableResult
    func updateWorks(_ change: (inout [BotWork]) -> Void, notice: (BotGroup, BotWorkID, BotWorkNotice)? = nil) -> Bool {
        change(&document.works)
        if let (group, workID, event) = notice {
            document.conversations[group.conversationID, default: []].append(BotMessage(
                id: BotMessageID(), botID: group.leadID,
                sender: BotSender(id: "system", name: "Splex", kind: .system),
                content: event.text, time: Date(), state: .completed, workID: workID, workNoticeKind: event.kind))
        }
        return publish()
    }

    func removeGroup(_ group: BotGroup) throws {
        try ensureOpen()
        document.sidebarOrder = sidebarSelections.flatMap { item in
            item == .group(group.id) ? [group.leadID.rawValue, group.developerID.rawValue] : [item.uuid]
        }
        document.groups.removeAll { $0.id == group.id }
        forgetGroupCollapse(group.id)
        document.works.removeAll { $0.groupID == group.id }
        document.conversations[group.conversationID] = nil
        publish()
    }

    private struct Pending {
        let message: BotMessage
        let options: BotTurnOptions
        let onFinish: ((BotMessage, Data?) -> Void)?
    }

    private struct Active {
        let messageID: BotMessageID
        let botID: BotID
        let runner: any BotTurnRunning
        let startedAt: Date
        var executionID: UUID?
    }

    private var document: BotDocument
    private let repository: BotRepository
    private let projectDirectory: (ProjectID) -> URL?
    private let makeRunner: () -> any BotTurnRunning
    private var pending: [BotConversationID: Pending] = [:]
    private var active: [BotConversationID: Active] = [:]
    private var activity: IdleSleepActivity?
    private var terminating = false
    private var conversationWaiters: [BotConversationID: CheckedContinuation<Void, Never>] = [:]
    private var pendingRecoveryRows = 0
    private var recoveryNotice: String?
    private var blockedAfterRecovery = false
    private var hasUnsavedChanges = false

    init(repository: BotRepository, projectDirectory: @escaping (ProjectID) -> URL?,
         makeRunner: @escaping () -> any BotTurnRunning = { BotTurnRunner() }) {
        self.repository = repository
        self.projectDirectory = projectDirectory
        self.makeRunner = makeRunner
        switch repository.load() {
        case .empty:
            document = BotDocument()
        case .recovered(let reason, let backup):
            document = BotDocument()
            let notice = backup.map { "備份為 \($0.lastPathComponent)。" } ?? "無法備份原檔。"
            persistenceError = "無法讀取 bots.json。\(notice)\n\(reason)"
        case .loaded(var stored):
            var changed = false
            for conversation in stored.conversations.keys {
                for index in stored.conversations[conversation, default: []].indices {
                    let status = stored.conversations[conversation, default: []][index].state
                    if status == .working || status == .queued {
                        stored.conversations[conversation, default: []][index].state = .interrupted
                        changed = true
                    }
                }
            }
            for work in stored.works.indices {
                for round in stored.works[work].rounds.indices {
                    let item = stored.works[work].rounds[round].check
                    stored.works[work].rounds[round].check = item?.redactingOutput
                }
            }
            document = stored
            for group in stored.groups { resolveAvatarCollision(in: group) }
            pendingRecoveryRows = stored.partialRows
            loadedWithoutRecovery = pendingRecoveryRows == 0
            if pendingRecoveryRows > 0 {
                persistenceError = "bots.json 有 \(pendingRecoveryRows) 筆資料需要部分復原。下次存檔前會先備份原檔。"
            }
            if changed { save() }
        }
    }

    func messages(in conversation: BotConversationID) -> [BotMessage] {
        document.conversations[conversation] ?? []
    }

    func status(in conversation: BotConversationID) -> BotConversationStatus {
        let work = active[conversation]
        let isWorking = work?.executionID != nil
        return BotConversationStatus(isWorking: isWorking, startedAt: isWorking ? work?.startedAt : nil,
                                     hasQueuedMessage: pending[conversation] != nil)
    }

    @discardableResult
    func create(_ configuration: BotConfiguration) throws -> Bot {
        try ensureOpen()
        var configuration = try validated(configuration)
        configuration.avatar = configuration.avatar ?? suggestedAvatar
        let bot = Bot(id: BotID(), configuration: configuration)
        document.bots.append(bot)
        publish()
        return bot
    }

    @discardableResult
    func edit(_ id: BotID, configuration: BotConfiguration) throws -> Bot {
        try ensureOpen()
        let index = try botIndex(id)
        if let reason = editRestriction?(bots[index]) { throw BotActionError.forbidden(reason) }
        var updatedConfiguration = try validated(configuration, ignoring: id)
        let current = bots[index]
        if isGroupMember(id) || discussionLocks?(id) == true, current.agent != updatedConfiguration.agent || current.projectID != updatedConfiguration.projectID {
            throw BotActionError.forbidden("小組成員不能更換 AI 或專案。")
        }
        if let avatar = updatedConfiguration.avatar, let peer = avatarCompanion(of: id), peer.avatar == avatar {
            throw BotActionError.forbidden("\(peer.name)正在使用這個頭像。")
        }
        updatedConfiguration.avatar = updatedConfiguration.avatar ?? current.configuration.avatar
        document.bots[index].configuration = updatedConfiguration
        let updated = bots[index]
        publish()
        return updated
    }

    func delete(_ id: BotID) throws {
        try ensureOpen()
        let index = try botIndex(id)
        let bot = bots[index]
        guard !isGroupMember(id), discussionLocks?(id) != true else { throw BotActionError.forbidden("請先刪除小組，再刪除成員。") }
        if let reason = deleteRestriction?(bot) { throw BotActionError.forbidden(reason) }

        for conversation in document.conversations.keys {
            if conversation == bot.directConversationID || pending[conversation]?.message.botID == id {
                pending[conversation] = nil
            }
            if conversation == bot.directConversationID || active[conversation]?.botID == id {
                stopActive(conversation)
            }
            if conversation == bot.directConversationID {
                document.conversations[conversation] = nil
            } else {
                document.conversations[conversation]?.removeAll { $0.botID == id }
                if document.conversations[conversation]?.isEmpty == true { document.conversations[conversation] = nil }
            }
        }
        document.bots.remove(at: index)
        publish()
    }

    func rewriteMemory(_ id: BotID, memory: String) throws {
        try ensureOpen()
        let index = try botIndex(id)
        if let reason = editRestriction?(bots[index]) { throw BotActionError.forbidden(reason) }
        guard memory.count <= Self.memoryLimit else { throw BotActionError.longMemory }
        document.bots[index].memory = memory
        publish()
    }

    @discardableResult
    func send(
        _ content: String, to botID: BotID, in conversation: BotConversationID? = nil,
        from sender: BotSender = .user, options: BotTurnOptions = .init(), issueURLs: [String]? = nil,
        onFinish: ((BotMessage, Data?) -> Void)? = nil
    ) throws -> BotMessageID {
        try ensureOpen()
        let bot = bots[try botIndex(botID)]
        let conversation = conversation ?? bot.directConversationID
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BotActionError.emptyMessage }
        guard content.count <= BotPrompt.messageLimit else { throw BotActionError.longMessage }
        guard pending[conversation] == nil else { throw BotActionError.queueFull }
        let message = BotMessage(id: BotMessageID(), botID: botID, sender: sender, content: content,
                                 time: Date(), state: .queued, workID: options.workID, issueURLs: issueURLs)
        document.conversations[conversation, default: []].append(message)
        pending[conversation] = Pending(message: message, options: options, onFinish: onFinish)
        startNext(in: conversation)
        publish()
        return message.id
    }

    @discardableResult
    func retry(_ id: BotMessageID, in conversation: BotConversationID, options: BotTurnOptions = .init()) throws -> BotMessageID {
        guard let message = messages(in: conversation).first(where: { $0.id == id }) else { throw BotActionError.missingMessage }
        guard [.failed, .stopped, .interrupted].contains(message.state) else { throw BotActionError.cannotRetry }
        return try send(message.content, to: message.botID, in: conversation, from: message.sender,
                        options: options, issueURLs: message.issueURLs)
    }

    func stop(_ conversation: BotConversationID) {
        stopPending(conversation)
        stopActive(conversation)
        publish()
    }

    func isConversationOccupied(_ conversation: BotConversationID) -> Bool {
        active[conversation] != nil || pending[conversation] != nil
    }

    func waitForConversationChange(_ conversation: BotConversationID) async {
        guard isConversationOccupied(conversation) else { return }
        await withCheckedContinuation { conversationWaiters[conversation] = $0 }
    }

    func signalConversationChange(_ conversation: BotConversationID) {
        conversationWaiters.removeValue(forKey: conversation)?.resume()
    }

    func stopWorkTurn(_ workID: BotWorkID, in conversation: BotConversationID) {
        if pending[conversation]?.message.workID == workID { stopPending(conversation) }
        if let id = active[conversation]?.messageID,
           messages(in: conversation).contains(where: { $0.id == id && $0.workID == workID }) {
            stopActive(conversation)
        }
        signalConversationChange(conversation)
        publish()
    }

    func stopAll() {
        for conversation in Array(pending.keys) { stopPending(conversation) }
        for conversation in Array(active.keys) { stopActive(conversation) }
        publish()
    }

    func lockForTermination() { terminating = true }

    func prepareForTermination(alsoStop: () -> [DispatchGroup] = { [] }) {
        lockForTermination()
        let changesMessages = !pending.isEmpty || active.values.contains { $0.executionID != nil }
        let deadline = DispatchTime.now() + BotTurnRunner.terminationWait
        let otherCleanups = alsoStop()
        for conversation in Array(pending.keys) { stopPending(conversation) }
        let cleanups = Array(active.keys).compactMap { conversation in
            settle(conversation, result: .stopped)
            return active[conversation]?.runner.requestForceStop()
        }
        for cleanup in cleanups + otherCleanups { _ = cleanup.wait(timeout: deadline) }
        updateActivity()
        // 閒置時可能是另一個 Splex 最後寫入 bots.json，結束時保留磁碟上的內容。
        if changesMessages || hasUnsavedChanges { publish() } else { onChange?() }
    }

    static let memoryLimit = 8_000

    private func startNext(in conversation: BotConversationID) {
        guard !terminating, active[conversation] == nil, let next = pending.removeValue(forKey: conversation) else { return }
        let message = next.message
        guard let bot = bots.first(where: { $0.id == message.botID }),
              let project = projectDirectory(bot.projectID), Self.isDirectory(project) else {
            fail(message.id, in: conversation, reason: "找不到 Bot 的專案或專案目錄。")
            complete(next, in: conversation)
            return
        }
        let directory = next.options.directory ?? project
        guard Self.isDirectory(directory) else {
            fail(message.id, in: conversation, reason: "找不到回合的工作目錄。")
            complete(next, in: conversation)
            return
        }
        let turn = next.options
        let history = messages(in: conversation).filter { $0.id != message.id }
        let prompt = turn.prompt ?? BotPrompt.build(bot: bot, history: history, message: message, groupRole: turn.groupRole)
        let request = BotTurnRequest(agent: bot.agent, permission: turn.permission, directory: directory,
                                     prompt: prompt, schema: turn.schema ?? .botReply, timeout: turn.timeout)
        let runner = makeRunner()
        let executionID = UUID()
        active[conversation] = Active(messageID: message.id, botID: bot.id, runner: runner,
                                      startedAt: Date(), executionID: executionID)
        update(message.id, in: conversation) {
            $0.state = .working
            $0.responder = BotSender(id: bot.id.description, name: bot.name, kind: .bot)
        }
        updateActivity()
        let onTimeout: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self, !self.terminating, self.active[conversation]?.executionID == executionID else { return }
                self.settle(conversation, result: .failed("CLI 回覆逾時。"), options: turn)
                self.publish()
            }
        }
        Task { [weak self] in
            let result = await runner.run(request, onTimeout: onTimeout)
            guard let self, self.active[conversation]?.messageID == message.id else { return }
            if !self.terminating, self.active[conversation]?.executionID == executionID {
                self.settle(conversation, result: result, options: turn)
            }
            // 結果可能已定，等 runner 把程序與輸出收尾才讓排隊的回合啟動。
            self.active[conversation] = nil
            self.startNext(in: conversation)
            self.signalConversationChange(conversation)
            // 工作回呼仍需解除等待。結束期間只回報停止，丟棄 CLI 結果。
            self.complete(next, in: conversation, result: self.terminating ? .stopped : result)
            self.updateActivity()
            if !self.terminating { self.publish() }
        }
    }

    private func complete(_ pending: Pending, in conversation: BotConversationID, result: BotTurnResult? = nil) {
        guard let onFinish = pending.onFinish,
              let message = messages(in: conversation).first(where: { $0.id == pending.message.id }) else { return }
        if message.state == .completed, case .completed(let data) = result {
            onFinish(message, data)
        } else {
            onFinish(message, nil)
        }
    }

    private func settle(_ conversation: BotConversationID, result: BotTurnResult, options: BotTurnOptions = .init()) {
        guard let work = active[conversation], work.executionID != nil else { return }
        active[conversation]?.executionID = nil
        let elapsed = Date().timeIntervalSince(work.startedAt)
        var note: String?
        var added = false
        var text: String?
        var status: BotMessageState
        switch result {
        case .completed(let data):
            status = .completed
            if options.groupRole == .lead {
                if let lead = try? JSONDecoder().decode(BotLeadReply.self, from: data),
                   lead.work?.isValid != false, lead.plans.allSatisfy(\.isValid) {
                    text = lead.reply
                    (added, note) = remember(lead.remember, for: work.messageID, in: conversation)
                } else {
                    status = .failed
                    note = "派工與規劃須有標題及條列內容，每件最多 8,000 字。"
                }
            } else if options.workID != nil {
                text = (try? JSONDecoder().decode(BotDevelopmentReply.self, from: data))?.reply
            } else if options.schema == nil, let reply = try? JSONDecoder().decode(BotReply.self, from: data) {
                text = reply.reply
                (added, note) = remember(reply.remember, for: work.messageID, in: conversation)
            } else {
                text = String(decoding: data, as: UTF8.self)
            }
        case .failed(let reason):
            status = .failed
            note = reason
        case .stopped:
            status = .stopped
        }
        update(work.messageID, in: conversation) {
            $0.state = status
            $0.duration = max(0, elapsed)
            $0.reply = text
            $0.note = note
            $0.addedToMemory = added
        }
    }

    private func remember(_ value: String, for id: BotMessageID, in conversation: BotConversationID) -> (Bool, String?) {
        let line = value.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let turns = messages(in: conversation)
        guard !line.isEmpty, let position = turns.firstIndex(where: { $0.id == id }),
              turns[position].sender.kind == .user, let index = try? botIndex(turns[position].botID) else { return (false, nil) }
        if hasRecentIssue(in: turns, at: position) {
            return (false, "最近的對話附有單據，這次沒有加到記憶。需要時請到右側「記憶」自己加。")
        }
        let bot = bots[index]
        if let reason = editRestriction?(bot) { return (false, reason) }
        let memory = bot.memory + (bot.memory.isEmpty || bot.memory.last?.isNewline == true ? "" : "\n") + line
        guard memory.count <= Self.memoryLimit else { return (false, "記憶最多 8,000 字，這次未加入。") }
        document.bots[index].memory = memory
        return (true, nil)
    }

    private func hasRecentIssue(in turns: [BotMessage], at position: Int) -> Bool {
        if turns[position].issueURLs?.isEmpty == false { return true }
        // 用未轉義字數估算，涵蓋提示詞可能帶入的最後一筆（含只帶入尾端的情況）。
        var remaining = BotPrompt.historyLimit
        for turn in turns[..<position].reversed() where turn.state == .completed {
            if turn.issueURLs?.isEmpty == false { return true }
            remaining -= turn.content.count
            if let reply = turn.reply, turn.responder != nil { remaining -= reply.count }
            if remaining < 0 { break }
        }
        return false
    }

    private func stopPending(_ conversation: BotConversationID) {
        guard let next = pending.removeValue(forKey: conversation) else { return }
        update(next.message.id, in: conversation) { $0.state = .stopped }
        complete(next, in: conversation)
        signalConversationChange(conversation)
    }

    private func stopActive(_ conversation: BotConversationID) {
        guard let work = active[conversation], work.executionID != nil else { return }
        settle(conversation, result: .stopped)
        work.runner.stop(force: false)
    }

    private func fail(_ id: BotMessageID, in conversation: BotConversationID, reason: String) {
        update(id, in: conversation) {
            $0.state = .failed
            $0.note = reason
        }
    }

    private func update(_ id: BotMessageID, in conversation: BotConversationID, _ change: (inout BotMessage) -> Void) {
        guard let index = document.conversations[conversation]?.firstIndex(where: { $0.id == id }) else { return }
        change(&document.conversations[conversation, default: []][index])
    }

    var suggestedAvatar: BotAvatarStyle {
        let counts = Dictionary(grouping: bots, by: \.avatar).mapValues(\.count)
        return BotAvatarStyle.robots.min { counts[$0, default: 0] < counts[$1, default: 0] } ?? .square
    }

    func avatarCompanion(of id: BotID) -> Bot? {
        guard let group = group(containing: id) else { return nil }
        let peerID = group.leadID == id ? group.developerID : group.leadID
        return bots.first { $0.id == peerID }
    }

    private func resolveAvatarCollision(in group: BotGroup) {
        guard group.leadID != group.developerID,
              let lead = bots.first(where: { $0.id == group.leadID }),
              let developer = bots.firstIndex(where: { $0.id == group.developerID }),
              bots[developer].avatar == lead.avatar else { return }
        let used = Set(bots.map(\.avatar))
        document.bots[developer].configuration.avatar = BotAvatarStyle.robots.first { !used.contains($0) }
            ?? lead.avatar.nextRobot
    }

    private func isGroupMember(_ id: BotID) -> Bool {
        group(containing: id) != nil
    }

    private func botIndex(_ id: BotID) throws -> Int {
        guard let index = bots.firstIndex(where: { $0.id == id }) else { throw BotActionError.missingBot }
        return index
    }

    private func validated(_ configuration: BotConfiguration, ignoring: BotID? = nil) throws -> BotConfiguration {
        var configuration = configuration
        guard !configuration.name.contains(where: \.isNewline), !configuration.name.contains("@") else {
            throw BotActionError.invalidName
        }
        configuration.name = configuration.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !configuration.name.isEmpty else { throw BotActionError.emptyName }
        guard configuration.name.count <= 20 else { throw BotActionError.longName }
        guard !bots.contains(where: { $0.id != ignoring && $0.name.compare(configuration.name, options: .caseInsensitive) == .orderedSame })
        else { throw BotActionError.duplicateName }
        return configuration
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return url.isFileURL && FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func ensureOpen() throws {
        if terminating { throw BotActionError.shuttingDown }
    }

    private func updateActivity() {
        if terminating || active.isEmpty {
            activity = nil
        } else if activity == nil {
            activity = IdleSleepActivity()
        }
    }

    private func backUpPartialRecovery(_ count: Int) {
        do {
            let backup = try repository.backUpPartialRecovery()
            recoveryNotice = "bots.json 有 \(count) 筆資料需要部分復原。原檔已備份為 \(backup.lastPathComponent)。"
        } catch {
            blockedAfterRecovery = true
            recoveryNotice = "bots.json 有 \(count) 筆資料需要部分復原，備份失敗，已停止存檔。\n\(error.localizedDescription)"
        }
        persistenceError = recoveryNotice
    }

    @discardableResult
    private func save() -> Bool {
        hasUnsavedChanges = true
        if document.sidebarOrder != nil { document.sidebarOrder = sidebarSelections.map(\.uuid) }
        if pendingRecoveryRows > 0 {
            backUpPartialRecovery(pendingRecoveryRows)
            pendingRecoveryRows = 0
        }
        guard !blockedAfterRecovery else { return false }
        do {
            try repository.save(document)
            hasUnsavedChanges = false
            persistenceError = recoveryNotice
            return true
        } catch {
            let reason = "無法儲存 bots.json。\(error.localizedDescription)"
            persistenceError = recoveryNotice.map { $0 + "\n" + reason } ?? reason
            return false
        }
    }

    @discardableResult
    private func publish() -> Bool {
        let saved = save()
        onChange?()
        return saved
    }
}

final class IdleSleepActivity {
    private let token = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "Bot 對話進行中")

    deinit { ProcessInfo.processInfo.endActivity(token) }
}
