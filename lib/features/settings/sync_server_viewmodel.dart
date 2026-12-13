import 'dart:async';

import 'package:flutter/foundation.dart';
import '../../services/config_service.dart';
import '../../services/sync_server.dart';
import '../../services/tunnel_service.dart';

/// 同步伺服器子列狀態（Phase 4 settings 子列）：開關啟停、區網網址選擇、
/// 配對連結產生與 4 分鐘自動換碼。Token 輸入框留 Screen，VM 產生配對碼後
/// 經 onTokenSynced 把伺服器端最新 token 同步回輸入框。
class SyncServerViewModel extends ChangeNotifier {
  SyncServerViewModel() {
    _tunnel.addListener(_onTunnelChanged);
    _refreshUrl().then((_) {
      if (!_disposed && on) makePairLink();
    });
    // 配對碼 5 分鐘過期：常駐 QR 每 4 分鐘自動換一張，不用守著按鈕重產生。
    _pairTimer = Timer.periodic(const Duration(minutes: 4), (_) {
      if (!_disposed && on && _server.isRunning) makePairLink();
    });
  }

  final SyncServer _server = SyncServer.instance;
  final TunnelService _tunnel = TunnelService.instance;
  Timer? _pairTimer;
  bool _disposed = false;

  bool toggling = false;
  String url = '';
  bool failed = false;
  // 多網卡時讓使用者切（宿舍乙太/熱點/虛擬網卡殘留，QR 指錯就掃了白掃）。
  List<String> ips = [];
  String ip = '';
  String pairLink = '';

  /// 配對碼產生後把最新 token 同步回 Screen 的輸入框。
  void Function(String token)? onTokenSynced;

  bool get on =>
      _server.isRunning || ConfigService.instance.config.syncServerEnabled;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _pairTimer?.cancel();
    _tunnel.removeListener(_onTunnelChanged);
    super.dispose();
  }

  Future<void> _refreshUrl() async {
    if (!_server.isRunning) {
      if (!_disposed) {
        url = '';
        _notify();
      }
      return;
    }
    final ips = await SyncServer.lanIps();
    if (_disposed) return;
    final ip = this.ip.isNotEmpty && ips.contains(this.ip)
        ? this.ip
        : (ips.isNotEmpty ? ips.first : await SyncServer.lanIp());
    this.ips = ips;
    this.ip = ip;
    url = 'http://$ip:${_server.port}';
    _notify();
  }

  void pickIp(String ip) {
    this.ip = ip;
    url = 'http://$ip:${_server.port}';
    _notify();
  }

  /// OpenCode 式配對：產生一次性連結（5 分鐘、單次有效），手機掃 QR 或貼連結兌換。
  /// 回傳錯誤訊息（null=成功或無事發生），由 Screen 顯示 SnackBar。
  String? makePairLink() {
    if (!_server.isRunning) {
      return '先打開同步開關再產生配對連結';
    }
    final code = _server.createPairCode();
    onTokenSynced?.call(ConfigService.instance.config.syncServerToken);
    // 隧道有網址時用公開網址當配對連結主機（手機在任何網路都能兌換）；
    // 兌換回應還會帶區網清單，手機之後同區網會自動改走區網直連。
    final base = _tunnel.tunnelUrl ?? url;
    if (base.isEmpty) return null;
    pairLink = '$base/auth/connect/$code';
    _notify();
    return null;
  }

  void _onTunnelChanged() {
    if (_disposed) return;
    _notify();
    // 隧道網址一到就換一張配對 QR（主機改公開網址，遠端也掃得到）。
    if (_tunnel.tunnelUrl != null && _server.isRunning) {
      makePairLink();
    }
  }

  /// 回傳錯誤訊息（null=成功），由 Screen 顯示 SnackBar。
  Future<String?> toggle(bool v) async {
    if (toggling) return null;
    toggling = true;
    failed = false;
    _notify();
    String? error;
    try {
      if (v) {
        await _server.start();
        // 一律預設遠端隧道：同步開了就自動起隧道，不用另外開關。
        _tunnel.start().catchError((_) => false);
      } else {
        await _tunnel.stop();
        await _server.stop();
      }
      ConfigService.instance.config.syncServerEnabled = v;
      await ConfigService.instance.save();
      await _refreshUrl();
      if (v && !_disposed) makePairLink();
    } catch (e) {
      if (!_disposed) {
        failed = true;
        _notify();
      }
      error = '啟動失敗：$e';
    } finally {
      if (!_disposed) {
        toggling = false;
        _notify();
      }
    }
    return error;
  }
}
