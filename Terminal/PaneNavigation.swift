/// 新 Pane 相對於原本 Pane 的位置。
enum SplitPlacement: String, Codable, Sendable, CaseIterable {
    case right
    case down
    case left
    case up
}

/// 版面上的方向，用於依方向移動焦點與調整分隔線。
enum PaneDirection: Equatable, Sendable, CaseIterable {
    case up
    case down
    case left
    case right
}

/// 在同一個 Tab 內移動焦點的目標。
enum PaneFocusTarget: Equatable, Sendable {
    /// 版面順序（由左上到右下）的前一個，頭尾循環。
    case previous
    /// 版面順序的下一個，頭尾循環。
    case next
    /// 畫面上指定方向的相鄰 Pane，到邊緣時不循環。
    case direction(PaneDirection)
}
