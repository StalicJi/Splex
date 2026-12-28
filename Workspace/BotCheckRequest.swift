import Foundation

@MainActor
final class BotCheckRequest {
    private(set) var outcome: BotCheckOutcome?
    private var waiter: CheckedContinuation<BotCheckOutcome, Never>?

    func wait() async -> BotCheckOutcome {
        if let outcome { return outcome }
        return await withCheckedContinuation { waiter = $0 }
    }

    func finish(_ outcome: BotCheckOutcome) {
        guard self.outcome == nil else { return }
        self.outcome = outcome
        waiter?.resume(returning: outcome)
        waiter = nil
    }
}
