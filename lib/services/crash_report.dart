import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;
import 'package:flutter/foundation.dart';

import '../version.dart';
import 'log_manager.dart';

/// 本地崩潰報告（對標 Spotube v6.3.0 的本地 crash report；不自動上報任何外部服務）。
///
/// 設計要點（R37 稽核抓到的真缺口）：
/// - 舊版 `FlutterError.onError`／`PlatformDispatcher.onError` 裝在
///   `bootstrapGui` 一串 await **之後** → config 載入、MediaKit、播放器
///   建構期間的早期崩潰完全沒攔截；CLI 路徑則完全沒有攔截。
/// - 現在 `CrashReporter.install()` 在 `main()` 第一行就裝三軌
///   （Zone／FlutterError／PlatformDispatcher），且**同步**寫檔到
///   `data/crashes/crash_<時間>_<來源>.txt`（即使程式隨後 io.exit 也保得住）。
/// - 早於 `ConfigService.load()` 的崩潰先落 cwd 的 `data/crashes`，
///   `configure(basePath)` 時搬進真正的資料目錄。
/// - 不收集、不傳送任何憑證或聽歌資料；只存例外型別、訊息、stack 與版號。
class CrashReporter {
  static final CrashReporter instance = CrashReporter._();
  CrashReporter._();

  static const int keepFiles = 5;

  String? _basePath;
  final List<String> _pendingLog = <String>[];

  /// 在 main() 最前面呼叫（三軌全裝；不等任何 await）。
  void install(void Function() runBody) {
    FlutterError.onError = (details) {
      record('FlutterError', details.exception, details.stack);
      FlutterError.presentError(details);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      record('PlatformDispatcher', error, stack);
      return true;
    };
    runZonedGuarded(runBody, (error, stack) {
      record('Zone', error, stack);
    });
  }

  /// 在 ConfigService 載入、LogManager.enable 之後呼叫。
  void configure(String basePath) {
    _basePath = basePath;
    // 搬移早期崩潰（cwd fallback → 真實資料目錄）。
    final fallback = _crashDir(Directory.current.path);
    final target = _crashDir(basePath);
    if (fallback.existsSync() && fallback.path != target.path) {
      target.createSync(recursive: true);
      for (final f in fallback.listSync().whereType<File>()) {
        if (!f.uri.pathSegments.last.startsWith('crash_')) continue;
        try {
          f.copySync('${target.path}\\${f.uri.pathSegments.last}');
          f.deleteSync();
        } catch (_) {}
      }
    }
    prune(target);
    for (final line in _pendingLog) {
      LogManager.instance.error(line);
    }
    _pendingLog.clear();
  }

  /// 同步落檔＋轉送 LogManager（未 enable 前先暫存）。
  void record(String source, Object error, StackTrace? stack) {
    final text = formatCrashReport(
      source: source,
      error: error,
      stack: stack,
      version: appVersion,
      timestamp: DateTime.now(),
    );
    final dir = _crashDir(_basePath ?? Directory.current.path);
    try {
      dir.createSync(recursive: true);
      final name = 'crash_${_stamp(DateTime.now())}_$source.txt';
      File('${dir.path}\\$name').writeAsStringSync(text, encoding: utf8);
      prune(dir);
    } catch (_) {
      // 磁碟滿／唯讀绝不讓 crash handler 再炸一次。
    }
    if (_basePath != null) {
      LogManager.instance.error(text);
    } else {
      _pendingLog.add(text);
    }
  }

  /// 讀取最新一份崩潰報告的摘要（唯讀，給 doctor／設定頁顯示）。
  static String? lastCrashSummary(String basePath) {
    final dir = _crashDir(basePath);
    if (!dir.existsSync()) return null;
    final files = dir.listSync().whereType<File>()
        .where((f) => f.uri.pathSegments.last.startsWith('crash_'))
        .toList()
      ..sort((a, b) => b.uri.pathSegments.last.compareTo(a.uri.pathSegments.last));
    if (files.isEmpty) return null;
    final firstLine = files.first.readAsLinesSync(encoding: utf8).firstOrNull ?? '';
    return firstLine;
  }

  static int crashCount(String basePath) {
    final dir = _crashDir(basePath);
    if (!dir.existsSync()) return 0;
    return dir.listSync().whereType<File>()
        .where((f) => f.uri.pathSegments.last.startsWith('crash_')).length;
  }

  static String formatCrashReport({
    required String source,
    required Object error,
    StackTrace? stack,
    required String version,
    required DateTime timestamp,
  }) {
    final ts = _stamp(timestamp);
    return '=== CrashReport $ts | v$version | $source ===\n'
        '${error.runtimeType}: $error\n'
        '${stack ?? "(無 stack)"}\n';
  }

  /// 只保留最近 [keep] 份（檔名含時間戳，字典序＝時間序）。
  static void prune(Directory dir, {int keep = keepFiles}) {
    if (!dir.existsSync()) return;
    final files = dir.listSync().whereType<File>()
        .where((f) => f.uri.pathSegments.last.startsWith('crash_'))
        .toList()
      ..sort((a, b) => b.uri.pathSegments.last.compareTo(a.uri.pathSegments.last));
    for (final f in files.skip(keep)) {
      try { f.deleteSync(); } catch (_) {}
    }
  }

  static Directory _crashDir(String basePath) =>
      Directory('${basePath}${Platform.pathSeparator}data${Platform.pathSeparator}crashes');

  static String _stamp(DateTime t) =>
      '${t.year}${_p(t.month)}${_p(t.day)}_${_p(t.hour)}${_p(t.minute)}${_p(t.second)}';

  static String _p(int n) => n.toString().padLeft(2, '0');
}
