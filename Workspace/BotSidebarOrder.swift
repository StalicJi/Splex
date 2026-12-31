import Foundation

enum BotSelection: Hashable {
    case bot(BotID)
    case group(BotGroupID)
    case discussion(BotDiscussionID)

    var isDiscussion: Bool { if case .discussion = self { true } else { false } }

    var uuid: UUID {
        switch self {
        case .bot(let id): id.rawValue
        case .group(let id): id.rawValue
        case .discussion(let id): id.rawValue
        }
    }

    var conversation: BotConversationID { BotConversationID(uuid) }
}

extension BotDocument {
    var sidebarSelections: [BotSelection] {
        var known = Set<BotGroupID>()
        let uniqueGroups = groups.filter { known.insert($0.id).inserted }
        let members = Set(uniqueGroups.flatMap { [$0.leadID, $0.developerID] })
        let defaults = uniqueGroups.map { BotSelection.group($0.id) }
            + bots.filter { !members.contains($0.id) }.map { BotSelection.bot($0.id) }
        let byID = Dictionary(defaults.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        var remaining = Set(byID.keys)
        return ((sidebarOrder ?? []) + defaults.map(\.uuid)).compactMap {
            remaining.remove($0) == nil ? nil : byID[$0]
        }
    }
}
