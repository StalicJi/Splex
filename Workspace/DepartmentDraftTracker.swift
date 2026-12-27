import Foundation

struct DepartmentDraftTracker {
    private struct Input {
        let at: Date
        let submitted: Bool
        let revision: Int
    }

    private enum TurnBeginning {
        case busy(Date?)
        case waiting(Date?, inputRevision: Int)

        func consumed(_ input: Input, revision: Int) -> Bool {
            switch self {
            case .busy(let time):
                return time.map { input.at < $0 } ?? input.submitted
            case .waiting(let time, let revisionBeforeWaiting):
                // 等授權的登記時間可能比實際開始晚，必須另有送出鍵才可清除。
                return input.submitted && revision == revisionBeforeWaiting && (time.map { input.at < $0 } ?? true)
            }
        }
    }

    private struct Pane {
        var input: Input?
        var pendingSubmission: Input?
        var inputRevision = 0
        var activity: AgentActivity?
        var turnBeginning: TurnBeginning?
        var sawBusy = false

        mutating func consume(_ matches: (Input) -> Bool) {
            guard let input, matches(pendingSubmission ?? input) else { return }
            // 開始時間可能晚於使用者接著打字的時間。這一輪只會吃掉先前按 Return 的內容。
            if pendingSubmission == nil || input.submitted { self.input = nil }
            pendingSubmission = nil
        }

        mutating func consumeAtTurnBeginning() {
            guard let turnBeginning, let revision = input?.revision else { return }
            consume { turnBeginning.consumed($0, revision: revision) }
        }
    }

    private var panes: [SessionID: Pane] = [:]

    mutating func record(in session: SessionID, at date: Date, submitted: Bool) {
        var pane = panes[session] ?? Pane()
        pane.inputRevision += 1
        // 授權按鍵仍算使用者輸入，供送達前的重讀檢查用。原本的草稿維持原狀。
        if case .waiting(let reason) = pane.activity?.status, reason == "permission prompt" || submitted {
            panes[session] = pane
            return
        }
        let input = Input(at: date, submitted: submitted, revision: pane.inputRevision)
        pane.input = input
        if submitted { pane.pendingSubmission = input }
        panes[session] = pane
    }

    func hasDraft(in session: SessionID) -> Bool { panes[session]?.input != nil }

    func inputRevision(in session: SessionID) -> Int { panes[session]?.inputRevision ?? 0 }

    mutating func retainLiveSessions(_ isLive: (SessionID) -> Bool) {
        panes = panes.filter { isLive($0.key) }
    }

    mutating func observe(_ activity: AgentActivity, in session: SessionID) {
        guard let status = activity.status else { return }
        var pane = panes[session] ?? Pane()
        let previous = pane.activity.flatMap { $0.sessionId == activity.sessionId ? $0 : nil }
        let continuingTurn = previous?.status?.isWorking == true
        if status.isWorking {
            if !continuingTurn {
                pane.turnBeginning = status == .busy ? .busy(activity.statusChangedAt)
                    : .waiting(activity.statusChangedAt, inputRevision: pane.input?.revision ?? 0)
                pane.sawBusy = false
            }
            if status == .busy, !pane.sawBusy {
                pane.consumeAtTurnBeginning()
                // 確認開始後，接下來的輸入屬於持續中的工作或下一輪草稿。
                pane.sawBusy = true
            }
        } else {
            if continuingTurn {
                if !pane.sawBusy { pane.consumeAtTurnBeginning() }
            } else {
                pane.consume { input in
                    input.submitted && finishedBetweenReads(activity, after: input, previous: previous)
                }
            }
            pane.turnBeginning = nil
            pane.sawBusy = false
        }
        pane.activity = activity
        panes[session] = pane
    }

    private func finishedBetweenReads(_ activity: AgentActivity, after input: Input, previous: AgentActivity?) -> Bool {
        // 看不到開始時間時，用送出鍵搭配更新的完成時間或回覆。只有打字時保留草稿。
        if let finished = activity.statusChangedAt {
            return finished > input.at && finished != previous?.statusChangedAt
        }
        return previous?.status == .idle && (
            (activity.lastReply != nil && activity.lastReply != previous?.lastReply)
                || (activity.lastAnswer != nil && activity.lastAnswer != previous?.lastAnswer)
        )
    }
}
