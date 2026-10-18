import Foundation

/// 要搬到另一個 Workspace 的終端機：單一窗格，或整個 Tab（連同分割版面）。
///
/// 可序列化，拖曳時放在剪貼簿裡；搬移本身由 `WorkspaceManager.transfer(_:to:)` 處理。
enum TerminalTransfer: Codable, Equatable, Sendable {
    case pane(PaneID)
    case tab(TabID)
}
