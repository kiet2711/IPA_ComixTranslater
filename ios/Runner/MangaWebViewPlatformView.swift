import Flutter
import Security
import UIKit
import WebKit

// MARK: - Keychain & Config Storage

final class MangaNativeConfig {
    static let shared = MangaNativeConfig()
    private init() {
        load()
    }

    private let defaults = UserDefaults.standard
    private let keychainService = "com.truyentranslator.apikey"
    private let keychainAccount = "gemini"

    var selectedModelId: String = "gemini-3.5-flash-lite"
    var inpaintModelId: String = "coregraphics-smart"
    var detectorModelId: String = "vision-only"
    var translationStyle: String = "Tự nhiên (Truyện tranh)"
    var offlineSourceLanguage: String = "auto"
    var translatedFontSize: Double = 14.0
    var translatedFontName: String = "system"
    var autoFontSizeBySource: Bool = true
    var comicUppercaseDialogue: Bool = true
    var useAppleVisionOcr: Bool = true
    var verticalMangaText: Bool = true
    var groupSpeechBubbles: Bool = true
    var ignoreHeaderFooterNav: Bool = true
    var centerColumnOnly: Bool = true
    var filterSmallIconsAndBanners: Bool = true
    var adBlockEnabled: Bool = true
    var easyListEnabled: Bool = true
    var mangaPopupEnabled: Bool = true
    var cosmeticCssEnabled: Bool = true
    var geminiApiKey: String = ""

    func load() {
        if let m = defaults.string(forKey: "tt_model_id") { selectedModelId = m }
        if let inp = defaults.string(forKey: "tt_inpaint_model") { inpaintModelId = inp }
        if let det = defaults.string(forKey: "tt_detector_model") { detectorModelId = det }
        if let s = defaults.string(forKey: "tt_style") { translationStyle = s }
        if let osl = defaults.string(forKey: "tt_offline_src_lang") { offlineSourceLanguage = osl }
        if defaults.object(forKey: "tt_font_size") != nil {
            translatedFontSize = defaults.double(forKey: "tt_font_size")
        }
        if let fn = defaults.string(forKey: "tt_font_name") { translatedFontName = fn }
        if defaults.object(forKey: "tt_auto_font_size") != nil {
            autoFontSizeBySource = defaults.bool(forKey: "tt_auto_font_size")
        }
        if defaults.object(forKey: "tt_comic_uppercase") != nil {
            comicUppercaseDialogue = defaults.bool(forKey: "tt_comic_uppercase")
        }
        if defaults.object(forKey: "tt_vision_ocr") != nil {
            useAppleVisionOcr = defaults.bool(forKey: "tt_vision_ocr")
        }
        if defaults.object(forKey: "tt_vertical_manga") != nil {
            verticalMangaText = defaults.bool(forKey: "tt_vertical_manga")
        }
        if defaults.object(forKey: "tt_group_bubbles") != nil {
            groupSpeechBubbles = defaults.bool(forKey: "tt_group_bubbles")
        }
        if defaults.object(forKey: "tt_ignore_header") != nil {
            ignoreHeaderFooterNav = defaults.bool(forKey: "tt_ignore_header")
        }
        if defaults.object(forKey: "tt_center_only") != nil {
            centerColumnOnly = defaults.bool(forKey: "tt_center_only")
        }
        if defaults.object(forKey: "tt_filter_small") != nil {
            filterSmallIconsAndBanners = defaults.bool(forKey: "tt_filter_small")
        }
        if defaults.object(forKey: "tt_adblock") != nil {
            adBlockEnabled = defaults.bool(forKey: "tt_adblock")
        }
        if defaults.object(forKey: "tt_ad_easylist") != nil {
            easyListEnabled = defaults.bool(forKey: "tt_ad_easylist")
        }
        if defaults.object(forKey: "tt_ad_popup") != nil {
            mangaPopupEnabled = defaults.bool(forKey: "tt_ad_popup")
        }
        if defaults.object(forKey: "tt_ad_cosmetic") != nil {
            cosmeticCssEnabled = defaults.bool(forKey: "tt_ad_cosmetic")
        }
        geminiApiKey = readKeychainApiKey() ?? ""
    }

    func update(from dict: [String: Any]) {
        if let m = dict["selectedModelId"] as? String {
            selectedModelId = m
            defaults.set(m, forKey: "tt_model_id")
        }
        if let inp = dict["inpaintModelId"] as? String {
            inpaintModelId = inp
            defaults.set(inp, forKey: "tt_inpaint_model")
        }
        if let det = dict["detectorModelId"] as? String {
            detectorModelId = det
            defaults.set(det, forKey: "tt_detector_model")
        }
        if let s = dict["translationStyle"] as? String {
            translationStyle = s
            defaults.set(s, forKey: "tt_style")
        }
        if let osl = dict["offlineSourceLanguage"] as? String {
            offlineSourceLanguage = osl
            defaults.set(osl, forKey: "tt_offline_src_lang")
        }
        if let f = dict["translatedFontSize"] as? Double {
            translatedFontSize = f
            defaults.set(f, forKey: "tt_font_size")
        }
        if let fn = dict["translatedFontName"] as? String {
            translatedFontName = fn
            defaults.set(fn, forKey: "tt_font_name")
        }
        if let v = dict["autoFontSizeBySource"] as? Bool {
            autoFontSizeBySource = v
            defaults.set(v, forKey: "tt_auto_font_size")
        }
        if let v = dict["comicUppercaseDialogue"] as? Bool {
            comicUppercaseDialogue = v
            defaults.set(v, forKey: "tt_comic_uppercase")
        }
        if let v = dict["useAppleVisionOcr"] as? Bool {
            useAppleVisionOcr = v
            defaults.set(v, forKey: "tt_vision_ocr")
        }
        if let v = dict["verticalMangaText"] as? Bool {
            verticalMangaText = v
            defaults.set(v, forKey: "tt_vertical_manga")
        }
        if let v = dict["groupSpeechBubbles"] as? Bool {
            groupSpeechBubbles = v
            defaults.set(v, forKey: "tt_group_bubbles")
        }
        if let v = dict["ignoreHeaderFooterNav"] as? Bool {
            ignoreHeaderFooterNav = v
            defaults.set(v, forKey: "tt_ignore_header")
        }
        if let v = dict["centerColumnOnly"] as? Bool {
            centerColumnOnly = v
            defaults.set(v, forKey: "tt_center_only")
        }
        if let v = dict["filterSmallIconsAndBanners"] as? Bool {
            filterSmallIconsAndBanners = v
            defaults.set(v, forKey: "tt_filter_small")
        }
        if let v = dict["adBlockEnabled"] as? Bool {
            adBlockEnabled = v
            defaults.set(v, forKey: "tt_adblock")
        }
        if let v = dict["easyListEnabled"] as? Bool {
            easyListEnabled = v
            defaults.set(v, forKey: "tt_ad_easylist")
        }
        if let v = dict["mangaPopupEnabled"] as? Bool {
            mangaPopupEnabled = v
            defaults.set(v, forKey: "tt_ad_popup")
        }
        if let v = dict["cosmeticCssEnabled"] as? Bool {
            cosmeticCssEnabled = v
            defaults.set(v, forKey: "tt_ad_cosmetic")
        }
        if let key = dict["geminiApiKey"] as? String {
            geminiApiKey = key
            saveKeychainApiKey(key)
        }
    }

    func toDictionary() -> [String: Any] {
        return [
            "selectedModelId": selectedModelId,
            "inpaintModelId": inpaintModelId,
            "detectorModelId": detectorModelId,
            "translationStyle": translationStyle,
            "offlineSourceLanguage": offlineSourceLanguage,
            "translatedFontSize": translatedFontSize,
            "translatedFontName": translatedFontName,
            "autoFontSizeBySource": autoFontSizeBySource,
            "comicUppercaseDialogue": comicUppercaseDialogue,
            "useAppleVisionOcr": useAppleVisionOcr,
            "verticalMangaText": verticalMangaText,
            "groupSpeechBubbles": groupSpeechBubbles,
            "ignoreHeaderFooterNav": ignoreHeaderFooterNav,
            "centerColumnOnly": centerColumnOnly,
            "filterSmallIconsAndBanners": filterSmallIconsAndBanners,
            "adBlockEnabled": adBlockEnabled,
            "easyListEnabled": easyListEnabled,
            "mangaPopupEnabled": mangaPopupEnabled,
            "cosmeticCssEnabled": cosmeticCssEnabled,
            "geminiApiKey": geminiApiKey,
        ]
    }

    private func saveKeychainApiKey(_ value: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var addQuery = query
        addQuery[kSecValueData as String] = data
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    private func readKeychainApiKey() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Global Native Channel (Settings + Gemini Key Test + Snapshot Bytes OCR/Translate)

final class MangaNativeChannelHandler {
    static func register(messenger: FlutterBinaryMessenger) {
        let channel = FlutterMethodChannel(
            name: "com.truyentranslator/native",
            binaryMessenger: messenger
        )
        channel.setMethodCallHandler { call, result in
            switch call.method {
            case "loadConfig":
                result(MangaNativeConfig.shared.toDictionary())

            case "saveConfig":
                if let args = call.arguments as? [String: Any] {
                    MangaNativeConfig.shared.update(from: args)
                }
                result(true)

            case "verifyGeminiKey":
                guard let args = call.arguments as? [String: Any],
                      let modelId = args["modelId"] as? String,
                      let apiKey = args["apiKey"] as? String else {
                    result(FlutterError(code: "INVALID_ARGS", message: "Thiếu modelId hoặc apiKey", details: nil))
                    return
                }
                GeminiTranslateService.shared.verifyApiKey(modelId: modelId, apiKey: apiKey) { res in
                    DispatchQueue.main.async {
                        switch res {
                        case .success(let msg):
                            result(["ok": true, "message": msg])
                        case .failure(let err):
                            result(["ok": false, "message": err.localizedDescription])
                        }
                    }
                }

            case "checkOfflineLanguageStatus":
                let args = call.arguments as? [String: Any]
                let sourceCode = (args?["sourceLanguage"] as? String) ?? "ja"
                AppleTranslationService.shared.checkLanguageStatus(sourceCode: sourceCode) { status, message in
                    DispatchQueue.main.async {
                        result(["status": status, "message": message])
                    }
                }

            case "prepareOfflineLanguage":
                let args = call.arguments as? [String: Any]
                let sourceCode = (args?["sourceLanguage"] as? String) ?? "ja"
                AppleTranslationService.shared.prepareLanguageDownload(sourceCode: sourceCode) { res in
                    DispatchQueue.main.async {
                        switch res {
                        case .success(let msg):
                            result(["ok": true, "message": msg])
                        case .failure(let err):
                            result(["ok": false, "message": err.localizedDescription])
                        }
                    }
                }

            case "translateSnapshotBytes":
                guard let args = call.arguments as? [String: Any],
                      let rawData = (args["bytes"] as? FlutterStandardTypedData)?.data,
                      let uiImage = UIImage(data: rawData) else {
                    result(FlutterError(code: "INVALID_IMAGE", message: "Không đọc được ảnh chụp màn hình.", details: nil))
                    return
                }
                let cfg = MangaNativeConfig.shared
                guard cfg.useAppleVisionOcr else {
                    result(FlutterError(code: "OCR_DISABLED", message: "Apple Vision OCR đang tắt trong Cài đặt.", details: nil))
                    return
                }
                if cfg.selectedModelId != "apple-translation",
                   cfg.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result(FlutterError(code: "MISSING_API_KEY", message: "Chưa có Gemini API Key. Hãy nhập key trong tab Cài đặt.", details: nil))
                    return
                }
                MangaVisionInpainter.shared.translateSnapshotUIImage(
                    uiImage,
                    modelId: cfg.selectedModelId,
                    inpaintModelId: cfg.inpaintModelId,
                    detectorModelId: cfg.detectorModelId,
                    apiKey: cfg.geminiApiKey,
                    translationStyle: cfg.translationStyle,
                    offlineSourceLanguage: cfg.offlineSourceLanguage,
                    fontSizeScale: cfg.translatedFontSize,
                    fontName: cfg.translatedFontName,
                    autoFontSizeBySource: cfg.autoFontSizeBySource,
                    comicUppercaseDialogue: cfg.comicUppercaseDialogue,
                    verticalMangaText: cfg.verticalMangaText,
                    groupSpeechBubbles: cfg.groupSpeechBubbles
                ) { res in
                    DispatchQueue.main.async {
                        switch res {
                        case .success(let (outData, count, pairs)):
                            result([
                                "bytes": FlutterStandardTypedData(bytes: outData),
                                "bubbleCount": count,
                                "pairs": pairs.map { ["orig": $0.original, "vi": $0.translated] },
                            ])
                        case .failure(let err):
                            result(FlutterError(code: "TRANSLATE_ERROR", message: err.localizedDescription, details: nil))
                        }
                    }
                }

            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }
}

// MARK: - PlatformView Factory

final class MangaWebViewFactory: NSObject, FlutterPlatformViewFactory {
    private let messenger: FlutterBinaryMessenger

    init(messenger: FlutterBinaryMessenger) {
        self.messenger = messenger
        super.init()
    }

    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
        return FlutterStandardMessageCodec.sharedInstance()
    }

    func create(
        withFrame frame: CGRect,
        viewIdentifier viewId: Int64,
        arguments args: Any?
    ) -> FlutterPlatformView {
        return MangaWebViewPlatformView(
            frame: frame,
            viewId: viewId,
            args: args as? [String: Any],
            messenger: messenger
        )
    }
}

private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(delegate: WKScriptMessageHandler) { self.delegate = delegate }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - WKWebView PlatformView

final class MangaWebViewPlatformView: NSObject, FlutterPlatformView, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {

    private let containerView: UIView
    private let webView: WKWebView
    private let channel: FlutterMethodChannel
    private var blockedCount: Int = 0
    private var progressObs: NSKeyValueObservation?
    private var urlObs: NSKeyValueObservation?
    private var titleObs: NSKeyValueObservation?
    private var scrollOffsetObs: NSKeyValueObservation?
    private var lastScrollY: CGFloat = 0
    private var scrollDeltaAccumulator: CGFloat = 0
    private var isImmersiveReported: Bool = false

    init(
        frame: CGRect,
        viewId: Int64,
        args: [String: Any]?,
        messenger: FlutterBinaryMessenger
    ) {
        self.containerView = UIView(frame: frame)
        self.containerView.backgroundColor = UIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0)

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let ucc = WKUserContentController()
        config.userContentController = ucc

        self.webView = WKWebView(frame: frame, configuration: config)
        self.webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.webView.allowsBackForwardNavigationGestures = true
        self.webView.backgroundColor = UIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0)
        self.webView.isOpaque = false
        self.webView.scrollView.backgroundColor = UIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0)
        self.webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

        self.channel = FlutterMethodChannel(
            name: "com.truyentranslator/browser_\(viewId)",
            binaryMessenger: messenger
        )

        super.init()

        ucc.add(WeakScriptHandler(delegate: self), name: "mangaBridge")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        containerView.addSubview(webView)

        setupObservers()
        setupChannelHandler()
        applyUserScriptsAndAdBlock { [weak self] in
            if let initialUrl = args?["initialUrl"] as? String, !initialUrl.isEmpty {
                self?.loadUrlString(initialUrl)
            }
        }
    }

    deinit {
        progressObs?.invalidate()
        urlObs?.invalidate()
        titleObs?.invalidate()
        scrollOffsetObs?.invalidate()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "mangaBridge")
    }

    func view() -> UIView {
        return containerView
    }

    private func setupObservers() {
        progressObs = webView.observe(\.estimatedProgress, options: .new) { [weak self] wv, _ in
            self?.channel.invokeMethod("onProgress", arguments: [
                "progress": wv.estimatedProgress,
                "canGoBack": wv.canGoBack,
                "canGoForward": wv.canGoForward,
            ])
        }
        urlObs = webView.observe(\.url, options: .new) { [weak self] wv, _ in
            if let urlStr = wv.url?.absoluteString {
                self?.channel.invokeMethod("onUrlChanged", arguments: [
                    "url": urlStr,
                    "canGoBack": wv.canGoBack,
                    "canGoForward": wv.canGoForward,
                ])
            }
        }
        titleObs = webView.observe(\.title, options: .new) { [weak self] wv, _ in
            if let t = wv.title {
                self?.channel.invokeMethod("onTitleChanged", arguments: ["title": t])
            }
        }
        scrollOffsetObs = webView.scrollView.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
            guard let self = self else { return }
            let y = sv.contentOffset.y
            let delta = y - self.lastScrollY
            self.lastScrollY = y

            guard sv.isDragging || sv.isDecelerating else { return }
            if abs(delta) < 0.5 || abs(delta) > 120 { return }

            if y <= 16 {
                self.scrollDeltaAccumulator = 0
                if self.isImmersiveReported {
                    self.isImmersiveReported = false
                    self.channel.invokeMethod("onImmersiveChanged", arguments: ["immersive": false])
                }
                return
            }

            if (delta > 0 && self.scrollDeltaAccumulator < 0) || (delta < 0 && self.scrollDeltaAccumulator > 0) {
                self.scrollDeltaAccumulator = 0
            }
            self.scrollDeltaAccumulator += delta

            if self.scrollDeltaAccumulator > 36 && y > 45 && !self.isImmersiveReported {
                self.isImmersiveReported = true
                self.scrollDeltaAccumulator = 0
                self.channel.invokeMethod("onImmersiveChanged", arguments: ["immersive": true])
            } else if self.scrollDeltaAccumulator < -26 && self.isImmersiveReported {
                self.isImmersiveReported = false
                self.scrollDeltaAccumulator = 0
                self.channel.invokeMethod("onImmersiveChanged", arguments: ["immersive": false])
            }
        }
    }

    private func setupChannelHandler() {
        channel.setMethodCallHandler { [weak self] call, result in
            guard let self = self else { return }
            switch call.method {
            case "loadUrl":
                let urlStr = (call.arguments as? [String: Any])?["url"] as? String ?? ""
                self.loadUrlString(urlStr)
                result(true)

            case "goBack":
                if self.webView.canGoBack { self.webView.goBack() }
                result(true)

            case "goForward":
                if self.webView.canGoForward { self.webView.goForward() }
                result(true)

            case "reload":
                self.webView.reload()
                result(true)

            case "rescanImages":
                self.triggerJsRescan()
                result(true)

            case "updateConfig":
                if let args = call.arguments as? [String: Any] {
                    let prevAd = MangaNativeConfig.shared.adBlockEnabled
                    let prevEasy = MangaNativeConfig.shared.easyListEnabled
                    let prevPopup = MangaNativeConfig.shared.mangaPopupEnabled
                    let prevCosmetic = MangaNativeConfig.shared.cosmeticCssEnabled
                    MangaNativeConfig.shared.update(from: args)

                    let adChanged = prevAd != MangaNativeConfig.shared.adBlockEnabled ||
                        prevEasy != MangaNativeConfig.shared.easyListEnabled ||
                        prevPopup != MangaNativeConfig.shared.mangaPopupEnabled ||
                        prevCosmetic != MangaNativeConfig.shared.cosmeticCssEnabled

                    if adChanged {
                        self.applyUserScriptsAndAdBlock { [weak self] in
                            self?.webView.reload()
                        }
                    } else {
                        self.triggerJsRescan()
                    }
                }
                result(true)

            case "fetchImageBytes":
                guard let args = call.arguments as? [String: Any],
                      let imageUrl = args["url"] as? String else {
                    result(FlutterError(code: "INVALID_ARGS", message: "Thiếu URL ảnh", details: nil))
                    return
                }
                let referer = args["referer"] as? String ?? self.webView.url?.absoluteString
                MangaVisionInpainter.shared.fetchImageData(
                    imageUrl: imageUrl,
                    refererUrl: referer,
                    inlineDataUrl: nil,
                    cookieStore: self.webView.configuration.websiteDataStore.httpCookieStore,
                    userAgent: self.webView.customUserAgent
                ) { res in
                    DispatchQueue.main.async {
                        switch res {
                        case .success(let data):
                            result(FlutterStandardTypedData(bytes: data))
                        case .failure(let err):
                            result(FlutterError(code: "FETCH_ERROR", message: err.localizedDescription, details: nil))
                        }
                    }
                }

            case "captureAndTranslateViewport":
                self.captureCleanViewportAndTranslate(result: result)

            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }

    /// 1. Temporarily hides headers/navs/fixed bars and crops WKSnapshotConfiguration.rect to center comic area.
    /// 2. Takes clean WKWebView snapshot and immediately restores page visibility.
    /// 3. Runs Apple Vision OCR -> sends ONLY text strings to Gemini -> erases & overlays Vietnamese text.
    private func captureCleanViewportAndTranslate(result: @escaping FlutterResult) {
        let cfg = MangaNativeConfig.shared
        guard cfg.useAppleVisionOcr else {
            result(FlutterError(code: "OCR_DISABLED", message: "Apple Vision OCR đang tắt trong Cài đặt.", details: nil))
            return
        }
        if cfg.selectedModelId != "apple-translation",
           cfg.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result(FlutterError(code: "MISSING_API_KEY", message: "Chưa có Gemini API Key. Hãy nhập key trong tab Cài đặt.", details: nil))
            return
        }

        let bounds = webView.bounds
        guard bounds.width > 10, bounds.height > 10 else {
            result(FlutterError(code: "INVALID_BOUNDS", message: "Trình duyệt chưa sẵn sàng để chụp.", details: nil))
            return
        }

        webView.evaluateJavaScript("window.__ttApi && window.__ttApi.prepareCleanSnapshot()") { [weak self] jsValue, _ in
            guard let self = self else { return }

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

            let snapConfig = WKSnapshotConfiguration()
            snapConfig.rect = cropRect
            // Capture sharp ~2.2x (720..1080px wide) so small stylized free-text and Korean/Japanese strokes stay clear
            let targetWidth = min(max(Double(cropRect.width) * 2.2, 720.0), 1080.0)
            snapConfig.snapshotWidth = NSNumber(value: Int(targetWidth.rounded()))
            snapConfig.afterScreenUpdates = true

            self.webView.takeSnapshot(with: snapConfig) { [weak self] image, error in
                // Restore hidden headers/navs right away
                self?.webView.evaluateJavaScript("window.__ttApi && window.__ttApi.restoreAfterSnapshot()")

                if let error = error {
                    result(FlutterError(code: "SNAPSHOT_ERROR", message: error.localizedDescription, details: nil))
                    return
                }
                guard let image = image else {
                    result(FlutterError(code: "SNAPSHOT_EMPTY", message: "Không chụp được ảnh từ trang web.", details: nil))
                    return
                }

                MangaVisionInpainter.shared.translateSnapshotUIImage(
                    image,
                    modelId: cfg.selectedModelId,
                    inpaintModelId: cfg.inpaintModelId,
                    detectorModelId: cfg.detectorModelId,
                    apiKey: cfg.geminiApiKey,
                    translationStyle: cfg.translationStyle,
                    offlineSourceLanguage: cfg.offlineSourceLanguage,
                    fontSizeScale: cfg.translatedFontSize,
                    fontName: cfg.translatedFontName,
                    autoFontSizeBySource: cfg.autoFontSizeBySource,
                    comicUppercaseDialogue: cfg.comicUppercaseDialogue,
                    verticalMangaText: cfg.verticalMangaText,
                    groupSpeechBubbles: cfg.groupSpeechBubbles,
                    onDetectedPreview: { [weak self] normalizedBoxes in
                        let serialized: [[String: Double]] = normalizedBoxes.map { box in
                            [
                                "x": Double(box.minX),
                                "y": Double(box.minY),
                                "w": Double(box.width),
                                "h": Double(box.height),
                            ]
                        }
                        self?.channel.invokeMethod("onScanPreviewBoxes", arguments: [
                            "x": Double(cropRect.minX),
                            "y": Double(cropRect.minY),
                            "width": Double(cropRect.width),
                            "height": Double(cropRect.height),
                            "boxes": serialized,
                        ])
                    }
                ) { transRes in
                    DispatchQueue.main.async {
                        switch transRes {
                        case .failure(let err):
                            result(FlutterError(code: "TRANSLATE_ERROR", message: err.localizedDescription, details: nil))
                        case .success(let (outData, bubbleCount, pairs)):
                            result([
                                "bytes": FlutterStandardTypedData(bytes: outData),
                                "x": Double(cropRect.minX),
                                "y": Double(cropRect.minY),
                                "width": Double(cropRect.width),
                                "height": Double(cropRect.height),
                                "bubbleCount": bubbleCount,
                                "croppedToComic": croppedToComic,
                                "pairs": pairs.map { ["orig": $0.original, "vi": $0.translated] },
                            ])
                        }
                    }
                }
            }
        }
    }

    private func loadUrlString(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized = (trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")) ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: normalized) else { return }
        blockedCount = 0
        isImmersiveReported = false
        scrollDeltaAccumulator = 0
        channel.invokeMethod("onBlockedCountChanged", arguments: ["count": 0])
        webView.load(URLRequest(url: url))
    }

    private func applyUserScriptsAndAdBlock(completion: @escaping () -> Void) {
        let ucc = webView.configuration.userContentController
        ucc.removeAllUserScripts()
        ucc.removeAllContentRuleLists()

        let cfg = MangaNativeConfig.shared

        if cfg.adBlockEnabled {
            let cosmeticJs = AdBlockRules.buildCosmeticScript(
                blockPopups: cfg.mangaPopupEnabled,
                hideEmptyAdBoxes: cfg.cosmeticCssEnabled
            )
            ucc.addUserScript(WKUserScript(source: cosmeticJs, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }

        ucc.addUserScript(WKUserScript(source: MangaPageScript.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))

        guard cfg.adBlockEnabled else {
            completion()
            return
        }

        let group = DispatchGroup()
        let store = WKContentRuleListStore.default()!

        func loadOrCompileRuleList(
            identifier: String,
            encodedJson: String,
            fallbackJson: String? = nil
        ) {
            group.enter()
            store.lookUpContentRuleList(forIdentifier: identifier) { cachedList, _ in
                if let cachedList = cachedList {
                    DispatchQueue.main.async {
                        ucc.add(cachedList)
                    }
                    group.leave()
                    return
                }
                store.compileContentRuleList(
                    forIdentifier: identifier,
                    encodedContentRuleList: encodedJson
                ) { ruleList, error in
                    if let ruleList = ruleList {
                        DispatchQueue.main.async {
                            ucc.add(ruleList)
                        }
                        group.leave()
                        return
                    }
                    if let error = error {
                        NSLog("AdBlock \(identifier) compile warning: \(error.localizedDescription)")
                    }
                    if let fallbackJson = fallbackJson {
                        store.compileContentRuleList(
                            forIdentifier: "\(identifier)Fallback",
                            encodedContentRuleList: fallbackJson
                        ) { fallbackList, fallbackError in
                            if let fallbackList = fallbackList {
                                DispatchQueue.main.async {
                                    ucc.add(fallbackList)
                                }
                            } else if let fallbackError = fallbackError {
                                NSLog("AdBlock \(identifier) fallback warning: \(fallbackError.localizedDescription)")
                            }
                            group.leave()
                        }
                    } else {
                        group.leave()
                    }
                }
            }
        }

        if cfg.easyListEnabled {
            loadOrCompileRuleList(
                identifier: "TruyenEasyListNetworkV3",
                encodedJson: AdBlockRules.loadEasyListNetworkJson(),
                fallbackJson: AdBlockRules.easyListJson
            )
        }

        if cfg.cosmeticCssEnabled, let cosmeticJson = AdBlockRules.loadEasyListCosmeticJson() {
            loadOrCompileRuleList(
                identifier: "TruyenEasyListCosmeticV2",
                encodedJson: cosmeticJson
            )
        }

        if cfg.mangaPopupEnabled {
            loadOrCompileRuleList(
                identifier: "TruyenMangaPopupRules",
                encodedJson: AdBlockRules.mangaPopupJson
            )
        }

        group.notify(queue: .main) {
            completion()
        }
    }

    private func triggerJsRescan() {
        let cfg = MangaNativeConfig.shared
        let opts: [String: Any] = [
            "ignoreHeaderFooterNav": cfg.ignoreHeaderFooterNav,
            "centerColumnOnly": cfg.centerColumnOnly,
            "filterSmallIcons": cfg.filterSmallIconsAndBanners,
        ]
        if let jsonData = try? JSONSerialization.data(withJSONObject: opts),
           let jsonStr = String(data: jsonData, encoding: .utf8) {
            webView.evaluateJavaScript("window.__ttApi && window.__ttApi.rescan(\(jsonStr));")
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
            channel.invokeMethod("onBlockedCountChanged", arguments: ["count": blockedCount])

        case "extractedImages":
            channel.invokeMethod("onExtractedImages", arguments: body)

        default:
            break
        }
    }

    // MARK: - WKNavigationDelegate & WKUIDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        triggerJsRescan()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if MangaNativeConfig.shared.adBlockEnabled, let url = navigationAction.request.url {
            if AdBlockRules.isLikelyAdUrl(url) {
                blockedCount += 1
                channel.invokeMethod("onBlockedCountChanged", arguments: ["count": blockedCount])
                decisionHandler(.cancel)
                return
            }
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
        if MangaNativeConfig.shared.adBlockEnabled && MangaNativeConfig.shared.mangaPopupEnabled {
            let currentHost = webView.url?.host?.lowercased() ?? ""
            let targetHost = targetUrl.host?.lowercased() ?? ""
            if AdBlockRules.isLikelyAdUrl(targetUrl) || (!currentHost.isEmpty && targetHost != currentHost && !targetHost.hasSuffix(currentHost)) {
                blockedCount += 1
                channel.invokeMethod("onBlockedCountChanged", arguments: ["count": blockedCount])
                return nil
            }
        }
        webView.load(navigationAction.request)
        return nil
    }
}
