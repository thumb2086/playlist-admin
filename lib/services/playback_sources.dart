import 'dart:io';

import '../models/playlist_item.dart';
import '../models/podcast_episode.dart';
import 'audio_exts.dart';
import 'config_service.dart';
import 'fs_paths.dart';
import 'podcast_service.dart';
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

  static String _stemOf(String path) =>
      Uri.file(path).pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');

  /// 檔名慣例「Artist - Title」：標題取第一段之後。
  static String titleFromPath(String path) {
    final stem = _stemOf(path);
    if (stem.contains(' - ')) {
      return stem.split(' - ').sublist(1).join(' - ').trim();
    }
    return stem;
  }

  /// 檔名慣例「Artist - Title」：歌手取第一段。
  static String artistFromPath(String path) {
    final stem = _stemOf(path);
    if (stem.contains(' - ')) return stem.split(' - ').first.trim();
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
        try {
          await open(ResolvedPlayback(
            uri: r.audioUrl,
            kindLabel: '線上串流（YouTube 直連）',
            sourceDetail: Uri.tryParse(r.audioUrl)?.host ?? '',
            thumbnailUrl: r.thumbnailUrl,
          ));
          return true;
        } catch (_) {}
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
          name: title, artist: show, audioQuery: title, audioUrl: audioUrl);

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
