import 'dart:async';
import 'dart:io';
import '../version.dart';
import 'config_service.dart';
import 'fs_paths.dart';

class LogManager {
  static final LogManager _instance = LogManager._();
  static LogManager get instance => _instance;
  LogManager._();

  String? _logPath;
  int _maxFiles = 10;
  bool _enabled = false;
  // 常駐 sink：舊寫法每行 open-write-close 同步寫，高頻 log 很傷主 thread。
  IOSink? _sink;
  Timer? _flushTimer;

  void enable(String basePath, {int maxFiles = 10}) {
    _maxFiles = maxFiles;
    _enabled = true;
    final logDir =
        Directory(joinPath(joinPath(basePath, 'data'), 'logs'));
    logDir.createSync(recursive: true);
    final now = DateTime.now();
    final name = 'session_${now.year}${_p2(now.month)}${_p2(now.day)}_'
        '${_p2(now.hour)}${_p2(now.minute)}${_p2(now.second)}.log';
    final newPath = joinPath(logDir.path, name);
    // R18：重複 enable 且路徑變更（測試逐輪換暫存目錄）時，flush＋關閉
    // 舊 sink 再切新檔——否則常駐 sink 殘留寫向第一個路徑，「啟用至
    // 此目錄」的語意不成立。App 正常流程只在啟動呼叫一次，不受影響。
    final old = _sink;
    if (old != null && _logPath != null && _logPath != newPath) {
      _flushTimer?.cancel();
      _sink = null;
      old.flush().then((_) => old.close(), onError: (_) {});
    }
    _logPath = newPath;
    _cleanup(logDir.path);
    info('--- 系統啟動 v$appVersion ---');
  }

  String _p2(int n) => n.toString().padLeft(2, '0');

  void _cleanup(String dirPath) {
    try {
      final dir = Directory(dirPath);
      final files = dir.listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.log'))
          .toList()
        ..sort((a, b) => a.lastModifiedSync().compareTo(b.lastModifiedSync()));
      while (files.length >= _maxFiles) {
        files.removeAt(0).deleteSync();
      }
    } catch (_) {}
  }

  void info(String msg) => _write('INFO', msg);
  void error(String msg) => _write('ERROR', msg);

  /// 立即落盤常駐 sink（R11 測試斷言用；關閉收尾場景亦可呼叫）。
  /// 5 秒批次 flush 之外的手動 flush；無 sink＝no-op。
  Future<void> flushNow() async {
    try {
      await _sink?.flush();
    } catch (_) {}
  }

  /// 最新日誌檔路徑（診斷匯出用；手機私有目錄用檔案總管拿不到，只能用分享）。
  String? get latestLogPath {
    try {
      final p = _logPath;
      if (p != null && File(p).existsSync()) return p;
      final baseP = ConfigService.instance.config.basePath;
      var dir = Directory(joinPath(joinPath(baseP, 'data'), 'logs'));
      if (!dir.existsSync()) {
        dir = Directory(joinPath(baseP, 'logs'));
      }
      if (!dir.existsSync()) return null;
      final files = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.log'))
          .toList();
      if (files.isEmpty) return null;
      files.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
      return files.first.path;
    } catch (_) {
      return null;
    }
  }

  /// 除錯日誌：只在設定頁「debug 模式」開啟時寫檔（預設關，免得洗 log）。
  bool debugEnabled = false;
  void debug(String msg) {
    if (debugEnabled) _write('DEBUG', msg);
  }

  void _write(String level, String msg) {
    if (!_enabled || _logPath == null) return;
    try {
      _sink ??= File(_logPath!).openWrite(mode: FileMode.append);
      final now = DateTime.now();
      _sink!.writeln('[${now.hour}:${_p2(now.minute)}:${_p2(now.second)}] [$level] $msg');
      // 5s flush 一次：crash 最多丟 5 秒 log，換來不卡主 thread。
      if (_flushTimer?.isActive ?? false) return;
      _flushTimer = Timer(const Duration(seconds: 5), () async {
        try { await _sink?.flush(); } catch (_) {}
      });
    } catch (_) {}
  }
}
