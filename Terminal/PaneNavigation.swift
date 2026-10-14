/// 新 Pane 相對於原本 Pane 的位置。
enum SplitPlacement: String, Codable, Sendable, CaseIterable {
    case right
    case down
    case left
    case up
}

/// 在同一個 Tab 內移動焦點的目標。順序為版面上由左上到右下。
enum PaneFocusTarget: Equatable, Sendable {
    case previous
    case next
}
