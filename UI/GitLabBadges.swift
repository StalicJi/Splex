import AppKit

/// 單號後面的小膠囊共用外觀：固定高 16pt、全圓角、底色固定（深淺色相同）。
@MainActor
class GitLabPillView: NSView {
    static let height: CGFloat = 16

    let label: NSTextField

    init(text: String, font: NSFont, textColor: NSColor, fill: NSColor, minimumWidth: CGFloat, horizontalPadding: CGFloat) {
        label = NSTextField(labelWithString: text)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = fill.cgColor
        layer?.cornerRadius = Self.height / 2
        label.font = font
        label.textColor = textColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            widthAnchor.constraint(greaterThanOrEqualToConstant: minimumWidth),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: horizontalPadding),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -horizontalPadding),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabPillView 不支援從 Interface Builder 建立")
    }
}

/// 已關閉的單的「Closed」藍底膠囊。表示單的狀態，不是終端機狀態，所以不經 `StatusBadge`；深淺色相同。
@MainActor
final class GitLabClosedBadge: GitLabPillView {
    static let fill = NSColor(srgbRed: 0.55, green: 0.71, blue: 0.94, alpha: 1)
    static let textColor = NSColor(srgbRed: 0.07, green: 0.16, blue: 0.33, alpha: 1)

    init() {
        super.init(text: "Closed", font: Typography.text, textColor: Self.textColor, fill: Self.fill,
                   minimumWidth: 0, horizontalPadding: 6)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabClosedBadge 不支援從 Interface Builder 建立")
    }
}

/// 未讀留言數的紅圈（超過 99 寫「99+」）；多位數時變成膠囊。
@MainActor
final class GitLabUnreadBadge: GitLabPillView {
    static let maximumShownCount = 99

    static func text(forCount count: Int) -> String {
        count > maximumShownCount ? "\(maximumShownCount)+" : String(count)
    }

    init(count: Int) {
        super.init(text: Self.text(forCount: count),
                   font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
                   textColor: .white, fill: .systemRed, minimumWidth: GitLabPillView.height, horizontalPadding: 4)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabUnreadBadge 不支援從 Interface Builder 建立")
    }
}
