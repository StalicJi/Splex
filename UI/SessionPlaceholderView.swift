import AppKit

/// Session 尚未啟動或已結束時，在 Pane 位置顯示的提示與「重新啟動」按鈕。
/// 重新開啟 App 後還原的版面也會先顯示這個畫面，由使用者決定是否重新啟動。
@MainActor
final class SessionPlaceholderView: NSView {
    var onRestart: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var restartButton = NSButton(title: "重新啟動", target: self, action: #selector(restart))

    /// 與終端機主題一致的背景色；nil 表示沿用系統顏色。
    /// 文字與按鈕的深淺依背景亮度決定，主題與系統外觀不同時（例如深色主題配淺色系統）才看得清楚。
    var paneBackground: NSColor? {
        didSet {
            appearance = paneBackground.flatMap { NSAppearance(named: $0.isDark ? .darkAqua : .aqua) }
            applyBackground()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        applyBackground()

        titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize + 1, weight: .semibold)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .center
        restartButton.bezelStyle = .rounded

        let stack = NSStackView(views: [titleLabel, detailLabel, restartButton])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SessionPlaceholderView 不支援從 Interface Builder 建立")
    }

    func update(metadata: SessionMetadata?) {
        titleLabel.stringValue = Self.title(for: metadata?.state)
        var details: [String] = []
        if let directory = metadata?.lastWorkingDirectory ?? metadata?.configuration.workingDirectory {
            details.append("上次目錄：\((directory as NSString).abbreviatingWithTildeInPath)")
            if !WorkspaceManager.isExistingDirectory(directory) {
                details.append("這個目錄已不存在，重新啟動時會改用 Workspace 目錄或家目錄。")
            }
        }
        if let reason = metadata?.failureReason {
            details.append("原因：\(reason)")
        }
        detailLabel.stringValue = details.joined(separator: "\n")
        detailLabel.isHidden = details.isEmpty
    }

    private static func title(for state: SessionState?) -> String {
        switch state {
        case .failed: "終端機啟動失敗"
        case .exited: "終端機已結束"
        case .created, .starting, .running, .terminated, nil: "終端機未執行"
        }
    }

    @objc private func restart() {
        onRestart?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackground()
    }

    private func applyBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (paneBackground ?? .textBackgroundColor).cgColor
        }
    }
}

private extension NSColor {
    /// 以相對亮度判斷是否為深色背景。
    var isDark: Bool {
        guard let rgb = usingColorSpace(.sRGB) else { return false }
        let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
        return luminance < 0.5
    }
}
