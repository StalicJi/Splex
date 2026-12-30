import Foundation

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
    var developedAt: Date?
}

extension BotWorkRound {
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        startedAt = try fields.decode(Date.self, forKey: .startedAt)
        finishedAt = try fields.decodeIfPresent(Date.self, forKey: .finishedAt)
        developerReply = try fields.decodeIfPresent(String.self, forKey: .developerReply)
        check = try fields.decodeIfPresent(BotCheckOutcome.self, forKey: .check)
        checkWasStale = try fields.decodeIfPresent(Bool.self, forKey: .checkWasStale)
        checkApplies = try fields.decodeIfPresent(Bool.self, forKey: .checkApplies)
        changes = try fields.decodeIfPresent([BotReviewFile].self, forKey: .changes)
        reviewReply = try fields.decodeIfPresent(String.self, forKey: .reviewReply)
        verdict = try fields.decodeIfPresent(BotReviewReply.Verdict.self, forKey: .verdict)
        reason = try fields.decodeIfPresent(String.self, forKey: .reason)
        issue = try fields.decodeIfPresent(String.self, forKey: .issue)
        continuationNote = try fields.decodeIfPresent(String.self, forKey: .continuationNote)
        developedAt = try? fields.decode(Date.self, forKey: .developedAt)
    }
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

struct BotLeadReply: Codable, Sendable {
    let reply: String
    let remember: String
    let work: BotWorkBrief?
    let plans: [BotWorkBrief]

    static let schema = BotTurnSchema(json: """
    {"type":"object","properties":{"reply":{"type":"string"},"remember":{"type":"string"},
    "work":{"anyOf":[\(briefSchema),{"type":"null"}]},"plans":{"type":"array","items":\(briefSchema)}},
    "required":["reply","remember","work","plans"],"additionalProperties":false}
    """, reply: Self.self)

    private static let briefSchema = """
    {"type":"object","properties":{"title":{"type":"string"},"items":{"type":"array","items":{"type":"string"}}},
    "required":["title","items"],"additionalProperties":false}
    """
}

struct BotDevelopmentReply: Codable, Sendable {
    let reply: String

    static let schema = BotTurnSchema(
        json: #"{"type":"object","properties":{"reply":{"type":"string"}},"required":["reply"],"additionalProperties":false}"#,
        reply: Self.self)
}

struct BotReviewReply: Codable, Sendable {
    enum Verdict: String, Codable, Sendable { case pass, returnForChanges = "return" }

    let reply: String
    let verdict: Verdict
    let reason: String

    static let schema = BotTurnSchema(json: """
    {"type":"object","properties":{"reply":{"type":"string"},"verdict":{"type":"string","enum":["pass","return"]},
    "reason":{"type":"string"}},"required":["reply","verdict","reason"],"additionalProperties":false}
    """, reply: Self.self)
}
