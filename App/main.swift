import AppKit
import ObjectiveC

// XCTest bundle 比宿主晚載入，必須在 AppKit 啟動前就安裝測試用的視窗行為。
if AppDelegate.isRunningUnitTests {
    QuietTestHost.install()
}

// 必須在建立 Ghostty engine 與任何 pane 之前執行，pane 才不會繼承啟動者的 Claude Code session。
InheritedSessionEnvironment.removeFromProcess()

// 不使用 Storyboard，以程式碼組裝 App。NSApplication.delegate 是 weak 參照，
// appDelegate 宣告為全域常數以維持整個行程的生命週期。
let appDelegate = AppDelegate(terminalEngine: GhosttyTerminalEngine())
let application = NSApplication.shared
application.delegate = appDelegate
application.setActivationPolicy(AppDelegate.isRunningUnitTests ? .accessory : .regular)
application.run()

@MainActor
private enum QuietTestHost {
    static func install() {
        installWindowHooks()

        let requestAttention = class_getInstanceMethod(
            NSApplication.self, #selector(NSApplication.requestUserAttention(_:)))!
        let ignoreRequest: @convention(block) (NSApplication, UInt) -> Int = { _, _ in 0 }
        method_setImplementation(requestAttention, imp_implementationWithBlock(ignoreRequest))
    }

    private static func installWindowHooks() {
        // 保留視窗排序、動畫及 responder chain。sheet、popover 和 panel 也經過這個初始化方法。
        let initializer = #selector(NSWindow.init(contentRect:styleMask:backing:defer:))
        let method = class_getInstanceMethod(NSWindow.self, initializer)!
        // Objective-C 初始化方法回傳由呼叫端持有的物件，原樣轉交這份所有權。
        typealias WindowInitializer =
            @convention(c) (NSWindow, Selector, NSRect, UInt, UInt, Bool) -> Unmanaged<NSWindow>
        let initialize = unsafeBitCast(method_getImplementation(method), to: WindowInitializer.self)
        let initializeQuietWindow: @convention(block)
            (NSWindow, NSRect, UInt, UInt, Bool) -> Unmanaged<NSWindow> = { window, rect, style, backing, deferred in
                let result = initialize(window, initializer, rect, style, backing, deferred)
                MainActor.assumeIsolated {
                    let initializedWindow = result.takeUnretainedValue()
                    initializedWindow.alphaValue = 0
                    initializedWindow.ignoresMouseEvents = true
                }
                return result
            }
        method_setImplementation(method, imp_implementationWithBlock(initializeQuietWindow))

        // AppKit 顯示 popover 時會重新開啟滑鼠事件，視窗動畫也能寫入透明度。
        let setters = [
            (#selector(setter: NSWindow.alphaValue), #selector(NSWindow.setQuietTestAlpha(_:))),
            (#selector(setter: NSWindow.ignoresMouseEvents), #selector(NSWindow.setQuietTestIgnoresMouse(_:))),
        ]
        for (original, replacement) in setters {
            method_exchangeImplementations(
                class_getInstanceMethod(NSWindow.self, original)!,
                class_getInstanceMethod(NSWindow.self, replacement)!)
        }
    }
}

private extension NSWindow {
    // 交換 Objective-C 方法後，這兩個名稱會派送到 AppKit 原本的 setter。
    @objc dynamic func setQuietTestAlpha(_ value: CGFloat) {
        setQuietTestAlpha(0)
    }

    @objc dynamic func setQuietTestIgnoresMouse(_ value: Bool) {
        setQuietTestIgnoresMouse(true)
    }
}

extension NSSound {
    // 集中處理 Splex 的提示音，終端機與 Git 歷史的事件本身照常執行。
    static func beep() {
        if !AppDelegate.isRunningUnitTests {
            AppKit.__NSBeep()
        }
    }
}
