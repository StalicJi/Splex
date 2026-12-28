import Foundation

struct DepartmentActiveTurn: Equatable {
    let address: DepartmentDeliveryAddress
    var waitsForUser = false
}

struct DepartmentActivity: Equatable {
    enum Status: Int {
        case needsDecision, paused, needsAuthorization, replying, processing
        case incoming, awaitingAvailability, awaitingReply, stopped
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
        var best: (thread: DepartmentConversation, status: Status, lastMessageAt: Date?)?
        for thread in relevant {
            guard let partner = thread.participants.first(where: { $0.id != department }) else { continue }
            let messages = thread.messages
            let status = status(
                for: department, partner: partner.id, messages: messages,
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
            best = (thread, status, lastMessageAt)
        }
        guard let best, let participant = best.thread.participants.first(where: { $0.id != department }) else {
            return nil
        }
        let partner = departments.first { $0.id == participant.id }.map(DepartmentParticipant.init) ?? participant
        return Self(conversationID: best.thread.id, topic: best.thread.topic, partner: partner,
                    status: best.status, otherCount: relevant.count - 1,
                    isPaused: best.thread.isPaused(allPaused: allPaused), messageCount: best.thread.departmentMessageCount,
                    messageLimit: best.thread.messageLimit, hasMessages: best.lastMessageAt != nil)
    }

    private static func status(
        for department: DepartmentID, partner: DepartmentID, messages: [DepartmentMessage],
        turn: DepartmentActiveTurn?, isPaused: Bool
    ) -> Status {
        let sender = DepartmentSender.department(department)
        if messages.contains(where: { $0.sender == sender && $0.needsUserDecision }) { return .needsDecision }
        if isPaused { return .paused }
        if let turn, let message = messages.first(where: { $0.id == turn.address.messageID }) {
            if turn.waitsForUser { return .needsAuthorization }
            if message.sender == .department(partner) { return .replying }
            if message.sender == .user { return .processing }
        }
        if messages.contains(where: {
            $0.deliveryState(for: department).map { $0 != .delivered } ?? false
        }) { return .incoming }
        if let lastSent = messages.lastIndex(where: { $0.sender == sender }),
           let delivery = messages[lastSent].deliveryState(for: partner) {
            if delivery != .delivered { return .awaitingAvailability }
            if !messages.suffix(from: lastSent + 1).contains(where: { $0.sender == .department(partner) }) {
                return .awaitingReply
            }
        }
        return .stopped
    }
}
