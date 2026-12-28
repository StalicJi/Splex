import XCTest
@testable import Splex

@MainActor
final class BotReviewBriefTests: XCTestCase {
    func testSimulatedAIReviewUsesCapturedTreeAndMarksPriorCheckInapplicable() async throws {
        let checks = ProjectCheckSettings(checks: [.init(id: CheckID(), name: "內容", command: "printf 'check marker'")])
        let f = try await BotWorkFixture(settings: checks)
        let id = try f.plan()
        let developer = try await f.runner(0)
        let directory = try XCTUnwrap(developer.request?.directory)
        try f.write("sample.txt", "檢查才看得到\n", in: directory)
        var stage = 0
        f.center.onChange = {
            guard let round = f.coordinator.work(id)?.rounds.last else { return }
            if stage == 0, round.check != nil {
                stage = 1
                do { try f.write("sample.txt", "快照A\n", in: directory) } catch { XCTFail(error.localizedDescription) }
            } else if stage == 1, round.changes != nil {
                stage = 2
                do { try f.write("sample.txt", "審查現場B\n", in: directory) } catch { XCTFail(error.localizedDescription) }
            }
        }

        try developer.develop()
        let review = try await f.runner(1)
        XCTAssertEqual(stage, 2)
        XCTAssertEqual(review.request?.permission, .readOnly)
        let prompt = try XCTUnwrap(review.request?.prompt)
        XCTAssertTrue(prompt.contains("+快照A"))
        XCTAssertFalse(prompt.contains("審查現場B"))
        XCTAssertTrue(prompt.contains("check marker"))
        XCTAssertTrue(prompt.contains("檢查結果不適用"))
        XCTAssertEqual(f.coordinator.work(id)?.rounds.last?.checkApplies, false)
        XCTAssertEqual(f.coordinator.work(id)?.rounds.last?.changes,
                       [BotReviewFile(path: "sample.txt", insertions: 1, deletions: 1)])
        try f.write("sample.txt", "快照A\n", in: directory)
        try review.review(.pass)
        try await f.waitForState(.awaitingDecision, id)
        f.center.onChange = nil
    }

    func testSimulatedAIReviewDiffBoundaryAndBinaryBlock() async throws {
        for size in [60_000, 60_001, 0] {
            let f = try await BotWorkFixture()
            let id = try f.plan()
            let developer = try await f.runner(0)
            let directory = try XCTUnwrap(developer.request?.directory)
            let file = directory.appendingPathComponent("new.txt")
            if size == 0 {
                try Data([0, 1, 2]).write(to: file)
            } else {
                let source = BotReviewSource(git: f.git)
                let task = try f.task(id)
                let seedCount = 10
                try f.write("new.txt", String(repeating: "x", count: seedCount) + "\n", in: directory)
                let seed = try await source.fingerprint(of: task)
                let bytes = try await source.patch(in: seed, repository: task.repositoryRoot).count
                try f.write("new.txt", String(repeating: "x", count: size - bytes + seedCount) + "\n", in: directory)
                let fingerprint = try await source.fingerprint(of: task)
                let actual = try await source.patch(in: fingerprint, repository: task.repositoryRoot).count
                XCTAssertEqual(actual, size)
            }
            try developer.develop()
            if size == 60_000 {
                let review = try await f.runner(1)
                XCTAssertTrue(review.request?.prompt.contains(String(repeating: "x", count: 59_000)) == true)
                try review.review(.pass)
                try await f.waitForState(.awaitingDecision, id)
            } else {
                try await f.waitForState(.needsAttention, id)
                XCTAssertEqual(f.runners.count, 1)
                let work = try XCTUnwrap(f.coordinator.work(id))
                XCTAssertNil(work.approvedFingerprint)
                XCTAssertTrue(work.reason?.contains(size == 0 ? "二進位" : "60,000") == true)
            }
        }
    }

    func testSimulatedAIReviewRejectsChangedFilesBaseAndInvalidConclusions() async throws {
        for change in ["tree", "base", "verdict", "reason"] {
            let f = try await BotWorkFixture()
            let id = try f.plan()
            let developer = try await f.runner(0)
            try developer.develop()
            let review = try await f.runner(1)
            let task = try f.task(id)
            switch change {
            case "tree":
                try f.write("sample.txt", "審查期間被改了", in: review.request?.directory)
                try review.review(.pass)
            case "base":
                try await f.run("branch", "other-base")
                f.tasks.changeBaseBranch(task.id, to: "other-base")
                try review.review(.pass)
            case "verdict":
                try review.finish(reply: BotDevelopmentReply(reply: "沒有結論"))
            default:
                try review.review(.returnForChanges, reason: " ")
            }
            try await f.waitForState(.needsAttention, id)
            XCTAssertNil(f.coordinator.work(id)?.approvedFingerprint, change)
            XCTAssertEqual(f.coordinator.work(id)?.rejectionCount, 0, change)
            XCTAssertEqual(f.runners.count, 2)
        }
    }

    func testUnavailableStagedTreeCannotBeReportedAsSame() async throws {
        let f = try await BotWorkFixture()
        let id = try f.plan()
        try await f.runner(0).develop()
        try await f.runner(1).review(.pass)
        try await f.waitForState(.awaitingDecision, id)
        let wrapper = f.directory.url.appendingPathComponent("git-wrapper")
        try f.directory.executable(wrapper, """
        #!/bin/sh
        for arg in "$@"; do
            case "$arg" in *'^'{tree}) exit 1;; esac
        done
        exec /usr/bin/git "$@"
        """)
        f.reload(gitRunner: GitCommandRunner(executable: wrapper))
        let task = try f.task(id)
        _ = try await f.tasks.beginMerge(task.id)
        let result = await f.coordinator.reviewBeforeMerge(task.id)
        XCTAssertEqual(result, .unavailable)
        try await f.tasks.cancelMerge(task.id)
    }
}
