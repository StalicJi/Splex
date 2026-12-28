import Foundation

extension DepartmentConversation {
    func senderName(_ sender: DepartmentSender) -> String {
        switch sender {
        case .user: "使用者"
        case .department(let id): participants.first { $0.id == id }?.name ?? id.description
        }
    }

    func includes(_ id: DepartmentID) -> Bool {
        participants.contains { $0.id == id }
    }

    func isPaused(allPaused: Bool) -> Bool {
        if case .paused = state { return true }
        return allPaused
    }

    func requireOpen() throws {
        if state == .ended { throw DepartmentError.conversationEnded }
    }

    mutating func renameParticipant(_ id: DepartmentID, to name: String) {
        guard state != .ended, let index = participants.firstIndex(where: { $0.id == id }) else { return }
        participants[index].name = name
    }

    mutating func resume(keepingHeld: Bool, at timestamp: Date) {
        if departmentMessageCount >= messageLimit { messageLimit += 10 }
        var expiredOverrides = expiredUsageOverrides ?? [:]
        for (agent, reset) in usagePauseResets {
            if timestamp < reset.wrappedValue {
                usageOverrides[agent] = reset
                expiredOverrides.removeValue(forKey: agent)
            } else {
                expiredOverrides[agent] = reset
                usageOverrides.removeValue(forKey: agent)
            }
        }
        expiredUsageOverrides = expiredOverrides.isEmpty ? nil : expiredOverrides
        usagePauseResets.removeAll()
        state = .active
        if !keepingHeld { releaseHeldMessages() }
    }

    mutating func releaseHeldMessages() {
        updateMessages { $0.releaseHeld(deliveryState: .waiting) }
    }

    mutating func end() {
        state = .ended
        usagePauseResets.removeAll()
        updateMessages { message in
            message.releaseHeld(deliveryState: .unsent)
            message.replaceDeliveryStates([.waiting], with: .unsent)
        }
    }

    mutating func recoverAfterRestart() {
        updateMessages { $0.replaceDeliveryStates([.sending], with: .unconfirmed) }
        if state == .active, messages.contains(where: \.hasUnfinishedDelivery) {
            state = .paused(.reopenedApp)
        }
    }

    mutating func appendMessage(
        from sender: DepartmentSender, to recipient: DepartmentRecipient, kind: DepartmentMessageKind,
        body: String, at timestamp: Date, isAllPaused: Bool
    ) throws -> DepartmentMessage {
        try requireOpen()
        let held = isPaused(allPaused: isAllPaused)
        if case .department(let id) = sender {
            guard includes(id) else { throw DepartmentError.senderNotInConversation }
            if held, messages.contains(where: { $0.sender == sender && $0.isHeld }) {
                throw DepartmentError.alreadyHeldDuringPause
            }
        }
        let reachesLimit = sender != .user && departmentMessageCount + 1 == messageLimit
        let destination = try destination(for: recipient, from: sender, held: reachesLimit || (sender != .user && held))
        let message = DepartmentMessage(id: DepartmentMessageID(), sender: sender, kind: kind, body: body,
                                        createdAt: timestamp, destination: destination)
        if sender != .user { departmentMessageCount += 1 }
        if reachesLimit { state = .paused(.messageLimit) }
        if sender == .user, kind == .interjection, case .departments(let recipients) = destination {
            updateMessages { earlier in
                guard case .department(let id) = earlier.sender, recipients[id] != nil,
                      case .user(true, let wasHeld) = earlier.destination else { return }
                earlier.destination = .user(needsDecision: false, heldDuringPause: wasHeld)
            }
        }
        history.elements.append(.message(message))
        return message
    }

    private func destination(
        for recipient: DepartmentRecipient, from sender: DepartmentSender, held: Bool
    ) throws -> DepartmentMessageDestination {
        let initial: DepartmentDeliveryState = held ? .held : .waiting
        switch recipient {
        case .user:
            guard sender != .user else { throw DepartmentError.invalidRecipient }
            return .user(needsDecision: true, heldDuringPause: held)
        case .department(let id):
            guard includes(id), sender != .department(id) else { throw DepartmentError.invalidRecipient }
            return .departments([id: initial])
        case .bothDepartments:
            guard sender == .user else { throw DepartmentError.invalidRecipient }
            return .departments(Dictionary(uniqueKeysWithValues: participants.map { ($0.id, initial) }))
        }
    }

    func hasInFlightDelivery(for id: DepartmentID) -> Bool {
        entries.contains { $0.message?.deliveryState(for: id) == .sending }
    }

    func nextWaitingMessage(for id: DepartmentID) -> DepartmentMessage? {
        entries.lazy.compactMap(\.message)
            .filter { $0.deliveryState(for: id) == .waiting }
            .min { $0.hasDeliveryPriority(over: $1) }
    }

    @discardableResult
    mutating func changeMessage<Result>(
        _ id: DepartmentMessageID, _ edit: (inout DepartmentMessage) throws -> Result
    ) throws -> Result {
        guard let index = entries.firstIndex(where: { $0.message?.id == id }),
              var message = entries[index].message else { throw DepartmentError.messageNotFound }
        let result = try edit(&message)
        history.elements[index] = .message(message)
        return result
    }

    private mutating func updateMessages(_ edit: (inout DepartmentMessage) -> Void) {
        for index in history.elements.indices {
            guard var message = history.elements[index].message else { continue }
            edit(&message)
            history.elements[index] = .message(message)
        }
    }
}

extension DepartmentMessage {
    func hasDeliveryPriority(over other: DepartmentMessage) -> Bool {
        if sender == .user, other.sender != .user { return true }
        if sender != .user, other.sender == .user { return false }
        return createdAt < other.createdAt
    }

    var isHeld: Bool {
        switch destination {
        case .user(_, let held): held
        case .departments(let states): states.values.contains(.held)
        }
    }

    fileprivate var hasUnfinishedDelivery: Bool {
        guard case .departments(let states) = destination else { return false }
        return states.values.contains { $0 == .waiting || $0 == .held || $0 == .unconfirmed }
    }

    mutating func changeDelivery(
        for id: DepartmentID, from expected: DepartmentDeliveryState, to changed: DepartmentDeliveryState
    ) throws {
        guard case .departments(var states) = destination, states[id] == expected else {
            throw DepartmentError.invalidDeliveryState
        }
        states[id] = changed
        destination = .departments(states)
    }

    fileprivate mutating func releaseHeld(deliveryState: DepartmentDeliveryState) {
        switch destination {
        case .user(let needsDecision, true):
            destination = .user(needsDecision: needsDecision, heldDuringPause: false)
        case .user:
            break
        case .departments:
            replaceDeliveryStates([.held], with: deliveryState)
        }
    }

    fileprivate mutating func replaceDeliveryStates(_ states: Set<DepartmentDeliveryState>, with replacement: DepartmentDeliveryState) {
        guard case .departments(let deliveries) = destination else { return }
        destination = .departments(deliveries.mapValues { states.contains($0) ? replacement : $0 })
    }
}

extension DepartmentPauseReason {
    var notice: String {
        switch self {
        case .user: "使用者暫停了這段對話"
        case .messageLimit: "已達來回次數上限，對話暫停"
        case .usage: "5h 用量已達 80%，對話暫停"
        case .reopenedApp: "Splex 重新開啟，對話暫停"
        case .unconfirmedDelivery: "沒有確認收到，對話暫停"
        }
    }
}

extension DepartmentDocument {
    mutating func recordPauses(since previous: Self, at timestamp: Date) {
        let oldStates = Dictionary(previous.conversations.elements.map { ($0.id, $0.state) },
                                   uniquingKeysWith: { first, _ in first })
        for index in conversations.elements.indices {
            let conversation = conversations.elements[index]
            guard conversation.state != .ended else { continue }
            if isAllPaused && !previous.isAllPaused {
                conversations.elements[index].history.elements.append(.system(.init(
                    body: "使用者暫停了所有對話", createdAt: timestamp, kind: .allPaused)))
            }
            if case .paused(let reason) = conversation.state, conversation.state != oldStates[conversation.id] {
                conversations.elements[index].history.elements.append(.system(.init(
                    body: reason.notice, createdAt: timestamp, kind: reason == .user ? .manualPause : .automaticPause)))
            }
        }
    }
}

extension DepartmentSystemNotice {
    static func stoppedWithoutMessageBody(for departmentName: String) -> String {
        "\(departmentName) 停下來了，沒有傳訊息"
    }
}
