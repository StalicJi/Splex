import Foundation

enum BotPermission: Sendable {
    case readOnly, workspaceWrite
}

struct BotTurnSchema: Sendable {
    let json: String
    let accepts: @Sendable (Data) -> Bool

    init<Reply: Decodable>(json: String, reply: Reply.Type) {
        self.json = json
        accepts = { (try? JSONDecoder().decode(Reply.self, from: $0)) != nil }
    }

    static let botReply = Self(
        json: #"{"type":"object","properties":{"reply":{"type":"string"},"remember":{"type":"string"}},"required":["reply","remember"],"additionalProperties":false}"#,
        reply: BotReply.self)
}

struct BotReply: Codable, Equatable, Sendable {
    let reply: String
    let remember: String
}

struct BotTurnRequest: Sendable {
    static let defaultTimeout: Duration = .seconds(600)

    let agent: TaskAgent
    var permission: BotPermission = .readOnly
    let directory: URL
    let prompt: String
    var schema: BotTurnSchema = .botReply
    var timeout: Duration = Self.defaultTimeout
}

enum BotTurnResult: Equatable, Sendable {
    case completed(Data)
    case failed(String)
    case stopped
}

/// 每個實例只執行一輪。即使結果已由逾時決定，run 也要等程序及輸出收尾才回傳。
protocol BotTurnRunning: Sendable {
    func run(_ request: BotTurnRequest, onTimeout: @escaping @Sendable () -> Void) async -> BotTurnResult
    func stop(force: Bool)

    /// 立即送出強制停止，讓 App 能先通知所有回合，再共用收尾期限。
    func requestForceStop() -> DispatchGroup?
}

extension BotTurnRunning {
    func requestForceStop() -> DispatchGroup? {
        stop(force: true)
        return nil
    }
}
