import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ffi';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart';
import 'package:ffi/ffi.dart';
import '../models/pipeline_step.dart';
import '../models/config_model.dart';
import '../services/spotify_scraper.dart';
import '../services/metadata_enricher.dart';
import '../services/snapshot_manager.dart';
import '../services/file_renamer.dart';
import '../services/playlist_parser.dart';
import '../services/artwork_embedder.dart';
import '../services/lufs_service.dart';
import '../services/lyrics_service.dart';
import '../plugins/providers/lyrics_provider.dart';
import '../services/metadata_reader.dart';
import '../services/cover_cache.dart';
import '../services/rag_service.dart';
import '../services/youtube_service.dart';
import '../services/cookie_export.dart';
import '../version.dart';
import '../services/process_runner.dart';
import '../services/fs_paths.dart';

const int maxPath = 260;

// Pipeline lock removed to allow concurrent pipeline execution.
// File-level locks (in CoverCache, LufsService, StreamServer, SnapshotManager)
// ensure thread-safe access to shared resources.

class PipelineOrchestrator {
  final AppConfig config;
  final void Function(String) onLog;
  final void Function(int current, int total, int stepIndex) onProgress;
  final PipelineState state;

  /// Decode filesystem path from Big5/CP950 to UTF-8
  /// Windows filesystem stores Chinese filenames in Big5/CP950, but Dart reads as UTF-8
    /// 用 Win32 API 取得「真正的 Unicode 長路徑」。
  ///
  /// ⚠ 每個 `calloc` 只能 free 一次。2026-11 的 bug：成功路徑裡 free 完
  /// 又在 `finally` 再 free 一次 → **double free → STATUS_HEAP_CORRUPTION
  /// (0xC0000374 / exit -1073740940)**，而且 Dart 層完全沒有錯誤訊息，
  /// 只在歌詞步驟（每檔都呼叫一次）靜默中止。現在只有 finally 負責釋放。
  String _decodeFilePath(String path) {
    try {
      final pathPtr = path.toNativeUtf16();
      final shortBuffer = calloc<Uint16>(maxPath);
      try {
        final shortResult =
            GetShortPathName(pathPtr, shortBuffer.cast<Utf16>(), maxPath);
        if (shortResult > 0 && shortResult < maxPath) {
          final shortPath =
              shortBuffer.cast<Utf16>().toDartString(length: shortResult.toInt());
          // 短名 → 長名（真正的 Unicode）。第二個 toNativeUtf16 也要釋放。
          final shortPtr = shortPath.toNativeUtf16();
          final longBuffer = calloc<Uint16>(maxPath);
          try {
            final longResult =
                GetLongPathName(shortPtr, longBuffer.cast<Utf16>(), maxPath);
            if (longResult > 0 && longResult < maxPath) {
              return longBuffer
                  .cast<Utf16>()
                  .toDartString(length: longResult.toInt());
            }
          } finally {
            free(longBuffer);
            free(shortPtr);
          }
        }
      } finally {
        free(shortBuffer);
        free(pathPtr);
      }
    } catch (_) {
      // Fallback: try to decode as Big5/CP950 manually
      try {
        return _decodeBig5(path.codeUnits);
      } catch (_) {
        return path;
      }
    }
    return path;
  }

  /// Decode bytes as Big5/CP950 encoded text
  String _decodeBig5(List<int> bytes) {
    // Simple Big5/CP950 decoding for common Chinese characters
    // This is a fallback when win32 API fails
    final buffer = StringBuffer();
    for (int i = 0; i < bytes.length; i++) {
      final byte = bytes[i];
      if (byte < 0x80) {
        // ASCII character
        buffer.writeCharCode(byte);
      } else if (i + 1 < bytes.length) {
        // Potential double-byte character
        final high = byte;
        final low = bytes[i + 1];
        final code = (high << 8) | low;
        try {
          // Try to decode as Big5
          final bytes2 = [high, low];
          const Utf8Decoder().convert(latin1.encode(
            String.fromCharCodes(bytes2)
          ));
          // This is a fallback - in practice we'd use a proper Big5 decoder
          buffer.writeCharCode(code > 0x8080 ? code : bytes[i]);
          i++; // Skip next byte
        } catch (_) {
          buffer.writeCharCode(bytes[i]);
        }
      } else {
        buffer.writeCharCode(byte);
      }
    }
    return buffer.toString();
  }

  PipelineOrchestrator({
    required this.config,
    required this.onLog,
    required this.onProgress,
    PipelineState? state,
  }) : state = state ?? PipelineState();

  /// Main entry point - runs the pipeline from a given step
  /// Concurrency-safe: uses file-level locks for shared resources
  Future<void> run({int fromStep = 0, int? toStep}) async {
    // 比照 Podcast Pipeline：時間戳 + 版本號
    final stamp = DateTime.now().toString().substring(0, 19);
    final ver = appVersion.startsWith('v') ? appVersion : 'v$appVersion';
    onLog('$stamp  playlist-admin $ver');

    final steps = <(String, double, Future<void> Function(void Function(double)))>[
      ('Scrape Spotify playlists', 20.0, _stepScrape),
      ('Download missing tracks', 30.0, _stepDownload),
      ('Build playlist M3U8 files', 10.0, _stepBuildM3u8),
      ('Organize unsorted songs', 10.0, _stepUnsorted),
      ('Enrich metadata', 10.0, _stepMetadata),
      ('Download lyrics', 10.0, _stepLyrics),
      ('Measure LUFS', 10.0, _stepMeasureLufs),
    ];
    if (config.podcastRagInMusic) {
      steps.add(('Podcast RAG index', 10.0, _stepRag));
    }

    // 篩選要跑的步驟
    final start = fromStep.clamp(0, steps.length - 1);
    final end = (toStep ?? steps.length - 1).clamp(start, steps.length - 1);
    final selectedSteps = steps.sublist(start, end + 1);

    // 執行選定的步驟。
    // onProgress 語意（v2.15.98 曾把三個參數弄反 → GUI 拿到 stepIndex 當
    // stepIndex 之外的值 → RangeError 灰畫面，這裡改回正確順序）：
    //   current = 全域進度 0..100, total = 100, stepIndex = 目前步驟索引
    final totalWeight =
        selectedSteps.fold<double>(0, (sum, s) => sum + s.$2);
    double doneWeight = 0;
    void report(int stepIndex, double progress) {
      if (totalWeight <= 0) {
        onProgress(progress.clamp(0, 100).toInt(), 100, stepIndex);
      } else {
        onProgress(
            ((progress / totalWeight) * 100).clamp(0, 100).toInt(), 100, stepIndex);
      }
    }

    for (int i = 0; i < selectedSteps.length; i++) {
      if (state.isCancelled) break;
      await state.waitIfPaused();
      if (state.isCancelled) break;
      final stepIndex = start + i;
      final (name, weight, fn) = selectedSteps[i];
      onLog('=== [$stepIndex] $name ===');
      report(stepIndex, doneWeight);
      try {
        await fn((p) {
          if (state.isCancelled) return;
          report(stepIndex, doneWeight + p / 100.0 * weight);
        });
      } catch (e) {
        onLog('Step $stepIndex ($name) failed: $e');
        rethrow;
      } finally {
        doneWeight += weight;
      }
      report(stepIndex, doneWeight);
    }
    if (state.isCancelled) {
      onLog('Pipeline cancelled.');
    } else {
      onProgress(100, 100, (start + selectedSteps.length - 1).clamp(0, steps.length - 1));
    // 修正 m3u8 殘留舊名：本輪若有改名，m3u8 步驟在改名之前建立，
    // 會留下解析不到的條目（手機同步永遠下載不到）。結尾靜默重建一次。
    final m3u8Ran = selectedSteps.any((st) => st.$1 == 'Build playlist M3U8 files');
    final laterRan = selectedSteps.any((st) =>
        st.$1 == 'Enrich metadata' || st.$1 == 'Measure LUFS');
    if (m3u8Ran && laterRan && !state.isCancelled) {
      try {
        await _stepBuildM3u8((_) {}, quiet: true);
      } catch (_) {}
    }

      onLog('Pipeline completed.');
    }
  }

  /// 步驟 1：抓取 Spotify 播放清單
  Future<void> _stepScrape(void Function(double) progress) async {
    final urls = config.urlNames.keys.toList();
    if (urls.isEmpty) {
      onLog('沒有 Spotify URL');
      progress(100); return;
    }
    await Directory(config.playlistsPath).create(recursive: true);

    final scraper = SpotifyScraper(log: onLog, playlistsPath: config.playlistsPath, libraryPath: config.libraryPath);
    // 抓取前的遠端名單：scraper 會把 config 改名，先存起來供清除殘留舊名用。
    final prevRemoteNames = config.urlNames.values.toSet();
    final plResults = await scraper.scrapeAll(urls, writeM3u8: false);

    // Snapshot: save ALL track names from scraper (not just resolved ones from m3u8).
    // processAll 一次 load+save（舊寫法每首 2 load + 1 save）
    // 遠端抓取完整時把改名後殘留的舊名 entry 一併清除（本機歌單不在名單內保留）。
    final fetchComplete = plResults.length == urls.length;
    final purgedSnapshotNames = <String>[];
    final removedMap = await SnapshotManager.processAll(plResults,
        prevRemoteNames: fetchComplete ? prevRemoteNames : null,
        purgedNames: purgedSnapshotNames);
    int totalRemoved = 0;
    for (final entry in removedMap.entries) {
      if (entry.key == '__purged__') {
        if (entry.value > 0) {
          onLog('  🧹 已清除 ${entry.value} 份已改名/已移除的遠端歌單快照');
        }
        continue;
      }
      if (entry.value > 0) {
        onLog('  ⚠️ ${entry.key}: 偵測到 ${entry.value} 首已移除歌曲');
        totalRemoved += entry.value;
      }
    }
    if (totalRemoved > 0) {
      onLog('  📋 共 $totalRemoved 首已移除歌曲被記錄');
    }

    // 清除已改名／已移除的遠端舊 m3u8（只刪 prevRemoteNames／被清掉的 snapshot
    // entry 對應的消毒檔名；本機匯入歌單、內部歌單 _Unsorted 等一律不動。
    // 抓取不完整時 fetchComplete=false，不刪任何檔案避免誤刪。）
    final clearedFiles = await SpotifyScraper.cleanupStaleRemotePlaylists(
      playlistsPath: config.playlistsPath,
      prevRemoteNames: prevRemoteNames,
      currentNames: plResults.keys.toSet(),
      extraStaleNames: purgedSnapshotNames.toSet(),
      fetchComplete: fetchComplete,
      log: onLog,
    );

    _logScrapeSummary(
      plResults: plResults,
      scraper: scraper,
      urlCount: urls.length,
      clearedFiles: clearedFiles,
      fetchComplete: fetchComplete,
    );
    progress(100);
  }

  /// Spotify 管線輸出檢查摘要：去重結果、跨歌單共用曲目（只是資訊）、舊 m3u8 清理。
  void _logScrapeSummary({
    required Map<String, List<String>> plResults,
    required SpotifyScraper scraper,
    required int urlCount,
    required List<String> clearedFiles,
    required bool fetchComplete,
  }) {
    onLog('📋 Spotify 管線輸出檢查:');
    if (!fetchComplete) {
      onLog('  ⚠️ 遠端抓取不完整（${plResults.length}/$urlCount），本次不清理舊歌單檔');
    }
    int rawTotal = 0;
    int uniqueTotal = 0;
    final dupDetails = <String>[];
    for (final entry in plResults.entries) {
      final name = entry.key;
      final uniqueCount = entry.value.length;
      final rawCount = scraper.rawTrackCounts[name] ?? uniqueCount;
      final removed = rawCount - uniqueCount;
      rawTotal += rawCount;
      uniqueTotal += uniqueCount;
      if (removed > 0) {
        dupDetails.add('      * $name: 原始 $rawCount 首 → 去重後 $uniqueCount 首（移除 $removed 首）');
      }
    }
    final distinctSongs = <String>{};
    for (final tracks in plResults.values) {
      distinctSongs.addAll(tracks);
    }
    final shared = uniqueTotal - distinctSongs.length;
    onLog('  - 歌單: ${plResults.length} 張，原始 $rawTotal 首 → 去重後 $uniqueTotal 首'
        '（移除重複 ${rawTotal - uniqueTotal} 首）');
    for (final line in dupDetails) {
      onLog(line);
    }
    onLog('  - 不同曲目: ${distinctSongs.length} 首'
        '${shared > 0 ? '（跨歌單共用 $shared 首，屬正常，不視為錯誤）' : ''}');
    onLog('  - 清除舊歌單檔: ${clearedFiles.length} 個'
        '${clearedFiles.isNotEmpty ? '（${clearedFiles.join('、')}）' : ''}');
  }

  /// 步驟 2：下載缺少的音軌
  Future<void> _stepDownload(void Function(double) progress) async {
    final musicDir = Directory(config.musicPath);
    await musicDir.create(recursive: true);

    // Load snapshot_cache.json (built by Step 1 via SnapshotManager).
    final snapFile = File(SnapshotManager.resolvePath(config.basePath));
    if (!await snapFile.exists()) {
      onLog('找不到 snapshot_cache.json，跳過下載');
      progress(100); return;
    }
    final snap = jsonDecode(await snapFile.readAsString()) as Map<String, dynamic>;
    final playlists = snap['playlists'] as Map<String, dynamic>? ?? {};

    // Collect all unique songs from playlists.
    final allSongs = <String>{};
    for (final pl in playlists.values) {
      final tracks = (pl as Map<String, dynamic>)['tracks'] as List<dynamic>? ?? [];
      for (final t in tracks) {
        allSongs.add(t as String);
      }
    }
    if (allSongs.isEmpty) {
      onLog('無歌曲需下載');
      progress(100); return;
    }
    onLog('播放清單共 ${allSongs.length} 首歌曲');
    // 診斷：cookies / yt-dlp 狀態先印，失敗時不用猜。
    final cookieDiag = CookieExport.inspect();
    final cookiesPath = YoutubeService.cookiesPathForDiag;
    final hasValidCookies =
        cookiesPath != null && cookieDiag.auth >= 3;
    if (cookiesPath == null) {
      onLog('  ⚠️ 找不到 yt_cookies.txt（桌面/文件/APPDATA），YouTube 極可能擋 bot');
    } else if (!hasValidCookies) {
      onLog('  ⚠️ yt_cookies.txt 登入 cookie 不足（${cookieDiag.auth}/${CookieExport.authCookieCount}），YouTube 會擋 bot');
    } else {
      onLog('  🍪 cookies: $cookiesPath（登入 cookie ${cookieDiag.auth}/${CookieExport.authCookieCount}）');
    }
    if (!hasValidCookies) {
      onLog('');
      onLog('  ┌──────────────────────────────────────────────────────────');
      onLog('  │ YouTube 下載需要登入 cookie，本次跳過下載以免浪費重試');
      onLog('  │ 修復方法（擇一，程式化自動取得）：');
      onLog('  │   1) playlist-admin cookie export  ← 開專用 Chrome 登入一次即自動抓取');
      onLog('  │   2) 把有效的 yt_cookies.txt 放到 桌面');
      onLog('  │ 之後重新跑音樂 Pipeline 即可');
      onLog('  └──────────────────────────────────────────────────────────');
    }
    try {
      final ver = await ProcessRunner.run('yt-dlp', ['--version'], timeout: const Duration(seconds: 15));
      final v = (ver.stdout as String? ?? '').trim().split('\n').first.trim();
      if (v.isNotEmpty) onLog('  🔧 yt-dlp $v');
    } catch (_) {}

    // Check which already exist in musicPath.
    // recursive：歌曲可能已被整理進子資料夾（未分類），不可誤判缺檔而重下。
    final existing = <String>{};
    final titleArtists = <String, Set<String>>{};
    var existingFiles = 0;
    if (await musicDir.exists()) {
      await for (final f in musicDir.list(recursive: true, followLinks: false)) {
        if (f is File) {
          final stem = File(f.path).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');
          existing.add(_normSong(stem));
          existing.add(_songKey(stem));
          final lowPath = f.path.toLowerCase();
          if (lowPath.endsWith('.mp3') ||
              lowPath.endsWith('.m4a') ||
              lowPath.endsWith('.flac')) {
            existingFiles++;
          }
          final (tc0, fa0) = _songKeyParts(stem);
          if (tc0.isNotEmpty) {
            titleArtists.putIfAbsent(tc0, () => <String>{}).add(fa0);
          }
        }
      }
    }
    // 缺檔判定：完整正規化或「標題核心＋第一歌手」任一命中即視為已有；
    // 藝人別名（Patrick Brasca vs 派偉俊）字串對不上時，長標題（>=10 字）
    // 在庫中唯一命中也算已有。變體去重後同一首只下一次。
    final missing = <String>[];
    final seenKeys = <String>{};
    for (final s in allSongs) {
      final key = _songKey(s);
      if (existing.contains(key) || existing.contains(_normSong(s))) continue;
      final (tc, _) = _songKeyParts(s);
      final artistsForTitle = titleArtists[tc];
      if (tc.length >= 10 &&
          artistsForTitle != null &&
          artistsForTitle.length == 1) {
        continue;
      }
      if (!seenKeys.add(key)) continue;
      missing.add(s);
    }
    onLog('已有 $existingFiles 首，需下載 ${missing.length} 首');

    if (missing.isEmpty) {
      onLog('所有歌曲已下載');
      progress(100); return;
    }

    // 沒有有效 cookie 時不硬跑（全部會被 bot-blocked）：跳過下載階段，
    // 修復指令已在上面印出，補好 cookie 重跑即可。
    if (!hasValidCookies) {
      onLog('  已跳過下載（${missing.length} 首缺少；補好 cookies 後重跑音樂 Pipeline 即可）');
      progress(100); return;
    }

    // Download missing songs using yt-dlp — 併發 4（Spotube DownloadManager 同款節制）。
    // 每首：搜尋評分挑選（YoutubeService）→ staging 暫存下載 → 移入庫 + 嵌封面。
    // 連續失敗退避在 worker 內（只佔用自己的 slot），連續失敗 >=10 中止派發，
    // 已派發的讓它跑完；取消同理。
    int done = 0;
    int ok = 0;
    int fail = 0;
    int consecutiveFails = 0;
    bool abortDownload = false;
    final recentResults = <bool>[]; // 滑窗：最近 25 首全敗才中止（真封鎖判定）
    // 併發數走設定（maxThreads，1–16）：預設 4；調高耗 CPU/網路但下載快。
    final downloadConcurrency = config.maxThreads.clamp(1, 16);
    final total = missing.length;
    final yt = YoutubeService.instance;

    int running = 0;
    final slotWaiters = <Completer<void>>[];
    Future<void> acquireSlot() async {
      while (running >= downloadConcurrency) {
        final c = Completer<void>();
        slotWaiters.add(c);
        await c.future;
      }
      running++;
    }

    void releaseSlot() {
      running--;
      if (slotWaiters.isNotEmpty) {
        slotWaiters.removeAt(0).complete();
      }
    }

    void noteFailure() {
      fail++;
      consecutiveFails++;
      recentResults.add(false);
      if (recentResults.length > 25) recentResults.removeAt(0);
      if (recentResults.length >= 25 &&
          !recentResults.contains(true) &&
          !abortDownload) {
        abortDownload = true;
        onLog('  🛑 最近 25 首全數下載失敗，疑似被 YouTube 封鎖，中止派發新下載（已派發的繼續完成）');
        onLog('  💡 請確認 yt_cookies.txt 存在且有效（桌面或文件夾）');
      }
    }

    void noteSuccess() {
      ok++;
      consecutiveFails = 0;
      recentResults.add(true);
      if (recentResults.length > 25) recentResults.removeAt(0);
    }

    Future<void> downloadOne(String song, int index) async {
      try {
        if (song.trim().isEmpty) {
          onLog('  ⏭️ 跳過空白歌名（playlist 項目沒有標題）');
          return;
        }
        final safeName = song.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
        final outPath = '${musicDir.path}\\$safeName.mp3';
        onLog('  [$index/$total] $song');

        String? failReason;
        try {
          onLog('    ⬇️ 搜尋+下載中…');
          final tmpPath = '${musicDir.path}\\dl_${safeName.hashCode.toRadixString(16)}.mp3';
          final savedPath = await yt.searchAndDownload(
            song,
            outputPath: tmpPath,
            onTitle: (title) { if (title != null) onLog('    ⬇️ $title'); },
            isCancelled: () => state.isCancelled,
            onError: (err) { failReason = err; },
          );
          if (savedPath != null && File(tmpPath).existsSync()) {
            if (File(outPath).existsSync()) await File(outPath).delete();
            await File(tmpPath).rename(outPath);
            // 內嵌封面（YouTube 音源無圖 + 下載本來就 -vn：不嵌就永遠沒圖）。
            final parts = ArtworkEmbedder.splitStem(
                File(outPath).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), ''));
            final art = await ArtworkEmbedder.instance.embedForFile(
              outPath, title: parts.$1, artist: parts.$2);
            if (art == ArtworkResult.embedded) onLog('    🖼️ 已嵌封面');
            onLog('    ✅ 完成');
            noteSuccess();
          } else {
            // 併發時日誌行會交錯，[N/總] 標頭與結果不一定相鄰：把歌名帶進訊息，
            // 否則看起來像「エクレアボーイ」失敗，其實是別首（實測誤讀）。
            onLog('    ❌ 下載失敗（$song）${failReason != null ? '：$failReason' : ''}');
            noteFailure();
            // 連續失敗退避（只佔自己的 slot，不拖整批）。
            if (consecutiveFails >= 3 && !abortDownload) {
              final waitSec = ((consecutiveFails - 2) * 15).clamp(0, 60);
              onLog('    ⏳ 連續失敗 $consecutiveFails 次，等待 ${waitSec}s 後繼續…');
              for (int s2 = 0; s2 < waitSec; s2++) {
                if (state.isCancelled) return;
                await state.waitIfPaused();
                if (state.isCancelled) return;
                await Future<void>.delayed(const Duration(seconds: 1));
              }
            }
          }
        } catch (e) {
          onLog('  ❌ 異常: $song → $e${failReason != null ? '（$failReason）' : ''}');
          noteFailure();
        }
      } finally {
        done++;
        progress((done / total * 100).toDouble());
      }
    }

    onLog('開始下載（併發 $downloadConcurrency）：共 $total 首');
    final tasks = <Future<void>>[];
    var dispatchIndex = 0;
    for (final song in missing) {
      if (state.isCancelled || abortDownload) break;
      await state.waitIfPaused();
      if (state.isCancelled || abortDownload) break;
      await acquireSlot();
      if (state.isCancelled || abortDownload) {
        releaseSlot();
        break;
      }
      dispatchIndex++;
      final task = downloadOne(song, dispatchIndex);
      tasks.add(task);
      task.whenComplete(releaseSlot);
    }
    await Future.wait(tasks);

    final skipped = total - done;
    final parts = ['$ok 成功', '$fail 失敗'];
    if (skipped > 0) parts.add('$skipped 跳過');
    onLog('下載完成: ${parts.join(", ")} (共 $total 首)');
    progress(100);
  }

  /// 步驟 3：建立播放清單 M3U8 檔案
  Future<void> _stepBuildM3u8(void Function(double) progress,
      {bool quiet = false}) async {
    final plDir = Directory(config.playlistsPath);
    if (!await plDir.exists()) {
      onLog('播放清單資料夾不存在');
      progress(100); return;
    }

    // Load snapshot (built by Step 1 via SnapshotManager).
    final snapFile = File(SnapshotManager.resolvePath(config.basePath));
    if (!await snapFile.exists()) {
      onLog('找不到 snapshot_cache.json，跳過 M3U8 產生');
      progress(100); return;
    }
    final snap = jsonDecode(await snapFile.readAsString()) as Map<String, dynamic>;
    final playlists = snap['playlists'] as Map<String, dynamic>? ?? {};

    if (playlists.isEmpty) {
      onLog('無歌單資料');
      progress(100); return;
    }

    // Build audio index: scan musicPath for existing files.
    // recursive：含子分類資料夾（整理後仍要能找到）。
    final musicDir = Directory(config.musicPath);
    final audioIndex = <String, String>{}; // lowerCase_stem -> full path
    // 強正規化索引：與下載步驟（_normSong/_songKey）同一套，NBSP、全形、
    // 標點、藝人寫法變體都能對上，避免改名後留下解析不到的舊名條目。
    final normIndex = <String, String>{};
    final keyIndex = <String, String>{};
    if (await musicDir.exists()) {
      await for (final f in musicDir.list(recursive: true, followLinks: false)) {
        if (f is File) {
          final low = f.path.toLowerCase();
          if (low.endsWith('.mp3') || low.endsWith('.m4a') || low.endsWith('.flac') || low.endsWith('.wav')) {
            final stem = File(f.path).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');
            audioIndex[stem.toLowerCase()] = f.path;
            normIndex.putIfAbsent(_normSong(stem), () => f.path);
            keyIndex.putIfAbsent(_songKey(stem), () => f.path);
          }
        }
      }
    }

    await Directory(config.playlistsPath).create(recursive: true);
    int totalPl = playlists.length;
    int idx = 0;
    int totalResolved = 0;
    int totalTracks = 0;

    // 歌單名消毒（Windows 非法字元 → _，撞名加 _2/_3 並警告），
    // 與 SpotifyScraper 寫檔用同一套規則，絕不把原始名直接拼進路徑
    // （含 `:` 會變 NTFS ADS，主檔變 0 bytes）。
    final safeNames = SpotifyScraper.resolveSafePlaylistNames(
      playlists.keys,
      log: quiet ? null : onLog,
    );

    for (final entry in playlists.entries) {
      idx++;
      if (state.isCancelled) break;
      await state.waitIfPaused();
      if (state.isCancelled) break;

      final plName = entry.key;
      final plData = entry.value as Map<String, dynamic>;
      final tracks = (plData['tracks'] as List<dynamic>?)?.cast<String>() ?? [];
      if (tracks.isEmpty) continue;

      final safeName = safeNames[plName] ?? SpotifyScraper.safePlaylistName(plName);
      final m3uPath = joinPath(config.playlistsPath, '$safeName.m3u8');
      final absPl = Directory(m3uPath).parent.absolute.path;

      final buffer = StringBuffer('#EXTM3U\n');
      int resolved = 0;

      for (final t in tracks) {
        final match = audioIndex[t.toLowerCase()] ??
            normIndex[_normSong(t)] ??
            keyIndex[_songKey(t)];
        if (match != null) {
          final localName = File(match).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');
          buffer.writeln('#EXTINF:-1,$localName');
          final absPath = File(match).absolute.path;
          String relPath;
          try { relPath = _relativePath(absPath, absPl); } catch (_) { relPath = match; }
          buffer.writeln(relPath);
          resolved++;
        }
        // Skip tracks not on disk (prune effect)
      }

      await File(m3uPath).writeAsString(buffer.toString(), flush: true);

      totalResolved += resolved;
      totalTracks += tracks.length;
      if (!quiet) {
        onLog('  $safeName.m3u8 ($resolved/${tracks.length})'
            '${safeName != plName ? '（原歌單名: $plName）' : ''}');
      }
      progress((idx / totalPl * 100).toDouble());
    }

    if (!quiet) onLog('M3U8 產生完成: $totalResolved/$totalTracks 首已解析路徑');
    progress(100);
  }

  /// 步驟 4：整理未分類歌曲
  Future<void> _stepUnsorted(void Function(double) progress) async {
    final plDir = Directory(config.playlistsPath);
    if (!await plDir.exists()) { progress(100); return; }

    final allPlaylistSongs = <String>{};
    await for (final e in plDir.list()) {
      if (e is File) {
        final low = e.path.toLowerCase();
        if (!(low.endsWith('.m3u8') || low.endsWith('.m3u'))) continue;
        if (PlaylistParser.isInternalPlaylist(File(e.path).uri.pathSegments.last)) continue;
        try {
          final names = PlaylistParser.parseTrackNames(e.path);
          for (final n in names) {
            allPlaylistSongs.add(n.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase());
          }
        } catch (_) {}
      }
    }

    final unsortedFiles = <String>[];
    final libDir = Directory(config.libraryPath);
    if (await libDir.exists()) {
      await for (final e in libDir.list(recursive: true, followLinks: false)) {
        if (e is File) {
          final low = e.path.toLowerCase();
          if (!(low.endsWith('.mp3') || low.endsWith('.m4a') || low.endsWith('.flac'))) continue;
          final stem = e.uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase();
          if (!allPlaylistSongs.contains(stem)) unsortedFiles.add(e.path);
        }
      }
    }

    // 統一用 _Unsorted.m3u8：本機 organizer（library_organizer）是權威，
    // 全量重寫該檔；這裡舊版寫 Unsorted.m3u8 與 organizer 打架產生兩份分歧清單。
    final unsortedPath = joinPath(config.playlistsPath, '_Unsorted.m3u8');
    final existingStems = <String>{};
    if (await File(unsortedPath).exists()) {
      try {
        final existing = PlaylistParser.parseTrackEntries(unsortedPath);
        for (final e in existing) {
          existingStems.add(File(e).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase());
        }
      } catch (_) {}
    }

    final newUnsorted = unsortedFiles.where((f) {
      final stem = File(f).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');
      return !existingStems.contains(stem.toLowerCase());
    }).toList();

    if (newUnsorted.isEmpty || existingStems.isNotEmpty) {
      onLog('未分類歌曲共 ${unsortedFiles.length} 首，無新增');
      progress(100); return;
    }

    final sb = StringBuffer();
    if (existingStems.isEmpty) sb.write('#EXTM3U\n');
    for (final filePath in newUnsorted) {
      final absFilePath = File(filePath).absolute.path;
      final absPlPath = Directory(unsortedPath).parent.absolute.path;
      String relPath;
      try { relPath = _relativePath(absFilePath, absPlPath); } catch (_) { relPath = absFilePath; }
      // Raw relative path only — Echo Nightly does NOT decode %XX escapes.
      final nameNoExt = File(filePath).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');
      sb.writeln('#EXTINF:-1,$nameNoExt');
      sb.writeln(relPath);
    }

    await File(unsortedPath).writeAsString(sb.toString(),
        mode: existingStems.isEmpty ? FileMode.write : FileMode.append);
    onLog('已為 ${newUnsorted.length} 首新未分類歌曲更新清單 (共 ${unsortedFiles.length} 首)');
    progress(100);
  }

  String _relativePath(String absPath, String relativeTo) {
    final absParts = absPath.replaceAll('\\', '/').split('/');
    final relParts = relativeTo.replaceAll('\\', '/').split('/');
    if (absParts.first.toLowerCase() != relParts.first.toLowerCase()) {
      // 跨磁碟：回傳絕對路徑，避免產生 ../../D:/ 這種無效相對路徑
      return absPath.replaceAll('\\', '/');
    }
    int common = 0;
    while (common < absParts.length && common < relParts.length &&
        absParts[common].toLowerCase() == relParts[common].toLowerCase()) {
      common++;
    }
    final up = List.filled(relParts.length - common, '..');
    final down = absParts.sublist(common);
    return [...up, ...down].join('/');
  }

  /// 步驟 5：補齊 Metadata
  Future<void> _stepMetadata(void Function(double) progress) async {
    if (!config.enableMetadataEnrichment) {
      onLog('Metadata enrichment 未啟用，跳過');
      progress(100);
      return;
    }
    onLog('Metadata enrichment 已啟用，開始掃描…');
    final enricher = MetadataEnricher(
      log: onLog,
      libraryPath: config.libraryPath,
    );
    await enricher.enrichAll(onProgress: (current, total) {
      progress(total > 0 ? current / total * 100 : 0);
    });

    onLog('根據 metadata 重新命名檔案…');
    final renamer = FileRenamer(
      log: onLog,
      libraryPath: config.libraryPath,
    );
    final result =
        await renamer.batchRename(providedFiles: enricher.lastScannedFiles);
    final renamed = result['renamed'] as int;
    if (renamed > 0) {
      onLog('重新命名完成: $renamed 個檔案');
    } else {
      onLog('無需重新命名');
    }
    progress(100);
  }

  /// 步驟 6：量測 LUFS
  Future<void> _stepMeasureLufs(void Function(double) progress) async {
    try {
      final svc = LufsService.instance;
      await svc.measureAndNormalizePlaylistMp3s(
        onLog: onLog,
        onProgress: (done, total) {
          progress(total > 0 ? done / total * 100 : 0);
        },
        // 8 個全檔 ffmpeg 重編碼會滿 CPU；兩條 pipeline 一起跑時
        // UI thread 會被餓死，降到 4 點點空檔。
        concurrency: 4,
        tolerance: 2.0,
        isCancelled: () => state.isCancelled,
      );
    } catch (e) {
      onLog('LUFS 異常: $e');
    }
    progress(100);
  }

  /// 步驟 7：下載歌詞
  Future<void> _stepLyrics(void Function(double) progress) async {
    if (!config.enablePipelineLyricsDownload) {
      onLog('Lyrics download disabled (enable_pipeline_lyrics_download=false), skipping');
      progress(100);
      return;
    }
    onLog('Downloading lyrics for library tracks...');
    final lyricsDir = Directory('${config.basePath}${Platform.pathSeparator}${config.lyricsFolderName}');
    if (!lyricsDir.existsSync()) lyricsDir.createSync(recursive: true);

    final libDir = Directory(config.libraryPath);
    if (!libDir.existsSync()) {
      onLog('Library path does not exist: ${config.libraryPath}');
      progress(100);
      return;
    }

    final files = <File>[];
    await for (final e in libDir.list(recursive: true, followLinks: false)) {
      if (e is File && (e.path.toLowerCase().endsWith('.mp3') || e.path.toLowerCase().endsWith('.flac') || e.path.toLowerCase().endsWith('.m4a'))) {
        // Fix encoding: Windows file system uses Big5/CP950, decode to UTF-8
        final decodedPath = _decodeFilePath(e.path);
        files.add(File.fromUri(Uri.file(decodedPath)));
      }
    }

    if (files.isEmpty) {
      onLog('No music files found');
      progress(100);
      return;
    }

    onLog('Library has ${files.length} music files. Starting lyrics download...');
    int success = 0, skipped = 0, failed = 0;
    // 429 全域冷卻期間被跳過的檔案不該算失敗：跑完主迴圈後統一重試一次。
    final retry = <String>[];
    for (int i = 0; i < files.length; i++) {
      if (state.isCancelled) return;
      await state.waitIfPaused();
      if (state.isCancelled) return;

      final file = files[i];
      final stem = p.basenameWithoutExtension(file.path);
      // stem is already decoded via p.basenameWithoutExtension
      final lrcPath = '${lyricsDir.path}${Platform.pathSeparator}$stem.lrc';
      // 純歌詞寫 .txt（不是假裝同步的 .lrc），存在任一即跳過
      final txtPath = '${lyricsDir.path}${Platform.pathSeparator}$stem.txt';

      // Already exists? skip
      if (File(lrcPath).existsSync() || File(txtPath).existsSync()) {
        skipped++;
        progress((i / files.length * 100).toDouble());
        continue;
      }

      // Parse artist - track: prefer ID3 tags, fallback to filename
      String artist = '', track = '', album = '';
      try {
        final meta = await MetadataReader.readLight(file.path);
        if (meta.artist != null && meta.artist!.isNotEmpty) {
          artist = meta.artist!;
        }
        if (meta.title != null && meta.title!.isNotEmpty) {
          track = meta.title!;
        }
        if (meta.album != null && meta.album!.isNotEmpty) {
          album = meta.album!;
        }
      } catch (_) {}
      
      // Fallback to filename parsing if ID3 tags are missing
      if (artist.isEmpty || track.isEmpty) {
        final parts = stem.split(' - ');
        if (parts.length >= 2) {
          if (artist.isEmpty) artist = parts[0].trim();
          if (track.isEmpty) track = parts.sublist(1).join(' - ').trim();
        } else if (artist.isEmpty) {
          artist = stem;
          track = '';
        }
      }

      final beforeSuccess = success;
      try {
        final result = await LyricsService.instance.fetch(
          artist, track,
          album: album.isNotEmpty ? album : null,
        ).timeout(const Duration(seconds: 15));

        if (result != null && result.hasSynced) {
          await File(lrcPath).writeAsString(result.syncedLyrics!, flush: true);
          success++;
        } else if (result != null && result.hasPlain) {
          await File(txtPath).writeAsString(result.plainLyrics!, flush: true);
          success++;
        } else {
          // Fallback: try search API when direct fetch fails
          final searchResults = await LyricsService.instance.search('$artist $track', limit: 3);
          // 評分取最佳候選，未達門檻不要盲取第一筆（live/remix 會誤配寫死）
          final best = LyricsService.bestMatch(searchResults, artist, track,
              album: album.isNotEmpty ? album : null);
          if (best != null) {
            final searchResult = await LyricsService.instance.fetch(
              best.artist, best.track,
              album: best.album.isNotEmpty ? best.album : null,
              durationSec: best.durationSec > 0 ? best.durationSec : null,
            ).timeout(const Duration(seconds: 15));
            if (searchResult != null && searchResult.hasSynced) {
              await File(lrcPath).writeAsString(searchResult.syncedLyrics!, flush: true);
              success++;
            } else if (searchResult != null && searchResult.hasPlain) {
              await File(txtPath).writeAsString(searchResult.plainLyrics!, flush: true);
              success++;
            } else {
              failed++;
            }
          } else {
            failed++;
          }
        }
      } catch (e) {
        failed++;
      }

      if (success == beforeSuccess) {
        // 這一檔沒拿到歌詞 → 排入重試（主迴圈後冷卻 60s 再跑一次）
        retry.add(file.path);
      }

      // Polite delay：全域 429 冷卻+重試佇列已兜底，350ms→250ms（全庫約省 7 分鐘）
      await Future.delayed(const Duration(milliseconds: 250));
      // 進度日誌：每 50 檔一行。沒有這個，5520 檔的迴圈在 429 時
      // 會「0 個 lrc 又完全沒有輸出」，看起來跟卡死一模一樣。
      if ((i + 1) % 50 == 0 || i == 0 || i + 1 == files.length) {
        onLog('  [$i+1/${files.length}] 成功 $success / 跳過 $skipped / 失敗 $failed');
      }
      progress((i / files.length * 100).toDouble());
    }

    // 重試：等到 LRCLib 實際冷卻結束（不是寫死 60s）再跑，只跑沒拿到歌詞的那批
    if (retry.isNotEmpty) {
      var waitSec = 60;
      final blockedUntil = LrclibLyricsProvider.blockedUntil;
      if (blockedUntil != null) {
        waitSec =
            blockedUntil.difference(DateTime.now()).inSeconds + 2;
        if (waitSec < 5) waitSec = 5;
        if (waitSec > 180) waitSec = 180;
      }
      onLog('等待 ${waitSec}s 讓 LRCLib 冷卻，重試 ${retry.length} 首…');
      await Future.delayed(Duration(seconds: waitSec));
      var recovered = 0;
      for (final path in retry) {
        if (state.isCancelled) return;
        final stem0 = p.basenameWithoutExtension(path);
        final lrc0 = '${lyricsDir.path}${Platform.pathSeparator}$stem0.lrc';
        final txt0 = '${lyricsDir.path}${Platform.pathSeparator}$stem0.txt';
        if (File(lrc0).existsSync() || File(txt0).existsSync()) { recovered++; continue; }
        String a = '', t = '';
        try {
          final meta = await MetadataReader.readLight(path);
          a = meta.artist ?? '';
          t = meta.title ?? '';
        } catch (_) {}
        if (a.isEmpty || t.isEmpty) {
          final parts = stem0.split(' - ');
          if (parts.length >= 2) { a = a.isEmpty ? parts[0].trim() : a; t = t.isEmpty ? parts.sublist(1).join(' - ').trim() : t; }
        }
        if (a.isEmpty || t.isEmpty) continue;
        try {
          final r = await LyricsService.instance
              .fetch(a, t, bypassNegativeCache: true)
              .timeout(const Duration(seconds: 15));
          if (r != null && r.hasSynced) {
            await File(lrc0).writeAsString(r.syncedLyrics!, flush: true);
            recovered++; success++; failed--;
          } else if (r != null && r.hasPlain) {
            await File(txt0).writeAsString(r.plainLyrics!, flush: true);
            recovered++; success++; failed--;
          }
        } catch (_) {}
        await Future.delayed(const Duration(milliseconds: 500));
      }
      onLog('重試完成: 救回 $recovered 首');
    }

    onLog('Lyrics download complete: success $success, skipped $skipped, failed $failed');
    onLog('Lyrics saved to: ${lyricsDir.path}');
    progress(100);
  }

  /// Update the podcast RAG vector index (incremental, non-fatal).
  Future<void> _stepRag(void Function(double) progress) async {
    if (state.isCancelled) return;
    onLog('檢查 Podcast 逐字稿並更新 RAG 向量庫…');
    try {
      await RagService.instance.build((line) {
        if (state.isCancelled) return;
        onLog('  $line');
        // build_db.py 進度行格式: [12/219] 42.5% | ...
        final m = RegExp(r'\[(\d+)/(\d+)\]\s+[\d.]+%').firstMatch(line);
        if (m != null) {
          final done = int.tryParse(m.group(1)!) ?? 0;
          final total = int.tryParse(m.group(2)!) ?? 0;
          if (total > 0) progress(done / total * 100);
        }
      });
      onLog('✅ RAG 索引已更新');
    } catch (e) {
      onLog('  ⚠️ RAG 索引更新失敗（需啟動 Ollama + chromadb）: $e');
    }
    progress(100);
  }

  /// 歌名正規化：把 Windows 檔名非法字元換成底線，與下載時落盤的規則一致。
  ///
  /// 下載時 `song.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')`
  /// 但「已有」比對時只對 `toLowerCase()` 這個替換缺失 →
  /// `24/7 Shining - AKB48 Team TP` 盤面變 `24_7 Shining - AKB48 Team TP`
  /// 比對永遠失敗 → 每次 pipeline 重複下載同一批（實測三輪
  /// 都「6 成功」，音檔庫數量卻一直停在 4971）。
  /// 「標題核心|第一歌手」鍵：標題內的括號/方括號段（feat./ft./from…）
  /// 與第一位歌手之後的歌手都不影響同一首歌的認定，避免寫法變體
  /// 被判缺檔而重複下載（實測 Fly Away / Flower 同輪下了兩份）。
  static (String, String) _songKeyParts(String s) {
    var t = s.replaceAll(RegExp(r'\s+\(\d+\)\s*$'), '').trim();
    t = t.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final parts = t.split(' - ');
    final coreTitle = parts.first
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ');
    var firstArtist = '';
    if (parts.length > 1) {
      firstArtist =
          parts.sublist(1).join(' - ').split(RegExp(r'[,，、]')).first;
    }
    return (CoverCache.norm(coreTitle), CoverCache.norm(firstArtist));
  }

  static String _songKey(String s) {
    final (tc, fa) = _songKeyParts(s);
    return '$tc|$fa';
  }

  static String _normSong(String s) {
    // 先去結尾的重複後綴 (2)(3)，再用 CoverCache.norm 強正規化
    // （小寫、只留英數與中日韓文字）：NBSP/標點/全半形差異都消掉，
    // 否則同一首歌因寫法差異被判缺檔、每輪重複下載再靠後綴區隔。
    var t = s.replaceAll(RegExp(r'\s+\(\d+\)\s*$'), '').trim();
    t = t.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    return CoverCache.norm(t);
  }
}