import Foundation

struct BotDiscussionReply: Decodable {
    struct Handoff: Decodable {
        let to: String
        let message: String

        func handoff(from id: BotID, name: String, targets: [String: BotID]) throws -> BotDiscussion.Round.Pending {
            guard to != name else { throw BotActionError.forbidden("不能交接給自己。") }
            guard let target = targets[to] else { throw BotActionError.forbidden("收件者不在本輪可交接名單中。") }
            guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw BotActionError.forbidden("交接內容是空白的。")
            }
            guard message.count <= BotPrompt.messageLimit else { throw BotActionError.longMessage }
            return .init(fromID: id, fromName: name, toID: target, content: message)
        }
    }

    private enum CodingKeys: String, CodingKey { case reply, remember, next }
    let reply: String
    let remember: String
    let next: Handoff?

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        reply = try fields.decode(String.self, forKey: .reply)
        remember = try fields.decode(String.self, forKey: .remember)
        next = try fields.decode(Handoff?.self, forKey: .next)
    }

    static let schema = BotTurnSchema(
        json: #"""
        {"type":"object","properties":{"reply":{"type":"string"},"remember":{"type":"string"},
        "next":{"anyOf":[{"type":"null"},{"type":"object","properties":{"to":{"type":"string"},
        "message":{"type":"string"}},"required":["to","message"],"additionalProperties":false}]}},
        "required":["reply","remember","next"],"additionalProperties":false}
        """#,
        reply: Self.self
    )
}

extension BotDiscussion.Round.Pending {
    var sender: BotSender { .init(id: fromID.description, name: fromName, kind: .bot) }
}

extension BotMessage {
    mutating func recordHandoffProblem(_ error: any Error) {
        note = [note, "未交接：\(error.localizedDescription)"].compactMap { $0 }.joined(separator: "\n")
    }
}
