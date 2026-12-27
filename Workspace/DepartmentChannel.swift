import Foundation
import OSLog

/// 把部門的待送訊息交給對應的終端機，並用 agent 的狀態確認是否收到。
@MainActor
final class DepartmentChannel {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Splex", category: "Departments")
    private static let confirmationInterval: TimeInterval = 15

    struct CompletedTurn {
        let alertsUser: Bool
        let alert: AgentAlert
    }

    private struct Turn {
        let address: DepartmentDeliveryAddress
        let pid: Int32?
        let baseline: AgentActivity
        let deadline: TimeInterval
        let previousOutbound: Set<DepartmentMessageID>
        var confirmed = false

        func hasStarted(_ activity: AgentActivity) -> Bool {
            activity.sessionId == baseline.sessionId && (
                activity.status == .busy
                    || (activity.statusChangedAt != nil && activity.statusChangedAt != baseline.statusChangedAt)
                    || (activity.lastReply != nil && activity.lastReply != baseline.lastReply)
                    || (activity.lastAnswer != nil && activity.lastAnswer != baseline.lastAnswer)
            )
        }
    }

    let center: DepartmentCenter
    private let workspaces: WorkspaceManager
    private let freshActivity: @MainActor (SessionID) async -> AgentActivity?
    private let clock: () -> TimeInterval
    private let inspectProcess: (Int32) -> AgentProcess?
    private var turns: [SessionID: Turn] = [:]
    private var lastStatuses: [SessionID: AgentActivity.Status] = [:]
    private var scheduled: [DepartmentID: Task<Void, Never>] = [:]
    private var reservations: [DepartmentID: DepartmentDeliveryAddress] = [:]
    private var introductions: [SessionID: (baseline: AgentActivity, deadline: TimeInterval)] = [:]

    init(
        center: DepartmentCenter, workspaces: WorkspaceManager,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        inspectProcess: @escaping (Int32) -> AgentProcess? = AgentProcess.inspect,
        freshActivity: @escaping @MainActor (SessionID) async -> AgentActivity?
    ) {
        self.center = center
        self.workspaces = workspaces
        self.clock = clock
        self.inspectProcess = inspectProcess
        self.freshActivity = freshActivity
    }

    /// 先處理上一則的確認與回合結果，再交由 AgentMonitor 決定提示。
    func observe(_ activities: [SessionID: AgentActivity]) -> [SessionID: CompletedTurn] {
        let active = Dictionary(uniqueKeysWithValues: center.departments.compactMap { department in
            pane(for: department).map { ($0.sessionID, department) }
        })
        lastStatuses = lastStatuses.filter { active[$0.key] != nil }
        for sessionID in active.keys {
            guard let activity = activities[sessionID], let status = activity.status else { continue }
            if lastStatuses.updateValue(status, forKey: sessionID) == .idle, status == .busy {
                workspaces.clearDepartmentDraft(in: sessionID, whenWorkBegan: activity.statusChangedAt)
            }
        }
        introductions = introductions.filter { sessionID, brief in
            guard active[sessionID] != nil, clock() < brief.deadline else { return false }
            guard let activity = activities[sessionID] else { return true }
            return activity.status == .idle && activity.statusChangedAt == brief.baseline.statusChangedAt
                && activity.lastReply == brief.baseline.lastReply
        }

        var completed: [SessionID: CompletedTurn] = [:]
        for (sessionID, var turn) in turns {
            let session = workspaces.liveSession(sessionID)
            let matches = active[sessionID]?.id == turn.address.recipientID && session?.foregroundProcessID == turn.pid
            let activity = matches ? activities[sessionID] : nil
            if !turn.confirmed {
                let now = clock()
                if now <= turn.deadline, let activity, turn.hasStarted(activity) {
                    guard report(turn.address, as: .delivered) else {
                        turns.removeValue(forKey: sessionID)
                        continue
                    }
                    turn.confirmed = true
                    turns[sessionID] = turn
                } else if now >= turn.deadline {
                    _ = report(turn.address, as: .unconfirmed)
                    turns.removeValue(forKey: sessionID)
                }
            }
            guard turn.confirmed else { continue }
            if !matches || (activity != nil && activity?.sessionId != turn.baseline.sessionId) {
                turns.removeValue(forKey: sessionID)
            } else if let activity, activity.isIdle {
                completed[sessionID] = finish(turn, activity: activity)
                turns.removeValue(forKey: sessionID)
            }
        }
        return completed
    }

    func scheduleDeliveries(after activities: [SessionID: AgentActivity]) {
        for department in center.departments where scheduled[department.id] == nil {
            guard let pane = pane(for: department), let activity = activities[pane.sessionID], activity.isIdle,
                  turns[pane.sessionID] == nil, introductions[pane.sessionID] == nil,
                  !workspaces.departmentHasDraft(in: pane.sessionID) else { continue }
            let id = department.id
            scheduled[id] = Task { [weak self] in
                guard let self else { return }
                defer { self.scheduled.removeValue(forKey: id) }
                _ = await self.deliverNext(to: id)
            }
        }
    }

    func stop() {
        for task in scheduled.values { task.cancel() }
        for address in reservations.values { _ = report(address, as: .deferred) }
        reservations.removeAll()
    }

    /// 「立即送出」只對這一次略過草稿，閒置、暫停和確認規則照常。
    @discardableResult
    func sendImmediately(to id: DepartmentID) async -> Bool {
        await deliverNext(to: id, ignoringDraft: true)
    }

    @discardableResult
    func deliverNext(to id: DepartmentID, ignoringDraft: Bool = false) async -> Bool {
        guard let department = center.departments.first(where: { $0.id == id }),
              let pane = pane(for: department), let session = workspaces.liveSession(pane.sessionID),
              turns[pane.sessionID] == nil, introductions[pane.sessionID] == nil,
              ignoringDraft || !workspaces.departmentHasDraft(in: pane.sessionID) else { return false }
        let pid = session.foregroundProcessID
        let delivery: DepartmentDelivery
        do {
            guard let next = try center.nextDelivery(for: id) else { return false }
            delivery = next
        } catch {
            Self.logger.error("取得部門待送訊息失敗：\(error.localizedDescription, privacy: .public)")
            return false
        }
        reservations[id] = delivery.address
        let current = await freshActivity(pane.sessionID)
        guard reservations[id] == delivery.address else { return false }
        reservations.removeValue(forKey: id)
        guard let current, current.isIdle, !Task.isCancelled,
              self.pane(for: department) == pane, session.foregroundProcessID == pid,
              center.canDeliver(delivery.address), ignoringDraft || !workspaces.departmentHasDraft(in: pane.sessionID),
              let conversation = center.conversations.first(where: { $0.id == delivery.address.conversationID }) else {
            _ = report(delivery.address, as: .deferred)
            return false
        }

        turns[pane.sessionID] = Turn(
            address: delivery.address, pid: pid, baseline: current, deadline: clock() + Self.confirmationInterval,
            previousOutbound: Set(outbound(from: id).map(\.id)))
        session.sendText(DepartmentMessagePrompt.format(delivery.message, in: conversation))
        session.sendReturnKey()
        return true
    }

    func pane(for department: Department) -> AgentPane? {
        guard let pane = department.paneID, workspaces.department(at: pane, in: department.workspaceID)?.id == department.id,
              let sessionID = workspaces.sessionID(for: pane, in: department.workspaceID),
              workspaces.liveSession(sessionID)?.codingAgent == department.agentType.codingAgent else { return nil }
        return AgentPane(pane: pane, sessionID: sessionID)
    }

    func openTab(for id: DepartmentID) throws {
        let department = try availableDepartment(id)
        guard let workspace = workspaces.workspace(department.workspaceID) else { throw DepartmentLaunchError.missingDepartment }
        guard let socketPath = workspaces.departmentSocketPath else { throw DepartmentLaunchError.missingControlService }
        let directory = workspace.workingDirectory
        if department.agentType == .codex, codexActive(in: directory) {
            throw DepartmentLaunchError.codexAlreadyRunning
        }
        let launch = DepartmentAgentLaunch.launch(
            agent: department.agentType, directory: directory, socketPath: socketPath,
            brief: DepartmentAgentLaunch.brief(for: department, departments: center.departments))
        switch workspaces.openBackgroundTab(in: workspace.id, workingDirectory: directory, launch: launch, name: department.name) {
        case .success(let pane):
            do {
                try center.setPane(pane.pane, for: id, openedBySplex: true)
            } catch {
                workspaces.closePane(pane.pane, in: workspace.id)
                throw error
            }
        case .failure(.workspaceNotFound): throw DepartmentLaunchError.missingDepartment
        case .failure(.sessionFailed(let reason)): throw DepartmentLaunchError.launchFailed(reason)
        }
    }

    func adoptPane(_ pane: PaneID, for id: DepartmentID) async throws {
        let department = try availableDepartment(id)
        let workspaceID = department.workspaceID
        guard let workspace = workspaces.workspace(workspaceID),
              let sessionID = workspaces.sessionID(for: pane, in: workspaceID),
              let session = workspaces.liveSession(sessionID) else { throw DepartmentLaunchError.paneUnavailable }
        try validateAdoption(department, session: session, id: sessionID, in: workspace)
        let pid = session.foregroundProcessID
        guard let activity = await freshActivity(sessionID), activity.isIdle, !Task.isCancelled else {
            throw DepartmentLaunchError.notIdle
        }
        let current = try availableDepartment(id)
        guard let currentWorkspace = workspaces.workspace(workspaceID),
              workspaces.sessionID(for: pane, in: workspaceID) == sessionID,
              workspaces.liveSession(sessionID) === session, session.foregroundProcessID == pid else {
            throw DepartmentLaunchError.paneUnavailable
        }
        try validateAdoption(current, session: session, id: sessionID, in: currentWorkspace)
        try center.setPane(pane, for: id, openedBySplex: false)
        introductions[sessionID] = (activity, clock() + Self.confirmationInterval)
        session.sendText(DepartmentAgentLaunch.brief(for: current, departments: center.departments))
        session.sendReturnKey()
    }

    private func validateAdoption(_ department: Department, session: TerminalSession, id: SessionID, in workspace: WorkspaceModel) throws {
        if session.codingAgent == .codex { throw DepartmentLaunchError.codexPane }
        if workspaces.tracksClaudeBackgroundSession(id) || workspace.sessions[id]?.claudeBackgroundJobID != nil
            || session.foregroundArguments.flatMap(ClaudeBackgroundSession.attachJobID) != nil {
            throw DepartmentLaunchError.backgroundClaude
        }
        guard department.agentType == .claude, session.codingAgent == .claude else { throw DepartmentLaunchError.paneUnavailable }
        guard !workspaces.departmentHasDraft(in: id) else { throw DepartmentLaunchError.notIdle }
    }

    private func availableDepartment(_ id: DepartmentID) throws -> Department {
        guard let department = center.departments.first(where: { $0.id == id }) else {
            throw DepartmentLaunchError.missingDepartment
        }
        if pane(for: department) != nil || isStillLaunching(department) { throw DepartmentLaunchError.alreadyRunning }
        return department
    }

    private func isStillLaunching(_ department: Department) -> Bool {
        guard department.openedBySplex, let pane = department.paneID,
              let id = workspaces.sessionID(for: pane, in: department.workspaceID),
              let session = workspaces.liveSession(id) else { return false }
        return session.codingAgent == nil && !session.isForegroundIdle
    }

    private func codexActive(in directory: String) -> Bool {
        let canonical = WorkspaceManager.canonicalPath(directory)
        if TabAgentLauncher(workspaces: workspaces, inspectProcess: inspectProcess).isCodexActive(in: canonical) { return true }
        return center.departments.contains { department in
            guard department.agentType == .codex, let workspace = workspaces.workspace(department.workspaceID),
                  WorkspaceManager.canonicalPath(workspace.workingDirectory) == canonical else { return false }
            return isStillLaunching(department)
        }
    }

    private func report(_ address: DepartmentDeliveryAddress, as outcome: DepartmentDeliveryOutcome) -> Bool {
        do {
            try center.reportDelivery(address, outcome: outcome)
            return true
        } catch {
            Self.logger.error("無法更新部門送達狀態：\(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func outbound(from department: DepartmentID) -> [DepartmentMessage] {
        center.conversations.flatMap(\.messages).filter { $0.sender == .department(department) }
    }

    private func finish(_ turn: Turn, activity: AgentActivity) -> CompletedTurn {
        let id = turn.address.recipientID
        let sent = outbound(from: id).filter { !turn.previousOutbound.contains($0.id) }
        let sentToUser = sent.contains {
            if case .user = $0.destination { return true }
            return false
        }
        if sent.isEmpty {
            do {
                try center.recordStoppedWithoutMessage(id, in: turn.address.conversationID)
            } catch {
                Self.logger.error("無法記錄部門停止：\(error.localizedDescription, privacy: .public)")
            }
        }
        let preview = activity.lastAnswer ?? "部門這一輪已結束"
        return CompletedTurn(alertsUser: sent.isEmpty || sentToUser, alert: .answered(preview, at: activity.statusChangedAt ?? Date()))
    }
}
