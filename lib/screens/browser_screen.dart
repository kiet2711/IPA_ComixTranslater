import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import '../models/app_state.dart';
import '../services/native_bridge.dart';
import '../widgets/adblock_sheet.dart';
import '../widgets/extracted_images_sheet.dart';

class BrowserScreen extends StatefulWidget {
  const BrowserScreen({
    super.key,
    required this.settings,
    required this.onOpenSettings,
    this.siteRequestNotifier,
    this.syncTriggerNotifier,
    this.isImmersive = false,
    this.onImmersiveChanged,
  });

  final AppSettingsState settings;
  final VoidCallback onOpenSettings;
  final ValueNotifier<MockSitePreset?>? siteRequestNotifier;
  final ValueNotifier<int>? syncTriggerNotifier;
  final bool isImmersive;
  final ValueChanged<bool>? onImmersiveChanged;

  @override
  State<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen> {
  final TextEditingController _urlController = TextEditingController();
  final FocusNode _urlFocusNode = FocusNode();
  final GlobalKey _cleanReaderBoundaryKey = GlobalKey();

  NativeBrowserController? _browserController;
  bool _hasOpenedPage = false;
  bool _isOnStartPage = true;
  BrowserViewMode _viewMode = BrowserViewMode.webPage;

  String _currentUrl = '';
  double _loadProgress = 0.0;
  bool _canGoBack = false;
  bool _canGoForward = false;

  List<ExtractedWebImage> _extractedImages = [];
  final Set<String> _fetchingImageIds = {};

  bool _isTranslatingViewport = false;
  ScanPreviewPayload? _scanPreview;
  ViewportTranslateResult? _activeOverlay;
  bool _holdingOriginal = false;
  double _cleanScrollAccum = 0.0;

  @override
  void initState() {
    super.initState();
    widget.siteRequestNotifier?.addListener(_handleExternalSiteRequest);
    widget.syncTriggerNotifier?.addListener(_pushConfigToWebView);
  }

  void _handleExternalSiteRequest() {
    final site = widget.siteRequestNotifier?.value;
    if (site != null) {
      _navigateToUrl(site.url);
      widget.siteRequestNotifier?.value = null;
    }
  }

  void _pushConfigToWebView() {
    _browserController?.updateConfig(widget.settings.toNativeConfigMap());
  }

  @override
  void dispose() {
    widget.siteRequestNotifier?.removeListener(_handleExternalSiteRequest);
    widget.syncTriggerNotifier?.removeListener(_pushConfigToWebView);
    _browserController?.dispose();
    _urlController.dispose();
    _urlFocusNode.dispose();
    super.dispose();
  }

  String get _currentDomain {
    final uri = Uri.tryParse(
      _currentUrl.isNotEmpty ? _currentUrl : _urlController.text.trim(),
    );
    if (uri != null && uri.host.isNotEmpty) return uri.host;
    return 'Trình duyệt';
  }

  void _setImmersive(bool value) {
    widget.onImmersiveChanged?.call(value);
  }

  void _clearOverlay() {
    if (_activeOverlay != null || _holdingOriginal) {
      setState(() {
        _activeOverlay = null;
        _holdingOriginal = false;
      });
    }
  }

  void _onPlatformViewCreated(int viewId) {
    _browserController?.dispose();
    final ctrl = NativeBrowserController(viewId);

    ctrl.onProgress = (progress, canBack, canFwd) {
      if (!mounted) return;
      setState(() {
        _loadProgress = progress;
        _canGoBack = canBack;
        _canGoForward = canFwd;
      });
    };

    ctrl.onUrlChanged = (url, canBack, canFwd) {
      if (!mounted) return;
      setState(() {
        _currentUrl = url;
        if (!_urlFocusNode.hasFocus && url.isNotEmpty) {
          _urlController.text = url;
        }
        _canGoBack = canBack;
        _canGoForward = canFwd;
        _activeOverlay = null;
        _scanPreview = null;
      });
    };

    ctrl.onTitleChanged = (title) {
      if (_currentUrl.isNotEmpty) {
        widget.settings.recordVisitedPage(_currentUrl, title);
      }
    };

    ctrl.onBlockedCountChanged = (count) {
      widget.settings.setLiveBlockedCount(count);
    };

    ctrl.onImmersiveChanged = (immersive) {
      if (!mounted || _isOnStartPage || !_hasOpenedPage) return;
      if (_urlFocusNode.hasFocus || _activeOverlay != null) return;
      _setImmersive(immersive);
    };

    ctrl.onScanPreviewBoxes = (preview) {
      if (!mounted || !_isTranslatingViewport) return;
      setState(() {
        _scanPreview = preview;
      });
    };

    ctrl.onExtractedImages = (images, pageUrl, title) {
      if (!mounted) return;
      final oldByUrl = <String, Uint8List?>{
        for (final old in _extractedImages) old.url: old.originalBytes,
      };
      for (final img in images) {
        img.originalBytes = oldByUrl[img.url];
      }
      setState(() {
        _extractedImages = images;
      });
      if (_viewMode == BrowserViewMode.extractedCenterOnly) {
        _prefetchMissingReaderImages();
      }
    };

    _browserController = ctrl;
    ctrl.updateConfig(widget.settings.toNativeConfigMap());
  }

  void _navigateToUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) {
      _setImmersive(false);
      setState(() {
        _isOnStartPage = true;
        _activeOverlay = null;
      });
      return;
    }

    final normalized =
        (trimmed.startsWith('http://') || trimmed.startsWith('https://'))
            ? trimmed
            : trimmed.contains('.')
                ? 'https://$trimmed'
                : 'https://www.google.com/search?q=${Uri.encodeComponent(trimmed)}';

    HapticFeedback.selectionClick();
    _setImmersive(false);
    setState(() {
      _currentUrl = normalized;
      _urlController.text = normalized;
      _hasOpenedPage = true;
      _isOnStartPage = false;
      _extractedImages = [];
      _activeOverlay = null;
      _holdingOriginal = false;
    });
    _urlFocusNode.unfocus();
    _browserController?.loadUrl(normalized);
  }

  Future<void> _prefetchMissingReaderImages() async {
    final ctrl = _browserController;
    if (ctrl == null) return;
    for (final img in _extractedImages) {
      if (img.originalBytes != null || _fetchingImageIds.contains(img.id)) {
        continue;
      }
      _fetchingImageIds.add(img.id);
      final bytes = await ctrl.fetchImageBytes(img.url, referer: _currentUrl);
      _fetchingImageIds.remove(img.id);
      if (!mounted) return;
      if (bytes != null) {
        setState(() {
          img.originalBytes = bytes;
        });
      }
    }
  }

  Future<void> _translateCurrentViewport() async {
    if (_isTranslatingViewport) return;

    if (widget.settings.selectedModel.requiresApiKey &&
        widget.settings.geminiApiKey.trim().isEmpty) {
      _showTranslateErrorSnackBar(
        'Chưa có Gemini API Key. Hãy nhập key trong tab Cài đặt.',
      );
      return;
    }

    HapticFeedback.mediumImpact();
    setState(() {
      _isTranslatingViewport = true;
      _scanPreview = null;
      _holdingOriginal = false;
    });

    try {
      ViewportTranslateResult result;
      if (_viewMode == BrowserViewMode.webPage) {
        final ctrl = _browserController;
        if (ctrl == null) {
          throw PlatformException(
            code: 'NO_WEBVIEW',
            message: 'Trình duyệt chưa sẵn sàng.',
          );
        }
        result = await ctrl.captureAndTranslateViewport();
      } else {
        result = await _captureCleanReaderAndTranslate();
      }

      if (!mounted) return;
      HapticFeedback.lightImpact();
      setState(() {
        _isTranslatingViewport = false;
        _scanPreview = null;
        _activeOverlay = result;
      });
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() {
        _isTranslatingViewport = false;
        _scanPreview = null;
      });
      _showTranslateErrorSnackBar(e.message ?? 'Không dịch được đoạn này.');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isTranslatingViewport = false;
        _scanPreview = null;
      });
      _showTranslateErrorSnackBar(e.toString());
    }
  }

  Future<ViewportTranslateResult> _captureCleanReaderAndTranslate() async {
    final boundary = _cleanReaderBoundaryKey.currentContext?.findRenderObject()
        as RenderRepaintBoundary?;
    if (boundary == null) {
      throw PlatformException(
        code: 'NO_READER',
        message: 'Không chụp được vùng đọc sạch.',
      );
    }

    final size = boundary.size;
    final dpr = MediaQuery.of(context).devicePixelRatio;
    final image = await boundary.toImage(pixelRatio: dpr);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    if (byteData == null) {
      throw PlatformException(
        code: 'CAPTURE_FAIL',
        message: 'Không tạo được ảnh chụp vùng đọc.',
      );
    }

    final pngBytes = byteData.buffer.asUint8List();
    final res = await NativeGlobalBridge.translateSnapshotBytes(pngBytes);
    return ViewportTranslateResult(
      bytes: res.bytes,
      x: 0,
      y: 0,
      width: size.width,
      height: size.height,
      bubbleCount: res.bubbleCount,
      croppedToComic: true,
      pairs: res.pairs,
    );
  }

  void _showTranslateErrorSnackBar(String message) {
    if (!mounted) return;
    final needsKey = message.contains('API Key') || message.contains('Chưa có');
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: const Color(0xFF1F2437),
        behavior: SnackBarBehavior.floating,
        content: Text(
          message,
          style: const TextStyle(color: Colors.white, fontSize: 13),
        ),
        action: needsKey
            ? SnackBarAction(
                label: 'Nhập Key',
                textColor: const Color(0xFFA5B4FC),
                onPressed: widget.onOpenSettings,
              )
            : null,
      ),
    );
  }

  void _openTranslatedPairsSheet(List<TranslatedBubbleTextPair> pairs) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => Container(
        decoration: const BoxDecoration(
          color: Color(0xFF151822),
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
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
              const SizedBox(height: 14),
              const Text(
                'Chi tiết OCR & Bản dịch Gemini',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              if (pairs.isEmpty)
                const Text(
                  'Không có dữ liệu chữ.',
                  style: TextStyle(color: Colors.white54),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 300),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: pairs.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, i) {
                      final p = pairs[i];
                      return Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1D2231),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'OCR: ${p.orig}',
                              style: const TextStyle(
                                color: Colors.white60,
                                fontSize: 12,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              p.vi,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _openAdBlockSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => AdBlockControlSheet(
        settings: widget.settings,
        currentDomain: _currentDomain,
        onConfigChanged: _pushConfigToWebView,
      ),
    );
  }

  void _openExtractedImagesSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => ExtractedImagesSheet(
        images: _extractedImages,
        onOpenCleanReader: () {
          setState(() {
            _viewMode = BrowserViewMode.extractedCenterOnly;
            _activeOverlay = null;
          });
          _prefetchMissingReaderImages();
        },
        onRescan: () => _browserController?.rescanImages(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.settings,
      builder: (context, _) {
        final showWebArea = _hasOpenedPage && !_isOnStartPage;
        final hideTopBars = showWebArea && widget.isImmersive;

        return Scaffold(
          backgroundColor: const Color(0xFF0D0F16),
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                AnimatedSize(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: hideTopBars
                      ? const SizedBox(width: double.infinity, height: 0)
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildAddressBar(showWebArea: showWebArea),
                            if (showWebArea &&
                                _loadProgress > 0 &&
                                _loadProgress < 1.0)
                              LinearProgressIndicator(
                                value: _loadProgress,
                                minHeight: 2,
                                backgroundColor: Colors.transparent,
                                valueColor: const AlwaysStoppedAnimation(
                                  Color(0xFF6366F1),
                                ),
                              ),
                            if (showWebArea) _buildCompactToolbarStrip(),
                          ],
                        ),
                ),
                Expanded(
                  child: Stack(
                    children: [
                      if (_hasOpenedPage)
                        Offstage(
                          offstage: _isOnStartPage ||
                              _viewMode != BrowserViewMode.webPage,
                          child: _buildNativeWebView(),
                        ),
                      if (_isOnStartPage || !_hasOpenedPage)
                        _buildStartPage()
                      else if (_viewMode == BrowserViewMode.extractedCenterOnly)
                        _buildCleanReaderView(),
                      if (showWebArea &&
                          _isTranslatingViewport &&
                          _scanPreview != null)
                        _TextboxScanOverlay(preview: _scanPreview!),
                      if (showWebArea && _activeOverlay != null)
                        _buildTranslatedSnapshotOverlay(_activeOverlay!),
                      if (showWebArea && widget.isImmersive)
                        _buildUnhideBarsPill(),
                      if (showWebArea) _buildFloatingTranslateControl(),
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

  Widget _buildUnhideBarsPill() {
    final bottomOffset = MediaQuery.of(context).padding.bottom + 14;
    return Positioned(
      left: 14,
      bottom: bottomOffset,
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: () => _setImmersive(false),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFF131722).withValues(alpha: 0.78),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: Colors.white24),
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                CupertinoIcons.chevron_down,
                color: Colors.white70,
                size: 14,
              ),
              SizedBox(width: 5),
              Text(
                'Hiện thanh',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTranslatedSnapshotOverlay(ViewportTranslateResult overlay) {
    return Positioned(
      left: overlay.x,
      top: overlay.y,
      width: overlay.width,
      height: overlay.height,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: 0.0, end: 1.0),
        duration: const Duration(milliseconds: 190),
        curve: Curves.easeOutCubic,
        builder: (_, reveal, child) => Opacity(opacity: reveal, child: child),
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 140),
          opacity: _holdingOriginal ? 0.0 : 1.0,
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.14),
                width: 1.0,
              ),
            ),
            child: Stack(
            fit: StackFit.expand,
            children: [
              Image.memory(
                overlay.bytes,
                fit: BoxFit.fill,
                gaplessPlayback: true,
              ),
              Positioned(
                top: 8,
                left: 8,
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => _openTranslatedPairsSheet(overlay.pairs),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.76),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          CupertinoIcons.sparkles,
                          size: 13,
                          color: Color(0xFFA5B4FC),
                        ),
                        const SizedBox(width: 5),
                        Text(
                          'Đã dịch ${overlay.bubbleCount} khung • Xem chữ',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          ),
        ),
      ),
    );
  }

  Widget _buildFloatingTranslateControl() {
    final bottomPadding =
        widget.isImmersive ? MediaQuery.of(context).padding.bottom + 14 : 14.0;

    if (_activeOverlay != null) {
      return Positioned(
        left: 14,
        right: 14,
        bottom: bottomPadding,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            GestureDetector(
              onTapDown: (_) => setState(() => _holdingOriginal = true),
              onTapUp: (_) => setState(() => _holdingOriginal = false),
              onTapCancel: () => setState(() => _holdingOriginal = false),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 11,
                ),
                decoration: BoxDecoration(
                  color: _holdingOriginal
                      ? const Color(0xFF334155)
                      : const Color(0xFF171B28).withValues(alpha: 0.94),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: Colors.white24),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.4),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _holdingOriginal
                          ? CupertinoIcons.eye_fill
                          : CupertinoIcons.eye,
                      color: Colors.white,
                      size: 16,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _holdingOriginal ? 'Đang xem gốc' : 'Giữ xem gốc',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            InkWell(
              borderRadius: BorderRadius.circular(24),
              onTap: _clearOverlay,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 11,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF4F46E5),
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFF4F46E5).withValues(alpha: 0.45),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(CupertinoIcons.xmark, color: Colors.white, size: 15),
                    SizedBox(width: 6),
                    Text(
                      'Đóng • Lướt tiếp',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            InkWell(
              borderRadius: BorderRadius.circular(22),
              onTap: _isTranslatingViewport ? null : _translateCurrentViewport,
              child: Container(
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: const Color(0xFF171B28).withValues(alpha: 0.94),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white24),
                ),
                child: _isTranslatingViewport
                    ? const CupertinoActivityIndicator(
                        color: Colors.white,
                        radius: 8,
                      )
                    : const Icon(
                        CupertinoIcons.arrow_clockwise,
                        color: Colors.white,
                        size: 16,
                      ),
              ),
            ),
          ],
        ),
      );
    }

    return Positioned(
      right: 14,
      bottom: bottomPadding,
      child: InkWell(
        borderRadius: BorderRadius.circular(26),
        onTap: _isTranslatingViewport ? null : _translateCurrentViewport,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF6366F1), Color(0xFF4F46E5)],
            ),
            borderRadius: BorderRadius.circular(26),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF6366F1).withValues(alpha: 0.42),
                blurRadius: 14,
                offset: const Offset(0, 5),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_isTranslatingViewport) ...[
                const CupertinoActivityIndicator(
                  color: Colors.white,
                  radius: 8,
                ),
                const SizedBox(width: 8),
              ] else ...[
                const Icon(
                  CupertinoIcons.sparkles,
                  color: Colors.white,
                  size: 17,
                ),
                const SizedBox(width: 6),
              ],
              Text(
                _isTranslatingViewport
                    ? 'Đang chụp & dịch...'
                    : 'Dịch đoạn này',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNativeWebView() {
    final isTestEnv = Platform.environment['FLUTTER_TEST'] == 'true';
    if (isTestEnv || kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) {
      return Container(
        color: const Color(0xFF10131C),
        child: Center(
          child: Text(
            'WKWebView (${_currentUrl.isEmpty ? "Ready" : _currentUrl})',
            style: const TextStyle(color: Colors.white54),
          ),
        ),
      );
    }

    return UiKitView(
      viewType: 'com.truyentranslator/webview',
      creationParams: {'initialUrl': _currentUrl},
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: _onPlatformViewCreated,
    );
  }

  Widget _buildAddressBar({required bool showWebArea}) {
    final settings = widget.settings;
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      decoration: const BoxDecoration(
        color: Color(0xFF121520),
        border: Border(bottom: BorderSide(color: Colors.white10)),
      ),
      child: Row(
        children: [
          _IconChipButton(
            icon: CupertinoIcons.square_grid_2x2,
            tooltip: 'Trang chủ / Nguồn nhanh',
            onTap: () {
              _setImmersive(false);
              setState(() {
                _isOnStartPage = !_isOnStartPage;
                _activeOverlay = null;
              });
            },
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Container(
              height: 36,
              decoration: BoxDecoration(
                color: const Color(0xFF1C2030),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _urlFocusNode.hasFocus
                      ? const Color(0xFF6366F1)
                      : Colors.white12,
                ),
              ),
              child: Row(
                children: [
                  InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: _openAdBlockSheet,
                    child: Container(
                      margin: const EdgeInsets.only(left: 4),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: settings.adBlockEnabled
                            ? const Color(0xFF16A34A).withValues(alpha: 0.2)
                            : Colors.white10,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            settings.adBlockEnabled
                                ? CupertinoIcons.shield_lefthalf_fill
                                : CupertinoIcons.shield_slash,
                            size: 13,
                            color: settings.adBlockEnabled
                                ? const Color(0xFF4ADE80)
                                : Colors.white54,
                          ),
                          if (settings.adBlockEnabled &&
                              settings.liveBlockedCount > 0) ...[
                            const SizedBox(width: 3),
                            Text(
                              '${settings.liveBlockedCount}',
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF86EFAC),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: TextField(
                      controller: _urlController,
                      focusNode: _urlFocusNode,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                      ),
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.go,
                      onSubmitted: _navigateToUrl,
                      onTap: () {
                        _urlController.selection = TextSelection(
                          baseOffset: 0,
                          extentOffset: _urlController.text.length,
                        );
                      },
                      decoration: const InputDecoration(
                        hintText: 'Nhập link web truyện...',
                        hintStyle: TextStyle(
                          color: Colors.white38,
                          fontSize: 12.5,
                        ),
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(vertical: 6),
                      ),
                    ),
                  ),
                  if (_urlController.text.isNotEmpty)
                    IconButton(
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 26),
                      icon: const Icon(
                        CupertinoIcons.xmark_circle_fill,
                        size: 14,
                        color: Colors.white38,
                      ),
                      onPressed: () {
                        setState(() => _urlController.clear());
                        _urlFocusNode.requestFocus();
                      },
                    ),
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 30),
                    icon: Icon(
                      showWebArea && !_urlFocusNode.hasFocus
                          ? CupertinoIcons.arrow_clockwise
                          : CupertinoIcons.arrow_right_circle_fill,
                      size: 16,
                      color: showWebArea && !_urlFocusNode.hasFocus
                          ? Colors.white70
                          : const Color(0xFF818CF8),
                    ),
                    onPressed: () {
                      if (showWebArea && !_urlFocusNode.hasFocus) {
                        _clearOverlay();
                        _browserController?.reload();
                      } else {
                        _navigateToUrl(_urlController.text);
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          if (showWebArea) ...[
            _IconChipButton(
              icon: CupertinoIcons.fullscreen,
              tooltip: 'Toàn màn hình (ẩn thanh)',
              onTap: () => _setImmersive(true),
            ),
            const SizedBox(width: 6),
          ],
          _IconChipButton(
            icon: CupertinoIcons.slider_horizontal_3,
            tooltip: 'Cài đặt AI & OCR',
            onTap: widget.onOpenSettings,
          ),
        ],
      ),
    );
  }

  Widget _buildCompactToolbarStrip() {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 5),
      color: const Color(0xFF10131C),
      child: Row(
        children: [
          _MiniNavIconButton(
            icon: CupertinoIcons.chevron_left,
            enabled: _canGoBack,
            onTap: () {
              _clearOverlay();
              _browserController?.goBack();
            },
          ),
          _MiniNavIconButton(
            icon: CupertinoIcons.chevron_right,
            enabled: _canGoForward,
            onTap: () {
              _clearOverlay();
              _browserController?.goForward();
            },
          ),
          const SizedBox(width: 4),
          _ModePill(
            label: 'Trang web',
            icon: CupertinoIcons.globe,
            selected: _viewMode == BrowserViewMode.webPage,
            onTap: () => setState(() {
              _viewMode = BrowserViewMode.webPage;
              _activeOverlay = null;
            }),
          ),
          const SizedBox(width: 5),
          _ModePill(
            label: 'Ảnh giữa',
            icon: CupertinoIcons.crop,
            selected: _viewMode == BrowserViewMode.extractedCenterOnly,
            onTap: () {
              setState(() {
                _viewMode = BrowserViewMode.extractedCenterOnly;
                _activeOverlay = null;
              });
              _browserController?.rescanImages();
              _prefetchMissingReaderImages();
            },
          ),
          const Spacer(),
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: _openExtractedImagesSheet,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFF1D2333),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    CupertinoIcons.layers_alt,
                    size: 12,
                    color: Color(0xFF93C5FD),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '${_extractedImages.length}',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFBFDBFE),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStartPage() {
    final settings = widget.settings;
    final hasKey = settings.geminiApiKey.trim().isNotEmpty;
    final needsKey = settings.selectedModel.requiresApiKey;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 32),
      children: [
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF212642), Color(0xFF171B2E)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white10),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF6366F1).withValues(alpha: 0.22),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(
                      CupertinoIcons.book_circle_fill,
                      color: Color(0xFFA5B4FC),
                      size: 26,
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Trình duyệt Dịch Truyện',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 16.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Cuộn xuống tự ẩn thanh • Ấn "Dịch đoạn này" để đè chữ',
                          style: TextStyle(
                            color: Colors.white60,
                            fontSize: 12.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _SpecBadge(
                    icon: CupertinoIcons.eye_fill,
                    text: settings.useAppleVisionOcr
                        ? 'Apple Vision OCR'
                        : 'OCR tắt',
                    color: const Color(0xFF38BDF8),
                  ),
                  _SpecBadge(
                    icon: CupertinoIcons.sparkles,
                    text: '${settings.selectedModel.name} (Text)',
                    color: const Color(0xFFA78BFA),
                  ),
                  if (!needsKey)
                    const _SpecBadge(
                      icon: CupertinoIcons.device_phone_portrait,
                      text: 'Offline • Không cần API Key',
                      color: Color(0xFF4ADE80),
                    )
                  else
                    _SpecBadge(
                      icon: hasKey
                          ? CupertinoIcons.checkmark_shield_fill
                          : CupertinoIcons.exclamationmark_triangle_fill,
                      text: hasKey ? 'Đã có API Key' : 'Chưa nhập API Key',
                      color: hasKey
                          ? const Color(0xFF4ADE80)
                          : const Color(0xFFFBBF24),
                    ),
                ],
              ),
              if (needsKey && !hasKey) ...[
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFFDE68A),
                      side: const BorderSide(color: Color(0xFFF59E0B)),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: widget.onOpenSettings,
                    icon: const Icon(CupertinoIcons.lock_open, size: 16),
                    label: const Text('Nhập Gemini API Key để bắt đầu dịch'),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 20),
        const Text(
          'Mở nhanh trang truyện',
          style: TextStyle(
            color: Colors.white,
            fontSize: 15,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 10),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: kSampleSites.length,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 1.48,
          ),
          itemBuilder: (context, index) {
            final site = kSampleSites[index];
            return InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => _navigateToUrl(site.url),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF171B28),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: site.accentColor.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Center(
                            child: Text(
                              site.name.substring(0, 1),
                              style: TextStyle(
                                color: site.accentColor,
                                fontWeight: FontWeight.w800,
                                fontSize: 15,
                              ),
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white10,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            site.sourceLang,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          site.name,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          site.tag,
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildCleanReaderView() {
    if (_extractedImages.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                CupertinoIcons.photo_on_rectangle,
                size: 42,
                color: Colors.white38,
              ),
              const SizedBox(height: 12),
              const Text(
                'Chưa tìm thấy ảnh truyện ở giữa trang này',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Hãy mở đúng trang đọc chương truyện hoặc cuộn xuống trong tab "Trang web" để ảnh tải xong rồi bấm Quét lại.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white54, fontSize: 12.5),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () {
                  _browserController?.rescanImages();
                  setState(() => _viewMode = BrowserViewMode.webPage);
                },
                icon: const Icon(CupertinoIcons.globe, size: 16),
                label: const Text('Quay lại Trang web'),
              ),
            ],
          ),
        ),
      );
    }

    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (notification) {
        if (_activeOverlay != null) return false;
        final delta = notification.scrollDelta ?? 0;
        final pixels = notification.metrics.pixels;
        if (pixels <= 14) {
          _cleanScrollAccum = 0;
          _setImmersive(false);
          return false;
        }
        if ((delta > 0 && _cleanScrollAccum < 0) ||
            (delta < 0 && _cleanScrollAccum > 0)) {
          _cleanScrollAccum = 0;
        }
        _cleanScrollAccum += delta;
        if (_cleanScrollAccum > 32 && pixels > 40 && !widget.isImmersive) {
          _cleanScrollAccum = 0;
          _setImmersive(true);
        } else if (_cleanScrollAccum < -24 && widget.isImmersive) {
          _cleanScrollAccum = 0;
          _setImmersive(false);
        }
        return false;
      },
      child: RepaintBoundary(
        key: _cleanReaderBoundaryKey,
        child: Container(
          color: const Color(0xFF0D0F16),
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 90),
            itemCount: _extractedImages.length,
            itemBuilder: (context, index) {
              final img = _extractedImages[index];
              final bytes = img.originalBytes;
              return Container(
                margin: const EdgeInsets.only(bottom: 2),
                color: const Color(0xFF151823),
                child: bytes != null
                    ? Image.memory(
                        bytes,
                        width: double.infinity,
                        fit: BoxFit.fitWidth,
                        gaplessPlayback: true,
                      )
                    : Image.network(
                        img.url,
                        width: double.infinity,
                        fit: BoxFit.fitWidth,
                        headers: {
                          if (_currentUrl.isNotEmpty) 'Referer': _currentUrl,
                        },
                        loadingBuilder: (_, child, progress) {
                          if (progress == null) return child;
                          return const SizedBox(
                            height: 220,
                            child: Center(
                              child: CupertinoActivityIndicator(
                                color: Colors.white54,
                              ),
                            ),
                          );
                        },
                        errorBuilder: (_, _, _) => SizedBox(
                          height: 140,
                          child: Center(
                            child: Text(
                              'Không tải được ảnh #${img.index}',
                              style: const TextStyle(color: Colors.white54),
                            ),
                          ),
                        ),
                      ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _IconChipButton extends StatelessWidget {
  const _IconChipButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: onTap,
        child: Container(
          width: 35,
          height: 35,
          decoration: BoxDecoration(
            color: const Color(0xFF1C2030),
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: Colors.white10),
          ),
          child: Icon(icon, size: 16, color: Colors.white70),
        ),
      ),
    );
  }
}

class _MiniNavIconButton extends StatelessWidget {
  const _MiniNavIconButton({
    required this.icon,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: enabled ? onTap : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
        child: Icon(
          icon,
          size: 16,
          color: enabled ? Colors.white : Colors.white24,
        ),
      ),
    );
  }
}

class _ModePill extends StatelessWidget {
  const _ModePill({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFF6366F1).withValues(alpha: 0.26)
              : const Color(0xFF1A1E2B),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? const Color(0xFF818CF8) : Colors.white10,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 12,
              color: selected ? const Color(0xFFC7D2FE) : Colors.white60,
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? Colors.white : Colors.white70,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TextboxScanOverlay extends StatefulWidget {
  const _TextboxScanOverlay({required this.preview});

  final ScanPreviewPayload preview;

  @override
  State<_TextboxScanOverlay> createState() => _TextboxScanOverlayState();
}

class _TextboxScanOverlayState extends State<_TextboxScanOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.preview;
    if (p.boxes.isEmpty || p.width <= 0 || p.height <= 0) {
      return const SizedBox.shrink();
    }

    return Positioned(
      left: p.x,
      top: p.y,
      width: p.width,
      height: p.height,
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final pulse = _controller.value;
            final strokeAlpha = 0.68 + 0.28 * pulse;
            final fillAlpha = 0.06 + 0.06 * pulse;
            return Stack(
              children: [
                for (int i = 0; i < p.boxes.length; i++)
                  _buildHighlightBox(
                    normRect: p.boxes[i],
                    index: i,
                    canvasWidth: p.width,
                    canvasHeight: p.height,
                    strokeAlpha: strokeAlpha,
                    fillAlpha: fillAlpha,
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildHighlightBox({
    required Rect normRect,
    required int index,
    required double canvasWidth,
    required double canvasHeight,
    required double strokeAlpha,
    required double fillAlpha,
  }) {
    final left = (normRect.left * canvasWidth - 4).clamp(0.0, canvasWidth);
    final top = (normRect.top * canvasHeight - 2.5).clamp(0.0, canvasHeight);
    final right =
        ((normRect.left + normRect.width) * canvasWidth + 4).clamp(0.0, canvasWidth);
    final bottom =
        ((normRect.top + normRect.height) * canvasHeight + 2.5).clamp(0.0, canvasHeight);
    final w = (right - left).clamp(8.0, canvasWidth);
    final h = (bottom - top).clamp(8.0, canvasHeight);

    return Positioned(
      left: left,
      top: top,
      width: w,
      height: h,
      child: TweenAnimationBuilder<double>(
        key: ValueKey('scan_${index}_${normRect.left}_${normRect.top}'),
        tween: Tween<double>(begin: 0.0, end: 1.0),
        duration: Duration(milliseconds: (160 + index * 35).clamp(160, 460)),
        curve: Curves.easeOutCubic,
        builder: (_, reveal, child) => Opacity(
          opacity: reveal,
          child: Transform.scale(
            scale: 0.96 + 0.04 * reveal,
            child: child,
          ),
        ),
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFFF59E0B).withValues(alpha: fillAlpha),
            borderRadius: BorderRadius.circular(5),
            border: Border.all(
              color: const Color(0xFFD97706).withValues(alpha: strokeAlpha),
              width: 1.5,
            ),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFFF59E0B).withValues(alpha: 0.22 * strokeAlpha),
                blurRadius: 6,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SpecBadge extends StatelessWidget {
  const _SpecBadge({
    required this.icon,
    required this.text,
    required this.color,
  });

  final IconData icon;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 5),
          Text(
            text,
            style: TextStyle(
              color: color,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
