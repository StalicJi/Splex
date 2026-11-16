import Foundation

enum KnockSkipReason: Equatable {
    case paused, folderMissing, notRunning, busy, waiting, unknown, unsentInput, userWatching, notDue
}

enum KnockDecision: Equatable {
    case knock
    case skip(KnockSkipReason)
}

/// 判斷一次敲門所需的全部現況；`isManual` 為手動「立即執行一輪」。
struct KnockInput: Equatable {
    var isPaused: Bool
    var folderExists: Bool
    var agent: AgentPaneStatus
    var hasUnsentInput: Bool
    var isUserWatching: Bool
    var isDue: Bool
    var isManual: Bool
}

enum SupervisorKnock {
    /// 依序檢查，第一個成立的原因就是結果。
    /// 手動執行是使用者明確要求，所以不看未送出的輸入、使用者是否正在看、還沒到時間；
    /// 但主管忙、在等人或沒在跑時貼進去只會打亂它，手動也要擋。
    static func decide(_ input: KnockInput) -> KnockDecision {
        if input.isPaused { return .skip(.paused) }
        if !input.folderExists { return .skip(.folderMissing) }
        switch input.agent {
        case .none: return .skip(.notRunning)
        case .waiting: return .skip(.waiting)
        case .busy: return .skip(.busy)
        case .unknown: return .skip(.unknown)
        case .idle: break
        }
        if !input.isManual {
            if input.hasUnsentInput { return .skip(.unsentInput) }
            if input.isUserWatching { return .skip(.userWatching) }
            if !input.isDue { return .skip(.notDue) }
        }
        return .knock
    }

    /// 貼給主管的訊息，時間是 24 小時制的本地時間。
    static func message(at date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        return "執行一輪（Splex 排程 \(formatter.string(from: date))）"
    }
}
