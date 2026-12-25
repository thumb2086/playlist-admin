import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/shutdown_flush.dart';
import 'package:playlist_admin/services/tray_service.dart';

/// R9 關閉收尾測試：視窗 X／托盤離開共用的最終落檔調度。
/// 關閉路徑本身沒有真視窗可測，所以三個關鍵行為全在這層驗：
/// 1. 兩個落檔都被呼叫；
/// 2. 任一丟例外不影響另一個（也不擋關閉）；
/// 3. 逾時保護——慢 flush 不許把關閉流程卡死（紅線）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    // 還原單例的注入與旗標（跨測試案例殘留）。
    ShutdownService.instance.resetForTest();
  });

  group('runShutdownFlush 調度（依賴注入）', () {
    test('設定與佇列 flush 都被呼叫', () async {
      var saved = 0;
      var flushed = 0;
      await runShutdownFlush(
        saveConfig: () async => saved++,
        flushQueue: () async => flushed++,
        timeout: const Duration(seconds: 5),
      );
      expect(saved, 1);
      expect(flushed, 1);
    });

    test('saveConfig 丟例外不影響 flushQueue（反之亦然）', () async {
      var flushed = 0;
      await runShutdownFlush(
        saveConfig: () async => throw Exception('模擬：config.json 鎖死'),
        flushQueue: () async => flushed++,
        timeout: const Duration(seconds: 5),
      );
      expect(flushed, 1, reason: '設定存檔失敗不該拖垮佇列落檔');

      var saved = 0;
      await runShutdownFlush(
        saveConfig: () async => saved++,
        flushQueue: () async => throw Exception('模擬：queue_state.json 寫入失敗'),
        timeout: const Duration(seconds: 5),
      );
      expect(saved, 1, reason: '佇列落檔失敗不該拖垮設定存檔');
    });

    test('同步丟例外（注入的函式回已出錯的 Future）也被吞掉', () async {
      var flushed = 0;
      await runShutdownFlush(
        saveConfig: () => Future<void>.error(StateError('同步路徑壞掉')),
        flushQueue: () async => flushed++,
        timeout: const Duration(seconds: 5),
      );
      expect(flushed, 1);
    });

    test('逾時保護：慢 flush（永不完成）＋短逾時 → 照樣回，關閉不卡死', () async {
      final never = Completer<void>();
      final sw = Stopwatch()..start();
      await runShutdownFlush(
        saveConfig: () async {},
        flushQueue: () => never.future,
        timeout: const Duration(milliseconds: 80),
      );
      final elapsed = sw.elapsed;
      expect(elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 70)),
          reason: '要等逾時窗（不是瞬間丟棄落檔）');
      expect(elapsed, lessThan(const Duration(seconds: 2)),
          reason: '永不完成的 flush 不得把關閉流程卡死（紅線）');
    });

    test('兩個落檔都快：先於逾時回，不等滿 timeout', () async {
      final sw = Stopwatch()..start();
      await runShutdownFlush(
        saveConfig: () async {},
        flushQueue: () async {},
        timeout: const Duration(seconds: 30),
      );
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)),
          reason: '落檔完成就回，不白等逾時窗');
    });
  });

  group('ShutdownService（托盤離開與視窗 X 共用路徑）', () {
    test('托盤 exitApp 委派收尾：設定與佇列 flush 都被呼叫，全程不炸', () async {
      final svc = ShutdownService.instance;
      svc.resetForTest();
      var saved = 0;
      var flushed = 0;
      svc.saveConfig = () async => saved++;
      svc.flushQueue = () async => flushed++;
      // 測試環境沒有真視窗：destroy 丟 MissingPluginException 應被吞掉。
      await TrayService.instance.exitApp();
      expect(saved, 1, reason: '設定 flush 由收尾函式負責（R3 路徑併入）');
      expect(flushed, 1, reason: '佇列斷點落檔走同一條收尾路徑（R9）');
    });

    test('再入防護：收尾進行中，第二次關閉請求不再跑收尾', () async {
      final svc = ShutdownService.instance;
      svc.resetForTest();
      var calls = 0;
      final gate = Completer<void>();
      svc.saveConfig = () async => calls++;
      svc.flushQueue = () => gate.future; // 第一個關閉請求卡在收尾中
      svc.timeout = const Duration(seconds: 30);
      final first = svc.flushAndDestroy();
      await Future<void>.delayed(
          const Duration(milliseconds: 50)); // 確保第一個已進入收尾
      await svc.flushAndDestroy(); // 第二個（模擬雙擊 X／X 加托盤離開）
      expect(calls, 1, reason: '收尾只跑一次');
      gate.complete();
      await first;
    });

    test('init 在測試環境（無平台通道）不炸、可重複呼叫', () async {
      final svc = ShutdownService.instance;
      svc.resetForTest();
      await svc.init(); // setPreventClose 丟 MissingPluginException → 吞掉
      await svc.init(); // 冪等：不炸
    });
  });
}
