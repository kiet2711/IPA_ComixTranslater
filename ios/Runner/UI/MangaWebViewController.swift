import Foundation
import Observation
import SwiftUI
import UIKit
import WebKit

struct ExtractedWebImage: Identifiable, Equatable {
    let id: String
    let index: Int
    let url: String
    let width: Int
    let height: Int
}

struct ScanPreviewPayload: Equatable {
    let cropRect: CGRect
    let normalizedBoxes: [CGRect]
}

struct ViewportTranslateResult {
    let image: UIImage
    let cropRect: CGRect
    let bubbleCount: Int
    let croppedToComic: Bool
    let pairs: [TranslatedBubblePair]
}

@MainActor
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(delegate: WKScriptMessageHandler) { self.delegate = delegate }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

@MainActor
@Observable
final class MangaWebViewController: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {

    var currentUrl: String = ""
    var pageTitle: String = ""
    var estimatedProgress: Double = 0
    var canGoBack: Bool = false
    var canGoForward: Bool = false
    var blockedCount: Int = 0
    var isAutoImmersive: Bool = false
    var extractedImages: [ExtractedWebImage] = []

    @ObservationIgnored
    private var _webView: WKWebView?
    var webView: WKWebView {
        ensureWebView()
    }
    @ObservationIgnored
    private var progressObs: NSKeyValueObservation?
    @ObservationIgnored
    private var urlObs: NSKeyValueObservation?
    @ObservationIgnored
    private var titleObs: NSKeyValueObservation?
    @ObservationIgnored
    private var scrollOffsetObs: NSKeyValueObservation?
    @ObservationIgnored
    private var lastScrollY: CGFloat = 0
    @ObservationIgnored
    private var scrollDeltaAccumulator: CGFloat = 0
    @ObservationIgnored
    private var pendingAutoImmersive: Bool?
    @ObservationIgnored
    private var immersiveApplyWorkItem: DispatchWorkItem?
    @ObservationIgnored
    private var lastAdSignature: (Bool, Bool, Bool, Bool) = (true, true, true, true)
    @ObservationIgnored
    private var adBlockGeneration: Int = 0
    @ObservationIgnored
    private var lastProcessRecoveryAt: Date = .distantPast

    override init() {
        super.init()
        let s = AppSettingsStore.shared
        lastAdSignature = (s.adBlockEnabled, s.easyListEnabled, s.mangaPopupEnabled, s.cosmeticCssEnabled)
    }

    /// Creates `WKWebView` lazily once a `UIWindowScene` / `UIViewController` exists, avoiding
    /// pre-scene UIKit gesture initializer crashes on iOS 26.
    @discardableResult
    func ensureWebView() -> WKWebView {
        if let existing = _webView {
            return existing
        }

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.userContentController = WKUserContentController()

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.allowsBackForwardNavigationGestures = true
        wv.backgroundColor = UIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0)
        wv.isOpaque = false
        wv.scrollView.backgroundColor = UIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0)
        wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        self._webView = wv

        config.userContentController.add(WeakScriptHandler(delegate: self), name: "mangaBridge")
        wv.navigationDelegate = self
        wv.uiDelegate = self

        let s = AppSettingsStore.shared
        lastAdSignature = (s.adBlockEnabled, s.easyListEnabled, s.mangaPopupEnabled, s.cosmeticCssEnabled)
        setupObservers(for: wv)
        installUserScripts(on: wv)
        applyContentRuleLists(on: wv)
        return wv
    }

    deinit {
        progressObs?.invalidate()
        urlObs?.invalidate()
        titleObs?.invalidate()
        scrollOffsetObs?.invalidate()
        immersiveApplyWorkItem?.cancel()
    }

    private func setupObservers(for observedWebView: WKWebView) {
        progressObs = observedWebView.observe(\.estimatedProgress, options: .new) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, let wv = self._webView else { return }
                let p = wv.estimatedProgress
                if abs(self.estimatedProgress - p) > 0.01 || p == 0 || p == 1 {
                    self.estimatedProgress = p
                }
                let back = wv.canGoBack
                if self.canGoBack != back { self.canGoBack = back }
                let fwd = wv.canGoForward
                if self.canGoForward != fwd { self.canGoForward = fwd }
            }
        }
        urlObs = observedWebView.observe(\.url, options: .new) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, let wv = self._webView else { return }
                if let urlStr = wv.url?.absoluteString {
                    if self.currentUrl != urlStr {
                        self.currentUrl = urlStr
                    }
                    AppSettingsStore.shared.recordVisitedPage(url: urlStr, title: wv.title ?? "")
                }
                let back = wv.canGoBack
                if self.canGoBack != back { self.canGoBack = back }
                let fwd = wv.canGoForward
                if self.canGoForward != fwd { self.canGoForward = fwd }
            }
        }
        titleObs = observedWebView.observe(\.title, options: .new) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, let wv = self._webView else { return }
                let t = wv.title ?? ""
                if self.pageTitle != t {
                    self.pageTitle = t
                }
                if let urlStr = wv.url?.absoluteString {
                    AppSettingsStore.shared.recordVisitedPage(url: urlStr, title: t)
                }
            }
        }
        scrollOffsetObs = observedWebView.scrollView.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, let wv = self._webView else { return }
                let sv = wv.scrollView
                let y = sv.contentOffset.y
                let delta = y - self.lastScrollY
                self.lastScrollY = y

                // When bars are explicitly locked hidden, scroll gestures never restore chrome
                if AppSettingsStore.shared.lockReaderBarsHidden {
                    self.pendingAutoImmersive = nil
                    self.immersiveApplyWorkItem?.cancel()
                    return
                }

                if sv.isDragging || sv.isDecelerating {
                    if abs(delta) >= 0.5 && abs(delta) <= 120 {
                        if y <= 16 {
                            self.scrollDeltaAccumulator = 0
                            if self.isAutoImmersive {
                                self.pendingAutoImmersive = false
                            }
                        } else {
                            if (delta > 0 && self.scrollDeltaAccumulator < 0) || (delta < 0 && self.scrollDeltaAccumulator > 0) {
                                self.scrollDeltaAccumulator = 0
                            }
                            self.scrollDeltaAccumulator += delta

                            if self.scrollDeltaAccumulator > 36 && y > 45 && !self.isAutoImmersive {
                                self.pendingAutoImmersive = true
                                self.scrollDeltaAccumulator = 0
                            } else if self.scrollDeltaAccumulator < -26 && self.isAutoImmersive {
                                self.pendingAutoImmersive = false
                                self.scrollDeltaAccumulator = 0
                            }
                        }
                    } else if y <= 16 && self.isAutoImmersive {
                        self.pendingAutoImmersive = false
                    }
                } else if y <= 16 && self.isAutoImmersive {
                    self.pendingAutoImmersive = false
                }

                if self.pendingAutoImmersive != nil {
                    self.scheduleImmersiveTransitionIfSafe()
                }
            }
        }
    }

    private func scheduleImmersiveTransitionIfSafe() {
        immersiveApplyWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let wv = self._webView else { return }
            if wv.scrollView.isDragging {
                self.scheduleImmersiveTransitionIfSafe()
                return
            }
            guard let target = self.pendingAutoImmersive else { return }
            self.pendingAutoImmersive = nil
            if self.isAutoImmersive != target {
                self.isAutoImmersive = target
            }
        }
        immersiveApplyWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }

    // MARK: - Navigation & Config Sync

    func loadUrl(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized = (trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")) ? trimmed : "https://\(trimmed)"
        let encodedUrl: URL? = URL(string: normalized)
            ?? normalized.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap { URL(string: $0) }
        guard let url = encodedUrl else { return }

        blockedCount = 0
        isAutoImmersive = false
        pendingAutoImmersive = nil
        immersiveApplyWorkItem?.cancel()
        scrollDeltaAccumulator = 0
        currentUrl = url.absoluteString

        ensureWebView().load(URLRequest(url: url))
    }

    func goBack() {
        guard let wv = _webView, wv.canGoBack else { return }
        wv.goBack()
    }

    func goForward() {
        guard let wv = _webView, wv.canGoForward else { return }
        wv.goForward()
    }

    func reload() {
        _webView?.reload()
    }

    func syncConfigFromStore() {
        let s = AppSettingsStore.shared
        let nextSig = (s.adBlockEnabled, s.easyListEnabled, s.mangaPopupEnabled, s.cosmeticCssEnabled)
        guard let wv = _webView else {
            lastAdSignature = nextSig
            return
        }
        if nextSig != lastAdSignature {
            lastAdSignature = nextSig
            installUserScripts(on: wv)
            applyContentRuleLists(on: wv)
            if !currentUrl.isEmpty {
                wv.reload()
            }
        } else {
            rescanImages()
        }
    }

    func rescanImages() {
        guard let wv = _webView else { return }
        let s = AppSettingsStore.shared
        let opts: [String: Any] = [
            "ignoreHeaderFooterNav": s.ignoreHeaderFooterNav,
            "centerColumnOnly": s.centerColumnOnly,
            "filterSmallIcons": s.filterSmallIconsAndBanners,
        ]
        if let jsonData = try? JSONSerialization.data(withJSONObject: opts),
           let jsonStr = String(data: jsonData, encoding: .utf8) {
            wv.evaluateJavaScript("window.__ttApi && window.__ttApi.rescan(\(jsonStr));")
        }
    }

    // MARK: - Viewport & Chapter Capture Helpers

    func prepareCleanSnapshot(keepHidden: Bool = false) async -> (cropRect: CGRect, croppedToComic: Bool) {
        let bounds = webView.bounds
        guard bounds.width > 10, bounds.height > 10 else {
            return (bounds, false)
        }
        let jsCall = keepHidden
            ? "window.__ttApi && window.__ttApi.prepareCleanSnapshot({keepHidden: true})"
            : "window.__ttApi && window.__ttApi.prepareCleanSnapshot()"

        return await withCheckedContinuation { cont in
            webView.evaluateJavaScript(jsCall) { jsValue, _ in
                var cropRect = bounds
                var croppedToComic = false
                if let dict = jsValue as? [String: Any],
                   let x = dict["x"] as? Double,
                   let y = dict["y"] as? Double,
                   let w = dict["width"] as? Double,
                   let h = dict["height"] as? Double {
                    let vpW = (dict["viewportW"] as? Double) ?? Double(bounds.width)
                    let vpH = (dict["viewportH"] as? Double) ?? Double(bounds.height)
                    let scaleX = vpW > 1 ? (bounds.width / CGFloat(vpW)) : 1.0
                    let scaleY = vpH > 1 ? (bounds.height / CGFloat(vpH)) : 1.0
                    let candidate = CGRect(
                        x: CGFloat(x) * scaleX,
                        y: CGFloat(y) * scaleY,
                        width: CGFloat(w) * scaleX,
                        height: CGFloat(h) * scaleY
                    ).intersection(bounds)
                    if candidate.width >= 60 && candidate.height >= 60 {
                        cropRect = candidate
                        croppedToComic = (dict["croppedToComic"] as? Bool) ?? false
                    }
                }
                cont.resume(returning: (cropRect, croppedToComic))
            }
        }
    }

    func restoreAfterSnapshot() async {
        guard let wv = _webView else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            wv.evaluateJavaScript("window.__ttApi && window.__ttApi.restoreAfterSnapshot()") { _, _ in
                cont.resume()
            }
        }
    }

    func getScrollMetrics() async -> (scrollY: Double, scrollHeight: Double, viewportW: Double, viewportH: Double, maxScrollY: Double) {
        let fallbackH = Double(max(400, webView.bounds.height))
        let fallbackW = Double(max(320, webView.bounds.width))
        return await withCheckedContinuation { cont in
            webView.evaluateJavaScript("window.__ttApi && window.__ttApi.getScrollMetrics()") { val, _ in
                if let dict = val as? [String: Any] {
                    cont.resume(returning: (
                        scrollY: dict["scrollY"] as? Double ?? 0,
                        scrollHeight: dict["scrollHeight"] as? Double ?? fallbackH,
                        viewportW: dict["viewportW"] as? Double ?? fallbackW,
                        viewportH: dict["viewportH"] as? Double ?? fallbackH,
                        maxScrollY: dict["maxScrollY"] as? Double ?? 0
                    ))
                } else {
                    cont.resume(returning: (0, fallbackH, fallbackW, fallbackH, 0))
                }
            }
        }
    }

    @discardableResult
    func scrollToY(_ targetY: Double) async -> (scrollY: Double, maxScrollY: Double, allVisibleImagesLoaded: Bool) {
        await withCheckedContinuation { cont in
            webView.evaluateJavaScript("window.__ttApi && window.__ttApi.scrollToY(\(targetY))") { val, _ in
                if let dict = val as? [String: Any] {
                    cont.resume(returning: (
                        scrollY: dict["scrollY"] as? Double ?? targetY,
                        maxScrollY: dict["maxScrollY"] as? Double ?? targetY,
                        allVisibleImagesLoaded: dict["allVisibleImagesLoaded"] as? Bool ?? true
                    ))
                } else {
                    cont.resume(returning: (targetY, targetY, true))
                }
            }
        }
    }

    func takeCleanSnapshot(cropRect: CGRect, targetWidth: Double) async -> UIImage? {
        let cfg = WKSnapshotConfiguration()
        cfg.rect = cropRect
        cfg.snapshotWidth = NSNumber(value: Int(targetWidth.rounded()))
        cfg.afterScreenUpdates = true
        return await withCheckedContinuation { cont in
            webView.takeSnapshot(with: cfg) { image, _ in
                cont.resume(returning: image)
            }
        }
    }

    func captureCleanViewportAndTranslate(
        settings: AppSettingsStore,
        onScanPreview: @escaping (ScanPreviewPayload) -> Void
    ) async throws -> ViewportTranslateResult {
        guard settings.useAppleVisionOcr else {
            throw NSError(domain: "TruyenTranslator", code: 1, userInfo: [NSLocalizedDescriptionKey: "OCR đang tắt trong Cài đặt."])
        }
        if settings.selectedModel != .appleTranslationOffline,
           settings.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw NSError(domain: "TruyenTranslator", code: 2, userInfo: [NSLocalizedDescriptionKey: "Chưa có Gemini API Key. Hãy nhập key trong tab Cài đặt."])
        }

        let bounds = webView.bounds
        guard bounds.width > 10, bounds.height > 10 else {
            throw NSError(domain: "TruyenTranslator", code: 3, userInfo: [NSLocalizedDescriptionKey: "Trình duyệt chưa sẵn sàng để chụp."])
        }

        let prep = await prepareCleanSnapshot(keepHidden: false)
        let cropRect = prep.cropRect
        let targetWidth = min(max(Double(cropRect.width) * 2.2, 720.0), 1080.0)
        let snapshot = await takeCleanSnapshot(cropRect: cropRect, targetWidth: targetWidth)
        await restoreAfterSnapshot()

        guard let image = snapshot else {
            throw NSError(domain: "TruyenTranslator", code: 4, userInfo: [NSLocalizedDescriptionKey: "Không chụp được ảnh từ trang web."])
        }

        let modelId = settings.selectedModel.rawValue
        let inpaintId = settings.inpaintStrategy.rawValue
        let detectorId = settings.detectorStrategy.rawValue
        let ocrId = settings.ocrEngine.rawValue
        let apiKey = settings.geminiApiKey
        let style = settings.translationStyle
        let offLang = settings.offlineSourceLanguage
        let fontPt = settings.translatedFontSize
        let fontName = settings.translatedFontName
        let autoFont = settings.autoFontSizeBySource
        let comicUpper = settings.comicUppercaseDialogue
        let vertManga = settings.verticalMangaText
        let grpBubbles = settings.groupSpeechBubbles

        return try await withCheckedThrowingContinuation { cont in
            MangaVisionInpainter.shared.translateSnapshotUIImage(
                image,
                modelId: modelId,
                inpaintModelId: inpaintId,
                detectorModelId: detectorId,
                ocrEngine: ocrId,
                apiKey: apiKey,
                translationStyle: style,
                offlineSourceLanguage: offLang,
                fontSizeScale: fontPt,
                fontName: fontName,
                autoFontSizeBySource: autoFont,
                comicUppercaseDialogue: comicUpper,
                verticalMangaText: vertManga,
                groupSpeechBubbles: grpBubbles,
                onDetectedPreview: { boxes in
                    onScanPreview(ScanPreviewPayload(cropRect: cropRect, normalizedBoxes: boxes))
                }
            ) { result in
                switch result {
                case .failure(let err):
                    cont.resume(throwing: err)
                case .success(let (outData, count, pairs)):
                    guard let outImg = UIImage(data: outData) else {
                        cont.resume(throwing: MangaPipelineError.invalidImageData)
                        return
                    }
                    cont.resume(returning: ViewportTranslateResult(
                        image: outImg,
                        cropRect: cropRect,
                        bubbleCount: count,
                        croppedToComic: prep.croppedToComic,
                        pairs: pairs
                    ))
                }
            }
        }
    }

    func fetchImageData(url: String) async throws -> Data {
        let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
        let referer = webView.url?.absoluteString
        let ua = webView.customUserAgent
        return try await withCheckedThrowingContinuation { cont in
            MangaVisionInpainter.shared.fetchImageData(
                imageUrl: url,
                refererUrl: referer,
                inlineDataUrl: nil,
                cookieStore: cookieStore,
                userAgent: ua
            ) { res in
                cont.resume(with: res)
            }
        }
    }

    // MARK: - AdBlock Compilation & User Scripts

    private func installUserScripts(on targetWebView: WKWebView) {
        let ucc = targetWebView.configuration.userContentController
        ucc.removeAllUserScripts()

        let cfg = AppSettingsStore.shared
        if cfg.adBlockEnabled {
            let cosmeticJs = AdBlockRules.buildCosmeticScript(
                blockPopups: cfg.mangaPopupEnabled,
                hideEmptyAdBoxes: cfg.cosmeticCssEnabled
            )
            ucc.addUserScript(WKUserScript(source: cosmeticJs, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }

        ucc.addUserScript(WKUserScript(source: MangaPageScript.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    private func applyContentRuleLists(on targetWebView: WKWebView) {
        adBlockGeneration += 1
        let gen = adBlockGeneration

        let ucc = targetWebView.configuration.userContentController
        ucc.removeAllContentRuleLists()

        let cfg = AppSettingsStore.shared
        guard cfg.adBlockEnabled, let store = WKContentRuleListStore.default() else { return }

        let easyEnabled = cfg.easyListEnabled
        let cosmeticEnabled = cfg.cosmeticCssEnabled
        let popupEnabled = cfg.mangaPopupEnabled

        @MainActor
        func addRuleListIfCurrent(_ list: WKContentRuleList) {
            guard self.adBlockGeneration == gen, let wv = self._webView else { return }
            wv.configuration.userContentController.add(list)
        }

        func installRuleList(
            identifier: String,
            fallbackIdentifier: String? = nil,
            loadJson: @escaping @Sendable () -> (primary: String?, fallback: String?)
        ) {
            store.lookUpContentRuleList(forIdentifier: identifier) { cachedList, _ in
                if let cachedList {
                    DispatchQueue.main.async {
                        addRuleListIfCurrent(cachedList)
                    }
                    return
                }

                Task.detached(priority: .utility) {
                    let payload = loadJson()
                    guard let primary = payload.primary, !primary.isEmpty else { return }

                    await MainActor.run {
                        guard self.adBlockGeneration == gen else { return }
                        store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: primary) { ruleList, error in
                            if let ruleList {
                                DispatchQueue.main.async {
                                    addRuleListIfCurrent(ruleList)
                                }
                                return
                            }
                            if let error {
                                NSLog("AdBlock \(identifier) compile warning: \(error.localizedDescription)")
                            }
                            guard let fallback = payload.fallback, !fallback.isEmpty else { return }
                            let fbId = fallbackIdentifier ?? "\(identifier)Fallback"
                            store.compileContentRuleList(forIdentifier: fbId, encodedContentRuleList: fallback) { fallbackList, _ in
                                if let fallbackList {
                                    DispatchQueue.main.async {
                                        addRuleListIfCurrent(fallbackList)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        if easyEnabled {
            installRuleList(identifier: "TruyenEasyListNetworkV3") {
                (AdBlockRules.loadEasyListNetworkJson(), AdBlockRules.easyListJson)
            }
        }
        if cosmeticEnabled {
            installRuleList(identifier: "TruyenEasyListCosmeticV2") {
                (AdBlockRules.loadEasyListCosmeticJson(), nil)
            }
        }
        if popupEnabled {
            installRuleList(identifier: "TruyenMangaPopupRulesV2") {
                (AdBlockRules.mangaPopupJson, nil)
            }
        }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "mangaBridge",
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else {
            return
        }

        switch type {
        case "adBlocked":
            let delta = body["count"] as? Int ?? 1
            blockedCount += delta
        case "extractedImages":
            if let list = body["images"] as? [[String: Any]] {
                extractedImages = list.compactMap { item in
                    guard let id = item["id"] as? String,
                          let index = item["index"] as? Int,
                          let url = item["url"] as? String else { return nil }
                    let w = item["width"] as? Int ?? 0
                    let h = item["height"] as? Int ?? 0
                    return ExtractedWebImage(id: id, index: index, url: url, width: w, height: h)
                }
            }
        default:
            break
        }
    }

    // MARK: - WKNavigationDelegate & WKUIDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        rescanImages()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }
        NSLog("WKWebView didFail: \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }
        NSLog("WKWebView didFailProvisionalNavigation: \(error.localizedDescription)")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let now = Date()
        guard now.timeIntervalSince(lastProcessRecoveryAt) >= 5.0 else { return }
        lastProcessRecoveryAt = now
        if webView.url != nil {
            webView.reload()
        } else if let fallback = URL(string: currentUrl) {
            webView.load(URLRequest(url: fallback))
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        if AppSettingsStore.shared.adBlockEnabled,
           let url = navigationAction.request.url,
           AdBlockRules.isLikelyAdUrl(url) {
            blockedCount += 1
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let targetUrl = navigationAction.request.url else { return nil }
        let s = AppSettingsStore.shared
        if s.adBlockEnabled && s.mangaPopupEnabled {
            let currentHost = webView.url?.host?.lowercased() ?? ""
            let targetHost = targetUrl.host?.lowercased() ?? ""
            let isCrossOrigin = !currentHost.isEmpty
                && !targetHost.isEmpty
                && targetHost != currentHost
                && !targetHost.hasSuffix(".\(currentHost)")
            if AdBlockRules.isLikelyAdUrl(targetUrl) || isCrossOrigin {
                blockedCount += 1
                return nil
            }
        }
        webView.load(navigationAction.request)
        return nil
    }
}

final class MangaWebViewHostController: UIViewController {
    let controller: MangaWebViewController

    init(controller: MangaWebViewController) {
        self.controller = controller
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0)
        if view.window != nil {
            attachWebViewIfNeeded()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if view.window != nil || !controller.currentUrl.isEmpty {
            attachWebViewIfNeeded()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        attachWebViewIfNeeded()
    }

    private func attachWebViewIfNeeded() {
        let webView = controller.ensureWebView()
        if webView.superview !== view {
            webView.removeFromSuperview()
            webView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(webView)
            NSLayoutConstraint.activate([
                webView.topAnchor.constraint(equalTo: view.topAnchor),
                webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
        }
    }
}

struct MangaWebViewRepresentable: UIViewControllerRepresentable {
    let controller: MangaWebViewController

    func makeUIViewController(context: Context) -> MangaWebViewHostController {
        MangaWebViewHostController(controller: controller)
    }

    func updateUIViewController(_ uiViewController: MangaWebViewHostController, context: Context) {}
}
