import Foundation

struct BotDocument: VersionedDocument {
    static let currentSchemaVersion = 1
    var schemaVersion = currentSchemaVersion
    var bots: [Bot] = []
    var conversations: [BotConversationID: [BotMessage]] = [:]
    var groups: [BotGroup] = []
    var works: [BotWork] = []
    var collapsedGroupIDs: [BotGroupID]?
    var sidebarOrder: [UUID]?
    private(set) var partialRows = 0
}

typealias BotRepository = VersionedJSONFile<BotDocument>

extension BotDocument {
    private enum CodingKeys: String, CodingKey {
        case schemaVersion, bots, conversations, groups, works, collapsedGroupIDs, sidebarOrder
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        let botRows = try values.decode([BotStoredRow<BotStoredBot>].self, forKey: .bots)
        let messageRows = try values.decode([String: BotStoredRow<[BotStoredRow<BotMessage>]>].self, forKey: .conversations)
        bots = botRows.compactMap { $0.value?.bot }
        partialRows = botRows.count - bots.count + botRows.count { $0.value?.partial == true }
        let groupRows = try values.decodeIfPresent([BotStoredRow<BotGroup>].self, forKey: .groups) ?? []
        let workRows = try values.decodeIfPresent([BotStoredRow<BotWork>].self, forKey: .works) ?? []
        groups = groupRows.compactMap(\.value)
        works = workRows.compactMap(\.value)
        let knownGroups = Set(groups.map(\.id))
        if let collapsed = try? values.decode([BotStoredRow<BotGroupID>].self, forKey: .collapsedGroupIDs) {
            let valid = collapsed.compactMap(\.value).filter { knownGroups.contains($0) }
            collapsedGroupIDs = valid.isEmpty ? nil : valid
        }
        if let order = try? values.decode([BotStoredRow<UUID>].self, forKey: .sidebarOrder) {
            sidebarOrder = order.compactMap(\.value)
            sidebarOrder = sidebarSelections.map(\.uuid)
        }
        partialRows += groupRows.count - groups.count + workRows.count - works.count
        for (key, bucket) in messageRows {
            guard let uuid = UUID(uuidString: key), let rows = bucket.value else {
                partialRows += 1
                continue
            }
            let messages = rows.compactMap(\.value)
            conversations[BotConversationID(uuid)] = messages
            partialRows += rows.count - messages.count
        }
    }
}

private struct BotStoredBot: Decodable {
    let bot: Bot
    let partial: Bool

    init(from decoder: Decoder) throws { (bot, partial) = try Bot.recover(from: decoder) }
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
