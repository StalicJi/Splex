import Foundation

/// 部門、往來紀錄與送達狀態的唯一變更入口。
@MainActor
final class DepartmentCenter {
    private let save: (DepartmentDocument) throws -> Void
    private let saveImmediately: (DepartmentDocument) throws -> Void
    private let now: () -> Date
    private let usage: (TaskAgent) -> DepartmentUsage?
    private var document: DepartmentDocument
    private var deliveryAttempts: [DepartmentID: DepartmentDeliveryAddress] = [:]
    private(set) var recoveryProblem: (reason: String, backupURL: URL?)?

    var onChange: (() -> Void)?

    var departments: [Department] { document.departments.elements }
    var conversations: [DepartmentConversation] { document.conversations.elements }
    var isAllPaused: Bool { document.isAllPaused }

    init(
        repository: DepartmentRepository, now: @escaping () -> Date = Date.init,
        usage: @escaping (TaskAgent) -> DepartmentUsage? = { _ in nil },
        writeInBackground: ((DepartmentDocument) -> Void)? = nil,
        writeImmediately: ((DepartmentDocument) throws -> Void)? = nil
    ) throws {
        self.now = now
        self.usage = usage
        saveImmediately = writeImmediately ?? repository.save
        switch repository.load(now: now()) {
        case .empty:
            document = DepartmentDocument()
            save = writeInBackground ?? repository.save
        case .recovered(let reason, let backupURL):
            document = DepartmentDocument()
            recoveryProblem = (reason, backupURL)
            if backupURL == nil, writeInBackground != nil {
                save = { _ in }
            } else {
                save = writeInBackground ?? repository.save
            }
        case .loaded(let loaded):
            document = loaded
            save = writeInBackground ?? repository.save
            try change { $0.recoverAfterRestart() }
        }
    }

    // MARK: - 部門

    func createDepartment(_ draft: DepartmentDraft) throws -> Department {
        let name = try validatedName(draft.name)
        let duty = try Self.validatedDuty(draft.duty)
        guard !departments.contains(where: { $0.workspaceID == draft.workspaceID }) else {
            throw DepartmentError.workspaceAlreadyHasDepartment
        }
        let assigned = Set(departments.compactMap(\.markNumber))
        guard departments.count < Department.markNumbers.count,
              let markNumber = Department.markNumbers.first(where: { !assigned.contains($0) })
        else { throw DepartmentError.departmentLimitReached }
        let department = Department(
            id: DepartmentID(), name: name, duty: duty, workspaceID: draft.workspaceID,
            agentType: draft.agentType, paneID: draft.paneID, openedBySplex: draft.openedBySplex,
            createdAt: now(), markNumber: markNumber
        )
        try change { $0.departments.elements.append(department) }
        return department
    }

    func updateDepartment(_ id: DepartmentID, name: String, duty: String) throws {
        let index = try departmentIndex(id)
        let name = try validatedName(name, excluding: id)
        let duty = try Self.validatedDuty(duty)
        try change { updated in
            updated.departments.elements[index].name = name
            updated.departments.elements[index].duty = duty
            for index in updated.conversations.elements.indices {
                updated.conversations.elements[index].renameParticipant(id, to: name)
            }
        }
    }

    func setPane(_ paneID: PaneID?, for id: DepartmentID, openedBySplex: Bool? = nil) throws {
        let index = try departmentIndex(id)
        try change { updated in
            updated.departments.elements[index].paneID = paneID
            if let openedBySplex { updated.departments.elements[index].openedBySplex = openedBySplex }
        }
    }

    func relocateDepartment(
        containing panes: Set<PaneID>, to workspace: WorkspaceModel, isTaskWorkspace: Bool,
        afterSaving: () -> Void
    ) throws {
        let moving = departments.filter { $0.paneID.map(panes.contains) == true }
        guard let department = moving.first else {
            afterSaving()
            return
        }
        if let reason = transferBlock(for: department.id, to: workspace.id, isTaskWorkspace: isTaskWorkspace) {
            throw DepartmentTransferBlock(departmentName: department.name, workspaceName: workspace.name, reason: reason)
        }
        guard moving.count == 1 else { throw DepartmentError.workspaceAlreadyHasDepartment }
        guard department.workspaceID != workspace.id else {
            afterSaving()
            return
        }
        let index = try departmentIndex(department.id)
        try change(savingWith: saveImmediately, afterSaving: afterSaving) {
            $0.departments.elements[index].workspaceID = workspace.id
        }
    }

    func repairWorkspaceRegistrations(
        destinationFor: (Department) -> WorkspaceID?, isTaskWorkspace: @MainActor (WorkspaceID) -> Bool
    ) throws {
        var relocations: [DepartmentID: WorkspaceID] = [:]
        for department in departments {
            relocations[department.id] = destinationFor(department)
        }

        // 以整批搬完後的位置判斷佔用。每次排除不能搬的部門，再檢查它們會留下的登記位置。
        // 仍可搬的部門一起存檔，讓連鎖搬移和位置互換都能在這次啟動完成。
        while !relocations.isEmpty {
            let proposed = relocations
            relocations = proposed.filter { id, target in
                transferBlock(for: id, to: target, isTaskWorkspace: isTaskWorkspace(target), proposed: proposed) == nil
            }
            if relocations.count == proposed.count { break }
        }

        guard !relocations.isEmpty else { return }
        try change(savingWith: saveImmediately) { updated in
            for index in updated.departments.elements.indices {
                let id = updated.departments.elements[index].id
                if let target = relocations[id] {
                    updated.departments.elements[index].workspaceID = target
                }
            }
        }
    }

    private func transferBlock(
        for id: DepartmentID, to target: WorkspaceID, isTaskWorkspace: Bool,
        proposed: [DepartmentID: WorkspaceID] = [:]
    ) -> DepartmentTransferBlock.Reason? {
        if isTaskWorkspace { return .taskWorkspace }
        let occupant = departments.first {
            $0.id != id && (proposed[$0.id] ?? $0.workspaceID) == target
        }
        return occupant.map { .occupied(departmentName: $0.name) }
    }

    func removeDepartment(_ id: DepartmentID) throws {
        let index = try departmentIndex(id)
        try change { updated in
            updated.departments.elements.remove(at: index)
            updated.endConversations { $0.includes(id) }
        }
    }

    func workspaceRemoved(_ id: WorkspaceID) throws {
        guard let department = departments.first(where: { $0.workspaceID == id }) else { return }
        try removeDepartment(department.id)
    }

    // MARK: - 對話

    func openConversation(
        topic: String, between first: DepartmentID, and second: DepartmentID, openedBy sender: DepartmentSender = .user
    ) throws -> DepartmentConversationID {
        let conversation = try newConversation(topic: topic, between: first, and: second, openedBy: sender)
        try change { $0.conversations.elements.append(conversation) }
        return conversation.id
    }

    func startConversation(
        topic: String, between first: DepartmentID, and second: DepartmentID,
        firstRecipient: DepartmentID, body: String
    ) throws -> DepartmentConversationID {
        let content = body.trimmingCharacters(in: .whitespacesAndNewlines)
        try Self.validateBody(content)
        var conversation = try newConversation(topic: topic, between: first, and: second, openedBy: .user)
        _ = try conversation.appendMessage(from: .user, to: .department(firstRecipient), kind: .assignment,
                                           body: content, at: now(), isAllPaused: isAllPaused)
        try change { $0.conversations.elements.append(conversation) }
        return conversation.id
    }

    static func validatedTopic(_ rawTopic: String) throws -> String {
        let topic = rawTopic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...60).contains(topic.count), !hasControlCharacters(rawTopic) else { throw DepartmentError.invalidTopic }
        return topic
    }

    private func newConversation(
        topic rawTopic: String, between first: DepartmentID, and second: DepartmentID, openedBy sender: DepartmentSender
    ) throws -> DepartmentConversation {
        let topic = try Self.validatedTopic(rawTopic)
        guard first != second else { throw DepartmentError.participantsMustDiffer }
        let participants = try [first, second].map(participant)
        if case .department(let id) = sender {
            guard id == first || id == second else { throw DepartmentError.senderNotInConversation }
            if let existing = conversations.first(where: {
                $0.state != .ended && $0.includes(first) && $0.includes(second)
            }) {
                throw DepartmentError.conversationAlreadyOpen(existing.id)
            }
        }
        return DepartmentConversation(
            id: DepartmentConversationID(), topic: topic, participants: participants, createdAt: now()
        )
    }

    func pauseConversation(_ id: DepartmentConversationID) throws {
        try changeConversation(id) { conversation in
            try conversation.requireOpen()
            if conversation.state == .active { conversation.state = .paused(.user) }
        }
    }

    func resumeConversation(_ id: DepartmentConversationID) throws {
        try changeConversation(id) { conversation in
            try conversation.requireOpen()
            guard case .paused = conversation.state else { return }
            conversation.resume(keepingHeld: isAllPaused, at: now())
        }
    }

    func endConversation(_ id: DepartmentConversationID) throws {
        _ = try conversationIndex(id)
        try change { $0.endConversations { $0.id == id } }
    }

    func reopenConversation(_ id: DepartmentConversationID) throws {
        try changeConversation(id) { conversation in
            guard conversation.state == .ended else { throw DepartmentError.conversationNotEnded }
            conversation.participants = try conversation.participants.map { try participant($0.id) }
            conversation.state = .paused(.user)
        }
    }

    func setAllPaused(_ paused: Bool) throws {
        guard isAllPaused != paused else { return }
        try change { updated in
            updated.isAllPaused = paused
            if !paused {
                for index in updated.conversations.elements.indices
                    where updated.conversations.elements[index].state == .active {
                    updated.conversations.elements[index].releaseHeldMessages()
                }
            }
        }
    }

    // MARK: - 訊息

    func send(
        in id: DepartmentConversationID, from sender: DepartmentSender, to recipient: DepartmentRecipient,
        kind: DepartmentMessageKind, body: String
    ) throws -> DepartmentMessage {
        try appendMessage(in: id, from: sender, to: recipient, kind: kind, body: body.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// CLI 傳來的文字保留前後空白與換行，讓 heredoc 和讀檔的內容逐字送達。
    func relayMessage(
        in id: DepartmentConversationID, from sender: DepartmentID, to recipient: DepartmentRecipient,
        kind: DepartmentMessageKind, body: String
    ) throws -> DepartmentMessage {
        try appendMessage(in: id, from: .department(sender), to: recipient, kind: kind, body: body)
    }

    func startWithMessage(
        topic: String, from sender: DepartmentID, to recipient: DepartmentID, kind: DepartmentMessageKind, body: String
    ) throws -> (id: DepartmentConversationID, message: DepartmentMessage) {
        try Self.validateBody(body)
        var conversation = try newConversation(topic: topic, between: sender, and: recipient, openedBy: .department(sender))
        let message = try conversation.appendMessage(from: .department(sender), to: .department(recipient), kind: kind,
                                                      body: body, at: now(), isAllPaused: isAllPaused)
        try change { $0.conversations.elements.append(conversation) }
        return (conversation.id, message)
    }

    static func validateBody(_ body: String) throws {
        guard body.utf8.count <= ControlProtocol.maxDepartmentMessageBytes,
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DepartmentError.invalidMessageBody }
    }

    private func appendMessage(
        in id: DepartmentConversationID, from sender: DepartmentSender, to recipient: DepartmentRecipient,
        kind: DepartmentMessageKind, body: String
    ) throws -> DepartmentMessage {
        try Self.validateBody(body)
        let timestamp = now()
        return try changeConversation(id) { conversation in
            try conversation.appendMessage(from: sender, to: recipient, kind: kind, body: body,
                                           at: timestamp, isAllPaused: isAllPaused)
        }
    }

    func pendingDecisionCount(for id: DepartmentID? = nil) -> Int {
        let sender = id.map(DepartmentSender.department)
        let existing = Set(departments.map { DepartmentSender.department($0.id) })
        return conversations.filter { $0.state != .ended }.reduce(0) { count, conversation in
            count + conversation.messages.count(where: {
                $0.needsUserDecision && existing.contains($0.sender) && (sender == nil || $0.sender == sender)
            })
        }
    }

    func markHandled(_ messageID: DepartmentMessageID, in conversationID: DepartmentConversationID) throws {
        try changeConversation(conversationID) { conversation in
            try conversation.changeMessage(messageID) { message in
                guard case .user(_, let held) = message.destination else { throw DepartmentError.messageNotForUser }
                message.destination = .user(needsDecision: false, heldDuringPause: held)
            }
        }
    }

    func recordStoppedWithoutMessage(_ id: DepartmentID, in conversationID: DepartmentConversationID) throws {
        let timestamp = now()
        try changeConversation(conversationID) { conversation in
            try conversation.requireOpen()
            guard let participant = conversation.participants.first(where: { $0.id == id }) else {
                throw DepartmentError.senderNotInConversation
            }
            conversation.history.elements.append(.system(DepartmentSystemNotice(
                body: DepartmentSystemNotice.stoppedWithoutMessageBody(for: participant.name),
                createdAt: timestamp, kind: .stoppedWithoutMessage
            )))
        }
    }

    // MARK: - 送達

    private func waitingCandidates(for id: DepartmentID) -> [(index: Int, message: DepartmentMessage)] {
        guard !isAllPaused, departments.contains(where: { $0.id == id }),
              !conversations.contains(where: { $0.hasInFlightDelivery(for: id) }) else { return [] }
        return conversations.indices.compactMap { index -> (index: Int, message: DepartmentMessage)? in
            let conversation = conversations[index]
            guard conversation.state == .active, let message = conversation.nextWaitingMessage(for: id) else {
                return nil
            }
            return (index, message)
        }.sorted { $0.message.hasDeliveryPriority(over: $1.message) }
    }

    func nextWaitingAddress(for id: DepartmentID) -> DepartmentDeliveryAddress? {
        guard let candidate = waitingCandidates(for: id).first else { return nil }
        return DepartmentDeliveryAddress(conversationID: conversations[candidate.index].id,
                                         messageID: candidate.message.id, recipientID: id)
    }

    func nextDelivery(for id: DepartmentID, matching address: DepartmentDeliveryAddress? = nil) throws -> DepartmentDelivery? {
        var candidates = waitingCandidates(for: id)
        guard let first = candidates.first else { return nil }
        if let address {
            guard address.recipientID == id, address.conversationID == conversations[first.index].id,
                  address.messageID == first.message.id else { return nil }
            candidates = [first]
        }

        let timestamp = now()
        let delivery: DepartmentDelivery? = try change { updated in
            for (index, candidate) in candidates {
                let blocked = checkUsage(for: &updated.conversations.elements[index], at: timestamp)
                if !blocked.isEmpty {
                    updated.conversations.elements[index].state = .paused(.usage)
                    updated.conversations.elements[index].usagePauseResets = blocked
                    continue
                }
                let address = DepartmentDeliveryAddress(
                    conversationID: conversations[index].id, messageID: candidate.id, recipientID: id, attemptID: UUID()
                )
                let message = try updated.conversations.elements[index].changeMessage(candidate.id) {
                    try $0.changeDelivery(for: id, from: .waiting, to: .sending)
                    return $0
                }
                return DepartmentDelivery(address: address, message: message)
            }
            return nil
        }
        if let delivery { deliveryAttempts[id] = delivery.address }
        return delivery
    }

    func canDeliver(_ address: DepartmentDeliveryAddress) -> Bool {
        !isAllPaused && deliveryAttempts[address.recipientID] == address
            && conversations.contains { $0.id == address.conversationID && $0.state == .active }
    }

    func reportDelivery(_ address: DepartmentDeliveryAddress, outcome: DepartmentDeliveryOutcome) throws {
        guard deliveryAttempts[address.recipientID] == address else { throw DepartmentError.invalidDeliveryState }
        try changeConversation(address.conversationID) { conversation in
            let state: DepartmentDeliveryState = switch outcome {
            case .delivered: .delivered
            case .unconfirmed: .unconfirmed
            case .deferred: conversation.state == .ended ? .unsent : .waiting
            }
            try conversation.changeMessage(address.messageID) {
                try $0.changeDelivery(for: address.recipientID, from: .sending, to: state)
            }
            if outcome == .unconfirmed, conversation.state != .ended {
                conversation.state = .paused(.unconfirmedDelivery)
            }
        }
        deliveryAttempts.removeValue(forKey: address.recipientID)
    }

    func resolveUnconfirmedDelivery(
        _ address: DepartmentDeliveryAddress, resolution: DepartmentUnconfirmedResolution
    ) throws {
        try changeConversation(address.conversationID) { conversation in
            let state: DepartmentDeliveryState
            switch resolution {
            case .retry:
                try conversation.requireOpen()
                state = conversation.isPaused(allPaused: isAllPaused) ? .held : .waiting
            case .assumeDelivered:
                state = .delivered
            }
            try conversation.changeMessage(address.messageID) {
                try $0.changeDelivery(for: address.recipientID, from: .unconfirmed, to: state)
            }
        }
    }

    private func checkUsage(
        for conversation: inout DepartmentConversation, at timestamp: Date
    ) -> [String: DepartmentTimestamp] {
        let participants = Set(conversation.participants.map(\.id))
        let agents = Set(departments.filter { participants.contains($0.id) }.map(\.agentType))
        var resets: [String: DepartmentTimestamp] = [:]
        for agent in agents {
            let key = agent.rawValue
            if let override = conversation.usageOverrides[key], timestamp < override.wrappedValue { continue }
            guard let window = usage(agent) else { continue }
            // 沒有重置時間的來源，按「繼續」後忽略讀數，直到來源能辨識出新時段。
            let reset = window.resetsAt ?? .distantPast
            if let expiredReset = conversation.expiredUsageOverrides?[key] {
                if expiredReset.wrappedValue == reset { continue }
                // 讀到新時段就結束略過，即使用量還低於門檻。
                conversation.expiredUsageOverrides?.removeValue(forKey: key)
            }
            if window.usedPercent >= 80 {
                resets[key] = DepartmentTimestamp(wrappedValue: reset)
            }
        }
        return resets
    }

    // MARK: - 驗證與存檔

    func validatedName(_ raw: String, excluding id: DepartmentID? = nil) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...20).contains(name.count), !Self.hasControlCharacters(raw) else {
            throw DepartmentError.invalidName
        }
        let matches: (String) -> Bool = { $0.caseInsensitiveCompare(name) == .orderedSame }
        guard !["你", "使用者", "user"].contains(where: matches) else { throw DepartmentError.reservedName }
        guard !departments.contains(where: { $0.id != id && matches($0.name) }) else {
            throw DepartmentError.duplicateName
        }
        return name
    }

    static func validatedDuty(_ raw: String) throws -> String {
        let duty = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...60).contains(duty.count), !hasControlCharacters(raw) else { throw DepartmentError.invalidDuty }
        return duty
    }

    private static func hasControlCharacters(_ text: String) -> Bool {
        text.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) != nil
    }

    private func participant(_ id: DepartmentID) throws -> DepartmentParticipant {
        DepartmentParticipant(departments[try departmentIndex(id)])
    }

    private func departmentIndex(_ id: DepartmentID) throws -> Int {
        guard let index = departments.firstIndex(where: { $0.id == id }) else {
            throw DepartmentError.departmentNotFound
        }
        return index
    }

    private func conversationIndex(_ id: DepartmentConversationID) throws -> Int {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else {
            throw DepartmentError.conversationNotFound
        }
        return index
    }

    private func changeConversation<Result>(
        _ id: DepartmentConversationID, _ edit: (inout DepartmentConversation) throws -> Result
    ) throws -> Result {
        let index = try conversationIndex(id)
        return try change { try edit(&$0.conversations.elements[index]) }
    }

    /// 先依序排入存檔再公布變更。App 結束前會等所有寫入完成。
    private func change<Result>(
        savingWith write: ((DepartmentDocument) throws -> Void)? = nil,
        afterSaving: () -> Void = {},
        _ edit: (inout DepartmentDocument) throws -> Result
    ) throws -> Result {
        var updated = document
        let result = try edit(&updated)
        if updated != document {
            updated.recordPauses(since: document, at: now())
            try (write ?? save)(updated)
            document = updated
            afterSaving()
            onChange?()
        }
        return result
    }
}

private extension DepartmentDocument {
    mutating func recoverAfterRestart() {
        recoverMarks()
        conversations.elements.removeAll { conversation in
            conversation.participants.count != 2 || conversation.participants[0].id == conversation.participants[1].id
        }
        for index in conversations.elements.indices {
            conversations.elements[index].recoverAfterRestart()
        }
        let existing = Set(departments.elements.map(\.id))
        endConversations { conversation in
            conversation.participants.contains { !existing.contains($0.id) }
        }
    }

    mutating func recoverMarks() {
        var assigned: Set<Int> = []
        var unassigned: [Int] = []
        // 先保留第一筆合法編號，再依存檔順序補值，以免舊資料占用後面已有的編號。
        for (index, department) in departments.elements.enumerated() {
            guard let number = department.markNumber, Department.markNumbers.contains(number),
                  assigned.insert(number).inserted else {
                unassigned.append(index)
                continue
            }
        }
        var freeNumbers = Department.markNumbers.filter { !assigned.contains($0) }.makeIterator()
        for index in unassigned {
            departments.elements[index].markNumber = freeNumbers.next()
        }
        var marksByID: [DepartmentID: Int?] = [:]
        for department in departments.elements {
            marksByID.updateValue(department.markNumber, forKey: department.id)
        }
        for index in conversations.elements.indices {
            for position in conversations.elements[index].participants.indices {
                let participant = conversations.elements[index].participants[position]
                if let current = marksByID[participant.id] {
                    conversations.elements[index].participants[position].markNumber = current
                } else if let number = participant.markNumber, !Department.markNumbers.contains(number) {
                    conversations.elements[index].participants[position].markNumber = nil
                }
            }
        }
    }

    mutating func endConversations(where shouldEnd: (DepartmentConversation) -> Bool) {
        var ended: [DepartmentConversation] = []
        conversations.elements.removeAll { conversation in
            guard conversation.state != .ended, shouldEnd(conversation) else { return false }
            var closed = conversation
            closed.end()
            ended.append(closed)
            return true
        }
        // 每次結束時移到清單末端，回收舊紀錄時依結束順序計算。
        conversations.elements.append(contentsOf: ended)
        let excess = conversations.elements.count(where: { $0.state == .ended }) - 50
        if excess > 0 {
            let oldest = conversations.elements.indices.filter { conversations.elements[$0].state == .ended }
            for index in oldest.prefix(excess).reversed() {
                conversations.elements.remove(at: index)
            }
        }
    }
}
