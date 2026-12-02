import 'package:flutter/cupertino.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:truyen_translator/main.dart';
import 'package:truyen_translator/screens/settings_screen.dart';

void main() {
  testWidgets('App shell renders compact browser, streamlined settings and viewport translate button',
      (WidgetTester tester) async {
    await tester.pumpWidget(const TruyenTranslatorApp());

    // Start page in Browser tab
    expect(find.text('Trình duyệt'), findsOneWidget);
    expect(find.text('Dấu trang'), findsOneWidget);
    expect(find.text('Cài đặt'), findsOneWidget);
    expect(find.text('Mở nhanh trang truyện'), findsOneWidget);

    // Switch to streamlined Settings tab
    await tester.tap(find.text('Cài đặt').last);
    await tester.pumpAndSettle();

    expect(find.text('Gemini API Key'), findsOneWidget);
    expect(find.text('Chọn Model dịch'), findsOneWidget);
    expect(find.text('Gemini 3.5 Flash-Lite'), findsOneWidget);
    expect(find.text('Gemini 3.1 Flash-Lite'), findsOneWidget);
    expect(find.text('Gemma 4 26B'), findsOneWidget);
    expect(find.text('Gemma 4 31B'), findsOneWidget);
    expect(find.text('Apple Translation (Offline)'), findsOneWidget);
    expect(find.text('Offline'), findsOneWidget);
    expect(find.text('Grok API'), findsOneWidget);
    final settingsScrollable = find.descendant(
      of: find.byType(SettingsScreen),
      matching: find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      ),
    );

    // Select offline Apple Translation mode and verify language card appears
    await tester.tap(find.text('Apple Translation (Offline)'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Kiểm tra / Tải gói dịch offline'),
      80,
      scrollable: settingsScrollable,
    );
    expect(find.text('Ngôn ngữ nguồn (Apple Translation)'), findsOneWidget);
    expect(find.text('Kiểm tra / Tải gói dịch offline'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('Tách khung & nét chữ (OCR: Apple Vision)'),
      80,
      scrollable: settingsScrollable,
    );
    expect(find.text('Tách khung & nét chữ (OCR: Apple Vision)'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('+ Comic Text Detector'),
      80,
      scrollable: settingsScrollable,
    );
    expect(find.text('Chỉ dùng Apple Vision'), findsOneWidget);
    expect(find.text('+ Comic Text & Bubble Detector'), findsOneWidget);
    expect(find.text('+ Comic Text Detector'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('Chọn Model xoá nền'),
      80,
      scrollable: settingsScrollable,
    );
    expect(find.text('Chọn Model xoá nền'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('LaMa CoreML'),
      80,
      scrollable: settingsScrollable,
    );
    expect(find.text('CoreImage / CoreGraphics'), findsOneWidget);
    expect(find.text('MI-GAN CoreML'), findsOneWidget);
    expect(find.text('AOT Inpainting'), findsOneWidget);
    expect(find.text('AI 13MB'), findsOneWidget);
    expect(find.text('AI 6MB'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('Giấy phép mã nguồn mở'),
      200,
      scrollable: settingsScrollable,
    );
    expect(find.text('Font chữ'), findsOneWidget);
    expect(find.text('Tự cân cỡ theo chữ gốc'), findsOneWidget);
    expect(find.text('Viết HOA thoại truyện tranh'), findsOneWidget);
    expect(find.text('Giấy phép mã nguồn mở'), findsOneWidget);

    // Open Licenses bottom sheet and verify open-source credits
    await tester.tap(find.text('Giấy phép mã nguồn mở'));
    await tester.pumpAndSettle();
    expect(find.text('Giấy phép'), findsOneWidget);
    expect(find.text('Apache-2.0'), findsOneWidget);
    expect(find.text('GPL-3.0'), findsOneWidget);
    expect(find.text('CC BY-SA 3.0'), findsOneWidget);
    await tester.tap(find.byIcon(CupertinoIcons.xmark_circle_fill).last);
    await tester.pumpAndSettle();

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
