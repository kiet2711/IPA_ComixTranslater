import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../models/app_state.dart';
import 'browser_screen.dart';
import 'library_screen.dart';
import 'settings_screen.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  final AppSettingsState _settings = AppSettingsState();
  final ValueNotifier<MockSitePreset?> _siteRequestNotifier =
      ValueNotifier<MockSitePreset?>(null);
  final ValueNotifier<int> _syncTriggerNotifier = ValueNotifier<int>(0);
  int _currentTab = 0;
  bool _isImmersiveReading = false;

  @override
  void initState() {
    super.initState();
    _settings.loadFromNative();
  }

  @override
  void dispose() {
    _settings.dispose();
    _siteRequestNotifier.dispose();
    _syncTriggerNotifier.dispose();
    super.dispose();
  }

  void _openSiteInBrowser(MockSitePreset site) {
    setState(() {
      _currentTab = 0;
      _isImmersiveReading = false;
    });
    _siteRequestNotifier.value = site;
  }

  void _notifyWebViewConfigChanged() {
    _syncTriggerNotifier.value++;
  }

  @override
  Widget build(BuildContext context) {
    final hideBottomBar = _isImmersiveReading && _currentTab == 0;

    return Scaffold(
      backgroundColor: const Color(0xFF0D0F16),
      body: IndexedStack(
        index: _currentTab,
        children: [
          BrowserScreen(
            settings: _settings,
            onOpenSettings: () => setState(() {
              _isImmersiveReading = false;
              _currentTab = 2;
            }),
            siteRequestNotifier: _siteRequestNotifier,
            syncTriggerNotifier: _syncTriggerNotifier,
            isImmersive: _isImmersiveReading,
            onImmersiveChanged: (val) {
              if (_isImmersiveReading != val) {
                setState(() => _isImmersiveReading = val);
              }
            },
          ),
          LibraryScreen(
            settings: _settings,
            onOpenSite: _openSiteInBrowser,
          ),
          SettingsScreen(
            settings: _settings,
            onConfigSynced: _notifyWebViewConfigChanged,
          ),
        ],
      ),
      bottomNavigationBar: AnimatedSize(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        child: hideBottomBar
            ? const SizedBox(width: double.infinity, height: 0)
            : Container(
                decoration: const BoxDecoration(
                  color: Color(0xFF121520),
                  border: Border(top: BorderSide(color: Colors.white10)),
                ),
                child: SafeArea(
                  top: false,
                  child: SizedBox(
                    height: 54,
                    child: Row(
                      children: [
                        _BottomTabItem(
                          icon: CupertinoIcons.compass,
                          activeIcon: CupertinoIcons.compass_fill,
                          label: 'Trình duyệt',
                          selected: _currentTab == 0,
                          onTap: () => setState(() => _currentTab = 0),
                        ),
                        _BottomTabItem(
                          icon: CupertinoIcons.bookmark,
                          activeIcon: CupertinoIcons.bookmark_fill,
                          label: 'Dấu trang',
                          selected: _currentTab == 1,
                          onTap: () => setState(() {
                            _isImmersiveReading = false;
                            _currentTab = 1;
                          }),
                        ),
                        _BottomTabItem(
                          icon: CupertinoIcons.slider_horizontal_3,
                          activeIcon: CupertinoIcons.slider_horizontal_3,
                          label: 'Cài đặt',
                          selected: _currentTab == 2,
                          onTap: () => setState(() {
                            _isImmersiveReading = false;
                            _currentTab = 2;
                          }),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}

class _BottomTabItem extends StatelessWidget {
  const _BottomTabItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? const Color(0xFF818CF8) : Colors.white54;
    return Expanded(
      child: InkWell(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(selected ? activeIcon : icon, size: 20, color: color),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
