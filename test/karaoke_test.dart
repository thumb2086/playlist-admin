// R35 卡拉 OK 逐字填充測試：wordProgress 純函式邊界＋KaraokeWord 渲染。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:playlist_admin/features/lyrics/karaoke.dart';

void main() {
  group('wordProgress（純函式）', () {
    test('未到字起點 → 0', () {
      expect(wordProgress(wordStartMs: 1000, wordEndMs: 1400, positionMs: 999), 0.0);
      expect(wordProgress(wordStartMs: 1000, wordEndMs: 1400, positionMs: 0), 0.0);
    });

    test('字播完 → 1', () {
      expect(wordProgress(wordStartMs: 1000, wordEndMs: 1400, positionMs: 1400), 1.0);
      expect(wordProgress(wordStartMs: 1000, wordEndMs: 1400, positionMs: 9999), 1.0);
    });

    test('短字按實際節奏線性填（span 300ms，中點 0.5）', () {
      final p = wordProgress(wordStartMs: 1000, wordEndMs: 1300, positionMs: 1150);
      expect(p, moreOrLessEquals(0.5, epsilon: 0.01));
    });

    test('長間隙 clamp 到 maxFillMs（2000ms gap，200ms 時＝填一半）', () {
      final p = wordProgress(wordStartMs: 1000, wordEndMs: 3000, positionMs: 1200);
      expect(p, moreOrLessEquals(0.5, epsilon: 0.01));
    });

    test('極短字（間距 < minFillMs）用 minFillMs 下限', () {
      // 間距 20ms → span clamp 到 60ms；position 1010（字內）＝10/60≈0.167。
      // 注意 position 超過 wordEnd（1020）會走「播完→1.0」分支，不在此測。
      final p = wordProgress(wordStartMs: 1000, wordEndMs: 1020, positionMs: 1010);
      expect(p, moreOrLessEquals(0.167, epsilon: 0.03));
    });

    test('進行中夾在 0~1 之間', () {
      final p = wordProgress(wordStartMs: 1000, wordEndMs: 3000, positionMs: 1050);
      expect(p, greaterThan(0.0));
      expect(p, lessThan(1.0));
    });
  });

  group('KaraokeWord widget', () {
    Widget wrap(Widget child) => MaterialApp(
        home: Scaffold(body: Center(child: child)));

    testWidgets('渲染底層與填色兩層文字（progress>0 顯示填層）', (tester) async {
      await tester.pumpWidget(wrap(KaraokeWord(
        text: '測試',
        progress: 0.5,
        baseStyle: const TextStyle(color: Colors.grey),
        fillStyle: const TextStyle(color: Colors.green),
      )));
      await tester.pump();
      expect(find.text('測試'), findsNWidgets(2)); // 底層＋填色層
      expect(find.byType(ClipRect), findsOneWidget);
    });

    testWidgets('progress 0 不渲染填色層（只有底層）', (tester) async {
      await tester.pumpWidget(wrap(KaraokeWord(
        text: '未唱',
        progress: 0.0,
        baseStyle: const TextStyle(color: Colors.grey),
        fillStyle: const TextStyle(color: Colors.green),
      )));
      await tester.pump();
      expect(find.text('未唱'), findsOneWidget);
      expect(find.byType(ClipRect), findsNothing);
    });

    testWidgets('TweenAnimationBuilder 補間推進（兩 pump 後 clip 存在）', (tester) async {
      await tester.pumpWidget(wrap(KaraokeWord(
        text: '動畫',
        progress: 0.8,
        baseStyle: const TextStyle(color: Colors.grey),
        fillStyle: const TextStyle(color: Colors.green),
      )));
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byType(ClipRect), findsOneWidget);
    });
  });
}
