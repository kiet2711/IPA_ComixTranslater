import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../models/app_state.dart';

class AdBlockControlSheet extends StatefulWidget {
  const AdBlockControlSheet({
    super.key,
    required this.settings,
    required this.currentDomain,
    this.onConfigChanged,
  });

  final AppSettingsState settings;
  final String currentDomain;
  final VoidCallback? onConfigChanged;

  @override
  State<AdBlockControlSheet> createState() => _AdBlockControlSheetState();
}

class _AdBlockControlSheetState extends State<AdBlockControlSheet> {
  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        return Container(
          decoration: const BoxDecoration(
            color: Color(0xFF151822),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: settings.adBlockEnabled
                            ? const Color(0xFF1E8E5A).withValues(alpha: 0.2)
                            : Colors.white10,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(
                        settings.adBlockEnabled
                            ? CupertinoIcons.shield_lefthalf_fill
                            : CupertinoIcons.shield_slash,
                        color: settings.adBlockEnabled
                            ? const Color(0xFF4ADE80)
                            : Colors.white54,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Chặn quảng cáo WebKit',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            settings.adBlockEnabled
                                ? 'Đang bảo vệ ${widget.currentDomain} • Đã chặn ${settings.liveBlockedCount} pop-up/QC'
                                : 'Đang tắt trên trình duyệt',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: settings.adBlockEnabled
                                  ? const Color(0xFF86EFAC)
                                  : Colors.white54,
                            ),
                          ),
                        ],
                      ),
                    ),
                    CupertinoSwitch(
                      value: settings.adBlockEnabled,
                      activeTrackColor: const Color(0xFF22C55E),
                      onChanged: (v) {
                        settings.setAdBlockEnabled(v);
                        widget.onConfigChanged?.call();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1D2230),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.white10),
                  ),
                  child: const Row(
                    children: [
                      Icon(
                        CupertinoIcons.info_circle,
                        size: 16,
                        color: Color(0xFF7DD3FC),
                      ),
                      SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Biên dịch trực tiếp bằng WKContentRuleListStore của Apple (Safari Content Blocker) + CSS/Popunder Shield trong WKWebView.',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.white70,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  'Bộ lọc đang hoạt động',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Colors.white60,
                  ),
                ),
                const SizedBox(height: 8),
                for (final item in settings.adBlockLists)
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1B1F2C),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      item.title,
                                      style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.white10,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      item.ruleCount,
                                      style: const TextStyle(
                                        fontSize: 10.5,
                                        color: Colors.white70,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 3),
                              Text(
                                item.subtitle,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: Colors.white54,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        CupertinoSwitch(
                          value: settings.adBlockEnabled && item.enabled,
                          onChanged: settings.adBlockEnabled
                              ? (v) {
                                  settings.toggleAdBlockList(item.id, v);
                                  widget.onConfigChanged?.call();
                                }
                              : null,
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
