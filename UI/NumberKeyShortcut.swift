import AppKit

/// 修飾鍵加數字 1～9 的快捷鍵：⌘1～⌘9 切換 Workspace、⌃1～⌃9 切換 Tab。
///
/// 在 AppKit 分派事件之前就處理，不經過選單：經過選單時，選單列的項目每按一次都會反白閃一下，
/// 取消反白也要花時間，連續切換時特別明顯。選單項目仍保留快捷鍵，方便使用者查看。
/// 只處理送到主視窗的按鍵（按鍵只會送給 key window）；開著 sheet 時不攔截，交回一般流程。
@MainActor
final class NumberKeyShortcut {
    /// 只在 deinit 移除，因此需要 nonisolated 存取。
    private nonisolated(unsafe) var monitor: Any?

    /// `modifier` 為唯一要按住的修飾鍵（例如 `.command`）；`onSelect` 收到 1～9。
    init(window: NSWindow, modifier: NSEvent.ModifierFlags, onSelect: @escaping (Int) -> Void) {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            // 本地監看在主執行緒呼叫；NSEvent 不是 Sendable，所以閉包裡只回傳是否處理。
            guard let number = Self.number(for: event, modifier: modifier) else { return event }
            nonisolated(unsafe) let event = event
            let handled = MainActor.assumeIsolated {
                guard let window, event.window === window, window.attachedSheet == nil
                else { return false }
                onSelect(number)
                return true
            }
            return handled ? nil : event
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    /// 只有按住 `modifier` 加數字 1～9 才算；多按了其他修飾鍵是別的快捷鍵。
    nonisolated static func number(for event: NSEvent, modifier: NSEvent.ModifierFlags) -> Int? {
        guard event.type == .keyDown else { return nil }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard modifiers == modifier,
              let characters = event.charactersIgnoringModifiers,
              let number = Int(characters), (1...9).contains(number) else { return nil }
        return number
    }
}
