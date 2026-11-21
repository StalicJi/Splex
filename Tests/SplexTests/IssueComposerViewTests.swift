import AppKit
import XCTest
@testable import Splex

@MainActor
final class IssueComposerViewTests: XCTestCase {
    private var window: NSWindow!

    private func makeComposer(_ kind: IssueComposerView.Kind, source: IssueSource = .gitLab) -> IssueComposerView {
        let composer = IssueComposerView(kind: kind, source: source)
        composer.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        window = NSWindow(contentRect: composer.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = composer
        composer.layoutSubtreeIfNeeded()
        return composer
    }

    private func commandReturn() -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        )!
    }

    func testPlaceholdersAndButtons() {
        let new = makeComposer(.newComment)
        XCTAssertEqual(new.textView.placeholder, "寫留言…（可用 Markdown，⌘↩ 送出）")
        XCTAssertEqual(new.sendButton.title, "留言")
        XCTAssertNil(new.cancelButton)

        let reply = makeComposer(.reply)
        XCTAssertEqual(reply.textView.placeholder, "回覆這個討論串…（⌘↩ 送出）")
        XCTAssertEqual(reply.sendButton.title, "回覆")
        XCTAssertEqual(reply.cancelButton?.title, "取消")
    }

    func testSendDisabledWhenBlank() {
        let composer = makeComposer(.newComment)
        var sent: [String] = []
        composer.onSend = { sent.append($0) }
        composer.text = "  \n "
        XCTAssertFalse(composer.sendButton.isEnabled)
        composer.text = "嗨"
        XCTAssertTrue(composer.sendButton.isEnabled)
        composer.sendButton.performClick(nil)
        XCTAssertEqual(sent, ["嗨"])

        composer.apply(.idle, canPost: false)
        XCTAssertFalse(composer.sendButton.isEnabled)
        XCTAssertTrue(composer.textView.isEditable)
    }

    func testCommandReturnSendsOnlyWhenFocused() {
        let composer = makeComposer(.newComment)
        var sent: [String] = []
        composer.onSend = { sent.append($0) }
        composer.text = "嗨"
        window.makeFirstResponder(nil)
        XCTAssertFalse(composer.textView.performKeyEquivalent(with: commandReturn()))
        XCTAssertTrue(sent.isEmpty)
        composer.focus()
        XCTAssertTrue(composer.textView.performKeyEquivalent(with: commandReturn()))
        XCTAssertEqual(sent, ["嗨"])
    }

    func testEscapeCallsCancel() {
        let composer = makeComposer(.reply)
        var count = 0
        composer.onCancel = { count += 1 }
        composer.textView.cancelOperation(nil)
        composer.textView.complete(nil)
        XCTAssertEqual(count, 2)
    }

    func testStates() {
        let composer = makeComposer(.newComment)
        var sent: [String] = []
        composer.onSend = { sent.append($0) }
        composer.text = "嗨"

        composer.apply(.sending, canPost: true)
        XCTAssertFalse(composer.textView.isEditable)
        XCTAssertFalse(composer.sendButton.isEnabled)
        XCTAssertEqual(composer.sendButton.title, "送出中…")

        composer.apply(.failed(.forbidden), canPost: true)
        XCTAssertTrue(composer.textView.isEditable)
        XCTAssertEqual(composer.sendButton.title, "留言")
        XCTAssertFalse(composer.statusLine.isHidden)
        XCTAssertEqual(composer.statusLine.stringValue, GitLabError.forbidden.postFailureMessage(for: .gitLab))
        let retry = composer.retryButton
        XCTAssertFalse(retry.isHidden)
        retry.performClick(nil)
        XCTAssertEqual(sent, ["嗨"])

        composer.apply(.uncertain, canPost: true)
        XCTAssertEqual(composer.statusLine.stringValue, "不確定有沒有送出，請先確認上面的留言再決定要不要重試。")

        composer.apply(.idle, canPost: true)
        XCTAssertTrue(composer.statusLine.isHidden)
        XCTAssertTrue(composer.retryButton.isHidden)
    }

    func testHeightGrowsFromThreeToTenLines() {
        let composer = makeComposer(.newComment)
        let empty = composer.scrollView.frame.height
        let line = composer.textView.layoutManager!.defaultLineHeight(for: composer.textView.font!)
        XCTAssertEqual(empty, 3 * line + 2 * composer.textView.textContainerInset.height, accuracy: 1)

        composer.text = (1...20).map { "第 \($0) 行" }.joined(separator: "\n")
        composer.layoutSubtreeIfNeeded()
        XCTAssertEqual(composer.scrollView.frame.height, 10 * line + 2 * composer.textView.textContainerInset.height, accuracy: 1)
        XCTAssertTrue(composer.scrollView.hasVerticalScroller)
        XCTAssertGreaterThan(composer.textView.frame.height, composer.scrollView.contentSize.height)
    }

    func testSettingSameTextKeepsSelection() {
        let composer = makeComposer(.newComment)
        composer.text = "第一行\n第二行"
        composer.textView.setSelectedRange(NSRange(location: 2, length: 0))
        composer.text = "第一行\n第二行"
        XCTAssertEqual(composer.textView.selectedRange(), NSRange(location: 2, length: 0))
        composer.text = "換掉了"
        XCTAssertEqual(composer.textView.selectedRange(), NSRange(location: 3, length: 0))
    }

    /// 注音組字中，字還沒確定、不會觸發 textDidChange，草稿裡只有已確定的字；畫面寫回同一份草稿時不能把組字蓋掉。
    private func startComposing(_ composer: IssueComposerView) {
        composer.focus()
        composer.textView.insertText("你", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.textView.setMarkedText("ㄏㄠˇ", selectedRange: NSRange(location: 3, length: 0),
                                        replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func testWritingBackSameDraftKeepsMarkedText() {
        let composer = makeComposer(.reply)
        startComposing(composer)
        XCTAssertTrue(composer.textView.hasMarkedText())

        composer.text = "你"
        XCTAssertTrue(composer.textView.hasMarkedText(), "組字還在")
        XCTAssertEqual(composer.textView.string, "你ㄏㄠˇ")

        composer.text = "換掉了"
        XCTAssertFalse(composer.textView.hasMarkedText(), "內容不同時照常覆蓋")
        XCTAssertEqual(composer.textView.string, "換掉了")
    }

    func testCommandReturnWhileComposingIsLeftToTheInputMethod() {
        let composer = makeComposer(.newComment)
        var sent: [String] = []
        composer.onSend = { sent.append($0) }
        startComposing(composer)
        XCTAssertTrue(composer.textView.performKeyEquivalent(with: commandReturn()), "吃掉 ⌘↩，不讓選單開瀏覽器")
        XCTAssertTrue(sent.isEmpty, "不送出還沒確定的注音")
        XCTAssertTrue(composer.textView.hasMarkedText())

        composer.textView.insertText("好", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(composer.textView.performKeyEquivalent(with: commandReturn()))
        XCTAssertEqual(sent, ["你好"])
    }
}
