import 'dart:async';
import 'dart:convert';
import 'fs_paths.dart';
import 'json_cache_store.dart';
import 'dart:io';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'package:logger/logger.dart';
import 'process_runner.dart';
import 'cover_cache.dart';
import 'config_service.dart';
import 'chinese_converter.dart';

final _log = Logger(printer: PrettyPrinter(methodCount: 0));

/// YouTube 串流服務：搜尋 + 取音訊 URL + 下載（全原生 Dart，零 Python 依賴）。
///
/// 用 `youtube_explode_dart` 直接與 YouTube 溝通，不需要 yt-dlp CLI。
class YoutubeService {
  YoutubeService._();
  static final instance = YoutubeService._();

  bool _closed = false;

  /// Create fresh instance per call to avoid stale connections.
  YoutubeExplode _fresh() => YoutubeExplode();

  // ── URL 解析 ──────────────────────────────────────────
  /// 從 YouTube URL 解析出 VideoId。
  /// 支援格式: youtube.com/watch?v=xxx, youtu.be/xxx, youtube.com/embed/xxx
  static VideoId? parseVideoId(String input) {
    final trimmed = input.trim();
    // 嘗試直接當作 video ID（11 字元）
    if (RegExp(r'^[a-zA-Z0-9_-]{11}$').hasMatch(trimmed)) {
      return VideoId(trimmed);
    }
    // 嘗試從 URL 解析
    try {
      final uri = Uri.parse(trimmed);
      // youtu.be/xxx
      if (uri.host.contains('youtu.be')) {
        final id = uri.pathSegments.isNotEmpty ? uri.pathSegments.first : '';
        if (id.length == 11) return VideoId(id);
      }
      // youtube.com/watch?v=xxx
      if (uri.queryParameters.containsKey('v')) {
        final id = uri.queryParameters['v']!;
        if (id.length == 11) return VideoId(id);
      }
      // youtube.com/embed/xxx or youtube.com/v/xxx
      final pathSegments = uri.pathSegments;
      if (pathSegments.length >= 2) {
        final prefix = pathSegments[pathSegments.length - 2];
        if (prefix == 'embed' || prefix == 'v') {
          final id = pathSegments.last;
          if (id.length == 11) return VideoId(id);
        }
      }
    } catch (_) {}
    return null;
  }

  // ── 搜尋 ─────────────────────────────────────────────
  /// 搜尋 YouTube 並回傳前 N 個結果。
  Future<List<YoutubeSearchResult>> search(String query, {int limit = 5}) async {
    if (_closed) return [];
    final yt = _fresh();
    try {
      final searchList = await yt.search.search(query);
      final results = searchList.take(limit).map((v) => YoutubeSearchResult(
        videoId: v.id.value,
        title: v.title,
        author: v.author,
        duration: v.duration ?? Duration.zero,
        thumbnailUrl: v.thumbnails.highResUrl,
      )).toList();
      _log.i('YouTube 搜尋 "$query" → ${results.length} 筆結果');
      return results;
    } catch (e) {
      _log.e('YouTube 搜尋失敗: $e');
      return [];
    } finally {
      yt.close();
    }
  }

  /// 根據 videoId 取得最佳音訊串流 URL。
  /// 回傳可直接播放的 HTTP URL。
  Future<String?> getAudioUrl(String videoId) async {
    final d = await getAudioDirect(videoId);
    return d?.url;
  }

  /// 根據 videoId 取直鏈＋容器副檔名（Spotube 式：manifest → audioOnly）。
  /// 副檔名只會是 m4a（mp4 容器，相容性最高）或 webm（opus），
  /// 存檔直接用，不經 ffmpeg 轉碼——手機下載就靠這個。
  /// [quality]：low ≤96k / standard ≤160k / high 不設限（Spotube 同款分級）。
  Future<AudioDirect?> getAudioDirect(String videoId,
      {String quality = 'high'}) async {
    if (_closed) return null;
    final yt = _fresh();
    try {
      final manifest = await yt.videos.streams.getManifest(VideoId(videoId));
      final audioOnly = manifest.audioOnly.sortByBitrate();
      if (audioOnly.isEmpty) return null;
      int? cap;
      if (quality == 'low') cap = 96;
      if (quality == 'standard') cap = 160;
      bool withinCap(dynamic s) =>
          cap == null || s.bitrate.kiloBitsPerSecond <= cap;
      // 相容優先：m4a（mp4 容器）裡挑上限內最高碼率；沒有才 webm/opus。
      dynamic pick;
      final mp4s = audioOnly
          .where((s) =>
              s.container.name.toLowerCase().contains('mp4') && withinCap(s))
          .toList();
      if (mp4s.isNotEmpty) {
        pick = mp4s.last;
      } else {
        final webms = audioOnly.where((s) => withinCap(s)).toList();
        // 上限內什麼都沒有 → 退回不設限（總比失敗好）。
        pick = webms.isNotEmpty
            ? webms.last
            : audioOnly.last;
      }
      final ext = pick.container.name.toLowerCase().contains('webm')
          ? 'webm'
          : 'm4a';
      _log.i('YouTube 音訊: ${pick.bitrate} (${pick.container}) → .$ext');
      return AudioDirect(url: pick.url.toString(), ext: ext);
    } catch (e) {
      _log.e('YouTube 取串流失敗: $e');
      return null;
    } finally {
      yt.close();
    }
  }

  /// 手機直連解析（純 Dart，不需 yt-dlp/cookies）：搜尋 → 取最佳音訊直鏈。
  /// Spotube 手機能播就是這條路：youtube_explode 拿 manifest 直鏈給 mpv。
  /// 限制：無 cookies，遇到年齡限制/嚴格 bot 檢查的影片會失敗（回 null）。
  /// （手機下載已移除：手機是 PC 的離線分身，歌從電腦同步。直連只用於播放。）
  Future<YoutubeStreamResult?> resolveStreamDirect(String query) async {
    if (_closed) return null;
    try {
      final hits = await search(query, limit: 3);
      for (final h in hits) {
        final d = await getAudioDirect(h.videoId);
        if (d != null && d.url.startsWith('http')) {
          _log.i('direct resolve "$query" → ${h.videoId}');
          return YoutubeStreamResult(
            videoId: h.videoId,
            title: h.title,
            author: h.author,
            duration: h.duration,
            thumbnailUrl:
                'https://i.ytimg.com/vi/${h.videoId}/hqdefault.jpg',
            audioUrl: d.url,
            ext: d.ext,
          );
        }
      }
    } catch (e) {
      _log.e('direct resolve 失敗: $e');
    }
    return null;
  }

  /// 根據查詢一次搞定：搜尋 → 取最佳音訊 URL。
  /// 舊實作用 youtube_explode 搜尋/manifest（不支援 cookies）→ 被 YouTube
  /// bot 擋死（mpv 404 "Failed to open"）。改走 yt-dlp + yt_cookies：
  /// ① ytsearch1: 拿 id/title/channel/duration ② -g 取 bestaudio 直鏈。
  /// 兩段皆實測可過（純 yt-dlp + cookies 找得到歌）。
  /// 手機線上搜尋（youtube_explode，零 yt-dlp）：多查詢變體 + 同一套評分
  /// （scoreSearchEntry），回最高分且 ≥60 的結果；失敗記 miss、成功寫
  /// matched 快取（與桌面 yt-dlp 搜尋同語意，下載同一首跳過重搜）。
  /// 找不到回 null（呼叫端顯示誠實失敗，不下錯歌）。
  Future<YoutubeSearchResult?> searchBest(String query,
      {int limit = 6}) async {
    if (_closed) return null;
    await _ensureConverter();
    // matched 快取命中：同查詢免搜尋（Spotube matched_tracks 同款）。
    final matched = await _loadMatched();
    final hid = matched[_matchedKey(query)]?['id']?.toString();
    if (hid != null && hid.isNotEmpty) {
      final htitle = matched[_matchedKey(query)]?['title']?.toString() ?? query;
      return YoutubeSearchResult(
        videoId: hid,
        title: htitle,
        author: '',
        duration: Duration.zero,
        thumbnailUrl: 'https://i.ytimg.com/vi/$hid/hqdefault.jpg',
      );
    }
    final aliases = await aliasesSnapshot();
    for (final q in buildQueries(query, aliases)) {
      final results = await search(q, limit: limit);
      YoutubeSearchResult? best;
      var bestScore = -1;
      for (final r in results) {
        final sc = scoreSearchEntry(q, {'title': r.title, 'channel': r.author});
        if (sc > bestScore) {
          bestScore = sc;
          best = r;
        }
      }
      if (best != null && bestScore >= 60) {
        matched[_matchedKey(query)] = {'id': best.videoId, 'title': best.title};
        _matchedDirty = true;
        unawaited(_saveMatched());
        unawaited(clearMiss(query));
        return best;
      }
    }
    unawaited(recordMiss(query));
    return null;
  }

  Future<YoutubeStreamResult?> resolveStream(String query) async {
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final ck = _findCookies();
        // ① 搜尋：id \t title \t channel \t duration(s)
        final searchArgs = <String>[
          '--no-warnings',
          '--no-playlist',
          '--skip-download',
          '--socket-timeout', '20',
          '--retries', '2',
          '--print', '%(id)s\t%(title)s\t%(channel)s\t%(duration)s',
          if (ck != null) ...['--cookies', ck],
          'ytsearch1:$query',
        ];
        final proc = await _startYtDlp(searchArgs);
        final outBuf = StringBuffer();
        final errBuf = StringBuffer();
        // yt-dlp 輸出是 SystemEncoding(cp950)：用 utf8 解中文歌名會 FormatException。
        proc.stdout.transform(const SystemEncoding().decoder).listen(outBuf.write);
        proc.stderr.transform(const SystemEncoding().decoder).listen(errBuf.write);
        final code = await proc.exitCode.timeout(const Duration(seconds: 25),
            onTimeout: () {
          proc.kill();
          return -1;
        });
        final line = outBuf.toString().split('\n').firstWhere((l) => l.trim().isNotEmpty,
            orElse: () => '');
        if (code != 0 || line.isEmpty) {
          print('[resolve] search fail code=$code line="${line.trim()}" err=${errBuf.toString().split('\n').first.trim()}');
          if (attempt == 0) await Future.delayed(const Duration(seconds: 1));
          continue;
        }
        final parts = line.split('\t');
        final videoId = parts.isNotEmpty ? parts[0].trim() : '';
        final title = parts.length > 1 && parts[1].trim().isNotEmpty ? parts[1].trim() : query;
        final author = parts.length > 2 ? parts[2].trim() : '';
        final durSec = parts.length > 3 ? (int.tryParse(parts[3].trim()) ?? 0) : 0;
        if (videoId.isEmpty) {
          if (attempt == 0) await Future.delayed(const Duration(seconds: 1));
          continue;
        }

        // ② 取音訊直鏈（-g）。
        final urlArgs = <String>[
          '--no-warnings',
          '--no-playlist',
          '-g',
          '-f', 'bestaudio/best',
          '--socket-timeout', '20',
          '--no-update',
          if (ck != null) ...['--cookies', ck],
          'https://www.youtube.com/watch?v=$videoId',
        ];
        final proc2 = await _startYtDlp(urlArgs);
        final out2 = StringBuffer();
        final err2 = StringBuffer();
        proc2.stdout.transform(const SystemEncoding().decoder).listen(out2.write);
        proc2.stderr.transform(const SystemEncoding().decoder).listen(err2.write);
        final code2 = await proc2.exitCode.timeout(const Duration(seconds: 30),
            onTimeout: () {
          proc2.kill();
          return -1;
        });
        final url = out2.toString().split('\n').map((l) => l.trim()).firstWhere(
            (l) => l.startsWith('http'),
            orElse: () => '');
        if (code2 == 0 && url.isNotEmpty) {
          print('[resolve] ok id=$videoId url_len=${url.length}');
          _log.i('yt-dlp resolve "$query" → $videoId');
          return YoutubeStreamResult(
            videoId: videoId,
            title: title,
            author: author,
            duration: Duration(seconds: durSec),
            thumbnailUrl: 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg',
            audioUrl: url,
          );
        }
        _log.e('yt-dlp -g 失敗 code=$code2: ${err2.toString().split('\n').take(2).join(' | ')}');
        print('[resolve] get-url fail code=$code2 err=${err2.toString().split('\n').first.trim()}');
      } catch (e) {
        print('[resolve] exception: $e');
        _log.e('resolveStream 異常: $e');
      }
      if (attempt == 0) await Future.delayed(const Duration(seconds: 1));
    }
    return null;
  }

  // ── URL 下載（取代 Python bridge download-youtube）──
  /// 從 YouTube URL 下載音訊並轉碼為指定格式。
  /// [url] - YouTube URL 或 video ID
  /// [outputPath] - 輸出檔案完整路徑（含副檔名）
  /// [format] - 目標格式（預設 mp3）
  /// [onProgress] - 進度回調 (0.0~1.0)
  Future<String?> downloadFromUrl(
    String url, {
    required String outputPath,
    String format = 'mp3',
    void Function(double progress)? onProgress,
    void Function(String err)? onError,
  }) async {
    final videoId = parseVideoId(url);
    if (videoId == null) {
      _log.e('無法解析 YouTube URL: $url');
      onError?.call('無法解析 YouTube URL');
      return null;
    }

    // 取得音訊串流 URL
    onProgress?.call(0.1);
    final audioUrl = await getAudioUrl(videoId.value);
    if (audioUrl == null) {
      _log.e('無法取得音訊串流: $url');
      onError?.call('無法取得音訊串流（可能 bot 驗證/cookies 失效）');
      return null;
    }

    // 用 YoutubeExplode 下載 + 本地 ffmpeg 轉碼
    onProgress?.call(0.1);
    final result = await downloadAudio(
      audioUrl,
      outputPath: outputPath,
      format: format,
      onProgress: onProgress,
      videoId: videoId.value,
      onError: onError,
    );

    return result;
  }

  // ── 搜尋下載（取代 Python bridge download-song）─────
  /// 搜尋 YouTube 並下載最佳匹配的音訊。
  /// [query] - 搜尋字串（如 "周杰倫 晴天"）
  /// [outputPath] - 輸出檔案完整路徑（含副檔名）
  /// [format] - 目標格式（預設 mp3）
  Future<String?> downloadBySearch(
    String query, {
    required String outputPath,
    String format = 'mp3',
    void Function(double progress)? onProgress,
    void Function(String err)? onError,
  }) async {
    // 搜尋 + 取得音訊 URL
    onProgress?.call(0.05);
    final result = await resolveStream(query);
    if (result == null) {
      _log.e('搜尋下載失敗: $query');
      onError?.call('YouTube 搜尋無結果或被擋（bot 驗證）：請檢查 yt_cookies.txt');
      return null;
    }

    // 用 YoutubeExplode 下載 + 本地 ffmpeg 轉碼
    onProgress?.call(0.1);
    final savedPath = await downloadAudio(
      result.audioUrl,
      outputPath: outputPath,
      format: format,
      onProgress: onProgress,
      videoId: result.videoId,
      onError: onError,
    );

    if (savedPath != null) {
      _log.i('搜尋下載完成: ${result.title} → $savedPath');
    }
    return savedPath;
  }

  // ── 配對源快取（Spotube matchedTracks 同款）：歌名 → 已驗證的 YouTube id ──
  // 搜尋評分命中後存起來，下次同歌直接下載跳過 ytsearch；來源失效自動清快取改走搜尋。
  static Map<String, Map<String, dynamic>>? _matchedCache;
  static bool _matchedDirty = false;
  // Phase 5：持久化委派 JsonCacheStore（路徑隨 basePath 更新，見 _loadMatched）。
  static final JsonCacheStore _matchedStore =
      JsonCacheStore(file: File('matched_tracks.json'));

  static String get _matchedCacheFile => joinPath(
      joinPath(ConfigService.instance.config.basePath, 'data'),
      'matched_tracks.json');

  static Future<Map<String, Map<String, dynamic>>> _loadMatched() async {
    if (_matchedCache != null) return _matchedCache!;
    try {
      _matchedStore.file = File(_matchedCacheFile);
      final decoded = await _matchedStore.load();
      _matchedCache = decoded.map(
          (k, v) => MapEntry(k, (v as Map).cast<String, dynamic>()));
      return _matchedCache!;
    } catch (_) {}
    _matchedCache = {};
    return _matchedCache!;
  }

  static Future<void> _saveMatched() async {
    if (!_matchedDirty) return;
    _matchedDirty = false;
    try {
      final cache = await _loadMatched();
      _matchedStore.file = File(_matchedCacheFile);
      await _matchedStore.save(cache);
    } catch (_) {}
  }

  static String _matchedKey(String query) => CoverCache.norm(query);

  // ── 搜尋別名：跨語言/異體標題的手動對照（エクレアボーイ → Eclair Boy）──
  // 存在 data/search_aliases.json，CLI `alias list|set|remove` 維護。
  static Map<String, String>? _aliasCache;
  static final JsonCacheStore _aliasStore =
      JsonCacheStore(file: File('search_aliases.json'));

  static String get _aliasCacheFile => joinPath(
      joinPath(ConfigService.instance.config.basePath, 'data'),
      'search_aliases.json');

  static Future<Map<String, String>> _loadAliases() async {
    if (_aliasCache != null) return _aliasCache!;
    try {
      _aliasStore.file = File(_aliasCacheFile);
      final decoded = await _aliasStore.load();
      _aliasCache = decoded.map((k, v) => MapEntry(k, v.toString()));
    } catch (_) {
      _aliasCache = {};
    }
    return _aliasCache!;
  }

  static Future<Map<String, String>> aliasesSnapshot() async =>
      Map.of(await _loadAliases());

  static Future<void> setAlias(String from, String to) async {
    final m = await _loadAliases();
    m[from.trim()] = to.trim();
    _aliasStore.file = File(_aliasCacheFile);
    await _aliasStore.save(m);
    // 別名改變了搜尋空間：清掉該歌的失敗記錄，下一輪才會用別名重試。
    final misses = await _loadMisses();
    final before = misses.length;
    misses.removeWhere((k, v) =>
        (v['query']?.toString() ?? '').split(' - ').first.trim() ==
        from.trim());
    if (misses.length != before) await _saveMisses();
  }

  static Future<void> removeAlias(String from) async {
    final m = await _loadAliases();
    m.remove(from.trim());
    _aliasStore.file = File(_aliasCacheFile);
    await _aliasStore.save(m);
  }

  // ── 搜尋失敗記錄：確認找不到的（冷門/不存在）下次 pipeline 不再重試，
  //    免得每輪都花搜尋與退避等待。成功下載或 CLI `misses clear` 會清掉。 ──
  static Map<String, Map<String, dynamic>>? _missCache;
  static final JsonCacheStore _missStore =
      JsonCacheStore(file: File('search_misses.json'));

  static String get _missCacheFile => joinPath(
      joinPath(ConfigService.instance.config.basePath, 'data'),
      'search_misses.json');

  static Future<Map<String, Map<String, dynamic>>> _loadMisses() async {
    if (_missCache != null) return _missCache!;
    try {
      _missStore.file = File(_missCacheFile);
      final decoded = await _missStore.load();
      _missCache = decoded.map(
          (k, v) => MapEntry(k, (v as Map).cast<String, dynamic>()));
    } catch (_) {
      _missCache = {};
    }
    return _missCache!;
  }

  static Future<void> _saveMisses() async {
    final cache = await _loadMisses();
    _missStore.file = File(_missCacheFile);
    await _missStore.save(cache);
  }

  static Future<void> recordMiss(String query) async {
    final m = await _loadMisses();
    m[_matchedKey(query)] = {
      'query': query,
      'at': DateTime.now().toIso8601String(),
    };
    await _saveMisses();
  }

  static Future<void> clearMiss(String query) async {
    final m = await _loadMisses();
    if (m.remove(_matchedKey(query)) != null) await _saveMisses();
  }

  static Future<List<String>> missesList() async =>
      (await _loadMisses())
          .values
          .map((e) => e['query']?.toString() ?? '')
          .where((s) => s.isNotEmpty)
          .toList();

  static Future<void> clearMisses() async {
    final m = await _loadMisses();
    m.clear();
    await _saveMisses();
  }

  /// 搜尋用的查詢序列（純函式，測試用）：別名優先，其次原查詢與變體。
  static List<String> buildQueries(
      String query, Map<String, String> aliases) {
    final parts = query.split(' - ');
    final title = parts.first.trim();
    final artist = parts.length > 1 ? parts.sublist(1).join(' - ').trim() : '';
    final out = <String>[];
    final alias = aliases[title];
    if (alias != null && alias.isNotEmpty) {
      // 保留「 - 」分隔：評分靠它拆核心標題與歌手，接在一起會只得 25 分
      // （實測 "Eclair Boy 7co" vs 標題 "7co 'Eclair Boy'"）。
      out.add(artist.isEmpty ? alias : '$alias - $artist');
    }
    out.add(query);
    out.addAll(_searchVariants(query));
    return out;
  }

  // ── 搜尋 + 下載一步到位（取代 resolveStream + downloadAudio） ──
  /// 用 yt-dlp 的 ytsearch: 一次搞定搜尋+下載，避免雙重 HTTP 被 YouTube bot 偵測。
  Future<String?> searchAndDownload(
    String query, {
    required String outputPath,
    String format = 'mp3',
    void Function(String? title)? onTitle,
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
    void Function(String err)? onError,
    bool bypassMatchedCache = false,
  }) async {
    onProgress?.call(0.05);
    // 比對前確保繁簡轉換器已載入（GUI 管線會先載；CLI 沒有，靠這裡 lazy 載）。
    await _ensureConverter();
    // 先前已確認找不到：不再花搜尋與退避，直接跳過（成功後會自動解除）。
    // 有別名時不跳過：別名代表換了搜尋方式，值得再試。
    final aliases = await _loadAliases();
    final hasAlias =
        (aliases[query.split(' - ').first.trim()] ?? '').isNotEmpty;
    if (!hasAlias &&
        (await _loadMisses()).containsKey(_matchedKey(query))) {
      _log.i('先前已確認找不到，跳過: $query');
      onError?.call('先前已確認找不到，跳過不再搜尋: $query（CLI misses clear 可重試）');
      return null;
    }
    final dlDir = Directory.systemTemp.createTempSync('yt_dl_');
    final dlTemp = '${dlDir.path}\\audio';

    final baseArgs = [
      '-x',
      '--audio-format', format,
      '-f', 'ba/b',
      '--no-playlist',
      '--no-overwrites',
      '--no-check-certificates',
      // 不要強制 player_client=mweb：該客戶端的 https 格式需要 GVS PO Token，
      // 沒有 token 時 yt-dlp 會把格式全部跳過（只印一行 WARNING），
      // 結果是「exit 0 卻沒有產出檔案」。
      // 2026-10-17 實測：「假性愛 - 薇薇」因此完全抓不到，同樣參數去掉
      // 這行就成功。讓 yt-dlp 自己挑可用的 client 比指定沒 token 的可靠。
      '-o', '$dlTemp.%(ext)s',
      '--retries', '3',
      '--fragment-retries', '10',
      '--socket-timeout', '60',
      '--skip-unavailable-fragments',
      // 刻意不加 --ignore-errors：它會把下載失敗也當成功（exit 0），
      // 造成「沒有檔案」卻看不出真正原因。
      '--add-header', 'User-Agent:Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
      '--add-header', 'Accept-Language:zh-TW,zh;q=0.9,en;q=0.5',
      '--print', 'after_move:filepath',  // 輸出最終檔案路徑
      // 關掉更新檢查：它會在 stderr 最後留一行
      // "To suppress this warning, add --no-update"，剛好蓋掉真正的錯誤訊息
      // （2026-10-16 實測：403 Forbidden 被這句警告取代）。
      '--no-update',
      // 請求間隔 1s：大量搜尋/下載時 YouTube 會軟限流（cookie 也擋不了，
      // 實測重建第二輪搜不到幾首就觸發），拉開間隔降低觸發率。
      '--sleep-requests', '1',
    ];

    // 加入餅乾（如果有的話）
    final searchCookies = _findCookies();
    if (searchCookies != null) {
      baseArgs.addAll(['--cookies', searchCookies]);
    }

    try {
      // 搜尋無結果時換查詢詞。YouTube 的搜尋對中文關鍵字很挑，
      // 實測（2026-10-17）：
      //   「假性愛」      -> 0 個結果
      //   「假性愛 薇薇」 -> 0 個結果
      //   「假性愛 歌詞」 -> 5 個結果，第一筆就是目標
      // 先用便宜的 flat-playlist 探詢確認，再決定要不要換詞
      // （比直接下載失敗後才換詞省時間，也不影響原本能工作的流程）。
      // 搜尋後挑標題最吻合的結果再下載：ytsearch1 直接下第一筆在登入
      // 個人化排序下常命中別首歌（實測下到 BOYNEXTDOOR/BIDO 的別首歌，
      // 再被標籤去重隔離，每輪白下載）。分數太低就失敗，不下錯首歌。
      String? pickedUrl;
      String? pickedId;
      String? pickedTitle;
      var fromMatched = false;
      if (!bypassMatchedCache) {
        final matched = await _loadMatched();
        final hid = matched[_matchedKey(query)]?['id']?.toString();
        if (hid != null && hid.isNotEmpty) {
          pickedId = hid;
          pickedUrl = 'https://www.youtube.com/watch?v=$hid';
          fromMatched = true;
          _log.i('配對快取命中，跳過搜尋: $query -> $hid');
        }
      }
      if (!fromMatched) {
        for (final q in buildQueries(query, aliases)) {
          final entries = await _searchEntries(baseArgs, q);
          Map<String, dynamic>? best;
          var bestScore = -1;
          for (final e in entries) {
            final sc = scoreSearchEntry(q, e);
            print('[search] score=$sc id=${e['id']} title=${e['title']}');
            if (sc > bestScore) {
              bestScore = sc;
              best = e;
            }
          }
          final bid = best?['id']?.toString();
          if (best != null && bestScore >= 60 && bid != null && bid.isNotEmpty) {
            pickedUrl = 'https://www.youtube.com/watch?v=$bid';
            pickedId = bid;
            pickedTitle = best['title']?.toString();
            _log.i('搜尋「$q」命中（分數 $bestScore）: ${best['title']}');
            break;
          }
        }
        if (pickedId != null) {
          final matched = await _loadMatched();
          matched[_matchedKey(query)] = {'id': pickedId, 'title': pickedTitle};
          _matchedDirty = true;
          unawaited(_saveMatched());
          // 這次找到了：解除先前的失敗記錄。
          unawaited(clearMiss(query));
        }
      }
      if (pickedUrl == null) {
        // 記錄失敗：下次 pipeline 不再重試這首（別名或 misses clear 後會再試）。
        unawaited(recordMiss(query));
        onError?.call('搜尋不到符合的影片（避免下錯首歌）: $query');
        return null;
      }
      final proc = await _startYtDlp([...baseArgs, pickedUrl]);


      String lastErr = '';
      String? finalPath;
      double lastPct = 0;
      proc.stdout.transform(const SystemEncoding().decoder).transform(const LineSplitter()).listen((line) {
        // --print after_move:filepath 會輸出最終路徑
        if (line.contains('\\') || line.contains('/')) {
          finalPath = line.trim();
        }
      });
      proc.stderr.transform(const SystemEncoding().decoder).transform(const LineSplitter()).listen((line) {
        // 累積完整 stderr：只留最後一行會洗掉關鍵錯誤（如 requested format）。
        lastErr = '$lastErr\n$line';
        if (lastErr.length > 4000) lastErr = lastErr.substring(lastErr.length - 4000);
        // 解析下載百分比：[download]  45.2% of ... → onProgress(0.1~0.9)
        final pctMatch = RegExp(r'\[download\]\s+([\d.]+)%').firstMatch(line);
        if (pctMatch != null) {
          final pct = ((double.tryParse(pctMatch.group(1)!) ?? 0).clamp(0.0, 100.0)).toDouble();
          if (pct >= lastPct) {
            lastPct = pct;
            onProgress?.call(0.1 + pct / 100 * 0.8);
          }
        }
        // 從 stderr 解析標題
        if (line.contains('[download] Destination:')) {
          final titleMatch = RegExp(r'Destination: .+\\(.+)$').firstMatch(line);
          if (titleMatch != null) {
            onTitle?.call(titleMatch.group(1)?.replaceAll(RegExp(r'\.\w+$'), ''));
          }
        }
      });

      // 等待 yt-dlp 完成，每秒檢查 cancel（取代舊的 180s timeout）
      final exitFuture = proc.exitCode;
      final completer = Completer<int>();
      final timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (isCancelled?.call() == true && !completer.isCompleted) {
          proc.kill();
          completer.complete(-1);
        }
      });
      // 逾時從 180s 降到 45s（與 podcast_service 同步）：
      // 字幕下載本該秒級完成，180 秒代表 yt-dlp 卡住。逾時後會 fallback
      // 走 Groq 轉錄，快速失敗遠比乾等划算。PA_YT_SUBS_TIMEOUT 可覆寫。
      var timeoutDone = false;
      final _ = Future.delayed(
        Duration(
            seconds: int.tryParse(
                    Platform.environment['PA_YT_SUBS_TIMEOUT'] ?? '') ??
                45),
        () {
          if (!completer.isCompleted && !timeoutDone) {
            proc.kill();
            completer.complete(-1);
          }
        });
      exitFuture.then((c) {
        if (!completer.isCompleted) completer.complete(c);
      });
      final code = await completer.future;
      timer.cancel();
      timeoutDone = true;

      onProgress?.call(0.9);

      if (code != 0) {
        _log.w('yt-dlp 搜尋下載失敗 (exit $code): $lastErr');
        if (fromMatched && !bypassMatchedCache) {
          // 配對來源失效（下架/被擋）：清快取改走搜尋重試一次。
          final matched = await _loadMatched();
          matched.remove(_matchedKey(query));
          _matchedDirty = true;
          unawaited(_saveMatched());
          return searchAndDownload(
            query,
            outputPath: outputPath,
            format: format,
            onTitle: onTitle,
            onProgress: onProgress,
            isCancelled: isCancelled,
            onError: onError,
            bypassMatchedCache: true,
          );
        }
        onError?.call(_summarizeYtDlpError(lastErr, code));
        _safeDeleteDir(dlDir);
        return null;
      }

      // 找到輸出檔案
      File? found;
      if (finalPath != null && await File(finalPath!).exists()) {
        found = File(finalPath!);
      } else {
        // fallback: 掃描 temp 目錄
        await for (final f in dlDir.list()) {
          if (f is File && !f.path.endsWith('.part') && !f.path.endsWith('.temp')) {
            found = f;
            break;
          }
        }
      }

      if (found == null || !await found.exists()) {
        _log.w('yt-dlp 找不到輸出檔案');
        onError?.call(_summarizeYtDlpError(lastErr, code));
        _safeDeleteDir(dlDir);
        return null;
      }

      final fileSize = await found.length();
      if (fileSize < 1024) {
        _log.w('yt-dlp 輸出檔案太小 (${fileSize}B)');
        onError?.call('輸出檔案太小 (${fileSize}B)，可能被 YouTube 擋下');
        _safeDeleteDir(dlDir);
        return null;
      }

      final outDir = Directory(File(outputPath).parent.path);
      if (!await outDir.exists()) await outDir.create(recursive: true);
      await _moveFile(found, outputPath);

      onProgress?.call(1.0);
      _log.i('yt-dlp 下載完成: ${outputPath.split('\\').last} (${fileSize ~/ 1024}KB)');
      return outputPath;
    } catch (e) {
      _log.e('yt-dlp 異常: $e');
      onError?.call('yt-dlp 異常: $e');
      return null;
    } finally {
      try { _safeDeleteDir(dlDir); } catch (_) {}
    }
  }

  /// 扁平搜尋取前 5 筆候選（id/title/channel），不下載。
  /// 只沿用 baseArgs 裡的 header 與 cookies（與下載相同的搜尋環境）。
  static Future<List<Map<String, dynamic>>> _searchEntries(
      List<String> baseArgs, String query) async {
    try {
      final keep = <String>[];
      for (var i = 0; i < baseArgs.length; i++) {
        if ((baseArgs[i] == '--add-header' || baseArgs[i] == '--cookies') &&
            i + 1 < baseArgs.length) {
          keep
            ..add(baseArgs[i])
            ..add(baseArgs[i + 1]);
        }
      }
      final proc = await _startYtDlp([
        ...keep,
        '--flat-playlist',
        '-J',
        '--no-update',
        '--sleep-requests', '1',
        'ytsearch5:$query',
      ]);
      final buf = StringBuffer();
      proc.stdout
          .transform(const SystemEncoding().decoder)
          .listen(buf.write);
      final code = await proc.exitCode.timeout(const Duration(seconds: 30));
      if (code != 0) return const [];
      final decoded = jsonDecode(buf.toString()) as Map<String, dynamic>;
      final entries = decoded['entries'] as List<dynamic>? ?? const [];
      return entries
          .whereType<Map<String, dynamic>>()
          // 首播中（is_upcoming）的影片現在下不了，排除避免每輪白試下載。
          .where((e) => e['live_status'] != 'is_upcoming')
          .toList(growable: false);
    } catch (e) {
      print('[search] entries fail: $e');
      return const [];
    }
  }

  /// 搜尋結果與期望歌名的吻合分數（越高越好）。
  /// 標題核心（去括號段）完整包含 +60、歌手命中 +30、頻道全等 +10。
  static int scoreSearchEntry(String query, Map<String, dynamic> e) {
    final parts = query.split(' - ');
    final coreTitle = _stripBrackets(parts.first).trim();
    var firstArtist = '';
    if (parts.length > 1) {
      firstArtist =
          parts.sublist(1).join(' - ').split(RegExp(r'[,，、]')).first;
    }
    // 兩邊都先轉繁體再比對：YouTube 上大量中文標題是簡體，
    // 不轉的話「手卷烟」永遠比不上「手卷煙」（實測 OpenCC：手卷烟→手卷煙）。
    // 轉換器未載入時 toTraditional 原樣回傳，安全。
    final cc = ChineseConverter.instance;
    final ct = CoverCache.norm(cc.toTraditional(coreTitle));
    final ca = CoverCache.norm(cc.toTraditional(firstArtist));
    final et = CoverCache.norm(cc.toTraditional('${e['title'] ?? ''}'));
    final ch = CoverCache.norm(cc.toTraditional('${e['channel'] ?? e['uploader'] ?? ''}'));
    var score = 0;
    if (ct.isNotEmpty && et.contains(ct)) {
      score += 60;
    } else if (ct.length >= 4 && et.contains(ct.substring(0, 4))) {
      score += 25;
    }
    if (ca.isNotEmpty && (et.contains(ca) || ch.contains(ca))) score += 30;
    if (ca.isNotEmpty && ch == ca) score += 10;
    return score;
  }

  static bool _converterTried = false;

  /// 只嘗試一次：載入失敗（無 assets 的環境）就維持原樣比對，不影響下載。
  static Future<void> _ensureConverter() async {
    if (_converterTried) return;
    _converterTried = true;
    try {
      await ChineseConverter.instance.load();
    } catch (_) {}
  }

  /// 去掉所有括號段（半形/全形、方括號、書名號，支援巢狀）。
  /// Spotify 標題常混用「棠棣賦（黎明曙光版） [電視劇《兩京十五日》主題曲]」，
  /// 只用單一正則會在巢狀處斷錯（實測核心標題變成「棠棣賦 主題曲]」）。
  static String _stripBrackets(String s) {
    const opens = '（([［《';
    const closes = '）)]］》';
    final out = StringBuffer();
    var depth = 0;
    for (final ch in s.split('')) {
      if (opens.contains(ch)) {
        depth++;
      } else if (closes.contains(ch)) {
        if (depth > 0) depth--;
      } else if (depth == 0) {
        out.write(ch);
      }
    }
    return out.toString();
  }

  /// 搜尋無結果時的替代查詢詞。
  ///
  /// 依序：去掉歌手後綴 → 加「歌詞」→ 加 official。
  static List<String> _searchVariants(String query) {
    final title =
        query.contains(' - ') ? query.split(' - ').first.trim() : query.trim();
    final out = <String>[];
    if (title.isNotEmpty && title != query) out.add(title);
    if (title.isNotEmpty) {
      out.add('$title 歌詞');
      out.add('$title official');
    }
    return out;
  }

  /// 把 yt-dlp 冗長 stderr 濃縮成 UI 可讀的一行原因。
  static String _summarizeYtDlpError(String stderr, int exitCode) {
    final lines = stderr
        .split('\n')
        .map((l) => l.replaceAll(RegExp(r'^\s*\[.*?\]\\s*'), '').trim())
        .where((l) => l.isNotEmpty)
        .toList();

    // 先把「無害的雜訊」剔掉。yt-dlp 最後一行常常是
    // "To suppress this warning, add --no-update to your command/config"
    // ——那是更新檢查提示，不是失敗原因。舊版取最後一行當錯誤訊息，
    // 結果真正的 "HTTP Error 403: Forbidden" 被蓋掉，
    // 使用者只看到一句無意義的警告（2026-10-16 實測）。
    const noise = <String>[
      'to suppress this warning',
      '--no-update',
      'latest version',
      'you can use',
    ];
    final meaningful = lines
        .where((l) => !noise.any((n) => l.toLowerCase().contains(n)))
        .toList();
    final pool = meaningful.isNotEmpty ? meaningful : lines;

    // 優先找關鍵字：bot 驗證 / cookies / format / 403 / timeout。
    for (final l in pool.reversed) {
      final low = l.toLowerCase();
      if (low.contains('not a bot') || low.contains('sign in to confirm')) {
        return 'YouTube 要求登入驗證 (bot check)：請更新 yt_cookies.txt（需登入 YouTube 後匯出）';
      }
      if (low.contains('cookies')) return l.length > 200 ? l.substring(0, 200) : l;
      if (low.contains('requested format')) return 'requested format 不可用，已跳過';
      if (low.contains('403') || low.contains('forbidden')) {
        return 'YouTube 403 拒絕：疑似 IP 被擋或 cookies 失效';
      }
      if (low.contains('unable to download')) {
        return '無法下載：${l.length > 160 ? l.substring(0, 160) : l}';
      }
      if (low.contains('timeout') || low.contains('timed out')) return '連線逾時：請重試';
      if (low.contains('unavailable') || low.contains('private') || low.contains('deleted')) {
        return l.length > 200 ? l.substring(0, 200) : l;
      }
    }

    // exit 0 卻沒產出檔案 → 必須分辨「搜尋沒中」與「下載被擋」，兩者處理
    // 方式完全不同（前者換查詢詞就好，後者只能等或換 IP）。
    //
    // 實測（2026-10-16）：403 常常在 exit 0 的情況下發生（yt-dlp 抓完
    // 串流時才 403），舊版一律說「搜尋可能沒中」→ 誤導排查方向。
    if (exitCode == 0) {
      final hay = pool.join(' ').toLowerCase();
      if (hay.contains('403') || hay.contains('forbidden')) {
        return 'YouTube 拒絕下載串流 (403)：影片本身可能有限制，或 IP 被暫時'
            '封鎖；搜尋是找得到的，稍後重試通常就過';
      }
      if (hay.contains('premieres') || hay.contains('live stream')) {
        return '影片尚未發布或正在直播，等發布後再下載';
      }
      if (hay.contains('is not available') || hay.contains('no results')) {
        return 'YouTube 搜尋沒有結果：這首歌可能沒有官方音軌';
      }
      return 'yt-dlp 正常結束但沒有產出音檔（搜尋無結果或串流被擋）';
    }

    if (lines.isNotEmpty) {
      final last = lines.last;
      final short = last.length > 200 ? last.substring(last.length - 200) : last;
      return '$short (exit $exitCode)';
    }
    return 'yt-dlp 失敗 (exit $exitCode)，詳見 logs';
  }

  /// 跨磁碟 rename 會拋 FileSystemException（systemTemp vs 音樂庫不同碟）：
  /// 失敗改 copy+delete，下載成功不再回報 null。
  static Future<void> _moveFile(File src, String dest) async {
    if (await File(dest).exists()) await File(dest).delete();
    try {
      await src.rename(dest);
    } on FileSystemException {
      await src.copy(dest);
      try { await src.delete(); } catch (_) {}
    }
  }

  /// 刪除暫存目錄，**失敗不拋**。
  ///
  /// yt-dlp 結束後檔案鎖還沒釋放是常見的（Windows 上尤其如此），
  /// 直接 deleteSync 會丟 PathAccessException，把「音檔沒找到」這種
  /// 真正的失敗原因蓋掉（2026-10-15 實測）。清理失敗只是留下 temp 垃圾，
  /// 讓呼叫端看到真正的原因比較重要。
  static void _safeDeleteDir(Directory dir) {
    // 同步函式沒有可用的 sleep，所以只重試一次；還是不行就放棄，
    // 讓 temp 由系統清理。絕對不能把例外往上丟——那會蓋掉真正的失敗原因。
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
        return;
      } catch (_) {}
    }
  }

  /// Windows 上 yt-dlp 可能是 .bat shim（CreateProcess 不跑腳本），
  /// 而且從 Explorer 啟動的行程繼承的 PATH 常不含 Python\Scripts。
  ///
  /// 舊版 bug：catch 裡的重試寫成 `runInShell: false`（跟 try 的一樣），
  /// 所以「改用 shell 重試」根本沒換 anything —— 只要 PATH 沒有 yt-dlp
  /// 就一定失敗（2026-10-15 實測 43 首全部下載失敗）。
  ///
  /// 現在依序嘗試：裸名 → shell → 常見安裝路徑 → `python -m yt_dlp`。
  /// Start yt-dlp process with proper argument handling on Windows.
  /// Avoids shell mode to prevent argument mangling (e.g., User-Agent parentheses).
  static Future<Process> _startYtDlp(List<String> args) async {
    // 注意：不要先試裸名 'yt-dlp'——PATH 第一個常是 Scoop/Chocolatey 的
    // shim stub，它從 GUI 行程（無主控台）啟動時會印「Could not determine
    // if target is a GUI app」並拆壞含括號/空格的參數（如 User-Agent），
    // yt-dlp 整批 exit 1。先挑明確的真 exe，shim 路徑直接略過。
    final localAppData =
        Platform.environment['LOCALAPPDATA'] ?? r'C:\Users\$USERNAME\AppData\Local';
    final userProfile = Platform.environment['USERPROFILE'] ?? '';
    final programFiles = Platform.environment['PROGRAMFILES'] ?? r'C:\Program Files';
    final programFilesX86 = Platform.environment['PROGRAMFILES(X86)'] ?? r'C:\Program Files (x86)';
    final candidates = <String>[
      // Python Scripts（pip 安裝的啟動器，真控制台程式）
      r'\$localAppData\Programs\Python\Python311\Scripts\yt-dlp.exe',
      r'\$localAppData\Programs\Python\Python312\Scripts\yt-dlp.exe',
      r'\$localAppData\Programs\Python\Python313\Scripts\yt-dlp.exe',
      r'\$localAppData\Programs\Python\Python310\Scripts\yt-dlp.exe',
      r'\$localAppData\Programs\Python\Python39\Scripts\yt-dlp.exe',
      r'C:\Python311\Scripts\yt-dlp.exe',
      r'C:\Python312\Scripts\yt-dlp.exe',
      r'C:\Python310\Scripts\yt-dlp.exe',
      r'C:\Python39\Scripts\yt-dlp.exe',
      // WinGet 連結與套件目錄（真 exe）
      r'\$localAppData\Microsoft\WinGet\Links\yt-dlp.exe',
      // pipx
      r'\$localAppData\pipx\venvs\yt-dlp\Scripts\yt-dlp.exe',
      r'\$userProfile\.pipx\venvs\yt-dlp\Scripts\yt-dlp.exe',
      // System paths
      r'C:\Windows\yt-dlp.exe',
      r'C:\Windows\System32\yt-dlp.exe',
      // Program Files
      r'\$programFiles\yt-dlp\yt-dlp.exe',
      r'\$programFilesX86\yt-dlp\yt-dlp.exe',
      // User profile local bin
      r'\$userProfile\.local\bin\yt-dlp.exe',
      r'\$localAppData\bin\yt-dlp.exe',
    ];
    try {
      final pkgs = Directory('$localAppData\\Microsoft\\WinGet\\Packages');
      if (pkgs.existsSync()) {
        for (final e in pkgs.listSync(followLinks: false)) {
          if (e is Directory) {
            final f = File('${e.path}\\yt-dlp.exe');
            if (f.existsSync()) candidates.add(f.path);
          }
        }
      }
    } catch (_) {}

    bool isShim(String path) {
      final n = path.toLowerCase().replaceAll('/', '\\');
      return n.contains('\\shims\\') || n.contains('\\chocolatey\\bin\\');
    }

    for (final raw in candidates) {
      final path = raw
          .replaceAll(r'\$localAppData', localAppData)
          .replaceAll(r'\$userProfile', userProfile)
          .replaceAll(r'\$programFiles', programFiles)
          .replaceAll(r'\$programFilesX86', programFilesX86)
          .replaceAll(r'\$USERNAME', Platform.environment['USERNAME'] ?? '');
      if (isShim(path)) continue;
      if (File(path).existsSync()) {
        try {
          _log.i('yt-dlp path: $path');
          return await Process.start(path, args, runInShell: false);
        } catch (_) {}
      }
    }

    // python -m yt_dlp（次選）：真 python 行程，不經任何 shim。
    for (final py in ['python', 'py']) {
      try {
        return await Process.start(py, ['-m', 'yt_dlp', ...args],
            runInShell: false);
      } catch (_) {}
    }

    // where 找（濾掉 shim 路徑，同上理由）。
    try {
      final whereResult = await ProcessRunner.run('where', ['yt-dlp'],
          timeout: const Duration(seconds: 10));
      if (whereResult.exitCode == 0) {
        for (final line in (whereResult.stdout as String).split('\n')) {
          final trimmed = line.trim();
          if (trimmed.isNotEmpty &&
              trimmed.endsWith('.exe') &&
              !isShim(trimmed)) {
            try {
              return await Process.start(trimmed, args, runInShell: false);
            } catch (_) {}
          }
        }
      }
    } catch (_) {}

    // 最後才試裸名（PATH 若是真 exe 尚可；shim 情境前面已避開）。
    try {
      return await Process.start('yt-dlp', args, runInShell: false);
    } catch (_) {}
    throw ProcessException('yt-dlp', args,
        'yt-dlp not found in PATH or python -m yt_dlp', 127);
  }

static String? _cookiesPath;
  static String? _findCookies() {
    if (_cookiesPath != null) return _cookiesPath;
    final home = Platform.environment['USERPROFILE'] ?? '';
    final appData = Platform.environment['APPDATA'] ?? '';
    final paths = [
      '$home\\Desktop\\yt_cookies.txt',
      '$home\\Documents\\yt_cookies.txt',
      if (appData.isNotEmpty) '$appData\\playlist-admin\\yt_cookies.txt',
    ];
    for (final p in paths) {
      if (File(p).existsSync()) { _cookiesPath = p; return p; }
    }
    return null;
  }

  /// 用 yt-dlp CLI 下載 YouTube 音訊。
  /// 使用 temp 目錄避免路徑問題，完成後移到 outputPath。
  Future<String?> downloadAudio(
    String audioUrl, {
    required String outputPath,
    String format = 'mp3',
    void Function(double progress)? onProgress,
    String? videoId,
    void Function(String err)? onError,
  }) async {
    final ytUrl = videoId != null ? 'https://www.youtube.com/watch?v=$videoId' : audioUrl;
    onProgress?.call(0.1);

    // 用 temp 目錄避免路徑/副檔名問題
    final dlDir = Directory.systemTemp.createTempSync('yt_dl_');
    final dlTemp = '${dlDir.path}\\audio';

    // mweb player client: 目前唯一可用的下載路徑（android_vr 被 403, web 只有圖片）。
    final baseArgs = [
      '-x',
      '--audio-format', format,
      '-f', 'ba/b',
      '--no-playlist',
      '--no-overwrites',
      '--no-check-certificates',
      // 同上：mweb client 需要 GVS PO Token，沒有時格式全被跳過
      '-o', '$dlTemp.%(ext)s',
      '--retries', '3',
      '--fragment-retries', '10',
      '--socket-timeout', '60',
      '--skip-unavailable-fragments',
      '--add-header', 'User-Agent:Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
      '--add-header', 'Accept-Language:zh-TW,zh;q=0.9,en;q=0.5',
    ];

    // 加入餅乾（如果有的話）
    final cookies = _findCookies();
    if (cookies != null) {
      baseArgs.addAll(['--cookies', cookies]);
    }

    try {
      // 第一輪：標準下載（_startYtDlp 內優先無 shell，防 URL 的 & 被切斷）
      var proc = await _startYtDlp([...baseArgs, ytUrl]);
      var errBuf = StringBuffer();
      proc.stderr.transform(const SystemEncoding().decoder).transform(const LineSplitter()).listen((line) {
        errBuf.writeln(line);
        if (errBuf.length > 4000) {
          errBuf = StringBuffer(errBuf.toString().substring(errBuf.length - 4000));
        }
      });
      var code = await proc.exitCode.timeout(
        const Duration(seconds: 180),
        onTimeout: () { proc.kill(); return -1; },
      );

      // 第一輪失敗 → 降級 fallback（只換 -f，其餘設定含 cookies/headers 沿用，
      // 否則降級反而更容易被 bot 擋）。
      if (code != 0 && errBuf.toString().contains('requested format is not available')) {
        _log.w('yt-dlp 格式不可用，嘗試 fallback');
        final fallbackArgs = [...baseArgs];
        final fIdx = fallbackArgs.indexOf('-f');
        // 第一層：最差的分離影音；第二層（若仍失敗）：worst 合成流
        fallbackArgs[fIdx + 1] = 'worstvideo[ext=mp4]+worstaudio/best';
        proc = await _startYtDlp([...fallbackArgs, ytUrl]);
        errBuf = StringBuffer();
        proc.stderr.transform(const SystemEncoding().decoder).transform(const LineSplitter()).listen((line) {
          errBuf.writeln(line);
          if (errBuf.length > 4000) {
            errBuf = StringBuffer(errBuf.toString().substring(errBuf.length - 4000));
          }
        });
        code = await proc.exitCode.timeout(
          const Duration(seconds: 180),
          onTimeout: () { proc.kill(); return -1; },
        );

        // 第二層 fallback：只有 muxed 格式的影片（無獨立 audio stream）
        if (code != 0) {
          _log.w('yt-dlp 分離格式仍不可用，改用 worst 合成流');
          final muxedArgs = [...baseArgs];
          final mi = muxedArgs.indexOf('-f');
          muxedArgs[mi + 1] = 'worst';
          proc = await _startYtDlp([...muxedArgs, ytUrl]);
          errBuf = StringBuffer();
          proc.stderr.transform(const SystemEncoding().decoder).transform(const LineSplitter()).listen((line) {
            errBuf.writeln(line);
            if (errBuf.length > 4000) {
              errBuf = StringBuffer(errBuf.toString().substring(errBuf.length - 4000));
            }
          });
          code = await proc.exitCode.timeout(
            const Duration(seconds: 180),
            onTimeout: () { proc.kill(); return -1; },
          );
        }
      }

      onProgress?.call(0.9);

      if (code != 0) {
        final lastErr = errBuf.toString();
        _log.w('yt-dlp 失敗 (exit $code): ${lastErr.length > 300 ? lastErr.substring(lastErr.length - 300) : lastErr}');
        onError?.call(_summarizeYtDlpError(lastErr, code));
        _safeDeleteDir(dlDir);
        return null;
      }

      // 找到 yt-dlp 輸出的檔案（副檔名可能不同）
      File? found;
      await for (final f in dlDir.list()) {
        if (f is File && !f.path.endsWith('.part') && !f.path.endsWith('.temp')) {
          found = f;
          break;
        }
      }

      if (found == null || !await found.exists()) {
        _log.w('yt-dlp 找不到輸出檔案');
        _safeDeleteDir(dlDir);
        return null;
      }

      final fileSize = await found.length();
      if (fileSize < 1024) {
        _log.w('yt-dlp 輸出檔案太小 (${fileSize}B)，可能下載失敗');
        _safeDeleteDir(dlDir);
        return null;
      }

      // 確保目標目錄存在
      final outDir = Directory(File(outputPath).parent.path);
      if (!await outDir.exists()) await outDir.create(recursive: true);

      // 移動到目標路徑（跨磁碟自動降級 copy+delete）
      await _moveFile(found, outputPath);

      onProgress?.call(1.0);
      _log.i('yt-dlp 下載完成: ${outputPath.split('\\').last} (${fileSize ~/ 1024}KB)');
      return outputPath;
    } catch (e) {
      _log.e('yt-dlp 異常: $e');
      onError?.call('yt-dlp 異常: $e');
      return null;
    } finally {
      try { _safeDeleteDir(dlDir); } catch (_) {}
    }
  }

  /// 給 Pipeline 診斷用：回傳目前找到的 cookies 路徑（若無則 null）。
  static String? get cookiesPathForDiag => _findCookies();

  void close() {
    _closed = true;
  }
}

/// 搜尋結果。
class YoutubeSearchResult {
  final String videoId;
  final String title;
  final String author;
  final Duration duration;
  final String thumbnailUrl;

  const YoutubeSearchResult({
    required this.videoId,
    required this.title,
    required this.author,
    required this.duration,
    required this.thumbnailUrl,
  });
}

/// 直鏈＋容器副檔名（m4a 或 webm）：播放直接開 URL，下載存 `stem.ext`。
class AudioDirect {
  final String url;
  final String ext;
  const AudioDirect({required this.url, required this.ext});
}

/// 解析後的串流結果（含可播放 URL）。
class YoutubeStreamResult extends YoutubeSearchResult {
  final String audioUrl;
  final String ext; // 容器副檔名（m4a/webm），手機 tee 快取存檔用

  const YoutubeStreamResult({
    required super.videoId,
    required super.title,
    required super.author,
    required super.duration,
    required super.thumbnailUrl,
    required this.audioUrl,
    this.ext = '',
  });
}
