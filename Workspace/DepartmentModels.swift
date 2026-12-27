import Foundation

struct DepartmentDraft: Equatable, Sendable {
    var name: String
    var duty: String
    var workspaceID: WorkspaceID
    var agentType: TaskAgent
    var paneID: PaneID? = nil
    var openedBySplex = false
}

struct Department: Codable, Equatable, Identifiable, Sendable {
    static let markNumbers = 1...8

    let id: DepartmentID
    var name: String
    var duty: String
    let workspaceID: WorkspaceID
    let agentType: TaskAgent
    var paneID: PaneID?
    var openedBySplex: Bool
    @DepartmentTimestamp var createdAt: Date
    @DepartmentMarkNumber var markNumber: Int? = nil
}

extension TaskAgent: Codable {}

struct DepartmentParticipant: Codable, Equatable, Sendable {
    let id: DepartmentID
    var name: String
    @DepartmentMarkNumber var markNumber: Int? = nil

    init(_ department: Department) {
        id = department.id
        name = department.name
        markNumber = department.markNumber
    }
}

/// 舊存檔可以省略編號。編號格式損壞時，保留整筆部門或對話，讓載入流程補值。
@propertyWrapper
struct DepartmentMarkNumber: Codable, Equatable, Sendable {
    var wrappedValue: Int?

    init(wrappedValue: Int? = nil) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        wrappedValue = try? decoder.singleValueContainer().decode(Int.self)
    }

    func encode(to encoder: Encoder) throws {
        try wrappedValue.encode(to: encoder)
    }
}

private extension KeyedDecodingContainer {
    func decode(_ type: DepartmentMarkNumber.Type, forKey key: Key) throws -> DepartmentMarkNumber {
        try decodeIfPresent(type, forKey: key) ?? DepartmentMarkNumber()
    }
}

private extension KeyedEncodingContainer {
    mutating func encode(_ number: DepartmentMarkNumber, forKey key: Key) throws {
        try encodeIfPresent(number.wrappedValue, forKey: key)
    }
}

enum DepartmentConversationState: Codable, Equatable, Sendable {
    case active
    case paused(DepartmentPauseReason)
    case ended
}

enum DepartmentPauseReason: String, Codable, Equatable, Sendable {
    case user, messageLimit, usage, reopenedApp, unconfirmedDelivery
}

struct DepartmentConversation: Codable, Equatable, Identifiable, Sendable {
    let id: DepartmentConversationID
    let topic: String
    var participants: [DepartmentParticipant]
    var state: DepartmentConversationState = .active
    var departmentMessageCount = 0
    var messageLimit = 10
    @DepartmentTimestamp var createdAt: Date
    var history = LossyArray<DepartmentConversationEntry>()
    var usagePauseResets: [String: DepartmentTimestamp] = [:]
    var usageOverrides: [String: DepartmentTimestamp] = [:]
    var expiredUsageOverrides: [String: DepartmentTimestamp]? = nil

    var entries: [DepartmentConversationEntry] { history.elements }
    var messages: [DepartmentMessage] { entries.compactMap(\.message) }
}

enum DepartmentSender: Codable, Hashable, Sendable {
    case user
    case department(DepartmentID)
}

enum DepartmentRecipient: Equatable, Sendable {
    case user
    case department(DepartmentID)
    case bothDepartments
}

enum DepartmentMessageKind: String, Codable, Equatable, Sendable {
    case assignment, question, reply, interjection
}

enum DepartmentDeliveryState: String, Codable, Equatable, Sendable {
    case waiting, held, sending, delivered, unconfirmed, unsent
}

enum DepartmentMessageDestination: Codable, Equatable, Sendable {
    case user(needsDecision: Bool, heldDuringPause: Bool)
    case departments([DepartmentID: DepartmentDeliveryState])
}

struct DepartmentMessage: Codable, Equatable, Identifiable, Sendable {
    let id: DepartmentMessageID
    let sender: DepartmentSender
    let kind: DepartmentMessageKind
    let body: String
    @DepartmentTimestamp var createdAt: Date
    var destination: DepartmentMessageDestination

    var needsUserDecision: Bool {
        if case .user(true, _) = destination { return true }
        return false
    }

    func deliveryState(for id: DepartmentID) -> DepartmentDeliveryState? {
        guard case .departments(let states) = destination else { return nil }
        return states[id]
    }
}

struct DepartmentSystemNotice: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case manualPause, allPaused, automaticPause, stoppedWithoutMessage
    }

    let body: String
    @DepartmentTimestamp var createdAt: Date
    var kind: Kind? = nil
}

enum DepartmentConversationEntry: Codable, Equatable, Sendable {
    case message(DepartmentMessage)
    case system(DepartmentSystemNotice)

    var message: DepartmentMessage? {
        guard case .message(let message) = self else { return nil }
        return message
    }
}

struct DepartmentDeliveryAddress: Equatable, Hashable, Sendable {
    let conversationID: DepartmentConversationID
    let messageID: DepartmentMessageID
    let recipientID: DepartmentID
    var attemptID: UUID? = nil
}

struct DepartmentDelivery: Equatable, Sendable {
    let address: DepartmentDeliveryAddress
    let message: DepartmentMessage
}

enum DepartmentDeliveryOutcome: Sendable {
    case delivered, unconfirmed, deferred
}

enum DepartmentUnconfirmedResolution: Sendable {
    case retry, assumeDelivered
}

struct DepartmentUsage: Equatable, Sendable {
    let usedPercent: Double
    let resetsAt: Date?
}

enum DepartmentError: LocalizedError, Equatable {
    case invalidName, invalidDuty, invalidTopic, invalidMessageBody
    case duplicateName, reservedName, workspaceAlreadyHasDepartment, departmentLimitReached
    case departmentNotFound, conversationNotFound, messageNotFound, participantsMustDiffer
    case conversationAlreadyOpen(DepartmentConversationID), conversationEnded, conversationNotEnded
    case senderNotInConversation, invalidRecipient, alreadyHeldDuringPause
    case invalidDeliveryState, messageNotForUser

    var errorDescription: String? {
        switch self {
        case .invalidName: "部門名稱須為 1 至 20 個字元，且不能含控制字元。"
        case .invalidDuty: "職責須為 1 至 60 個字元，且不能含控制字元。"
        case .invalidTopic: "對話主題須為 1 至 60 個字元，且不能含換行或控制字元。"
        case .invalidMessageBody: "訊息須有內容，且不能超過 16 KiB。"
        case .duplicateName: "已經有同名的部門。"
        case .reservedName: "這個名稱保留給使用者。"
        case .workspaceAlreadyHasDepartment: "這個 Workspace 已有部門。"
        case .departmentLimitReached: "最多只能建立 8 個部門。"
        case .departmentNotFound: "找不到部門。"
        case .conversationNotFound: "找不到對話。"
        case .messageNotFound: "找不到訊息。"
        case .participantsMustDiffer: "對話需要兩個不同的部門。"
        case .conversationAlreadyOpen(let id): "這兩個部門已有一段未結束的對話（\(id)）。"
        case .conversationEnded: "這段對話已經結束。"
        case .conversationNotEnded: "這段對話尚未結束。"
        case .senderNotInConversation: "寄件部門未參與這段對話。"
        case .invalidRecipient: "收件人不符合這段對話的參與部門。"
        case .alreadyHeldDuringPause: "對話已暫停，這個部門已有一則保留中的訊息。"
        case .invalidDeliveryState: "這則訊息目前的送達狀態不適用這個操作。"
        case .messageNotForUser: "這則訊息的收件人不是使用者。"
        }
    }
}
