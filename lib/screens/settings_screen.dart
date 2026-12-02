import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../models/app_state.dart';
import '../services/native_bridge.dart';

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
  final TextEditingController _fontNameController = TextEditingController();
  bool _obscureApiKey = true;
  bool _verifyingKey = false;
  String? _verifyMessage;
  bool? _verifyOk;
  bool _checkingOfflinePack = false;
  String? _offlinePackMessage;
  bool? _offlinePackOk;

  static const List<({String label, String value})> _offlineLanguages = [
    (label: 'Tự động', value: 'auto'),
    (label: 'Nhật (JA)', value: 'ja'),
    (label: 'Hàn (KO)', value: 'ko'),
    (label: 'Trung (ZH)', value: 'zh-Hans'),
    (label: 'Anh (EN)', value: 'en'),
  ];

  static const List<({String label, String value})> _fontPresets = [
    (label: 'Mặc định', value: 'system'),
    (label: 'Chữ tròn', value: 'rounded'),
    (label: 'Gọn nét', value: 'AvenirNextCondensed-DemiBold'),
    (label: 'Viết tay', value: 'ChalkboardSE-Bold'),
    (label: 'Truyện tranh', value: 'MarkerFelt-Wide'),
  ];

  @override
  void initState() {
    super.initState();
    _apiKeyController.text = widget.settings.geminiApiKey;
    _fontNameController.text = _displayFontField(widget.settings.translatedFontName);
    widget.settings.addListener(_syncControllers);
  }

  String _displayFontField(String raw) {
    return raw == 'system' ? '' : raw;
  }

  void _syncControllers() {
    if (_apiKeyController.text.isEmpty && widget.settings.geminiApiKey.isNotEmpty) {
      _apiKeyController.text = widget.settings.geminiApiKey;
    }
    final expectedFont = _displayFontField(widget.settings.translatedFontName);
    if (_fontNameController.text.isEmpty && expectedFont.isNotEmpty) {
      _fontNameController.text = expectedFont;
    }
  }

  @override
  void dispose() {
    widget.settings.removeListener(_syncControllers);
    _apiKeyController.dispose();
    _fontNameController.dispose();
    super.dispose();
  }

  Future<void> _testGeminiKey() async {
    final key = _apiKeyController.text.trim();
    widget.settings.setGeminiApiKey(key);
    widget.onConfigSynced?.call();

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

  void _selectFontPreset(String value) {
    _fontNameController.text = _displayFontField(value);
    widget.settings.setTranslatedFontName(value);
    widget.onConfigSynced?.call();
  }

  Future<void> _prepareOfflinePack() async {
    final code = widget.settings.offlineSourceLanguage == 'auto'
        ? 'ja'
        : widget.settings.offlineSourceLanguage;
    setState(() {
      _checkingOfflinePack = true;
      _offlinePackMessage = null;
      _offlinePackOk = null;
    });

    final statusRes = await NativeGlobalBridge.checkOfflineLanguageStatus(code);
    if (!mounted) return;
    if (statusRes.status == 'installed') {
      setState(() {
        _checkingOfflinePack = false;
        _offlinePackOk = true;
        _offlinePackMessage = statusRes.message;
      });
      return;
    }
    if (statusRes.status == 'unsupported') {
      setState(() {
        _checkingOfflinePack = false;
        _offlinePackOk = false;
        _offlinePackMessage = statusRes.message;
      });
      return;
    }

    final prepRes = await NativeGlobalBridge.prepareOfflineLanguage(code);
    if (!mounted) return;
    setState(() {
      _checkingOfflinePack = false;
      _offlinePackOk = prepRes.ok;
      _offlinePackMessage = prepRes.message;
    });
  }

  void _showLicensesSheet() {
    const licenses = [
      (name: 'Comic Text And Bubble Detector', license: 'Apache-2.0'),
      (name: 'Comic Text Detector', license: 'GPL-3.0'),
      (name: 'AOT Inpainting', license: 'MIT'),
      (name: 'MI-GAN', license: 'MIT'),
      (name: 'ONNX Runtime', license: 'MIT'),
      (name: 'EasyList', license: 'CC BY-SA 3.0'),
    ];
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF141824),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Giấy phép',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 19,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(CupertinoIcons.xmark_circle_fill,
                        color: Colors.white38, size: 24),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              for (int i = 0; i < licenses.length; i++) ...[
                if (i > 0) const Divider(color: Colors.white10, height: 1),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          licenses[i].name,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Text(
                        licenses[i].license,
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 8),
              const Text(
                'OCR chữ trên ảnh sử dụng Apple Vision OCR và dịch offline (khi chọn) dùng Apple Translation tích hợp sẵn iOS 18+.',
                style: TextStyle(color: Colors.white38, fontSize: 11.5),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: const Color(0xFF0D0F16),
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: [
                const Text(
                  'Cài đặt',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 16),

                // 1. API Key
                const _SectionLabel('Gemini API Key'),
                const SizedBox(height: 8),
                _CardBox(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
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
                                hintText: 'Nhập Gemini API Key (AIzaSy...)',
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
                                    size: 17,
                                    color: Colors.white54,
                                  ),
                                  onPressed: () => setState(
                                    () => _obscureApiKey = !_obscureApiKey,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF4F46E5),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 13,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: _verifyingKey ? null : _testGeminiKey,
                            child: _verifyingKey
                                ? const CupertinoActivityIndicator(
                                    color: Colors.white,
                                    radius: 8,
                                  )
                                : const Text(
                                    'Kiểm tra',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                          ),
                        ],
                      ),
                      if (!settings.selectedModel.requiresApiKey) ...[
                        const SizedBox(height: 8),
                        const Text(
                          'Đang chọn Apple Translation (Offline) — không bắt buộc nhập API Key.',
                          style: TextStyle(
                            fontSize: 12,
                            color: Color(0xFF86EFAC),
                          ),
                        ),
                      ],
                      if (_verifyMessage != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          _verifyMessage!,
                          style: TextStyle(
                            fontSize: 12,
                            color: _verifyOk == true
                                ? const Color(0xFF86EFAC)
                                : const Color(0xFFFCA5A5),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 18),

                // 2. Model dịch
                const _SectionLabel('Chọn Model dịch'),
                const SizedBox(height: 8),
                _SelectionCard<TranslationModel>(
                  items: TranslationModel.values,
                  selected: settings.selectedModel,
                  titleOf: (m) => m.name,
                  badgeOf: (m) => m.badge,
                  enabledOf: (m) => m.isImplemented,
                  onSelect: (m) {
                    settings.setTranslationModel(m);
                    widget.onConfigSynced?.call();
                  },
                ),
                if (settings.selectedModel ==
                    TranslationModel.appleTranslationOffline) ...[
                  const SizedBox(height: 10),
                  _CardBox(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Ngôn ngữ nguồn (Apple Translation)',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 7,
                          runSpacing: 7,
                          children: [
                            for (final lang in _offlineLanguages)
                              ChoiceChip(
                                label: Text(
                                  lang.label,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: settings.offlineSourceLanguage ==
                                            lang.value
                                        ? Colors.white
                                        : Colors.white70,
                                  ),
                                ),
                                selected: settings.offlineSourceLanguage ==
                                    lang.value,
                                selectedColor: const Color(0xFF4F46E5),
                                backgroundColor: const Color(0xFF1E2333),
                                side: const BorderSide(color: Colors.white10),
                                onSelected: (_) {
                                  settings.setOfflineSourceLanguage(lang.value);
                                  widget.onConfigSynced?.call();
                                },
                              ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: const Color(0xFFA5B4FC),
                              side: const BorderSide(color: Colors.white12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              padding: const EdgeInsets.symmetric(vertical: 11),
                            ),
                            onPressed:
                                _checkingOfflinePack ? null : _prepareOfflinePack,
                            icon: _checkingOfflinePack
                                ? const CupertinoActivityIndicator(radius: 8)
                                : const Icon(
                                    CupertinoIcons.cloud_download,
                                    size: 16,
                                  ),
                            label: Text(
                              _checkingOfflinePack
                                  ? 'Đang kiểm tra gói...'
                                  : 'Kiểm tra / Tải gói dịch offline',
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                        if (_offlinePackMessage != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            _offlinePackMessage!,
                            style: TextStyle(
                              fontSize: 12,
                              color: _offlinePackOk == true
                                  ? const Color(0xFF86EFAC)
                                  : const Color(0xFFFCA5A5),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 18),

                // 3. Tách khung & mask hỗ trợ (OCR luôn dùng Apple Vision)
                const _SectionLabel('Tách khung & nét chữ (OCR: Apple Vision)'),
                const SizedBox(height: 8),
                _SelectionCard<DetectorStrategy>(
                  items: DetectorStrategy.values,
                  selected: settings.detectorStrategy,
                  titleOf: (d) => d.title,
                  badgeOf: (d) => d.badge,
                  enabledOf: (d) => d.isImplemented,
                  onSelect: (d) {
                    settings.setDetectorStrategy(d);
                    widget.onConfigSynced?.call();
                  },
                ),
                const SizedBox(height: 18),

                // 4. Model xoá nền
                const _SectionLabel('Chọn Model xoá nền'),
                const SizedBox(height: 8),
                _SelectionCard<InpaintStrategy>(
                  items: InpaintStrategy.values,
                  selected: settings.inpaintStrategy,
                  titleOf: (inp) => inp.title,
                  badgeOf: (inp) => inp.badge,
                  enabledOf: (inp) => inp.isImplemented,
                  onSelect: (inp) {
                    settings.setInpaintStrategy(inp);
                    widget.onConfigSynced?.call();
                  },
                ),
                const SizedBox(height: 18),

                // 4. Font chữ & Cỡ chữ
                const _SectionLabel('Font chữ'),
                const SizedBox(height: 8),
                _CardBox(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        controller: _fontNameController,
                        onChanged: (val) {
                          settings.setTranslatedFontName(val);
                          widget.onConfigSynced?.call();
                        },
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                        ),
                        decoration: InputDecoration(
                          hintText: 'Nhập tên font (trống = mặc định hệ thống)',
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
                          suffixIcon: _fontNameController.text.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(
                                    CupertinoIcons.xmark_circle_fill,
                                    size: 16,
                                    color: Colors.white38,
                                  ),
                                  onPressed: () => _selectFontPreset('system'),
                                )
                              : null,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 7,
                        runSpacing: 7,
                        children: [
                          for (final preset in _fontPresets)
                            ChoiceChip(
                              label: Text(
                                preset.label,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: settings.translatedFontName ==
                                          preset.value
                                      ? Colors.white
                                      : Colors.white70,
                                ),
                              ),
                              selected:
                                  settings.translatedFontName == preset.value,
                              selectedColor: const Color(0xFF4F46E5),
                              backgroundColor: const Color(0xFF1E2333),
                              side: const BorderSide(color: Colors.white10),
                              onSelected: (_) => _selectFontPreset(preset.value),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            settings.autoFontSizeBySource
                                ? 'Tỷ lệ cỡ theo ảnh gốc'
                                : 'Cỡ chữ',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            settings.autoFontSizeBySource
                                ? '${(settings.translatedFontSize / 14.0 * 100).round()}% · ${settings.translatedFontSize.toStringAsFixed(0)} pt'
                                : '${settings.translatedFontSize.toStringAsFixed(0)} pt',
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
                        max: 20,
                        divisions: 9,
                        activeColor: const Color(0xFF6366F1),
                        onChanged: (v) {
                          settings.setTranslatedFontSize(v);
                          widget.onConfigSynced?.call();
                        },
                      ),
                      const Divider(color: Colors.white10, height: 14),
                      Row(
                        children: [
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Tự cân cỡ theo chữ gốc',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                SizedBox(height: 2),
                                Text(
                                  'Đo độ dày từng dòng gốc để giữ tỷ lệ chữ to/nhỏ như ảnh',
                                  style: TextStyle(
                                    color: Colors.white54,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          CupertinoSwitch(
                            value: settings.autoFontSizeBySource,
                            activeTrackColor: const Color(0xFF6366F1),
                            onChanged: (v) {
                              settings.setAutoFontSizeBySource(v);
                              widget.onConfigSynced?.call();
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Viết HOA thoại truyện tranh',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                SizedBox(height: 2),
                                Text(
                                  'Hiển thị chữ in hoa đều nét theo chuẩn comic/webtoon',
                                  style: TextStyle(
                                    color: Colors.white54,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          CupertinoSwitch(
                            value: settings.comicUppercaseDialogue,
                            activeTrackColor: const Color(0xFF6366F1),
                            onChanged: (v) {
                              settings.setComicUppercaseDialogue(v);
                              widget.onConfigSynced?.call();
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),

                // 5. Giấy phép mã nguồn mở
                _CardBox(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: _showLicensesSheet,
                    child: const Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 14,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            CupertinoIcons.doc_text,
                            color: Color(0xFFA5B4FC),
                            size: 18,
                          ),
                          SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Giấy phép mã nguồn mở',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Icon(
                            CupertinoIcons.chevron_right,
                            color: Colors.white38,
                            size: 16,
                          ),
                        ],
                      ),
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

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Text(
      title,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 14.5,
        fontWeight: FontWeight.w700,
      ),
    );
  }
}

class _CardBox extends StatelessWidget {
  const _CardBox({required this.child, this.padding});

  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: const Color(0xFF161A26),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white10),
      ),
      child: child,
    );
  }
}

class _SelectionCard<T> extends StatelessWidget {
  const _SelectionCard({
    required this.items,
    required this.selected,
    required this.titleOf,
    required this.badgeOf,
    required this.enabledOf,
    required this.onSelect,
  });

  final List<T> items;
  final T selected;
  final String Function(T) titleOf;
  final String Function(T) badgeOf;
  final bool Function(T) enabledOf;
  final ValueChanged<T> onSelect;

  @override
  Widget build(BuildContext context) {
    return _CardBox(
      child: Column(
        children: [
          for (int i = 0; i < items.length; i++) ...[
            if (i > 0) const Divider(color: Colors.white10, height: 1),
            _OptionRow(
              title: titleOf(items[i]),
              badge: badgeOf(items[i]),
              selected: selected == items[i],
              enabled: enabledOf(items[i]),
              onTap: () => onSelect(items[i]),
            ),
          ],
        ],
      ),
    );
  }
}

class _OptionRow extends StatelessWidget {
  const _OptionRow({
    required this.title,
    required this.badge,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String title;
  final String badge;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: enabled ? onTap : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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
              size: 19,
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  color: enabled ? Colors.white : Colors.white54,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: selected
                    ? const Color(0xFF6366F1).withValues(alpha: 0.25)
                    : Colors.white10,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                badge,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: selected
                      ? const Color(0xFFC7D2FE)
                      : enabled
                          ? Colors.white70
                          : Colors.white38,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
