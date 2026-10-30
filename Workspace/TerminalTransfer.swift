import Foundation

/// 要搬到另一個 Workspace 的終端機：單一窗格，或整個 Tab（連同分割版面）。
///
/// 可序列化，拖曳時放在剪貼簿裡；搬移本身由 `WorkspaceManager.transfer(_:to:)` 處理。
enum TerminalTransfer: Codable, Equatable, Sendable {
    case pane(PaneID)
    case tab(TabID)
}

/// 終端機在同一個 Workspace 裡要放到哪裡；搬移本身由 `WorkspaceManager.move(_:to:in:)` 處理。
enum TerminalDropDestination: Equatable, Sendable {
    /// 放在某個窗格的一側，跟它分割原本的空間。
    case beside(PaneID, SplitPlacement)
    /// 變成獨立的 Tab，插在 Tab 列的第 `index` 個位置（0 是最前面，以放開前的 Tab 順序計算）。
    case newTab(at: Int)
}
