import Foundation

@MainActor
final class BotWorkCoordinator {
    private let center: BotCenter
    private let tasks: TaskManager
    private let checks: TaskCheckCoordinator
    private let workspaces: WorkspaceManager
    private let reviewSource: BotReviewSource
    private var activeWorkIDs: [BotGroupID: BotWorkID] = [:]
    private var jobs: [BotWorkID: Task<Void, Never>] = [:]
    private var pendingChecks: [BotWorkID: BotCheckRequest] = [:]

    init(center: BotCenter, tasks: TaskManager, checks: TaskCheckCoordinator, workspaces: WorkspaceManager,
         git: any TaskGit = TaskGitCLI(), gitRunner: GitCommandRunner = .init()) {
        self.center = center
        self.tasks = tasks
        self.checks = checks
        self.workspaces = workspaces
        reviewSource = BotReviewSource(git: git, runner: gitRunner)
    }

    var groups: [BotGroup] { center.groups }

    func members(of group: BotGroup) -> (lead: Bot?, developer: Bot?) {
        (bot(group.leadID), bot(group.developerID))
    }

    func ineligibility(of id: BotID, as role: BotGroupRole, with other: BotID? = nil) async -> String? {
        if let reason = memberProblem(id, as: role, with: other) { return reason }
        guard let projectID = bot(id)?.projectID, let project = workspaces.project(projectID),
              let root = try? await reviewSource.git.mainWorktreeRoot(containing: project.rootDirectory) else {
            return "Bot 的專案必須是 Git repository。"
        }
        guard WorkspaceManager.canonicalPath(project.rootDirectory) == WorkspaceManager.canonicalPath(root) else {
            return "專案目錄必須是 Git 主工作樹的根目錄，請選擇主工作樹。"
        }
        guard bot(id)?.projectID == projectID, workspaces.project(projectID)?.rootDirectory == project.rootDirectory else {
            return "Bot 的專案已變更。"
        }
        return memberProblem(id, as: role, with: other)
    }

    @discardableResult
    func createGroup(name: String, leadID: BotID, developerID: BotID) async throws -> BotGroup {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw BotActionError.emptyName }
        if let reason = await ineligibility(of: leadID, as: .lead, with: developerID)
            ?? memberProblem(developerID, as: .developer, with: leadID) {
            throw BotActionError.forbidden(reason)
        }
        guard let lead = bot(leadID) else { throw BotActionError.missingBot }
        let group = BotGroup(id: BotGroupID(), name: name, leadID: leadID, developerID: developerID, projectID: lead.projectID)
        try center.insertGroup(group)
        return group
    }

    func groupDeletionRestriction(_ id: BotGroupID) -> String? {
        guard let group = group(id) else { return "找不到小組。" }
        guard activeWorkIDs[id] == nil, !center.isConversationOccupied(group.conversationID),
              !center.works.contains(where: { $0.groupID == id && $0.state != .finished }) else {
            return "小組還有回合或工作尚未結束。"
        }
        return nil
    }

    func deleteGroup(_ id: BotGroupID) throws {
        if let reason = groupDeletionRestriction(id) { throw denied(reason) }
        guard let group = group(id) else { return }
        try center.removeGroup(group)
    }

    func recipient(of content: String, in id: BotGroupID, preferred: BotID? = nil) -> Bot? {
        guard let group = group(id) else { return nil }
        let members = [bot(group.leadID), bot(group.developerID)].compactMap { $0 }
        if let preferred { return members.first { $0.id == preferred } }
        return members.filter { content.hasPrefix("@\($0.name)") }.max { $0.name.count < $1.name.count }
            ?? bot(group.leadID)
    }

    @discardableResult
    func send(_ content: String, in id: BotGroupID, preferred: BotID? = nil, issueURLs: [String]? = nil) throws -> BotMessageID {
        guard let group = group(id), let recipient = recipient(of: content, in: id, preferred: preferred) else {
            throw denied("找不到小組或成員。")
        }
        return try send(content, to: recipient.id, in: group, issueURLs: issueURLs)
    }

    func retry(_ messageID: BotMessageID, in id: BotGroupID) throws {
        guard let group = group(id),
              let turn = center.messages(in: group.conversationID).first(where: { $0.id == messageID }) else {
            throw BotActionError.missingMessage
        }
        guard turn.sender.kind == .user, [.failed, .stopped, .interrupted].contains(turn.state) else {
            throw BotActionError.cannotRetry
        }
        _ = try send(turn.content, to: turn.botID, in: group, issueURLs: turn.issueURLs)
    }

    private func send(_ content: String, to recipientID: BotID, in group: BotGroup, issueURLs: [String]?) throws -> BotMessageID {
        guard recipientID == group.leadID || recipientID == group.developerID else { throw BotActionError.missingBot }
        let role: BotGroupRole = recipientID == group.leadID ? .lead : .developer
        return try center.send(
            content, to: recipientID, in: group.conversationID,
            options: .init(schema: role == .lead ? BotLeadReply.schema : nil, groupRole: role), issueURLs: issueURLs
        ) { [weak self] _, data in
            guard role == .lead, let data, let reply = try? JSONDecoder().decode(BotLeadReply.self, from: data) else { return }
            self?.receive(reply, in: group)
        }
    }

    func works(in groupID: BotGroupID, section: BotWork.Section) -> [BotWork] {
        center.works.filter { $0.groupID == groupID && $0.section == section }.reversed()
    }

    func work(_ id: BotWorkID) -> BotWork? { center.works.first { $0.id == id } }
    func work(for taskID: TaskID) -> BotWork? { center.works.first { $0.taskID == taskID } }

    func dispatchedAt(for id: BotWorkID, in group: BotGroup) -> Date? {
        center.messages(in: group.conversationID).last { $0.workID == id && $0.workNoticeKind == .dispatch }?.time
    }

    func turnStartedAt(for work: BotWork, in group: BotGroup) -> Date? {
        let botID: BotID
        switch work.state {
        case .developing: botID = group.developerID
        case .reviewing: botID = group.leadID
        default: return nil
        }
        guard let startedAt = center.status(in: group.conversationID).startedAt,
              center.messages(in: group.conversationID).last(where: { $0.state == .working }).map({
                  $0.workID == work.id && $0.botID == botID
              }) == true else { return nil }
        return startedAt
    }

    func taskState(for id: BotWorkID) -> TaskState? {
        work(id)?.taskID.flatMap(tasks.task).map(taskState)
    }

    private func taskState(of task: TaskModel) -> TaskState {
        if task.state == .working || task.state == .reviewing {
            var isDirectory: ObjCBool = false
            if !FileManager.default.fileExists(atPath: task.worktreePath, isDirectory: &isDirectory)
                || !isDirectory.boolValue { return .missing }
        }
        return task.state
    }

    func actions(for id: BotWorkID) -> Set<BotWork.Action> {
        guard let work = work(id) else { return [] }
        let task = work.taskID.flatMap(tasks.task)
        let busy = work.taskID.map(tasks.isBusy) == true
        let state = task.map(taskState)
        let canUseTask = state == .working || state == .reviewing
        let blocked = activeWorkIDs[work.groupID] != nil || busy || (work.taskID != nil && !canUseTask)
        var available: Set<BotWork.Action>
        switch work.state {
        case .planned: available = blocked ? [] : [.start]
        case .needsAttention, .awaitingDecision: available = blocked ? [] : [.resume]
        case .finished: return []
        default: available = [.stop]
        }
        if canDeletePlan(work) { available.insert(.deletePlan) }
        if let task {
            if !busy && canUseTask { available.insert(.openReview) }
            if workspaces.workspace(task.workspaceID) != nil { available.insert(.openTerminal) }
        }
        return available
    }

    func start(_ id: BotWorkID) throws {
        guard let work = work(id), work.state == .planned else { throw denied("這件工作目前無法派工。") }
        try begin(work, note: nil)
    }

    func resume(_ id: BotWorkID, note: String? = nil) throws {
        guard let work = work(id), work.state == .needsAttention || work.state == .awaitingDecision else {
            throw denied("這件工作目前無法繼續。")
        }
        let note = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (note?.count ?? 0) <= BotPrompt.messageLimit else { throw BotActionError.longMessage }
        try begin(work, note: note?.isEmpty == false ? note : nil)
    }

    func deletePlan(_ id: BotWorkID) throws {
        guard let work = work(id), canDeletePlan(work) else {
            throw denied("只能刪除已規劃或已停止且未建立任務的工作。")
        }
        center.updateWorks { $0.removeAll { $0.id == id } }
    }

    private func canDeletePlan(_ work: BotWork) -> Bool {
        work.state == .planned || (work.state == .needsAttention && work.taskID == nil && jobs[work.id] == nil)
    }

    func stop(_ id: BotWorkID) {
        guard let work = work(id), let group = group(work.groupID), work.state.isActive else { return }
        attention(id, reason: "工作已停止。")
        center.stopWorkTurn(id, in: group.conversationID)
        if pendingChecks[id] != nil, let taskID = work.taskID { checks.stop(taskID) }
    }

    func stopBeforeRelease(_ taskID: TaskID) async {
        guard let work = work(for: taskID) else { return }
        stop(work.id)
        await jobs[work.id]?.value
    }

    func willReleaseWorktree(_ taskID: TaskID) async {
        await stopBeforeRelease(taskID)
        await checks.stopAndWait(taskID)
    }

    func stopAll() {
        for work in center.works where work.state.isActive { stop(work.id) }
    }

    func taskRemoved(_ taskID: TaskID, reason: TaskRemovalReason) {
        guard let work = work(for: taskID) else { return }
        stop(work.id)
        tasks.flush()
        update(work.id) {
            $0.state = .finished
            $0.removalReason = reason
            $0.reason = Self.removalText(reason)
        }
    }

    func checksDidChange() {
        for request in pendingChecks.values { checks.resolveBotCheckIfInactive(request) }
    }

    func reconcileOnLaunch(tasksLoaded: Bool = true) {
        let canReconcileTasks = tasksLoaded && center.loadedWithoutRecovery
        for work in center.works where work.state != .finished {
            if canReconcileTasks, let taskID = work.taskID, tasks.task(taskID) == nil {
                update(work.id) {
                    $0.state = .finished
                    $0.reason = $0.removalReason.map { Self.removalText($0) } ?? "任務已不在"
                    if let last = $0.rounds.indices.last, $0.rounds[last].finishedAt == nil {
                        $0.rounds[last].finishedAt = Date()
                    }
                }
            } else if work.state.isActive {
                attention(work.id, reason: "工作已中斷。")
            }
        }
        if canReconcileTasks {
            tasks.clearOrphanedBotNames(keeping: Set(center.works.compactMap(\.taskID)))
        }
    }

    func reviewBeforeMerge(_ taskID: TaskID) async -> BotMergeReview {
        guard let approved = work(for: taskID)?.approvedFingerprint else { return .neverApproved }
        guard let task = tasks.task(taskID), let commit = tasks.stagedTaskCommit(taskID),
              let fingerprint = try? await reviewSource.fingerprint(of: task, commit: commit),
              tasks.stagedTaskCommit(taskID) == commit, tasks.task(taskID)?.baseBranch == task.baseBranch else {
            return .unavailable
        }
        return fingerprint == approved ? .matches : .differs
    }

    private func receive(_ reply: BotLeadReply, in group: BotGroup) {
        guard self.group(group.id) != nil else { return }
        var plans = reply.plans.map { makeWork($0, in: group) }
        let dispatch = reply.work.map { makeWork($0, in: group) }
        if let dispatch { plans.insert(dispatch, at: 0) }
        guard !plans.isEmpty else { return }
        center.updateWorks { $0.append(contentsOf: plans) }
        if let dispatch, activeWorkIDs[group.id] == nil {
            do { try start(dispatch.id) } catch { attention(dispatch.id, reason: error.localizedDescription) }
        } else if let dispatch {
            update(dispatch.id, notice: .init(kind: .dispatch, text: "小組正在處理另一件工作，已儲存為規劃。")) { _ in }
        }
    }

    private func makeWork(_ brief: BotWorkBrief, in group: BotGroup) -> BotWork {
        BotWork(id: BotWorkID(), groupID: group.id, brief: brief, createdAt: Date())
    }

    private func begin(_ work: BotWork, note: String?) throws {
        guard center.isAcceptingTurns else { throw BotActionError.shuttingDown }
        guard let group = group(work.groupID) else { throw denied("找不到小組。") }
        guard activeWorkIDs[group.id] == nil else { throw denied("小組正在處理另一件工作，或仍在等程序收尾。") }
        if let taskID = work.taskID {
            guard !tasks.isBusy(taskID) else { throw denied("任務正在合併或清理。") }
            guard let task = tasks.task(taskID), task.state == .working || task.state == .reviewing else {
                throw denied("找不到可繼續的任務 worktree。")
            }
        }

        activeWorkIDs[group.id] = work.id
        jobs[work.id] = Task { await run(work.id, group: group) }
        update(work.id) { current in
            if note != nil || current.state == .awaitingDecision { current.nextStep = .develop }
            current.reason = nil
            current.state = current.taskID == nil ? .dispatching : Self.state(for: current.nextStep)
            let previousReviewRound = current.nextStep == .review ? current.rounds.last : nil
            current.rounds.append(BotWorkRound(startedAt: Date(), check: previousReviewRound?.check,
                                               checkWasStale: previousReviewRound?.checkWasStale, continuationNote: note))
        }
    }

    private func run(_ id: BotWorkID, group: BotGroup) async {
        defer {
            activeWorkIDs[group.id] = nil
            jobs[id] = nil
            center.onChange?()
        }
        do {
            let initial = try activeWork(id)
            if initial.taskID == nil {
                try await dispatch(initial, group: group)
            } else if !center.updateWorks({ _ in }) {
                throw denied(center.persistenceError ?? "無法儲存任務連結。")
            }
            while true {
                let work = try activeWork(id)
                let task = try requiredTask(work)
                switch work.nextStep {
                case .develop:
                    try await develop(work, group: group, task: task)
                case .check:
                    try await check(work, task: task)
                case .review:
                    if try await review(work, group: group, task: task) { return }
                }
            }
        } catch {
            if work(id)?.state.isActive == true { attention(id, reason: TaskManager.describe(error)) }
        }
    }

    private func dispatch(_ work: BotWork, group: BotGroup) async throws {
        guard let project = workspaces.project(group.projectID), let developer = bot(group.developerID) else {
            throw denied("找不到小組的專案或開發者。")
        }
        let status = try await reviewSource.git.mainTreeStatus(repository: project.rootDirectory)
        _ = try activeWork(work.id)
        let taskID = try await tasks.createBotTask(
            repository: project.rootDirectory, name: work.brief.title, prompt: work.brief.text, botName: developer.name)
        // 就算建立期間收到了停止，還是保存剛建好的任務，供下一次繼續。
        guard let task = tasks.task(taskID) else { throw denied("新建的任務已不在。") }
        // 啟動後由 tasks.json 對帳，先讓任務寫入佇列清空，再儲存工作連結。
        tasks.flush()
        var message = "已派工至 \(task.baseBranch) 的 \(task.baseCommit)，開發 worktree 是 \(task.branch)。"
        let hasUncommittedChanges = !status.stagedPaths.isEmpty || !status.unstagedOrUntrackedPaths.isEmpty
        if hasUncommittedChanges {
            message += "主工作目錄有未提交的修改，開發者拿不到這些修改。"
        }
        guard update(work.id, notice: .init(kind: .dispatch, text: message), {
            $0.taskID = taskID
            $0.base = BotWork.Base(branch: task.baseBranch, commit: task.baseCommit, hasUncommittedChanges: hasUncommittedChanges)
        }) else {
            throw denied(center.persistenceError ?? "無法儲存任務連結。")
        }
        _ = try activeWork(work.id)
    }

    private func develop(_ work: BotWork, group: BotGroup, task: TaskModel) async throws {
        update(work.id) { $0.state = .developing }
        let feedback = work.rounds.compactMap { $0.verdict == .returnForChanges ? $0.reason : nil }.joined(separator: "\n")
        guard let developer = bot(group.developerID) else { throw BotActionError.missingBot }
        let warning = work.base?.hasUncommittedChanges == true ? "主工作目錄當時有未提交的修改，你的 worktree 沒有這些修改。" : ""
        let prompt = """
        你是小組開發者 \(BotPrompt.quoted(developer.name))，職責是 \(BotPrompt.quoted(developer.responsibility))。
        有 AGENTS.md 或 CLAUDE.md 時，先讀 worktree 裡的這些檔案。
        請在這個 worktree 完成派工，並填寫 reply 回報結果。Splex 會另行檢查變更。
        派工基底：\(BotPrompt.quoted(work.base?.branch ?? task.baseBranch)) \(work.base?.commit ?? task.baseCommit)。\(warning)
        派工內容：\(BotPrompt.quoted(work.brief.text))
        之前的退回理由：\(BotPrompt.quoted(feedback))
        使用者續作指示（依時間排序，以較新的指示為準）：\(BotPrompt.quoted(work.continuationNotes))
        """
        let data = try await runTurn(
            work, in: group, task: task, botID: group.developerID, title: "開發", prompt: prompt,
            permission: .workspaceWrite, schema: BotDevelopmentReply.schema)
        _ = try activeWork(work.id)
        let reply = try JSONDecoder().decode(BotDevelopmentReply.self, from: data)
        update(work.id) {
            let index = $0.rounds.count - 1
            $0.rounds[index].developerReply = reply.reply
            $0.rounds[index].developedAt = Date()
            $0.nextStep = .check
        }
    }

    private func check(_ work: BotWork, task: TaskModel) async throws {
        update(work.id) { $0.state = .checking }
        _ = try activeWork(work.id)
        let request = checks.requestBotCheck(task.id)
        pendingChecks[work.id] = request
        if (try? activeWork(work.id)) == nil { checks.stop(task.id) }
        checksDidChange()
        let result = await request.wait()
        pendingChecks[work.id] = nil
        let text = result.isStale ? "檢查結果已過期（\(result.outcome.statusText)）" : result.outcome.statusText
        update(work.id, notice: .init(kind: .check, text: text)) {
            let index = $0.rounds.count - 1
            $0.rounds[index].check = result.outcome.redactingOutput
            $0.rounds[index].checkWasStale = result.isStale
        }
        _ = try activeWork(work.id)
        update(work.id) { $0.nextStep = .review }
    }

    private func review(_ work: BotWork, group: BotGroup, task: TaskModel) async throws -> Bool {
        update(work.id) { $0.state = .reviewing }
        _ = try activeWork(work.id)
        let fingerprint = try await reviewSource.fingerprint(of: task)
        _ = try activeWork(work.id)
        let files = try await reviewSource.files(in: fingerprint, repository: task.repositoryRoot)
        let current = try activeWork(work.id)
        let round = current.rounds.last
        let applies = round?.check?.run.map { round?.checkWasStale != true && $0.endFingerprint == fingerprint.tree }
        let inapplicable = applies == false ? BotWorkNotice(kind: .check, text: "檢查結果不適用於這份差異。") : nil
        update(work.id, notice: inapplicable) {
            let index = $0.rounds.count - 1
            $0.rounds[index].changes = files
            $0.rounds[index].checkApplies = applies
        }
        guard !files.contains(where: \.isBinary) else { throw denied("差異包含二進位檔，請手動審查。") }
        guard !BotReviewBrief.exceedsDiffLimit(files) else { throw BotReviewBrief.oversizeDiffError }
        _ = try activeWork(work.id)
        let diff = try await reviewSource.patch(in: fingerprint, repository: task.repositoryRoot)
        _ = try activeWork(work.id)
        guard let lead = bot(group.leadID) else { throw BotActionError.missingBot }
        let prompt = BotReviewBrief.prompt(bot: lead, work: current, diff: diff, checkApplies: applies)
        let data = try await runTurn(
            work, in: group, task: task, botID: group.leadID, title: "審查", prompt: prompt,
            permission: .readOnly, schema: BotReviewReply.schema)
        _ = try activeWork(work.id)
        guard let reply = try? JSONDecoder().decode(BotReviewReply.self, from: data) else {
            let text = (try? JSONDecoder().decode(BotDevelopmentReply.self, from: data))?.reply
            update(work.id) { $0.rounds[$0.rounds.count - 1].reviewReply = text }
            throw denied("審查回覆缺少有效的結論。")
        }

        let reason = reply.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        update(work.id) {
            let index = $0.rounds.count - 1
            $0.rounds[index].reviewReply = reply.reply
            $0.rounds[index].reason = reason
        }
        let latestTask = try requiredTask(activeWork(work.id))
        let latest = try await reviewSource.fingerprint(of: latestTask)
        _ = try activeWork(work.id)
        guard task.baseBranch == latestTask.baseBranch, latestTask.baseBranch == tasks.task(task.id)?.baseBranch,
              latest == fingerprint else {
            throw denied("審查期間內容或合併基準已變更，請重新審查。")
        }

        if reply.verdict == .pass {
            update(work.id, notice: .init(kind: .approved, text: "審查已通過，等你決定是否合併。")) {
                $0.approvedFingerprint = fingerprint
                $0.state = .awaitingDecision
                let index = $0.rounds.count - 1
                $0.rounds[index].verdict = .pass
                $0.rounds[index].finishedAt = Date()
            }
            tasks.startReview(task.id)
            return true
        }

        guard !reason.isEmpty else { throw denied("審查退回時須提供理由。") }
        let count = current.rejectionCount + 1
        guard update(work.id, notice: .init(kind: .returned, text: "第 \(count) 次退回：\(reason)"), {
            $0.approvedFingerprint = nil
            $0.rejectionCount = count
            $0.nextStep = .develop
            let index = $0.rounds.count - 1
            $0.rounds[index].verdict = .returnForChanges
            $0.rounds[index].finishedAt = Date()
        }) else {
            throw denied(center.persistenceError ?? "無法儲存退回紀錄。")
        }
        _ = try activeWork(work.id)
        if count >= 3 {
            attention(work.id, reason: "已達自動退回上限。\(reason)")
            return true
        }
        guard update(work.id, { $0.rounds.append(BotWorkRound(startedAt: Date())) }) else {
            throw denied(center.persistenceError ?? "無法儲存下一輪工作。")
        }
        return false
    }

    private func runTurn(
        _ work: BotWork, in group: BotGroup, task: TaskModel, botID: BotID, title: String,
        prompt: String, permission: BotPermission, schema: BotTurnSchema
    ) async throws -> Data {
        while center.isConversationOccupied(group.conversationID) {
            _ = try activeWork(work.id)
            await center.waitForConversationChange(group.conversationID)
        }
        _ = try activeWork(work.id)
        let isDevelopment = permission == .workspaceWrite
        defer { if isDevelopment { checks.botFinishedDevelopment(task.id) } }
        if isDevelopment {
            tasks.resumeWork(task.id)
            _ = try activeWork(work.id)
            checks.botStartedWork(task.id)
            _ = try activeWork(work.id)
        }
        let options = BotTurnOptions(directory: URL(fileURLWithPath: task.worktreePath), permission: permission,
                                     schema: schema, prompt: prompt, workID: work.id)
        let sender = BotSender(id: "system", name: "Splex", kind: .system)
        let (message, data): (BotMessage, Data?) = try await withCheckedThrowingContinuation { continuation in
            do {
                try center.send(title, to: botID, in: group.conversationID, from: sender, options: options) {
                    continuation.resume(returning: ($0, $1))
                }
            } catch { continuation.resume(throwing: error) }
        }
        _ = try activeWork(work.id)
        guard let data else { throw denied(message.note ?? "\(title)回合已停止。") }
        return data
    }

    private func activeWork(_ id: BotWorkID) throws -> BotWork {
        guard center.isAcceptingTurns else { throw BotActionError.shuttingDown }
        guard let work = work(id), activeWorkIDs[work.groupID] == id, work.state.isActive else {
            throw denied("工作已停止。")
        }
        if work.taskID != nil { _ = try requiredTask(work) }
        return work
    }

    private func requiredTask(_ work: BotWork) throws -> TaskModel {
        guard let id = work.taskID, let task = tasks.task(id), task.state == .working || task.state == .reviewing else {
            throw denied("任務已不在或無法繼續。")
        }
        guard !tasks.isBusy(id) else { throw denied("任務正在合併或清理。") }
        return task
    }

    private func memberProblem(_ id: BotID, as role: BotGroupRole, with other: BotID?) -> String? {
        guard let bot = bot(id) else { return "找不到 Bot。" }
        if role == .developer, bot.agent != .codex { return "開發者必須是 Codex。" }
        if groups.contains(where: { $0.leadID == id || $0.developerID == id }) { return "Bot 已是小組成員。" }
        if let name = center.discussionMembership?(id) { return "已在『\(name)』。" }
        if let other {
            guard let peer = self.bot(other), peer.id != id else { return "請選擇兩個不同的 Bot。" }
            guard peer.projectID == bot.projectID else { return "兩位成員必須在同一個專案。" }
        }
        return nil
    }

    @discardableResult
    private func update(_ id: BotWorkID, notice: BotWorkNotice? = nil, _ change: (inout BotWork) -> Void) -> Bool {
        guard let work = work(id) else { return false }
        let notice = notice.flatMap { event in group(work.groupID).map { ($0, id, event) } }
        return center.updateWorks({ works in
            if let index = works.firstIndex(where: { $0.id == id }) { change(&works[index]) }
        }, notice: notice)
    }

    private func attention(_ id: BotWorkID, reason: String) {
        update(id, notice: .init(kind: .needsAttention, text: reason)) {
            $0.state = .needsAttention
            $0.reason = reason
            if let index = $0.rounds.indices.last {
                $0.rounds[index].issue = reason
                if $0.rounds[index].finishedAt == nil { $0.rounds[index].finishedAt = Date() }
            }
        }
    }

    private func bot(_ id: BotID) -> Bot? { center.bots.first { $0.id == id } }
    private func group(_ id: BotGroupID) -> BotGroup? { groups.first { $0.id == id } }
    private func denied(_ reason: String) -> BotActionError { .forbidden(reason) }

    private static func state(for step: BotWork.Step) -> BotWork.State {
        switch step {
        case .develop: .developing
        case .check: .checking
        case .review: .reviewing
        }
    }

    private static func removalText(_ reason: TaskRemovalReason) -> String {
        switch reason {
        case .merged: "任務已合併。"
        case .discarded: "任務已丟棄。"
        case .forgotten: "已移除任務紀錄。"
        }
    }
}
