import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/crash_report.dart';

void main() {
  test('formatCrashReport 含來源／版號／例外型別／stack／時間戳', () {
    final text = CrashReporter.formatCrashReport(
      source: 'FlutterError',
      error: StateError('壞狀態'),
      stack: StackTrace.fromString('#0 boom'),
      version: '2.18.35',
      timestamp: DateTime(2026, 12, 28, 9, 5, 3),
    );
    expect(text, contains('20261228_090503'));
    expect(text, contains('v'));
    expect(text, contains('FlutterError'));
    expect(text, contains('StateError'));
    expect(text, contains('壞狀態'));
    expect(text, contains('#0 boom'));
  });

  test('prune 只留最近 5 份，lastCrashSummary 讀最新', () {
    final tmp = Directory.systemTemp.createTempSync('pa_crash_test_');
    final dir = Directory('${tmp.path}${Platform.pathSeparator}data${Platform.pathSeparator}crashes')
      ..createSync(recursive: true);
    for (var i = 1; i <= 8; i++) {
      final ts = '2026122${i}_010101';
      File('${dir.path}${Platform.pathSeparator}crash_${ts}_Zone.txt')
          .writeAsStringSync('=== CrashReport $ts | v2.18.35 | Zone ===\nStateError: #$i\n');
    }
    expect(CrashReporter.crashCount(tmp.path), 8);
    CrashReporter.prune(dir);
    expect(CrashReporter.crashCount(tmp.path), 5);
    final names = dir.listSync().map((f) => f.uri.pathSegments.last).toList()..sort();
    expect(names.first, contains('20261224'));
    expect(CrashReporter.lastCrashSummary(tmp.path), contains('20261228'));
    tmp.deleteSync(recursive: true);
  });

  test('record 在未 configure 時同步落檔（cwd fallback），不依賴 LogManager', () {
    final old = Directory.current;
    final tmp = Directory.systemTemp.createTempSync('pa_crash_record_');
    Directory.current = tmp;
    try {
      // 新建實例行為等價——使用單例但 _basePath 尚未配置（純測試環境）。
      CrashReporter.instance.record('Zone', ArgumentError('早期崩潰'), null);
      final dir = Directory('${tmp.path}${Platform.pathSeparator}data${Platform.pathSeparator}crashes');
      expect(dir.existsSync(), isTrue);
      final files = dir.listSync().whereType<File>().toList();
      expect(files.length, 1);
      expect(files.first.readAsStringSync(), contains('早期崩潰'));
      expect(files.first.uri.pathSegments.last, contains('_Zone.txt'));
    } finally {
      Directory.current = old;
      tmp.deleteSync(recursive: true);
    }
  });
}
