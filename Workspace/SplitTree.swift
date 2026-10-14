import CoreGraphics

/// 一個 Tab 內的分割版面：不可變的二元樹，葉節點只存 `PaneID`。
///
/// 不存放任何 View，因此可以序列化、可以純單元測試；UI 依 `layout(in:)` 的結果擺放 View。
/// 每次操作都回傳新的樹，不會修改原本的值。
struct SplitTree: Codable, Equatable, Sendable {
    enum Axis: String, Codable, Sendable {
        /// 左右並排（分隔線為垂直線）。
        case horizontal
        /// 上下堆疊（分隔線為水平線）。
        case vertical
    }

    indirect enum Node: Codable, Equatable, Sendable {
        case pane(id: PaneID)
        case split(axis: Axis, ratio: Double, first: Node, second: Node)
    }

    /// 從根節點到某個分割節點的路徑；false 走 first，true 走 second。
    typealias Path = [Bool]

    static let minimumRatio = 0.1
    static let maximumRatio = 0.9

    private(set) var root: Node

    init(pane: PaneID) {
        root = .pane(id: pane)
    }

    init(root: Node) {
        self.root = root
    }

    /// 所有 Pane，順序為版面上由左上到右下。
    var paneIDs: [PaneID] { Self.paneIDs(in: root) }

    func contains(_ pane: PaneID) -> Bool {
        paneIDs.contains(pane)
    }

    /// 在既有 Pane 旁邊放入新 Pane。找不到既有 Pane 時回傳原樹。
    func inserting(_ newPane: PaneID, beside existing: PaneID, at placement: SplitPlacement) -> SplitTree {
        SplitTree(root: Self.inserting(newPane, beside: existing, at: placement, in: root))
    }

    /// 移除 Pane，兄弟節點遞補其位置。移除最後一個 Pane 時回傳 nil。
    func removing(_ pane: PaneID) -> SplitTree? {
        Self.removing(pane, from: root).map(SplitTree.init(root:))
    }

    /// 依版面順序找出相鄰的 Pane，頭尾循環。
    func neighbor(of pane: PaneID, _ target: PaneFocusTarget) -> PaneID? {
        let panes = paneIDs
        guard panes.count > 1, let index = panes.firstIndex(of: pane) else { return nil }
        let offset = target == .next ? 1 : -1
        return panes[(index + offset + panes.count) % panes.count]
    }

    /// 設定某個分割節點的比例（拖曳分隔線時使用），比例限制在 0.1~0.9。
    func settingRatio(_ ratio: Double, at path: Path) -> SplitTree {
        let clamped = min(max(ratio, Self.minimumRatio), Self.maximumRatio)
        return SplitTree(root: Self.settingRatio(clamped, at: path[...], in: root))
    }

    /// 計算每個 Pane 與分隔線的位置。座標原點在左上角（容器 View 需為 flipped）。
    func layout(in bounds: CGRect, dividerThickness: CGFloat) -> SplitLayout {
        var layout = SplitLayout()
        Self.layout(root, in: bounds, path: [], dividerThickness: dividerThickness, into: &layout)
        return layout
    }

    // MARK: - 遞迴實作

    private static func paneIDs(in node: Node) -> [PaneID] {
        switch node {
        case .pane(let id): [id]
        case .split(_, _, let first, let second): paneIDs(in: first) + paneIDs(in: second)
        }
    }

    private static func inserting(
        _ newPane: PaneID, beside existing: PaneID, at placement: SplitPlacement, in node: Node
    ) -> Node {
        switch node {
        case .pane(let id) where id == existing:
            let axis: Axis = (placement == .left || placement == .right) ? .horizontal : .vertical
            let newNode = Node.pane(id: newPane)
            let newComesFirst = placement == .left || placement == .up
            return .split(
                axis: axis, ratio: 0.5,
                first: newComesFirst ? newNode : node,
                second: newComesFirst ? node : newNode)
        case .pane:
            return node
        case .split(let axis, let ratio, let first, let second):
            return .split(
                axis: axis, ratio: ratio,
                first: inserting(newPane, beside: existing, at: placement, in: first),
                second: inserting(newPane, beside: existing, at: placement, in: second))
        }
    }

    private static func removing(_ pane: PaneID, from node: Node) -> Node? {
        switch node {
        case .pane(let id):
            return id == pane ? nil : node
        case .split(let axis, let ratio, let first, let second):
            let newFirst = removing(pane, from: first)
            let newSecond = removing(pane, from: second)
            switch (newFirst, newSecond) {
            case let (first?, second?): return .split(axis: axis, ratio: ratio, first: first, second: second)
            case let (remaining?, nil), let (nil, remaining?): return remaining
            case (nil, nil): return nil
            }
        }
    }

    private static func settingRatio(_ ratio: Double, at path: ArraySlice<Bool>, in node: Node) -> Node {
        guard case .split(let axis, let currentRatio, let first, let second) = node else { return node }
        guard let goesToSecond = path.first else {
            return .split(axis: axis, ratio: ratio, first: first, second: second)
        }
        let rest = path.dropFirst()
        return goesToSecond
            ? .split(axis: axis, ratio: currentRatio, first: first, second: settingRatio(ratio, at: rest, in: second))
            : .split(axis: axis, ratio: currentRatio, first: settingRatio(ratio, at: rest, in: first), second: second)
    }

    private static func layout(
        _ node: Node, in rect: CGRect, path: Path, dividerThickness: CGFloat, into layout: inout SplitLayout
    ) {
        switch node {
        case .pane(let id):
            layout.paneFrames[id] = rect.integral
        case .split(let axis, let ratio, let first, let second):
            let (firstRect, dividerRect, secondRect) = divide(
                rect, axis: axis, ratio: ratio, dividerThickness: dividerThickness)
            layout.dividers.append(SplitLayout.Divider(path: path, axis: axis, frame: dividerRect, splitFrame: rect))
            Self.layout(first, in: firstRect, path: path + [false], dividerThickness: dividerThickness, into: &layout)
            Self.layout(second, in: secondRect, path: path + [true], dividerThickness: dividerThickness, into: &layout)
        }
    }

    private static func divide(
        _ rect: CGRect, axis: Axis, ratio: Double, dividerThickness: CGFloat
    ) -> (CGRect, CGRect, CGRect) {
        switch axis {
        case .horizontal:
            let available = max(rect.width - dividerThickness, 0)
            let firstWidth = (available * ratio).rounded()
            let first = CGRect(x: rect.minX, y: rect.minY, width: firstWidth, height: rect.height)
            let divider = CGRect(x: first.maxX, y: rect.minY, width: dividerThickness, height: rect.height)
            let second = CGRect(x: divider.maxX, y: rect.minY, width: available - firstWidth, height: rect.height)
            return (first, divider, second)
        case .vertical:
            let available = max(rect.height - dividerThickness, 0)
            let firstHeight = (available * ratio).rounded()
            let first = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: firstHeight)
            let divider = CGRect(x: rect.minX, y: first.maxY, width: rect.width, height: dividerThickness)
            let second = CGRect(x: rect.minX, y: divider.maxY, width: rect.width, height: available - firstHeight)
            return (first, divider, second)
        }
    }
}

/// `SplitTree.layout(in:)` 的計算結果。
struct SplitLayout: Equatable {
    struct Divider: Equatable {
        /// 對應的分割節點，拖曳時用來更新比例。
        let path: SplitTree.Path
        let axis: SplitTree.Axis
        let frame: CGRect
        /// 整個分割區域（兩側 Pane 加分隔線），用來把拖曳位置換算成比例。
        let splitFrame: CGRect

        func ratio(forDragLocation location: CGPoint) -> Double {
            switch axis {
            case .horizontal:
                guard splitFrame.width > 0 else { return 0.5 }
                return Double((location.x - splitFrame.minX) / splitFrame.width)
            case .vertical:
                guard splitFrame.height > 0 else { return 0.5 }
                return Double((location.y - splitFrame.minY) / splitFrame.height)
            }
        }
    }

    var paneFrames: [PaneID: CGRect] = [:]
    var dividers: [Divider] = []
}
