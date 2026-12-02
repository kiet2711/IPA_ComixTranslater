import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class ExtractedWebImage {
  ExtractedWebImage({
    required this.id,
    required this.index,
    required this.url,
    required this.width,
    required this.height,
    this.originalBytes,
  });

  final String id;
  final int index;
  final String url;
  final int width;
  final int height;
  Uint8List? originalBytes;
}

class TranslatedBubbleTextPair {
  const TranslatedBubbleTextPair({
    required this.orig,
    required this.vi,
  });

  final String orig;
  final String vi;
}

class ScanPreviewPayload {
  const ScanPreviewPayload({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.boxes,
  });

  final double x;
  final double y;
  final double width;
  final double height;
  final List<Rect> boxes;
}

class ViewportTranslateResult {
  const ViewportTranslateResult({
    required this.bytes,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.bubbleCount,
    required this.croppedToComic,
    this.pairs = const [],
  });

  final Uint8List bytes;
  final double x;
  final double y;
  final double width;
  final double height;
  final int bubbleCount;
  final bool croppedToComic;
  final List<TranslatedBubbleTextPair> pairs;
}

class NativeGlobalBridge {
  static const MethodChannel _channel = MethodChannel('com.truyentranslator/native');

  static Future<Map<String, dynamic>?> loadConfig() async {
    try {
      return await _channel.invokeMapMethod<String, dynamic>('loadConfig');
    } on MissingPluginException {
      return null;
    } catch (e) {
      debugPrint('loadConfig error: $e');
      return null;
    }
  }

  static Future<void> saveConfig(Map<String, dynamic> config) async {
    try {
      await _channel.invokeMethod<void>('saveConfig', config);
    } on MissingPluginException {
      // Safe no-op in headless widget tests
    } catch (e) {
      debugPrint('saveConfig error: $e');
    }
  }

  static Future<({bool ok, String message})> verifyGeminiKey({
    required String modelId,
    required String apiKey,
  }) async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'verifyGeminiKey',
        {'modelId': modelId, 'apiKey': apiKey},
      );
      final ok = res?['ok'] == true;
      final message = (res?['message'] as String?) ?? (ok ? 'OK' : 'Không rõ lỗi');
      return (ok: ok, message: message);
    } on MissingPluginException {
      return (ok: false, message: 'Chỉ hỗ trợ kiểm tra trực tiếp trên iOS.');
    } catch (e) {
      return (ok: false, message: e.toString());
    }
  }

  static Future<({String status, String message})> checkOfflineLanguageStatus(
    String sourceLanguage,
  ) async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'checkOfflineLanguageStatus',
        {'sourceLanguage': sourceLanguage},
      );
      return (
        status: (res?['status'] as String?) ?? 'unsupported',
        message: (res?['message'] as String?) ?? 'Không kiểm tra được gói ngôn ngữ.',
      );
    } on MissingPluginException {
      return (
        status: 'unsupported',
        message: 'Chỉ hỗ trợ kiểm tra trực tiếp trên iOS 18+.',
      );
    } catch (e) {
      return (status: 'unsupported', message: e.toString());
    }
  }

  static Future<({bool ok, String message})> prepareOfflineLanguage(
    String sourceLanguage,
  ) async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'prepareOfflineLanguage',
        {'sourceLanguage': sourceLanguage},
      );
      final ok = res?['ok'] == true;
      final message = (res?['message'] as String?) ?? (ok ? 'Sẵn sàng.' : 'Lỗi không rõ');
      return (ok: ok, message: message);
    } on MissingPluginException {
      return (ok: false, message: 'Chỉ hỗ trợ tải gói dịch trên iOS 18+.');
    } catch (e) {
      return (ok: false, message: e.toString());
    }
  }

  static List<TranslatedBubbleTextPair> _parsePairs(dynamic raw) {
    if (raw is! List) return const [];
    return raw.map((e) {
      final m = (e as Map).cast<String, dynamic>();
      return TranslatedBubbleTextPair(
        orig: (m['orig'] as String?) ?? '',
        vi: (m['vi'] as String?) ?? '',
      );
    }).toList();
  }

  static Future<({Uint8List bytes, int bubbleCount, List<TranslatedBubbleTextPair> pairs})>
      translateSnapshotBytes(Uint8List imageBytes) async {
    final res = await _channel.invokeMapMethod<String, dynamic>(
      'translateSnapshotBytes',
      {'bytes': imageBytes},
    );
    final bytes = res?['bytes'] as Uint8List?;
    if (bytes == null) {
      throw PlatformException(
        code: 'EMPTY_RESULT',
        message: 'Không nhận được ảnh đã dịch.',
      );
    }
    final count = (res?['bubbleCount'] as num?)?.toInt() ?? 0;
    return (
      bytes: bytes,
      bubbleCount: count,
      pairs: _parsePairs(res?['pairs']),
    );
  }
}

class NativeBrowserController {
  NativeBrowserController(int viewId)
      : _channel = MethodChannel('com.truyentranslator/browser_$viewId') {
    _channel.setMethodCallHandler(_handleMethodCall);
  }

  final MethodChannel _channel;

  void Function(double progress, bool canGoBack, bool canGoForward)? onProgress;
  void Function(String url, bool canGoBack, bool canGoForward)? onUrlChanged;
  void Function(String title)? onTitleChanged;
  void Function(int count)? onBlockedCountChanged;
  void Function(bool immersive)? onImmersiveChanged;
  void Function(ScanPreviewPayload preview)? onScanPreviewBoxes;
  void Function(List<ExtractedWebImage> images, String pageUrl, String title)?
      onExtractedImages;

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
    switch (call.method) {
      case 'onProgress':
        onProgress?.call(
          (args['progress'] as num?)?.toDouble() ?? 0.0,
          args['canGoBack'] == true,
          args['canGoForward'] == true,
        );
      case 'onUrlChanged':
        onUrlChanged?.call(
          (args['url'] as String?) ?? '',
          args['canGoBack'] == true,
          args['canGoForward'] == true,
        );
      case 'onTitleChanged':
        onTitleChanged?.call((args['title'] as String?) ?? '');
      case 'onBlockedCountChanged':
        onBlockedCountChanged?.call((args['count'] as num?)?.toInt() ?? 0);
      case 'onImmersiveChanged':
        onImmersiveChanged?.call(args['immersive'] == true);
      case 'onScanPreviewBoxes':
        final rawBoxes = (args['boxes'] as List?) ?? const [];
        final parsedBoxes = rawBoxes.map((e) {
          final m = (e as Map).cast<String, dynamic>();
          return Rect.fromLTWH(
            (m['x'] as num?)?.toDouble() ?? 0,
            (m['y'] as num?)?.toDouble() ?? 0,
            (m['w'] as num?)?.toDouble() ?? 0,
            (m['h'] as num?)?.toDouble() ?? 0,
          );
        }).toList();
        onScanPreviewBoxes?.call(
          ScanPreviewPayload(
            x: (args['x'] as num?)?.toDouble() ?? 0,
            y: (args['y'] as num?)?.toDouble() ?? 0,
            width: (args['width'] as num?)?.toDouble() ?? 0,
            height: (args['height'] as num?)?.toDouble() ?? 0,
            boxes: parsedBoxes,
          ),
        );
      case 'onExtractedImages':
        final rawList = (args['images'] as List?) ?? const [];
        final parsed = rawList.map((e) {
          final map = (e as Map).cast<String, dynamic>();
          return ExtractedWebImage(
            id: (map['id'] as String?) ?? '',
            index: (map['index'] as num?)?.toInt() ?? 0,
            url: (map['url'] as String?) ?? '',
            width: (map['width'] as num?)?.toInt() ?? 0,
            height: (map['height'] as num?)?.toInt() ?? 0,
          );
        }).toList();
        onExtractedImages?.call(
          parsed,
          (args['pageUrl'] as String?) ?? '',
          (args['title'] as String?) ?? '',
        );
    }
    return null;
  }

  Future<void> _safeInvokeVoid(String method, [Map<String, dynamic>? args]) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // Safe no-op in headless widget tests.
    }
  }

  Future<void> loadUrl(String url) => _safeInvokeVoid('loadUrl', {'url': url});

  Future<void> goBack() => _safeInvokeVoid('goBack');

  Future<void> goForward() => _safeInvokeVoid('goForward');

  Future<void> reload() => _safeInvokeVoid('reload');

  Future<void> rescanImages() => _safeInvokeVoid('rescanImages');

  Future<void> updateConfig(Map<String, dynamic> config) =>
      _safeInvokeVoid('updateConfig', config);

  Future<Uint8List?> fetchImageBytes(String url, {String? referer}) async {
    try {
      return await _channel.invokeMethod<Uint8List>('fetchImageBytes', {
        'url': url,
        'referer': referer,
      });
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<ViewportTranslateResult> captureAndTranslateViewport() async {
    final res = await _channel.invokeMapMethod<String, dynamic>(
      'captureAndTranslateViewport',
    );
    final bytes = res?['bytes'] as Uint8List?;
    if (bytes == null) {
      throw PlatformException(
        code: 'EMPTY_RESULT',
        message: 'Không nhận được ảnh đã dịch.',
      );
    }
    return ViewportTranslateResult(
      bytes: bytes,
      x: (res?['x'] as num?)?.toDouble() ?? 0,
      y: (res?['y'] as num?)?.toDouble() ?? 0,
      width: (res?['width'] as num?)?.toDouble() ?? 0,
      height: (res?['height'] as num?)?.toDouble() ?? 0,
      bubbleCount: (res?['bubbleCount'] as num?)?.toInt() ?? 0,
      croppedToComic: res?['croppedToComic'] == true,
      pairs: NativeGlobalBridge._parsePairs(res?['pairs']),
    );
  }

  void dispose() {
    _channel.setMethodCallHandler(null);
  }
}
