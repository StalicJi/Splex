import XCTest
@testable import Splex

/// 逐次讀取持續變長的 JSONL：只回傳新增的完整行、檔案被重寫時從頭讀。
final class TranscriptFollowerTests: XCTestCase {
    private var directory: URL!
    private var file: URL { directory.appendingPathComponent("transcript.jsonl") }

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("SplexTranscript-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    func testReturnsOnlyAppendedCompleteLines() throws {
        try write("a\nb\n")
        var follower = TranscriptFollower(url: file)
        XCTAssertEqual(follower.newLines().map(text), ["a", "b"])
        try append("c")
        XCTAssertEqual(follower.newLines(), [], "沒有換行的最後一行留到下次")
        try append("\nd\n")
        XCTAssertEqual(follower.newLines().map(text), ["c", "d"])
    }

    func testRestartsWhenFileShrinks() throws {
        try write("a\nb\n")
        var follower = TranscriptFollower(url: file)
        _ = follower.newLines()
        try write("x\n")
        XCTAssertEqual(follower.newLines().map(text), ["x"])
    }

    func testMissingFileReturnsNothing() {
        var follower = TranscriptFollower(url: directory.appendingPathComponent("none.jsonl"))
        XCTAssertEqual(follower.newLines(), [])
    }

    // MARK: - 輔助

    private func write(_ content: String) throws {
        try content.write(to: file, atomically: false, encoding: .utf8)
    }

    private func append(_ content: String) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(content.utf8))
    }

    private func text(_ line: Data) -> String {
        String(decoding: line, as: UTF8.self)
    }
}
