import Foundation

struct BotDocument: VersionedDocument {
    static let currentSchemaVersion = 1
    var schemaVersion = currentSchemaVersion
    var bots: [Bot] = []
    var conversations: [BotConversationID: [BotMessage]] = [:]
}

typealias BotRepository = VersionedJSONFile<BotDocument>

extension BotDocument {
    private enum CodingKeys: String, CodingKey { case schemaVersion, bots, conversations }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        bots = try values.decode([BotStoredRow<Bot>].self, forKey: .bots).compactMap(\.value)
        conversations = try values.decode([BotConversationID: [BotStoredRow<BotMessage>]].self, forKey: .conversations)
            .mapValues { $0.compactMap(\.value) }
    }
}

private struct BotStoredRow<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
