import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import '../../models/playlist_item.dart';
import '../../services/config_service.dart';
import '../../services/player_controller.dart';
import '../../services/spotify_library_service.dart';
import '../../services/spotify_scraper.dart';
import '../../services/spotify_oauth_service.dart';
import '../../services/track_download_service.dart';

/// Spotify 官方音樂庫狀態（Phase 4）：登入流程、tab 載入、匯入本機歌單。
/// SnackBar 等 BuildContext 操作留 Screen（importPlaylist 回傳要顯示的訊息）。
class SpotifyLibraryViewModel extends ChangeNotifier {
  SpotifyLibraryViewModel() {
    SpotifyOAuthService.instance.load().then((_) async {
      if (_disposed) return;
      if (loggedIn) await refresh();
      _notify();
    });
  }

  bool loading = false;
  bool loggingIn = false;
  String? status;
  String tab = 'playlists';
  List<Map<String, dynamic>> items = [];

  bool _disposed = false;

  bool get loggedIn => SpotifyOAuthService.instance.isLoggedIn;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void setTab(String t) {
    tab = t;
    refresh();
  }

  Future<void> refresh() async {
    loading = true;
    status = null;
    _notify();
    try {
      List<Map<String, dynamic>> data = const [];
      switch (tab) {
        case 'playlists':
          data = await SpotifyLibraryService.instance.fetchPlaylists(force: true);
          break;
        case 'tracks':
          data = await SpotifyLibraryService.instance.fetchSavedTracks(force: true);
          break;
        case 'albums':
          data = await SpotifyLibraryService.instance.fetchSavedAlbums(force: true);
          break;
        case 'artists':
          data = await SpotifyLibraryService.instance
              .fetchFollowedArtists(force: true);
          break;
        case 'shows':
          data = await SpotifyLibraryService.instance.fetchSavedShows(force: true);
          break;
      }
      if (_disposed) return;
      items = data;
      loading = false;
      _notify();
    } catch (e) {
      if (!_disposed) {
        status = '載入失敗: $e';
        loading = false;
        _notify();
      }
    }
  }

  Future<void> loginFlow(String clientId) async {
    final cid = clientId.trim();
    if (cid.isEmpty) {
      status = '請先填 Client ID';
      _notify();
      return;
    }
    loggingIn = true;
    status = '等待瀏覽器授權…';
    _notify();
    await SpotifyOAuthService.instance.setClientId(cid);
    final ok = await SpotifyOAuthService.instance.login();
    if (_disposed) return;
    if (ok) {
      loggingIn = false;
      status = '登入成功';
      _notify();
      await refresh();
    } else {
      loggingIn = false;
      status = '登入失敗或超時';
      _notify();
    }
  }

  Future<void> logout() async {
    SpotifyOAuthService.instance.disposeServer();
    // logout by clearing oauth file
    final f = File('${ConfigService.instance.config.cachePath}\\spotify\\spotify_oauth.json');
    if (f.existsSync()) f.deleteSync();
    SpotifyOAuthService.instance.load();
    items = [];
    status = '已登出';
    _notify();
  }

  /// 由目前 tab 資料產生 m3u8 檔，供本機 pipeline 同步 missing tracks。
  /// 回傳要顯示的 SnackBar 訊息（null=不顯示），含匯入成功後的刷新。
  Future<String?> importPlaylist(String id, String name) async {
    try {
      // fetch tracks for that playlist
      final tracks = <String>[];
      String? url = 'https://api.spotify.com/v1/playlists/$id/tracks?limit=100';
      while (url != null && url.isNotEmpty) {
        final data = await _authedGet(url);
        if (data == null) break;
        for (final it in (data['items'] as List? ?? [])) {
          final tr = (it is Map ? it['track'] : null);
          if (tr is Map) {
            final n = (tr['name'] ?? '').toString();
            final a = (tr['artists'] is List && (tr['artists'] as List).isNotEmpty)
                ? (tr['artists'][0]['name'] ?? '').toString()
                : '';
            if (n.isNotEmpty) tracks.add('$n - $a');
          }
        }
        final next = data['next'];
        url = next is String && next.isNotEmpty ? next : null;
      }
      if (tracks.isEmpty) {
        return '歌單沒有曲目可匯入';
      }
      final dir = Directory(ConfigService.instance.config.playlistsPath);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      // 與 SpotifyScraper／Pipeline 寫 m3u8 用同一套檔名消毒（含空字串 fallback、
      // 空白壓縮、控制字元移除），避免寫入端與讀取端檔名不一致。
      final safe = SpotifyScraper.safePlaylistName(name);
      final file = File('${dir.path}\\$safe.m3u8');
      file.writeAsStringSync('#EXTM3U\n' + tracks.map((t) => '#EXTINF:-1,$t\n../music/$t.mp3').join('\n') + '\n');
      await refresh();
      return '已匯入「$name」(${tracks.length} 首)，執行 pipeline 即可下載 missing';
    } catch (e) {
      return '匯入失敗: $e';
    }
  }

  /// 播放追蹤藝人的熱門曲目：抓 top-tracks → 組 PlaylistItem 佇列 →
  /// setQueue + playItem（與歌單詳情「播放全部」同一套模式）。
  /// 回傳 SnackBar 訊息（null＝已開始播放，不顯示）。
  Future<String?> playArtist(String artistId, String artistName) async {
    try {
      final tracks =
          await SpotifyLibraryService.instance.fetchArtistTopTracks(artistId);
      final items = <PlaylistItem>[];
      for (final tr in tracks) {
        final name = (tr['name'] ?? '').toString();
        if (name.isEmpty) continue;
        final artists = tr['artists'] as List? ?? const [];
        final artist = artists.isNotEmpty
            ? (artists[0] is Map ? (artists[0]['name'] ?? '').toString() : '')
            : artistName;
        final images = (tr['album'] is Map)
            ? (tr['album'] as Map)['images'] as List?
            : null;
        final cover = (images != null && images.isNotEmpty && images.first is Map)
            ? (images.first as Map)['url'] as String?
            : null;
        items.add(PlaylistItem(
          name: name,
          artist: artist,
          durationMs: ((tr['duration_ms'] as num?)?.toInt() ?? 0),
          coverUrl: cover,
          audioQuery: artist.isEmpty ? name : '$name - $artist',
          isrc: (tr['external_ids'] is Map)
              ? ((tr['external_ids'] as Map)['isrc'] ?? '').toString()
              : null,
        ));
      }
      if (items.isEmpty) return '$artistName 沒有可播放的熱門曲目';
      final queries = items.map((i) => i.audioQuery).toList();
      final titles = items.map((i) => i.name).toList();
      PlayerController.instance
          .setQueue(queries, titles: titles, startIndex: 0, items: items);
      await PlayerController.instance.playItem(items.first);
      return null;
    } catch (e) {
      return '播放失敗: $e';
    }
  }

  // ── 收藏歌曲（Liked）→ 下載佇列（Spotube 核心迴圈）──

  /// 把收藏分頁全部曲目排入下載佇列（同 query 自動去重）。
  /// 回 SnackBar 訊息（null＝沒有可下載的）。
  String? enqueueLikedDownloads() {
    var n = 0;
    for (final it in items) {
      if (_enqueueOne(it)) n++;
    }
    return n == 0 ? null : '已加入下載佇列：$n 首（重複自動略過）';
  }

  /// 單軌加入下載佇列。回 SnackBar 訊息（null＝無名稱不可下載）。
  String? enqueueTrackDownload(Map<String, dynamic> it) {
    return _enqueueOne(it) ? '已加入下載佇列：${_trackTitle(it)}' : null;
  }

  static String _trackTitle(Map<String, dynamic> it) {
    final tr = it['track'] is Map ? it['track'] as Map : it;
    return (tr['name'] ?? '').toString();
  }

  static String _trackArtist(Map<String, dynamic> it) {
    final tr = it['track'] is Map ? it['track'] as Map : it;
    final artists = tr['artists'] as List? ?? const [];
    return artists.isNotEmpty && artists.first is Map
        ? (artists.first as Map)['name']?.toString() ?? ''
        : '';
  }

  bool _enqueueOne(Map<String, dynamic> it) {
    final title = _trackTitle(it);
    if (title.isEmpty) return false;
    TrackDownloadService.instance.enqueue(title, _trackArtist(it));
    return true;
  }

  // helper wrappers
  Future<Map<String, dynamic>?> _authedGet(String url) async {
    final t = await SpotifyOAuthService.instance.accessToken();
    if (t == null) return null;
    final req = await _httpGet(url, t);
    return req;
  }

  Future<Map<String, dynamic>?> _httpGet(String url, String token) async {
    try {
      // use dart io HttpClient
      final client = HttpClient();
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('Authorization', 'Bearer $token');
      req.headers.set('Accept', 'application/json');
      final resp = await req.close();
      if (resp.statusCode != 200) return null;
      final body = await resp.transform(const SystemEncoding().decoder).join();
      client.close();
      final data = jsonDecode(body);
      return data is Map<String, dynamic> ? data : null;
    } catch (_) {
      return null;
    }
  }
}
