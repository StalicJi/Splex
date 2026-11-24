import AppKit

/// 依 `TerminalLink.decision` 開啟、先問，或擋下並說明。
@MainActor
struct TerminalLinkOpener {
    var open: (URL) -> Void
    /// 問使用者要不要開啟；回呼 true 才開。
    var confirm: (_ target: String, _ url: URL, _ completion: @escaping (Bool) -> Void) -> Void
    var block: (_ reason: TerminalLink.Denial, _ target: String) -> Void

    func handle(_ link: TerminalLink) {
        switch link.decision {
        case .allow(let url):
            open(url)
        case .confirm(let url):
            confirm(link.displayText, url) { accepted in
                if accepted { open(url) }
            }
        case .deny(let reason):
            block(reason, link.displayText)
        }
    }
}

extension TerminalLinkOpener {
    /// 交給系統開啟，提示以 sheet 顯示在終端機所在的視窗。
    static func system(window: @escaping @MainActor () -> NSWindow?) -> TerminalLinkOpener {
        TerminalLinkOpener(
            open: { NSWorkspace.shared.open($0) },
            confirm: { target, url, completion in
                let application = NSWorkspace.shared.urlForApplication(toOpen: url)
                    .map { "「\($0.deletingPathExtension().lastPathComponent)」" } ?? "預設的 App"
                let alert = makeAlert(
                    message: "要開啟終端機裡的這個連結嗎？",
                    detail: "會以\(application)開啟，確定認得並信任這個目標再繼續。\n\n\(target)")
                // 取消是預設按鈕，正在打字按到 Return 不會開啟。
                alert.addButton(withTitle: "取消")
                alert.addButton(withTitle: "開啟")
                present(alert, on: window) { completion($0 == .alertSecondButtonReturn) }
            },
            block: { reason, target in
                let alert = makeAlert(message: "已擋下終端機裡的連結", detail: "\(reason.message)\n\n\(target)")
                alert.addButton(withTitle: "好")
                alert.addButton(withTitle: "拷貝目標")
                present(alert, on: window) { response in
                    guard response == .alertSecondButtonReturn else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(target, forType: .string)
                }
            })
    }

    private static func makeAlert(message: String, detail: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        return alert
    }

    /// 點擊的 callback 期間 libghostty 持有 renderer 的鎖，等這次 callback 結束再顯示，避免重入。
    /// 沒有視窗就不可能點得到連結，不顯示。
    private static func present(
        _ alert: NSAlert, on window: @escaping @MainActor () -> NSWindow?,
        completion: @escaping @MainActor (NSApplication.ModalResponse) -> Void
    ) {
        DispatchQueue.main.async {
            guard let window = window() else { return }
            alert.beginSheetModal(for: window) { response in completion(response) }
        }
    }
}
