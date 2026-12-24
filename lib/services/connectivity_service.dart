import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// 輕量連線偵測（純 Dart，不引 connectivity_plus——其 Windows 實作不穩）。
///
/// 做法是多個 443 端點**平行** TCP connect（不發 HTTP、不看路由器假象），
/// 任一通＝線上；全部失敗＝離線。端點含純 IP（1.1.1.1，免 DNS）與兩個
/// 已知可達的網域，避免單一端點被環境擋掉而誤判離線。
///
/// 結果快取 30 秒：連續切歌不會重複探測；[probe] 帶 force=true 可強制重測。
///
/// R2 起是 [ChangeNotifier]：結果**翻轉**（線上↔離線）才 notifyListeners，
/// 同值不通知——連續切歌/輪詢重測不會連發頂欄 rebuild。
/// [startOfflinePolling] 只在上次量測=離線時每 30 秒強制重探，回線上即停。
class ConnectivityService extends ChangeNotifier {
  static final ConnectivityService instance = ConnectivityService._();
  ConnectivityService._();

  /// 單元測試注入點（設為非 null 時不碰真實網路；測試畢記得清回 null）。
  Future<bool> Function()? probeOverride;

  /// 純 IP 優先（免 DNS，離線時 DNS 查詢本身就會卡）。
  static const List<String> _hosts = [
    '1.1.1.1',
    'api.groq.com',
    'groq.zixilive.dpdns.org',
  ];
  static const Duration _perHostTimeout = Duration(seconds: 3);
  static const Duration _cacheWindow = Duration(seconds: 30);
  static const Duration _defaultPollInterval = Duration(seconds: 30);

  bool _lastKnown = true; // 樂觀預設：寧可錯放一次串流，不要誤擋
  bool _hasChecked = false;
  DateTime _lastChecked = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _pollTimer;

  /// 離線輪詢間隔（正式 30 秒；測試調短加速，[debugReset] 會還原）。
  Duration pollInterval = _defaultPollInterval;

  /// 最後一次量測結果（沒量過＝true）。
  bool get lastKnownOnline => _lastKnown;

  /// 輪詢 Timer 是否掛著（測試用）。
  bool get isPolling => _pollTimer != null;

  /// 測試用：清空快取與注入（單例跨測試會殘留狀態）；順手停輪詢。
  void debugReset() {
    probeOverride = null;
    _lastKnown = true;
    _hasChecked = false;
    _lastChecked = DateTime.fromMillisecondsSinceEpoch(0);
    pollInterval = _defaultPollInterval;
    stopPolling();
  }

  Future<bool> probe({bool force = false}) async {
    final now = DateTime.now();
    // 快取窗口內直接回上次結果（override 與真實探測走同一套快取，
    // 注入測試才能驗證快取行為）。
    if (!force &&
        _hasChecked &&
        now.difference(_lastChecked) < _cacheWindow) {
      return _lastKnown;
    }
    final override = probeOverride;
    final online = override != null ? await override() : await _probeHosts();
    // 同值不通知：只有線上↔離線翻轉才通知（頂欄 chip 靠它切換顯示）。
    if (online != _lastKnown) {
      _lastKnown = online;
      notifyListeners();
    }
    _hasChecked = true;
    _lastChecked = now;
    return online;
  }

  /// 離線輪詢（R2）：只在「上次量測=離線」時每 [pollInterval] 強制重探，
  /// 回到線上後自動停探；之後的離線偵測交給 playStream 的 on-demand
  /// probe——「上次=離線才輪詢」省流量。Timer 本體留著空轉（每 30 秒
  /// 一次 if 判斷，成本可忽略），好處是再次離線時不需誰記得重啟輪詢。
  void startOfflinePolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(pollInterval, (_) {
      if (_lastKnown) return; // 線上：不探測
      unawaited(probe(force: true));
    });
  }

  /// 停輪詢（MainShell dispose／測試 tearDown 用）。
  void stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  /// 平行連三個端點：第一個成功即回線上（短路）；全失敗才回離線。
  Future<bool> _probeHosts() async {
    if (_hosts.isEmpty) return true;
    final completer = Completer<bool>();
    var pending = _hosts.length;
    for (final host in _hosts) {
      unawaited(() async {
        try {
          final s = await Socket.connect(host, 443, timeout: _perHostTimeout);
          s.destroy();
        } catch (_) {
          if (!completer.isCompleted && --pending == 0) {
            completer.complete(false);
          }
          return;
        }
        if (!completer.isCompleted) completer.complete(true);
      }());
    }
    return completer.future;
  }
}
