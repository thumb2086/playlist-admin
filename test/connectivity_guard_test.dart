import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/connectivity_service.dart';
import 'package:playlist_admin/services/playback_sources.dart';

/// 離線防護：
/// - ConnectivityService 的注入探測、30 秒快取、離線判定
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
