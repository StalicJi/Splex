import Foundation

extension RunLoop {
    /// 等目前的事件處理完再執行；會開巢狀 run loop 的事（彈出選單）用這個，不要用 `DispatchQueue.main.async`。
    ///
    /// 在主佇列的 block（含 MainActor 的 Task）裡開巢狀 run loop，主佇列要等它結束才會再執行，
    /// 選單開著的期間 Ghostty 的 tick、MainActor 的工作與控制通道全部停住。
    @MainActor
    static func afterCurrentEvent(_ body: @escaping @MainActor @Sendable () -> Void) {
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated { body() }
        }
    }
}
