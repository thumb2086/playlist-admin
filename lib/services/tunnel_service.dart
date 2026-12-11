import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'config_service.dart';
import 'sync_server.dart';

/// OpenTunnel 遠端隧道（桌面版）：啟動同目錄的 playlist-admin-tunnel.exe
/// 橋接程序，把公開 https 網址轉到本機同步伺服器 127.0.0.1:<port>。
///
/// 橋接程序就是官方 @opentunnel/client SDK 編成的單一 exe（見
/// tools/opentunnel-sidecar），與 OpenCode 手機版那條隧道是不同
/// profile、互不干擾。stdin 管道保持開啟：主程式結束時管道關閉，
/// 橋接程序會自行收尾，不留孤兒程序。檔案不存在（未打包的開發版）
/// 時 start() 回 false，區網同步不受影響。
class TunnelService extends ChangeNotifier {
  static final TunnelService instance = TunnelService._();
  TunnelService._();

  Process? _proc;
  String? _url;
  bool _starting = false;

  bool get isRunning => _proc != null;
  bool get isStarting => _starting;
  String? get tunnelUrl => _url;

  File get _sidecarFile {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    return File(
        '$exeDir${Platform.pathSeparator}playlist-admin-tunnel.exe');
  }

  bool get sidecarAvailable => _sidecarFile.existsSync();

  Future<bool> start() async {
    if (_proc != null || _starting) return _proc != null;
    if (!sidecarAvailable) return false;
    _starting = true;
    notifyListeners();
    try {
      _proc = await Process.start(
        _sidecarFile.path,
        const [],
        workingDirectory: _sidecarFile.parent.path,
        environment: {
          ...Platform.environment,
          'PA_SYNC_PORT': '${SyncServer.httpPortBase}',
        },
        includeParentEnvironment: true,
      );
    } catch (_) {
      _proc = null;
      _starting = false;
      notifyListeners();
      return false;
    }
    final proc = _proc!;
    proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      if (line.startsWith('TUNNEL_URL=')) {
        _url = line.substring('TUNNEL_URL='.length).trim();
        _starting = false;
        // 寫進設定：伺服器配對回應會把它回給手機（手機之後自動選路要用）。
        try {
          ConfigService.instance.config.syncRemoteUrl = _url!;
          ConfigService.instance.save();
        } catch (_) {}
        notifyListeners();
      }
    });
    proc.stderr.transform(utf8.decoder).listen((_) {});
    proc.exitCode.then((_) {
      if (identical(_proc, proc)) {
        _proc = null;
        _url = null;
        _starting = false;
        try {
          if (ConfigService.instance.config.syncRemoteUrl.isNotEmpty) {
            ConfigService.instance.config.syncRemoteUrl = '';
            ConfigService.instance.save();
          }
        } catch (_) {}
        notifyListeners();
      }
    });
    return true;
  }

  Future<void> stop() async {
    final p = _proc;
    _proc = null;
    _url = null;
    _starting = false;
    notifyListeners();
    if (p != null) {
      try {
        p.stdin.close();
      } catch (_) {}
      p.kill(ProcessSignal.sigterm);
    }
  }
}
