import Foundation

struct DepartmentDraftTracker {
    private struct Input {
        let at: Date
        let submitted: Bool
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
        var inputRevision = 0
        var activity: AgentActivity?
        var turnBeginning: TurnBeginning?
        var sawBusy = false
    }

    private var panes: [SessionID: Pane] = [:]

    mutating func record(in session: SessionID, at date: Date, submitted: Bool) {
        // 等授權時按 Return 會回應提示，輸入框裡原有的草稿仍要保留。
        if submitted, case .waiting = panes[session]?.activity?.status { return }
        var pane = panes[session] ?? Pane()
        pane.input = Input(at: date, submitted: submitted)
        pane.inputRevision += 1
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
                    : .waiting(activity.statusChangedAt, inputRevision: pane.inputRevision)
                pane.sawBusy = false
            }
            if status == .busy, !pane.sawBusy {
                if let input = pane.input, pane.turnBeginning?.consumed(input, revision: pane.inputRevision) == true {
                    pane.input = nil
                }
                // 確認開始後，接下來的輸入屬於持續中的工作或下一輪草稿。
                pane.sawBusy = true
            }
        } else {
            if let input = pane.input {
                if continuingTurn {
                    if !pane.sawBusy, pane.turnBeginning?.consumed(input, revision: pane.inputRevision) == true {
                        pane.input = nil
                    }
                } else if input.submitted, finishedBetweenReads(activity, after: input, previous: previous) {
                    pane.input = nil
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
