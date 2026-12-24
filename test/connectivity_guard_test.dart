import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/connectivity_service.dart';
import 'package:playlist_admin/services/playback_sources.dart';

/// 離線防護：
/// - ConnectivityService 的注入探測、30 秒快取、離線判定
/// - R2：ChangeNotifier 同值不通知、離線輪詢（離線再 probe／線上不輪詢）
/// - PlaybackSources.offlineStreamStatus 的訊息格式（純函式）
/// 真實網路路徑不測（CI 環境網路不可控），只測注入與快取邏輯。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    ConnectivityService.instance.debugReset();
  });

  group('ConnectivityService（注入探測）', () {
    test('離線：probe 回 false 並快取', () async {
      var calls = 0;
      ConnectivityService.instance.probeOverride = () async {
        calls++;
        return false;
      };
      expect(await ConnectivityService.instance.probe(), false);
      expect(await ConnectivityService.instance.probe(), false);
      // 30 秒快取：第二次呼叫吃快取，不重複探測。
      expect(calls, 1);
      expect(ConnectivityService.instance.lastKnownOnline, false);
    });

    test('線上：第一個成功即回 true', () async {
      ConnectivityService.instance.probeOverride = () async => true;
      expect(await ConnectivityService.instance.probe(), true);
      expect(ConnectivityService.instance.lastKnownOnline, true);
    });

    test('force=true 跳過快取重新探測', () async {
      var calls = 0;
      ConnectivityService.instance.probeOverride = () async {
        calls++;
        return calls == 1; // 第一次線上、第二次離線
      };
      expect(await ConnectivityService.instance.probe(), true);
      expect(await ConnectivityService.instance.probe(force: true), false);
      expect(calls, 2);
    });
  });

  group('ConnectivityService 離線輪詢（R2）', () {
    test('R5 啟動探測：初次量測離線 → notifyListeners 一次（chip 即現）',
        () async {
      final svc = ConnectivityService.instance;
      // debugReset 後 _lastKnown=true（樂觀預設）、_hasChecked=false：
      // 開 App 的背景 probe()（不 force）量到離線 → 翻轉 → 通知一次，
      // 頂欄離線 chip 立即出現，不用等第一次播歌才發現。
      var notifications = 0;
      void listener() => notifications++;
      svc.addListener(listener);
      try {
        svc.probeOverride = () async => false;
        final online = await svc.probe(); // MainShell initState 同款呼叫
        expect(online, false);
        expect(notifications, 1);
        expect(svc.lastKnownOnline, false);
      } finally {
        svc.removeListener(listener);
      }
    });

    test('同值不 notifyListeners，翻轉才通知', () async {
      final svc = ConnectivityService.instance;
      var notifications = 0;
      void listener() => notifications++;
      svc.addListener(listener);
      try {
        svc.probeOverride = () async => true;
        await svc.probe(); // 初始 _lastKnown=true → 同值：不通知
        expect(notifications, 0);
        await svc.probe(force: true); // 還是 true：不通知
        expect(notifications, 0);
        svc.probeOverride = () async => false;
        await svc.probe(force: true); // true→false 翻轉：通知
        expect(notifications, 1);
        await svc.probe(force: true); // false→false：不通知
        expect(notifications, 1);
      } finally {
        svc.removeListener(listener);
      }
    });

    test('離線時輪詢會再 probe，回線上後停止', () async {
      final svc = ConnectivityService.instance;
      var calls = 0;
      var online = false;
      svc.probeOverride = () async {
        calls++;
        return online;
      };
      expect(await svc.probe(), false); // calls=1，_lastKnown=false
      expect(calls, 1);
      svc.pollInterval = const Duration(milliseconds: 20);
      svc.startOfflinePolling();
      expect(svc.isPolling, true);
      await Future.delayed(const Duration(milliseconds: 120));
      // 離線 → 輪詢每 tick 都 force probe（計數持續增加）。
      expect(calls, greaterThan(1));
      online = true; // 回線上：輪詢探到後就停
      await Future.delayed(const Duration(milliseconds: 150));
      final settled = calls;
      await Future.delayed(const Duration(milliseconds: 120));
      expect(calls, settled); // 線上後不再 probe
    });

    test('線上時不輪詢（省流量）', () async {
      final svc = ConnectivityService.instance;
      var calls = 0;
      svc.probeOverride = () async {
        calls++;
        return true;
      };
      expect(await svc.probe(), true); // _lastKnown=true
      expect(calls, 1);
      svc.pollInterval = const Duration(milliseconds: 20);
      svc.startOfflinePolling();
      await Future.delayed(const Duration(milliseconds: 120));
      expect(calls, 1); // 線上 → 輪詢 tick 完全不 probe
    });
  });

  group('PlaybackSources.offlineStreamStatus', () {
    test('訊息含曲名與離線指引', () {
      final s = PlaybackSources.offlineStreamStatus('測試之歌');
      expect(s.contains('離線'), true);
      expect(s.contains('測試之歌'), true);
      expect(s.contains('串流'), true);
      expect(s.contains('下載'), true);
    });
  });
}
