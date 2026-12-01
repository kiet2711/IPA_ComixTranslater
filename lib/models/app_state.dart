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
  gemmaModels(
    id: 'gemma-series',
    name: 'Gemma (2 models)',
    provider: 'Google Gemma',
    description: 'Tạm chưa thiết kế • Sẽ bổ sung sau.',
    isImplemented: false,
    badge: 'Chưa thiết kế',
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
}

enum InpaintStrategy {
  coreGraphicsSmartFill(
    title: 'CoreImage / CoreGraphics (Nhanh trên iPhone)',
    subtitle: 'Tự lấy mẫu màu viền quanh chữ để xoá sạch bóng thoại & đè chữ ngay.',
  ),
  lamaCoreMl(
    title: 'LaMa / MI-GAN CoreML (Dự phòng mở rộng)',
    subtitle: 'Để dành cho giai đoạn sau nếu cần tái tạo nền vẽ phức tạp.',
  );

  const InpaintStrategy({
    required this.title,
    required this.subtitle,
  });

  final String title;
  final String subtitle;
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
      title: 'EasyList + EasyPrivacy (iOS JSON)',
      subtitle: 'Biên dịch trực tiếp sang WKContentRuleListStore của WebKit',
      ruleCount: 'Domain QC phổ biến',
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

  // Typesetting & Gemini settings
  double translatedFontSize = 14.0;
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
      translationStyle = (map['translationStyle'] as String?) ?? translationStyle;
      translatedFontSize =
          (map['translatedFontSize'] as num?)?.toDouble() ?? translatedFontSize;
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
      'translationStyle': translationStyle,
      'translatedFontSize': translatedFontSize,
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
    inpaintStrategy = strategy;
    notifyListeners();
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

  void setTranslationStyle(String value) {
    translationStyle = value;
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
