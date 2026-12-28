import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../../models/playlist_item.dart';
import '../../services/config_service.dart';
import '../../services/playlist_parser.dart';
import '../../services/spotify_gql_client.dart';
import '../../services/spotify_session.dart';
import '../../services/sync_client.dart';

/// 首頁資料模型（Phase 4 自 home_page 搬入，改公開命名供 Screen/VM 共用）。
class HomeSection {
  final String title;
  final List<HomeCard> cards;
  HomeSection({required this.title, required this.cards});
}

class NewRelease {
  final String uri;
  final String name;
  final String artists;
  final String? coverUrl;
  NewRelease(
      {required this.uri, required this.name, required this.artists, this.coverUrl});
}

class BrowseCard {
  final String title;
  final List<HomeCard> cards;
  BrowseCard({required this.title, required this.cards});
}

class HomeCard {
  final String uri;
  final String name;
  final String subtitle;
  final String? coverUrl;
  /// 本機封面檔（同步下來的歌單封面），與 coverUrl 擇一使用。
  final String? coverFile;
  HomeCard(
      {required this.uri,
      required this.name,
      this.subtitle = '',
      this.coverUrl,
      this.coverFile});
}

/// 首頁狀態（Phase 4）：GQL 三路載入與解析、登入狀態訂閱、分類篩選、
/// 卡片曲目/RSS 集數快取。開卡導覽與播放（需 BuildContext）留 Screen。
class HomeViewModel extends ChangeNotifier {
  HomeViewModel() {
    SpotifySession.instance.addListener(_onSession);
    load();
  }

  final _gql = SpotifyGqlClient();
  bool loading = false;
  String error = '';
  List<HomeSection> sections = [];
  /// 本機歌單（已同步到磁碟的 m3u8）：與 Spotify 登入狀態無關，一律顯示。
  List<HomeCard> localPlaylists = [];
  // 分類篩選：all | music（歌單）| podcast — 對應「歌單跟 podcast 分開的選項」。
  String homeFilter = 'all';
  List<NewRelease> newReleases = [];
  List<BrowseCard> browse = [];
  final Map<String, List<SpotifyTrackItem>> _trackCache = {};
  final Map<String, List<PlaylistItem>> _rssCache = {};
  bool _disposed = false;

  bool get loggedIn => SpotifySession.instance.isLoggedIn;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    SpotifySession.instance.removeListener(_onSession);
    super.dispose();
  }

  void _onSession() {
    _notify();
    if (SpotifySession.instance.isLoggedIn && sections.isEmpty) {
      load();
    }
  }

  void setFilter(String v) {
    homeFilter = v;
    _notify();
  }

  /// Extract cover image URL from a GQL content data map.
  /// Handles: Artist (visuals.avatarImage), Episode (coverArt),
  /// Playlist (images.items[0]), Show, Album.
  static String? _extractCover(Map<String, dynamic> d) {
    // Artist: visuals.avatarImage.sources
    final v = d['visuals'] as Map<String, dynamic>?;
    final av = v?['avatarImage'] as Map<String, dynamic>?;
    final avSrc = av?['sources'] as List<dynamic>?;
    if (avSrc != null && avSrc.isNotEmpty) {
      return (avSrc.last as Map<String, dynamic>)['url'] as String?;
    }
    // Episode / Podcast: coverArt.sources
    final ca = d['coverArt'] as Map<String, dynamic>?;
    final caSrc = ca?['sources'] as List<dynamic>?;
    if (caSrc != null && caSrc.isNotEmpty) {
      return (caSrc.last as Map<String, dynamic>)['url'] as String?;
    }
    // Playlist: images.items[0].sources
    final imgs = d['images'] as Map<String, dynamic>?;
    final items = imgs?['items'] as List<dynamic>?;
    if (items != null && items.isNotEmpty) {
      final src = (items[0] as Map<String, dynamic>)['sources'] as List<dynamic>?;
      if (src != null && src.isNotEmpty) {
        return (src.last as Map<String, dynamic>)['url'] as String?;
      }
    }
    // Album: coverArt.sources (same as episode but different typename)
    return null;
  }

  /// 本機歌單卡片：掃磁碟上的 m3u8（內部歌單除外），uri 用 `local:<歌單名>`，
  /// 首頁點卡走本機詳情、播放鍵直接整份入佇列。
  Future<List<HomeCard>> _loadLocalPlaylists() async {
    final cfg = ConfigService.instance.config;
    final dir = Directory(cfg.playlistsPath);
    final out = <HomeCard>[];
    if (!await dir.exists()) return out;
    await for (final e in dir.list(followLinks: false)) {
      if (e is! File) continue;
      final fname = e.uri.pathSegments.last;
      if (!fname.toLowerCase().endsWith('.m3u8')) continue;
      if (PlaylistParser.isInternalPlaylist(fname)) continue;
      final name =
          fname.replaceAll(RegExp(r'\.m3u8$', caseSensitive: false), '');
      final items = PlaylistParser.loadLocalItems(cfg.playlistsPath, name);
      final cover = SyncClient.localPlaylistCoverPath(name);
      out.add(HomeCard(
        uri: 'local:$name',
        name: name,
        subtitle: '${items.length} 首',
        coverFile:
            (cover != null && File(cover).existsSync()) ? cover : null,
      ));
    }
    out.sort((a, b) => a.name.compareTo(b.name));
    return out;
  }

  Future<void> load() async {
    loading = true;
    error = '';
    _notify();
    localPlaylists = await _loadLocalPlaylists();
    try {
      if (!SpotifySession.instance.isLoggedIn) {
        sections = [];
        newReleases = [];
        browse = [];
        loading = false;
        _notify();
        return;
      }
      final results = await Future.wait<Map<String, dynamic>?>([
        _safeLoad(() => _gql.home(sectionItemsLimit: 20)),
        _safeLoad(() => _gql.whatsNew(limit: 20)),
        _safeLoad(() => _gql.browseAll()),
      ]);
      final secList = <HomeSection>[];
      if (results[0] != null) {
        secList.addAll(_parseHome(results[0]!));
      }
      final releases = <NewRelease>[];
      if (results[1] != null) {
        releases.addAll(_parseNewReleases(results[1]!));
      }
      final brList = <BrowseCard>[];
      if (results[2] != null) {
        brList.addAll(_parseBrowse(results[2]!));
      }
      if (!_disposed) {
        sections = secList;
        newReleases = releases;
        browse = brList;
        loading = false;
        _notify();
      }
    } catch (e) {
      if (!_disposed) {
        loading = false;
        error = '$e';
        _notify();
      }
    }
  }

  Future<Map<String, dynamic>?> _safeLoad(
      Future<Map<String, dynamic>> Function() fn) async {
    try {
      // 401→refreshToken 內三段無外層 timeout，最壞單路 ~65s：
      // 這裡 25s 封頂，逾時當空態（已有三路容錯，不卡死）。
      return await fn().timeout(const Duration(seconds: 25));
    } catch (_) {
      return null;
    }
  }

  List<HomeSection> _parseHome(Map<String, dynamic> data) {
    final sections = <HomeSection>[];
    try {
      final container =
          (data['data'] as Map?)?['home'] as Map<String, dynamic>?;
      final items = (container?['sectionContainer'] as Map<String, dynamic>?)?['sections'] as Map<String, dynamic>?;
      final list = items?['items'] as List<dynamic>? ?? [];
      for (final s in list) {
        final sMap = s as Map<String, dynamic>;
        final sData = (sMap['data'] as Map<String, dynamic>?) ?? {};
        final title = ((sData['title'] as Map<String, dynamic>?)?['transformedLabel'] ?? '') as String? ?? '';
        final sectionItems = (sMap['sectionItems'] as Map<String, dynamic>?) ?? {};
        final cards = <HomeCard>[];
        for (final it in (sectionItems['items'] as List<dynamic>? ?? [])) {
          final itMap = it as Map<String, dynamic>;
          final content = itMap['content'] as Map<String, dynamic>?;
          final uri = (itMap['uri'] ?? '') as String;
          final cData = content?['data'] as Map<String, dynamic>?;
          if (cData != null) {
            final n = cData['name'] as String? ?? '';
            final profile = (cData['profile'] as Map<String, dynamic>?)?['name'] as String?;
            final cover = _extractCover(cData);
            if (n.isNotEmpty) {
              cards.add(HomeCard(uri: uri, name: n, subtitle: profile ?? '', coverUrl: cover));
            }
          }
        }
        if (cards.isNotEmpty) {
          sections.add(HomeSection(title: title.isNotEmpty ? title : '為你推薦', cards: cards));
        }
      }
    } catch (_) {}
    return sections;
  }

  List<NewRelease> _parseNewReleases(Map<String, dynamic> data) {
    final out = <NewRelease>[];
    try {
      final items = (data['data'] as Map?)?['whatsNewFeedItems'] as Map<String, dynamic>?;
      for (final it in (items?['items'] as List<dynamic>? ?? [])) {
        final content = (it as Map<String, dynamic>)['content'] as Map<String, dynamic>?;
        final name = (content?['name'] ?? '') as String? ?? '';
        if (name.isEmpty) continue;
        final uri = (content?['uri'] ?? '') as String? ?? '';
        final cover = SpotifyTrackItem.coverFromSources(content?['coverArt']?['sources']);
        final artists = (content?['artists'] as List<dynamic>? ?? [])
            .map((a) => ((a as Map<String, dynamic>)['profile'] as Map?)?['name'] as String? ?? '')
            .where((s) => s.isNotEmpty)
            .join(', ');
        out.add(NewRelease(uri: uri, name: name, artists: artists, coverUrl: cover));
      }
    } catch (_) {}
    return out;
  }

  List<BrowseCard> _parseBrowse(Map<String, dynamic> data) {
    final out = <BrowseCard>[];
    try {
      final start = (data['data'] as Map?)?['browseStart'] as Map<String, dynamic>?;
      final sections = start?['sections'] as Map<String, dynamic>?;
      final items = sections?['items'] as List<dynamic>? ?? [];
      for (final s in items) {
        final sMap = s as Map<String, dynamic>;
        final sData = sMap['data'] as Map<String, dynamic>? ?? {};
        final title = ((sData['title'] as Map<String, dynamic>?)?['transformedLabel'] ?? '') as String? ?? '';
        final sectionItems = (sMap['sectionItems'] as Map<String, dynamic>?) ?? {};
        final cards = <HomeCard>[];
        for (final it in (sectionItems['items'] as List<dynamic>? ?? [])) {
          final itMap = it as Map<String, dynamic>;
          final content = itMap['content'] as Map<String, dynamic>?;
          final uri = ((it['uri'] ?? '') as String?) ?? '';
          final cData = content?['data'] as Map<String, dynamic>?;
          final name = cData?['name'] as String? ?? (content?['name'] ?? '') as String? ?? '';
          final cover = cData != null ? _extractCover(cData) : null;
          if (name.isNotEmpty) {
            cards.add(HomeCard(uri: uri, name: name, subtitle: '', coverUrl: cover));
          }
        }
        if (cards.isNotEmpty) {
          out.add(BrowseCard(title: title.isNotEmpty ? title : '瀏覽', cards: cards));
        }
      }
    } catch (_) {}
    return out;
  }

  /// 歌單曲目（快取優先；空結果不快取，沿用舊 IIFE 行為）。
  Future<List<SpotifyTrackItem>> fetchPlaylistTracks(String id) async {
    final hit = _trackCache[id];
    if (hit != null) return hit;
    final data = await _gql.fetchPlaylist(id, limit: 50);
    final t = SpotifyTrackItem.parsePlaylistTracks(data);
    if (t.isNotEmpty) _trackCache[id] = t;
    return t;
  }

  Future<List<PlaylistItem>> fetchPodcastEpisodes(String showName) async {
    if (_rssCache.containsKey(showName)) return _rssCache[showName]!;
    final cfg = ConfigService.instance.config;
    final rssUrl = cfg.podcastSubscriptions[showName];
    if (rssUrl == null || rssUrl.isEmpty) return [];
    try {
      final resp = await http.get(Uri.parse(rssUrl),
          headers: {'User-Agent': 'Mozilla/5.0'}).timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) return [];
      final body = utf8.decode(resp.bodyBytes, allowMalformed: true);
      final items = _parseRssToItems(body, showName);
      _rssCache[showName] = items;
      return items;
    } catch (_) { return []; }
  }

  /// 直接以 feed URL 抓集數（未訂閱節目的 iTunes 兜底用）。
  Future<List<PlaylistItem>> fetchEpisodesByFeed(String feedUrl, String showName) async {
    final key = 'feed:$feedUrl';
    if (_rssCache.containsKey(key)) return _rssCache[key]!;
    try {
      final resp = await http.get(Uri.parse(feedUrl),
          headers: {'User-Agent': 'Mozilla/5.0'}).timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) return [];
      final body = utf8.decode(resp.bodyBytes, allowMalformed: true);
      final items = _parseRssToItems(body, showName);
      _rssCache[key] = items;
      return items;
    } catch (_) { return []; }
  }

  List<PlaylistItem> _parseRssToItems(String xml, String showName) {
    final items = <PlaylistItem>[];
    final itemRe = RegExp(r'<item>(.*?)</item>', dotAll: true);
    final titleRe = RegExp(r'<title><!\[CDATA\[(.*?)\]\]></title>|<title>(.*?)</title>');
    final urlRe = RegExp(r'<enclosure[^>]+url="([^"]+)"');
    // 節目封面：itunes:image 優先，退回 <image><url>。
    final coverRe = RegExp(r'<itunes:image[^>]*href="([^"]+)"');
    final coverAltRe = RegExp(r'<image>\s*<url>([^<]+)</url>\s*</image>', dotAll: true);
    for (final m in itemRe.allMatches(xml)) {
      final item = m.group(1)!;
      final titleM = titleRe.firstMatch(item);
      final title = (titleM?.group(1) ?? titleM?.group(2) ?? '').trim();
      final urlM = urlRe.firstMatch(item);
      final url = urlM?.group(1) ?? '';
      if (url.isNotEmpty) {
        final coverM = coverRe.firstMatch(item) ?? coverAltRe.firstMatch(item);
        items.add(PlaylistItem(
          name: title.isNotEmpty ? title : showName,
          artist: showName, audioQuery: title, audioUrl: url,
          coverUrl: coverM?.group(1),
          isEpisode: true, // RSS 單集：下載器靠這個旗標走 podcasts\ 路徑
        ));
      }
    }
    return items;
  }
}
