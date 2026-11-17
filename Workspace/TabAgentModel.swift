import Foundation

enum TabAgentIDTag {}
typealias TabAgentID = TypedID<TabAgentIDTag>

/// 由 `splex tab new` 在背景開出的 Tab agent：記著它的窗格、名稱與來源，不存描述。
struct TabAgentModel: Codable, Equatable, Identifiable, Sendable {
    let id: TabAgentID
    let paneID: PaneID
    let name: String
    let agentType: TaskAgent
    /// 已經過 `WorkspaceManager.canonicalPath` 的路徑。
    let workingDirectory: String
    let origin: TaskOrigin
    let createdAt: Date
}

extension TabAgentModel {
    private enum CodingKeys: String, CodingKey {
        case id, paneID, name, agentType, workingDirectory, origin, createdAt
    }

    /// `agentType` 不認得時直接 throw：由 `LossyArray` 整筆丟棄，不能猜成別的 agent 去啟動。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(TabAgentID.self, forKey: .id)
        paneID = try container.decode(PaneID.self, forKey: .paneID)
        name = try container.decode(String.self, forKey: .name)
        let agentName = try container.decode(String.self, forKey: .agentType)
        guard let agent = TaskAgent(rawValue: agentName) else {
            throw DecodingError.dataCorruptedError(
                forKey: .agentType, in: container, debugDescription: "不認得的 agentType：\(agentName)")
        }
        agentType = agent
        workingDirectory = try container.decode(String.self, forKey: .workingDirectory)
        origin = try container.decode(TaskOrigin.self, forKey: .origin)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(paneID, forKey: .paneID)
        try container.encode(name, forKey: .name)
        try container.encode(agentType.rawValue, forKey: .agentType)
        try container.encode(workingDirectory, forKey: .workingDirectory)
        try container.encode(origin, forKey: .origin)
        try container.encode(createdAt, forKey: .createdAt)
    }
}
