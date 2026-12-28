import 'dart:io';

import '../models/playlist_item.dart';
import '../models/podcast_episode.dart';
import '../plugins/js_host/js_plugin_host.dart';
import 'audio_exts.dart';
import 'config_service.dart';
import 'fs_paths.dart';
import 'podcast_service.dart';
import 'stream_server.dart';
import 'sync_client.dart';
import 'youtube_service.dart';
import 'package:http/http.dart' as http;

/// 解析結果（只回資料，不開檔；由呼叫端套狀態並開啟）。
class ResolvedPlayback {
  final String uri;
  final String kindLabel;
  final String sourceDetail;
  final String? thumbnailUrl;
  const ResolvedPlayback({
    required this.uri,
    required this.kindLabel,
    required this.sourceDetail,
    this.thumbnailUrl,
  });
}

/// 播放來源解析的純函式集合（Phase 3-1）：只做字串/路徑/XML 解析，不碰播放器狀態。
/// PlayerController 保留同名 wrapper 委派，行為與呼叫端簽章不變。
class PlaybackSources {
  PlaybackSources._();

  /// 清掉串流查詢尾巴懸空分隔符（artists 空時曾產生「title - 」→ 404）。
  static String cleanStreamQuery(String query) =>
      query.trim().replaceAll(RegExp(r'\s*-\s*$'), '').trim();

  /// 離線時串流受阻的狀態列文字（純函式，可單測）。
  static String offlineStreamStatus(String title) =>
      '離線：無法串流「$title」（本機沒有這首；連線後再試，或先下載成離線可播）';

  static String _stemOf(String path) =>
      Uri.file(path).pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');

  /// 檔名慣例「曲名 - 歌手」（R13 修正）：下載命名 `'$title - $artist'`
  /// （spotify_scraper／file_renamer／metadata_enricher 三處一致），
  /// 曲名取第一段。與 PlaylistParser.loadLocalItems 同切法。
  static String titleFromPath(String path) {
    final stem = _stemOf(path);
    if (stem.contains(' - ')) {
      return stem.split(' - ').first.trim();
    }
    return stem;
  }

  /// 檔名慣例「曲名 - 歌手」（R13 修正）：歌手取第一個「 - 」之後
  /// （其後所有段併回歌手欄，與 loadLocalItems 一致）。
  /// 舊版註解誤稱「Artist - Title」段序，屬歷史共業（見 R7/R13）。
  static String artistFromPath(String path) {
    final stem = _stemOf(path);
    if (stem.contains(' - ')) {
      return stem.split(' - ').sublist(1).join(' - ').trim();
    }
    return '';
  }

  /// RSS XML → 集數清單（title + audio URL），只留 .mp3/.m4a 或含 audio 者。
  static List<Map<String, String>> parseRssEpisodes(String xml) {
    final episodes = <Map<String, String>>[];
    final itemPattern = RegExp(r'<item>(.*?)</item>', dotAll: true);
    final titlePattern =
        RegExp(r'<title><!\[CDATA\[(.*?)\]\]></title>|<title>(.*?)</title>');
    final urlPattern = RegExp(r'<enclosure[^>]+url="([^"]+)"');
    for (final match in itemPattern.allMatches(xml)) {
      final item = match.group(1)!;
      final titleMatch = titlePattern.firstMatch(item);
      final title =
          (titleMatch?.group(1) ?? titleMatch?.group(2) ?? '').trim();
      final urlMatch = urlPattern.firstMatch(item);
      final url = urlMatch?.group(1) ?? '';
      if (url.isNotEmpty &&
          (url.endsWith('.mp3') || url.endsWith('.m4a') || url.contains('audio'))) {
        episodes.add({'title': title, 'url': url});
      }
    }
    return episodes;
  }

  /// RSS channel 層封面 fallback：itunes:image → image/url。
  static String? channelCoverFromRss(String xml) =>
      RegExp(r'<itunes:image[^>]*href="([^"]+)"').firstMatch(xml)?.group(1) ??
      RegExp(r'<image>\s*<url>([^<]+)</url>\s*</image>', dotAll: true)
          .firstMatch(xml)
          ?.group(1);

  /// 經電腦轉播 URL：基址正規化 + token 查詢參數（mpv 不能帶標頭）。
  static String relayUrl(String host, String q, {required String token}) {
    final base = SyncClient.baseOf(host);
    final t = token.isNotEmpty ? '&token=${Uri.encodeComponent(token)}' : '';
    return '$base/relay-stream?q=${Uri.encodeComponent(q)}$t';
  }

  /// show 提示對回訂閱 key（精確/雙向包含第一命中）；訂閱 keys 由呼叫端注入。
  static String matchSubscribedShow(String hint, Iterable<String> subKeys) {
    if (hint.isEmpty) return hint;
    for (final k in subKeys) {
      if (k == hint || k.contains(hint) || hint.contains(k)) return k;
    }
    return hint;
  }

  /// 轉播前探活：GET /api/ping（帶 x-sync-token 標頭），token 由呼叫端傳入。
  static Future<bool> pingRelay(String host, {required String token}) async {
    try {
      final resp = await http
          .get(Uri.parse('${SyncClient.baseOf(host)}/api/ping'),
              headers: token.isNotEmpty ? {'x-sync-token': token} : const {})
          .timeout(const Duration(seconds: 3));
      return resp.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// 二段式解析並嘗試開啟：① YouTube 直連 ②（手機限定）經電腦轉播。
  /// [open] 由呼叫端實作（套狀態 + 開檔）；任一段 open 失敗自動掉下一段，
  /// 與舊 _playStreamDirect 行為一致。全部失敗回 false（錯誤文案由呼叫端設定）。
  static Future<bool> tryDirectOrRelay(
    String query, {
    required bool isMobile,
    required String lastSyncHost,
    required String token,
    required Future<void> Function(ResolvedPlayback candidate) open,
  }) async {
    final clean = cleanStreamQuery(query);
    final q = clean.isEmpty ? query : clean;
    try {
      final r = await YoutubeService.instance.resolveStreamDirect(q);
      if (r != null && r.audioUrl.isNotEmpty) {
        var uri = r.audioUrl;
        // 手機：走本機 tee 代理（邊播邊快取，之後同曲秒開）；快取關閉才直連。
        if (isMobile && ConfigService.instance.config.streamCacheEnabled) {
          try {
            await StreamServer.instance.start();
            uri =
                '${StreamServer.instance.baseUrl}/tee/${Uri.encodeComponent(r.videoId)}'
                '?q=${Uri.encodeComponent(q)}'
                '&ext=${Uri.encodeComponent(r.ext.isEmpty ? 'm4a' : r.ext)}';
          } catch (_) {}
        }
        try {
          await open(ResolvedPlayback(
            uri: uri,
            kindLabel: '線上串流（YouTube 直連）',
            sourceDetail: Uri.tryParse(r.audioUrl)?.host ?? '',
            thumbnailUrl: r.thumbnailUrl,
          ));
          return true;
        } catch (_) {}
      }
    } catch (_) {}
    // JS 音源插件備援（YouTube 失敗後、relay 之前；桌面手機都可用）。
    try {
      final js = await JsPluginHost.instance.resolveAudio(q);
      if (js != null) {
        final url = js['url'] as String;
        await open(ResolvedPlayback(
          uri: url,
          kindLabel: '線上串流（JS 插件 ${js['plugin']}）',
          sourceDetail: Uri.tryParse(url)?.host ?? '',
        ));
        return true;
      }
    } catch (_) {}
    if (isMobile) {
      try {
        final host = lastSyncHost.trim();
        if (host.isNotEmpty && await pingRelay(host, token: token)) {
          await open(ResolvedPlayback(
            uri: relayUrl(host, q, token: token),
            kindLabel: '線上串流（經電腦轉播）',
            sourceDetail: SyncClient.baseOf(host),
          ));
          return true;
        }
      } catch (_) {}
    }
    return false;
  }

  /// Jam 手機候選：自己的直連 → 經電腦轉播（房主 URL 由呼叫端最後兜底）。
  static Future<bool> tryJamCandidates({
    required String artist,
    required String title,
    required bool isMobile,
    required String lastSyncHost,
    required String token,
    required Future<void> Function(ResolvedPlayback candidate) open,
  }) async {
    if (!isMobile) return false;
    final q = '$artist $title'.trim();
    if (q.isEmpty) return false;
    try {
      final r = await YoutubeService.instance.resolveStreamDirect(q);
      if (r != null && r.audioUrl.isNotEmpty) {
        try {
          await open(ResolvedPlayback(
            uri: r.audioUrl,
            kindLabel: '一起聽（YouTube 直連）',
            sourceDetail: Uri.tryParse(r.audioUrl)?.host ?? '',
            thumbnailUrl: r.thumbnailUrl,
          ));
          return true;
        } catch (_) {}
      }
    } catch (_) {}
    // JS 音源插件備援（一起聽同鏈）。
    try {
      final js = await JsPluginHost.instance.resolveAudio(q);
      if (js != null) {
        final url = js['url'] as String;
        await open(ResolvedPlayback(
          uri: url,
          kindLabel: '一起聽（JS 插件 ${js['plugin']}）',
          sourceDetail: Uri.tryParse(url)?.host ?? '',
        ));
        return true;
      }
    } catch (_) {}
    try {
      final host = lastSyncHost.trim();
      if (host.isNotEmpty && await pingRelay(host, token: token)) {
        await open(ResolvedPlayback(
          uri: relayUrl(host, q, token: token),
          kindLabel: '一起聽（經電腦轉播）',
          sourceDetail: SyncClient.baseOf(host),
        ));
        return true;
      }
    } catch (_) {}
    return false;
  }
  /// 節目首集解析（Phase 3-3c）：訂閱 RSS → iTunes 兜底 → 抓 XML → 首集 + channel 封面。
  /// 成功回 (ep, cover, failure=null)；失敗回 failure=原狀態文案（cover 仍可能非 null，
  /// 與舊行為一致：channel 封面先套用才報找不到集數）。iTunes 命中的狀態文案經
  /// onStatus 即時回報（呼叫端套用 + notify）。HTTP 例外向上拋由呼叫端接住。
  static Future<({Map<String, String>? ep, String? cover, String? failure})>
      resolveLatestEpisode(String showName,
          {required void Function(String status) onStatus}) async {
    final cfg = ConfigService.instance.config;
    var rssUrl = cfg.podcastSubscriptions[showName];
    // 未訂閱的節目 → iTunes 搜同名節目拿 feed 兜底（訂閱清單外也能聽）。
    if (rssUrl == null || rssUrl.isEmpty) {
      try {
        final shows = await PodcastService.instance.searchPodcasts(showName);
        final hit = shows.where((s) => s.feedUrl.isNotEmpty).firstOrNull;
        if (hit != null) {
          rssUrl = hit.feedUrl;
          onStatus('載入 Podcast: $showName（未訂閱，iTunes 解析）');
        }
      } catch (_) {}
    }
    if (rssUrl == null || rssUrl.isEmpty) {
      return (
        ep: null,
        cover: null,
        failure: '找不到 RSS: $showName（未訂閱且 iTunes 無結果）'
      );
    }
    // Fetch RSS feed.
    final resp = await http
        .get(Uri.parse(rssUrl), headers: {'User-Agent': 'Mozilla/5.0'})
        .timeout(const Duration(seconds: 15));
    if (resp.statusCode != 200) {
      return (ep: null, cover: null, failure: 'RSS 載入失敗: ${resp.statusCode}');
    }
    // 封面 fallback 鏈：channel 層 itunes:image → 首個單集層 image →
    // 呼叫端卡片封面（coverUrl 參數已在入口設過，只在 RSS 有圖時覆蓋）。
    final chCover = PlaybackSources.channelCoverFromRss(resp.body);
    final episodes = PlaybackSources.parseRssEpisodes(resp.body);
    if (episodes.isEmpty) {
      return (ep: null, cover: chCover, failure: '找不到集數: $showName');
    }
    return (ep: episodes.first, cover: chCover, failure: null);
  }
}

/// 本機音樂庫 stem 索引（30 秒 TTL；Phase 3-2 自 PlayerController 搬入，語意不變）。
class LocalTrackIndex {
  Map<String, String> _stemIndex = {};
  DateTime _stemAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 目前索引（電台接歌直接列舉用）。
  Map<String, String> get stemIndex => _stemIndex;

  /// 確保 stem 索引新鮮（findLocalTrack 與電台共用）。
  Future<void> ensureFresh() async {
    final now = DateTime.now();
    if (now.difference(_stemAt).inSeconds <= 30 && _stemIndex.isNotEmpty) {
      return;
    }
    final idx = <String, String>{};
    try {
      final musicDir = Directory(ConfigService.instance.config.musicPath);
      if (await musicDir.exists()) {
        await for (final f
            in musicDir.list(recursive: true, followLinks: false)) {
          // 全站正規集合：m4a/webm 過渡檔也要認（播得到），同步會再換成 MP3。
          if (f is File && isAudioFile(f.path)) {
            idx[File(f.path).uri.pathSegments.last
                .replaceAll(RegExp(r'\.\w+$'), '')
                .toLowerCase()] = f.path;
          }
        }
      }
    } catch (_) {}
    _stemIndex = idx;
    _stemAt = now;
  }

  Future<String?> findLocalTrack(String query) async {
    await ensureFresh();
    final lower = query.toLowerCase();
    // Exact match first
    final hit = _stemIndex[lower];
    if (hit != null) return hit;
    // 標題唯一備援：藝人名不同字（品嫺/品妡）或手機歌單是舊檔名時，
    // 標題（' - ' 前段）在庫中唯一就認；同標題多位藝人（歧義）不認，避免播錯歌。
    final qTitle = lower.split(' - ').first.trim();
    if (qTitle.isNotEmpty) {
      String? titleHit;
      var ambiguous = false;
      for (final e in _stemIndex.entries) {
        if (e.key.split(' - ').first.trim() == qTitle) {
          if (titleHit != null && titleHit != e.value) {
            ambiguous = true;
            break;
          }
          titleHit = e.value;
        }
      }
      if (titleHit != null && !ambiguous) return titleHit;
    }
    // Then try exact stem match (query contains stem or vice versa, but only if both are substantial)
    for (final e in _stemIndex.entries) {
      if (e.key == lower) return e.value;
    }
    // Fallback to contains only if no exact match found
    for (final e in _stemIndex.entries) {
      if (e.key.contains(lower) && e.key.length <= lower.length + 5) {
        return e.value;
      }
      if (lower.contains(e.key) && lower.length <= e.key.length + 5) {
        return e.value;
      }
    }
    return null;
  }
}

/// Podcast 單集解析（feed 快取 + resolve 快取；Phase 3-2 自 PlayerController 搬入，
/// 快取語意逐字保留：10 分鐘 TTL、null 也快取、超過上限整批清空、key 只用標題）。
class EpisodeResolver {
  final Map<String, ({DateTime at, List<PodcastEpisode> eps})> _feedCache = {};
  final Map<String, ({DateTime at, PlaylistItem? item})> _resolveCache = {};

  Future<List<PodcastEpisode>> episodesCached(String feedUrl) async {
    final hit = _feedCache[feedUrl];
    if (hit != null &&
        DateTime.now().difference(hit.at) < const Duration(minutes: 10)) {
      return hit.eps;
    }
    final eps = (await PodcastService.instance.fetchEpisodes(feedUrl)).episodes;
    if (_feedCache.length > 64) _feedCache.clear();
    _feedCache[feedUrl] = (at: DateTime.now(), eps: eps);
    return eps;
  }

  Future<PlaylistItem?> findEpisodeByTitle(String title,
      {String? showHint}) async {
    final t = title.trim();
    if (t.isEmpty) return null;
    final mem = _resolveCache[t];
    if (mem != null &&
        DateTime.now().difference(mem.at) < const Duration(minutes: 10)) {
      return mem.item;
    }
    PlaylistItem? found;

    // Phase 1: subscribed feeds.
    final subs = ConfigService.instance.config.podcastSubscriptions;
    if (subs.isNotEmpty) {
      final results = await Future.wait(subs.entries.map((e) async {
        try {
          final eps = await episodesCached(e.value);
          for (final ep in eps) {
            if (ep.title == t && ep.audioUrl.startsWith('http')) {
              return epItem(ep.title, e.key, ep.audioUrl);
            }
          }
        } catch (_) {}
        return null;
      }));
      for (final r in results) {
        if (r != null) {
          found = r;
          break;
        }
      }
    }

    // Phase 2: iTunes search by show hint.
    final hint = (showHint ?? '').trim();
    if (found == null && hint.isNotEmpty) {
      try {
        final shows = await PodcastService.instance.searchPodcasts(hint);
        final feeds =
            shows.take(3).map((s) => s.feedUrl).where((u) => u.isNotEmpty);
        final results = await Future.wait(feeds.map((u) async {
          try {
            final eps = await episodesCached(u);
            for (final ep in eps) {
              if (ep.title == t && ep.audioUrl.startsWith('http')) {
                return epItem(
                    ep.title,
                    PlaybackSources.matchSubscribedShow(
                        hint,
                        ConfigService
                            .instance.config.podcastSubscriptions.keys),
                    ep.audioUrl);
              }
            }
          } catch (_) {}
          return null;
        }));
        for (final r in results) {
          if (r != null) {
            found = r;
            break;
          }
        }
      } catch (_) {}
    }

    if (_resolveCache.length > 256) _resolveCache.clear();
    _resolveCache[t] = (at: DateTime.now(), item: found);
    return found;
  }

  static PlaylistItem epItem(String title, String show, String audioUrl) =>
      PlaylistItem(
          name: title, artist: show, audioQuery: title, audioUrl: audioUrl,
          isEpisode: true);

  /// 找本機單集檔：podcasts\<節目>\（含對回的訂閱 key 資料夾）與根目錄。
  /// 找不到回 null；資料夾不存在時 podcastDir 會建（無害）。
  String? findLocalEpisode(String title, String show) {
    try {
      final safe = PodcastService.normalizeFileName(title);
      if (safe.isEmpty) return null;
      final roots = <String>{};
      final key = PlaybackSources.matchSubscribedShow(
          show, ConfigService.instance.config.podcastSubscriptions.keys);
      if (key.isNotEmpty) roots.add(PodcastService.instance.podcastDir(key));
      final raw = show.trim();
      if (raw.isNotEmpty) roots.add(PodcastService.instance.podcastDir(raw));
      roots.add(PodcastService.instance.podcastDir(''));
      for (final dir in roots) {
        for (final ext in ['mp3', 'm4a', 'mp4', 'wav', 'aac']) {
          final f = File(joinPath(dir, '$safe.$ext'));
          if (f.existsSync()) return f.path;
        }
      }
    } catch (_) {}
    return null;
  }
}


/// playItem 分支解析結果（區分命中哪條分支，PC 逐分支套用原有狀態操作）。
enum ItemResolutionKind {
  rssLocalEpisode,
  rssDirect,
  streamCachedFile,
  libraryFile,
  directLocalEpisode,
  resolvedEpisode,
  streamFallback,
}

class ItemResolution {
  final ItemResolutionKind kind;
  final String? path;
  final PlaylistItem? episode;
  const ItemResolution(this.kind, {this.path, this.episode});
}

/// 歌曲/單集查詢解析（Phase 3-3b）：只做查詢與判斷，不開檔、不動狀態。
/// 查詢順序與舊 playItem 分支逐字一致：RSS 本機單集 → RSS 直連 →
/// 串流快取 → 音樂庫 → 本機單集 → RSS 標題解析 → 串流兜底。
class ItemResolver {
  ItemResolver(this._tracks, this._episodes);

  final LocalTrackIndex _tracks;
  final EpisodeResolver _episodes;

  Future<ItemResolution> resolveItem(PlaylistItem item) async {
    // 1. Direct RSS URL (podcast)：本機單集優先，否則直連。
    if (item.audioUrl != null && item.audioUrl!.isNotEmpty) {
      final localEp = _episodes.findLocalEpisode(item.name, item.artist);
      if (localEp != null) {
        return ItemResolution(ItemResolutionKind.rssLocalEpisode,
            path: localEp);
      }
      return const ItemResolution(ItemResolutionKind.rssDirect);
    }
    // 2. Check cache\stream\ first.
    final cached = StreamServer.instance.findCached(item.audioQuery);
    if (cached != null && File(cached).existsSync()) {
      return ItemResolution(ItemResolutionKind.streamCachedFile, path: cached);
    }
    // 3. Check local music library.
    final local = await _tracks.findLocalTrack(item.audioQuery);
    if (local != null) {
      return ItemResolution(ItemResolutionKind.libraryFile, path: local);
    }
    // 3.5. 本機單集優先；沒有本機檔才做 RSS 二段解析。
    final localEpDirect = _episodes.findLocalEpisode(item.name, item.artist);
    if (localEpDirect != null) {
      return ItemResolution(ItemResolutionKind.directLocalEpisode,
          path: localEpDirect);
    }
    final ep =
        await _episodes.findEpisodeByTitle(item.name, showHint: item.artist);
    if (ep != null) {
      return ItemResolution(ItemResolutionKind.resolvedEpisode, episode: ep);
    }
    // 4. Stream via YouTube（由呼叫端走 playStream）。
    return const ItemResolution(ItemResolutionKind.streamFallback);
  }

  /// RSS 音訊串流寫入快取（背景、串流落盤避免整檔進 RAM）。
  Future<void> cacheRssAudio(PlaylistItem item) async {
    try {
      final cacheDir =
          Directory(ConfigService.instance.config.streamCachePath);
      await cacheDir.create(recursive: true);
      final safeName =
          item.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
      final outPath = joinPath(cacheDir.path, '$safeName.mp3');
      if (await File(outPath).exists()) return;
      // 串流寫檔：整集 bodyBytes 進 RAM，大檔直接爆記憶體。
      final client = http.Client();
      try {
        final req = http.Request('GET', Uri.parse(item.audioUrl!));
        final resp =
            await client.send(req).timeout(const Duration(seconds: 60));
        if (resp.statusCode != 200) return;
        final total = resp.contentLength ?? -1;
        final sink = File(outPath).openWrite();
        int got = 0;
        try {
          await for (final chunk
              in resp.stream.timeout(const Duration(seconds: 60))) {
            sink.add(chunk);
            got += chunk.length;
          }
          await sink.flush();
          await sink.close();
        } catch (_) {
          try {
            await sink.close();
          } catch (_) {}
          try {
            await File(outPath).delete();
          } catch (_) {}
          return;
        }
        // 提早斷流的截斷檔不可入庫（舊 http.get 會直接拋錯不寫檔）。
        if (total > 0 && got < total) {
          try {
            await File(outPath).delete();
          } catch (_) {}
        }
      } finally {
        client.close();
      }
    } catch (_) {}
  }
}
