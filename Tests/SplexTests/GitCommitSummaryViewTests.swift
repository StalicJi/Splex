import AppKit
import XCTest
@testable import Splex

/// Commit 摘要的翻譯：用假翻譯器，不呼叫系統的 Translation framework。
@MainActor
final class GitCommitSummaryViewTests: XCTestCase {
    private let detail = GitCommitDetail(
        commit: GitCommit(sha: String(repeating: "c", count: 40), parents: [], authorName: "W", authorEmail: "w@x",
                          authorDate: Date(timeIntervalSince1970: 1_760_000_000), decorations: [],
                          subject: "Feat(Views): Add translation"),
        message: "Feat(Views): Add translation\n\n1. First line.\n\n2. Second line.\n\nCo-Authored-By: A <a@b.c>",
        changes: [])

    func testTranslateShowsTranslationAndTogglesBackToOriginal() throws {
        let translator = FakeTranslator()
        let summary = GitCommitSummaryView(translator: translator)
        summary.show(detail)
        let button = try XCTUnwrap(button(titled: "翻譯", in: summary))

        button.performClick(nil)
        XCTAssertEqual(button.title, "翻譯中…")
        XCTAssertFalse(button.isEnabled)
        waitUntil("顯示譯文") { self.texts(in: summary).contains("譯：Feat(Views): Add translation") }
        XCTAssertEqual(translator.requests, [["Feat(Views): Add translation", "1. First line.", "2. Second line."]],
                       "標題與內文逐行翻譯，空行與 trailer 不翻")
        XCTAssertTrue(texts(in: summary).contains("譯：1. First line.\n\n譯：2. Second line.\n\nCo-Authored-By: A <a@b.c>"),
                      "譯文照原本的行排回去")
        XCTAssertEqual(button.title, "顯示原文")

        button.performClick(nil)
        XCTAssertTrue(texts(in: summary).contains("Feat(Views): Add translation"))
        XCTAssertEqual(button.title, "翻譯")
        button.performClick(nil)
        XCTAssertEqual(translator.requests.count, 1, "切回譯文不重複翻譯")
    }

    func testShowingAnotherCommitResetsToOriginal() throws {
        let summary = GitCommitSummaryView(translator: FakeTranslator())
        summary.show(detail)
        let button = try XCTUnwrap(button(titled: "翻譯", in: summary))
        button.performClick(nil)
        waitUntil("顯示譯文") { button.title == "顯示原文" }

        summary.show(detail)
        XCTAssertEqual(button.title, "翻譯")
        XCTAssertTrue(texts(in: summary).contains("Feat(Views): Add translation"))
    }

    func testTranslationFailureShowsMessage() throws {
        let translator = FakeTranslator()
        translator.error = NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "不支援的語言"])
        let summary = GitCommitSummaryView(translator: translator)
        summary.show(detail)
        try XCTUnwrap(button(titled: "翻譯", in: summary)).performClick(nil)
        waitUntil("顯示錯誤") { self.texts(in: summary).contains("無法翻譯：不支援的語言") }
    }

    func testNoTranslatorHidesButton() {
        let summary = GitCommitSummaryView(translator: nil)
        summary.show(detail)
        XCTAssertNil(button(titled: "翻譯", in: summary))
    }

    // MARK: - 輔助

    private func button(titled title: String, in summary: GitCommitSummaryView) -> NSButton? {
        (descendants(of: NSButton.self, in: summary.view) + summary.headerButtons.compactMap { $0 as? NSButton })
            .first { $0.title == title }
    }

    private func texts(in summary: GitCommitSummaryView) -> [String] {
        descendants(of: NSTextField.self, in: summary.view).map(\.stringValue)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView) -> [View] {
        root.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }
}

@MainActor
private final class FakeTranslator: GitTextTranslator {
    let hostView = NSView()
    var requests: [[String]] = []
    var error: Error?

    func translate(_ texts: [String]) async throws -> [String] {
        requests.append(texts)
        if let error { throw error }
        return texts.map { "譯：\($0)" }
    }
}
