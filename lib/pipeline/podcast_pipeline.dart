import 'dart:async';
import 'dart:io';
import '../models/podcast_episode.dart';
import '../models/pipeline_step.dart';
import '../services/config_service.dart';
import '../services/podcast_service.dart';
import '../version.dart';

/// Podcast 管線（v2.18.35 起：**只下載音訊**）。
///
/// 職責分工（2026-12-27 定案）：本 App 負責播放與「音訊下載」；
/// 轉寫（STT）、逐字稿、風格蒸餾與知識庫全部移交 style-lab
/// （`01_Active\style-lab`，fetch-youtube／distill 子命令）。
/// 舊的 Groq 轉錄、YT 字幕、RAG 索引步驟已移除——需要逐字稿時
/// 用 style-lab 對同一份 RSS／YT 頻道跑 fetch-youtube 即可。
///
/// 保留：RSS 解析、已下載判定（含 canonical／fuzzy 寬鬆對應，
/// 防止歷史檔名差異造成重複下載）、4 並行批次、失敗重試（檔案
/// 不存在就是未完成，下輪自然再試）。
class PodcastPipeline {
  final void Function(String) onLog;
  final void Function(int current, int total, int stepIndex) onProgress;
  final PipelineState state;

  PodcastPipeline({
    required this.onLog,
    required this.onProgress,
    PipelineState? state,
  }) : state = state ?? PipelineState();

  Future<void> run() async {
    final config = ConfigService.instance.config;
    final subs = config.podcastSubscriptions;
    if (subs.isEmpty) {
      onLog('沒有訂閱任何 Podcast');
      return;
    }

    final stamp = DateTime.now().toString().substring(0, 19);
    final ver = appVersion.startsWith('v') ? appVersion : 'v$appVersion';
    onLog('$stamp  playlist-admin $ver（下載音訊模式）');

    onLog('Podcast 訂閱數: ${subs.length}');
    int stepIndex = 0;
    final subEntries = subs.entries.toList();

    for (int si = 0; si < subEntries.length; si++) {
      if (state.isCancelled) break;
      await state.waitIfPaused();

      final sub = subEntries[si];
      final ts = DateTime.now().toString().substring(0, 19);
      onLog('\n$ts --- [${si + 1}/${subEntries.length}] ${sub.key} ---');

      try {
        await _processPodcast(sub.key, sub.value, stepIndex);
      } catch (e) {
        onLog('  ❌ ${sub.key} 失敗: $e');
      }
      stepIndex++;
    }

    if (state.isCancelled) {
      onLog('Podcast Pipeline 已取消');
    } else {
      onLog('Podcast Pipeline 完成');
    }
  }

  Future<void> _processPodcast(
      String podcastName, String rssUrl, int stepIndex) async {
    final podDir = PodcastService.instance.podcastDir(podcastName);
    const ext = 'mp3';

    // ── YouTube 頻道模式：已移交 style-lab（fetch-youtube）──
    if (PodcastService.isYtChannelUrl(rssUrl)) {
      onLog('  📺 YT 頻道訂閱：逐字稿功能已移交 style-lab');
      onLog('     （style-lab fetch-youtube --url <頻道> --name $podcastName）');
      return;
    }

    // ── Local directory mode：已無作用（原本為 RAG 登記逐字稿）──
    if (_isLocalPath(rssUrl)) {
      onLog('  📂 本地目錄模式已隨逐字稿功能移交 style-lab，跳過');
      return;
    }

    onLog('  讀取 RSS Feed...');
    final result = await PodcastService.instance.fetchEpisodes(rssUrl);
    final episodes = result.episodes;
    onLog('  Feed: ${result.title} (${episodes.length} 集)');

    // Build task list — check disk synchronously so episodes that already
    // have audio are resolved instantly (no network, no batch waiting).
    final tasks = <({int index, PodcastEpisode episode, String audioPath})>[];
    int alreadyHave = 0;
    // Pre-scan: build canonical lookup for all existing files.
    // Canonical form: lowercase, strip all non-alphanumeric/CJK chars.
    // 保留寬鬆對應：歷史上混用過 python 工具下載，檔名可能有
    // 繁簡／標點差異；不做這步會把已在本地的一批全部重抓。
    final canonicalToStem = <String, String>{};
    final existingStems = <String>{};
    try {
      final dir = Directory(podDir);
      if (dir.existsSync()) {
        for (final f in dir.listSync()) {
          if (f is! File) continue;
          final name = f.uri.pathSegments.last;
          final low = name.toLowerCase();
          if (!low.endsWith('.mp3') && !low.endsWith('.wav') && !low.endsWith('.m4a')) {
            continue;
          }
          final stem = name.replaceAll(RegExp(r'\.\w+$'), '');
          if (stem.length < 5) continue;
          existingStems.add(stem);
          final canonical = _canonicalize(stem);
          if (canonical.isNotEmpty) canonicalToStem[canonical] = stem;
          // Also store without CJK for cross-encoding matches.
          final alphaOnly = stem.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
          if (alphaOnly.length >= 8) canonicalToStem[alphaOnly] = stem;
        }
      }
    } catch (_) {}

    bool hasAudio(String stem) =>
        File('$podDir\\$stem.mp3').existsSync() ||
        File('$podDir\\$stem.wav').existsSync() ||
        File('$podDir\\$stem.m4a').existsSync();

    for (int i = 0; i < episodes.length; i++) {
      if (state.isCancelled) break;
      // Yield every 50 episodes to keep UI responsive
      if (i % 50 == 0 && i > 0) await Future<void>.delayed(Duration.zero);
      final ep = episodes[i];
      final name = PodcastService.normalizeFileName(ep.title);
      final direct = hasAudio(name);
      final canonical = direct ? null : canonicalToStem[_canonicalize(ep.title)];
      final fuzzy = (direct || canonical != null)
          ? null
          : _fuzzyFindFile(existingStems, name, ep.title);
      if (direct || (canonical != null && hasAudio(canonical)) ||
          (fuzzy != null && hasAudio(fuzzy))) {
        alreadyHave++;
        continue;
      }
      tasks.add((
        index: i,
        episode: ep,
        audioPath: '$podDir\\$name.$ext',
      ));
    }

    if (tasks.isEmpty) {
      onLog('  無新集數 ($alreadyHave 集音檔已在本地)');
      return;
    }

    final total = tasks.length;
    onLog('  待下載: $total 集（已有 $alreadyHave 集）');
    int ok = 0, fail = 0;

    for (int i = 0; i < total; i += 4) {
      if (state.isCancelled) break;
      await state.waitIfPaused();
      if (state.isCancelled) break;

      final batch = tasks.skip(i).take(4).toList();
      final futures = <Future<bool>>[];
      for (final t in batch) {
        if (state.isCancelled) break;
        futures.add(_downloadOne(t, rssUrl, podcastName, ext));
      }
      final results = await Future.wait(futures);
      for (final r in results) {
        if (r) {
          ok++;
        } else {
          fail++;
        }
      }

      final done = (i + batch.length).clamp(0, total);
      onProgress(done * 100 ~/ total, 100, stepIndex);
      onLog('  進度: $done/$total');
    }

    onLog('  $podcastName 完成: 下載 $ok 集、失敗 $fail 集（共 $total 待下載）');
  }

  Future<bool> _downloadOne(
    ({int index, PodcastEpisode episode, String audioPath}) t,
    String rssUrl,
    String podcastName,
    String ext,
  ) async {
    if (state.isCancelled) return false;
    if (File(t.audioPath).existsSync()) return true;
    onLog('  [${t.index}] ⬇️ ${t.episode.title}');
    try {
      // title/audioUrl 已在 RSS 抓過，直接傳入避免 downloadEpisode 重抓同一 feed。
      await PodcastService.instance.downloadEpisode(rssUrl, t.index, (pct) {},
        podcastName: podcastName,
        knownTitle: t.episode.title,
        knownAudioUrl: t.episode.audioUrl,
        isCancelled: () => state.isCancelled,
      );
      onLog('    ✅ 下載完成');
      return true;
    } catch (e) {
      onLog('    ❌ 下載失敗: $e');
      return false;
    }
  }

  /// Fuzzy find: match by EP number, date prefix, or longest common substring.
  String? _fuzzyFindFile(Set<String> existingStems, String normalizedName, String rawTitle) {
    final lowerName = normalizedName.toLowerCase();

    // 1. EP number matching (most reliable for numbered podcasts).
    final epMatch = RegExp(r'(?:ep|EP)[_\s]?(\d+)').firstMatch(rawTitle);
    final epNum = epMatch?.group(1);
    if (epNum != null) {
      for (final stem in existingStems) {
        if (RegExp(r'ep[\s_]*' + epNum + r'[\s_\b.]', caseSensitive: false).hasMatch(stem)) {
          return stem;
        }
      }
    }

    // 2. Date prefix matching (for daily shows like "2026_8_26(三)...").
    final dateMatch = RegExp(r'(\d{4}[_-]\d{1,2}[_-]\d{1,2})').firstMatch(rawTitle);
    if (dateMatch != null) {
      final dateStr = dateMatch.group(1)!.replaceAll('-', '_');
      for (final stem in existingStems) {
        if (stem.contains(dateStr)) return stem;
      }
    }

    // 3. Longest common substring (12+ chars to avoid date-prefix false positives
    //    like "2026_8_20..." matching "2026_8_27..." which share "2026_8_2" = 8 chars).
    final stripped = lowerName.replaceAll(RegExp(r'[^\w\u4e00-\u9fff]'), '');
    if (stripped.length >= 12) {
      String best = '';
      String? bestStem;
      for (final stem in existingStems) {
        final stemStripped = stem.replaceAll(RegExp(r'[^\w\u4e00-\u9fff]'), '');
        // Check if stripped name starts with same 12+ chars as stem.
        final commonLen = _commonPrefixLen(stripped, stemStripped);
        if (commonLen >= 12 && commonLen > best.length) {
          best = stripped.substring(0, commonLen);
          bestStem = stem;
        }
      }
      if (bestStem != null) return bestStem;
    }

    return null;
  }

  /// Canonical form: lowercase + strip all non-alphanumeric/non-CJK chars.
  /// Both Dart XML and Python ET titles will produce the same canonical form.
  static String _canonicalize(String s) {
    return s.toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fff\u3400-\u4dbf]'), '')
        .trim();
  }

  static int _commonPrefixLen(String a, String b) {
    int i = 0;
    while (i < a.length && i < b.length && a[i] == b[i]) {
      i++;
    }
    return i;
  }

  /// Detect local directory paths (e.g. "C:\..." or "\\server\...").
  static bool _isLocalPath(String path) {
    if (path.isEmpty) return false;
    // Windows drive letter: C:\...
    if (RegExp(r'^[a-zA-Z]:\\').hasMatch(path)) return true;
    // UNC path: \\server\...
    if (path.startsWith('\\\\')) return true;
    // Relative path: .\ or ..\ or just a directory name
    if (path.startsWith('.') || path.contains('\\') || path.contains('/')) {
      // But not a URL
      if (!path.startsWith('http://') && !path.startsWith('https://')) return true;
    }
    return false;
  }
}
