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

    func testSimulatedAIReviewRedactsCheckOutputAndPreservesTheDiff() async throws {
        let check = ProjectCheck(id: CheckID(), name: "檢查", command: """
        printf '%s\n' '合成檢查完成' 'token=mock-check-value' 'Authorization: Bearer fake-check-bearer'
        """)
        let f = try await BotWorkFixture(settings: .init(checks: [check]))
        let id = try f.plan()
        let developer = try await f.runner(0)
        try f.write("sample.txt", "token=mock-diff-value\n", in: developer.request?.directory)
        try developer.develop()
        let review = try await f.runner(1)
        let prompt = try XCTUnwrap(review.request?.prompt)
        XCTAssertTrue(prompt.contains("合成檢查完成"))
        XCTAssertTrue(prompt.contains("[已遮蔽]"))
        XCTAssertFalse(prompt.contains("mock-check-value"))
        XCTAssertFalse(prompt.contains("fake-check-bearer"))
        XCTAssertTrue(prompt.contains("+token=mock-diff-value"))
        try review.review(.pass)
        try await f.waitForState(.awaitingDecision, id)
    }

    func testCoordinatorUsesTheFirstReviewFingerprintForFileStatistics() async throws {
        let f = try await BotWorkFixture()
        let wrapper = f.directory.url.appendingPathComponent("git-after-snapshot")
        let marker = wrapper.appendingPathExtension("changed")
        try f.directory.executable(wrapper, """
        #!/bin/sh
        for arg in "$@"; do
            if [ "$arg" = write-tree ] && [ ! -e "$0.changed" ]; then
                tree=$(/usr/bin/git "$@") || exit $?
                : > "$0.changed" || exit
                printf '%s\n' '現場只有一行' > "$2/sample.txt" || exit
                printf '%s\n' '現場新增' > "$2/only-live.txt" || exit
                printf '%s\n' "$tree"
                exit
            fi
        done
        exec /usr/bin/git "$@"
        """)
        f.reload(reviewGit: TaskGitCLI(runner: GitCommandRunner(executable: wrapper)))
        let id = try f.plan()
        let developer = try await f.runner(0)
        let directory = try XCTUnwrap(developer.request?.directory)
        try f.write("sample.txt", "快照 A\n快照 B\n快照 C\n", in: directory)
        try developer.develop()
        let review = try await f.runner(1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("only-live.txt").path))
        XCTAssertEqual(f.coordinator.work(id)?.rounds.last?.changes,
                       [BotReviewFile(path: "sample.txt", insertions: 3, deletions: 1)])
        XCTAssertTrue(review.request?.prompt.contains("+快照 C") == true)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("only-live.txt"))
        try f.write("sample.txt", "快照 A\n快照 B\n快照 C\n", in: directory)
        try review.review(.pass)
        try await f.waitForState(.awaitingDecision, id)
    }

    func testStaleCheckWithMatchingTreeIsStillInapplicableDuringReview() async throws {
        let settings = ProjectCheckSettings(checks: [.init(id: CheckID(), name: "檢查", command: "true")])
        let f = try await BotWorkFixture(settings: settings)
        let id = try f.plan()
        let developer = try await f.runner(0)
        let task = try f.task(id)
        f.tasks.onChange = {
            guard f.tasks.task(task.id)?.lastCheck?.outcome == .running else { return }
            f.tasks.onChange = nil
            f.checks.botStartedWork(task.id)
        }
        try developer.develop()
        let review = try await f.runner(1)
        let round = try XCTUnwrap(f.coordinator.work(id)?.rounds.last)
        let tree = try await f.git.worktreeFingerprint(worktree: task.worktreePath)
        XCTAssertEqual(round.check?.run?.endFingerprint, tree)
        XCTAssertTrue(f.checks.status(of: task.id).isStale)
        XCTAssertEqual(round.checkApplies, false)
        XCTAssertTrue(review.request?.prompt.contains("檢查結果不適用") == true)
        try review.review(.pass)
        try await f.waitForState(.awaitingDecision, id)
    }

    func testReusedCheckBecomesInapplicableIfAgentStartsWhileFingerprinting() async throws {
        let settings = ProjectCheckSettings(checks: [.init(id: CheckID(), name: "檢查", command: "exit 99")])
        let f = try await BotWorkFixture(settings: settings)
        let id = try f.plan()
        let developer = try await f.runner(0)
        let task = try f.task(id)
        let tree = try await f.git.worktreeFingerprint(worktree: task.worktreePath)
        let old = TaskCheckRun(startFingerprint: tree, endFingerprint: tree, startedAt: Date(timeIntervalSince1970: 1),
                               finishedAt: Date(timeIntervalSince1970: 2), steps: [], outcome: .passed)
        f.tasks.recordCheck(old, for: task.id)
        let notify = f.checks.onChange
        f.checks.onChange = {
            notify?()
            guard f.checks.isRunningOrQueued(task.id) else { return }
            f.checks.onChange = notify
            f.checks.botStartedWork(task.id)
        }
        try developer.develop()
        let review = try await f.runner(1)
        let round = try XCTUnwrap(f.coordinator.work(id)?.rounds.last)
        XCTAssertEqual(round.check, .reused(old))
        XCTAssertEqual(round.checkWasStale, true)
        XCTAssertEqual(round.checkApplies, false)
        XCTAssertTrue(review.request?.prompt.contains("檢查結果不適用") == true)
        try review.review(.pass)
        try await f.waitForState(.awaitingDecision, id)
    }

    func testPatchCountsUnicodeCharactersAndRejectsOversizeSingleLine() async throws {
        let f = try await BotWorkFixture()
        let id = try await f.tasks.createBotTask(repository: f.repository.path, name: "差異", prompt: "示範", botName: "主程")
        let task = try XCTUnwrap(f.tasks.task(id))
        let directory = URL(fileURLWithPath: task.worktreePath)
        let source = BotReviewSource(git: f.git)
        let graphemes = String(repeating: "a\u{0300}\u{0301}\u{0302}", count: 40_000)
        try f.write("new.txt", graphemes + "\n", in: directory)
        let captured = try await source.fingerprint(of: task)
        let patch = try await source.patch(in: captured, repository: task.repositoryRoot)
        XCTAssertTrue(patch.contains(graphemes))
        XCTAssertLessThanOrEqual(patch.count, 60_000)
        XCTAssertGreaterThan(patch.utf8.count, 240_000)

        try f.write("new.txt", String(repeating: "x", count: 450_000) + "\n", in: directory)
        let oversize = try await source.fingerprint(of: task)
        do {
            _ = try await source.patch(in: oversize, repository: task.repositoryRoot)
            XCTFail("單行差異超過字數上限")
        } catch {
            XCTAssertEqual(error.localizedDescription, BotReviewBrief.oversizeDiffError.localizedDescription)
        }
    }

    func testOversizeLineCountsSkipPatchQuery() async throws {
        let f = try await BotWorkFixture()
        let wrapper = f.directory.url.appendingPathComponent("git-wrapper")
        let marker = wrapper.appendingPathExtension("patch-called")
        try f.directory.executable(wrapper, """
        #!/bin/sh
        for arg in "$@"; do
            if [ "$arg" = "--patch" ]; then
                : > "$0.patch-called"
            fi
        done
        exec /usr/bin/git "$@"
        """)
        f.reload(gitRunner: GitCommandRunner(executable: wrapper))
        let id = try f.plan()
        let developer = try await f.runner(0)
        try f.write("new.txt", String(repeating: "x\n", count: 31_000), in: developer.request?.directory)
        try developer.develop()
        try await f.waitForState(.needsAttention, id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertTrue(f.coordinator.work(id)?.reason?.contains("60,000") == true)
        XCTAssertEqual(f.coordinator.work(id)?.rounds.last?.changes,
                       [BotReviewFile(path: "new.txt", insertions: 31_000, deletions: 0)])
    }

    func testFileStatisticsFromSnapshotIgnoreDifferentLivePathsAndLineCounts() async throws {
        let f = try await BotWorkFixture()
        let id = try f.plan()
        let developer = try await f.runner(0)
        let directory = try XCTUnwrap(developer.request?.directory)
        let task = try f.task(id)
        let source = BotReviewSource(git: f.git)
        try f.write("sample.txt", "一\n二\n三\n", in: directory)
        try f.write("captured.txt", "已收進快照\n下一行\n", in: directory)
        let captured = try await source.fingerprint(of: task)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("captured.txt"))
        try f.write("sample.txt", "不同內容\n", in: directory)
        try f.write("only-live.txt", "只有現場有\n", in: directory)
        let files = try await source.files(in: captured, repository: task.repositoryRoot)
        XCTAssertEqual(files, [
            BotReviewFile(path: "captured.txt", insertions: 2, deletions: 0),
            BotReviewFile(path: "sample.txt", insertions: 3, deletions: 1),
        ])
        f.coordinator.stop(id)
        developer.finish(.stopped)
        await f.coordinator.willReleaseWorktree(task.id)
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
                let actual = try await GitCommandRunner().run(
                    ["diff", "--no-renames", fingerprint.base, fingerprint.tree, "--"], in: task.repositoryRoot).text.count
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
