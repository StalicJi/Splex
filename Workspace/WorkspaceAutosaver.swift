import Foundation
import OSLog

/// 延遲合併的自動存檔：短時間內多次變更只寫一次檔。
///
/// JSON 編碼在主執行緒完成（資料量小），寫檔在背景序列佇列執行，不阻塞 UI。
/// 寫檔失敗只記錄錯誤，不會讓 App 崩潰。
@MainActor
final class WorkspaceAutosaver {
    private nonisolated static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "DevMux", category: "Workspace")

    private let repository: WorkspaceRepository
    private let delay: TimeInterval
    private let writeQueue = DispatchQueue(label: "DevMux.WorkspaceAutosaver", qos: .utility)
    private var pendingSave: DispatchWorkItem?

    init(repository: WorkspaceRepository, delay: TimeInterval = 0.5) {
        self.repository = repository
        self.delay = delay
    }

    func scheduleSave(_ document: WorkspaceDocument) {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.writeInBackground(document) }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// 立即同步寫入（結束 App 時使用），並等待先前排入的背景寫入完成，確保最後寫入的是最新資料。
    func saveNow(_ document: WorkspaceDocument) {
        pendingSave?.cancel()
        pendingSave = nil
        writeQueue.sync {}
        do {
            try repository.save(document)
        } catch {
            Self.logger.error("Workspace 設定存檔失敗：\(error.localizedDescription, privacy: .public)")
        }
    }

    private func writeInBackground(_ document: WorkspaceDocument) {
        let data: Data
        do {
            data = try WorkspaceRepository.encode(document)
        } catch {
            Self.logger.error("Workspace 設定編碼失敗：\(error.localizedDescription, privacy: .public)")
            return
        }
        let repository = self.repository
        writeQueue.async {
            do {
                try repository.write(data)
            } catch {
                Self.logger.error("Workspace 設定寫檔失敗：\(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
