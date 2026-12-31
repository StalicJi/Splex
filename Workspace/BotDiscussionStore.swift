import Foundation

struct BotDiscussion: Codable, Equatable, Sendable, Identifiable {
    struct Member: Codable, Equatable, Sendable {
        let botID: BotID
        let name: String
        let agent: TaskAgent
        let projectID: ProjectID
        let projectRoot: String
    }

    struct Round: Codable, Equatable, Sendable {
        struct Pending: Codable, Equatable, Sendable {
            let fromID: BotID
            let fromName: String
            let toID: BotID
            let content: String
        }

        let id: UUID
        var used: Int
        var limit: Int
        var pending: Pending?
    }

    struct Turn: Codable, Equatable, Sendable {
        let roundID: UUID
        var message: BotMessage
    }

    let id: BotDiscussionID
    let name: String
    let hostID: BotID
    var collapsed = false
    let members: [Member]
    var round: Round?
    var messages: [Turn] = []
}

struct BotDiscussionDocument: VersionedDocument {
    static let currentSchemaVersion = 1
    var schemaVersion = currentSchemaVersion
    var discussions: [BotDiscussion] = []

    static func migrate(_ data: Data, from version: Int) throws -> Data {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let groups = try decoder.decode(Self.self, from: data).discussions
        guard Set(groups.map(\.id)).count == groups.count, groups.allSatisfy({ group in
            group.members.contains { $0.botID == group.hostID }
        }) else { throw BotActionError.forbidden("討論小組的識別碼或主持人無效。") }
        return data
    }
}

struct BotDiscussionStore {
    private struct Version: Decodable { let schemaVersion: Int }
    static let newerVersion = "討論小組的資料由較新的 Splex 建立，請更新"

    let file: VersionedJSONFile<BotDiscussionDocument>

    init(fileURL: URL) { file = VersionedJSONFile(fileURL: fileURL) }

    var isNewerVersion: Bool {
        guard let data = try? Data(contentsOf: file.fileURL),
              let version = try? JSONDecoder().decode(Version.self, from: data) else { return false }
        return version.schemaVersion > BotDiscussionDocument.currentSchemaVersion
    }

    func load() -> (document: BotDiscussionDocument, notice: String?, blocked: Bool) {
        if isNewerVersion { return (.init(), Self.newerVersion, true) }
        switch file.load() {
        case .empty: return (.init(), nil, false)
        case .loaded(let document): return (document, nil, false)
        case .recovered(let reason, let backup):
            let detail = backup.map { "備份為 \($0.lastPathComponent)。" } ?? "無法備份原檔，已停止存檔。"
            return (.init(), "無法讀取 bot-discussions.json。\(detail)\n\(reason)", backup == nil)
        }
    }

    func save(_ document: BotDiscussionDocument) throws {
        guard !isNewerVersion else { throw BotActionError.forbidden(Self.newerVersion) }
        try file.save(document)
    }
}
