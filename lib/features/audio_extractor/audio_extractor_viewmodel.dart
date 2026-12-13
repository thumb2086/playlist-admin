import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import '../../services/audio_extractor.dart';

/// 音軌抽取頁面狀態（Phase 4）：profile/config、掃描清單與選取、批次抽取進度與日誌。
/// FilePicker 對話框與 SnackBar 留 Screen（applyPickedSource/Out 接受結果、
/// start 回傳要顯示的訊息）；日誌捲動經 onLogsFlushed 回呼交還 Screen。
class AudioExtractorViewModel extends ChangeNotifier {
  AudioExtractorViewModel() {
    profile = AudioExtractorStore.activeProfile();
    cfg = AudioExtractorStore.loadConfig(profile);
    if (cfg.sourceDir.isNotEmpty && Directory(cfg.sourceDir).existsSync()) {
      _tryCacheAsync();
    }
  }

  String profile = 'default';
  AudioExtractorConfig cfg = AudioExtractorStore.loadConfig();
  List<VideoFile> files = [];
  final Set<int> sel = {};
  bool scanning = false, running = false, cancel = false;
  int done = 0, total = 1;
  final List<String> logs = [];
  // onLog 高頻（deepFilter 進度行）：300ms 批量 flush，否則 setState 風暴卡 UI。
  final _logPending = <String>[];
  Timer? _logFlushTimer;
  bool _disposed = false;

  /// 日誌 flush 後通知 Screen 捲動（ScrollController 歸 Screen）。
  void Function()? onLogsFlushed;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _logFlushTimer?.cancel();
    super.dispose();
  }

  void _pushLog(String l) {
    _logPending.add(l);
    if (_logFlushTimer?.isActive ?? false) return;
    _logFlushTimer = Timer(const Duration(milliseconds: 300), () {
      if (_disposed) {
        _logPending.clear();
        return;
      }
      logs.addAll(_logPending);
      _logPending.clear();
      if (logs.length > 1000) logs.removeRange(0, logs.length - 1000);
      _notify();
      onLogsFlushed?.call();
    });
  }

  void switchProfile(String name) {
    if (name == profile) return;
    AudioExtractorStore.setActiveProfile(name);
    profile = name;
    cfg = AudioExtractorStore.loadConfig(name);
    files = [];
    sel.clear();
    logs.clear();
    _notify();
    if (cfg.sourceDir.isNotEmpty && Directory(cfg.sourceDir).existsSync()) {
      _tryCacheAsync();
    }
  }

  // async 載入：舊同步版在 initState 逐檔 stat，大目錄凍結首幀。
  Future<void> _tryCacheAsync() async {
    final cached = await AudioExtractorStore.loadCacheAsync(cfg.sourceDir);
    if (_disposed) return;
    if (cached != null) {
      files = cached;
      final thr = cfg.silenceThreshold;
      for (int i = 0; i < files.length; i++) {
        if (files[i].tracks.any((t) => t.bitRate <= 0 || t.bitRate >= thr)) {
          sel.add(i);
        }
      }
    } else {
      // 換目錄無快取：清空舊清單，避免 _start 抽到舊資料夾的檔案
      files = [];
      sel.clear();
    }
    _notify();
  }

  void applyPickedSource(String d) {
    cfg.sourceDir = d;
    cfg.outputDir = p.join(d, 'extracted_audio');
    AudioExtractorStore.saveConfig(cfg, profile);
    _tryCacheAsync();
  }

  Future<void> scan() async {
    if (scanning) return;
    final targetDir = cfg.sourceDir;
    scanning = true;
    files = [];
    sel.clear();
    _notify();
    try {
      const exts = {'.mp4', '.mov', '.mkv', '.avi', '.m4v', '.ts', '.webm'};
      final paths = (await Directory(targetDir)
              .list()
              .where((e) =>
                  e is File &&
                  exts.contains(p.extension(e.path).toLowerCase()))
              .map((e) => e.path)
              .toList())
        ..sort();
      final files = <VideoFile>[];
      for (int i = 0; i < paths.length; i++) {
        final f = await AudioExtractorEngine.probe(paths[i]);
        if (f != null) files.add(f);
      }
      AudioExtractorStore.saveCache(targetDir, files);
      if (_disposed) return;
      // 掃描期間可能切換設定檔/目錄：只採用「仍是當前目錄」的結果
      if (targetDir != cfg.sourceDir) return;
      this.files = files;
      final thr = cfg.silenceThreshold;
      for (int i = 0; i < files.length; i++) {
        if (files[i].tracks.any((t) => t.bitRate <= 0 || t.bitRate >= thr)) {
          sel.add(i);
        }
      }
      _notify();
    } catch (_) {
      _notify();
    } finally {
      if (!_disposed) {
        scanning = false;
        _notify();
      }
    }
  }

  void selAll() {
    sel.addAll(List.generate(files.length, (i) => i));
    _notify();
  }

  void selNone() {
    sel.clear();
    _notify();
  }

  void selN(int n) {
    sel.clear();
    for (int i = 0; i < files.length; i++) {
      if (files[i].trackCount == n) sel.add(i);
    }
    _notify();
  }

  void toggleSel(int i, bool selected) {
    if (selected) {
      sel.add(i);
    } else {
      sel.remove(i);
    }
    _notify();
  }

  void applyPickedOut(String d) {
    cfg.outputDir = d;
    AudioExtractorStore.saveConfig(cfg, profile);
    _notify();
  }

  void cancelRun() {
    cancel = true;
    _notify();
  }

  /// 回傳要顯示的 SnackBar 訊息（null=不顯示）。
  Future<String?> start() async {
    if (sel.isEmpty) {
      return '沒有選取檔案';
    }
    done = 0;
    total = 0;
    logs.clear();
    final thr = cfg.silenceThreshold;
    for (final i in sel) {
      total += files[i]
          .tracks
          .where((t) => t.bitRate <= 0 || t.bitRate >= thr)
          .length;
    }
    if (total == 0) total = 1;
    running = true;
    cancel = false;
    _notify();
    final jobs =
        <({String src, int trackId, int sampleRate, String trackName, bool denoise})>[];
    for (final i in sel) {
      final f = files[i];
      final tks =
          f.tracks.where((t) => t.bitRate <= 0 || t.bitRate >= thr).toList();
      if (tks.isEmpty) continue;
      for (final t in tks) {
        jobs.add((
          src: f.path,
          trackId: t.index,
          sampleRate: t.sampleRate,
          trackName: cfg.trackNames[t.index] ?? '',
          denoise: cfg.denoiseTracks.contains(t.index),
        ));
      }
    }
    await AudioExtractorEngine.runParallel(
      jobs: jobs,
      cfg: cfg,
      onLog: _pushLog,
      onProgress: () {
        done++;
        _notify();
      },
      canceled: () => cancel,
    );
    if (_disposed) return null;
    running = false;
    _notify();
    return cancel ? '已取消（完成 $done tracks）' : '完成 $done tracks';
  }
}
