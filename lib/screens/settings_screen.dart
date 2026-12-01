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

  static const List<({String label, String value})> _fontPresets = [
    (label: 'Mặc định', value: 'system'),
    (label: 'Chữ tròn', value: 'rounded'),
    (label: 'Avenir Next', value: 'AvenirNext-Bold'),
    (label: 'Viết tay', value: 'ChalkboardSE-Bold'),
    (label: 'Helvetica', value: 'HelveticaNeue-Bold'),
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
                _CardBox(
                  child: Column(
                    children: [
                      for (int i = 0; i < TranslationModel.values.length; i++) ...[
                        if (i > 0)
                          const Divider(color: Colors.white10, height: 1),
                        _OptionRow(
                          title: TranslationModel.values[i].name,
                          badge: TranslationModel.values[i].badge,
                          selected:
                              settings.selectedModel == TranslationModel.values[i],
                          enabled: TranslationModel.values[i].isImplemented,
                          onTap: () {
                            settings.setTranslationModel(
                              TranslationModel.values[i],
                            );
                            widget.onConfigSynced?.call();
                          },
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 18),

                // 3. Model xoá nền
                const _SectionLabel('Chọn Model xoá nền'),
                const SizedBox(height: 8),
                _CardBox(
                  child: Column(
                    children: [
                      for (int i = 0; i < InpaintStrategy.values.length; i++) ...[
                        if (i > 0)
                          const Divider(color: Colors.white10, height: 1),
                        _OptionRow(
                          title: InpaintStrategy.values[i].title,
                          badge: InpaintStrategy.values[i].badge,
                          selected: settings.inpaintStrategy ==
                              InpaintStrategy.values[i],
                          enabled: InpaintStrategy.values[i].isImplemented,
                          onTap: () {
                            settings.setInpaintStrategy(
                              InpaintStrategy.values[i],
                            );
                            widget.onConfigSynced?.call();
                          },
                        ),
                      ],
                    ],
                  ),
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
                          const Text(
                            'Cỡ chữ',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 13,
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
                        max: 20,
                        divisions: 9,
                        activeColor: const Color(0xFF6366F1),
                        onChanged: (v) {
                          settings.setTranslatedFontSize(v);
                          widget.onConfigSynced?.call();
                        },
                      ),
                    ],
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
