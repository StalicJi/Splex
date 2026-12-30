import Foundation

struct BotWorkTimeline {
    enum Status: Equatable {
        case idle, running, completed, failed, waiting, merged, stopped
    }

    struct Node: Equatable {
        let status: Status
        let title: String
        var date: Date?
        var startedAt: Date?
        var notes: [String] = []
        var round: Int?
        var steps: [TaskCheckStep] = []
    }

    let status: Status
    let statusText: String
    let nodes: [Node]

    static func status(for work: BotWork) -> Status {
        switch work.state {
        case .planned: .idle
        case .dispatching, .developing, .checking, .reviewing: .running
        case .needsAttention: .failed
        case .awaitingDecision: .waiting
        case .finished: work.removalReason == .merged ? .merged : .stopped
        }
    }

    init(_ work: BotWork, lead: String, developer: String, taskState: TaskState?,
         turnStartedAt: Date? = nil, dispatchedAt: Date? = nil) {
        let isRepairing = work.state == .developing && work.rounds.dropLast().last?.verdict == .returnForChanges
        status = Self.status(for: work)
        statusText = isRepairing ? "修正中" : work.state.label
        let assignee = "\(lead) → \(developer)"
        let assignment: Node
        let assignmentRound: Int?
        if let base = work.base {
            assignmentRound = Self.roundForDispatch(at: dispatchedAt, rounds: work.rounds)
            var notes = [assignee, "基底 \(base.branch) · \(base.commit.prefix(12))"]
            if base.hasUncommittedChanges { notes.append("開工時的未提交修改未帶入。") }
            assignment = Node(status: .completed, title: "\(lead)派工",
                              date: assignmentRound == nil ? nil : dispatchedAt, notes: notes)
        } else {
            assignmentRound = work.rounds.indices.first
            assignment = Node(status: .idle, title: "尚未派工", notes: [assignee, "派工時會記錄基底。"])
        }

        var entries = assignmentRound == nil ? [assignment] : []
        var rejections = 0
        let restriction = Self.restriction(for: work, taskState: taskState)
        for (index, round) in work.rounds.enumerated() {
            let first = entries.count
            let previous = index > 0 ? work.rounds[index - 1] : nil
            if let previous, round.continuationNote != nil || previous.verdict != .returnForChanges || previous.issue != nil {
                entries.append(Node(status: .completed, title: "繼續", date: round.startedAt,
                                    notes: round.continuationNote.map { [$0] } ?? []))
            }
            let dispatchAfterEnd = if let date = assignment.date, let end = round.finishedAt { date > end } else { false }
            if index == assignmentRound && !dispatchAfterEnd { entries.append(assignment) }
            let current = index == work.rounds.count - 1 && round.verdict == nil
            let developed = round.developerReply != nil || round.developedAt != nil
            let developing = current && work.state == .developing && !developed
            let checking = current && work.state == .checking && round.check == nil
            let check = Self.checkNode(round, previous: previous)
            let checkIsNote = check.steps.isEmpty && round.check?.run == nil && !checking
            if developed || developing {
                let title = developed ? "開發完成" : "\(developer)\(isRepairing ? "修正中" : "開發中")"
                entries.append(Node(status: developed ? .completed : .running, title: title,
                                    date: round.developedAt, startedAt: developing ? turnStartedAt : nil,
                                    notes: checkIsNote ? [check.title] + check.notes : []))
            }
            if checking {
                entries.append(Node(status: .running, title: "檢查中"))
            } else if !(checkIsNote && (developed || developing)) {
                entries.append(check)
            }
            switch round.verdict {
            case .pass:
                entries.append(Node(status: .completed, title: "\(lead)審查通過", date: round.finishedAt))
            case .returnForChanges:
                rejections += 1
                entries.append(Node(status: .failed, title: "第 \(rejections) 次退回", date: round.finishedAt,
                                    notes: round.reason.map { [$0] } ?? []))
            case nil:
                if current && work.state == .reviewing {
                    entries.append(Node(status: .running, title: "\(lead)審查中", startedAt: turnStartedAt))
                }
            }
            if let issue = round.issue {
                entries.append(Node(status: .failed, title: "停下", date: round.finishedAt, notes: [issue]))
            }
            if index == assignmentRound && dispatchAfterEnd { entries.append(assignment) }
            if work.rounds.count > 1 { entries[first].round = index + 1 }
        }
        if work.rounds.isEmpty { entries[0].notes.append("尚未執行檢查。") }

        switch work.state {
        case .dispatching:
            entries.append(Node(status: .running, title: statusText, notes: [work.reason, restriction].compactMap { $0 }))
        case .awaitingDecision, .needsAttention, .finished:
            let title = work.state == .finished ? work.reason ?? statusText : statusText
            let reason = work.state != .finished && work.reason != work.rounds.last?.issue ? work.reason : nil
            entries.append(Node(status: status, title: title, notes: [reason, restriction].compactMap { $0 }))
        default:
            entries[entries.count - 1].notes.append(contentsOf: [work.reason, restriction].compactMap { $0 })
        }
        nodes = entries
    }

    private static func roundForDispatch(at date: Date?, rounds: [BotWorkRound]) -> Int? {
        guard let date else { return rounds.count == 1 ? rounds.indices.first : nil }
        // 存檔以秒為單位，派工和開輪同秒時算在後一輪。
        return rounds.lastIndex { $0.startedAt <= date }
    }

    private static func checkNode(_ round: BotWorkRound, previous: BotWorkRound?) -> Node {
        guard let check = round.check else { return Node(status: .idle, title: "尚未執行檢查。") }
        let earlierRun = if case .finished(let run) = check { run.startedAt < round.startedAt } else { false }
        // 檢查可在不同輪次個別停止。檢查相等時，還要有先前已進入審查或執行檢查的紀錄。
        let carried = round.developerReply == nil && round.developedAt == nil && previous?.check == check
            && (previous?.changes != nil || earlierRun)
        var notes: [String] = []
        if carried { notes.append("這一輪沿用上一輪的檢查結果。") }
        if round.checkWasStale == true || round.checkApplies == false {
            notes.append("內容已變更，以下檢查結果不適用於這份差異。")
        }
        let date: Date? = if !carried, case .finished(let run) = check, run.startedAt >= round.startedAt {
            run.finishedAt
        } else { nil }
        let status: Status = switch check {
        case .finished(let run), .reused(let run): run.outcome == .passed ? .completed : .failed
        case .couldNotStart, .stopped: .failed
        case .automaticDisabled, .unconfigured: .idle
        }
        return Node(status: status, title: check.statusText, date: date, notes: notes, steps: check.run?.steps ?? [])
    }

    private static func restriction(for work: BotWork, taskState: TaskState?) -> String? {
        guard work.taskID != nil else { return nil }
        return switch taskState {
        case nil: "任務已不在，無法開啟審閱、前往終端機或繼續。"
        case .missing: "worktree 遺失，無法開啟審閱或繼續。"
        case .cleanupFailed: "任務清理未完成，無法開啟審閱或繼續。"
        case .working, .reviewing: nil
        }
    }
}
