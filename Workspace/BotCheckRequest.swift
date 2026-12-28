import Foundation

struct BotCheckResult: Sendable {
    let outcome: BotCheckOutcome
    let isStale: Bool
}

@MainActor
final class BotCheckRequest {
    private(set) var result: BotCheckResult?
    private var waiter: CheckedContinuation<BotCheckResult, Never>?

    func wait() async -> BotCheckResult {
        if let result { return result }
        return await withCheckedContinuation { waiter = $0 }
    }

    func finish(_ outcome: BotCheckOutcome, isStale: Bool = false) {
        guard result == nil else { return }
        let result = BotCheckResult(outcome: outcome, isStale: isStale)
        self.result = result
        waiter?.resume(returning: result)
        waiter = nil
    }
}
