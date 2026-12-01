import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../models/app_state.dart';
import '../services/native_bridge.dart';
import '../widgets/adblock_sheet.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.settings,
    this.onConfigSynced,
  });

  final AppSettingsState settings;
  final VoidCallback? onConfigSynced;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final TextEditingController _apiKeyController = TextEditingController();
  bool _obscureApiKey = true;
  bool _verifyingKey = false;
  String? _verifyMessage;
  bool? _verifyOk;

  @override
  void initState() {
    super.initState();
    _apiKeyController.text = widget.settings.geminiApiKey;
    widget.settings.addListener(_syncControllerFromSettings);
  }

  void _syncControllerFromSettings() {
    if (_apiKeyController.text != widget.settings.geminiApiKey &&
        !_apiKeyController.selection.isValid) {
      _apiKeyController.text = widget.settings.geminiApiKey;
    } else if (_apiKeyController.text.isEmpty &&
        widget.settings.geminiApiKey.isNotEmpty) {
      _apiKeyController.text = widget.settings.geminiApiKey;
    }
  }

  @override
  void dispose() {
    widget.settings.removeListener(_syncControllerFromSettings);
    _apiKeyController.dispose();
    super.dispose();
  }

  Future<void> _testGeminiKey() async {
    final key = _apiKeyController.text.trim();
    widget.settings.setGeminiApiKey(key);
    setState(() {
      _verifyingKey = true;
      _verifyMessage = null;
      _verifyOk = null;
    });

    final res = await NativeGlobalBridge.verifyGeminiKey(
      modelId: widget.settings.selectedModel.id,
      apiKey: key,
    );
    if (!mounted) return;
    setState(() {
      _verifyingKey = false;
      _verifyOk = res.ok;
      _verifyMessage = res.message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    const styleOptions = [
      'Tự nhiên (Truyện tranh)',
      'Hán Việt / Tu tiên',
      'Thân mật (Manga Nhật)',
    ];

    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: const Color(0xFF0D0F16),
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 36),
              children: [
                const Text(
                  'Mô hình AI & Bộ lọc',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Apple Vision OCR iOS 18+, Gemini API Key & cài đặt trình duyệt',
                  style: TextStyle(color: Colors.white54, fontSize: 13),
                ),
                const SizedBox(height: 20),

                // 1. OCR Section
                const _SectionTitle(
                  title: '1. Nhận diện chữ (OCR iOS 18+)',
                  subtitle: 'Chạy trực tiếp Apple Vision Framework trên máy',
                ),
                const SizedBox(height: 8),
                _SettingsCard(
                  children: [
                    _SwitchRow(
                      icon: CupertinoIcons.eye_fill,
                      iconColor: const Color(0xFF38BDF8),
                      title: 'Apple Vision OCR (VNRecognizeTextRequest)',
                      subtitle:
                          'Tự nhận diện Nhật / Hàn / Trung / Anh offline miễn phí',
                      value: settings.useAppleVisionOcr,
                      onChanged: (v) {
                        settings.setUseAppleVisionOcr(v);
                        widget.onConfigSynced?.call();
                      },
                    ),
                    const Divider(color: Colors.white10, height: 1),
                    _SwitchRow(
                      icon: CupertinoIcons.textformat_abc,
                      iconColor: const Color(0xFF60A5FA),
                      title: 'Ưu tiên chữ đọc dọc (Manga Nhật/Trung)',
                      subtitle: 'Sắp xếp cột chữ từ phải sang trái trong bóng thoại',
                      value: settings.verticalMangaText,
                      onChanged: (v) {
                        settings.setVerticalMangaText(v);
                        widget.onConfigSynced?.call();
                      },
                    ),
                    const Divider(color: Colors.white10, height: 1),
                    _SwitchRow(
                      icon: CupertinoIcons.chat_bubble_2_fill,
                      iconColor: const Color(0xFF818CF8),
                      title: 'Gom nhóm theo bóng thoại',
                      subtitle: 'Gửi nguyên cụm thoại thay vì từng dòng rời',
                      value: settings.groupSpeechBubbles,
                      onChanged: (v) {
                        settings.setGroupSpeechBubbles(v);
                        widget.onConfigSynced?.call();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 20),

                // 2. Translation Model Section
                const _SectionTitle(
                  title: '2. Model Dịch AI (Chỉ gửi chữ OCR)',
                  subtitle:
                      'Apple Vision OCR lấy chữ trên iPhone → Chỉ gửi text cho Gemini 3.5 / 3.1 Flash-Lite',
                ),
                const SizedBox(height: 8),
                for (final model in TranslationModel.values)
                  _ModelOptionCard(
                    model: model,
                    selected: settings.selectedModel == model,
                    onTap: () {
                      settings.setTranslationModel(model);
                      widget.onConfigSynced?.call();
                    },
                  ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF161A26),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Colors.white10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Gemini API Key (lưu trong iOS Keychain)',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _apiKeyController,
                        obscureText: _obscureApiKey,
                        onChanged: (val) {
                          settings.setGeminiApiKey(val);
                          widget.onConfigSynced?.call();
                        },
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                        ),
                        decoration: InputDecoration(
                          hintText: 'AIzaSy...',
                          hintStyle: const TextStyle(
                            color: Colors.white30,
                            fontSize: 12.5,
                          ),
                          filled: true,
                          fillColor: const Color(0xFF1E2333),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none,
                          ),
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscureApiKey
                                  ? CupertinoIcons.eye
                                  : CupertinoIcons.eye_slash,
                              size: 18,
                              color: Colors.white54,
                            ),
                            onPressed: () {
                              setState(() => _obscureApiKey = !_obscureApiKey);
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF4F46E5),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 9,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: _verifyingKey ? null : _testGeminiKey,
                            icon: _verifyingKey
                                ? const CupertinoActivityIndicator(
                                    color: Colors.white,
                                    radius: 8,
                                  )
                                : const Icon(
                                    CupertinoIcons.checkmark_shield,
                                    size: 16,
                                  ),
                            label: Text(
                              _verifyingKey
                                  ? 'Đang kiểm tra...'
                                  : 'Kiểm tra kết nối',
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          if (_verifyMessage != null)
                            Expanded(
                              child: Text(
                                _verifyMessage!,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: _verifyOk == true
                                      ? const Color(0xFF86EFAC)
                                      : const Color(0xFFFCA5A5),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'Văn phong dịch',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final style in styleOptions)
                            ChoiceChip(
                              label: Text(
                                style,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: settings.translationStyle == style
                                      ? Colors.white
                                      : Colors.white70,
                                ),
                              ),
                              selected: settings.translationStyle == style,
                              selectedColor: const Color(0xFF4F46E5),
                              backgroundColor: const Color(0xFF1E2333),
                              side: const BorderSide(color: Colors.white10),
                              onSelected: (_) {
                                settings.setTranslationStyle(style);
                                widget.onConfigSynced?.call();
                              },
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),

                // 3. Inpainting & Text Overlay Section
                const _SectionTitle(
                  title: '3. Xoá nền & Đè chữ khi bấm ảnh',
                  subtitle: 'Xử lý nhanh bằng CoreImage / CoreGraphics trên iOS',
                ),
                const SizedBox(height: 8),
                _SettingsCard(
                  children: [
                    for (int i = 0; i < InpaintStrategy.values.length; i++) ...[
                      if (i > 0) const Divider(color: Colors.white10, height: 1),
                      _InpaintOptionRow(
                        strategy: InpaintStrategy.values[i],
                        selected: settings.inpaintStrategy ==
                            InpaintStrategy.values[i],
                        onTap: () => settings
                            .setInpaintStrategy(InpaintStrategy.values[i]),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 10),
                _SettingsCard(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                'Cỡ chữ đè lên bóng thoại',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                '${settings.translatedFontSize.toStringAsFixed(0)} pt',
                                style: const TextStyle(
                                  color: Color(0xFFA5B4FC),
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                          Slider(
                            value: settings.translatedFontSize,
                            min: 11,
                            max: 19,
                            divisions: 8,
                            activeColor: const Color(0xFF6366F1),
                            onChanged: (v) {
                              settings.setTranslatedFontSize(v);
                              widget.onConfigSynced?.call();
                            },
                          ),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(color: Colors.black, width: 2),
                            ),
                            child: Text(
                              'Xem trước: "Cuối cùng cậu cũng tới rồi à!"',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: const Color(0xFF141418),
                                fontSize: settings.translatedFontSize,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),

                // 4. Smart Center Image Extractor Section
                const _SectionTitle(
                  title: '4. Chụp & Lọc vùng giữa trang',
                  subtitle: 'Khi ấn Dịch, tự ẩn header/thanh dính và cắt vùng truyện giữa',
                ),
                const SizedBox(height: 8),
                _SettingsCard(
                  children: [
                    _SwitchRow(
                      icon: CupertinoIcons.rectangle_compress_vertical,
                      iconColor: const Color(0xFFF59E0B),
                      title: 'Ẩn Header, Nav, Footer & Thanh dính khi chụp',
                      subtitle: 'Tạm ẩn thanh nổi/menu khi takeSnapshot để không dính chữ thừa',
                      value: settings.ignoreHeaderFooterNav,
                      onChanged: (v) {
                        settings.setIgnoreHeaderFooterNav(v);
                        widget.onConfigSynced?.call();
                      },
                    ),
                    const Divider(color: Colors.white10, height: 1),
                    _SwitchRow(
                      icon: CupertinoIcons.viewfinder,
                      iconColor: const Color(0xFF34D399),
                      title: 'Chỉ lấy chuỗi ảnh cột giữa màn hình',
                      subtitle: 'Lọc theo trục giữa viewport, loại cột bên',
                      value: settings.centerColumnOnly,
                      onChanged: (v) {
                        settings.setCenterColumnOnly(v);
                        widget.onConfigSynced?.call();
                      },
                    ),
                    const Divider(color: Colors.white10, height: 1),
                    _SwitchRow(
                      icon: CupertinoIcons.photo_on_rectangle,
                      iconColor: const Color(0xFFF472B6),
                      title: 'Lọc bỏ icon, avatar & banner dẹt',
                      subtitle: 'Bỏ ảnh nhỏ hoặc banner ngang quảng cáo',
                      value: settings.filterSmallIconsAndBanners,
                      onChanged: (v) {
                        settings.setFilterSmallIconsAndBanners(v);
                        widget.onConfigSynced?.call();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 20),

                // 5. AdBlock Quick Card
                const _SectionTitle(
                  title: '5. Extension Chặn Quảng Cáo',
                  subtitle: 'Tích hợp WKContentRuleListStore vào WKWebView',
                ),
                const SizedBox(height: 8),
                InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () {
                    showModalBottomSheet<void>(
                      context: context,
                      backgroundColor: Colors.transparent,
                      isScrollControlled: true,
                      builder: (_) => AdBlockControlSheet(
                        settings: settings,
                        currentDomain: 'Tất cả trang',
                        onConfigChanged: widget.onConfigSynced,
                      ),
                    );
                  },
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF161A26),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.white10),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          settings.adBlockEnabled
                              ? CupertinoIcons.shield_lefthalf_fill
                              : CupertinoIcons.shield_slash,
                          color: settings.adBlockEnabled
                              ? const Color(0xFF4ADE80)
                              : Colors.white54,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Quản lý bộ lọc quảng cáo WebKit',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                settings.adBlockEnabled
                                    ? 'Đang bật (${settings.adBlockLists.where((e) => e.enabled).length}/3 bộ lọc)'
                                    : 'Đang tắt',
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const Icon(
                          CupertinoIcons.chevron_forward,
                          size: 16,
                          color: Colors.white38,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 15,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          subtitle,
          style: const TextStyle(color: Colors.white54, fontSize: 12),
        ),
      ],
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF161A26),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white10),
      ),
      child: Column(children: children),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        children: [
          Icon(icon, size: 20, color: iconColor),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(color: Colors.white54, fontSize: 11.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          CupertinoSwitch(
            value: value,
            activeTrackColor: const Color(0xFF6366F1),
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

class _ModelOptionCard extends StatelessWidget {
  const _ModelOptionCard({
    required this.model,
    required this.selected,
    required this.onTap,
  });

  final TranslationModel model;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = model.isImplemented;
    return GestureDetector(
      onTap: enabled ? onTap : null,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFF1F223B)
              : enabled
                  ? const Color(0xFF161A26)
                  : const Color(0xFF13151E),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected
                ? const Color(0xFF818CF8)
                : enabled
                    ? Colors.white10
                    : Colors.white.withValues(alpha: 0.05),
          ),
        ),
        child: Row(
          children: [
            Icon(
              selected
                  ? CupertinoIcons.checkmark_circle_fill
                  : enabled
                      ? CupertinoIcons.circle
                      : CupertinoIcons.lock_fill,
              color: selected
                  ? const Color(0xFF818CF8)
                  : enabled
                      ? Colors.white30
                      : Colors.white24,
              size: 20,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          model.name,
                          style: TextStyle(
                            color: enabled ? Colors.white : Colors.white54,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: enabled
                              ? const Color(0xFF6366F1).withValues(alpha: 0.22)
                              : Colors.white10,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          model.badge,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: enabled
                                ? const Color(0xFFC7D2FE)
                                : Colors.white38,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    model.description,
                    style: TextStyle(
                      color: enabled ? Colors.white60 : Colors.white38,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InpaintOptionRow extends StatelessWidget {
  const _InpaintOptionRow({
    required this.strategy,
    required this.selected,
    required this.onTap,
  });

  final InpaintStrategy strategy;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isSelectable = strategy == InpaintStrategy.coreGraphicsSmartFill;
    return InkWell(
      onTap: isSelectable ? onTap : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Icon(
              selected
                  ? CupertinoIcons.checkmark_circle_fill
                  : isSelectable
                      ? CupertinoIcons.circle
                      : CupertinoIcons.lock_fill,
              color: selected
                  ? const Color(0xFF818CF8)
                  : isSelectable
                      ? Colors.white30
                      : Colors.white24,
              size: 20,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    strategy.title,
                    style: TextStyle(
                      color: isSelectable ? Colors.white : Colors.white54,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    strategy.subtitle,
                    style: TextStyle(
                      color: isSelectable ? Colors.white54 : Colors.white38,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
