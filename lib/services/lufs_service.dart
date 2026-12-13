import 'dart:async';
import 'dart:math' as math;
import 'dart:convert';
import 'dart:io';
import 'config_service.dart';
import 'file_lock.dart';
import 'process_runner.dart';

/// 一首歌的響度分析結果（integrated LUFS + true peak；peak 未知=null 不 boost）。
class LoudnessAnalysis {
  final double integratedLufs;
  final double? peakDb;
  const LoudnessAnalysis(this.integratedLufs, this.peakDb);
}

class LufsService {
  static final LufsService _instance = LufsService._();
  static LufsService get instance => _instance;
  LufsService._();

  String get _cacheDir => ConfigService.instance.config.basePath;
  String _cacheFile(String fmt) => '$_cacheDir\\data\\${fmt}_lufs_cache.json';

  Future<Map<String, double>> _load(String fmt) async {
    return _withCacheLock(fmt, () async {
      try {
        var f = File(_cacheFile(fmt));
        if (!f.existsSync()) {
          final old = File('$_cacheDir\\${fmt}_lufs_cache.json');
          if (!old.existsSync()) return {};
          f = old;
        }
        final json = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        final result = <String, double>{};
        for (final e in json.entries) {
          // Normalize cache keys: resolve ../ or ..\\ in paths.
          final key = e.key.replaceAll('\\', '/').contains('..')
              ? _normalizeCacheKey(e.key) : e.key;
          result[key] = (e.value as num).toDouble();
        }
        return result;
      } catch (_) { return {}; }
    });
  }

  static String _normalizeCacheKey(String path) {
    try {
      final f = File(path);
      return f.absolute.path;
    } catch (_) { return path; }
  }

  /// Simple file-based lock for cache operations
  Future<T> _withCacheLock<T>(String fmt, Future<T> Function() action) {
    final lockFile = File('$_cacheDir\\data\\${fmt}_lufs_cache.lock');
    return FileLock.withLock(lockFile, action);
  }

  Future<void> _save(String fmt, Map<String, double> cache) async {
    // Use lock for thread-safe cache writes
    await _withCacheLock(fmt, () async {
      try {
        await File(_cacheFile(fmt)).parent.create(recursive: true);
        await File(_cacheFile(fmt)).writeAsString(jsonEncode(cache), flush: true);
      } catch (_) {}
    });
  }

  Future<int> cachedCount(String fmt) async => (await _load(fmt)).length;

  String? _ffmpegPath;

  Future<String> _resolveFfmpeg() async {
    if (_ffmpegPath != null) return _ffmpegPath!;
    _ffmpegPath = ConfigService.instance.config.resolvedFfmpegPath;
    return _ffmpegPath!;
  }

  /// Resolve a playlist entry path to an absolute file path.
  String? _resolvePlaylistPath(String entry, String playlistsPath, String basePath, String libraryPath) {
    String decodePath(String s) {
      try { return Uri.decodeComponent(s); } catch (_) { return s; }
    }
    entry = decodePath(entry);
    if (entry.isEmpty) return null;
    if (!entry.contains('.') && !entry.contains('\\') && !entry.contains('/')) return null;

    // Try resolving against playlists directory (handles ../music/ relative paths).
    final resolved = '$playlistsPath\\$entry';
    if (File(resolved).existsSync()) {
      // Normalize to absolute path (remove ..) so ffmpeg works correctly.
      try {
        return File(resolved).resolveSymbolicLinksSync();
      } catch (_) {
        return File(resolved).absolute.path;
      }
    }

    if (File(entry).existsSync()) {
      try { return File(entry).resolveSymbolicLinksSync(); } catch (_) { return File(entry).absolute.path; }
    }

    final fname = File(entry).uri.pathSegments.last;
    for (final base in [basePath, libraryPath, playlistsPath]) {
      final candidate = '$base\\$fname';
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  /// Collect all MP3 file paths referenced in non-internal playlist m3u8 files.
  Future<Set<String>> getPlaylistMp3Files(String playlistsPath, String basePath, String libraryPath) async {
    final plDir = Directory(playlistsPath);
    if (!await plDir.exists()) return {};

    final mp3Files = <String>{};
    await for (final e in plDir.list()) {
      if (e is! File) continue;
      final low = e.path.toLowerCase();
      if (!low.endsWith('.m3u8') && !low.endsWith('.m3u')) continue;
      if (_isInternalPlaylist(e.path)) continue;

      try {
        final content = await e.readAsString(encoding: utf8);
        for (final line in content.split('\n')) {
          final trimmed = line.trim();
          if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
          if (!trimmed.contains('.mp3') && !trimmed.contains('.m4a') && !trimmed.contains('.flac')) continue;
          final resolved = _resolvePlaylistPath(trimmed, playlistsPath, basePath, libraryPath);
          if (resolved != null && resolved.toLowerCase().endsWith('.mp3')) {
            mp3Files.add(resolved);
          }
        }
      } catch (_) {}
    }
    return mp3Files;
  }

  static bool _isInternalPlaylist(String path) {
    final name = File(path).uri.pathSegments.last.toLowerCase();
    if (name.contains('_removed songs') || name.contains('_unsorted') || name.contains('single tracks') || name.contains('_favorites')) return true;
    return false;
  }

  /// 量測歌單 MP3 響度寫入分析快取（**不重編檔案**）。
  /// Spotube 式：統一響度在播放時套增益，管線只預熱快取；
  /// 舊 mp3_lufs_cache 有值先遷移 seed（peak 未知，播放時懶補）。
  Future<void> measureAndNormalizePlaylistMp3s({
    required void Function(String log) onLog,
    void Function(int done, int total)? onProgress,
    int concurrency = 4,
    double tolerance = 2.0,
    bool Function()? isCancelled,
  }) async {
    final config = ConfigService.instance.config;
    final lib = config.libraryPath;
    final plPath = config.playlistsPath;
    final base = config.basePath;

    if (lib.isEmpty || plPath.isEmpty) {
      onLog('Library or Playlists path not configured');
      return;
    }

    onLog('掃描歌單中的 MP3 檔案…');
    final playlistFiles = await getPlaylistMp3Files(plPath, base, lib);
    if (playlistFiles.isEmpty) {
      onLog('歌單中沒有 MP3 檔案');
      return;
    }
    onLog('歌單內共 ${playlistFiles.length} 個 MP3');

    final cache = await _loadAnalysis();
    final legacy = await _load('mp3');
    var seeded = 0;
    for (final path in playlistFiles) {
      if (!cache.containsKey(path) && legacy.containsKey(path)) {
        try {
          final st = await File(path).stat();
          cache[path] = {
            's': st.size,
            'm': st.modified.millisecondsSinceEpoch,
            'i': legacy[path],
            'p': null,
          };
          seeded++;
        } catch (_) {}
      }
    }
    if (seeded > 0) _analysisDirty = true;

    final toMeasure = playlistFiles.where((path) {
      final e = cache[path];
      return e == null || (e['i'] as num?) == null;
    }).toList();
    final already = playlistFiles.length - toMeasure.length;
    if (toMeasure.isEmpty) {
      await saveAnalysisCache();
      onLog('所有歌單 MP3 已完成響度分析 (已有 $already 檔)；播放時套用增益，不改檔案');
      return;
    }

    onLog('需量測響度: ${toMeasure.length} 檔 ($already 檔已有分析${seeded > 0 ? '，含舊快取遷移 $seeded 檔' : ''})；播放時套用增益，不改檔案');
    int done = 0;
    int total = toMeasure.length;
    int lastSave = 0;

    for (int i = 0; i < total; i += concurrency) {
      if (isCancelled?.call() ?? false) break;
      final batch = toMeasure.skip(i).take(concurrency).toList();
      await Future.wait(batch.map((path) async {
        final r = await _measureFull(path);
        if (r == null) return;
        try {
          final st = await File(path).stat();
          cache[path] = {
            's': st.size,
            'm': st.modified.millisecondsSinceEpoch,
            'i': r.integratedLufs,
            'p': r.peakDb,
          };
          _analysisDirty = true;
        } catch (_) {}
      }));
      if (isCancelled?.call() ?? false) break;
      done += batch.length;
      onProgress?.call(done, total);
      if (done - lastSave >= 25) {
        await saveAnalysisCache();
        lastSave = done;
        onLog('  進度: $done/$total');
      }
    }

    await saveAnalysisCache();
    if (isCancelled?.call() ?? false) {
      onLog('響度量測已取消（已處理 $done 檔）');
    } else {
      onLog('完成: $done 檔已量測（播放時套用增益，不改檔案）');
    }
  }

  // ── 響度分析快取（Spotube 式播放增益）──────────────────
  // 只存 integrated LUFS + true peak，鍵以 path+size+mtime 驗證；
  // 播放時換歌瞬間套增益，未量測用中位數 fallback 且不 boost。
  Map<String, Map<String, dynamic>>? _analysisCache;
  final Map<String, Future<void>> _analysisInFlight = {};
  Future<void> _analyzeTail = Future<void>.value();
  bool _analysisDirty = false;
  Timer? _analysisSaveTimer;

  String get _analysisCacheFile => '$_cacheDir\\data\\loudness_cache.json';

  Future<Map<String, Map<String, dynamic>>> _loadAnalysis() async {
    if (_analysisCache != null) return _analysisCache!;
    try {
      final f = File(_analysisCacheFile);
      if (await f.exists()) {
        final decoded =
            jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        _analysisCache = decoded.map(
            (k, v) => MapEntry(k, (v as Map).cast<String, dynamic>()));
        return _analysisCache!;
      }
    } catch (_) {}
    _analysisCache = {};
    return _analysisCache!;
  }

  /// 預載分析快取（App 啟動時呼叫，讓第一首歌就套得到已量測增益）。
  Future<void> preloadAnalysis() async {
    await _loadAnalysis();
  }

  /// 同步查快取（需已 preload；路徑/大小/mtime 不一致回 null）。
  LoudnessAnalysis? cachedAnalysis(String path) {
    final cache = _analysisCache;
    if (cache == null) return null;
    final e = cache[path];
    if (e == null) return null;
    try {
      final st = File(path).statSync();
      if (e['s'] != st.size ||
          e['m'] != st.modified.millisecondsSinceEpoch) {
        return null;
      }
      final i = (e['i'] as num?)?.toDouble();
      if (i == null) return null;
      return LoudnessAnalysis(i, (e['p'] as num?)?.toDouble());
    } catch (_) {
      return null;
    }
  }

  List<double> recentLufsValues() {
    final cache = _analysisCache;
    if (cache == null) return const [];
    return cache.values
        .map((e) => (e['i'] as num?)?.toDouble())
        .whereType<double>()
        .toList();
  }

  /// 懶量測（播放時用）：串行排隊只量一次；已有完整分析（含 peak）直接跳過。
  Future<void> ensureAnalyzed(String path) {
    final flying = _analysisInFlight[path];
    if (flying != null) return flying;
    if (cachedAnalysis(path)?.peakDb != null) return Future<void>.value();
    final task = _analyzeTail = _analyzeTail.then((_) async {
      try {
        await _loadAnalysis();
        if (cachedAnalysis(path)?.peakDb != null) return;
        final r = await _measureFull(path);
        if (r == null) return;
        final cache = await _loadAnalysis();
        final st = File(path).statSync();
        cache[path] = {
          's': st.size,
          'm': st.modified.millisecondsSinceEpoch,
          'i': r.integratedLufs,
          'p': r.peakDb,
        };
        _analysisDirty = true;
        _scheduleAnalysisSave();
      } catch (_) {}
    });
    _analysisInFlight[path] = task;
    task.whenComplete(() => _analysisInFlight.remove(path));
    return task;
  }

  void _scheduleAnalysisSave() {
    _analysisSaveTimer?.cancel();
    _analysisSaveTimer = Timer(const Duration(seconds: 2), () {
      saveAnalysisCache();
    });
  }

  Future<void> saveAnalysisCache() async {
    if (!_analysisDirty) return;
    _analysisDirty = false;
    try {
      final cache = await _loadAnalysis();
      cache.removeWhere((k, v) => !File(k).existsSync());
      await File(_analysisCacheFile).parent.create(recursive: true);
      final tmp = File('$_analysisCacheFile.tmp');
      await tmp.writeAsString(jsonEncode(cache));
      await tmp.rename(_analysisCacheFile);
    } catch (_) {}
  }

  /// 一次量測 integrated LUFS + true peak（loudnorm JSON 第一遍，不重編）。
  Future<LoudnessAnalysis?> _measureFull(String path) async {
    try {
      final ffmpeg = await _resolveFfmpeg();
      final proc = await Process.start(ffmpeg, [
        '-hide_banner',
        '-nostats',
        '-i',
        path,
        '-af',
        'loudnorm=print_format=json',
        '-f',
        'null',
        '-',
      ]);
      final result = await _runWithCancel(proc, null,
          timeout: const Duration(minutes: 2));
      if (result == null || result.exitCode != 0) return null;
      final stderr = result.stderr as String? ?? '';
      // loudnorm JSON 之後還有 muxing 輸出行，必須截到最後一個 } 為止，
      // 否則 jsonDecode 會因尾巴垃圾失敗（實測全量測回 null、快取永遠空）。
      final start = stderr.indexOf('{');
      final end = stderr.lastIndexOf('}');
      if (start < 0 || end <= start) return null;
      final data = jsonDecode(stderr.substring(start, end + 1))
          as Map<String, dynamic>;
      // loudnorm JSON 的數值是字串（"-21.75"），不能直接 as num。
      final i = double.tryParse('${data['input_i']}');
      if (i == null || !i.isFinite) return null;
      return LoudnessAnalysis(i, double.tryParse('${data['input_tp']}'));
    } catch (_) {
      return null;
    }
  }

  static double? targetLufsForMode(String mode) => switch (mode) {
        'off' => null,
        'quiet' => -23.0,
        'loud' => -11.0,
        _ => -14.0,
      };

  /// 增益（dB）：cut 不受 peak 限制；boost 不超過 -1 dBFS peak 天花板。
  static double normalizationGainDb(
      double? integratedLufs, double? peakDb, double targetLufs) {
    if (integratedLufs == null || !integratedLufs.isFinite) return 0;
    final wanted = (targetLufs - integratedLufs).clamp(-24.0, 12.0).toDouble();
    if (wanted <= 0) return wanted;
    final headroom =
        (peakDb != null && peakDb.isFinite) ? (-1.0 - peakDb) : 0.0;
    final h = headroom < 0 ? 0.0 : headroom;
    return wanted < h ? wanted : h;
  }

  /// 未量測曲目的 fallback 增益：最近量測中位數（不足 5 筆用 -9 LUFS 補齊），只減不增。
  static double fallbackGainDb(List<double> recentLufs, double targetLufs) {
    final finite = recentLufs.where((v) => v.isFinite).toList();
    final values = finite.length >= 5
        ? (List<double>.from(finite)..sort())
        : (List<double>.from(finite)
          ..addAll(List.filled(5 - finite.length, -9.0))
          ..sort());
    final median = values[values.length ~/ 2];
    return (targetLufs - median).clamp(-24.0, 0.0).toDouble();
  }

  static double dbToGain(double db) => math.pow(10.0, db / 20.0).toDouble();

  /// Run a process while polling for cancellation; returns null if cancelled.
  /// [timeout] 到期時強制結束行程並回 exit code -2（呼叫端既有的失敗檢查會接住）。
  Future<ProcessResult?> _runWithCancel(Process proc, bool Function()? isCancelled,
      {Duration timeout = const Duration(minutes: 15)}) async {
    final stderrBuf = <int>[];
    final outBuf = <int>[];
    final stderrDone = Completer<void>();
    final stdoutDone = Completer<void>();
    proc.stderr.listen(stderrBuf.addAll, onDone: stderrDone.complete, onError: (_) {
      if (!stderrDone.isCompleted) stderrDone.complete();
    });
    proc.stdout.listen(outBuf.addAll, onDone: stdoutDone.complete, onError: (_) {
      if (!stdoutDone.isCompleted) stdoutDone.complete();
    });
    final deadline = DateTime.now().add(timeout);
    while (true) {
      if (isCancelled?.call() ?? false) {
        proc.kill(ProcessSignal.sigkill);
        return null;
      }
      if (DateTime.now().isAfter(deadline)) {
        proc.kill(ProcessSignal.sigkill);
        return ProcessResult(proc.pid, -2,
            String.fromCharCodes(outBuf), String.fromCharCodes(stderrBuf));
      }
      final exited = await proc.exitCode.timeout(
        const Duration(milliseconds: 250),
        onTimeout: () => -1,
      );
      if (exited != -1) {
        // exitCode 完成時 stream 尾巴可能還沒送達（loudnorm JSON 在 stderr 最末段，
        // 競態會吃掉 JSON 導致解析失敗、全量測回 null）；等兩條 stream 收完再回傳。
        await Future.wait([stderrDone.future, stdoutDone.future])
            .timeout(const Duration(seconds: 2), onTimeout: () => const []);
        return ProcessResult(proc.pid, exited,
            String.fromCharCodes(outBuf), String.fromCharCodes(stderrBuf));
      }
    }
  }

  /// Measure and cache an M4A file's LUFS.
  /// MP3 cache is intentionally NOT written here: conversion already applies
  /// loudnorm to -14, and Step 6 (Measure LUFS) records real values when it
  /// normalizes playlist MP3s.
  Future<void> cacheConversionLufs(String m4aPath, String mp3Path,
      {bool Function()? isCancelled}) async {
    final m4aCache = await _load('m4a');
    if (!m4aCache.containsKey(m4aPath)) {
      await _measureOne(m4aPath, m4aCache, (v) { m4aCache[m4aPath] = v; },
          isCancelled: isCancelled);
      _save('m4a', m4aCache);
    }
  }

  /// Cache the M4A LUFS value already measured by loudnorm during conversion.
  /// No extra ffmpeg scan. Falls back to a full measurement if null.
  void cacheConversionLufsFast(String m4aPath, String mp3Path, double? lufs) async {
    final m4aCache = await _load('m4a');
    if (!m4aCache.containsKey(m4aPath) && lufs != null) {
      m4aCache[m4aPath] = lufs;
      _save('m4a', m4aCache);
    }
  }

  /// Delete the mp3 LUFS cache to force a fresh measurement.
  void clearMp3Cache() {
    try { File(_cacheFile('mp3')).deleteSync(); } catch (_) {}
  }

  /// Legacy: measure all files of given format (for completeness).
  Future<void> measureFormat(String fmt, {
    required void Function(String log) onLog,
    void Function(int done, int total)? onProgress,
    int concurrency = 8,
  }) async {
    final lib = ConfigService.instance.config.libraryPath;
    if (lib.isEmpty) { onLog('Library path not configured'); return; }

    final cache = await _load(fmt);
    final allFiles = <String>[];
    final libDir = Directory(lib);
    if (!await libDir.exists()) { onLog('Library not found: $lib'); return; }

    await for (final e in libDir.list(recursive: true, followLinks: false)) {
      if (e is File && e.path.toLowerCase().endsWith('.$fmt')) {
        allFiles.add(e.path);
      }
    }

    final toMeasure = allFiles.where((f) => !cache.containsKey(f)).toList();
    if (toMeasure.isEmpty) {
      onLog('[$fmt] 所有 ${allFiles.length} 個檔案已快取');
      return;
    }
    onLog('[$fmt] ${allFiles.length} 個檔案，${cache.length} 已快取，需測量 ${toMeasure.length}');

    int done = 0;
    int total = toMeasure.length;
    int lastSave = 0;

    for (int i = 0; i < total; i += concurrency) {
      final batch = toMeasure.skip(i).take(concurrency).toList();
      final futures = <Future<void>>[];
      for (final path in batch) {
        futures.add(_measureOne(path, cache, (v) { cache[path] = v; }));
      }
      await Future.wait(futures);
      done += batch.length;
      onProgress?.call(done, total);

      if (done - lastSave >= 25) {
        _save(fmt, cache);
        lastSave = done;
      }
    }

    _save(fmt, cache);
    onLog('[$fmt] 測量完成，共 ${cache.length} 個檔案');
  }

  Future<void> _measureOne(String path, Map<String, double> cache,
      void Function(double) onResult, {bool Function()? isCancelled}) async {
    final ffmpeg = await _resolveFfmpeg();
    try {
      final proc = await Process.start(ffmpeg, [
        '-i', path,
        '-af', 'loudnorm=print_format=json',
        '-f', 'null', '-', '-hide_banner', '-y',
      ]);
      final result = await _runWithCancel(proc, isCancelled,
          timeout: const Duration(minutes: 5));
      if (result == null) { onResult(-14.0); return; }
      if (result.exitCode != 0) { onResult(-14.0); return; }

      final stderr = result.stderr as String? ?? '';
      final jsonStart = stderr.indexOf('{');
      final jsonEnd = stderr.lastIndexOf('}');
      if (jsonStart >= 0 && jsonEnd > jsonStart) {
        try {
          final data = jsonDecode(stderr.substring(jsonStart, jsonEnd + 1))
              as Map<String, dynamic>;
          final inputI = double.tryParse('${data['input_i']}');
          if (inputI != null) {
            onResult(inputI);
            return;
          }
        } catch (_) {}
      }
      onResult(-14.0);
    } catch (_) {
      onResult(-14.0);
    }
  }

  /// Legacy: normalize all MP3s (for completeness).
  Future<void> normalizeMp3({
    required void Function(String log) onLog,
    void Function(int done, int total)? onProgress,
    double tolerance = 2.0,
  }) async {
    final lib = ConfigService.instance.config.libraryPath;
    if (lib.isEmpty) { onLog('Library path not configured'); return; }

    final cache = await _load('mp3');
    if (cache.isEmpty) { onLog('MP3 LUFS 快取為空，跳過 normalize'); return; }

    const target = -14.0;
    final toNormalize = <String, double>{};
    for (final e in cache.entries) {
      if ((e.value - target).abs() > tolerance) {
        toNormalize[e.key] = e.value;
      }
    }

    if (toNormalize.isEmpty) {
      onLog('所有 MP3 已在 $target±$tolerance LUFS 範圍內');
      return;
    }

    onLog('Normalize ${toNormalize.length} 個偏離 $target 的 MP3...');
    final ffmpeg = await _resolveFfmpeg();
    int done = 0;
    int total = toNormalize.length;

    for (final e in toNormalize.entries) {
      final absPath = e.key;
      if (!await File(absPath).exists()) continue;

      final base = absPath.substring(0, absPath.lastIndexOf('.'));
      final tmp = '${base}_tmp.mp3';

      try {
        final result = await ProcessRunner.run(ffmpeg, [
          '-y', '-i', absPath,
          '-af', 'loudnorm=I=$target:TP=-1:LRA=7',
          '-c:a', 'libmp3lame', '-q:a', '2', tmp,
        ]);
        if (result.exitCode == 0 && await File(tmp).exists()) {
          await File(tmp).rename(absPath);
          cache[absPath] = target;
          onLog('  ✅ ${absPath.split('\\').last}  (${e.value.toStringAsFixed(1)} → $target)');
        } else {
          onLog('  ❌ ${absPath.split('\\').last} normalize 失敗');
        }
      } catch (ex) {
        onLog('  ⚠️ ${absPath.split('\\').last}: $ex');
      }

      done++;
      onProgress?.call(done, total);
      if (done % 10 == 0) _save('mp3', cache);
    }

    _save('mp3', cache);
    onLog('Normalize 完成，已處理 $done 個檔案');
  }
}
