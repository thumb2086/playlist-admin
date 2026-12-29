import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:playlist_admin/features/lyrics/karaoke.dart';

void main() {
  testWidgets('進度條 0.25 → 1.0：填色層持續存在、不崩潰', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: KaraokeWord(
              text: '測試字',
              progress: 0.25,
              baseStyle: const TextStyle(color: Colors.grey, fontSize: 20),
              fillStyle: const TextStyle(color: Colors.green, fontSize: 20),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 200));
    expect(find.byType(ClipRect), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: KaraokeWord(
              text: '測試字',
              progress: 1.0,
              baseStyle: const TextStyle(color: Colors.grey, fontSize: 20),
              fillStyle: const TextStyle(color: Colors.green, fontSize: 20),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 200));
    expect(find.byType(ClipRect), findsOneWidget);
  });

  testWidgets('progress=1.0 時填色層文字可見（覆蓋全寬，無遺漏）', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: KaraokeWord(
              text: '全填',
              progress: 1.0,
              baseStyle: const TextStyle(color: Colors.grey, fontSize: 20),
              fillStyle: const TextStyle(color: Colors.green, fontSize: 20),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 200));
    // 底層 + 填色層 = 2 個相同文字
    expect(find.text('全填'), findsNWidgets(2));
  });
}
