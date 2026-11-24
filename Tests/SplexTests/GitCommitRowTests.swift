import AppKit
import XCTest
@testable import Splex

/// commit 列：refs 最多顯示一個，標題不會被擠掉；作者與時間每一列上下對齊。
@MainActor
final class GitCommitRowTests: XCTestCase {
    private func commit(_ index: Int, author: String = "Cary", subject: String, refs: [GitDecoration] = []) -> GitCommit {
        GitCommit(sha: String(format: "%040x", index + 1), parents: [], authorName: author, authorEmail: "c@x",
                  authorDate: Date(timeIntervalSince1970: 1_760_000_000), decorations: refs, subject: subject)
    }

    private let refs = [
        GitDecoration(name: "main", kind: .localBranch, isHead: true),
        GitDecoration(name: "1.44.0", kind: .tag, isHead: false),
        GitDecoration(name: "origin/main", kind: .remoteBranch, isHead: false),
    ]

    private func rows(of commits: [GitCommit], width: CGFloat = 440) throws -> [NSView] {
        let list = GitCommitListView()
        list.scrollView.frame = NSRect(x: 0, y: 0, width: width, height: 400)
        list.setCommits(commits)
        list.scrollView.layoutSubtreeIfNeeded()
        // 第 0 列是日期標題。
        return try commits.indices.map { index in
            let row = try XCTUnwrap(list.table.view(atColumn: 0, row: index + 1, makeIfNecessary: true))
            row.layoutSubtreeIfNeeded()
            return row
        }
    }

    private func label(_ text: String, in row: NSView) throws -> NSRect {
        let field = try XCTUnwrap(descendants(of: NSTextField.self, in: row).first { $0.stringValue == text }, text)
        return row.convert(field.alignmentRect(forFrame: field.frame), from: field.superview)
    }

    func testOnlyFirstRefIsShownAndRestAreCounted() throws {
        let row = try rows(of: [commit(0, subject: "Merge branch 'Feat/sandimen-bms-gateway' into main", refs: refs)])[0]
        XCTAssertEqual(descendants(of: GitRefButton.self, in: row).map(\.title), ["⎇ main"])
        let more = try XCTUnwrap(descendants(of: NSTextField.self, in: row).first { $0.stringValue == "+2" })
        XCTAssertEqual(more.toolTip, "tag: 1.44.0\norigin/main")
        XCTAssertEqual(row.accessibilityLabel()?.hasPrefix("main、1.44.0、origin/main："), true, "VoiceOver 仍念完整清單")
        let subject = try XCTUnwrap((row as? NSTableCellView)?.textField)
        XCTAssertGreaterThan(subject.frame.width, 80, "標題看得到內容")
    }

    func testSingleRefHasNoCounter() throws {
        let row = try rows(of: [commit(0, subject: "x", refs: [refs[0]])])[0]
        XCTAssertNil(descendants(of: NSTextField.self, in: row).first { $0.stringValue.hasPrefix("+") })
    }

    /// 標題長短不同，作者欄都從同一個位置開始、寬 80pt。
    func testAuthorColumnLinesUp() throws {
        let long = String(repeating: "很長的標題 ", count: 30)
        let views = try rows(of: [
            commit(0, subject: long, refs: refs), commit(1, subject: "短"), commit(2, subject: long),
            commit(3, author: "StalicJi", subject: long),
        ])
        let authors = try zip(views, ["Cary", "Cary", "Cary", "StalicJi"]).map { try label($1, in: $0) }
        for author in authors {
            XCTAssertEqual(author.minX, authors[0].minX, accuracy: 0.5)
            XCTAssertEqual(author.width, GitCommitListView.authorColumnWidth, accuracy: 0.5)
        }
    }

    /// 最窄的 240pt 放不下時作者可以縮，但列寬不會超出清單，時間還在。
    func testNarrowColumnKeepsTimeVisible() throws {
        // 卡片 228pt 是主視窗最窄時的實際寬度。
        for ref in [refs, [refs[2]], [GitDecoration(name: "Feat/a-very-long-branch-name", kind: .localBranch, isHead: false)]] {
            let row = try rows(of: [commit(0, subject: "Merge branch into main", refs: ref)], width: 228)[0]
            let time = try XCTUnwrap(descendants(of: NSTextField.self, in: row).first { $0.stringValue.contains(":") && $0.stringValue.count == 5 })
            let frame = time.convert(time.bounds, to: row)
            XCTAssertGreaterThanOrEqual(frame.width, time.intrinsicContentSize.width - 0.5, "\(ref.map(\.name))")
            XCTAssertLessThanOrEqual(frame.maxX, row.bounds.maxX + 0.5)
        }
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }
}
