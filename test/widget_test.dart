import 'package:flutter/cupertino.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:truyen_translator/main.dart';

void main() {
  testWidgets('App shell renders compact browser, immersive toggle and viewport translate button',
      (WidgetTester tester) async {
    await tester.pumpWidget(const TruyenTranslatorApp());

    // Start page in Browser tab
    expect(find.text('Trình duyệt'), findsOneWidget);
    expect(find.text('Dấu trang'), findsOneWidget);
    expect(find.text('AI & Bộ lọc'), findsOneWidget);
    expect(find.text('Mở nhanh trang truyện'), findsOneWidget);

    // Switch to Settings tab and verify OCR + Gemini + placeholder models
    await tester.tap(find.text('AI & Bộ lọc'));
    await tester.pumpAndSettle();

    expect(find.text('Apple Vision OCR (VNRecognizeTextRequest)'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Grok API'),
      250,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('Gemini 3.5 Flash-Lite'), findsOneWidget);
    expect(find.text('Gemini 3.1 Flash-Lite'), findsOneWidget);
    expect(find.text('Gemma (2 models)'), findsOneWidget);
    expect(find.text('Grok API'), findsOneWidget);

    // Switch to Bookmarks tab and open MangaDex
    await tester.tap(find.text('Dấu trang'));
    await tester.pumpAndSettle();
    expect(find.text('Lịch sử & Dấu trang'), findsOneWidget);
    await tester.tap(find.text('MangaDex — Đa ngôn ngữ'));
    await tester.pumpAndSettle();

    // Browser shows compact toolbar and single Translate button
    expect(find.text('Trang web'), findsOneWidget);
    expect(find.text('Ảnh giữa'), findsOneWidget);
    expect(find.text('Dịch đoạn này'), findsOneWidget);

    // Tap fullscreen toggle hides top/bottom bars and reveals Hiện thanh pill
    await tester.tap(find.byIcon(CupertinoIcons.fullscreen));
    await tester.pumpAndSettle();
    expect(find.text('Hiện thanh'), findsOneWidget);
    expect(find.text('Trang web'), findsNothing);

    // Tap Hiện thanh brings bars back
    await tester.tap(find.text('Hiện thanh'));
    await tester.pumpAndSettle();
    expect(find.text('Trang web'), findsOneWidget);
  });
}
