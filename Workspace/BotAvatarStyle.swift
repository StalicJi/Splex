import Foundation

enum BotAvatarStyle: String, Codable, CaseIterable, Sendable {
    case square, visor, antennae, headphones, cyclops, rover, screen, tiltedAntenna
    case review, development, document, testing

    // 舊 Bot 的 UUID 對應到這八個固定位置。新增圖樣時保留這份順序。
    private static let legacyRobots: [Self] = [
        .square, .visor, .antennae, .headphones, .cyclops, .rover, .screen, .tiltedAntenna,
    ]
    static let robots = legacyRobots
    static let roles: [Self] = [.review, .development, .document, .testing]

    static func legacyAvatar(for id: BotID) -> Self {
        let uuid = id.rawValue.uuid
        let sum = withUnsafeBytes(of: uuid) { $0.reduce(0) { $0 + Int($1) } }
        return legacyRobots[sum % legacyRobots.count]
    }

    var nextRobot: Self {
        guard let index = Self.robots.firstIndex(of: self) else { return Self.robots[0] }
        return Self.robots[(index + 1) % Self.robots.count]
    }

    var spokenName: String {
        switch self {
        case .square: "方頭機器人"
        case .visor: "面罩機器人"
        case .antennae: "雙天線機器人"
        case .headphones: "耳機機器人"
        case .cyclops: "獨眼機器人"
        case .rover: "小車機器人"
        case .screen: "螢幕機器人"
        case .tiltedAntenna: "歪天線機器人"
        case .review: "審查圖示"
        case .development: "開發圖示"
        case .document: "文件圖示"
        case .testing: "測試圖示"
        }
    }
}
