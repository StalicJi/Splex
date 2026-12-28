import Foundation

struct DepartmentActiveTurn: Equatable {
    enum WaitingFor: Equatable {
        case authorization
        case answer
    }

    let address: DepartmentDeliveryAddress
    var waitingFor: WaitingFor? = nil
}

struct DepartmentActivity: Equatable {
    enum Status: Int {
        case needsDecision, paused, needsAuthorization, needsAnswer, replying, processing
        case deliveryUnconfirmed, incoming, partnerStopped, awaitingAvailability, awaitingReply, stopped
    }

    let conversationID: DepartmentConversationID
    let topic: String
    let partner: DepartmentParticipant
    let status: Status
    let otherCount: Int
    let isPaused: Bool
    let messageCount: Int
    let messageLimit: Int
    let hasMessages: Bool

    static func primary(
        for department: DepartmentID, conversations: [DepartmentConversation], departments: [Department],
        turn: DepartmentActiveTurn?, allPaused: Bool
    ) -> Self? {
        let relevant = conversations.filter { $0.state != .ended && $0.includes(department) }
        var best: (thread: DepartmentConversation, partner: DepartmentParticipant, status: Status, lastMessageAt: Date?)?
        for thread in relevant {
            guard let participant = thread.participants.first(where: { $0.id != department }) else { continue }
            let partner = departments.first { $0.id == participant.id }.map(DepartmentParticipant.init) ?? participant
            let messages = thread.messages
            let status = status(
                for: department, partner: partner, messages: messages, entries: thread.entries,
                turn: turn.flatMap { $0.address.conversationID == thread.id ? $0 : nil },
                isPaused: thread.isPaused(allPaused: allPaused))
            let lastMessageAt = messages.last?.createdAt
            if let best {
                guard status.rawValue <= best.status.rawValue else { continue }
                if status == best.status {
                    switch (lastMessageAt, best.lastMessageAt) {
                    case (nil, .some): continue
                    case (.some(let date), .some(let previous)) where date < previous: continue
                    case (nil, nil) where thread.createdAt < best.thread.createdAt: continue
                    default: break
                    }
                }
            }
            best = (thread, partner, status, lastMessageAt)
        }
        guard let best else { return nil }
        return Self(conversationID: best.thread.id, topic: best.thread.topic, partner: best.partner,
                    status: best.status, otherCount: relevant.count - 1,
                    isPaused: best.thread.isPaused(allPaused: allPaused), messageCount: best.thread.departmentMessageCount,
                    messageLimit: best.thread.messageLimit, hasMessages: best.lastMessageAt != nil)
    }

    private static func status(
        for department: DepartmentID, partner: DepartmentParticipant, messages: [DepartmentMessage],
        entries: [DepartmentConversationEntry], turn: DepartmentActiveTurn?, isPaused: Bool
    ) -> Status {
        let sender = DepartmentSender.department(department)
        if messages.contains(where: { $0.sender == sender && $0.needsUserDecision }) { return .needsDecision }
        if isPaused { return .paused }
        if let turn, let message = messages.first(where: { $0.id == turn.address.messageID }) {
            if let waitingFor = turn.waitingFor { return waitingFor == .authorization ? .needsAuthorization : .needsAnswer }
            if message.sender == .department(partner.id) { return .replying }
            if message.sender == .user { return .processing }
        }

        let lastOutbound = messages.last { $0.sender == sender }
        let delivery = lastOutbound?.deliveryState(for: partner.id)
        if delivery == .unconfirmed { return .deliveryUnconfirmed }
        if messages.contains(where: { $0.deliveryState(for: department)?.isPendingDelivery == true }) { return .incoming }
        if delivery?.isPendingDelivery == true { return .awaitingAvailability }
        if let lastOutbound, delivery == .delivered {
            return replyStatus(after: lastOutbound.id, from: partner, in: entries)
        }
        return .stopped
    }

    private static func replyStatus(
        after outbound: DepartmentMessageID, from partner: DepartmentParticipant, in entries: [DepartmentConversationEntry]
    ) -> Status {
        let subsequent = entries.drop(while: { $0.message?.id != outbound }).dropFirst()
        if subsequent.contains(where: { $0.message?.sender == .department(partner.id) }) { return .stopped }

        // 舊紀錄只有停下當時的名稱。印證不了對象時，沿用等待回覆的狀態。
        let noticeBody = DepartmentSystemNotice.stoppedWithoutMessageBody(for: partner.name)
        let stoppedWithoutReply = subsequent.contains {
            guard case .system(let notice) = $0 else { return false }
            return (notice.kind == .stoppedWithoutMessage || notice.kind == nil) && notice.body == noticeBody
        }
        let receivedAnotherMessage = subsequent.contains { $0.message?.deliveryState(for: partner.id) == .delivered }
        return stoppedWithoutReply && !receivedAnotherMessage ? .partnerStopped : .awaitingReply
    }
}

private extension DepartmentDeliveryState {
    var isPendingDelivery: Bool {
        self == .waiting || self == .held || self == .sending
    }
}
