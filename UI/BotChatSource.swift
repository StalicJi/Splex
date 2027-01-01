import Foundation

@MainActor
enum BotChatSource {
    case standard(BotSelection, BotCenter, BotWorkCoordinator?)
    case discussion(BotDiscussionID, BotDiscussionCoordinator)

    enum MessageAction: Equatable {
        case stop, retry, continueDiscussion, saveAgain
        var title: String {
            switch self {
            case .stop: "停止"
            case .retry: "再試一次"
            case .continueDiscussion: BotAction.continueDiscussion.groupTitle
            case .saveAgain: "再存一次"
            }
        }

        func discussionAction(for id: BotMessageID) -> BotDiscussionCoordinator.Action {
            switch self {
            case .stop: .stop
            case .retry: .retry(id)
            case .continueDiscussion: .continueDiscussion
            case .saveAgain: .saveAgain
            }
        }
    }

    struct Button: Equatable {
        let action: MessageAction
        var reason: String?
    }

    var messages: [BotMessage] {
        switch self {
        case .standard(let selection, let center, _): center.messages(in: selection.conversation)
        case .discussion(let id, let discussion): discussion.messages(id)
        }
    }

    var startedAt: Date? {
        switch self {
        case .standard(let selection, let center, _): center.status(in: selection.conversation).startedAt
        case .discussion(let id, let discussion): discussion.startedAt(id)
        }
    }

    var persistenceError: String? {
        switch self {
        case .standard(_, let center, _): center.persistenceError
        case .discussion(let id, let discussion): discussion.persistenceError(id)
        }
    }

    var discussionStatus: String? {
        if case .discussion(let id, let discussion) = self { discussion.statusText(id) } else { nil }
    }

    var projectID: ProjectID? {
        switch self {
        case .standard(.bot(let id), let center, _): center.bots.first { $0.id == id }?.projectID
        case .standard(.group(let id), let center, _): center.groups.first { $0.id == id }?.projectID
        default: nil
        }
    }

    var directParticipants: [Bot] {
        if case .standard(.bot, let center, _) = self { center.bots } else { [] }
    }

    var jobs: [BotWork] {
        if case .standard(.group(let id), let center, _) = self { center.works.filter { $0.groupID == id } } else { [] }
    }

    func workActions(_ id: BotWorkID) -> Set<BotWork.Action> {
        if case .standard(_, _, let work) = self { work?.actions(for: id) ?? [] } else { [] }
    }

    func sendPreview(_ content: String, preferred: BotID?) -> (name: String?, reason: String?) {
        switch self {
        case .standard(let selection, let center, let work):
            let queued = center.status(in: selection.conversation).hasQueuedMessage
            let name = if case .group(let id) = selection { work?.recipient(of: content, in: id, preferred: preferred)?.name }
                else { nil as String? }
            return (name, queued ? BotActionError.queueFull.localizedDescription : nil)
        case .discussion(let id, let discussion):
            do { return (try discussion.recipient(content, in: id, preferred: preferred).name, nil) }
            catch { return (nil, error.localizedDescription) }
        }
    }

    func send(_ content: String, preferred: BotID?, issues: [String]?) throws {
        switch self {
        case .standard(.bot(let id), let center, _): try center.send(content, to: id, issueURLs: issues)
        case .standard(.group(let id), _, let work): try work?.send(content, in: id, preferred: preferred, issueURLs: issues)
        case .discussion(let id, let discussion): try discussion.send(content, in: id, preferred: preferred)
        default: break
        }
    }

    func buttons(for turn: BotMessage) -> [Button] {
        switch self {
        case .standard:
            if turn.state == .working { return [.init(action: .stop)] }
            if turn.state.offersRetry && turn.workID == nil { return [.init(action: .retry)] }
            return []
        case .discussion(let id, let discussion):
            guard discussion.group(id)?.messages.last?.message.id == turn.id else { return [] }
            let state = discussion.state(id)
            let action: MessageAction
            if state == .unsaved { action = .saveAgain }
            else if turn.state == .working { action = .stop }
            else if state == .exhausted || state == .pending { action = .continueDiscussion }
            else if turn.state.offersRetry { action = .retry }
            else { return [] }
            return [.init(action: action, reason: discussion.restriction(action.discussionAction(for: turn.id), in: id))]
        }
    }

    func perform(_ action: MessageAction, on turn: BotMessage) throws {
        switch self {
        case .standard(let selection, let center, let work):
            switch action {
            case .stop:
                if let id = turn.workID { work?.stop(id) }
                else { center.stop(selection.conversation) }
            case .retry:
                if case .group(let id) = selection { try work?.retry(turn.id, in: id) }
                else { try center.retry(turn.id, in: selection.conversation) }
            case .saveAgain, .continueDiscussion: break
            }
        case .discussion(let id, let discussion):
            try discussion.perform(action.discussionAction(for: turn.id), in: id)
        }
    }
}
