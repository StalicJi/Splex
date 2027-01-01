import Darwin
import os
import XCTest
@testable import Splex

@MainActor
final class BotLiveDiscussionTests: XCTestCase {
    func testRealClaudeAndCodexReadTwoNonGitProjects() async throws {
        guard ProcessInfo.processInfo.environment["SPLEX_BOT_LIVE"] == "1" else {
            throw XCTSkip("SPLEX_BOT_LIVE 未啟用。")
        }
        let fixture = try BotDiscussionFixture()
        let starts = OSAllocatedUnfairLock(initialState: 0)
        let groups = OSAllocatedUnfairLock(initialState: Set<pid_t>())
        let signals = ProcessGroupSignals(send: { pid, signal in
            groups.withLock { _ = $0.insert(pid) }
            ProcessGroupSignals.system.send(pid, signal)
        }, hasLiveMembers: ProcessGroupSignals.system.hasLiveMembers)
        let discussion = fixture.makeDiscussion(center: fixture.center, runner: {
            CappedLiveDiscussionRunner(runner: BotTurnRunner(temporaryRoot: fixture.directory.url, group: signals),
                                       starts: starts, maximumStarts: 2)
        })
        defer { stopLiveDiscussionAndWait(discussion) }
        let claude = try fixture.bot("甲助理", agent: .claude)
        let codex = try fixture.bot("乙助理", agent: .codex)
        let group = try discussion.create(name: "合成規格", members: [claude.id, codex.id], hostID: claude.id)
        let examples = ["山雀三號", "海豚四號"]
        for (member, example) in zip(group.members, examples) {
            let notes = URL(fileURLWithPath: member.projectRoot).appendingPathComponent("notes.md")
            try Data(example.utf8).write(to: notes)
        }
        for (index, message) in ["讀取你專案的 notes.md，將整行填入 reply，next 填 null。",
                                 "@乙助理 將甲助理前一則回答與你專案 notes.md 的內容合成一句放入 reply，next 填 null。"].enumerated() {
            try discussion.send(message, in: group.id)
            let deadline = ContinuousClock.now + .seconds(120)
            while discussion.state(group.id) == .answering, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            let last = try XCTUnwrap(discussion.messages(group.id).last)
            guard last.state == .completed, let reply = last.reply else {
                let note = botLiveFailureNote(last.note)
                return XCTFail("第 \(index + 1) 輪未完成，狀態 \(last.state.rawValue)。\n\(note)")
            }
            for text in examples.prefix(index + 1) { XCTAssertTrue(reply.contains(text), text) }
        }
        for (member, example) in zip(group.members, examples) {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: member.projectRoot), ["notes.md"])
            XCTAssertEqual(try String(contentsOfFile: member.projectRoot + "/notes.md", encoding: .utf8), example)
        }
        let cleaned = groups.withLock { $0 }
        XCTAssertFalse(cleaned.isEmpty)
        XCTAssertTrue(cleaned.allSatisfy { !signals.hasLiveMembers($0) && kill($0, 0) == -1 })
    }
}

extension BotDiscussionTests {
    func testRealRunnerUsesOnlyIsolatedFakeExecutablesForBothAgents() async throws {
        let f = try BotDiscussionFixture()
        let bin = f.directory.url.appendingPathComponent("fake-bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        try f.directory.executable(bin.appendingPathComponent("claude"), #"""
        #!/bin/sh
        [ "$(basename "$PWD")" = '甲的專案' ] || exit 1
        if grep -q '請自動交接'; then
          next='{"to":"乙","message":"請核對甲的規格"}'
        else
          next=null
        fi
        printf '%s\n' '{"type":"system","subtype":"init","tools":["Read","Glob","Grep","StructuredOutput"]}' \
          "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"structured_output\":{\"reply\":\"模擬甲的規格\",\"remember\":\"\",\"next\":$next}}"
        """#)
        try f.directory.executable(bin.appendingPathComponent("codex"), #"""
        #!/bin/sh
        [ "$(basename "$PWD")" = '乙的專案' ] || exit 1
        grep -q '模擬甲的規格' || exit 1
        printf '%s\n' '{"type":"item.completed","item":{"type":"agent_message","text":"{\"reply\":\"模擬乙整理兩份規格\",\"remember\":\"\",\"next\":null}"}}' \
          '{"type":"turn.completed"}'
        """#)
        let discussion = f.makeDiscussion(center: f.center, runner: {
            BotTurnRunner(environment: .init(home: f.directory.url, inheritedPath: bin.path), temporaryRoot: f.directory.url)
        })
        let group = try discussion.create(name: "模擬兩個執行檔", members: [f.bot("甲").id, f.bot("乙", agent: .codex).id],
                                          hostID: f.center.bots.first?.id)
        for (text, expected) in [("規格", "模擬甲的規格"), ("@乙 規格", "模擬乙整理兩份規格")] {
            try discussion.send(text, in: group.id)
            try await f.wait { discussion.state(group.id) != .answering }
            let last = discussion.messages(group.id).last
            XCTAssertEqual(last?.state, .completed, last?.note ?? "")
            XCTAssertEqual(last?.reply, expected)
        }
        try discussion.send("請自動交接", in: group.id)
        try await f.wait { discussion.state(group.id) != .answering }
        XCTAssertEqual(discussion.messages(group.id).count, 4)
        XCTAssertEqual(discussion.messages(group.id).last?.sender.name, "甲")
        XCTAssertEqual(discussion.messages(group.id).last?.reply, "模擬乙整理兩份規格")
    }
}

@MainActor
func stopLiveDiscussionAndWait(_ discussion: BotDiscussionCoordinator) {
    let deadline = DispatchTime.now() + BotTurnRunner.terminationWait
    for cleanup in discussion.requestTerminationStops() { _ = cleanup.wait(timeout: deadline) }
}

func botLiveFailureNote(_ note: String?) -> String {
    let executionDetails = #"""
        (?ix)
        (?:
            \b(?:env(?:ironment)?|argv|args|arguments|command(?:[ -]line)?|cmd|HOME|PATH|PWD|SHELL|TMPDIR|USER)["']?\h*[:=]
            | \b[A-Z_][A-Z0-9_]*\h*=
            | (?<![\w-])--?[a-z]
        )[\s\S]*
        """#
    return WorktreeSetupCredentialRedaction.redact(note ?? "沒有留下失敗原因。")
        .replacingOccurrences(of: executionDetails, with: "[已遮蔽執行資訊]", options: .regularExpression)
        .replacingOccurrences(of: #"(?m)(?<!\w)(?:file://|~?/|\\/).*$"#,
                              with: "[已遮蔽路徑]", options: .regularExpression)
}
