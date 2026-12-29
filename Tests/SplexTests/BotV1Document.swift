import Foundation
@testable import Splex

// 479e0eb 的 Bot 存檔型別，供新版與舊版用同一份暫存檔往返。
enum BotV1 {
    struct BotDocument: VersionedDocument {
        static let currentSchemaVersion = 1
        var schemaVersion = currentSchemaVersion
        var bots: [Bot] = []
        var conversations: [BotConversationID: [BotMessage]] = [:]
        var groups: [BotGroup] = []
        var works: [BotWork] = []
        private(set) var partialRows = 0
    }

    typealias BotRepository = VersionedJSONFile<BotDocument>

    struct BotConfiguration: Codable, Equatable, Sendable {
        var name: String
        var responsibility: String
        var agent: TaskAgent
        var projectID: ProjectID
    }

    struct Bot: Codable, Equatable, Sendable, Identifiable {
        let id: BotID
        var configuration: BotConfiguration
        var memory: String = ""

        var name: String { configuration.name }
        var responsibility: String { configuration.responsibility }
        var agent: TaskAgent { configuration.agent }
        var projectID: ProjectID { configuration.projectID }

        var directConversationID: BotConversationID { BotConversationID(id.rawValue) }
    }

    struct BotSender: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case user, bot, system }

        let id: String
        let name: String
        let kind: Kind

        static let user = Self(id: "user", name: "使用者", kind: .user)
    }

    enum BotMessageState: String, Codable, Sendable {
        case queued, working, completed, failed, stopped, interrupted
    }

    struct BotMessage: Codable, Equatable, Sendable, Identifiable {
        enum WorkNoticeKind: String, Codable, Sendable {
            case dispatch, check, returned, needsAttention, approved
        }

        let id: BotMessageID
        let botID: BotID
        let sender: BotSender
        let content: String
        let time: Date
        var state: BotMessageState
        var duration: TimeInterval?
        var reply: String?
        var responder: BotSender?
        var note: String?
        var addedToMemory = false
        var workID: BotWorkID?
        var workNoticeKind: WorkNoticeKind?
    }

    struct BotGroup: Codable, Equatable, Sendable, Identifiable {
        let id: BotGroupID
        let name: String
        let leadID: BotID
        let developerID: BotID
        let projectID: ProjectID

        var conversationID: BotConversationID { BotConversationID(id.rawValue) }
    }

    enum BotGroupRole: Sendable {
        case lead, developer
    }

    struct BotWorkBrief: Codable, Equatable, Sendable {
        let title: String
        let items: [String]

        var text: String { ([title] + items.map { "- \($0)" }).joined(separator: "\n") }

        var isValid: Bool {
            !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !items.isEmpty
                && items.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                && text.count <= 8_000
        }
    }

    struct BotWork: Codable, Equatable, Sendable, Identifiable {
        enum State: String, Codable, Sendable {
            case planned, dispatching, developing, checking, reviewing, needsAttention, awaitingDecision, finished

            var isActive: Bool { self == .dispatching || self == .developing || self == .checking || self == .reviewing }

            var label: String {
                switch self {
                case .planned: "已規劃"
                case .dispatching: "建立任務中"
                case .developing: "開發中"
                case .checking: "檢查中"
                case .reviewing: "審查中"
                case .needsAttention: "需要你"
                case .awaitingDecision: "等你決定"
                case .finished: "已結束"
                }
            }
        }

        enum Step: String, Codable, Sendable { case develop, check, review }

        enum Section: CaseIterable, Sendable { case needsDecision, active, planned, finished }

        enum Action: Hashable, Sendable { case start, resume, stop, deletePlan, openReview, openTerminal }

        struct Base: Codable, Equatable, Sendable {
            let branch: String
            let commit: String
            let hasUncommittedChanges: Bool
        }

        let id: BotWorkID
        let groupID: BotGroupID
        let brief: BotWorkBrief
        let createdAt: Date
        var taskID: TaskID?
        var base: Base?
        var state: State = .planned
        var nextStep: Step = .develop
        var reason: String?
        var removalReason: TaskRemovalReason?
        var rejectionCount = 0
        var approvedFingerprint: BotReviewFingerprint?
        var rounds: [BotWorkRound] = []

        var section: Section {
            switch state {
            case .planned: .planned
            case .needsAttention, .awaitingDecision: .needsDecision
            case .finished: .finished
            default: .active
            }
        }

        var stateText: String { reason.map { "\(state.label) · \($0)" } ?? state.label }

        var continuationNotes: String { rounds.compactMap(\.continuationNote).joined(separator: "\n") }
    }

    struct BotWorkRound: Codable, Equatable, Sendable {
        let startedAt: Date
        var finishedAt: Date?
        var developerReply: String?
        var check: BotCheckOutcome?
        var checkWasStale: Bool?
        var checkApplies: Bool?
        var changes: [BotReviewFile]?
        var reviewReply: String?
        var verdict: BotReviewReply.Verdict?
        var reason: String?
        var issue: String?
        var continuationNote: String?
    }

    enum BotCheckOutcome: Codable, Equatable, Sendable {
        case finished(TaskCheckRun), reused(TaskCheckRun)
        case unconfigured, automaticDisabled, couldNotStart(String), stopped

        var run: TaskCheckRun? {
            switch self {
            case .finished(let run), .reused(let run): run
            default: nil
            }
        }

        var redactingOutput: Self {
            guard var run else { return self }
            for index in run.steps.indices {
                run.steps[index].outputTail = WorktreeSetupCredentialRedaction.redact(run.steps[index].outputTail)
            }
            if case .reused = self { return .reused(run) }
            return .finished(run)
        }

        var statusText: String {
            switch self {
            case .unconfigured: return "沒有設定檢查"
            case .automaticDisabled: return "未開啟自動檢查"
            case .couldNotStart(let reason): return "無法開始檢查：\(reason)"
            case .stopped: return "檢查已停止"
            case .finished(let run), .reused(let run):
                let prefix: String
                if case .reused = self { prefix = "內容相同，沿用檢查結果：" } else { prefix = "" }
                switch run.outcome {
                case .passed: return prefix + "檢查通過"
                case .failed(let index):
                    guard run.steps.indices.contains(index) else { return prefix + "檢查失敗" }
                    let step = run.steps[index]
                    return prefix + "第 \(index + 1) 項「\(step.name)」" + (step.state == .timedOut ? "逾時" : "失敗")
                case .couldNotStart(let reason): return prefix + "無法開始檢查：\(reason)"
                default: return prefix + "檢查未完成"
                }
            }
        }
    }

    struct BotReviewReply: Codable, Sendable {
        enum Verdict: String, Codable, Sendable { case pass, returnForChanges = "return" }

        let reply: String
        let verdict: Verdict
        let reason: String
    }

    fileprivate struct BotStoredBot: Decodable {
        let bot: Bot
        let partial: Bool

        init(from decoder: Decoder) throws { (bot, partial) = try Bot.recover(from: decoder) }
    }

    fileprivate struct BotStoredRow<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }
    }
}

extension BotV1.BotDocument {
    private enum CodingKeys: String, CodingKey { case schemaVersion, bots, conversations, groups, works }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        let botRows = try values.decode([BotV1.BotStoredRow<BotV1.BotStoredBot>].self, forKey: .bots)
        let messageRows = try values.decode([String: BotV1.BotStoredRow<[BotV1.BotStoredRow<BotV1.BotMessage>]>].self, forKey: .conversations)
        bots = botRows.compactMap { $0.value?.bot }
        partialRows = botRows.count - bots.count + botRows.count { $0.value?.partial == true }
        let groupRows = try values.decodeIfPresent([BotV1.BotStoredRow<BotV1.BotGroup>].self, forKey: .groups) ?? []
        let workRows = try values.decodeIfPresent([BotV1.BotStoredRow<BotV1.BotWork>].self, forKey: .works) ?? []
        groups = groupRows.compactMap(\.value)
        works = workRows.compactMap(\.value)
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

extension BotV1.BotConfiguration {
    private enum CodingKeys: String, CodingKey { case name, responsibility, agent, projectID }

    fileprivate static var recoveredDefault: Self {
        Self(name: "未命名 Bot", responsibility: "", agent: .claude, projectID: ProjectID())
    }

    init(from decoder: Decoder) throws { self = try Self.recover(from: decoder).configuration }

    fileprivate static func recover(from decoder: Decoder) throws -> (configuration: Self, partial: Bool) {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        var value = Self.recoveredDefault
        let agent = try? fields.decode(TaskAgent.self, forKey: .agent)
        value.name = (try? fields.decode(String.self, forKey: .name)) ?? value.name
        value.responsibility = (try? fields.decode(String.self, forKey: .responsibility)) ?? value.responsibility
        value.agent = agent ?? value.agent
        value.projectID = (try? fields.decode(ProjectID.self, forKey: .projectID)) ?? value.projectID
        return (value, fields.contains(.agent) && agent == nil)
    }
}

extension BotV1.Bot {
    private enum CodingKeys: String, CodingKey { case id, configuration, memory }

    init(from decoder: Decoder) throws { self = try Self.recover(from: decoder).bot }

    static func recover(from decoder: Decoder) throws -> (bot: Self, partial: Bool) {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let id = try fields.decode(BotID.self, forKey: .id)
        let configuration = try? BotV1.BotConfiguration.recover(from: fields.superDecoder(forKey: .configuration))
        let memory = try? fields.decode(String.self, forKey: .memory)
        let partial = configuration?.partial == true || (fields.contains(.memory) && memory == nil)
        return (Self(id: id, configuration: configuration?.configuration ?? .recoveredDefault, memory: memory ?? ""), partial)
    }
}
