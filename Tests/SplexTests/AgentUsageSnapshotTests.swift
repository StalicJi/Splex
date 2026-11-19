import XCTest
@testable import Splex

final class AgentUsageSnapshotTests: XCTestCase {
    func testDecodeReadsSnapshotAndStatusLineInput() throws {
        let snapshot = #"{"updated_at":1792230970,"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1792240000}}}"#
        let decoded = try XCTUnwrap(ClaudeUsageSnapshot.decode(Data(snapshot.utf8), fileDate: .distantPast))
        XCTAssertEqual(decoded.fiveHour?.usedPercent, 23.5)
        XCTAssertNil(decoded.weekly)
        XCTAssertEqual(decoded.updatedAt, Date(timeIntervalSince1970: 1_792_230_970))

        let statusLine = #"{"session_id":"x","rate_limits":{"seven_day":{"used_percentage":41,"resets_at":1792800000}}}"#
        let fromStdin = try XCTUnwrap(ClaudeUsageSnapshot.decode(Data(statusLine.utf8), fileDate: Date(timeIntervalSince1970: 5)))
        XCTAssertEqual(fromStdin.weekly?.usedPercent, 41)
        XCTAssertEqual(fromStdin.updatedAt, Date(timeIntervalSince1970: 5))

        XCTAssertNil(ClaudeUsageSnapshot.decode(Data(#"{"rate_limits":{}}"#.utf8), fileDate: .distantPast))
        XCTAssertNil(ClaudeUsageSnapshot.decode(Data("not json".utf8), fileDate: .distantPast))
    }

    func testEncodeRoundTrips() throws {
        let windows = AgentUsageWindows(
            fiveHour: AgentUsageWindow(usedPercent: 12.5, resetsAt: Date(timeIntervalSince1970: 1_792_240_000)),
            weekly: nil,
            updatedAt: Date(timeIntervalSince1970: 1_792_230_970))
        let data = ClaudeUsageSnapshot.encode(windows)
        XCTAssertEqual(ClaudeUsageSnapshot.decode(data, fileDate: .distantPast), windows)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("seven_day"))
    }

    func testEncodeRoundTripsObservedAt() throws {
        let windows = AgentUsageWindows(
            fiveHour: nil,
            weekly: AgentUsageWindow(usedPercent: 0, resetsAt: Date(timeIntervalSince1970: 1_792_800_000),
                                     observedAt: Date(timeIntervalSince1970: 1_792_230_000)),
            updatedAt: Date(timeIntervalSince1970: 1_792_230_970))
        let data = ClaudeUsageSnapshot.encode(windows)
        XCTAssertEqual(ClaudeUsageSnapshot.decode(data, fileDate: .distantPast), windows)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(#""observed_at":1792230000"#))
    }

    func testStatusLineInputTakesObservedAtFromTranscript() throws {
        let transcript = FileManager.default.temporaryDirectory.appending(path: "AgentUsageSnapshotTests-\(UUID().uuidString).jsonl")
        try Data().write(to: transcript)
        defer { try? FileManager.default.removeItem(at: transcript) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_792_230_000.8)], ofItemAtPath: transcript.path)
        func statusLine(transcriptPath: String) -> Data {
            Data(#"{"transcript_path":"\#(transcriptPath)","rate_limits":{"seven_day":{"used_percentage":3,"resets_at":1792800000}}}"#.utf8)
        }

        let decoded = try XCTUnwrap(ClaudeUsageSnapshot.decodeStatusLineInput(statusLine(transcriptPath: transcript.path), now: Date(timeIntervalSince1970: 5)))
        XCTAssertEqual(decoded.weekly?.observedAt, Date(timeIntervalSince1970: 1_792_230_000), "取到整秒")
        XCTAssertEqual(decoded.updatedAt, Date(timeIntervalSince1970: 5))

        let missing = try XCTUnwrap(ClaudeUsageSnapshot.decodeStatusLineInput(statusLine(transcriptPath: "/nonexistent/x.jsonl"), now: Date()))
        XCTAssertNil(missing.weekly?.observedAt, "找不到 transcript 時不標")
    }

    func testWindowsKeepingFresher() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func windows(five: Double, fiveReset: TimeInterval, week: Double, weekReset: TimeInterval, at updated: TimeInterval) -> AgentUsageWindows {
            AgentUsageWindows(
                fiveHour: AgentUsageWindow(usedPercent: five, resetsAt: now.addingTimeInterval(fiveReset)),
                weekly: AgentUsageWindow(usedPercent: week, resetsAt: now.addingTimeInterval(weekReset)),
                updatedAt: now.addingTimeInterval(updated))
        }
        let kept = windows(five: 80, fiveReset: 3_600, week: 50, weekReset: 86_400, at: 100)

        // 同一個區間讀到較低的用量：保留手上的，更新時間不動。
        let older = windows(five: 60, fiveReset: 3_600, week: 40, weekReset: 86_400, at: 200)
        XCTAssertEqual(older.keepingFresher(than: kept), kept)

        // 區間已重設（重設時間較晚）：採用新的，更新時間取較晚。
        let reset = windows(five: 5, fiveReset: 3_600 + 5 * 3_600, week: 40, weekReset: 86_400, at: 300)
        let merged = reset.keepingFresher(than: kept)
        XCTAssertEqual(merged.fiveHour?.usedPercent, 5)
        XCTAssertEqual(merged.weekly?.usedPercent, 50)
        XCTAssertEqual(merged.updatedAt, now.addingTimeInterval(300))

        // 沒有手上的數字：原樣回傳。
        XCTAssertEqual(older.keepingFresher(than: nil), older)
    }
}
