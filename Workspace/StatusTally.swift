import Foundation

/// 一個 Workspace 裡值得看一眼的終端機數量：WAIT、FAIL、RUN 各有幾個。
///
/// 狀態欄位只顯示最優先的一個狀態（`SessionStatus.summary`），同時有在跑和在等的終端機時，
/// 看不出還有幾個在跑；Sidebar 第一行用這個計數補上。IDLE、EXIT 是常態，不計算。
struct StatusTally: Equatable {
    struct Item: Equatable {
        let status: SessionStatus
        let count: Int
    }

    /// 計算的狀態，依狀態欄位的優先順序排列。
    private static let countedStatuses: [SessionStatus] = [.waiting, .failed, .running]

    /// 要顯示的計數；數量是 0 的狀態不列出。加起來只有一個時狀態欄位已經說清楚，整組不顯示。
    let displayedItems: [Item]

    init(_ statuses: some Sequence<SessionStatus>) {
        let counts = statuses.reduce(into: [SessionStatus: Int]()) { counts, status in counts[status, default: 0] += 1 }
        let items = Self.countedStatuses.compactMap { status in
            counts[status].map { Item(status: status, count: $0) }
        }
        displayedItems = items.reduce(0) { $0 + $1.count } > 1 ? items : []
    }

    /// 朗讀用，例如「2 個輪到你、1 個執行中」；不顯示時為 nil。
    var spokenText: String? {
        guard !displayedItems.isEmpty else { return nil }
        return displayedItems.map { "\($0.count) 個\($0.status.spokenName)" }.joined(separator: "、")
    }
}
