import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import '../../services/config_service.dart';
import '../../services/playlist_parser.dart';
import '../../services/search_history_service.dart';
import '../../services/spotify_gql_client.dart';
import '../../services/spotify_session.dart';
import '../../services/youtube_service.dart';

/// 搜尋頁狀態（Phase 4）：桌面 GQL 搜尋（350ms debounce + 世代守衛）與
/// 手機本機搜尋（共用同一 VM，isMobile 建構時注入定值）雙模。
/// 登入對話框、開歌單/播放等 BuildContext 操作留 Screen。
class SearchViewModel extends ChangeNotifier {
  /// [youtubeSearch]／[searchHistory] 僅測試注入用：預設即全域單例
  /// （YoutubeService.instance.search／SearchHistoryService.instance），
  /// 生產端建構不帶參數，行為與注入前完全相同。
  SearchViewModel(
      {required bool isMobile,
      Future<List<YoutubeSearchResult>> Function(String, {int limit})?
          youtubeSearch,
      SearchHistoryService? searchHistory})
      : _isMobile = isMobile,
        _youtubeSearch = youtubeSearch ?? YoutubeService.instance.search,
        _searchHistory = searchHistory ?? SearchHistoryService.instance {
    SpotifySession.instance.addListener(_onSession);
    rebuildLocalIndex();
    _loadLocalPlaylists();
  }

  final bool _isMobile;
  final Future<List<YoutubeSearchResult>> Function(String, {int limit})
      _youtubeSearch;
  final SearchHistoryService _searchHistory;
  final _gql = SpotifyGqlClient();
  Timer? _debounce;
  int _searchGen = 0;
  List<SpotifyTrackItem> tracks = [];
  List<SpotifyAlbumItem> albums = [];
  List<SpotifyArtistItem> artists = [];
  List<SpotifyPodcastShowItem> podcastShows = [];
  List<SpotifyPodcastEpisodeItem> podcastEpisodes = [];
  String filter = 'all'; // all / tracks / albums / artists / podcasts
  bool searching = false;
  String error = '';
  // 本地索引：stem → 路徑。原本 _findLocal 在 itemBuilder 每列都
  // existsSync + listSync 整個音樂目錄，改為建一次、builder 純查表。
  Map<String, String> localIndex = {};
  // 手機本機搜尋用：歌單名清單（登入與否都可用，不打 Spotify）。
  List<String> localPlaylists = [];
  // 手機線上搜尋（YouTube）：本機結果之外的 Spotube 式下載入口。
  List<YoutubeSearchResult> onlineResults = [];
  bool onlineSearching = false;
  bool _disposed = false;

  bool get isMobile => _isMobile;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    SpotifySession.instance.removeListener(_onSession);
    _debounce?.cancel();
    super.dispose();
  }

  void _onSession() => _notify();

  void setFilter(String v) {
    filter = v;
    _notify();
  }

  void clearResults() {
    tracks = [];
    error = '';
    onlineResults = [];
    _notify();
  }

  void onQueryChanged(String raw) {
    _debounce?.cancel();
    final q = raw.trim();
    if (q.isEmpty) {
      tracks = [];
      albums = [];
      artists = [];
      podcastShows = [];
      podcastEpisodes = [];
      onlineResults = [];
      _notify();
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () {
      search(q);
      // 過短查詢（單字元）不打 YouTube：噪音大又幾乎搜不準；
      // 本機過濾是逐鍵同步（Screen 端），不受此門檻影響。
      if (_isMobile && q.length >= 2) searchOnline(q);
    });
  }

  /// 手機線上搜尋：youtube_explode（零 yt-dlp），世代守衛防慢回應覆蓋。
  Future<void> searchOnline(String query) async {
    // 實際送出 YouTube 搜尋＝記入歷史（與 search() 的記錄重複時由 mergeHistory 去重）。
    unawaited(_searchHistory.add(query));
    final gen = ++_searchGen;
    onlineSearching = true;
    _notify();
    try {
      final r = await _youtubeSearch(query, limit: 12);
      if (_disposed || gen != _searchGen) return;
      onlineResults = r;
      onlineSearching = false;
      _notify();
    } catch (_) {
      if (!_disposed && gen == _searchGen) {
        onlineSearching = false;
        _notify();
      }
    }
  }

  Future<void> search(String query) async {
    if (_isMobile) {
      return; // 手機搜尋走本機歌單/歌曲，不打 Spotify
    }
    if (!SpotifySession.instance.isLoggedIn) return;
    // 實際送出 GQL 搜尋＝記入歷史（空／純空白由 mergeHistory 過濾）。
    unawaited(SearchHistoryService.instance.add(query));
    final gen = ++_searchGen;
    searching = true;
    error = '';
    _notify();
    try {
      final data = await _gql.searchTracks(query, limit: 25);
      // 慢回應先到會覆蓋新結果：世代不符直接丟棄。
      if (_disposed || gen != _searchGen) return;
      tracks = SpotifyTrackItem.parseSearchTracks(data);
      albums = SpotifyAlbumItem.parseSearchAlbums(data);
      artists = SpotifyArtistItem.parseSearchArtists(data);
      podcastShows = SpotifyPodcastShowItem.parsePodcastShows(data);
      podcastEpisodes = SpotifyPodcastEpisodeItem.parsePodcastEpisodes(data);
      searching = false;
      _notify();
    } catch (e) {
      if (!_disposed && gen == _searchGen) {
        searching = false;
        error = '$e';
        _notify();
      }
    }
  }

  /// 手機本機歌單名清單：playlists 目錄的 .m3u8 + urlNames 註冊名，去重去內部歌單。
  Future<void> _loadLocalPlaylists() async {
    final names = <String>{};
    try {
      final cfg = ConfigService.instance.config;
      names.addAll(cfg.urlNames.values);
      final dir = Directory(cfg.playlistsPath);
      if (await dir.exists()) {
        await for (final f in dir.list(followLinks: false)) {
          if (f is File && f.path.toLowerCase().endsWith('.m3u8')) {
            names.add(f.uri.pathSegments.last.replaceAll(
                RegExp(r'\.m3u8$', caseSensitive: false), ''));
          }
        }
      }
      names.removeWhere((n) => PlaylistParser.isInternalPlaylist(n));
    } catch (_) {}
    if (!_disposed) {
      localPlaylists = names.toList()..sort();
      _notify();
    }
  }

  /// Rebuild the local stem→path index (async, once per search/page open).
  Future<void> rebuildLocalIndex() async {
    final idx = <String, String>{};
    try {
      final dir = Directory(ConfigService.instance.config.musicPath);
      if (await dir.exists()) {
        // 遞迴：未分類等子資料夾的歌也要搜得到（原本只列根目錄會漏）。
        await for (final f in dir.list(recursive: true, followLinks: false)) {
          if (f is File) {
            idx[File(f.path).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase()] = f.path;
          }
        }
      }
    } catch (_) {}
    if (!_disposed) {
      localIndex = idx;
      _notify();
    }
  }

  /// Returns the local music file for [t] if it exists in the library.
  /// 純查表（localIndex），無 IO，可安全在 builder 內呼叫。
  String? findLocal(SpotifyTrackItem t) {
    if (localIndex.isEmpty) return null;
    final targets = [
      t.displayName.toLowerCase(),
      '${t.name} - ${t.artists.join(' ')}'.toLowerCase(),
      t.name.toLowerCase(),
    ];
    for (final target in targets) {
      final hit = localIndex[target];
      if (hit != null) return hit;
    }
    for (final target in targets) {
      if (target.isEmpty) continue;
      for (final e in localIndex.entries) {
        if (e.key.contains(target) || target.contains(e.key)) return e.value;
      }
    }
    return null;
  }
}
