import Foundation

/// 以 UUID 為基礎、帶型別標記的穩定識別碼。
///
/// 不同種類的 ID（Workspace、Tab、Pane、Session、Project）彼此不能混用，編譯期就能擋下錯誤。
/// 實作 `CodingKeyRepresentable`，讓以 ID 為 key 的 Dictionary 序列化成 JSON 物件，而非交錯陣列。
struct TypedID<Tag>: Hashable, Sendable, Codable, CodingKeyRepresentable, CustomStringConvertible {
    let rawValue: UUID

    init(_ rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }

    init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(UUID.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var codingKey: CodingKey { UUIDCodingKey(stringValue: rawValue.uuidString) }

    init?<Key: CodingKey>(codingKey: Key) {
        guard let uuid = UUID(uuidString: codingKey.stringValue) else { return nil }
        rawValue = uuid
    }

    var description: String { rawValue.uuidString }
}

private struct UUIDCodingKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

enum ProjectIDTag {}
enum WorkspaceIDTag {}
enum TabIDTag {}
enum PaneIDTag {}
enum SessionIDTag {}
enum SSHConnectionIDTag {}

typealias ProjectID = TypedID<ProjectIDTag>
typealias WorkspaceID = TypedID<WorkspaceIDTag>
typealias TabID = TypedID<TabIDTag>
typealias PaneID = TypedID<PaneIDTag>
typealias SessionID = TypedID<SessionIDTag>
typealias SSHConnectionID = TypedID<SSHConnectionIDTag>

enum BotIDTag {}
enum BotConversationIDTag {}
enum BotMessageIDTag {}

typealias BotID = TypedID<BotIDTag>
typealias BotConversationID = TypedID<BotConversationIDTag>
typealias BotMessageID = TypedID<BotMessageIDTag>

enum BotGroupIDTag {}
enum BotWorkIDTag {}

typealias BotGroupID = TypedID<BotGroupIDTag>
typealias BotWorkID = TypedID<BotWorkIDTag>

enum BotDiscussionIDTag {}
typealias BotDiscussionID = TypedID<BotDiscussionIDTag>
