// R24 迷你播放器測試：純函式（還原計畫／選單文字／熱鍵常數）＋ MiniBar widget 渲染。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:playlist_admin/services/mini_mode.dart';
import 'package:playlist_admin/services/hotkey_service.dart';
import 'package:playlist_admin/services/tray_service.dart';
import 'package:playlist_admin/widgets/mini_bar.dart';

void main() {
  group('restorePlanFor（還原計畫純函式）', () {
    test('最大化前狀態 → 鋪回最大化', () {
      final plan = MiniModeService.restorePlanFor(
          const Rect.fromLTWH(0, 0, 1920, 1080), true);
      expect(plan.kind, MiniRestoreKind.remaximize);
      expect(plan.bounds, isNull);
    });

    test('非最大化 → setBounds 還原原位置尺寸', () {
      const b = Rect.fromLTWH(120, 80, 1000, 700);
      final plan = MiniModeService.restorePlanFor(b, false);
      expect(plan.kind, MiniRestoreKind.setBounds);
      expect(plan.bounds, b);
    });

    test('保存值明顯不可信（寬高 <50）→ 留在當前尺寸', () {
      final plan =
          MiniModeService.restorePlanFor(const Rect.fromLTWH(0, 0, 10, 10), false);
      expect(plan.kind, MiniRestoreKind.keepCurrent);
    });
  });

  group('托盤選單', () {
    test('miniMenuLabel 依狀態切換文字', () {
      expect(miniMenuLabel(false), '迷你模式');
      expect(miniMenuLabel(true), '返回完整視窗');
    });
  });

  group('熱鍵', () {
    test('miniId 常數存在且不與既有三組重複', () {
      expect(HotkeyService.miniId, 'pa_hotkey_mini');
      expect({
        HotkeyService.playPauseId,
        HotkeyService.prevId,
        HotkeyService.nextId,
      }, isNot(contains(HotkeyService.miniId)));
    });
  });

  group('MiniBar widget', () {
    Widget wrap(Widget child) =>
        MaterialApp(home: Scaffold(body: SizedBox(width: 360, height: 140, child: child)));

    testWidgets('渲染歌名／歌手／四顆控制鈕／進度條', (tester) async {
      await tester.pumpWidget(wrap(const MiniBar(
        title: '晴天',
        artist: '周杰倫',
        isPlaying: true,
        progress: 0.4,
      )));
      expect(find.text('晴天'), findsOneWidget);
      expect(find.text('周杰倫'), findsOneWidget);
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget); // 播放中＝暫停鈕
      expect(find.byIcon(Icons.skip_previous_rounded), findsOneWidget);
      expect(find.byIcon(Icons.skip_next_rounded), findsOneWidget);
      expect(find.byIcon(Icons.open_in_full_rounded), findsOneWidget);
      // 進度 0.4 → FractionallySizedBox widthFactor 0.4
      final fs = tester.widget<FractionallySizedBox>(
          find.byType(FractionallySizedBox).first);
      expect(fs.widthFactor, moreOrLessEquals(0.4, epsilon: 0.001));
    });

    testWidgets('未播放 → 顯示「未播放」與播放鈕', (tester) async {
      await tester.pumpWidget(wrap(const MiniBar(
        title: '',
        artist: '',
        isPlaying: false,
        progress: 0.0,
      )));
      expect(find.text('未播放'), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    });

    testWidgets('進度超界被夾住（NaN/1.5 都不出事）', (tester) async {
      await tester.pumpWidget(wrap(const MiniBar(
        title: 'A',
        artist: 'B',
        isPlaying: false,
        progress: 1.5,
      )));
      final fs = tester.widget<FractionallySizedBox>(
          find.byType(FractionallySizedBox).first);
      expect(fs.widthFactor, 1.0);
    });

    testWidgets('onTogglePlay 點擊回呼（播放鈕）', (tester) async {
      var tapped = 0;
      await tester.pumpWidget(wrap(MiniBar(
        title: 'A',
        artist: 'B',
        isPlaying: false,
        progress: 0,
        onTogglePlay: () => tapped++,
      )));
      await tester.tap(find.byIcon(Icons.play_arrow_rounded));
      expect(tapped, 1);
    });

    testWidgets('onExpand 點擊回呼（返回完整視窗鈕）', (tester) async {
      var expanded = 0;
      await tester.pumpWidget(wrap(MiniBar(
        title: 'A',
        artist: 'B',
        isPlaying: false,
        progress: 0,
        onExpand: () => expanded++,
      )));
      await tester.tap(find.byIcon(Icons.open_in_full_rounded));
      expect(expanded, 1);
    });

    testWidgets('onSeek：點擊進度條右緣 → 回呼 ~1.0', (tester) async {
      double? got;
      await tester.pumpWidget(wrap(MiniBar(
        title: 'A',
        artist: 'B',
        isPlaying: true,
        progress: 0.2,
        onSeek: (f) => got = f,
      )));
      final bar = find.byType(GestureDetector).last;
      final rect = tester.getRect(bar);
      // 點在進度條最右端（扣一點 inset 保持在範圍內）
      await tester.tapAt(Offset(rect.right - 2, rect.top + 2));
      expect(got, isNotNull);
      expect(got!, greaterThan(0.9));
    });
  });
}
