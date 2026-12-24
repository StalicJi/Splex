import Foundation

struct WorktreeSetup: Codable, Equatable, Sendable {
    static let defaultTimeout: TimeInterval = 300
    static let maximumTimeout: TimeInterval = 1_800

    var links: [String] = []
    var copies: [String] = []
    var command: String?
    var timeout: TimeInterval = Self.defaultTimeout

    var isEmpty: Bool { links.isEmpty && copies.isEmpty && shellCommand == nil }

    var shellCommand: String? {
        guard let command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return command
    }

    static func allowsTimeout(_ seconds: TimeInterval) -> Bool {
        seconds > 0 && seconds <= maximumTimeout
    }

    /// 表單與執行端共用。先在相對路徑內處理「..」，不可回到 repository 根目錄之外。
    static func relativePath(_ path: String) -> String? {
        guard !path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        var components: [Substring] = []
        for component in path.split(separator: "/") {
            switch component {
            case ".": continue
            case "..":
                guard !components.isEmpty else { return nil }
                components.removeLast()
            default: components.append(component)
            }
        }
        return components.isEmpty ? nil : components.joined(separator: "/")
    }
}

extension WorktreeSetup {
    private enum CodingKeys: String, CodingKey { case links, copies, command, timeout }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        links = try container.decodeIfPresent([String].self, forKey: .links) ?? []
        copies = try container.decodeIfPresent([String].self, forKey: .copies) ?? []
        command = try container.decodeIfPresent(String.self, forKey: .command)
        timeout = try container.decodeIfPresent(TimeInterval.self, forKey: .timeout) ?? Self.defaultTimeout
    }
}
