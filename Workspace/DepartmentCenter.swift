import Foundation

/// 部門、往來紀錄與送達狀態的唯一變更入口。
@MainActor
final class DepartmentCenter {
    private let repository: DepartmentRepository
    private let now: () -> Date
    private let usage: (TaskAgent) -> DepartmentUsage?
    private var document: DepartmentDocument

    var departments: [Department] { document.departments.elements }
    var conversations: [DepartmentConversation] { document.conversations.elements }
    var isAllPaused: Bool { document.isAllPaused }

    init(
        repository: DepartmentRepository, now: @escaping () -> Date = Date.init,
        usage: @escaping (TaskAgent) -> DepartmentUsage? = { _ in nil }
    ) throws {
        self.repository = repository
        self.now = now
        self.usage = usage
        switch repository.load(now: now()) {
        case .empty, .recovered:
            document = DepartmentDocument()
        case .loaded(let loaded):
            document = loaded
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
        guard departments.count < 8 else { throw DepartmentError.departmentLimitReached }
        let department = Department(
            id: DepartmentID(), name: name, duty: duty, workspaceID: draft.workspaceID,
            agentType: draft.agentType, paneID: draft.paneID, openedBySplex: draft.openedBySplex, createdAt: now()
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

    func setPane(_ paneID: PaneID?, for id: DepartmentID, openedBySplex: Bool = false) throws {
        let index = try departmentIndex(id)
        try change { updated in
            updated.departments.elements[index].paneID = paneID
            updated.departments.elements[index].openedBySplex = openedBySplex
        }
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
        let topic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...60).contains(topic.count) else { throw DepartmentError.invalidTopic }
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
        let conversation = DepartmentConversation(
            id: DepartmentConversationID(), topic: topic, participants: participants, createdAt: now()
        )
        try change { $0.conversations.elements.append(conversation) }
        return conversation.id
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
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, body.utf8.count <= 16 * 1_024 else { throw DepartmentError.invalidMessageBody }
        let timestamp = now()
        return try changeConversation(id) { conversation in
            try conversation.appendMessage(from: sender, to: recipient, kind: kind, body: body,
                                           at: timestamp, isAllPaused: isAllPaused)
        }
    }

    func pendingDecisionCount(for id: DepartmentID? = nil) -> Int {
        let sender = id.map(DepartmentSender.department)
        return conversations.reduce(0) { count, conversation in
            count + conversation.messages.count(where: {
                $0.needsUserDecision && (sender == nil || $0.sender == sender)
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
                body: "\(participant.name) 停下來了，沒有傳訊息", createdAt: timestamp
            )))
        }
    }

    // MARK: - 送達

    func nextDelivery(for id: DepartmentID) throws -> DepartmentDelivery? {
        guard !isAllPaused, departments.contains(where: { $0.id == id }) else { return nil }
        guard !conversations.contains(where: { $0.hasInFlightDelivery(for: id) }) else { return nil }
        let candidates = conversations.indices.compactMap { index -> (index: Int, message: DepartmentMessage)? in
            let conversation = conversations[index]
            guard conversation.state == .active, let message = conversation.nextWaitingMessage(for: id) else {
                return nil
            }
            return (index, message)
        }.sorted { $0.message.hasDeliveryPriority(over: $1.message) }
        guard !candidates.isEmpty else { return nil }

        let timestamp = now()
        return try change { updated in
            for (index, candidate) in candidates {
                let blocked = checkUsage(for: &updated.conversations.elements[index], at: timestamp)
                if !blocked.isEmpty {
                    updated.conversations.elements[index].state = .paused(.usage)
                    updated.conversations.elements[index].usagePauseResets = blocked
                    continue
                }
                let address = DepartmentDeliveryAddress(
                    conversationID: conversations[index].id, messageID: candidate.id, recipientID: id
                )
                let message = try updated.conversations.elements[index].changeMessage(candidate.id) {
                    try $0.changeDelivery(for: id, from: .waiting, to: .sending)
                    return $0
                }
                return DepartmentDelivery(address: address, message: message)
            }
            return nil
        }
    }

    func reportDelivery(_ address: DepartmentDeliveryAddress, outcome: DepartmentDeliveryOutcome) throws {
        try changeConversation(address.conversationID) { conversation in
            let state: DepartmentDeliveryState = outcome == .delivered ? .delivered : .unconfirmed
            try conversation.changeMessage(address.messageID) {
                try $0.changeDelivery(for: address.recipientID, from: .sending, to: state)
            }
            if outcome == .unconfirmed, conversation.state != .ended {
                conversation.state = .paused(.unconfirmedDelivery)
            }
        }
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
            if let expiredReset = conversation.expiredUsageOverrides?[key] {
                if expiredReset.wrappedValue == window.resetsAt { continue }
                // 讀到新時段就結束略過，即使用量還低於門檻。
                conversation.expiredUsageOverrides?.removeValue(forKey: key)
            }
            if window.usedPercent >= 80 {
                resets[key] = DepartmentTimestamp(wrappedValue: window.resetsAt)
            }
        }
        return resets
    }

    // MARK: - 驗證與存檔

    private func validatedName(_ raw: String, excluding id: DepartmentID? = nil) throws -> String {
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

    private static func validatedDuty(_ raw: String) throws -> String {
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

    /// 存檔成功後才公布變更。送達通道拿到訊息時，送出中的狀態已經落盤。
    private func change<Result>(_ edit: (inout DepartmentDocument) throws -> Result) throws -> Result {
        var updated = document
        let result = try edit(&updated)
        if updated != document {
            try repository.save(updated)
            document = updated
        }
        return result
    }
}

private extension DepartmentDocument {
    mutating func recoverAfterRestart() {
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
