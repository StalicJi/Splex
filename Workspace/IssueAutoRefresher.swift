import Foundation

/// 背景定時更新「我的單」的來源，清單關著也更新，標題列按鈕的未讀總數才會跟著動。
/// 只更新有開啟、且不在讀取中的來源；失敗不提示，board 自己維持上次的清單。
@MainActor
final class IssueAutoRefresher {
    typealias Sleep = @Sendable (Duration) async throws -> Void

    private let boards: [GitLabBoard]
    private let interval: Duration
    private let initialDelay: Duration
    private let sleep: Sleep
    private var loop: Task<Void, Never>?

    /// `sleep` 可注入，測試不必真的等待。
    init(
        boards: [GitLabBoard],
        interval: Duration = .seconds(300),
        initialDelay: Duration = .seconds(5),
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) }
    ) {
        self.boards = boards
        self.interval = interval
        self.initialDelay = initialDelay
        self.sleep = sleep
    }

    func start() {
        guard loop == nil else { return }
        let sleep = sleep
        let initialDelay = initialDelay
        let interval = interval
        loop = Task { [weak self] in
            do {
                try await sleep(initialDelay)
                while self != nil {
                    self?.refreshEnabledBoards()
                    try await sleep(interval)
                }
            } catch {
                // 只會是取消，結束迴圈即可。
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    private func refreshEnabledBoards() {
        for board in boards where board.isEnabled && !board.isLoading {
            board.refresh()
        }
    }
}
