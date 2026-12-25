import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/features/library/library_viewmodel.dart';
import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/services/config_service.dart';
import 'package:playlist_admin/services/history_recorder.dart';

/// R17 合成刷新基準（回歸比較用，非精確絕對值）：
/// temp 目錄造 50 歌單×40 條目＋2000 個音檔（每歌單 40 首不重複），
/// Stopwatch 量 [LibraryViewModel.refresh()] 耗時，3 次取中位數。
///
/// 斷言**只上限不斷言下限**（防 CI 機器差 flake）：中位數 <5 秒。
/// 數字同步寫進 `build/bench/perf_baseline_refresh.json`（build/ 已
/// gitignore），`tools/bench.ps1` 讀它印表；寫檔失敗不影響測試判定。
///
/// 紅線：refresh() 尾端會呼叫 HistoryRecorder.record()——注入
/// [HistoryRecorder.testPath] 指向 temp，**絕不**把合成快照寫進
/// 真實 AppData 的 history.json。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('合成刷新基準：50 歌單×40 條目 refresh() 中位數 <5 秒', () async {
    final tmp =
        await Directory.systemTemp.createTemp('pa_perf_baseline_');
    addTearDown(() async {
      HistoryRecorder.testPath = null;
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    });

    // ── 造合成資料：library/tracks 2000 檔＋library/playlists 50 張 m3u8 ──
    const plCount = 50;
    const perPl = 40;
    final tracksDir = Directory('${tmp.path}\\library\\tracks');
    final plDir = Directory('${tmp.path}\\library\\playlists');
    await tracksDir.create(recursive: true);
    await plDir.create(recursive: true);
    for (var p = 0; p < plCount; p++) {
      final buf = StringBuffer();
      for (var s = 0; s < perPl; s++) {
        final stem = '合成歌曲 ${p * perPl + s} - 藝人${p}';
        final f = File('${tracksDir.path}\\$stem.mp3');
        // 內容只要存在即可：refresh 只讀檔名/stat/length，不解碼音訊。
        await f.writeAsBytes(List.filled(64, 0), flush: true);
        buf.writeln(stem);
      }
      await File('${plDir.path}\\基準歌單${p.toString().padLeft(2, '0')}.m3u8')
          .writeAsString(buf.toString(), flush: true);
    }

    // HistoryRecorder 先指到 temp（構造 VM 前設好：建構子就會觸發首次
    // refresh → record()）。
    HistoryRecorder.testPath = '${tmp.path}\\history.json';
    ConfigService.instance.config = AppConfig(basePath: tmp.path);

    final vm = LibraryViewModel();
    addTearDown(vm.dispose);

    // 建構子已觸發首次 refresh（未計時，充當暖身）；等它收斂。
    final settle = Stopwatch()..start();
    while (vm.loading && settle.elapsed < const Duration(seconds: 30)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(vm.playlists.length, plCount,
        reason: '合成庫應掃到 50 張歌單（實得 ${vm.playlists.length}）');

    // ── 計時 3 次取中位數 ──
    final runs = <int>[];
    for (var i = 0; i < 3; i++) {
      final sw = Stopwatch()..start();
      await vm.refresh();
      runs.add(sw.elapsedMilliseconds);
    }
    runs.sort();
    final median = runs[1];

    // 數字落地（build/ 已 gitignore；失敗不影響判定）。
    try {
      final outDir = Directory('build${Platform.pathSeparator}bench');
      await outDir.create(recursive: true);
      await File(
              '${outDir.path}${Platform.pathSeparator}perf_baseline_refresh.json')
          .writeAsString(const JsonEncoder.withIndent('  ')
              .convert({
        'date': DateTime.now().toIso8601String(),
        'dataset': '$plCount 歌單×$perPl 條目，2000 音檔',
        'runs_ms': runs,
        'median_ms': median,
      }));
    } catch (_) {}

    // ignore: avoid_print
    print('[bench] 合成刷新 runs=${runs.join('/')}ms median=${median}ms');
    expect(median, lessThan(5000),
        reason: '50×40 合成刷新中位數應 <5 秒（實測 ${median}ms）');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
