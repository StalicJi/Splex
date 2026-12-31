import Foundation

struct BotChatTimeline {
    enum ID: Hashable {
        case message(BotMessageID)
        case heading(BotWorkID, BotMessageID?)
        case creating(BotWorkID)
        case ending(BotWorkID)
        case decision(BotWorkID)
    }

    struct Work: Equatable {
        let id: BotWorkID
        let title: String
        let state: BotWork.State
        let merged: Bool

        init(_ work: BotWork) {
            id = work.id
            title = work.brief.title
            state = work.state
            merged = work.removalReason == .merged
        }

        var status: String { merged ? "已合併" : state.label }
    }

    struct Heading: Equatable {
        let work: Work?
        let continued: Bool
        let base: BotWork.Base?
        let dispatch: String?
    }

    enum Content: Equatable {
        case turn(BotMessage, BotGroupMemberPresentation?)
        case notice(text: String, original: String? = nil)
        case heading(Heading)
        case decision(Work, String)
    }

    struct Row: Equatable {
        let id: ID
        var thread: BotWorkID? = nil
        let content: Content
    }

    static func rows(messages: [BotMessage], works: [BotWork], members: [BotGroupMemberPresentation]) -> [Row] {
        let jobs = Dictionary(works.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let people = Dictionary(members.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let threads = messages.map { $0.sender.kind == .system ? $0.workID : nil }
        var lastDispatch: [BotWorkID: Int] = [:]
        var lastMessage: [BotWorkID: Int] = [:]
        var lastInThread: [BotWorkID: Int] = [:]
        for (index, message) in messages.enumerated() {
            if let id = message.workID { lastMessage[id] = index }
            guard let id = threads[index] else { continue }
            lastInThread[id] = index
            if message.workNoticeKind == .dispatch, jobs[id]?.base != nil { lastDispatch[id] = index }
        }

        var rows: [Row] = []
        var seen: Set<BotWorkID> = []
        var index = 0
        while index < messages.count {
            guard let id = threads[index] else {
                rows.append(messageRow(messages[index], member: people[messages[index].botID], thread: nil))
                index += 1
                continue
            }
            let start = index
            repeat { index += 1 } while index < threads.count && threads[index] == id
            let range = start..<index
            let work = jobs[id]
            let dispatch = lastDispatch[id].flatMap { range.contains($0) ? $0 : nil }
            rows.append(Row(id: .heading(id, messages[start].id), thread: id,
                            content: .heading(Heading(work: work.map(Work.init), continued: !seen.insert(id).inserted,
                                                      base: dispatch == nil ? nil : work?.base,
                                                      dispatch: dispatch.map { messages[$0].content }))))
            for offset in range where offset != dispatch {
                let message = messages[offset]
                rows.append(messageRow(message, member: people[message.botID], thread: id))
            }
            if let work, work.state == .finished, lastInThread[id] == range.last {
                rows.append(Row(id: .ending(id), thread: id, content: .notice(text: ending(for: work))))
            }
        }

        for work in works where work.state.isActive && lastMessage[work.id] == nil {
            rows.append(Row(id: .heading(work.id, nil), thread: work.id,
                            content: .heading(Heading(work: Work(work), continued: false, base: nil, dispatch: nil))))
            rows.append(Row(id: .creating(work.id), thread: work.id, content: .notice(text: "建立任務中")))
        }

        let decisions = works.filter { $0.section == .needsDecision }.sorted {
            func order(_ work: BotWork) -> (Date, Int, String) {
                let index = lastMessage[work.id]
                return (index.map { messages[$0].time } ?? work.createdAt, index ?? -1, work.id.rawValue.uuidString)
            }
            return order($0) < order($1)
        }
        for work in decisions {
            let reason = work.reason.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            let text = work.state == .awaitingDecision ? "審查已通過，看過差異後由你決定是否合併。" : reason ?? "需要你"
            rows.append(Row(id: .decision(work.id), content: .decision(Work(work), text)))
        }
        return rows
    }

    private static func ending(for work: BotWork) -> String {
        if let reason = work.reason { return reason }
        switch work.removalReason {
        case .merged: return "任務已合併。"
        case .discarded: return "任務已丟棄。"
        case .forgotten: return "已移除任務紀錄。"
        case nil: return "工作已結束。"
        }
    }

    private static func messageRow(_ message: BotMessage, member: BotGroupMemberPresentation?, thread: BotWorkID?) -> Row {
        let content: Content
        if message.workNoticeKind == .approved {
            content = .notice(text: "審查已通過", original: message.content)
        } else if message.workNoticeKind != nil || (message.sender.kind == .system
            && (thread == nil || !["開發", "審查"].contains(message.content))) {
            content = .notice(text: message.content)
        } else {
            content = .turn(message, member)
        }
        return Row(id: .message(message.id), thread: thread, content: content)
    }
}

struct BotGroupMemberPresentation: Equatable {
    let id: BotID
    let name: String
    let roleName: String
    let avatar: BotAvatarStyle
    let agent: TaskAgent

    init(bot: Bot, roleName: String) {
        self.init(id: bot.id, name: bot.name, roleName: roleName, avatar: bot.avatar, agent: bot.agent)
    }

    init(id: BotID, name: String, roleName: String, avatar: BotAvatarStyle, agent: TaskAgent) {
        self.id = id
        self.name = name
        self.roleName = roleName
        self.avatar = avatar
        self.agent = agent
    }
}
