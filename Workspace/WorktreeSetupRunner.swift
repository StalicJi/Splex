import Darwin
import Foundation

struct WorktreeSetupError: LocalizedError {
    let summary: String
    private let stderrTail: String?

    init(step: String, reason: String, stderrTail: String? = nil) {
        summary = "\(step)失敗：\(reason)"
        self.stderrTail = stderrTail
    }

    var errorDescription: String? { summary }

    /// 只有新任務表單會顯示已遮蔽的指令輸出。
    var formMessage: String {
        guard let stderrTail, !stderrTail.isEmpty else { return summary }
        return "\(summary)\n\(stderrTail)"
    }
}

enum WorktreeSetupRunner {
    static func run(_ settings: WorktreeSetup, project: ProjectModel, repositoryRoot: String, worktreePath: String) async throws {
        let source = URL(fileURLWithPath: repositoryRoot, isDirectory: true)
        let worktree = URL(fileURLWithPath: worktreePath, isDirectory: true)
        let workingCopy = WorkingCopy(source: source, worktree: worktree)

        for path in settings.links {
            try Task.checkCancellation()
            try await workingCopy.install(path, as: .link)
        }
        for path in settings.copies {
            try Task.checkCancellation()
            try await workingCopy.install(path, as: .copy)
        }
        try Task.checkCancellation()

        if let command = settings.shellCommand {
            try await runCommand(command, timeout: settings.timeout,
                                 environment: project.environment, in: workingCopy)
        }
    }

    private static func runCommand(
        _ command: String, timeout: TimeInterval, environment projectEnvironment: [String: String], in workingCopy: WorkingCopy
    ) async throws {
        let step = "初始化指令"
        guard WorktreeSetup.allowsTimeout(timeout) else {
            throw WorktreeSetupError(step: step, reason: "逾時必須大於 0 且不超過 1800 秒。")
        }
        let inherited = ProcessInfo.processInfo.environment
        let shell = inherited["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        var environment = InheritedSessionEnvironment.removingControlVariables(
            from: inherited.merging(projectEnvironment) { _, project in project })
        environment["SPLEX_SOURCE_ROOT"] = workingCopy.source.path
        environment["SPLEX_WORKTREE"] = workingCopy.worktree.path
        // 保留 Git 傳回的路徑拼法，例如 /var 與 /private/var 指向同一個工作目錄。
        environment["PWD"] = workingCopy.worktree.path

        let result: ProcessResult
        do {
            result = try await WorktreeSetupProcess(
                shell: shell, command: command, environment: environment,
                directory: workingCopy.worktree.path, timeout: timeout).run()
        } catch ProcessRunnerError.timedOut {
            let seconds = Int(exactly: timeout).map(String.init) ?? String(timeout)
            throw WorktreeSetupError(step: step, reason: "逾時（\(seconds) 秒）。")
        } catch ProcessRunnerError.launchFailed(let detail) {
            throw WorktreeSetupError(step: step, reason: "無法啟動登入 shell：\(detail)")
        }
        guard result.exitCode == 0 else {
            let redacted = WorktreeSetupCredentialRedaction.redact(result.standardError)
            var lines = redacted.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            if lines.last?.isEmpty == true { lines.removeLast() }
            let tail = lines.suffix(20).joined(separator: "\n")
            let status = "結束碼 \(result.exitCode)。"
            throw WorktreeSetupError(step: step, reason: status, stderrTail: tail)
        }
    }

    private struct WorkingCopy {
        enum Operation: String {
            case link = "連結"
            case copy = "複製"
        }

        let source: URL
        let worktree: URL
        private let files = FileManager.default

        func install(_ path: String, as operation: Operation) async throws {
            let step = "\(operation.rawValue)「\(path)」"
            guard let relative = WorktreeSetup.relativePath(path) else {
                throw WorktreeSetupError(step: step, reason: "請輸入 repository 內的相對路徑。")
            }
            let sourceItem = source.appendingPathComponent(relative)
            guard let resolvedSource = Self.resolve(sourceItem) else {
                throw WorktreeSetupError(step: step, reason: "來源不存在或無法讀取。")
            }
            guard let sourceRoot = Self.resolve(source), Self.contains(resolvedSource, in: sourceRoot),
                  resolvedSource != sourceRoot else {
                throw WorktreeSetupError(step: step, reason: "來源必須位於 repository 內。")
            }

            do {
                let target = try destination(for: relative, step: step)
                let excludes = WorktreeSetupExcludes(repository: source.path, worktree: worktree.path)
                switch operation {
                case .link:
                    try files.createSymbolicLink(at: target, withDestinationURL: sourceItem)
                    try await excludes.ensureLinkIgnored(relative, step: step)
                case .copy:
                    try files.copyItem(at: resolvedSource, to: target)
                    try await excludes.requireCopyIgnored(relative, step: step)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as WorktreeSetupError {
                throw error
            } catch is GitError {
                throw WorktreeSetupError(step: step, reason: "無法確認 Git 忽略狀態。")
            } catch {
                throw WorktreeSetupError(step: step, reason: error.localizedDescription)
            }
        }

        private func destination(for relative: String, step: String) throws -> URL {
            guard let root = Self.resolve(worktree) else {
                throw WorktreeSetupError(step: step, reason: "找不到新 worktree。")
            }
            let components = relative.split(separator: "/")
            guard let name = components.last else {
                throw WorktreeSetupError(step: step, reason: "請輸入 repository 內的相對路徑。")
            }
            var parent = root
            // 逐層檢查且不跟隨符號連結，讓實際寫入路徑與 Git 檢查的路徑一致。
            for index in components.indices.dropLast() {
                let folder = parent.appendingPathComponent(String(components[index]), isDirectory: false)
                if let type = try itemType(at: folder) {
                    if type == S_IFLNK {
                        let layer = components[...index].joined(separator: "/")
                        throw WorktreeSetupError(
                            step: step, reason: "目標的上層「\(layer)」是符號連結，請改列實際路徑。")
                    }
                    guard type == S_IFDIR else {
                        throw WorktreeSetupError(step: step, reason: "目標的上層路徑已存在，且不是資料夾。")
                    }
                } else {
                    try files.createDirectory(at: folder, withIntermediateDirectories: false)
                }
                parent = folder
            }
            let target = parent.appendingPathComponent(String(name), isDirectory: false)
            guard try itemType(at: target) == nil else {
                throw WorktreeSetupError(step: step, reason: "目標在 worktree 已存在。")
            }
            return target
        }

        private func itemType(at url: URL) throws -> mode_t? {
            var info = stat()
            if lstat(url.path, &info) == 0 { return info.st_mode & S_IFMT }
            let code = errno
            if code == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }

        private static func resolve(_ url: URL) -> URL? {
            guard let path = realpath(url.path, nil) else { return nil }
            defer { free(path) }
            return URL(fileURLWithFileSystemRepresentation: path, isDirectory: false, relativeTo: nil)
        }

        private static func contains(_ item: URL, in root: URL) -> Bool {
            item.path == root.path || item.path.hasPrefix(root.path + "/")
        }
    }
}
