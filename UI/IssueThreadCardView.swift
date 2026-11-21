import AppKit

/// 一個討論串一張卡片（spec 5.1）：開頭的留言在上，回覆由舊到新排在下面，每則內縮 12pt、上方一條細線；
/// 回覆太多時，開頭和回覆之間加一行灰字「還有 N 則較早的回覆」。
/// 能回覆的討論串（`threadID` 不是 nil）底部右側有「回覆」；展開時由詳細內容把回覆框交給
/// `showReplyComposer(_:)`，取代那顆按鈕。
/// 卡片沿用 Inspector 分組卡片的無彩底色與圓角，是 DESIGN.md「內容區不用圓角容器」的例外。
@MainActor
final class IssueThreadCard: NSObject {
    /// 作者、時間怎麼寫與內文怎麼畫由詳細內容提供（內文的 Markdown 與連結處理在那邊）；只在建卡片時用，不保留。
    struct Style {
        let me: GitLabUser?
        let now: Date
        let makeBody: (String) -> NSView
    }

    private static let replyIndent: CGFloat = 12

    let view: InspectorGroupView
    let threadID: String?
    /// 開頭留言的作者，回覆框的語音名稱用（「回覆 小明 開頭的討論串」）。
    let openingAuthor: String
    var onReply: (() -> Void)?
    var onOpenHiddenReplies: (() -> Void)?

    private let footer = NSStackView()
    private var replyRow: NSView?

    init?(thread: IssueThread, style: Style) {
        guard let opening = thread.notes.first else { return nil }
        threadID = thread.id
        openingAuthor = GitLabDisplayText.person(opening.author, me: style.me)

        let content = Self.verticalStack(spacing: Spacing.small)
        // 卡片本身留 8pt，這裡再加 4pt，內文離卡片邊緣 12pt，和 GitLab 的留言框差不多寬鬆。
        content.edgeInsets = NSEdgeInsets(top: Spacing.tight, left: Spacing.tight, bottom: Spacing.tight, right: Spacing.tight)
        let openingMeta = Self.metaText(for: opening, style: style)
        Self.addFilling(Self.noteBlock(opening, meta: openingMeta, style: style), to: content)
        view = InspectorGroupView(content: content)
        super.init()

        if thread.hiddenReplyCount > 0 {
            Self.addFilling(GitLabTextButton(
                title: "還有 \(thread.hiddenReplyCount) 則較早的回覆", action: #selector(openHiddenReplies(_:)),
                target: self, color: .secondaryLabelColor), to: content)
        }
        let replies = thread.notes.dropFirst()
        for reply in replies {
            Self.addFilling(Self.replyBlock(reply, style: style), to: content)
        }
        if thread.id != nil {
            let button = GitLabTextButton(title: "回覆", action: #selector(reply(_:)), target: self)
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            let row = NSStackView(views: [spacer, button])
            replyRow = row
            footer.orientation = .vertical
            footer.alignment = .leading
            Self.addFilling(row, to: footer)
            Self.addFilling(footer, to: content)
        }

        let replyTotal = replies.count + thread.hiddenReplyCount
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        view.setAccessibilityLabel("\(openingMeta.string) 的留言" + (replyTotal > 0 ? "，\(replyTotal) 則回覆" : ""))
    }

    /// 傳入回覆框就放在卡片底部取代「回覆」；nil 換回按鈕。不能回覆的討論串不做事。
    func showReplyComposer(_ composer: IssueComposerView?) {
        guard let replyRow else { return }
        let wanted: NSView = composer ?? replyRow
        guard footer.arrangedSubviews.count != 1 || footer.arrangedSubviews.first !== wanted else { return }
        for view in footer.arrangedSubviews {
            footer.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        Self.addFilling(wanted, to: footer)
    }

    @objc private func reply(_ sender: Any?) { onReply?() }

    @objc private func openHiddenReplies(_ sender: Any?) { onOpenHiddenReplies?() }

    // MARK: - 建畫面

    private static func verticalStack(spacing: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    /// 靠左對齊的垂直 stack 不會自己撐滿寬度；子 View 撐滿（扣掉 stack 的左右內距），換行與分隔線才有正確的寬度。
    private static func addFilling(_ view: NSView, to stack: NSStackView) {
        stack.addArrangedSubview(view)
        let insets = stack.edgeInsets.left + stack.edgeInsets.right
        view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -insets).isActive = true
    }

    /// 作者粗體 · 時間灰字。
    private static func metaText(for note: GitLabNote, style: Style) -> NSAttributedString {
        let meta = NSMutableAttributedString(
            string: GitLabDisplayText.person(note.author, me: style.me),
            attributes: [.font: Typography.textEmphasized, .foregroundColor: NSColor.labelColor])
        meta.append(NSAttributedString(
            string: " · " + GitLabDisplayText.timeAgo(note.createdAt, now: style.now),
            attributes: [.font: Typography.text, .foregroundColor: NSColor.secondaryLabelColor]))
        return meta
    }

    private static func noteBlock(_ note: GitLabNote, meta: NSAttributedString, style: Style) -> NSStackView {
        let block = verticalStack(spacing: Spacing.small)
        addFilling(NSTextField(labelWithAttributedString: meta), to: block)
        addFilling(style.makeBody(note.body), to: block)
        return block
    }

    /// 一則回覆：細線在上，整塊左邊內縮 12pt。
    private static func replyBlock(_ note: GitLabNote, style: Style) -> NSView {
        let separator = NSBox()
        separator.boxType = .separator
        let block = noteBlock(note, meta: metaText(for: note, style: style), style: style)
        block.insertArrangedSubview(separator, at: 0)
        separator.widthAnchor.constraint(equalTo: block.widthAnchor).isActive = true
        block.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(block)
        NSLayoutConstraint.activate([
            block.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: replyIndent),
            block.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            block.topAnchor.constraint(equalTo: container.topAnchor),
            block.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }
}
