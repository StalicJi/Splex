import AppKit

/// Git 歷史檢視共用的小元件：只保留最新結果的請求、唯讀文字面板、ref 標籤與 diff 上色。

/// 同一個區塊一次只有一個進行中的查詢：開始新的查詢就取消舊的，舊的結果回來也不會套用。
/// 快速連按上下鍵換 commit 時，畫面只會顯示最後選取的那一筆。
@MainActor
final class LatestRequest {
    private var task: Task<Void, Never>?

    func start<Value: Sendable>(
        _ operation: @escaping @Sendable () async throws -> Value,
        completion: @escaping @MainActor (Result<Value, Error>) -> Void
    ) {
        task?.cancel()
        task = Task { @MainActor in
            let result: Result<Value, Error>
            do {
                result = .success(try await operation())
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled else { return }
            completion(result)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

@MainActor
enum GitStyle {
    static let code = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let codeBold = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
    static let rowHeight: CGFloat = 22

    static func color(for status: GitFileChange.Status) -> NSColor {
        switch status {
        case .added: .systemGreen
        case .deleted: .systemRed
        case .renamed, .copied: .systemBlue
        case .modified, .typeChanged, .other: .systemOrange
        }
    }

    /// 錯誤的說明文字；整頁錯誤與區塊錯誤共用。
    static func message(for error: Error) -> String {
        switch error as? GitError {
        case .notARepository: "這個目錄不是 Git repository。"
        case .gitNotFound(let detail): "找不到 git。\n\(detail)"
        case .commandFailed(let stderr): "無法讀取：\(stderr.components(separatedBy: "\n").first ?? stderr)"
        case nil: "無法讀取：\(error.localizedDescription)"
        }
    }
}

/// 唯讀、可選取文字的捲動面板。`wraps` 為 false 時不換行，用於 diff 與程式碼。
@MainActor
final class GitTextPane {
    let scrollView: NSScrollView
    let textView: NSTextView

    init(wraps: Bool) {
        scrollView = NSTextView.scrollableTextView()
        textView = scrollView.documentView as! NSTextView
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: Spacing.gutter, height: Spacing.small)
        textView.isAutomaticLinkDetectionEnabled = false
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        if !wraps {
            textView.isHorizontallyResizable = true
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            textView.textContainer?.widthTracksTextView = false
            textView.textContainer?.containerSize = NSSize(
                width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            scrollView.hasHorizontalScroller = true
        }
    }

    func show(_ text: NSAttributedString) {
        textView.textStorage?.setAttributedString(text)
        textView.scroll(.zero)
    }

    /// 讀取中、沒有內容或錯誤時的說明文字。
    func showMessage(_ message: String) {
        show(NSAttributedString(string: message, attributes: [
            .font: Typography.text, .foregroundColor: NSColor.secondaryLabelColor,
        ]))
    }
}

/// commit 上的分支／tag 標籤。顏色在 `updateLayer` 時解析，切換淺色／深色外觀時會跟著更新。
@MainActor
final class GitBadgeView: NSView {
    private let label: NSTextField
    private let fillColor: NSColor

    init(_ decoration: GitDecoration) {
        let textColor: NSColor
        switch (decoration.kind, decoration.isHead) {
        case (.localBranch, true), (.detachedHead, _):
            fillColor = .controlAccentColor
            textColor = .white
        case (.localBranch, false):
            fillColor = NSColor.controlAccentColor.withAlphaComponent(0.22)
            textColor = .labelColor
        case (.remoteBranch, _):
            fillColor = NSColor.systemGray.withAlphaComponent(0.28)
            textColor = .labelColor
        case (.tag, _):
            fillColor = NSColor.systemYellow.withAlphaComponent(0.3)
            textColor = .labelColor
        }
        let prefix = decoration.isHead && decoration.kind == .localBranch ? "✓ " : ""
        label = NSTextField(labelWithString: prefix + decoration.name)
        super.init(frame: .zero)
        label.textColor = textColor
        label.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        wantsLayer = true
        layer?.cornerRadius = 4
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 220),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitBadgeView 不支援從 Interface Builder 建立")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fillColor.cgColor
        }
    }
}

/// 把 diff 轉成上色的文字：新增行綠底、刪除行紅底、hunk 標頭藍字、檔案標頭次要文字色。
@MainActor
enum GitDiffRenderer {
    static func attributedString(for diff: GitDiff) -> NSAttributedString {
        let result = NSMutableAttributedString()
        if diff.isBinary {
            result.append(note("二進位檔案，不顯示差異。"))
            return result
        }
        for line in diff.lines {
            result.append(NSAttributedString(string: line.text + "\n", attributes: attributes(for: line.kind)))
        }
        if diff.isTruncated {
            result.append(note("\n— diff 過大，已截斷，只顯示前段。"))
        }
        if diff.lines.isEmpty {
            result.append(note("沒有內容差異（可能只變更了檔案權限）。"))
        }
        return result
    }

    private static func attributes(for kind: GitDiffLine.Kind) -> [NSAttributedString.Key: Any] {
        switch kind {
        case .fileHeader:
            [.font: GitStyle.codeBold, .foregroundColor: NSColor.secondaryLabelColor]
        case .hunkHeader:
            [.font: GitStyle.code, .foregroundColor: NSColor.systemBlue,
             .backgroundColor: NSColor.systemBlue.withAlphaComponent(0.08)]
        case .addition:
            [.font: GitStyle.code, .foregroundColor: NSColor.labelColor,
             .backgroundColor: NSColor.systemGreen.withAlphaComponent(0.18)]
        case .deletion:
            [.font: GitStyle.code, .foregroundColor: NSColor.labelColor,
             .backgroundColor: NSColor.systemRed.withAlphaComponent(0.18)]
        case .context:
            [.font: GitStyle.code, .foregroundColor: NSColor.labelColor]
        }
    }

    static func note(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: Typography.text, .foregroundColor: NSColor.secondaryLabelColor,
        ])
    }
}

/// 變更檔案清單的一列：狀態字母＋路徑。Commit 分頁與 Changes 分頁共用同一種外觀。
@MainActor
func gitFileChangeTitle(_ change: GitFileChange) -> NSAttributedString {
    let title = NSMutableAttributedString(string: change.status.letter + "  ", attributes: [
        .font: Typography.token, .foregroundColor: GitStyle.color(for: change.status),
    ])
    let path = change.oldPath.map { "\($0) → \(change.path)" } ?? change.path
    title.append(NSAttributedString(string: path, attributes: [
        .font: Typography.text, .foregroundColor: NSColor.labelColor,
    ]))
    return title
}

/// 清單與詳情之間可拖曳的水平分隔線。拖曳時回報垂直位移（往下為正），由呼叫端調整高度。
/// 不用 NSSplitView：它在 Auto Layout 中會自動轉換子 View 的排版方式，巢狀時位置與實際內容對不上。
@MainActor
final class GitDividerView: NSView {
    static let thickness: CGFloat = 5

    var onDrag: ((CGFloat) -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: (bounds.height - 1) / 2, width: bounds.width, height: 1).fill()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeUpDown)
    }

    override func mouseDragged(with event: NSEvent) {
        onDrag?(event.deltaY)
    }
}

/// 左側固定寬度的清單＋細分隔線＋右側內容（Changes 與 File Tree 共用）。
/// 不用巢狀 NSSplitView：它會自動轉成 Auto Layout，並把外層的 Git 歷史畫面壓窄。
@MainActor
func layoutSideBySide(in container: NSView, leading: NSView, trailing: NSView, leadingWidth: CGFloat = 280) {
    let divider = NSBox()
    divider.boxType = .separator
    // NSBox 預設 hugging 750，比視窗維持大小的優先權高；被拉滿高度時會把整個視窗縮矮。
    divider.setContentHuggingPriority(.defaultLow, for: .vertical)
    for subview in [leading, divider, trailing] {
        subview.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(subview)
    }
    NSLayoutConstraint.activate([
        leading.topAnchor.constraint(equalTo: container.topAnchor),
        leading.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        leading.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        leading.widthAnchor.constraint(equalToConstant: leadingWidth),
        divider.topAnchor.constraint(equalTo: container.topAnchor),
        divider.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        divider.leadingAnchor.constraint(equalTo: leading.trailingAnchor),
        divider.widthAnchor.constraint(equalToConstant: 1),
        trailing.topAnchor.constraint(equalTo: container.topAnchor),
        trailing.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        trailing.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
        trailing.trailingAnchor.constraint(equalTo: container.trailingAnchor),
    ])
}
