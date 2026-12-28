import Foundation

struct BotDocument: VersionedDocument {
    static let currentSchemaVersion = 1
    var schemaVersion = currentSchemaVersion
    var bots: [Bot] = []
    var conversations: [BotConversationID: [BotMessage]] = [:]
    private(set) var discardedRows = 0
}

typealias BotRepository = VersionedJSONFile<BotDocument>

extension BotDocument {
    private enum CodingKeys: String, CodingKey { case schemaVersion, bots, conversations }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        let botRows = try values.decode([BotStoredRow<Bot>].self, forKey: .bots)
        let messageRows = try values.decode([BotConversationID: [BotStoredRow<BotMessage>]].self, forKey: .conversations)
        bots = botRows.compactMap(\.value)
        var discarded = botRows.count - bots.count
        conversations = messageRows.mapValues { rows in
            let messages = rows.compactMap(\.value)
            discarded += rows.count - messages.count
            return messages
        }
        discardedRows = discarded
    }
}

private struct BotStoredRow<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

extension VersionedJSONFile where Document == BotDocument {
    func backUpPartialRecovery() throws -> URL {
        let backup = fileURL.deletingPathExtension().appendingPathExtension("partial-\(UUID()).json")
        try FileManager.default.copyItem(at: fileURL, to: backup)
        return backup
    }
}
