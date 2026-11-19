import XCTest
@testable import Splex

/// statusline 輸入 → `~/.claude/splex-usage.json` 快照的合併與寫入。
final class ClaudeUsageRecorderTests: XCTestCase {
    private var directory: URL!
    private var snapshotURL: URL { directory.appending(path: "splex-usage.json") }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "ClaudeUsageRecorderTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func input(fiveHour: Double? = nil, weekly: Double? = nil, transcript: URL? = nil) -> Data {
        var limits: [String: Any] = [:]
        if let fiveHour { limits["five_hour"] = ["used_percentage": fiveHour, "resets_at": 1_800_010_000] }
        if let weekly { limits["seven_day"] = ["used_percentage": weekly, "resets_at": 1_800_500_000] }
        var object: [String: Any] = ["rate_limits": limits]
        if let transcript { object["transcript_path"] = transcript.path }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    /// 一個 session 的 transcript，修改時間設成 `modified`（代表這個 session 最後一次收到回應的時間）。
    private func transcript(_ name: String, modified: Date) throws -> URL {
        let url = directory.appending(path: "\(name).jsonl")
        try Data().write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return url
    }

    /// 每週額度被手動提前重設：重設時間不變，剛對話過的 session 帶來 0%；很久沒對話的 session 還帶著 100%。
    func testRecordFollowsLatestSessionAfterManualReset() throws {
        try Data(#"{"rate_limits":{"seven_day":{"resets_at":1800500000,"used_percentage":100}},"updated_at":100}"#.utf8)
            .write(to: snapshotURL)
        let active = try transcript("active", modified: now.addingTimeInterval(-5.7))
        let idle = try transcript("idle", modified: now.addingTimeInterval(-3_600))

        XCTAssertTrue(ClaudeUsageRecorder.record(statusLineInput: input(weekly: 0, transcript: active), snapshotURL: snapshotURL, now: now))
        var windows = try XCTUnwrap(ClaudeUsageSnapshot.decode(try Data(contentsOf: snapshotURL), fileDate: .distantPast))
        XCTAssertEqual(windows.weekly?.usedPercent, 0, "舊格式快照換成剛收到的 0%")
        XCTAssertEqual(windows.weekly?.observedAt, now.addingTimeInterval(-6), "收到時間取 transcript 修改時間的整秒")

        XCTAssertFalse(ClaudeUsageRecorder.record(statusLineInput: input(weekly: 100, transcript: idle), snapshotURL: snapshotURL, now: now))
        XCTAssertFalse(ClaudeUsageRecorder.record(statusLineInput: input(weekly: 100), snapshotURL: snapshotURL, now: now),
                       "找不到 transcript 的 session 也蓋不掉")
        windows = try XCTUnwrap(ClaudeUsageSnapshot.decode(try Data(contentsOf: snapshotURL), fileDate: .distantPast))
        XCTAssertEqual(windows.weekly?.usedPercent, 0, "舊 session 的 100% 不會蓋回去")
    }

    func testRecordWritesSnapshot() throws {
        let written = ClaudeUsageRecorder.record(statusLineInput: input(fiveHour: 6, weekly: 28), snapshotURL: snapshotURL, now: now)

        XCTAssertTrue(written)
        let windows = try XCTUnwrap(ClaudeUsageSnapshot.decode(try Data(contentsOf: snapshotURL), fileDate: .distantPast))
        XCTAssertEqual(windows.fiveHour?.usedPercent, 6)
        XCTAssertEqual(windows.weekly?.usedPercent, 28)
        XCTAssertEqual(windows.updatedAt, now)
    }

    func testRecordKeepsFresherNumbers() throws {
        let existing = Data(#"{"rate_limits":{"five_hour":{"resets_at":1800010000,"used_percentage":6},"seven_day":{"resets_at":1800500000,"used_percentage":28}},"updated_at":100}"#.utf8)
        try existing.write(to: snapshotURL)

        let written = ClaudeUsageRecorder.record(statusLineInput: input(weekly: 19), snapshotURL: snapshotURL, now: now)

        XCTAssertFalse(written)
        XCTAssertEqual(try Data(contentsOf: snapshotURL), existing)
    }

    func testRecordIgnoresInvalidInput() {
        let inputs = [Data(), Data("not json".utf8), Data(#"{"rate_limits":{}}"#.utf8), Data(repeating: UInt8(ascii: "x"), count: 1_000_000)]
        for invalid in inputs {
            XCTAssertFalse(ClaudeUsageRecorder.record(statusLineInput: invalid, snapshotURL: snapshotURL, now: now))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotURL.path))
    }

    func testRecordCreatesParentFolder() {
        let nested = directory.appending(path: "a/b/splex-usage.json")

        XCTAssertTrue(ClaudeUsageRecorder.record(statusLineInput: input(fiveHour: 6), snapshotURL: nested, now: now))
        XCTAssertTrue(FileManager.default.fileExists(atPath: nested.path))
    }

    func testSnapshotURLPrefersOverrideThenHome() {
        XCTAssertEqual(
            ClaudeUsageRecorder.snapshotURL(environment: ["SPLEX_CLAUDE_USAGE_FILE": "/tmp/x.json", "HOME": "/h"]).path, "/tmp/x.json")
        XCTAssertEqual(ClaudeUsageRecorder.snapshotURL(environment: ["HOME": "/h"]).path, "/h/.claude/splex-usage.json")
    }
}
