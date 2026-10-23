import Foundation

/// claude 目前仍在等使用者（授權、回覆）：在等什麼、從什麼時候開始等。
///
/// 和「需要注意」的提示不同：提示看過就清掉，這個要等 claude 真的不再等（回答、開始忙、結束）才消失，
/// 所以看過一眼沒回答就切走，Sidebar、Tab、窗格仍是 WAIT。
struct AgentWaiting: Equatable, Sendable {
    /// 顯示用的文字（例如「等你授權」），由 `AgentActivity.waitingText(_:)` 轉換。
    let text: String
    /// claude 進入等待的時間（登記檔的 statusUpdatedAt），每一輪讀取都相同。
    let since: Date
}
