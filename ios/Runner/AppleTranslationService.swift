import Foundation
import NaturalLanguage
import SwiftUI
import Translation
import UIKit

enum AppleTranslationError: LocalizedError {
    case unsupportedPair(String, String)
    case noHostWindow
    case interrupted(String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .unsupportedPair(let src, let dst):
            return "Apple Translation chưa hỗ trợ cặp ngôn ngữ (\(src) → \(dst)) trên thiết bị này. Trên iPhone Simulator không tải được gói dịch offline; hãy thử trên iPhone thật iOS 18+."
        case .noHostWindow:
            return "Không tìm thấy màn hình chính để mở phiên dịch offline của Apple."
        case .interrupted(let detail):
            return "Dịch offline Apple tạm gián đoạn: \(detail)"
        case .timedOut:
            return "Quá thời gian chờ phiên dịch offline của Apple. Vui lòng thử lại hoặc kiểm tra gói ngôn ngữ trong Cài đặt."
        }
    }
}

/// On-device offline manga translation powered by Apple's built-in Translation.framework (iOS 18+).
final class AppleTranslationService {

    static let shared = AppleTranslationService()
    private init() {}

    static let targetLanguage = Locale.Language(identifier: "vi")

    // MARK: - Language Detection (Manga-aware script & NLLanguageRecognizer)

    /// Maps a cluster batch to detected ISO language identifiers while keeping Kanji-only bubbles aligned
    /// with the page's dominant East Asian script (e.g. Kanji on a Japanese page stays "ja").
    func detectSourceLanguages(
        for clusters: [OcrClusterInput],
        preferredSourceCode: String
    ) -> [Int: String] {
        let trimmedPref = preferredSourceCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPref.isEmpty && trimmedPref != "auto" {
            var fixed: [Int: String] = [:]
            for c in clusters {
                let text = c.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if containsPureAsciiLettersOnly(text), isLikelyLatinSfx(text), trimmedPref != "en" {
                    fixed[c.id] = "en"
                } else {
                    fixed[c.id] = trimmedPref
                }
            }
            return fixed
        }

        // Determine page-wide default CJK script so Kanji-only lines match Kana/Hangul context
        var kanaCount = 0
        var hangulCount = 0
        var hanCount = 0
        var latinCount = 0
        for c in clusters {
            for scalar in c.text.unicodeScalars {
                let v = scalar.value
                if (0x3040...0x30FF).contains(v) || (0x31F0...0x31FF).contains(v) {
                    kanaCount += 1
                } else if (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v) {
                    hangulCount += 1
                } else if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                    hanCount += 1
                } else if (0x0041...0x007A).contains(v) || (0x00C0...0x024F).contains(v) {
                    latinCount += 1
                }
            }
        }

        let dominantCjk: String
        if kanaCount > 0 {
            dominantCjk = "ja"
        } else if hangulCount > 0 {
            dominantCjk = "ko"
        } else if hanCount > 0 {
            dominantCjk = detectChineseScript(from: clusters.map(\.text).joined(separator: " "))
        } else if latinCount > 0 {
            dominantCjk = "en"
        } else {
            dominantCjk = "ja"
        }

        var result: [Int: String] = [:]
        for c in clusters {
            result[c.id] = detectSingleClusterLanguage(c.text, defaultCjk: dominantCjk)
        }
        return result
    }

    private func detectSingleClusterLanguage(_ text: String, defaultCjk: String) -> String {
        var hasKana = false
        var hasHangul = false
        var hasHan = false
        var hasLatin = false

        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v) || (0x31F0...0x31FF).contains(v) {
                hasKana = true
            } else if (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v) {
                hasHangul = true
            } else if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                hasHan = true
            } else if (0x0041...0x007A).contains(v) || (0x00C0...0x024F).contains(v) {
                hasLatin = true
            }
        }

        if hasKana { return "ja" }
        if hasHangul { return "ko" }
        if hasHan {
            return (defaultCjk == "ja" || defaultCjk == "ko")
                ? defaultCjk
                : detectChineseScript(from: text)
        }

        if hasLatin {
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(text)
            if let lang = recognizer.dominantLanguage {
                switch lang {
                case .french: return "fr"
                case .spanish: return "es"
                case .german: return "de"
                case .italian: return "it"
                case .portuguese: return "pt"
                case .indonesian: return "id"
                case .english: return "en"
                default: break
                }
            }
            return "en"
        }

        return defaultCjk
    }

    private func detectChineseScript(from text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        if recognizer.dominantLanguage == .traditionalChinese {
            return "zh-Hant"
        }
        if recognizer.dominantLanguage == .japanese {
            return "ja"
        }
        return "zh-Hans"
    }

    private func containsPureAsciiLettersOnly(_ text: String) -> Bool {
        var sawLetter = false
        for scalar in text.unicodeScalars {
            if CharacterSet.letters.contains(scalar) {
                if !scalar.isASCII { return false }
                sawLetter = true
            }
        }
        return sawLetter
    }

    private func isLikelyLatinSfx(_ text: String) -> Bool {
        let compact = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return compact.count >= 2 && compact.count <= 14
    }

    // MARK: - Availability & Language Pack Preparation

    func checkLanguageStatus(
        sourceCode: String,
        completion: @escaping (_ status: String, _ message: String) -> Void
    ) {
        let resolvedCode = (sourceCode == "auto" || sourceCode.isEmpty) ? "ja" : sourceCode
        Task {
            let availability = LanguageAvailability()
            let src = Locale.Language(identifier: resolvedCode)
            let status = await availability.status(from: src, to: Self.targetLanguage)
            let label = Self.displayName(for: resolvedCode)
            switch status {
            case .installed:
                completion("installed", "Đã cài gói dịch \(label) → Tiếng Việt offline trên máy.")
            case .supported:
                completion("supported", "Hỗ trợ \(label) → Tiếng Việt. Bấm \"Tải gói offline\" để tải về iPhone.")
            case .unsupported:
                completion("unsupported", "Apple Translation chưa hỗ trợ \(label) → Tiếng Việt trên thiết bị này.")
            @unknown default:
                completion("unsupported", "Không xác định được trạng thái gói ngôn ngữ.")
            }
        }
    }

    func prepareLanguageDownload(
        sourceCode: String,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        let resolvedCode = (sourceCode == "auto" || sourceCode.isEmpty) ? "ja" : sourceCode
        Task {
            do {
                let availability = LanguageAvailability()
                let src = Locale.Language(identifier: resolvedCode)
                let status = await availability.status(from: src, to: Self.targetLanguage)
                let label = Self.displayName(for: resolvedCode)
                switch status {
                case .installed:
                    completion(.success("Gói \(label) → Tiếng Việt đã sẵn sàng offline."))
                case .unsupported:
                    completion(.failure(AppleTranslationError.unsupportedPair(label, "Tiếng Việt")))
                case .supported:
                    try await runSwiftUIPrepareOnly(sourceLanguage: src)
                    let updated = await availability.status(from: src, to: Self.targetLanguage)
                    if updated == .installed {
                        completion(.success("Đã tải xong gói \(label) → Tiếng Việt cho dịch offline."))
                    } else {
                        completion(.success("Đã gửi yêu cầu chuẩn bị gói \(label) → Tiếng Việt."))
                    }
                @unknown default:
                    completion(.failure(AppleTranslationError.unsupportedPair(label, "Tiếng Việt")))
                }
            } catch {
                completion(.failure(Self.mapError(error, sourceCode: resolvedCode)))
            }
        }
    }

    // MARK: - Batch Cluster Translation

    func translateClusters(
        clusters: [OcrClusterInput],
        sourceLanguageCode: String,
        completion: @escaping (Result<[Int: String], Error>) -> Void
    ) {
        guard !clusters.isEmpty else {
            completion(.success([:]))
            return
        }

        let langByCluster = detectSourceLanguages(for: clusters, preferredSourceCode: sourceLanguageCode)
        var grouped: [String: [OcrClusterInput]] = [:]
        for c in clusters {
            let trimmed = c.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let code = langByCluster[c.id] ?? "en"
            grouped[code, default: []].append(OcrClusterInput(id: c.id, text: trimmed))
        }

        guard !grouped.isEmpty else {
            completion(.success([:]))
            return
        }

        Task {
            do {
                var merged: [Int: String] = [:]
                for code in grouped.keys.sorted() {
                    guard let items = grouped[code], !items.isEmpty else { continue }
                    let translated = try await translateBatch(items: items, sourceCode: code)
                    for (k, v) in translated {
                        merged[k] = v
                    }
                }
                completion(.success(merged))
            } catch {
                completion(.failure(error))
            }
        }
    }

    private func translateBatch(items: [OcrClusterInput], sourceCode: String) async throws -> [Int: String] {
        let srcLang = Locale.Language(identifier: sourceCode)
        let availability = LanguageAvailability()
        let status = await availability.status(from: srcLang, to: Self.targetLanguage)

        guard status != .unsupported else {
            throw AppleTranslationError.unsupportedPair(Self.displayName(for: sourceCode), "Tiếng Việt")
        }

        // Fast headless path on iOS 26+ when the offline model is already installed
        if #available(iOS 26.0, *), status == .installed {
            do {
                let session = TranslationSession(installedSource: srcLang, target: Self.targetLanguage)
                return try await Self.executeRequests(session: session, items: items)
            } catch {
                throw Self.mapError(error, sourceCode: sourceCode)
            }
        }

        // Universal iOS 18+ bridge via SwiftUI `.translationTask(...)` (also handles first-time pack prompt)
        return try await runSwiftUIBatch(items: items, sourceLanguage: srcLang, sourceCode: sourceCode)
    }

    // MARK: - Shared Session Execution

    private static func executeRequests(
        session: TranslationSession,
        items: [OcrClusterInput]
    ) async throws -> [Int: String] {
        let requests = items.map {
            TranslationSession.Request(sourceText: $0.text, clientIdentifier: String($0.id))
        }
        let responses = try await session.translations(from: requests)
        var out: [Int: String] = [:]
        for (idx, resp) in responses.enumerated() {
            let cleaned = resp.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let cid = resp.clientIdentifier, let id = Int(cid) {
                out[id] = cleaned.isEmpty ? resp.sourceText : cleaned
            } else if idx < items.count {
                out[items[idx].id] = cleaned.isEmpty ? items[idx].text : cleaned
            }
        }
        return out
    }

    // MARK: - MainActor SwiftUI .translationTask Host Bridge (iOS 18.0+)

    private struct PendingTranslationJob {
        let items: [OcrClusterInput]
        let prepareOnly: Bool
        let finish: (Result<[Int: String], Error>) -> Void
    }

    @MainActor
    private final class BridgeState: ObservableObject {
        @Published var configuration: TranslationSession.Configuration?
    }

    @MainActor
    private struct BridgeView: View {
        @ObservedObject var state: BridgeState
        let onSession: (TranslationSession) async -> Void

        var body: some View {
            Color.clear
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .translationTask(state.configuration) { session in
                    await onSession(session)
                }
        }
    }

    @MainActor private var bridgeState: BridgeState?
    @MainActor private var hostController: UIHostingController<BridgeView>?
    @MainActor private var activeJob: PendingTranslationJob?
    @MainActor private var activeJobClaimed = false
    @MainActor private var isProcessingQueue = false
    @MainActor private var waiters: [CheckedContinuation<Void, Never>] = []

    private func runSwiftUIBatch(
        items: [OcrClusterInput],
        sourceLanguage: Locale.Language,
        sourceCode: String
    ) async throws -> [Int: String] {
        do {
            return try await runOnMainBridge(
                sourceLanguage: sourceLanguage,
                items: items,
                prepareOnly: false
            )
        } catch {
            throw Self.mapError(error, sourceCode: sourceCode)
        }
    }

    private func runSwiftUIPrepareOnly(sourceLanguage: Locale.Language) async throws {
        _ = try await runOnMainBridge(
            sourceLanguage: sourceLanguage,
            items: [],
            prepareOnly: true
        )
    }

    @MainActor
    private func runOnMainBridge(
        sourceLanguage: Locale.Language,
        items: [OcrClusterInput],
        prepareOnly: Bool
    ) async throws -> [Int: String] {
        while isProcessingQueue {
            await withCheckedContinuation { cont in
                waiters.append(cont)
            }
        }
        isProcessingQueue = true
        defer {
            isProcessingQueue = false
            if !waiters.isEmpty {
                let next = waiters.removeFirst()
                next.resume()
            }
        }

        guard ensureHostMounted() else {
            throw AppleTranslationError.noHostWindow
        }

        if let state = bridgeState, state.configuration != nil {
            state.configuration = nil
            try? await Task.sleep(nanoseconds: 25_000_000)
        }

        return try await withCheckedThrowingContinuation { continuation in
            MainActor.assumeIsolated {
                var completed = false
                var timeoutTask: Task<Void, Never>?

                @MainActor
                func completeOnce(_ res: Result<[Int: String], Error>) {
                    guard !completed else { return }
                    completed = true
                    timeoutTask?.cancel()
                    self.activeJob = nil
                    self.activeJobClaimed = false
                    self.bridgeState?.configuration = nil
                    continuation.resume(with: res)
                }

                self.activeJob = PendingTranslationJob(
                    items: items,
                    prepareOnly: prepareOnly,
                    finish: { res in
                        Task { @MainActor in
                            completeOnce(res)
                        }
                    }
                )
                self.activeJobClaimed = false

                let timeoutSeconds: UInt64 = prepareOnly ? 90 : 45
                timeoutTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: timeoutSeconds * 1_000_000_000)
                    if !Task.isCancelled {
                        completeOnce(.failure(AppleTranslationError.timedOut))
                    }
                }

                self.bridgeState?.configuration = TranslationSession.Configuration(
                    source: sourceLanguage,
                    target: Self.targetLanguage
                )
            }
        }
    }

    @MainActor
    private func handleBridgeSession(_ session: TranslationSession) async {
        guard !activeJobClaimed, let job = activeJob else { return }
        activeJobClaimed = true

        do {
            try await session.prepareTranslation()
            if job.prepareOnly {
                job.finish(.success([:]))
                return
            }
            let out = try await Self.executeRequests(session: session, items: job.items)
            job.finish(.success(out))
        } catch {
            job.finish(.failure(error))
        }
    }

    @MainActor
    private func ensureHostMounted() -> Bool {
        if let hc = hostController, hc.view.window != nil {
            return true
        }

        guard let rootVC = Self.activeRootViewController() else {
            return false
        }

        let state = bridgeState ?? BridgeState()
        self.bridgeState = state

        let swiftUIView = BridgeView(state: state) { [weak self] session in
            await self?.handleBridgeSession(session)
        }
        let hc = UIHostingController(rootView: swiftUIView)
        hc.view.backgroundColor = .clear
        hc.view.isUserInteractionEnabled = false
        hc.view.alpha = 0.011
        hc.view.frame = CGRect(x: 0, y: 0, width: 1, height: 1)

        rootVC.addChild(hc)
        rootVC.view.addSubview(hc.view)
        hc.didMove(toParent: rootVC)

        self.hostController = hc
        return true
    }

    @MainActor
    private static func activeRootViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let preferredScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        if let key = preferredScene?.windows.first(where: { $0.isKeyWindow })?.rootViewController {
            return key
        }
        return preferredScene?.windows.first?.rootViewController
    }

    // MARK: - Helpers

    private static func mapError(_ error: Error, sourceCode: String) -> Error {
        if let appleErr = error as? AppleTranslationError {
            return appleErr
        }
        if let tErr = error as? TranslationError {
            let label = displayName(for: sourceCode)
            if #available(iOS 26.0, *), case TranslationError.notInstalled = tErr {
                return AppleTranslationError.interrupted("Chưa cài gói offline \(label) → Tiếng Việt. Mở Cài đặt → chọn Apple Translation → bấm Tải gói offline.")
            }
            switch tErr {
            case .unsupportedLanguagePairing, .unsupportedSourceLanguage, .unsupportedTargetLanguage:
                return AppleTranslationError.unsupportedPair(label, "Tiếng Việt")
            case .unableToIdentifyLanguage:
                return AppleTranslationError.interrupted("Không nhận diện được ngôn ngữ đoạn chữ quá ngắn.")
            case .nothingToTranslate:
                return AppleTranslationError.interrupted("Không có nội dung chữ để dịch.")
            default:
                return AppleTranslationError.interrupted(tErr.localizedDescription)
            }
        }
        return AppleTranslationError.interrupted(error.localizedDescription)
    }

    private static func displayName(for code: String) -> String {
        switch code {
        case "ja": return "Tiếng Nhật"
        case "ko": return "Tiếng Hàn"
        case "zh-Hans": return "Tiếng Trung (Giản thể)"
        case "zh-Hant": return "Tiếng Trung (Phồn thể)"
        case "en": return "Tiếng Anh"
        case "fr": return "Tiếng Pháp"
        case "es": return "Tiếng Tây Ban Nha"
        case "de": return "Tiếng Đức"
        default: return code
        }
    }
}
