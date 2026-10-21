import XCTest
@testable import Splex

@MainActor
final class ReviewCommentTests: XCTestCase {
    private func header() -> GitDiffRow {
        GitDiffRow(kind: .hunkHeader("@@ -1 +1 @@"), old: nil, new: nil)
    }

    private func context(old: Int, new: Int, _ text: String) -> GitDiffRow {
        GitDiffRow(kind: .context,
                   old: .init(number: old, text: text),
                   new: .init(number: new, text: text))
    }

    private func change(old: (Int, String)? = nil, new: (Int, String)? = nil) -> GitDiffRow {
        GitDiffRow(kind: .change,
                   old: old.map { .init(number: $0.0, text: $0.1) },
                   new: new.map { .init(number: $0.0, text: $0.1) })
    }

    private func assertAnchor(_ anchor: ReviewCommentAnchor?, side: ReviewCommentAnchor.Side,
                              lines: ClosedRange<Int>, quoted: [String],
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(anchor?.side, side, file: file, line: line)
        XCTAssertEqual(anchor?.lines, lines, file: file, line: line)
        XCTAssertEqual(anchor?.quotedCode, quoted, file: file, line: line)
    }

    func testUnifiedAddedLineAnchorsNewSide() {
        let rows = [header(), context(old: 10, new: 10, "a"), change(new: (11, "b"))]
        let anchor = ReviewCommentAnchor(rows: rows, selection: [2], clickedSide: nil)
        assertAnchor(anchor, side: .new, lines: 11...11, quoted: ["b"])
    }

    func testUnifiedDeletedOnlyAnchorsOldSide() {
        let rows = [header(), change(old: (40, "x")), change(old: (41, "y"))]
        let anchor = ReviewCommentAnchor(rows: rows, selection: [1, 2], clickedSide: nil)
        assertAnchor(anchor, side: .old, lines: 40...41, quoted: ["x", "y"])
    }

    func testUnifiedMixedSelectionPrefersNewSide() {
        let rows = [change(old: (5, "x")), change(new: (5, "z"))]
        let anchor = ReviewCommentAnchor(rows: rows, selection: [0, 1], clickedSide: nil)
        assertAnchor(anchor, side: .new, lines: 5...5, quoted: ["z"])
    }

    func testSideBySideRightColumnUsesNewSide() {
        let paired = [change(old: (7, "p"), new: (7, "q"))]
        assertAnchor(ReviewCommentAnchor(rows: paired, selection: [0], clickedSide: .new),
                     side: .new, lines: 7...7, quoted: ["q"])

        let deletionOnly = [change(old: (7, "p"))]
        assertAnchor(ReviewCommentAnchor(rows: deletionOnly, selection: [0], clickedSide: .new),
                     side: .old, lines: 7...7, quoted: ["p"])
    }

    func testSideBySideLeftColumnUsesOldOnlyWithDeletions() {
        let paired = [change(old: (7, "p"), new: (7, "q"))]
        assertAnchor(ReviewCommentAnchor(rows: paired, selection: [0], clickedSide: .old),
                     side: .old, lines: 7...7, quoted: ["p"])

        let unchanged = [context(old: 3, new: 4, "c")]
        assertAnchor(ReviewCommentAnchor(rows: unchanged, selection: [0], clickedSide: .old),
                     side: .new, lines: 4...4, quoted: ["c"])

        let filler = [change(new: (9, "n"))]
        assertAnchor(ReviewCommentAnchor(rows: filler, selection: [0], clickedSide: .old),
                     side: .new, lines: 9...9, quoted: ["n"])
    }

    func testNonContiguousSelectionQuotesTheGap() {
        let rows = [change(new: (20, "a")), change(new: (21, "b")), change(new: (22, "c"))]
        let anchor = ReviewCommentAnchor(rows: rows, selection: [0, 2], clickedSide: nil)
        assertAnchor(anchor, side: .new, lines: 20...22, quoted: ["a", "b", "c"])
    }

    func testHunkHeaderOnlySelectionGivesNil() {
        let rows = [header(), change(new: (1, "a"))]
        XCTAssertNil(ReviewCommentAnchor(rows: rows, selection: [0], clickedSide: nil))
    }

    func testMatchesDetectsShiftedOrChangedCode() throws {
        let original = [context(old: 10, new: 10, "a"), change(new: (11, "b"))]
        let anchor = try XCTUnwrap(ReviewCommentAnchor(rows: original, selection: [1], clickedSide: nil))
        XCTAssertTrue(anchor.matches(original))

        let edited = [context(old: 10, new: 10, "a"), change(new: (11, "B"))]
        XCTAssertFalse(anchor.matches(edited))

        let shifted = [context(old: 10, new: 10, "a"), context(old: 11, new: 11, "x"), change(new: (12, "b"))]
        XCTAssertFalse(anchor.matches(shifted))
    }

    private func makeComment(_ body: String, rows: [GitDiffRow], path: String = "f.swift",
                             id: UUID = UUID()) throws -> ReviewComment {
        let anchor = try XCTUnwrap(ReviewCommentAnchor(rows: rows, selection: [0], clickedSide: nil))
        let change = GitFileChange(status: .modified, path: path, oldPath: nil)
        return ReviewComment(id: id, change: change, anchor: anchor, body: body)
    }

    func testBookSaveReplaceRemoveAndKeepOnly() throws {
        let book = ReviewCommentBook()
        let task1 = TaskID(), task2 = TaskID()
        var notified: [TaskID] = []
        book.onChange = { notified.append($0) }
        let rows = [change(new: (1, "a"))]

        let a = try makeComment("a", rows: rows)
        let b = try makeComment("b", rows: rows)
        book.save(a, for: task1)
        book.save(b, for: task1)
        XCTAssertEqual(book.comments(for: task1).map(\.body), ["a", "b"])

        var editedA = a
        editedA.body = "a'"
        book.save(editedA, for: task1)
        XCTAssertEqual(book.comments(for: task1).map(\.body), ["a'", "b"])

        book.remove(b.id, for: task1)
        XCTAssertEqual(book.comments(for: task1).map(\.body), ["a'"])

        book.save(try makeComment("c", rows: rows), for: task2)
        notified.removeAll()
        book.keepOnly([task2])
        XCTAssertTrue(book.comments(for: task1).isEmpty)
        XCTAssertEqual(book.comments(for: task2).count, 1)
        XCTAssertEqual(notified, [task1])

        notified.removeAll()
        book.clear(task2)
        XCTAssertEqual(notified, [task2])
    }

    func testBookFindsCommentCoveringRow() throws {
        let book = ReviewCommentBook()
        let task = TaskID()
        let rows = [change(new: (10, "a")), change(new: (11, "b")), change(new: (12, "c"))]
        let anchor = try XCTUnwrap(ReviewCommentAnchor(rows: rows, selection: [0, 1, 2], clickedSide: nil))
        let fileChange = GitFileChange(status: .modified, path: "f.swift", oldPath: nil)
        book.save(ReviewComment(change: fileChange, anchor: anchor, body: "x"), for: task)

        XCTAssertNotNil(book.comment(for: task, path: "f.swift", covering: change(new: (11, "b"))))
        XCTAssertNil(book.comment(for: task, path: "g.swift", covering: change(new: (11, "b"))))
        XCTAssertNil(book.comment(for: task, path: "f.swift", covering: change(new: (13, "d"))))
    }
}
