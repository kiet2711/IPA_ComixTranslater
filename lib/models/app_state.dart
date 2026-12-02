import 'package:flutter/material.dart';
import '../services/native_bridge.dart';

enum TranslationModel {
  gemini35FlashLite(
    id: 'gemini-3.5-flash-lite',
    name: 'Gemini 3.5 Flash-Lite',
    provider: 'Google Gemini API',
    description: 'Mặc định • Tốc độ cao, tối ưu dịch thoại truyện tranh.',
    isImplemented: true,
    badge: 'Khuyên dùng',
  ),
  gemini31FlashLite(
    id: 'gemini-3.1-flash-lite',
    name: 'Gemini 3.1 Flash-Lite',
    provider: 'Google Gemini API',
    description: 'Nhẹ & tiết kiệm chi phí, phù hợp dịch từng khung nhanh.',
    isImplemented: true,
    badge: 'Ổn định',
  ),
  gemma4_26b(
    id: 'gemma-4-26b-a4b-it',
    name: 'Gemma 4 26B',
    provider: 'Google Gemma (Gemini API)',
    description: 'Gemma 4 26B A4B MoE • Dùng chung Gemini API Key.',
    isImplemented: true,
    badge: 'Nhanh',
  ),
  gemma4_31b(
    id: 'gemma-4-31b-it',
    name: 'Gemma 4 31B',
    provider: 'Google Gemma (Gemini API)',
    description: 'Gemma 4 31B Dense • Dịch ngữ cảnh tốt, dùng chung Gemini API Key.',
    isImplemented: true,
    badge: 'Mạnh',
  ),
  appleTranslationOffline(
    id: 'apple-translation',
    name: 'Apple Translation (Offline)',
    provider: 'Apple iOS 18+ On-Device',
    description: 'Dịch trực tiếp trên iPhone không cần Internet hay API Key.',
    isImplemented: true,
    badge: 'Offline',
  ),
  grokApi(
    id: 'grok-api',
    name: 'Grok API',
    provider: 'xAI',
    description: 'Tạm chưa thiết kế • Sẽ bổ sung sau.',
    isImplemented: false,
    badge: 'Chưa thiết kế',
  );

  const TranslationModel({
    required this.id,
    required this.name,
    required this.provider,
    required this.description,
    required this.isImplemented,
    required this.badge,
  });

  final String id;
  final String name;
  final String provider;
  final String description;
  final bool isImplemented;
  final String badge;

  bool get requiresApiKey => this != TranslationModel.appleTranslationOffline;
}

enum DetectorStrategy {
  visionOnly(
    id: 'vision-only',
    title: 'Chỉ dùng Apple Vision',
    subtitle: 'Tích hợp sẵn iOS 18+ • Apple Vision tự gom cụm & đọc chữ nhanh.',
    isImplemented: true,
    badge: 'Mặc định',
  ),
  bubbleDetector(
    id: 'bubble-detector',
    title: '+ Comic Text & Bubble Detector',
    subtitle: 'ONNX Apache-2.0 (~11 MB) • Khoanh bóng thoại chuẩn, gửi Apple Vision đọc chữ.',
    isImplemented: true,
    badge: 'Khung 11MB',
  ),
  comicTextDetector(
    id: 'comic-text-detector',
    title: '+ Comic Text Detector',
    subtitle: 'CoreML GPL-3.0 (~16 MB) • Tạo mask nét chữ xoá SFX + gửi Apple Vision đọc chữ.',
    isImplemented: true,
    badge: 'Mask 16MB',
  );

  const DetectorStrategy({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.isImplemented,
    required this.badge,
  });

  final String id;
  final String title;
  final String subtitle;
  final bool isImplemented;
  final String badge;
}

enum InpaintStrategy {
  coreGraphicsSmartFill(
    id: 'coregraphics-smart',
    title: 'CoreImage / CoreGraphics',
    subtitle: 'Chạy ngay trên iPhone • Xoá bóng thoại & nét chữ trên tranh.',
    isImplemented: true,
    badge: 'Nhanh',
  ),
  miganCoreMl(
    id: 'migan-coreml',
    title: 'MI-GAN CoreML',
    subtitle: 'Model AI trên iPhone (~13 MB) • Tái tạo nền tranh & sóng biển tự nhiên.',
    isImplemented: true,
    badge: 'AI 13MB',
  ),
  aotOnnx(
    id: 'aot-onnx',
    title: 'AOT Inpainting',
    subtitle: 'CoreML MIT (~5.6 MB) • Tái tạo nền phức tạp bằng Neural Engine trên iPhone.',
    isImplemented: true,
    badge: 'AI 6MB',
  ),
  lamaCoreMl(
    id: 'lama-coreml',
    title: 'LaMa CoreML',
    subtitle: 'Tái tạo nền screentone/tranh phức tạp (~200 MB, chưa tích hợp).',
    isImplemented: false,
    badge: 'Chưa thiết kế',
  );

  const InpaintStrategy({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.isImplemented,
    required this.badge,
  });

  final String id;
  final String title;
  final String subtitle;
  final bool isImplemented;
  final String badge;
}

enum BrowserViewMode {
  webPage,
  extractedCenterOnly,
}

class MockSitePreset {
  const MockSitePreset({
    required this.name,
    required this.url,
    required this.sourceLang,
    required this.chapterTitle,
    required this.tag,
    required this.accentColor,
  });

  final String name;
  final String url;
  final String sourceLang;
  final String chapterTitle;
  final String tag;
  final Color accentColor;
}

class AdBlockListOption {
  AdBlockListOption({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.ruleCount,
    this.enabled = true,
  });

  final String id;
  final String title;
  final String subtitle;
  final String ruleCount;
  bool enabled;
}

class AppSettingsState extends ChangeNotifier {
  TranslationModel selectedModel = TranslationModel.gemini35FlashLite;
  InpaintStrategy inpaintStrategy = InpaintStrategy.coreGraphicsSmartFill;
  DetectorStrategy detectorStrategy = DetectorStrategy.visionOnly;

  // Apple Vision OCR (iOS 18+)
  bool useAppleVisionOcr = true;
  bool verticalMangaText = true;
  bool groupSpeechBubbles = true;

  // Smart center image extractor
  bool ignoreHeaderFooterNav = true;
  bool centerColumnOnly = true;
  bool filterSmallIconsAndBanners = true;

  // AdBlock extension (WKContentRuleList + Cosmetic CSS)
  bool adBlockEnabled = true;
  bool cosmeticCssHider = true;
  int liveBlockedCount = 0;

  final List<AdBlockListOption> adBlockLists = [
    AdBlockListOption(
      id: 'easylist',
      title: 'EasyList (iOS JSON)',
      subtitle: 'Bộ lọc 45.000 luật mạng CC BY-SA 3.0 biên dịch vào Safari WebKit',
      ruleCount: '45.000 luật',
      enabled: true,
    ),
    AdBlockListOption(
      id: 'manga_popup',
      title: 'Chặn Pop-up & Redirect trang truyện',
      subtitle: 'Ngăn window.open và chuyển hướng sang tab quảng cáo',
      ruleCount: 'Chặn popunder',
      enabled: true,
    ),
    AdBlockListOption(
      id: 'cosmetic',
      title: 'Cosmetic CSS Filter',
      subtitle: 'Ẩn khung quảng cáo trống & banner nổi trên trang',
      ruleCount: 'CSS Hider',
      enabled: true,
    ),
  ];

  // Typesetting & Gemini / Offline Translation settings
  double translatedFontSize = 14.0;
  String translatedFontName = 'system';
  bool autoFontSizeBySource = true;
  bool comicUppercaseDialogue = true;
  String offlineSourceLanguage = 'auto';
  String translationStyle = 'Tự nhiên (Truyện tranh)';
  String geminiApiKey = '';

  // History of visited real URLs
  final List<MockSitePreset> recentHistory = [];

  bool _loaded = false;
  bool get isLoaded => _loaded;

  Future<void> loadFromNative() async {
    final map = await NativeGlobalBridge.loadConfig();
    if (map != null) {
      final modelId = map['selectedModelId'] as String?;
      for (final m in TranslationModel.values) {
        if (m.id == modelId && m.isImplemented) {
          selectedModel = m;
          break;
        }
      }
      final inpaintId = map['inpaintModelId'] as String?;
      for (final inp in InpaintStrategy.values) {
        if (inp.id == inpaintId && inp.isImplemented) {
          inpaintStrategy = inp;
          break;
        }
      }
      final detectorId = map['detectorModelId'] as String?;
      for (final det in DetectorStrategy.values) {
        if (det.id == detectorId && det.isImplemented) {
          detectorStrategy = det;
          break;
        }
      }
      translationStyle = (map['translationStyle'] as String?) ?? translationStyle;
      offlineSourceLanguage =
          (map['offlineSourceLanguage'] as String?) ?? offlineSourceLanguage;
      translatedFontSize =
          (map['translatedFontSize'] as num?)?.toDouble() ?? translatedFontSize;
      translatedFontName =
          (map['translatedFontName'] as String?) ?? translatedFontName;
      autoFontSizeBySource =
          (map['autoFontSizeBySource'] as bool?) ?? autoFontSizeBySource;
      comicUppercaseDialogue =
          (map['comicUppercaseDialogue'] as bool?) ?? comicUppercaseDialogue;
      useAppleVisionOcr = (map['useAppleVisionOcr'] as bool?) ?? useAppleVisionOcr;
      verticalMangaText = (map['verticalMangaText'] as bool?) ?? verticalMangaText;
      groupSpeechBubbles =
          (map['groupSpeechBubbles'] as bool?) ?? groupSpeechBubbles;
      ignoreHeaderFooterNav =
          (map['ignoreHeaderFooterNav'] as bool?) ?? ignoreHeaderFooterNav;
      centerColumnOnly = (map['centerColumnOnly'] as bool?) ?? centerColumnOnly;
      filterSmallIconsAndBanners =
          (map['filterSmallIconsAndBanners'] as bool?) ?? filterSmallIconsAndBanners;
      adBlockEnabled = (map['adBlockEnabled'] as bool?) ?? adBlockEnabled;
      geminiApiKey = (map['geminiApiKey'] as String?) ?? '';

      final easy = (map['easyListEnabled'] as bool?) ?? true;
      final popup = (map['mangaPopupEnabled'] as bool?) ?? true;
      final cosmetic = (map['cosmeticCssEnabled'] as bool?) ?? true;
      cosmeticCssHider = cosmetic;
      for (final list in adBlockLists) {
        if (list.id == 'easylist') list.enabled = easy;
        if (list.id == 'manga_popup') list.enabled = popup;
        if (list.id == 'cosmetic') list.enabled = cosmetic;
      }
    }
    _loaded = true;
    notifyListeners();
  }

  Map<String, dynamic> toNativeConfigMap() {
    bool isListEnabled(String id) =>
        adBlockLists.firstWhere((e) => e.id == id).enabled;

    return {
      'selectedModelId': selectedModel.id,
      'inpaintModelId': inpaintStrategy.id,
      'detectorModelId': detectorStrategy.id,
      'translationStyle': translationStyle,
      'offlineSourceLanguage': offlineSourceLanguage,
      'translatedFontSize': translatedFontSize,
      'translatedFontName': translatedFontName,
      'autoFontSizeBySource': autoFontSizeBySource,
      'comicUppercaseDialogue': comicUppercaseDialogue,
      'useAppleVisionOcr': useAppleVisionOcr,
      'verticalMangaText': verticalMangaText,
      'groupSpeechBubbles': groupSpeechBubbles,
      'ignoreHeaderFooterNav': ignoreHeaderFooterNav,
      'centerColumnOnly': centerColumnOnly,
      'filterSmallIconsAndBanners': filterSmallIconsAndBanners,
      'adBlockEnabled': adBlockEnabled,
      'easyListEnabled': isListEnabled('easylist'),
      'mangaPopupEnabled': isListEnabled('manga_popup'),
      'cosmeticCssEnabled': isListEnabled('cosmetic'),
      'geminiApiKey': geminiApiKey,
    };
  }

  void _persist() {
    NativeGlobalBridge.saveConfig(toNativeConfigMap());
    notifyListeners();
  }

  void setTranslationModel(TranslationModel model) {
    if (!model.isImplemented) return;
    selectedModel = model;
    _persist();
  }

  void setInpaintStrategy(InpaintStrategy strategy) {
    if (!strategy.isImplemented) return;
    inpaintStrategy = strategy;
    _persist();
  }

  void setTranslatedFontName(String value) {
    translatedFontName = value.trim().isEmpty ? 'system' : value.trim();
    _persist();
  }

  void setUseAppleVisionOcr(bool value) {
    useAppleVisionOcr = value;
    _persist();
  }

  void setVerticalMangaText(bool value) {
    verticalMangaText = value;
    _persist();
  }

  void setGroupSpeechBubbles(bool value) {
    groupSpeechBubbles = value;
    _persist();
  }

  void setIgnoreHeaderFooterNav(bool value) {
    ignoreHeaderFooterNav = value;
    _persist();
  }

  void setCenterColumnOnly(bool value) {
    centerColumnOnly = value;
    _persist();
  }

  void setFilterSmallIconsAndBanners(bool value) {
    filterSmallIconsAndBanners = value;
    _persist();
  }

  void setDetectorStrategy(DetectorStrategy strategy) {
    if (!strategy.isImplemented) return;
    detectorStrategy = strategy;
    _persist();
  }

  void setAdBlockEnabled(bool value) {
    adBlockEnabled = value;
    if (!value) liveBlockedCount = 0;
    _persist();
  }

  void toggleAdBlockList(String id, bool value) {
    for (final item in adBlockLists) {
      if (item.id == id) {
        item.enabled = value;
        break;
      }
    }
    if (id == 'cosmetic') cosmeticCssHider = value;
    _persist();
  }

  void setLiveBlockedCount(int count) {
    if (liveBlockedCount == count) return;
    liveBlockedCount = count;
    notifyListeners();
  }

  void setTranslatedFontSize(double value) {
    translatedFontSize = value;
    _persist();
  }

  void setAutoFontSizeBySource(bool value) {
    autoFontSizeBySource = value;
    _persist();
  }

  void setComicUppercaseDialogue(bool value) {
    comicUppercaseDialogue = value;
    _persist();
  }

  void setTranslationStyle(String value) {
    translationStyle = value;
    _persist();
  }

  void setOfflineSourceLanguage(String value) {
    offlineSourceLanguage = value;
    _persist();
  }

  void setGeminiApiKey(String value) {
    geminiApiKey = value.trim();
    _persist();
  }

  void recordVisitedPage(String url, String title) {
    if (url.isEmpty || !url.startsWith('http')) return;
    final host = Uri.tryParse(url)?.host ?? url;
    recentHistory.removeWhere((e) => e.url == url);
    recentHistory.insert(
      0,
      MockSitePreset(
        name: host,
        url: url,
        sourceLang: 'Tự nhận diện',
        chapterTitle: title.isEmpty ? host : title,
        tag: 'Gần đây',
        accentColor: const Color(0xFF6366F1),
      ),
    );
    if (recentHistory.length > 20) {
      recentHistory.removeLast();
    }
    notifyListeners();
  }
}

const List<MockSitePreset> kSampleSites = [
  MockSitePreset(
    name: 'MangaDex',
    url: 'https://mangadex.org/',
    sourceLang: 'Tự nhận diện',
    chapterTitle: 'MangaDex — Đa ngôn ngữ',
    tag: 'Manga',
    accentColor: Color(0xFFFF6740),
  ),
  MockSitePreset(
    name: 'Naver Webtoon',
    url: 'https://comic.naver.com/webtoon',
    sourceLang: 'Hàn (KR)',
    chapterTitle: 'Naver Webtoon (Hàn)',
    tag: 'Webtoon',
    accentColor: Color(0xFF00C73C),
  ),
  MockSitePreset(
    name: 'RawKuma',
    url: 'https://rawkuma.net/',
    sourceLang: 'Nhật (JP)',
    chapterTitle: 'RawKuma (Nhật Raw)',
    tag: 'Manga Raw',
    accentColor: Color(0xFF6C63FF),
  ),
  MockSitePreset(
    name: 'ColaManga',
    url: 'https://www.colamanga.com/',
    sourceLang: 'Trung (ZH)',
    chapterTitle: 'ColaManga (Trung)',
    tag: 'Manhua',
    accentColor: Color(0xFFFF8A3D),
  ),
];
