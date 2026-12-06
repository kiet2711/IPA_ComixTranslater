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

struct ChapterMediaItem: Sendable {
    let index: Int
    let url: String
    let kind: String
    let canvasId: String?
    let width: Int
    let height: Int
    let topDoc: Double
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

    private struct AdBlockConfigSignature: Equatable {
        let adBlockEnabled: Bool
        let abpvnEnabled: Bool
        let adGuardBaseEnabled: Bool
        let adGuardMobileEnabled: Bool
        let uBlockShieldEnabled: Bool
        let easyListEnabled: Bool
        let mangaPopupEnabled: Bool
        let cosmeticCssEnabled: Bool
        let whitelistedDomains: Set<String>
        let adBlockDomainOverrides: [String: Bool]
        let popupDomainOverrides: [String: Bool]
        let rulesRevision: Int

        @MainActor
        static func current() -> AdBlockConfigSignature {
            let s = AppSettingsStore.shared
            return AdBlockConfigSignature(
                adBlockEnabled: s.adBlockEnabled,
                abpvnEnabled: s.abpvnEnabled,
                adGuardBaseEnabled: s.adGuardBaseEnabled,
                adGuardMobileEnabled: s.adGuardMobileEnabled,
                uBlockShieldEnabled: s.uBlockShieldEnabled,
                easyListEnabled: s.easyListEnabled,
                mangaPopupEnabled: s.mangaPopupEnabled,
                cosmeticCssEnabled: s.cosmeticCssEnabled,
                whitelistedDomains: s.adBlockWhitelistedDomains,
                adBlockDomainOverrides: s.adBlockDomainOverrides,
                popupDomainOverrides: s.popupDomainOverrides,
                rulesRevision: AdBlockEngineManager.shared.rulesRevision
            )
        }
    }

    var currentUrl: String = ""
    var pageTitle: String = ""
    var estimatedProgress: Double = 0
    var canGoBack: Bool = false
    var canGoForward: Bool = false
    var blockedCount: Int = 0
    var extractedImages: [ExtractedWebImage] = []
    var lastLoadError: String? = nil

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
    private var lastAdSignature: AdBlockConfigSignature = AdBlockConfigSignature(
        adBlockEnabled: true,
        abpvnEnabled: true,
        adGuardBaseEnabled: true,
        adGuardMobileEnabled: true,
        uBlockShieldEnabled: true,
        easyListEnabled: true,
        mangaPopupEnabled: true,
        cosmeticCssEnabled: true,
        whitelistedDomains: [],
        adBlockDomainOverrides: [:],
        popupDomainOverrides: [:],
        rulesRevision: 0
    )
    @ObservationIgnored
    private var adBlockGeneration: Int = 0
    @ObservationIgnored
    private nonisolated let adBlockGenLock = NSLock()
    @ObservationIgnored
    private nonisolated(unsafe) var sharedAdBlockGen: Int = 0
    @ObservationIgnored
    private var lastProcessRecoveryAt: Date = .distantPast
    @ObservationIgnored
    private var lastUserTypedLoadAt: Date = .distantPast
    @ObservationIgnored
    private var lastUserTypedHost: String = ""
    @ObservationIgnored
    private var hasFinishedMainLoad: Bool = false
    @ObservationIgnored
    private var mainLoadFinishedAt: Date = .distantPast
    @ObservationIgnored
    private var lastTrustedClickHref: String?
    @ObservationIgnored
    private var lastTrustedClickAt: Date = .distantPast
    @ObservationIgnored
    private var currentPageExceptions: [String] = []
    @ObservationIgnored
    private var currentPageGenericHide: Bool = false
    @ObservationIgnored
    private var currentPageDomainCss: String = ""
    @ObservationIgnored
    private var activeRuleListsEnabled: Bool = true
    @ObservationIgnored
    private var installedUserScriptsHost: String = ""
    @ObservationIgnored
    private var installedUserScriptsAdsEnabled: Bool = true
    @ObservationIgnored
    private var installedUserScriptsPopupEnabled: Bool = true
    @ObservationIgnored
    private var installedUserScriptsRevision: Int = -1
    @ObservationIgnored
    private var installedUserScriptsHadEngineReady: Bool = false

    override init() {
        super.init()
        let s = AppSettingsStore.shared
        lastAdSignature = AdBlockConfigSignature.current()
        AdBlockEngineManager.shared.ensureEngineReady(
            abpvn: s.abpvnEnabled,
            adGuardBase: s.adGuardBaseEnabled,
            adGuardMobile: s.adGuardMobileEnabled,
            uBlockShield: s.uBlockShieldEnabled
        ) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let wv = self._webView else { return }
                if !self.installedUserScriptsHadEngineReady {
                    self.installUserScripts(on: wv)
                }
            }
        }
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
        let themeBg = AppSettingsStore.shared.appTheme.webBackgroundUIColor
        wv.allowsBackForwardNavigationGestures = true
        wv.backgroundColor = themeBg
        wv.isOpaque = false
        wv.scrollView.backgroundColor = themeBg
        wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        self._webView = wv

        config.userContentController.add(WeakScriptHandler(delegate: self), name: "mangaBridge")
        wv.navigationDelegate = self
        wv.uiDelegate = self

        let s = AppSettingsStore.shared
        lastAdSignature = AdBlockConfigSignature.current()
        AdBlockEngineManager.shared.ensureEngineReady(
            abpvn: s.abpvnEnabled,
            adGuardBase: s.adGuardBaseEnabled,
            adGuardMobile: s.adGuardMobileEnabled,
            uBlockShield: s.uBlockShieldEnabled
        )
        AdBlockEngineManager.shared.updateIfStaleInBackground(lastUpdatedAt: s.adBlockLastUpdatedAt) { [weak self] in
            Task { @MainActor [weak self] in
                self?.syncConfigFromStore()
            }
        }
        setupObservers(for: wv)
        installUserScripts(on: wv)
        applyContentRuleLists(on: wv)
        return wv
    }

    deinit {
        progressObs?.invalidate()
        urlObs?.invalidate()
        titleObs?.invalidate()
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
        lastLoadError = nil
        hasFinishedMainLoad = false
        mainLoadFinishedAt = .distantPast
        currentUrl = url.absoluteString
        lastUserTypedLoadAt = Date()
        lastUserTypedHost = (url.host ?? "").lowercased()

        let s = AppSettingsStore.shared
        if !AdBlockEngineManager.shared.isEngineReady {
            AdBlockEngineManager.shared.loadCachedDatSyncIfNeeded(
                abpvn: s.abpvnEnabled,
                adGuardBase: s.adGuardBaseEnabled,
                adGuardMobile: s.adGuardMobileEnabled,
                uBlockShield: s.uBlockShieldEnabled
            )
        }
        let wv = ensureWebView()
        wv.stopLoading()
        let targetAdsOn = s.isAdBlockEnabled(for: lastUserTypedHost)
        let targetPopupOn = s.isPopupBlockEnabled(for: lastUserTypedHost)
        if targetAdsOn != activeRuleListsEnabled {
            applyContentRuleLists(on: wv, overrideAdsEnabled: targetAdsOn)
        }
        installUserScripts(
            on: wv,
            forUrl: url,
            overrideAdsEnabled: targetAdsOn,
            overridePopupEnabled: targetPopupOn
        )
        wv.load(URLRequest(url: url))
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
        lastLoadError = nil
        _webView?.reload()
    }

    func syncConfigFromStore() {
        let s = AppSettingsStore.shared
        let themeBg = s.appTheme.webBackgroundUIColor
        _webView?.backgroundColor = themeBg
        _webView?.scrollView.backgroundColor = themeBg
        _webView?.superview?.backgroundColor = themeBg
        AdBlockEngineManager.shared.ensureEngineReady(
            abpvn: s.abpvnEnabled,
            adGuardBase: s.adGuardBaseEnabled,
            adGuardMobile: s.adGuardMobileEnabled,
            uBlockShield: s.uBlockShieldEnabled
        )
        let nextSig = AdBlockConfigSignature.current()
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

    // MARK: - Direct Chapter Media Collection & Fetching

    func collectChapterMedia(minDocY: Double = 0) async -> [ChapterMediaItem] {
        var items = await evalCollectChapterMedia(minDocY: minDocY)
        if items.count < 2 {
            let metrics = await getScrollMetrics()
            if metrics.maxScrollY > metrics.viewportH * 1.4 {
                let originalY = metrics.scrollY
                _ = await evalJs("window.__ttApi && window.__ttApi.nudgeLazyImages && window.__ttApi.nudgeLazyImages()")
                _ = await scrollToY(min(metrics.maxScrollY, originalY + metrics.viewportH))
                try? await Task.sleep(for: .milliseconds(280))
                let retried = await evalCollectChapterMedia(minDocY: minDocY)
                if retried.count > items.count {
                    items = retried
                }
                _ = await scrollToY(originalY)
            }
        }
        return items
    }

    private func evalCollectChapterMedia(minDocY: Double) async -> [ChapterMediaItem] {
        await withCheckedContinuation { cont in
            let js = "window.__ttApi && window.__ttApi.collectChapterMedia ? window.__ttApi.collectChapterMedia({minDocY: \(minDocY)}) : []"
            webView.evaluateJavaScript(js) { val, _ in
                guard let arr = val as? [[String: Any]] else {
                    cont.resume(returning: [])
                    return
                }
                let parsed: [ChapterMediaItem] = arr.compactMap { dict in
                    guard let url = dict["url"] as? String, !url.isEmpty else { return nil }
                    let idx = dict["index"] as? Int ?? 0
                    let kind = dict["kind"] as? String ?? "img"
                    let cid = dict["canvasId"] as? String
                    let w = dict["width"] as? Int ?? 0
                    let h = dict["height"] as? Int ?? 0
                    let topDoc = (dict["topDoc"] as? Double) ?? Double(dict["topDoc"] as? Int ?? 0)
                    return ChapterMediaItem(
                        index: idx,
                        url: url,
                        kind: kind,
                        canvasId: cid,
                        width: w,
                        height: h,
                        topDoc: topDoc
                    )
                }
                cont.resume(returning: parsed)
            }
        }
    }

    private func evalJs(_ js: String) async -> Any? {
        await withCheckedContinuation { cont in
            webView.evaluateJavaScript(js) { val, _ in
                cont.resume(returning: val)
            }
        }
    }

    func currentUserAgent() -> String {
        _webView?.customUserAgent ?? ""
    }

    func currentCookieHeader(for url: URL) async -> String? {
        guard let store = _webView?.configuration.websiteDataStore.httpCookieStore else {
            return nil
        }
        let allCookies = await store.allCookies()
        let host = (url.host ?? "").lowercased()
        let path = url.path.isEmpty ? "/" : url.path
        let isSecure = url.scheme?.lowercased() == "https"
        let now = Date()
        let matching = allCookies.filter { cookie in
            if let exp = cookie.expiresDate, exp < now { return false }
            if cookie.isSecure && !isSecure { return false }
            let dom = cookie.domain.lowercased()
            let domainMatches: Bool
            if dom.hasPrefix(".") {
                let bare = String(dom.dropFirst())
                domainMatches = host == bare || host.hasSuffix("." + bare)
            } else {
                domainMatches = host == dom
            }
            guard domainMatches else { return false }
            return path.hasPrefix(cookie.path) || cookie.path == "/"
        }
        guard !matching.isEmpty else { return nil }
        return HTTPCookie.requestHeaderFields(with: matching)["Cookie"]
    }

    func fetchImageDataViaWebView(url: String, kind: String, canvasId: String?) async -> Data? {
        if url.hasPrefix("data:image/") {
            return Self.decodeBase64DataUrl(url)
        }
        guard let wv = _webView else { return nil }
        let jsBody = """
        if (kind === 'canvas' && canvasId) {
          const c = document.querySelector('[data-tt-canvas-id="' + canvasId + '"]');
          if (!c) return null;
          try {
            return c.toDataURL('image/jpeg', 0.92);
          } catch (e) {
            return null;
          }
        }
        if (targetUrl) {
          try {
            const resp = await fetch(targetUrl, { credentials: 'include' });
            if (resp && resp.ok) {
              const blob = await resp.blob();
              if (blob && blob.size > 0) {
                const dataUrl = await new Promise((resolve) => {
                  const fr = new FileReader();
                  fr.onloadend = () => resolve(typeof fr.result === 'string' ? fr.result : null);
                  fr.onerror = () => resolve(null);
                  fr.readAsDataURL(blob);
                });
                if (dataUrl) return dataUrl;
              }
            }
          } catch (e) {}
          const imgs = document.querySelectorAll('img');
          for (const img of imgs) {
            const cur = img.currentSrc || img.src || '';
            if (cur === targetUrl && img.complete && img.naturalWidth > 0) {
              try {
                const cv = document.createElement('canvas');
                cv.width = img.naturalWidth;
                cv.height = img.naturalHeight;
                const ctx = cv.getContext('2d');
                if (ctx) {
                  ctx.drawImage(img, 0, 0);
                  return cv.toDataURL('image/jpeg', 0.92);
                }
              } catch (e) {}
            }
          }
        }
        return null;
        """
        let args: [String: Any] = [
            "targetUrl": url,
            "kind": kind,
            "canvasId": canvasId ?? "",
        ]
        do {
            let result = try await wv.callAsyncJavaScript(
                jsBody,
                arguments: args,
                in: nil,
                contentWorld: .page
            )
            guard let dataUrl = result as? String, !dataUrl.isEmpty else {
                return nil
            }
            return Self.decodeBase64DataUrl(dataUrl)
        } catch {
            return nil
        }
    }

    private nonisolated static func decodeBase64DataUrl(_ dataUrl: String) -> Data? {
        guard let comma = dataUrl.firstIndex(of: ",") else { return nil }
        let meta = dataUrl[..<comma].lowercased()
        guard meta.contains(";base64") else { return nil }
        let b64 = String(dataUrl[dataUrl.index(after: comma)...])
        return Data(base64Encoded: b64, options: .ignoreUnknownCharacters)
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
        let targetWidth = min(max(Double(cropRect.width) * 2.6, 960.0), 1440.0)
        let snapshot = await takeCleanSnapshot(cropRect: cropRect, targetWidth: targetWidth)
        await restoreAfterSnapshot()

        guard let image = snapshot else {
            throw NSError(domain: "TruyenTranslator", code: 4, userInfo: [NSLocalizedDescriptionKey: "Không chụp được ảnh từ trang web."])
        }

        let modelId = settings.selectedModel.rawValue
        let inpaintId = settings.effectiveInpaintModelId
        let detectorId = settings.effectiveDetectorModelId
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

    private func currentPageHost(for webView: WKWebView? = nil) -> String {
        let wv = webView ?? _webView
        return (wv?.url?.host ?? URL(string: currentUrl)?.host ?? "").lowercased()
    }

    private func isHostWhitelisted(_ host: String) -> Bool {
        let lower = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return AppSettingsStore.shared.isDomainWhitelisted(lower)
    }

    private func matchesRecentTrustedClick(_ targetUrl: URL) -> Bool {
        guard let href = lastTrustedClickHref,
              Date().timeIntervalSince(lastTrustedClickAt) <= 1.2 else {
            return false
        }
        if href == targetUrl.absoluteString {
            return true
        }
        guard let clicked = URL(string: href) else { return false }
        return (clicked.host ?? "").lowercased() == (targetUrl.host ?? "").lowercased()
            && clicked.path == targetUrl.path
    }

    private func bumpAdBlockGeneration() -> Int {
        adBlockGeneration += 1
        let gen = adBlockGeneration
        adBlockGenLock.withLock {
            sharedAdBlockGen = gen
        }
        return gen
    }

    private func buildDomainScopedScriptletJs(scriptlets: String, host: String) -> String {
        let regDomain = AdBlockRules.registrableDomain(for: host)
        guard let hostData = try? JSONSerialization.data(withJSONObject: [host, regDomain]),
              let hostArr = String(data: hostData, encoding: .utf8) else {
            return ""
        }
        return """
        (function() {
          var pair = \(hostArr);
          var allowedHost = pair[0] || '';
          var allowedReg = pair[1] || '';
          var cur = (location.hostname || '').toLowerCase();
          var matched = (allowedHost && (cur === allowedHost || cur.endsWith('.' + allowedHost)))
            || (allowedReg && (cur === allowedReg || cur.endsWith('.' + allowedReg)));
          if (!matched) return;
          \(scriptlets)
        })();
        """
    }

    private func buildDocumentStartStyleScript(id: String, css: String) -> String? {
        guard !css.isEmpty,
              let idData = try? JSONSerialization.data(withJSONObject: [id]),
              let cssData = try? JSONSerialization.data(withJSONObject: [css]),
              let idArr = String(data: idData, encoding: .utf8),
              let cssArr = String(data: cssData, encoding: .utf8) else {
            return nil
        }
        return """
        (function() {
          var styleId = \(idArr)[0];
          var cssText = \(cssArr)[0];
          var observer = null;
          function ensureStyle() {
            var head = document.head;
            if (!head) return false;
            var el = document.getElementById(styleId);
            if (!el) {
              el = document.createElement('style');
              el.id = styleId;
              el.textContent = cssText;
            }
            if (el.parentNode !== head) {
              head.appendChild(el);
            }
            if (observer) {
              observer.disconnect();
              observer = null;
            }
            return true;
          }
          if (!ensureStyle()) {
            var root = document.documentElement;
            if (root && typeof MutationObserver === 'function') {
              observer = new MutationObserver(function() {
                ensureStyle();
              });
              observer.observe(root, { childList: true });
            }
            document.addEventListener('DOMContentLoaded', ensureStyle, { once: true });
          }
        })();
        """
    }

    private func installUserScripts(
        on targetWebView: WKWebView,
        forUrl targetUrl: URL? = nil,
        overrideAdsEnabled: Bool? = nil,
        overridePopupEnabled: Bool? = nil
    ) {
        let ucc = targetWebView.configuration.userContentController
        ucc.removeAllUserScripts()

        let cfg = AppSettingsStore.shared
        let effectiveUrl = targetUrl ?? targetWebView.url ?? URL(string: currentUrl)
        let host = (effectiveUrl?.host ?? "").lowercased()
        let adsOn = overrideAdsEnabled ?? cfg.isAdBlockEnabled(for: host)
        let popupOn = overridePopupEnabled ?? cfg.isPopupBlockEnabled(for: host)
        installedUserScriptsHost = host
        installedUserScriptsAdsEnabled = adsOn
        installedUserScriptsPopupEnabled = popupOn
        installedUserScriptsRevision = AdBlockEngineManager.shared.rulesRevision
        installedUserScriptsHadEngineReady = AdBlockEngineManager.shared.isEngineReady

        currentPageExceptions = []
        currentPageGenericHide = false
        currentPageDomainCss = ""

        if adsOn {
            if cfg.cosmeticCssEnabled,
               let urlStr = effectiveUrl?.absoluteString,
               !urlStr.isEmpty,
               !host.isEmpty,
               let cos = AdBlockEngineManager.shared.cosmeticResources(for: urlStr) {
                currentPageExceptions = cos.exceptions
                currentPageGenericHide = cos.generichide

                if !cos.injectedScript.isEmpty {
                    let scoped = buildDomainScopedScriptletJs(scriptlets: cos.injectedScript, host: host)
                    if !scoped.isEmpty {
                        ucc.addUserScript(WKUserScript(source: scoped, injectionTime: .atDocumentStart, forMainFrameOnly: false))
                    }
                }

                let css = buildCssBlocks(hideSelectors: cos.hideSelectors, proceduralCss: cos.proceduralCss)
                currentPageDomainCss = css
                if let styleJs = buildDocumentStartStyleScript(id: "tt-adblock-domain-css", css: css) {
                    ucc.addUserScript(WKUserScript(source: styleJs, injectionTime: .atDocumentStart, forMainFrameOnly: true))
                }
            }
        }

        if adsOn || popupOn {
            let cosmeticJs = AdBlockRules.buildCosmeticScript(
                blockPopups: popupOn,
                hideEmptyAdBoxes: adsOn && cfg.cosmeticCssEnabled
            )
            ucc.addUserScript(WKUserScript(source: cosmeticJs, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }

        ucc.addUserScript(WKUserScript(source: MangaPageScript.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    private func applyContentRuleLists(on targetWebView: WKWebView, overrideAdsEnabled: Bool? = nil) {
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
            return
        }
        let gen = bumpAdBlockGeneration()

        let ucc = targetWebView.configuration.userContentController
        ucc.removeAllContentRuleLists()

        let cfg = AppSettingsStore.shared
        let adsOn = overrideAdsEnabled ?? cfg.isAdBlockEnabled(for: currentPageHost(for: targetWebView))
        activeRuleListsEnabled = adsOn
        guard let store = WKContentRuleListStore.default() else { return }
        AdBlockEngineManager.shared.purgeLegacyRuleLists(store: store)
        guard adsOn else { return }

        let abpvnEnabled = cfg.abpvnEnabled
        let adGuardBaseEnabled = cfg.adGuardBaseEnabled
        let adGuardEnabled = cfg.adGuardMobileEnabled
        let uBlockEnabled = cfg.uBlockShieldEnabled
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

        let genCheck: @Sendable () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.adBlockGenLock.withLock { self.sharedAdBlockGen == gen }
        }

        if abpvnEnabled {
            AdBlockEngineManager.shared.compileRuleLists(
                forGroupId: "abpvn",
                store: store,
                generationCheck: genCheck,
                onCompiled: addRuleListIfCurrent
            )
        }
        if adGuardBaseEnabled {
            AdBlockEngineManager.shared.compileRuleLists(
                forGroupId: "adguard_base",
                store: store,
                generationCheck: genCheck,
                onCompiled: addRuleListIfCurrent
            )
        }
        if adGuardEnabled {
            AdBlockEngineManager.shared.compileRuleLists(
                forGroupId: "adguard_mobile",
                store: store,
                generationCheck: genCheck,
                onCompiled: addRuleListIfCurrent
            )
        }
        if uBlockEnabled {
            AdBlockEngineManager.shared.compileRuleLists(
                forGroupId: "ublock_shield",
                store: store,
                generationCheck: genCheck,
                onCompiled: addRuleListIfCurrent
            )
        }
        if easyEnabled && !adGuardBaseEnabled {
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

    private func buildCssBlocks(hideSelectors: [String], proceduralCss: [[String]], chunkSize: Int = 25) -> String {
        var blocks: [String] = []
        var cleanHide = hideSelectors.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var idx = 0
        while idx < cleanHide.count {
            let end = min(idx + chunkSize, cleanHide.count)
            let joined = cleanHide[idx..<end].joined(separator: ", ")
            blocks.append("\(joined) { display: none !important; visibility: hidden !important; }")
            idx = end
        }
        cleanHide.removeAll(keepingCapacity: false)

        for pair in proceduralCss where pair.count >= 2 {
            let sel = pair[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let style = pair[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !sel.isEmpty && !style.isEmpty {
                blocks.append("\(sel) { \(style) }")
            }
        }
        return blocks.joined(separator: "\n")
    }

    private func injectStyleTag(id: String, css: String, append: Bool, into webView: WKWebView) {
        guard !css.isEmpty,
              let idData = try? JSONSerialization.data(withJSONObject: [id]),
              let cssData = try? JSONSerialization.data(withJSONObject: [css]),
              let idArr = String(data: idData, encoding: .utf8),
              let cssArr = String(data: cssData, encoding: .utf8) else {
            return
        }
        let js = """
        (function() {
          var styleId = \(idArr)[0];
          var cssText = \(cssArr)[0];
          var el = document.getElementById(styleId);
          if (!el) {
            el = document.createElement('style');
            el.id = styleId;
            (document.head || document.documentElement).appendChild(el);
          }
          if (\(append ? "true" : "false")) {
            el.textContent = (el.textContent || '') + '\\n' + cssText;
          } else {
            el.textContent = cssText;
          }
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    private func applyDomainCosmeticResources(on webView: WKWebView, url: URL) {
        let s = AppSettingsStore.shared
        let host = (url.host ?? "").lowercased()
        guard s.isAdBlockEnabled(for: host), s.cosmeticCssEnabled else { return }
        guard let cos = AdBlockEngineManager.shared.cosmeticResources(for: url.absoluteString) else { return }

        currentPageExceptions = cos.exceptions
        currentPageGenericHide = cos.generichide

        let css = buildCssBlocks(hideSelectors: cos.hideSelectors, proceduralCss: cos.proceduralCss)
        currentPageDomainCss = css
        if !css.isEmpty {
            injectStyleTag(id: "tt-adblock-domain-css", css: css, append: false, into: webView)
        }
        if !cos.injectedScript.isEmpty {
            webView.evaluateJavaScript(cos.injectedScript, completionHandler: nil)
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
        case "trustedClick":
            if let href = body["href"] as? String, !href.isEmpty {
                lastTrustedClickHref = href
                lastTrustedClickAt = Date()
            }
        case "cosmeticScan":
            let s = AppSettingsStore.shared
            guard s.isAdBlockEnabled(for: currentPageHost()), s.cosmeticCssEnabled, !currentPageGenericHide,
                  let wv = _webView else {
                return
            }
            let classes = body["classes"] as? [String] ?? []
            let ids = body["ids"] as? [String] ?? []
            let exceptions = currentPageExceptions
            Task.detached(priority: .utility) {
                let selectors = AdBlockEngineManager.shared.hiddenClassIdSelectors(
                    classes: classes,
                    ids: ids,
                    exceptions: exceptions
                )
                guard !selectors.isEmpty else { return }
                await MainActor.run { [weak self, weak wv] in
                    guard let self, let wv else { return }
                    let css = self.buildCssBlocks(hideSelectors: selectors, proceduralCss: [])
                    self.injectStyleTag(id: "tt-adblock-generic-css", css: css, append: true, into: wv)
                }
            }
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

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        hasFinishedMainLoad = false
        lastLoadError = nil
        if let url = webView.url {
            let s = AppSettingsStore.shared
            let host = (url.host ?? "").lowercased()
            if s.isAdBlockEnabled(for: host) && s.cosmeticCssEnabled {
                if installedUserScriptsHost == host && !currentPageDomainCss.isEmpty {
                    injectStyleTag(id: "tt-adblock-domain-css", css: currentPageDomainCss, append: false, into: webView)
                } else if installedUserScriptsHost != host || currentPageDomainCss.isEmpty {
                    currentPageExceptions = []
                    currentPageGenericHide = false
                    currentPageDomainCss = ""
                    applyDomainCosmeticResources(on: webView, url: url)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        hasFinishedMainLoad = true
        mainLoadFinishedAt = Date()
        if !currentPageDomainCss.isEmpty {
            let s = AppSettingsStore.shared
            if s.isAdBlockEnabled(for: currentPageHost(for: webView)) && s.cosmeticCssEnabled {
                injectStyleTag(id: "tt-adblock-domain-css", css: currentPageDomainCss, append: false, into: webView)
            }
        } else if let url = webView.url {
            applyDomainCosmeticResources(on: webView, url: url)
        }
        rescanImages()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }
        if (nsErr.domain == WKError.errorDomain || nsErr.domain == "WebKitErrorDomain") && nsErr.code == 102 { return }
        lastLoadError = error.localizedDescription
        NSLog("WKWebView didFail: \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }
        if (nsErr.domain == WKError.errorDomain || nsErr.domain == "WebKitErrorDomain") && nsErr.code == 102 { return }
        lastLoadError = error.localizedDescription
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
        let s = AppSettingsStore.shared
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        let sourceUrl = webView.url
        let sourceHost = (sourceUrl?.host ?? "").lowercased()
        let targetHost = (url.host ?? "").lowercased()
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let isNewWindow = (navigationAction.targetFrame == nil)

        let sourceAdsOn = s.isAdBlockEnabled(for: sourceHost)
        let targetAdsOn = s.isAdBlockEnabled(for: targetHost)
        let popupHost = !sourceHost.isEmpty ? sourceHost : targetHost
        let popupOn = s.isPopupBlockEnabled(for: popupHost)
        let targetPopupOn = s.isPopupBlockEnabled(for: targetHost)

        if isMainFrame && targetAdsOn != activeRuleListsEnabled {
            applyContentRuleLists(on: webView, overrideAdsEnabled: targetAdsOn)
        }

        if popupOn && AdBlockRules.isBlockedExternalScheme(url) {
            blockedCount += 1
            decisionHandler(.cancel)
            return
        }

        let isUserAddressBarLoad = Date().timeIntervalSince(lastUserTypedLoadAt) <= 2.5
            && !lastUserTypedHost.isEmpty
            && !targetHost.isEmpty
            && AdBlockRules.registrableDomain(for: targetHost) == AdBlockRules.registrableDomain(for: lastUserTypedHost)

        if popupOn
            && !sourceHost.isEmpty
            && !isUserAddressBarLoad
            && AdBlockRules.isAffiliateOrStoreHijackUrl(url, sourceHost: sourceHost) {
            blockedCount += 1
            decisionHandler(.cancel)
            return
        }

        let effectiveAdsOn = isMainFrame ? targetAdsOn : sourceAdsOn
        if (effectiveAdsOn || (popupOn && isNewWindow))
            && !isUserAddressBarLoad
            && (AdBlockEngineManager.shared.shouldBlockNavigation(
                    url: url,
                    sourceUrl: sourceUrl,
                    isNewWindow: isNewWindow,
                    isMainFrame: isMainFrame
                ) || AdBlockRules.isLikelyAdUrl(url)) {
            blockedCount += 1
            decisionHandler(.cancel)
            return
        }

        if isMainFrame
            && navigationAction.navigationType == .other
            && Date().timeIntervalSince(lastUserTypedLoadAt) <= 2.5
            && !lastUserTypedHost.isEmpty
            && !sourceHost.isEmpty
            && !targetHost.isEmpty
            && AdBlockRules.registrableDomain(for: targetHost) == AdBlockRules.registrableDomain(for: sourceHost)
            && AdBlockRules.registrableDomain(for: sourceHost) != AdBlockRules.registrableDomain(for: lastUserTypedHost) {
            decisionHandler(.cancel)
            return
        }

        // Block unwanted same-tab cross-origin JS redirects (popunders / hijacks) after page load settles.
        if popupOn
            && isMainFrame
            && navigationAction.navigationType == .other
            && hasFinishedMainLoad
            && Date().timeIntervalSince(mainLoadFinishedAt) > 0.6
            && Date().timeIntervalSince(lastUserTypedLoadAt) > 2.5
            && !sourceHost.isEmpty
            && !targetHost.isEmpty
            && AdBlockRules.registrableDomain(for: targetHost) != AdBlockRules.registrableDomain(for: sourceHost)
            && !AdBlockRules.isAuthOrChallengeHost(targetHost)
            && !matchesRecentTrustedClick(url) {
            blockedCount += 1
            decisionHandler(.cancel)
            return
        }

        if isMainFrame
            && !targetHost.isEmpty
            && (targetHost != installedUserScriptsHost
                || targetAdsOn != installedUserScriptsAdsEnabled
                || targetPopupOn != installedUserScriptsPopupEnabled
                || AdBlockEngineManager.shared.rulesRevision != installedUserScriptsRevision
                || (!installedUserScriptsHadEngineReady && AdBlockEngineManager.shared.isEngineReady)) {
            installUserScripts(
                on: webView,
                forUrl: url,
                overrideAdsEnabled: targetAdsOn,
                overridePopupEnabled: targetPopupOn
            )
        }

        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let targetUrl = navigationAction.request.url else { return nil }
        let s = AppSettingsStore.shared
        let currentHost = (webView.url?.host ?? "").lowercased()

        if s.isPopupBlockEnabled(for: currentHost) {
            if AdBlockRules.isBlockedExternalScheme(targetUrl) {
                blockedCount += 1
                return nil
            }
            if AdBlockRules.isAffiliateOrStoreHijackUrl(targetUrl, sourceHost: currentHost) {
                blockedCount += 1
                return nil
            }
            if AdBlockEngineManager.shared.shouldBlockNavigation(
                    url: targetUrl,
                    sourceUrl: webView.url,
                    isNewWindow: true,
                    isMainFrame: true
                ) || AdBlockRules.isLikelyAdUrl(targetUrl) {
                blockedCount += 1
                return nil
            }
            let targetHost = (targetUrl.host ?? "").lowercased()
            let isCrossOrigin = !currentHost.isEmpty
                && !targetHost.isEmpty
                && AdBlockRules.registrableDomain(for: targetHost) != AdBlockRules.registrableDomain(for: currentHost)
            if isCrossOrigin && !AdBlockRules.isAuthOrChallengeHost(targetHost) && !matchesRecentTrustedClick(targetUrl) {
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
        view.backgroundColor = AppSettingsStore.shared.appTheme.webBackgroundUIColor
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
