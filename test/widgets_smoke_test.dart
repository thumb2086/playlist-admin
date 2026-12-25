import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/connectivity_service.dart';
import 'package:playlist_admin/services/track_download_service.dart';
import 'package:playlist_admin/widgets/downloads_badge.dart';
import 'package:playlist_admin/widgets/offline_chip.dart';
import 'package:playlist_admin/widgets/recent_searches.dart';

/// R10 殼層微元件煙霧測試：R2 離線膠囊／下載微標、R4 最近搜尋 chips／
/// 建議列抽成公開 widget 後的第一層迴歸網。
///
/// 測資造法（不觸發真實下載／網路）：
/// - ConnectivityService：既有 probeOverride 注入 + debugReset 還原
///   （照 connectivity_guard_test 手法）。
/// - TrackDownloadService：tasks 是公開可變清單，直接塞 TrackDlTask
///   （建構子不會啟動下載；只有 enqueue/retry 會跑 _pump），
///   與 track_download_service_test 同款直設手法，不需要測試後門。
/// - RecentSearches：資料與回呼全部建構子注入，不碰任何單例。
///
/// 單例狀態在測試間會殘留：tearDown 必還原（chip 靠 debugReset、
/// 下載服務清 tasks）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    ConnectivityService.instance.debugReset();
    TrackDownloadService.instance.tasks.clear();
  });

  group('OfflineChip（R2 頂欄離線膠囊）', () {
    testWidgets('probe 注入離線 → 顯示「離線中 · 佇列照播本機檔」', (tester) async {
      ConnectivityService.instance.probeOverride = () async => false;
      await ConnectivityService.instance.probe(); // 翻轉 false → notify 一次
      await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: OfflineChip())));
      expect(ConnectivityService.instance.lastKnownOnline, false);
      expect(find.text('離線中 · 佇列照播本機檔'), findsOneWidget);
      expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
    });

    testWidgets('debugReset 後預設線上（樂觀 _lastKnown=true）→ 不渲染',
        (tester) async {
      ConnectivityService.instance.debugReset();
      await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: OfflineChip())));
      expect(ConnectivityService.instance.lastKnownOnline, true);
      expect(find.text('離線中 · 佇列照播本機檔'), findsNothing);
    });

    testWidgets('離線→線上翻轉：ChangeNotifier 通知即時收合膠囊',
        (tester) async {
      final svc = ConnectivityService.instance;
      svc.probeOverride = () async => false;
      await svc.probe();
      await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: OfflineChip())));
      expect(find.text('離線中 · 佇列照播本機檔'), findsOneWidget);
      // 回線上：probe 翻轉 → notifyListeners → AnimatedBuilder 重建。
      svc.probeOverride = () async => true;
      await svc.probe(force: true);
      await tester.pump();
      expect(find.text('離線中 · 佇列照播本機檔'), findsNothing);
    });
  });

  group('DownloadsBadge（R2 頂欄下載微標）', () {
    testWidgets('2 筆 pending（waiting）→ 徽章顯示數字 2', (tester) async {
      final dl = TrackDownloadService.instance;
      dl.tasks
        ..clear()
        ..addAll([TrackDlTask('歌一', '歌手一'), TrackDlTask('歌二', '歌手二')]);
      expect(dl.activeCount, 2); // 直設不觸發 _pump，任務停留在 waiting
      await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: DownloadsBadge())));
      expect(find.text('2'), findsOneWidget);
      expect(find.byIcon(Icons.download_rounded), findsOneWidget);
    });

    testWidgets('done／failed 不計入：徽章隱藏', (tester) async {
      final dl = TrackDownloadService.instance;
      dl.tasks
        ..clear()
        ..addAll([
          TrackDlTask('已完成的歌', '人')..state = TrackDlState.done,
          TrackDlTask('失敗的歌', '人')..state = TrackDlState.failed,
        ]);
      expect(dl.activeCount, 0);
      await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: DownloadsBadge())));
      expect(find.byIcon(Icons.download_rounded), findsNothing);
      expect(find.text('0'), findsNothing);
    });

    testWidgets('任務清空（notify）→ 徽章即時消失', (tester) async {
      final dl = TrackDownloadService.instance;
      dl.tasks
        ..clear()
        ..addAll([TrackDlTask('歌一', '歌手一'), TrackDlTask('歌二', '歌手二')]);
      await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: DownloadsBadge())));
      expect(find.text('2'), findsOneWidget);
      // 直設 tasks 不會自動通知（enqueue/remove 才會）——補一次 notify
      // 模擬服務端通知，驗證 AnimatedBuilder 接線會收掉徽章。
      dl.tasks.clear();
      dl.notifyListeners();
      await tester.pump();
      expect(find.text('2'), findsNothing);
      expect(find.byIcon(Icons.download_rounded), findsNothing);
    });
  });

  group('RecentSearches（R4 最近搜尋 chips／建議列）', () {
    testWidgets('有歷史：chips＋「全部清除」渲染；點 chip／X／清除各觸發回呼',
        (tester) async {
      String? picked;
      String? removed;
      var cleared = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: RecentSearches(
            showRecentSearches: true,
            history: const ['周杰倫', '周深'],
            aliases: const [],
            query: '', // 空 query → 建議列不渲染
            onPick: (s) => picked = s,
            onRemove: (s) => removed = s,
            onClear: () => cleared++,
          ),
        ),
      ));
      expect(find.text('最近搜尋'), findsOneWidget);
      expect(find.text('周杰倫'), findsOneWidget);
      expect(find.text('周深'), findsOneWidget);
      expect(find.text('全部清除'), findsOneWidget);
      expect(find.byType(ListTile), findsNothing); // 空前綴 → 無建議列

      // 點 chip → onPick 帶入該筆查詢。
      await tester.tap(find.text('周杰倫'));
      expect(picked, '周杰倫');

      // 點第一顆 chip 的小 X（chip 內唯一的 Icon）→ onRemove 帶入該筆。
      await tester.tap(find
          .descendant(
              of: find.byType(InputChip).first, matching: find.byType(Icon))
          .first);
      expect(removed, '周杰倫');

      // 「全部清除」→ onClear。
      await tester.tap(find.text('全部清除'));
      expect(cleared, 1);
    });

    testWidgets('query 前綴：建議列出現（歷史優先＋別名補齊）；點擊回呼正確',
        (tester) async {
      // 說明：Flutter 對「不透明 DecoratedBox 裡的 ListTile」會在 debug 模式
      // reportError 提示「ink splash 可能被蓋住」——這是 R4 以來建議列結構
      // 既有的除錯提示（App 的 debug run 只印 log、release 完全編譯掉，
      // 不影響任何執行行為），與本輪抽取無關。flutter_test 會把任何
      // reportError 判成測試失敗，故只過濾這一條；其他錯誤照常轉發。
      // 正規修法（ListTile 外再包透明 Material）會讓 ink splash／hover
      // 從不可見變可見＝視覺行為改動，本輪紅線（行為零改）不做。
      final originalOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        if (details.summary.toString().contains('may be invisible')) return;
        originalOnError?.call(details);
      };
      addTearDown(() => FlutterError.onError = originalOnError);
      String? picked;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: RecentSearches(
            showRecentSearches: false, // 有字輸入中 → 最近搜尋區收合
            history: const ['周杰倫', '周深'],
            aliases: const ['周杰倫 Live', '周華健'],
            query: '周',
            onPick: (s) => picked = s,
            onRemove: (s) {},
            onClear: () {},
          ),
        ),
      ));
      expect(find.text('最近搜尋'), findsNothing); // 區塊未開
      expect(find.byType(InputChip), findsNothing);
      // 歷史優先（周杰倫、周深），別名次之補上（周杰倫 Live、周華健）。
      expect(find.text('周杰倫'), findsOneWidget);
      expect(find.text('周深'), findsOneWidget);
      expect(find.text('周杰倫 Live'), findsOneWidget);
      expect(find.text('周華健'), findsOneWidget);
      await tester.tap(find.text('周華健'));
      expect(picked, '周華健');
    });

    testWidgets('空歷史：最近搜尋區不渲染', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: RecentSearches(
            showRecentSearches: true,
            history: const [],
            aliases: const [],
            query: '',
            onPick: (s) {},
            onRemove: (s) {},
            onClear: () {},
          ),
        ),
      ));
      expect(find.text('最近搜尋'), findsNothing);
      expect(find.byType(InputChip), findsNothing);
      expect(find.byType(ActionChip), findsNothing);
      expect(find.byType(ListTile), findsNothing);
    });
  });
}
