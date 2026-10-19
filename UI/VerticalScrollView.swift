import AppKit

/// 只垂直捲動的區塊：內容寬度跟著區塊、從上緣排起，不畫背景，透出底下的側欄材質。
///
/// 區塊本身沒有固有高度，由外部的 constraint 決定，內容再多也不會把視窗撐高。
/// 想在內容少時跟內容一樣高，呼叫 `prefersContentHeight()`。
@MainActor
final class VerticalScrollView: NSScrollView {
    /// 低於視窗保持大小的 500：只在可用空間內貼合內容，不會為了放下內容而把視窗撐高。
    static let contentHeightPriority = NSLayoutConstraint.Priority.windowSizeStayPut - 10

    init(content: NSView) {
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = false
        autohidesScrollers = true
        translatesAutoresizingMaskIntoConstraints = false

        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(content)
        documentView = document
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: document.topAnchor),
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            document.topAnchor.constraint(equalTo: contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: contentView.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("VerticalScrollView 不支援從 Interface Builder 建立")
    }

    /// 內容少時跟內容一樣高，超過外部給的上限才捲動。
    ///
    /// 同一欄有好幾個捲動區時，`priority` 較低的在空間不夠時先讓出高度；
    /// 優先順序相同的話，誰該縮小沒有唯一解，版面會不穩定。
    func prefersContentHeight(priority: NSLayoutConstraint.Priority = contentHeightPriority) {
        guard let documentView else { return }
        let fit = heightAnchor.constraint(equalTo: documentView.heightAnchor)
        fit.priority = priority
        fit.isActive = true
    }
}

/// 捲動區的內容由左上角開始排列。
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
