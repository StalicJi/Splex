import CoreGraphics

/// 拖曳終端機經過分割版面時，放開會落在哪個窗格的哪一側，以及預覽框的位置。
struct PaneDropZone: Equatable {
    let pane: PaneID
    let placement: SplitPlacement
    /// 放開後拖來的終端機大約會佔的範圍：窗格靠那一側的一半。
    let previewFrame: CGRect

    var destination: TerminalDropDestination { .beside(pane, placement) }
}

extension SplitLayout {
    /// 游標在 `point`（與版面相同的左上角原點座標）時的放置區。
    ///
    /// 每個窗格以兩條對角線切成上下左右四塊，游標落在哪一塊就放在那一側（與 Ghostty 相同）。
    /// 游標在卡片之間的間隙時算最近的窗格，移過間隙時預覽框不會消失又出現。沒有窗格時回傳 nil。
    func dropZone(at point: CGPoint) -> PaneDropZone? {
        guard let (pane, frame) = paneFrames.min(by: { $0.value.distance(to: point) < $1.value.distance(to: point) }),
              frame.width > 0, frame.height > 0 else { return nil }
        let horizontalOffset = (point.x - frame.midX) / frame.width
        let verticalOffset = (point.y - frame.midY) / frame.height
        let placement: SplitPlacement = abs(horizontalOffset) > abs(verticalOffset)
            ? (horizontalOffset < 0 ? .left : .right)
            : (verticalOffset < 0 ? .up : .down)
        return PaneDropZone(pane: pane, placement: placement, previewFrame: frame.half(toward: placement))
    }
}

private extension CGRect {
    /// 點到矩形的距離；點在矩形內時為 0。
    func distance(to point: CGPoint) -> CGFloat {
        let dx = max(minX - point.x, 0, point.x - maxX)
        let dy = max(minY - point.y, 0, point.y - maxY)
        return hypot(dx, dy)
    }

    /// 靠某一側的一半（左上角原點座標）。
    func half(toward placement: SplitPlacement) -> CGRect {
        switch placement {
        case .left: CGRect(x: minX, y: minY, width: width / 2, height: height)
        case .right: CGRect(x: midX, y: minY, width: width / 2, height: height)
        case .up: CGRect(x: minX, y: minY, width: width, height: height / 2)
        case .down: CGRect(x: minX, y: midY, width: width, height: height / 2)
        }
    }
}
