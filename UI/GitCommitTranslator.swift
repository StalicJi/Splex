import AppKit
import SwiftUI
@preconcurrency import Translation

/// 翻譯 commit 訊息的介面；測試時換成假的翻譯器。
@MainActor
protocol GitTextTranslator: AnyObject {
    /// 要放進視窗裡的 View：系統需要下載語言包時，會對它所在的視窗顯示提示。
    var hostView: NSView { get }
    /// 依序翻譯每一段文字，回傳同樣順序、同樣數量的譯文。
    func translate(_ texts: [String]) async throws -> [String]
}

/// 用 Apple 的 Translation framework 在本機翻成系統語言：不連網服務、不送出 commit 內容。
///
/// `TranslationSession` 在 macOS 15 只能透過 SwiftUI 的 `translationTask` 取得（macOS 26 的
/// `init(installedSource:)` 只能用已下載的語言，不會提示下載），所以放一個 1×1 的 SwiftUI 宿主 View：
/// 每次翻譯就更新它的 configuration，讓系統把 session 交給我們。
@available(macOS 15.0, *)
@MainActor
final class AppleGitTextTranslator: GitTextTranslator {
    let hostView: NSView
    private let model = TranslationTaskModel()

    init() {
        let hosting = NSHostingView(rootView: TranslationTaskHost(model: model))
        hosting.sizingOptions = []
        hosting.setAccessibilityElement(false)
        hostView = hosting
    }

    func translate(_ texts: [String]) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            model.enqueue(texts, continuation: continuation)
        }
    }
}

@available(macOS 15.0, *)
@MainActor
private final class TranslationTaskModel: ObservableObject {
    @Published var configuration: TranslationSession.Configuration?
    private var pending: (texts: [String], continuation: CheckedContinuation<[String], Error>)?

    /// 一次只翻一批：新的請求進來時，還沒開始的舊請求直接取消（換 commit 時舊的結果用不到）。
    func enqueue(_ texts: [String], continuation: CheckedContinuation<[String], Error>) {
        pending?.continuation.resume(throwing: CancellationError())
        pending = (texts, continuation)
        // 來源與目標都交給系統：自動偵測原文語言，翻成使用者的系統語言。
        if configuration == nil {
            configuration = TranslationSession.Configuration()
        } else {
            configuration?.invalidate()
        }
    }

    func run(_ session: TranslationSession) async {
        guard let pending else { return }
        self.pending = nil
        do {
            pending.continuation.resume(returning: try await Self.translate(pending.texts, using: session))
        } catch {
            pending.continuation.resume(throwing: error)
        }
    }

    /// 在 MainActor 之外建立請求並翻譯：`Request` 不是 Sendable，在 MainActor 上建好再交給 session 會被
    /// Swift 6 的資料競爭檢查擋下。用 clientIdentifier 記住順序，批次翻譯的回應不保證照順序回來。
    nonisolated private static func translate(_ texts: [String], using session: TranslationSession) async throws -> [String] {
        let requests = texts.enumerated().map { index, text in
            TranslationSession.Request(sourceText: text, clientIdentifier: String(index))
        }
        var translated = texts
        for response in try await session.translations(from: requests) {
            guard let index = response.clientIdentifier.flatMap(Int.init), translated.indices.contains(index) else { continue }
            translated[index] = response.targetText
        }
        return translated
    }
}

@available(macOS 15.0, *)
private struct TranslationTaskHost: View {
    @ObservedObject var model: TranslationTaskModel

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(model.configuration) { session in
                await model.run(session)
            }
    }
}
