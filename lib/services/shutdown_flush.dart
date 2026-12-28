import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:window_manager/window_manager.dart';

import 'config_service.dart';
import 'log_manager.dart';
import 'player_controller.dart';

/// R9 關閉收尾：設定檔與佇列斷點的「最終落檔」調度（純函式，依賴全注入）。
///
/// 關閉路徑（視窗 X／托盤離開）無法在 flutter test 裡重現（沒有真視窗），
/// 因此把三個可測行為留在這一層：
/// 1. 兩個落檔都會被呼叫；
/// 2. 任一丟例外不影響另一個（個別 try/catch）；
/// 3. 逾時保護——慢鎖／滿碟不許把關閉流程卡死（逾時照樣 destroy）。
///
/// 設計選擇：兩個落檔【並行】。預算（[timeout]）不被先跑者吃掉，而
/// config.json 與 queue_state.json 各有各的 FileLock、互不阻塞——
/// 順序無關，故不需要序列化。
Future<void> runShutdownFlush({
  required Future<void> Function() saveConfig,
  required Future<void> Function() flushQueue,
  Duration timeout = const Duration(seconds: 2),
}) {
  Future<void> guarded(Future<void> Function() fn) async {
    try {
      await fn();
    } catch (_) {
      // 任一落檔失敗不影響另一個，也不擋關閉。
    }
  }

  return Future.any([
    Future.wait([guarded(saveConfig), guarded(flushQueue)]),
    Future<void>.delayed(timeout),
  ]);
}

/// 視窗 X 與托盤「離開」共用的關閉收尾服務（R9）。
///
/// - [init]：桌面專用，掛在 main.dart GUI 分支的
///   `windowManager.ensureInitialized()` 之後、`runApp` 之前——
///   視窗一出現就受 `setPreventClose` 保護，第一幀前不留縫。
///   CLI／TUI 分支在 main() 更早處就 exit，完全不經過這裡。
/// - 視窗 X：`setPreventClose(true)` 攔下 → [onWindowClose] →
///   先收尾（設定＋佇列斷點落檔）再 `destroy()`。關閉瞬間的音量／EQ
///   與播放位置不再依賴 500ms 音量 debounce／2s 佇列 debounce 計時器。
/// - 托盤離開：`TrayService.exitApp()` 委派 [flushAndDestroy]——
///   與視窗 X 同一條路徑，行為一致（原 R3 的 save 由收尾函式負責）。
class ShutdownService with WindowListener {
  ShutdownService._() {
    saveConfig = _defaultSaveConfig;
    flushQueue = _defaultFlushQueue;
  }

  static final ShutdownService instance = ShutdownService._();

  /// 測試注入點。預設指到正式依賴（tear-off 惰性：呼叫當下才碰單例，
  /// 建構與注入本身不會把 PlayerController／引擎拉起來）。
  /// late：建構主體立刻指派，測試仍可重新注入。
  late Future<void> Function() saveConfig;
  late Future<void> Function() flushQueue;

  /// 落檔預算：逾時照樣 destroy——關閉流程絕不能卡死。
  Duration timeout = const Duration(seconds: 2);

  bool _inited = false;
  bool _closing = false;

  Future<void> _defaultSaveConfig() => ConfigService.instance.save();

  Future<void> _defaultFlushQueue() =>
      PlayerController.instance.flushQueueState();

  /// 僅桌面（與 main.dart 的守衛同義）。平台通道不可用（測試環境、
  /// 無視窗模式）時靜默退回舊行為：X 直接關，不攔。
  Future<void> init() async {
    if (_inited || kIsWeb) return;
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) {
      return;
    }
    _inited = true;
    try {
      await windowManager.setPreventClose(true);
      windowManager.addListener(this);
    } catch (_) {
      _inited = false;
    }
  }

  /// 視窗 X 與托盤離開共用：收尾（逾時保護）→ destroy。
  /// 再入防護：收尾進行中的第二次關閉請求直接忽略（雙擊 X、
  /// X 加托盤離開都只跑一次收尾）。
  Future<void> flushAndDestroy() async {
    if (_closing) return;
    _closing = true;
    LogManager.instance.info('關閉收尾開始（X／托盤離開）');
    await runShutdownFlush(
      saveConfig: saveConfig,
      flushQueue: flushQueue,
      timeout: timeout,
    );
    LogManager.instance.info('關閉收尾落檔完成');
    // destroy 前先落盤：IOSink 是 5 秒批次 flush，不手動 flush 的話
    // 上面兩行（含關閉診斷資訊）會隨引擎終止一起消失。
    await LogManager.instance.flushNow();
    try {
      await windowManager.destroy();
    } catch (_) {
      // destroy 失敗（極罕見）：解開再入鎖，讓使用者還能再按一次關閉，
      // 不會變成「關不掉的殭屍視窗」。
      _closing = false;
    }
  }

  @override
  void onWindowClose() {
    unawaited(flushAndDestroy());
  }

  /// 僅測試用：還原注入與旗標（單例會跨測試案例殘留）。
  @visibleForTesting
  void resetForTest() {
    _closing = false;
    _inited = false;
    saveConfig = _defaultSaveConfig;
    flushQueue = _defaultFlushQueue;
    timeout = const Duration(seconds: 2);
  }
}
