import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../models/app_state.dart';

class LibraryScreen extends StatelessWidget {
  const LibraryScreen({
    super.key,
    required this.settings,
    required this.onOpenSite,
  });

  final AppSettingsState settings;
  final ValueChanged<MockSitePreset> onOpenSite;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: const Color(0xFF0D0F16),
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              children: [
                const Text(
                  'Lịch sử & Dấu trang',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Chạm để mở nhanh trang web trong trình duyệt WKWebView',
                  style: TextStyle(
                    color: Colors.white54,
                    fontSize: 13,
                  ),
                ),
                if (settings.recentHistory.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  const Text(
                    'Truy cập gần đây',
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  for (final site in settings.recentHistory)
                    _SiteCardTile(site: site, onTap: () => onOpenSite(site)),
                ],
                const SizedBox(height: 18),
                const Text(
                  'Trang gợi ý',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                for (final site in kSampleSites)
                  _SiteCardTile(site: site, onTap: () => onOpenSite(site)),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SiteCardTile extends StatelessWidget {
  const _SiteCardTile({required this.site, required this.onTap});

  final MockSitePreset site;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: const Color(0xFF161A26),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Colors.white10),
        ),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 6,
          ),
          leading: Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: site.accentColor.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Center(
              child: Text(
                site.name.substring(0, 1).toUpperCase(),
                style: TextStyle(
                  color: site.accentColor,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
          title: Text(
            site.chapterTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              site.url,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white54,
                fontSize: 11.5,
              ),
            ),
          ),
          trailing: const Icon(
            CupertinoIcons.chevron_forward,
            size: 16,
            color: Colors.white38,
          ),
          onTap: onTap,
        ),
      ),
    );
  }
}
