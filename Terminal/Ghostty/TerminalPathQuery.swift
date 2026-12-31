import Foundation

struct TerminalPathSample: Sendable {
    let text: String
    let offset: Int
    let pid: pid_t
    let home: String

    static func accepts(_ arguments: [String]) -> Bool {
        ProcessArguments.isInteractiveShell(arguments) || CodingAgent.detect(arguments: arguments) != nil
    }

    func resolve() -> String? {
        guard let arguments = ProcessArguments.read(pid: pid),
              Self.accepts(arguments),
              let directory = ProcessDetails.workingDirectory(pid: pid) else { return nil }
        return TerminalPathName.resolve(text: text, offset: offset, directory: directory, home: home)
    }
}

/// 逾時只結束主執行緒的等待。背景讀檔可能仍在等待網路磁碟，直到它結束才釋放全 App 的名額。
struct TerminalPathQuery {
    private static let slot = DispatchSemaphore(value: 1)
    var timeout: DispatchTimeInterval = .milliseconds(100)
    var resolve: @Sendable (TerminalPathSample) -> String? = { $0.resolve() }
    var wait: (DispatchSemaphore, DispatchTime, DispatchTimeInterval) -> DispatchTimeoutResult = {
        $0.wait(timeout: $1 + $2)
    }

    @MainActor
    func lookup(sample: () -> TerminalPathSample?) -> String? {
        guard Self.slot.wait(timeout: .now()) == .success else { return nil }
        guard let input = sample() else {
            Self.slot.signal()
            return nil
        }
        let result = PathResult()
        let ready = DispatchSemaphore(value: 0)
        let start = DispatchTime.now()
        DispatchQueue.global(qos: .userInitiated).async { [resolve] in
            result.publish(resolve(input))
            Self.slot.signal()
            ready.signal()
        }
        guard wait(ready, start, timeout) == .success else { return nil }
        return result.read(before: start + timeout)
    }
}

private final class PathResult: @unchecked Sendable {
    private let lock = NSLock()
    private var result: (path: String?, published: DispatchTime)?

    func publish(_ path: String?) {
        lock.withLock { result = (path, .now()) }
    }

    func read(before deadline: DispatchTime) -> String? {
        lock.withLock {
            guard let result, result.published <= deadline else { return nil }
            return result.path
        }
    }
}
