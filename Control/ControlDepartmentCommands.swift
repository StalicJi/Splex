import Foundation
import OSLog

@MainActor
struct ControlDepartmentCommands {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "dev.splex.Splex", category: "Control")

    let workspaces: WorkspaceManager
    let status: (Department) -> AgentPaneStatus

    func list(requester: TaskOrigin) -> ControlResponse {
        let departments = workspaces.departments?.departments ?? []
        return .departmentList(ControlDepartmentList(departments: departments.map { department in
            let state = switch status(department) {
            case .none: "exited"
            case .unknown: "unknown"
            case .idle: "idle"
            case .busy: "running"
            case .waiting: "waiting"
            }
            return ControlDepartmentSummary(
                name: department.name, duty: department.duty, agentType: department.agentType.rawValue, status: state,
                isSelf: department.workspaceID == requester.workspaceID && department.paneID == requester.paneID)
        }))
    }

    func send(_ arguments: DepartmentSendArguments, by requester: TaskOrigin) -> ControlResponse {
        guard let center = workspaces.departments,
              let sender = workspaces.department(at: requester.paneID, in: requester.workspaceID) else {
            return .failure(.forbidden, "這個終端機不是部門")
        }
        guard (arguments.topic == nil) != (arguments.thread == nil) else {
            return .failure(.badRequest, "請從 --topic、--thread 選一個。")
        }
        let to = arguments.to.trimmingCharacters(in: .whitespacesAndNewlines)
        let recipient: DepartmentRecipient
        if to.caseInsensitiveCompare("user") == .orderedSame {
            guard arguments.thread != nil else { return .failure(.badRequest, "--to user 要搭配 --thread。") }
            recipient = .user
        } else {
            guard let department = center.departments.first(where: { $0.name.caseInsensitiveCompare(to) == .orderedSame }) else {
                return .failure(.notFound, "找不到收件部門。")
            }
            guard department.id != sender.id else { return .failure(.invalidDraft, "部門不能傳訊息給自己。") }
            recipient = .department(department.id)
        }
        let kind: DepartmentMessageKind = switch arguments.kind ?? (arguments.topic == nil ? .reply : .handoff) {
        case .ask: .question
        case .reply: .reply
        case .handoff: .assignment
        }
        do {
            let id: DepartmentConversationID
            let message: DepartmentMessage
            if let topic = arguments.topic, case .department(let recipientID) = recipient {
                (id, message) = try center.startWithMessage(
                    topic: topic, from: sender.id, to: recipientID, kind: kind, body: arguments.message)
            } else if let thread = arguments.thread, let uuid = UUID(uuidString: thread) {
                id = DepartmentConversationID(uuid)
                message = try center.relayMessage(in: id, from: sender.id, to: recipient, kind: kind, body: arguments.message)
            } else {
                return .failure(.badRequest, "對話 ID 必須是完整的 UUID。")
            }
            let count = center.conversations.first(where: { $0.id == id })?.departmentMessageCount ?? 0
            return .departmentSent(ControlDepartmentSent(thread: id.description, count: count, held: message.isHeld))
        } catch DepartmentError.senderNotInConversation {
            return .failure(.forbidden, "寄件部門未參與這段對話。")
        } catch DepartmentError.conversationNotFound {
            return .failure(.notFound, "找不到對話。")
        } catch let error as DepartmentError {
            return .failure(.invalidDraft, error.localizedDescription)
        } catch {
            return .failure(.internal, "無法保存部門訊息。")
        }
    }

    func log(_ thread: String, for requester: TaskOrigin) -> ControlResponse {
        guard let center = workspaces.departments,
              let department = workspaces.department(at: requester.paneID, in: requester.workspaceID) else {
            return .failure(.forbidden, "這個終端機不是部門")
        }
        guard let uuid = UUID(uuidString: thread) else { return .failure(.badRequest, "對話 ID 必須是完整的 UUID。") }
        guard let conversation = center.conversations.first(where: { $0.id.rawValue == uuid }) else {
            return .failure(.notFound, "找不到對話。")
        }
        guard conversation.includes(department.id) else { return .failure(.forbidden, "這個部門未參與這段對話。") }
        let entries = conversation.entries.map { entry -> ControlDepartmentLog.Entry in
            switch entry {
            case .system(let notice):
                return .init(sender: "Splex", kind: "system", status: "", message: notice.body,
                             createdAt: notice.createdAt.formatted(.iso8601))
            case .message(let message):
                let name = conversation.senderName(message.sender)
                let kind = switch message.kind {
                case .assignment: "handoff"
                case .question: "ask"
                case .reply: "reply"
                case .interjection: "interjection"
                }
                let state = switch message.destination {
                case .user(_, let held): held ? "held" : "user"
                case .departments(let deliveries):
                    deliveries.sorted { $0.key.description < $1.key.description }.map { $0.value.rawValue }.joined(separator: ",")
                }
                return .init(sender: name, kind: kind, status: state, message: message.body,
                             createdAt: message.createdAt.formatted(.iso8601))
            }
        }
        return .departmentLog(ControlDepartmentLog(thread: conversation.id.description, topic: conversation.topic, entries: entries))
    }

    static func auditSend(_ arguments: DepartmentSendArguments, requester: SessionID?, response: ControlResponse) {
        let outcome: String
        if case .failure(let code, _) = response { outcome = code.rawValue } else { outcome = "accepted" }
        logger.notice("""
            dept.send requester=\(requester?.description ?? "-", privacy: .public) outcome=\(outcome, privacy: .public) \
            to=\(arguments.to, privacy: .private) topic=\(arguments.topic ?? "-", privacy: .private) \
            message=\(arguments.message, privacy: .private)
            """)
    }
}
