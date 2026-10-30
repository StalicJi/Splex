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
        inserting(SplitTree(pane: newPane), beside: existing, at: placement)
    }

    /// 在既有 Pane 旁邊放入另一棵版面（例如拖進來的整個 Tab），保留它原本的分割。找不到既有 Pane 時回傳原樹。
    func inserting(_ subtree: SplitTree, beside existing: PaneID, at placement: SplitPlacement) -> SplitTree {
        SplitTree(root: Self.inserting(subtree.root, beside: existing, at: placement, in: root))
    }

    /// 移除 Pane，兄弟節點遞補其位置。移除最後一個 Pane 時回傳 nil。
    func removing(_ pane: PaneID) -> SplitTree? {
        Self.removing(pane, from: root).map(SplitTree.init(root:))
    }

    /// 找出相鄰的 Pane：前後順序頭尾循環；指定方向時依畫面位置尋找，到邊緣回傳 nil。
    func neighbor(of pane: PaneID, _ target: PaneFocusTarget) -> PaneID? {
        let panes = paneIDs
        guard panes.count > 1, let index = panes.firstIndex(of: pane) else { return nil }
        switch target {
        case .previous:
            return panes[(index - 1 + panes.count) % panes.count]
        case .next:
            return panes[(index + 1) % panes.count]
        case .direction(let direction):
            return spatialNeighbor(of: pane, toward: direction, orderedPanes: panes)
        }
    }

    /// 某個分割節點目前的比例；路徑不是分割節點時回傳 nil。
    func ratio(at path: Path) -> Double? {
        guard case .split(_, let ratio, _, _)? = Self.node(at: path[...], in: root) else { return nil }
        return ratio
    }

    /// 往指定方向移動 Pane 旁的分隔線 `amount` 點（對應 Ghostty 的 `resize_split`）。
    ///
    /// 調整的是包含這個 Pane、且分割方向相符的最近一層分割：左右調整找左右並排的分割，上下調整找上下堆疊的分割。
    /// 找不到相符的分割時回傳原樹。`bounds` 是整個版面的大小，用來把點數換算成比例。
    func resizing(_ pane: PaneID, _ direction: PaneDirection, by amount: CGFloat, in bounds: CGRect) -> SplitTree {
        guard let panePath = Self.path(to: pane, in: root) else { return self }
        let axis: Axis = (direction == .left || direction == .right) ? .horizontal : .vertical
        let candidates = layout(in: bounds, dividerThickness: 0).dividers
            .filter { $0.axis == axis && panePath.starts(with: $0.path) }
        guard let divider = candidates.max(by: { $0.path.count < $1.path.count }),
              let currentRatio = ratio(at: divider.path) else { return self }
        let length = axis == .horizontal ? divider.splitFrame.width : divider.splitFrame.height
        guard length > 0 else { return self }
        let sign: Double = (direction == .right || direction == .down) ? 1 : -1
        return settingRatio(currentRatio + sign * Double(amount / length), at: divider.path)
    }

    /// 平均分配所有分割，讓同一方向上的每個 Pane 大小相同（對應 Ghostty 的 `equalize_splits`）。
    func equalized() -> SplitTree {
        SplitTree(root: Self.equalized(root))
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

    // MARK: - 依方向尋找

    /// 在指定方向、且與目前 Pane 在垂直方向上有重疊的 Pane 中，選距離最近的一個；
    /// 距離相同時選邊緣與目前 Pane 最對齊的（例如往右時選頂端最接近的），再依版面順序。
    private func spatialNeighbor(of pane: PaneID, toward direction: PaneDirection, orderedPanes: [PaneID]) -> PaneID? {
        // 只需要相對位置，以固定大小的虛擬版面計算即可，不需要實際視窗尺寸。
        let frames = layout(in: CGRect(x: 0, y: 0, width: 10_000, height: 10_000), dividerThickness: 0).paneFrames
        guard let current = frames[pane] else { return nil }

        typealias Candidate = (pane: PaneID, distance: CGFloat, misalignment: CGFloat, order: Int)
        let candidates: [Candidate] = orderedPanes.enumerated().compactMap { order, other in
            guard other != pane, let frame = frames[other] else { return nil }
            let distance: CGFloat
            let overlaps: Bool
            let misalignment: CGFloat
            switch direction {
            case .left, .right:
                distance = direction == .left ? current.minX - frame.maxX : frame.minX - current.maxX
                overlaps = frame.minY < current.maxY && frame.maxY > current.minY
                misalignment = abs(frame.minY - current.minY)
            case .up, .down:
                distance = direction == .up ? current.minY - frame.maxY : frame.minY - current.maxY
                overlaps = frame.minX < current.maxX && frame.maxX > current.minX
                misalignment = abs(frame.minX - current.minX)
            }
            guard distance >= 0, overlaps else { return nil }
            return (other, distance, misalignment, order)
        }
        return candidates.min { lhs, rhs in
            (lhs.distance, lhs.misalignment, lhs.order) < (rhs.distance, rhs.misalignment, rhs.order)
        }?.pane
    }

    // MARK: - 遞迴實作

    private static func paneIDs(in node: Node) -> [PaneID] {
        switch node {
        case .pane(let id): [id]
        case .split(_, _, let first, let second): paneIDs(in: first) + paneIDs(in: second)
        }
    }

    private static func inserting(
        _ newNode: Node, beside existing: PaneID, at placement: SplitPlacement, in node: Node
    ) -> Node {
        switch node {
        case .pane(let id) where id == existing:
            let axis: Axis = (placement == .left || placement == .right) ? .horizontal : .vertical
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
                first: inserting(newNode, beside: existing, at: placement, in: first),
                second: inserting(newNode, beside: existing, at: placement, in: second))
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

    private static func node(at path: ArraySlice<Bool>, in node: Node) -> Node? {
        guard let goesToSecond = path.first else { return node }
        guard case .split(_, _, let first, let second) = node else { return nil }
        return Self.node(at: path.dropFirst(), in: goesToSecond ? second : first)
    }

    private static func path(to pane: PaneID, in node: Node) -> Path? {
        switch node {
        case .pane(let id):
            return id == pane ? [] : nil
        case .split(_, _, let first, let second):
            if let path = path(to: pane, in: first) { return [false] + path }
            if let path = path(to: pane, in: second) { return [true] + path }
            return nil
        }
    }

    /// 每個分割的比例依兩側在同一方向上的 Pane 數量決定。
    private static func equalized(_ node: Node) -> Node {
        guard case .split(let axis, _, let first, let second) = node else { return node }
        let firstWeight = Double(paneCount(along: axis, in: first))
        let secondWeight = Double(paneCount(along: axis, in: second))
        return .split(
            axis: axis, ratio: firstWeight / (firstWeight + secondWeight),
            first: equalized(first), second: equalized(second))
    }

    /// 沿著某個方向排列的 Pane 數：同方向的分割相加，不同方向的分割取較多的一側。
    private static func paneCount(along axis: Axis, in node: Node) -> Int {
        switch node {
        case .pane:
            return 1
        case .split(let nodeAxis, _, let first, let second):
            let firstCount = paneCount(along: axis, in: first)
            let secondCount = paneCount(along: axis, in: second)
            return nodeAxis == axis ? firstCount + secondCount : max(firstCount, secondCount)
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
