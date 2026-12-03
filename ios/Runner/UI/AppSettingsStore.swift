import Foundation
import Observation
import Security
import SwiftUI

enum TranslationProviderOption: String, CaseIterable, Identifiable {
    case googleGemini = "google-gemini"
    case appleOffline = "apple-offline"
    case xaiGrok = "xai-grok"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .googleGemini: return "Google Gemini"
        case .appleOffline: return "Apple Translation"
        case .xaiGrok: return "xAI Grok"
        }
    }

    var subtitle: String {
        switch self {
        case .googleGemini: return "Gemini & Gemma • Dùng chung 1 API Key"
        case .appleOffline: return "Dịch ngay trên iPhone, không cần mạng"
        case .xaiGrok: return "Grok API • Sắp bổ sung"
        }
    }

    var iconName: String {
        switch self {
        case .googleGemini: return "sparkles"
        case .appleOffline: return "iphone.gen3"
        case .xaiGrok: return "bolt.fill"
        }
    }

    var accentColor: Color {
        switch self {
        case .googleGemini: return Color(red: 0.51, green: 0.55, blue: 0.97)
        case .appleOffline: return .green
        case .xaiGrok: return .orange
        }
    }

    var isImplemented: Bool {
        self != .xaiGrok
    }

    var requiresApiKey: Bool {
        self != .appleOffline
    }

    var models: [TranslationModelOption] {
        TranslationModelOption.allCases.filter { $0.provider == self }
    }
}

enum TranslationModelOption: String, CaseIterable, Identifiable {
    case gemini35FlashLite = "gemini-3.5-flash-lite"
    case gemini31FlashLite = "gemini-3.1-flash-lite"
    case gemma4_26b = "gemma-4-26b-a4b-it"
    case gemma4_31b = "gemma-4-31b-it"
    case appleTranslationOffline = "apple-translation"
    case grokApi = "grok-api"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gemini35FlashLite: return "Gemini 3.5 Flash-Lite"
        case .gemini31FlashLite: return "Gemini 3.1 Flash-Lite"
        case .gemma4_26b: return "Gemma 4 26B"
        case .gemma4_31b: return "Gemma 4 31B"
        case .appleTranslationOffline: return "Apple Translation (Offline)"
        case .grokApi: return "Grok API"
        }
    }

    var subtitle: String {
        switch self {
        case .gemini35FlashLite: return "Mặc định • Tốc độ cao, tối ưu dịch thoại truyện tranh."
        case .gemini31FlashLite: return "Nhẹ & tiết kiệm chi phí, phù hợp dịch từng khung nhanh."
        case .gemma4_26b: return "Gemma 4 26B A4B MoE • Dùng chung Gemini API Key."
        case .gemma4_31b: return "Gemma 4 31B Dense • Dịch ngữ cảnh tốt, dùng chung Gemini API Key."
        case .appleTranslationOffline: return "Dịch trực tiếp trên iPhone không cần Internet hay API Key."
        case .grokApi: return "Tạm chưa thiết kế • Sẽ bổ sung sau."
        }
    }

    var badge: String {
        switch self {
        case .gemini35FlashLite: return "Khuyên dùng"
        case .gemini31FlashLite: return "Ổn định"
        case .gemma4_26b: return "Nhanh"
        case .gemma4_31b: return "Mạnh"
        case .appleTranslationOffline: return "Offline"
        case .grokApi: return "Sắp có"
        }
    }

    var provider: TranslationProviderOption {
        switch self {
        case .gemini35FlashLite, .gemini31FlashLite, .gemma4_26b, .gemma4_31b:
            return .googleGemini
        case .appleTranslationOffline:
            return .appleOffline
        case .grokApi:
            return .xaiGrok
        }
    }

    var isImplemented: Bool { self != .grokApi }
    var requiresApiKey: Bool { self != .appleTranslationOffline }
}

enum OcrEngineOption: String, CaseIterable, Identifiable {
    case auto = "auto"
    case mangaOcr = "manga-ocr"
    case ppOcr = "pp-ocr"
    case brainOcr = "brain-ocr"
    case appleVision = "apple-vision"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Tự động (Đa ngôn ngữ ANE)"
        case .mangaOcr: return "Manga-OCR CoreML (Nhật)"
        case .ppOcr: return "PP-OCRv5 CoreML (Trung / Anh)"
        case .brainOcr: return "BrainOCR CoreML (Hàn)"
        case .appleVision: return "Apple Vision"
        }
    }

    var subtitle: String {
        switch self {
        case .auto: return "Tự chọn Manga-OCR (Nhật), PP-OCRv5 (Trung/Anh), BrainOCR (Hàn) trên CoreML ANE."
        case .mangaOcr: return "Tích hợp sẵn CoreML KV-Cache đọc chuẩn chữ dọc Nhật & furigana."
        case .ppOcr: return "Tích hợp sẵn PP-OCRv5 trên ANE đọc nhanh chữ Trung, Anh & chữ ngang."
        case .brainOcr: return "Tích hợp sẵn BrainOCR trên ANE chuyên đọc truyện Manhwa / Webtoon Hàn."
        case .appleVision: return "Chỉ dùng OCR tích hợp sẵn của iOS."
        }
    }
}

enum DetectorOption: String, CaseIterable, Identifiable {
    case hybridAi = "hybrid-ai"
    case bubbleDetector = "bubble-detector"
    case comicTextDetector = "comic-text-detector"
    case visionOnly = "vision-only"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hybridAi: return "AI Toàn diện (RT-DETR + DBNet)"
        case .bubbleDetector: return "RT-DETR Bubble Detector"
        case .comicTextDetector: return "Comic Text Detector (Mask)"
        case .visionOnly: return "Chỉ dùng Apple Vision"
        }
    }

    var badge: String {
        switch self {
        case .hybridAi: return "Khuyên dùng"
        case .bubbleDetector: return "RT-DETR CoreML"
        case .comicTextDetector: return "Mask 16MB"
        case .visionOnly: return "Nhẹ"
        }
    }

    var isImplemented: Bool { true }
}

enum InpaintOption: String, CaseIterable, Identifiable {
    case aotOnnx = "aot-onnx"
    case miganCoreMl = "migan-coreml"
    case coreGraphicsSmartFill = "coregraphics-smart"
    case lamaCoreMl = "lama-coreml"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .aotOnnx: return "AOT CoreML + Auto CG"
        case .miganCoreMl: return "MI-GAN CoreML"
        case .coreGraphicsSmartFill: return "CoreGraphics + Rust Diffusion"
        case .lamaCoreMl: return "LaMa CoreML"
        }
    }

    var badge: String {
        switch self {
        case .aotOnnx: return "Khuyên dùng"
        case .miganCoreMl: return "AI 13MB"
        case .coreGraphicsSmartFill: return "Nhanh"
        case .lamaCoreMl: return "Chưa thiết kế"
        }
    }

    var isImplemented: Bool { self != .lamaCoreMl }
}

enum FontPresetOption: String, CaseIterable, Identifiable {
    case system = "system"
    case rounded = "rounded"
    case condensed = "AvenirNextCondensed-DemiBold"
    case handwritten = "ChalkboardSE-Bold"
    case comic = "MarkerFelt-Wide"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "Mặc định"
        case .rounded: return "Chữ tròn"
        case .condensed: return "Gọn nét"
        case .handwritten: return "Viết tay"
        case .comic: return "Truyện tranh"
        }
    }

    func previewFont(size: CGFloat) -> Font {
        switch self {
        case .system:
            return .system(size: size, weight: .bold)
        case .rounded:
            return .system(size: size, weight: .bold, design: .rounded)
        case .condensed, .handwritten, .comic:
            return .custom(rawValue, size: size)
        }
    }
}

enum FontSizeTier: Double, CaseIterable, Identifiable {
    case small = 12.0
    case medium = 14.0
    case large = 17.0

    var id: Double { rawValue }

    var label: String {
        switch self {
        case .small: return "Nhỏ"
        case .medium: return "Vừa"
        case .large: return "Lớn"
        }
    }

    static func nearest(to pt: Double) -> FontSizeTier {
        if pt <= 13.0 { return .small }
        if pt >= 15.5 { return .large }
        return .medium
    }
}

enum OfflineLanguageOption: String, CaseIterable, Identifiable {
    case auto = "auto"
    case ja = "ja"
    case ko = "ko"
    case zhHans = "zh-Hans"
    case en = "en"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Tự động"
        case .ja: return "Nhật (JA)"
        case .ko: return "Hàn (KO)"
        case .zhHans: return "Trung (ZH)"
        case .en: return "Anh (EN)"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: return "Tự động"
        case .ja: return "Nhật"
        case .ko: return "Hàn"
        case .zhHans: return "Trung"
        case .en: return "Anh"
        }
    }

    var codeTag: String {
        switch self {
        case .auto: return "Auto"
        case .ja: return "JP"
        case .ko: return "KR"
        case .zhHans: return "ZH"
        case .en: return "EN"
        }
    }

    var ocrSummary: String {
        switch self {
        case .auto: return "Tự nhận diện Nhật / Hàn / Trung / Anh"
        case .ja: return "Khóa OCR Nhật dọc (Manga-OCR)"
        case .ko: return "Khóa OCR Hàn (BrainOCR)"
        case .zhHans: return "Khóa OCR Trung (PP-OCRv5)"
        case .en: return "Khóa OCR Anh / Latin (Vision + PP-OCRv5)"
        }
    }
}

enum TranslationQualityMode: String, CaseIterable, Identifiable {
    case standard = "standard"
    case advanced = "advanced"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "Tiêu chuẩn"
        case .advanced: return "Nâng cao"
        }
    }

    var iconName: String {
        switch self {
        case .standard: return "bolt.fill"
        case .advanced: return "sparkles"
        }
    }

    var accentColor: Color {
        switch self {
        case .standard: return .orange
        case .advanced: return Color(red: 0.51, green: 0.55, blue: 0.97)
        }
    }

    var subtitle: String {
        switch self {
        case .standard:
            return "Nhanh hơn, tô nền đơn giản • Dùng chung bộ AI tách khung chuẩn."
        case .advanced:
            return "Xóa chữ gốc bằng AI (ComicTextSeg + MI-GAN) và tái tạo nền tự nhiên hơn."
        }
    }

    var detectorModelId: String {
        "hybrid-ai"
    }

    var detectorOption: DetectorOption {
        .hybridAi
    }

    var inpaintOption: InpaintOption {
        switch self {
        case .standard: return .coreGraphicsSmartFill
        case .advanced: return .miganCoreMl
        }
    }
}

struct SitePreset: Identifiable, Codable, Equatable {
    var id: String { url }
    let name: String
    let url: String
    let sourceLang: String
    let chapterTitle: String
    let tag: String
    let accentHex: UInt32

    var accentColor: Color {
        let r = Double((accentHex >> 16) & 0xFF) / 255.0
        let g = Double((accentHex >> 8) & 0xFF) / 255.0
        let b = Double(accentHex & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}

struct AdBlockListOption: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let ruleCount: String
    var enabled: Bool
}

let kSampleSites: [SitePreset] = [
    SitePreset(name: "MangaDex", url: "https://mangadex.org/", sourceLang: "Đa ngôn ngữ", chapterTitle: "MangaDex — Đa ngôn ngữ", tag: "Manga", accentHex: 0xFF6740),
    SitePreset(name: "Naver Webtoon", url: "https://comic.naver.com/webtoon", sourceLang: "Hàn (KR)", chapterTitle: "Naver Webtoon (Hàn)", tag: "Webtoon", accentHex: 0x00C73C),
    SitePreset(name: "RawKuma", url: "https://rawkuma.net/", sourceLang: "Nhật (JP)", chapterTitle: "RawKuma (Nhật Raw)", tag: "Manga Raw", accentHex: 0x6C63FF),
    SitePreset(name: "ColaManga", url: "https://www.colamanga.com/", sourceLang: "Trung (ZH)", chapterTitle: "ColaManga (Trung)", tag: "Manhua", accentHex: 0xFF8A3D),
    SitePreset(name: "Comix.to", url: "https://comix.to/", sourceLang: "Anh / Raw", chapterTitle: "Comix.to (Webtoon & Manga)", tag: "Manga", accentHex: 0x6366F1),
]

@MainActor
@Observable
final class AppSettingsStore {

    static let shared = AppSettingsStore()

    @ObservationIgnored
    private let defaults = UserDefaults.standard
    @ObservationIgnored
    private let keychainService = "com.truyentranslator.apikey"
    @ObservationIgnored
    private let keychainAccount = "gemini"

    var selectedModel: TranslationModelOption = .gemini35FlashLite {
        didSet {
            defaults.set(selectedModel.rawValue, forKey: "tt_model_id")
            if selectedModel.requiresApiKey && selectedModel.isImplemented && lastOnlineModel != selectedModel {
                lastOnlineModel = selectedModel
            }
        }
    }
    var lastOnlineModel: TranslationModelOption = .gemini35FlashLite {
        didSet {
            guard lastOnlineModel.requiresApiKey && lastOnlineModel.isImplemented else { return }
            defaults.set(lastOnlineModel.rawValue, forKey: "tt_last_online_model_id")
        }
    }
    var isOfflineTranslation: Bool {
        get { !selectedModel.requiresApiKey }
        set {
            if newValue {
                selectedModel = .appleTranslationOffline
            } else {
                selectedModel = (lastOnlineModel.requiresApiKey && lastOnlineModel.isImplemented)
                    ? lastOnlineModel
                    : .gemini35FlashLite
            }
        }
    }
    var qualityMode: TranslationQualityMode = .advanced {
        didSet {
            defaults.set(qualityMode.rawValue, forKey: "tt_quality_mode")
            detectorStrategy = qualityMode.detectorOption
            inpaintStrategy = qualityMode.inpaintOption
        }
    }
    var effectiveDetectorModelId: String {
        qualityMode.detectorModelId
    }
    var effectiveInpaintModelId: String {
        qualityMode.inpaintOption.rawValue
    }
    var sourceLanguageOption: OfflineLanguageOption {
        get { OfflineLanguageOption(rawValue: offlineSourceLanguage) ?? .auto }
        set { offlineSourceLanguage = newValue.rawValue }
    }
    var inpaintStrategy: InpaintOption = .aotOnnx {
        didSet { defaults.set(inpaintStrategy.rawValue, forKey: "tt_inpaint_model") }
    }
    var detectorStrategy: DetectorOption = .hybridAi {
        didSet { defaults.set(detectorStrategy.rawValue, forKey: "tt_detector_model") }
    }
    var ocrEngine: OcrEngineOption = .auto {
        didSet { defaults.set(ocrEngine.rawValue, forKey: "tt_ocr_engine") }
    }

    var useAppleVisionOcr: Bool = true {
        didSet { defaults.set(useAppleVisionOcr, forKey: "tt_vision_ocr") }
    }
    var verticalMangaText: Bool = true {
        didSet { defaults.set(verticalMangaText, forKey: "tt_vertical_manga") }
    }
    var groupSpeechBubbles: Bool = true {
        didSet { defaults.set(groupSpeechBubbles, forKey: "tt_group_bubbles") }
    }

    var ignoreHeaderFooterNav: Bool = true {
        didSet { defaults.set(ignoreHeaderFooterNav, forKey: "tt_ignore_header") }
    }
    var centerColumnOnly: Bool = true {
        didSet { defaults.set(centerColumnOnly, forKey: "tt_center_only") }
    }
    var filterSmallIconsAndBanners: Bool = true {
        didSet { defaults.set(filterSmallIconsAndBanners, forKey: "tt_filter_small") }
    }

    var lockReaderBarsHidden: Bool = false
    var floatingGlassClear: Bool = false {
        didSet { defaults.set(floatingGlassClear, forKey: "tt_floating_glass_clear") }
    }
    var floatingGlassOpacity: Double = 0.85 {
        didSet {
            let clamped = Self.clampedFloatingOpacity(floatingGlassOpacity)
            if clamped != floatingGlassOpacity {
                floatingGlassOpacity = clamped
                return
            }
            defaults.set(clamped, forKey: "tt_floating_glass_opacity")
        }
    }

    static func clampedFloatingOpacity(_ value: Double) -> Double {
        min(1.0, max(0.25, value))
    }

    var adBlockEnabled: Bool = true {
        didSet { defaults.set(adBlockEnabled, forKey: "tt_adblock") }
    }
    var abpvnEnabled: Bool = true {
        didSet { defaults.set(abpvnEnabled, forKey: "tt_ad_abpvn") }
    }
    var adGuardBaseEnabled: Bool = true {
        didSet { defaults.set(adGuardBaseEnabled, forKey: "tt_ad_adguard_base") }
    }
    var adGuardMobileEnabled: Bool = true {
        didSet { defaults.set(adGuardMobileEnabled, forKey: "tt_ad_adguard_mobile") }
    }
    var uBlockShieldEnabled: Bool = true {
        didSet { defaults.set(uBlockShieldEnabled, forKey: "tt_ad_ublock") }
    }
    var easyListEnabled: Bool = true {
        didSet { defaults.set(easyListEnabled, forKey: "tt_ad_easylist") }
    }
    var mangaPopupEnabled: Bool = true {
        didSet { defaults.set(mangaPopupEnabled, forKey: "tt_ad_popup") }
    }
    var cosmeticCssEnabled: Bool = true {
        didSet { defaults.set(cosmeticCssEnabled, forKey: "tt_ad_cosmetic") }
    }
    var adBlockWhitelistedDomains: Set<String> = [] {
        didSet {
            defaults.set(Array(adBlockWhitelistedDomains).sorted(), forKey: "tt_ad_whitelist")
        }
    }
    var adBlockLastUpdatedAt: Date? = nil {
        didSet {
            if let adBlockLastUpdatedAt {
                defaults.set(adBlockLastUpdatedAt.timeIntervalSince1970, forKey: "tt_ad_last_updated")
            } else {
                defaults.removeObject(forKey: "tt_ad_last_updated")
            }
        }
    }

    func isDomainWhitelisted(_ host: String) -> Bool {
        let domain = AdBlockRules.registrableDomain(for: host)
        guard !domain.isEmpty else { return false }
        return adBlockWhitelistedDomains.contains(domain) || adBlockWhitelistedDomains.contains(host.lowercased())
    }

    func toggleDomainWhitelist(_ host: String) {
        let domain = AdBlockRules.registrableDomain(for: host)
        let key = domain.isEmpty ? host.lowercased() : domain
        guard !key.isEmpty else { return }
        if adBlockWhitelistedDomains.contains(key) {
            adBlockWhitelistedDomains.remove(key)
        } else {
            adBlockWhitelistedDomains.insert(key)
        }
    }

    var translationStyle: String = "Tự nhiên (Truyện tranh)" {
        didSet { defaults.set(translationStyle, forKey: "tt_style") }
    }
    var offlineSourceLanguage: String = "auto" {
        didSet { defaults.set(offlineSourceLanguage, forKey: "tt_offline_src_lang") }
    }
    var translatedFontSize: Double = 14.0 {
        didSet { defaults.set(translatedFontSize, forKey: "tt_font_size") }
    }
    var translatedFontName: String = "system" {
        didSet {
            let trimmed = translatedFontName.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(trimmed.isEmpty ? "system" : trimmed, forKey: "tt_font_name")
        }
    }
    var autoFontSizeBySource: Bool = true {
        didSet { defaults.set(autoFontSizeBySource, forKey: "tt_auto_font_size") }
    }
    var comicUppercaseDialogue: Bool = true {
        didSet { defaults.set(comicUppercaseDialogue, forKey: "tt_comic_uppercase") }
    }

    var geminiApiKey: String = "" {
        didSet { saveKeychainApiKey(geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    var hasConfiguredApiKeyForSelectedProvider: Bool {
        guard selectedModel.requiresApiKey else { return true }
        switch selectedModel.provider {
        case .googleGemini:
            return !geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .appleOffline:
            return true
        case .xaiGrok:
            return false
        }
    }

    var recentHistory: [SitePreset] = []

    var adBlockLists: [AdBlockListOption] {
        [
            AdBlockListOption(
                id: "abpvn",
                title: "ABPVN (Việt Nam & Nhà cái)",
                subtitle: "Bộ lọc tiếng Việt tương tự Cốc Cốc: chặn nhà cái, Shopee/Lazada & banner truyện VN",
                ruleCount: "ABPVN + VN",
                enabled: abpvnEnabled
            ),
            AdBlockListOption(
                id: "adguard_base",
                title: "AdGuard Base & Anti-Adblock",
                subtitle: "Chặn script tạo domain ngẫu nhiên (DGA), pop-up giả thông báo & trang truyện quốc tế",
                ruleCount: "41.000+ luật",
                enabled: adGuardBaseEnabled
            ),
            AdBlockListOption(
                id: "adguard_mobile",
                title: "AdGuard Mobile & Popups",
                subtitle: "Chặn quảng cáo di động, pop-up nổi và lớp phủ gây phiền trên mobile",
                ruleCount: "33.000+ luật",
                enabled: adGuardMobileEnabled
            ),
            AdBlockListOption(
                id: "ublock_shield",
                title: "uBlock Origin Shield & Badware",
                subtitle: "Vô hiệu hóa script popunder, mã độc & anti-adblock theo từng tên miền",
                ruleCount: "18.000+ luật",
                enabled: uBlockShieldEnabled
            ),
            AdBlockListOption(
                id: "easylist",
                title: "EasyList Global (WebKit)",
                subtitle: "Bộ lọc 45.000 luật mạng quốc tế CC BY-SA 3.0 chạy trực tiếp trong WebKit",
                ruleCount: "45.000 luật",
                enabled: easyListEnabled
            ),
            AdBlockListOption(
                id: "manga_popup",
                title: "Khiên Pop-up, Redirect & Deep-link",
                subtitle: "Chặn cướp cú chạm, mở app ngoài (Shopee/App Store) & nhảy tab ngầm",
                ruleCount: "Chặn popunder",
                enabled: mangaPopupEnabled
            ),
            AdBlockListOption(
                id: "cosmetic",
                title: "Cosmetic CSS & Scriptlets (Rust)",
                subtitle: "Ẩn khung GIF/banner trống theo domain & tiêm script vô hiệu hóa popunder",
                ruleCount: "CSS + JS",
                enabled: cosmeticCssEnabled
            ),
        ]
    }

    func setAdBlockListEnabled(_ id: String, _ enabled: Bool) {
        switch id {
        case "abpvn": abpvnEnabled = enabled
        case "adguard_base": adGuardBaseEnabled = enabled
        case "adguard_mobile": adGuardMobileEnabled = enabled
        case "ublock_shield": uBlockShieldEnabled = enabled
        case "easylist": easyListEnabled = enabled
        case "manga_popup": mangaPopupEnabled = enabled
        case "cosmetic": cosmeticCssEnabled = enabled
        default: break
        }
    }

    func recordVisitedPage(url: String, title: String) {
        guard url.hasPrefix("http"), let parsed = URL(string: url), let host = parsed.host else { return }
        recentHistory.removeAll { $0.url == url }
        let entry = SitePreset(
            name: host,
            url: url,
            sourceLang: "Tự nhận diện",
            chapterTitle: title.isEmpty ? host : title,
            tag: "Gần đây",
            accentHex: 0x6366F1
        )
        recentHistory.insert(entry, at: 0)
        if recentHistory.count > 20 {
            recentHistory.removeLast()
        }
        if let data = try? JSONEncoder().encode(recentHistory) {
            defaults.set(data, forKey: "tt_recent_history")
        }
    }

    private init() {
        if let onlineRaw = defaults.string(forKey: "tt_last_online_model_id"),
           let onlineOpt = TranslationModelOption(rawValue: onlineRaw),
           onlineOpt.isImplemented, onlineOpt.requiresApiKey {
            lastOnlineModel = onlineOpt
        }

        if let raw = defaults.string(forKey: "tt_model_id"),
           let opt = TranslationModelOption(rawValue: raw), opt.isImplemented {
            selectedModel = opt
            if opt.requiresApiKey {
                lastOnlineModel = opt
            }
        }

        if let raw = defaults.string(forKey: "tt_quality_mode") {
            switch raw {
            case "standard", "fast":
                qualityMode = .standard
            case "advanced", "balanced", "quality":
                qualityMode = .advanced
            default:
                qualityMode = .advanced
            }
        } else {
            qualityMode = .advanced
        }

        // Fixed optimal AI & web-extraction settings (kept automatic so users never need manual tuning)
        inpaintStrategy = qualityMode.inpaintOption
        detectorStrategy = qualityMode.detectorOption
        ocrEngine = .auto
        useAppleVisionOcr = true
        verticalMangaText = true
        groupSpeechBubbles = true
        autoFontSizeBySource = true
        comicUppercaseDialogue = true
        ignoreHeaderFooterNav = true
        centerColumnOnly = true
        filterSmallIconsAndBanners = true

        if let s = defaults.string(forKey: "tt_style") { translationStyle = s }
        if let osl = defaults.string(forKey: "tt_offline_src_lang") { offlineSourceLanguage = osl }
        if defaults.object(forKey: "tt_font_size") != nil {
            translatedFontSize = FontSizeTier.nearest(to: defaults.double(forKey: "tt_font_size")).rawValue
        }
        if let fn = defaults.string(forKey: "tt_font_name") { translatedFontName = fn }
        if defaults.object(forKey: "tt_floating_glass_clear") != nil {
            floatingGlassClear = defaults.bool(forKey: "tt_floating_glass_clear")
        }
        if defaults.object(forKey: "tt_floating_glass_opacity") != nil {
            floatingGlassOpacity = Self.clampedFloatingOpacity(defaults.double(forKey: "tt_floating_glass_opacity"))
        }
        if defaults.object(forKey: "tt_adblock") != nil {
            adBlockEnabled = defaults.bool(forKey: "tt_adblock")
        }
        if defaults.object(forKey: "tt_ad_abpvn") != nil {
            abpvnEnabled = defaults.bool(forKey: "tt_ad_abpvn")
        }
        if defaults.object(forKey: "tt_ad_adguard_base") != nil {
            adGuardBaseEnabled = defaults.bool(forKey: "tt_ad_adguard_base")
        }
        if defaults.object(forKey: "tt_ad_adguard_mobile") != nil {
            adGuardMobileEnabled = defaults.bool(forKey: "tt_ad_adguard_mobile")
        }
        if defaults.object(forKey: "tt_ad_ublock") != nil {
            uBlockShieldEnabled = defaults.bool(forKey: "tt_ad_ublock")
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
        if let wl = defaults.stringArray(forKey: "tt_ad_whitelist") {
            adBlockWhitelistedDomains = Set(wl.map { $0.lowercased() }.filter { !$0.isEmpty })
        }
        if defaults.object(forKey: "tt_ad_last_updated") != nil {
            let ts = defaults.double(forKey: "tt_ad_last_updated")
            if ts > 0 {
                adBlockLastUpdatedAt = Date(timeIntervalSince1970: ts)
            }
        }
        if let histData = defaults.data(forKey: "tt_recent_history"),
           let decoded = try? JSONDecoder().decode([SitePreset].self, from: histData) {
            recentHistory = decoded
        }
        geminiApiKey = readKeychainApiKey() ?? ""
    }

    private func saveKeychainApiKey(_ value: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var addQuery = query
        addQuery[kSecValueData as String] = Data(value.utf8)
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
