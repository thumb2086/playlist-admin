import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import '../services/config_service.dart';
import '../services/spotify_session.dart';
import '../services/spotify_gql_client.dart';
import 'package:flutter/foundation.dart';
import '../app.dart';
import '../services/player_controller.dart';
import '../services/playlist_parser.dart';
import '../services/sync_client.dart';
import 'playlist_detail_page.dart';
import '../widgets/dark_theme.dart';
import '../widgets/spotify_login_dialog.dart';

/// Spotify search: native GQL search → check local library → stream or queue.
class SearchPage extends StatefulWidget {
  const SearchPage({super.key});
  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _gql = SpotifyGqlClient();
  final _searchCtrl = TextEditingController();
  Timer? _debounce;
  int _searchGen = 0;
  List<SpotifyTrackItem> _tracks = [];
  List<SpotifyAlbumItem> _albums = [];
  List<SpotifyArtistItem> _artists = [];
  List<SpotifyPodcastShowItem> _podcastShows = [];
  List<SpotifyPodcastEpisodeItem> _podcastEpisodes = [];
  String _filter = 'all'; // all / tracks / albums / artists / podcasts
  bool _searching = false;
  String _error = '';
  // 本地索引：stem → 路徑。原本 _findLocal 在 itemBuilder 每列都
  // existsSync + listSync 整個音樂目錄，改為建一次、builder 純查表。
  Map<String, String> _localIndex = {};
  // 手機本機搜尋用：歌單名清單（登入與否都可用，不打 Spotify）。
  List<String> _localPlaylists = [];

  bool get _isMobile =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  @override
  void initState() {
    super.initState();
    SpotifySession.instance.addListener(_onSession);
    _searchCtrl.addListener(_onQueryChanged);
    _rebuildLocalIndex();
    _loadLocalPlaylists();
  }

  @override
  void dispose() {
    SpotifySession.instance.removeListener(_onSession);
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  /// 重登 Spotify：token 約 40 分鐘過期，sp_dc 也會被 Spotify 淘汰。
  /// 舊版只在「未登入」時顯示登入鈕 → 已登入但 token 過期時無路可走。
  Future<void> _relogin() async {
    await showSpotifyLogin(context);
    await SpotifySession.instance.load();
    if (!mounted) return;
    setState(() {
      _tracks = [];
      _error = '';
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(SpotifySession.instance.isLoggedIn
          ? 'Spotify 已重新登入'
          : '未取得授權（sp_dc 可能已被 Spotify 淘汰，需完整登入流程）'),
      duration: const Duration(seconds: 3),
    ));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 從別頁回來時重建（期間的新下載才會亮本機 badge）。
    _rebuildLocalIndex();
  }

  void _onSession() {
    if (mounted) setState(() {});
  }

  void _onQueryChanged() {
    if (_isMobile) {
      // 手機本機搜尋是同步過濾（見 _buildMobileLocalSearch），不用防抖打網路。
      if (mounted) setState(() {});
      return;
    }
    _debounce?.cancel();
    final q = _searchCtrl.text.trim();
    if (q.isEmpty) {
      setState(() { _tracks = []; _albums = []; _artists = []; _podcastShows = []; _podcastEpisodes = []; });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () => _search(q));
  }

  Future<void> _search(String query) async {
    if (_isMobile) {
      return; // 手機搜尋走本機歌單/歌曲，不打 Spotify
    }
    if (!SpotifySession.instance.isLoggedIn) return;
    final gen = ++_searchGen;
    setState(() { _searching = true; _error = ''; });
    try {
      final data = await _gql.searchTracks(query, limit: 25);
      // 慢回應先到會覆蓋新結果：世代不符直接丟棄。
      if (!mounted || gen != _searchGen) return;
      final tracks = SpotifyTrackItem.parseSearchTracks(data);
      final albums = SpotifyAlbumItem.parseSearchAlbums(data);
      final artists = SpotifyArtistItem.parseSearchArtists(data);
      final podcastShows = SpotifyPodcastShowItem.parsePodcastShows(data);
      final podcastEpisodes = SpotifyPodcastEpisodeItem.parsePodcastEpisodes(data);
      if (mounted) {
        setState(() {
          _tracks = tracks;
          _albums = albums;
          _artists = artists;
          _podcastShows = podcastShows;
          _podcastEpisodes = podcastEpisodes;
          _searching = false;
        });
      }
    } catch (e) {
      if (mounted && gen == _searchGen) setState(() { _searching = false; _error = '$e'; });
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
    if (mounted) {
      setState(() => _localPlaylists = names.toList()..sort());
    }
  }

  void _openLocalPlaylist(String name) {
    final cfg = ConfigService.instance.config;
    final items = PlaylistParser.loadLocalItems(cfg.playlistsPath, name);
    String? url;
    try {
      url = cfg.urlNames.entries.firstWhere((e) => e.value == name).key;
    } catch (_) {}
    MainShell.dismissDetail();
    MainShell.showDetail(
        PlaylistDetailPage(title: name, spotifyUrl: url, items: items));
  }

  /// 手機搜尋 = 本機搜尋：歌單（點開詳情）+ 已同步歌曲（點了直接播）。
  /// 不顯示 Spotify 登入（手機是電腦的離線分身，搜尋本機就夠）。
  Widget _buildMobileLocalSearch() {
    final q = _searchCtrl.text.trim().toLowerCase();
    final pls = _localPlaylists
        .where((n) => q.isEmpty || n.toLowerCase().contains(q))
        .toList();
    final tracks = q.isEmpty
        ? const <MapEntry<String, String>>[]
        : (_localIndex.entries.where((e) => e.key.contains(q)).toList()
          ..sort((a, b) => a.key.compareTo(b.key)));
    const sectionStyle =
        TextStyle(fontSize: 13, fontWeight: FontWeight.w700);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          decoration: BoxDecoration(
            color: AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(10),
          ),
          child: TextField(
            controller: _searchCtrl,
            decoration: const InputDecoration(
              hintText: '搜尋歌單、歌曲…',
              isDense: true,
              contentPadding: EdgeInsets.symmetric(vertical: 10),
              border: InputBorder.none,
              icon: Icon(Icons.search_rounded,
                  color: AppColors.textMuted, size: 18),
            ),
            style: const TextStyle(fontSize: 13),
          ),
        ),
        const SizedBox(height: 16),
        Expanded(
          child: ListView(children: [
            const Text('歌單', style: sectionStyle),
            const SizedBox(height: 8),
            if (pls.isEmpty)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text('尚無歌單。到「歌單庫」點右上角同步圖示，從電腦拉歌單。',
                    style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
              ),
            for (final name in pls)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CachedCover(
                  filePath: SyncClient.localPlaylistCoverPath(name),
                  width: 44,
                  height: 44,
                  radius: 6,
                  label: name,
                ),
                title: Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13)),
                onTap: () => _openLocalPlaylist(name),
              ),
            if (q.isNotEmpty) ...[
              const SizedBox(height: 16),
              const Text('歌曲', style: sectionStyle),
              const SizedBox(height: 8),
              if (tracks.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text('找不到「${_searchCtrl.text.trim()}」的歌曲',
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.textMuted)),
                ),
              for (final e in tracks.take(100))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CachedCover(
                    filePath: SyncClient.localTrackCoverPath(e.key),
                    width: 44,
                    height: 44,
                    radius: 6,
                    label: e.key,
                  ),
                  title: Text(
                      e.value
                          .split(RegExp(r'[\\/]'))
                          .last
                          .replaceAll(RegExp(r'\.\w+$'), ''),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13)),
                  subtitle: _folderLabel(e.value) == null
                      ? null
                      : Text(_folderLabel(e.value)!,
                          style: const TextStyle(fontSize: 11)),
                  onTap: () => PlayerController.instance.playFile(e.value),
                ),
            ],
            const SizedBox(height: 24),
          ]),
        ),
      ]),
    );
  }

  String? _folderLabel(String path) {
    final parts = path.split(RegExp(r'[\\/]'));
    if (parts.length < 3) return null;
    final folder = parts[parts.length - 2];
    return folder == 'music' ? null : folder;
  }

  /// Rebuild the local stem→path index (async, once per search/page open).
  Future<void> _rebuildLocalIndex() async {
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
    if (mounted) setState(() => _localIndex = idx);
  }

  /// Returns the local music file for [t] if it exists in the library.
  /// 純查表（_localIndex），無 IO，可安全在 builder 內呼叫。
  String? _findLocal(SpotifyTrackItem t) {
    if (_localIndex.isEmpty) return null;
    final targets = [
      t.displayName.toLowerCase(),
      '${t.name} - ${t.artists.join(' ')}'.toLowerCase(),
      t.name.toLowerCase(),
    ];
    for (final target in targets) {
      final hit = _localIndex[target];
      if (hit != null) return hit;
    }
    for (final target in targets) {
      if (target.isEmpty) continue;
      for (final e in _localIndex.entries) {
        if (e.key.contains(target) || target.contains(e.key)) return e.value;
      }
    }
    return null;
  }

  /// Play: local file if available, else resolve stream URL.
  Future<void> _play(SpotifyTrackItem t) async {
    final local = _findLocal(t);
    if (local != null) {
      PlayerController.instance.play(local, title: t.name, artist: t.artists.join(', '), coverUrl: t.coverUrl, album: t.album);
      return;
    }
    PlayerController.instance.play(t.displayName, title: t.name, artist: t.artists.join(', '), coverUrl: t.coverUrl, album: t.album);
  }

  @override
  Widget build(BuildContext context) {
    final loggedIn = SpotifySession.instance.isLoggedIn;
    if (_isMobile) return _buildMobileLocalSearch();
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (!loggedIn)
          Expanded(
            child: Center(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                const Icon(Icons.search_rounded, size: 56, color: AppColors.textMuted),
                const SizedBox(height: 16),
                const Text('搜尋需要 Spotify 登入', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                const SizedBox(height: 12),
                ElevatedButton.icon(
                  onPressed: () async {
                    await showSpotifyLogin(context);
                    await SpotifySession.instance.load();
                    if (mounted) setState(() {});
                  },
                  icon: const Icon(Icons.login_rounded, size: 18),
                  label: const Text('Spotify 登入'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF1DB954),
                    foregroundColor: Colors.black,
                  ),
                ),
              ]),
            ),
          )
        else ...[
          Row(children: [
            Expanded(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.surfaceLight,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: TextField(
                  controller: _searchCtrl,
                  autofocus: false,
                  decoration: const InputDecoration(
                    hintText: '搜尋歌曲、藝人、專輯…',
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(vertical: 10),
                    border: InputBorder.none,
                    icon: Icon(Icons.search_rounded,
                        color: AppColors.textMuted, size: 18),
                  ),
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            ),
            // 重登入口：token 約 40 分鐘過期，sp_dc 也會被 Spotify 淘汰。
            // 舊版只有「未登入」時才有鈕 → 過期後使用者只能重開 app。
            const SizedBox(width: 8),
            Tooltip(
              message: SpotifySession.instance.lastError ?? '重登 Spotify',
              child: OutlinedButton.icon(
                onPressed: _relogin,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('重登', style: TextStyle(fontSize: 12)),
                style: OutlinedButton.styleFrom(
                  foregroundColor:
                      SpotifySession.instance.lastError != null
                          ? AppColors.error
                          : AppColors.text,
                  side: const BorderSide(color: AppColors.border),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                ),
              ),
            ),
          ]),
          const SizedBox(height: 12),
          if (_searching)
            const Expanded(child: Center(child: CircularProgressIndicator()))
          else if (_error.isNotEmpty)
            Expanded(child: Center(child: Text('搜尋失敗: $_error', style: const TextStyle(color: AppColors.error))))
          else if (_tracks.isEmpty && _albums.isEmpty && _artists.isEmpty)
            const Expanded(
              child: Center(child: Text('輸入關鍵字開始搜尋', style: TextStyle(color: AppColors.textMuted))),
            )
          else
            Expanded(
              child: Column(children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: [
                    for (final f in const [('all', '全部'), ('tracks', '歌曲'), ('albums', '專輯'), ('artists', '藝人'), ('podcasts', 'Podcast')])
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(f.$2, style: const TextStyle(fontSize: 12)),
                          selected: _filter == f.$1,
                          onSelected: (_) => setState(() => _filter = f.$1),
                        ),
                      ),
                  ]),
                ),
                const SizedBox(height: 6),
                Expanded(child: _buildSearchResults()),
              ]),
            ),
           ],
       ]),
     );
   }


  // placeholder removed
            void _searchByName(String name) {
    _searchCtrl.text = name;
    _search(name);
  }

  void _openSpotify(String uri) {
    final id = uri.split(':').last;
    String type = 'track';
    if (uri.startsWith('spotify:show:')) type = 'show';
    if (uri.startsWith('spotify:episode:')) type = 'episode';
    if (uri.startsWith('spotify:album:')) type = 'album';
    if (uri.startsWith('spotify:artist:')) type = 'artist';
    final url = 'https://open.spotify.com/$type/$id';
    try { Process.run('cmd', ['/c', 'start', '', url]); } catch (_) {}
  }

  Widget _buildSearchResults() {
    if (_filter == 'albums') {
      if (_albums.isEmpty) {
        return const Center(child: Text('無專輯結果', style: TextStyle(color: AppColors.textMuted)));
      }
      return ListView.builder(
        itemCount: _albums.length,
        itemBuilder: (ctx, i) {
          final a = _albums[i];
          return ListTile(
            dense: true,
            leading: CachedCover(url: a.coverUrl, width: 40, height: 40, radius: 4, label: a.name, subtitle: a.artists.join(', '), icon: Icons.album_rounded),
            title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
            subtitle: Text(a.artists.join(', '), maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10, color: AppColors.textMuted)),
            trailing: const Icon(Icons.search_rounded, size: 16, color: AppColors.textMuted),
            onTap: () => _searchByName(a.name),
          );
        },
      );
    }
    if (_filter == 'artists') {
      if (_artists.isEmpty) {
        return const Center(child: Text('無藝人結果', style: TextStyle(color: AppColors.textMuted)));
      }
      return ListView.builder(
        itemCount: _artists.length,
        itemBuilder: (ctx, i) {
          final a = _artists[i];
          return ListTile(
            dense: true,
            leading: CachedCover(url: a.coverUrl, width: 40, height: 40, radius: 20, label: a.name, icon: Icons.person_rounded),
            title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
            trailing: const Icon(Icons.search_rounded, size: 16, color: AppColors.textMuted),
            onTap: () => _searchByName(a.name),
          );
        },
      );
    }
    if (_filter == 'podcasts') {
      if (_podcastShows.isEmpty && _podcastEpisodes.isEmpty) {
        return const Center(child: Text('無 Podcast 結果', style: TextStyle(color: AppColors.textMuted)));
      }
      return ListView(
        children: [
          if (_podcastShows.isNotEmpty) ..._podcastShows.map((s) => ListTile(
            dense: true,
            leading: CachedCover(url: s.coverUrl, width: 40, height: 40, radius: 4, label: s.name, subtitle: s.publisher, icon: Icons.podcasts_rounded),
            title: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
            subtitle: Text(s.publisher, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10, color: AppColors.textMuted)),
            trailing: const Icon(Icons.open_in_new_rounded, size: 16, color: AppColors.textMuted),
            onTap: () => _openSpotify(s.uri),
          )),
          if (_podcastEpisodes.isNotEmpty) ...[
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 8, 4, 4),
              child: Text('單集', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
            ),
            ..._podcastEpisodes.map((e) => ListTile(
              dense: true,
              leading: CachedCover(url: e.coverUrl, width: 40, height: 40, radius: 4, label: e.name, subtitle: e.showName, icon: Icons.mic_rounded),
              title: Text(e.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
              subtitle: Text('${e.showName}${e.durationMs > 0 ? '  ·  ${(e.durationMs ~/ 60000)} 分鐘' : ''}',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10, color: AppColors.textMuted)),
              trailing: const Icon(Icons.open_in_new_rounded, size: 16, color: AppColors.textMuted),
              onTap: () => _openSpotify(e.uri),
            )),
          ],
        ],
      );
    }
    if (_tracks.isEmpty) {
      return const Center(child: Text('無歌曲結果', style: TextStyle(color: AppColors.textMuted)));
    }
    return ListView.builder(
      itemCount: _tracks.length,
      itemBuilder: (ctx, i) {
        final t = _tracks[i];
        final local = _findLocal(t);
        return ListTile(
          dense: true,
          leading: CachedCover(url: t.coverUrl, width: 40, height: 40, radius: 4, label: t.name, subtitle: t.artists.join(', '), icon: Icons.music_note_rounded),
          title: Text(t.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
          subtitle: Text(
            '${t.artists.join(', ')}${local != null ? '  ● 已在本機' : ''}',
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10, color: local != null ? AppColors.accent : AppColors.textMuted),
          ),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            if (local != null)
              IconButton(
                icon: const Icon(Icons.play_arrow_rounded, color: AppColors.accent, size: 20),
                onPressed: () => _play(t),
                tooltip: '播放',
              )
            else
              IconButton(
                icon: const Icon(Icons.cloud_upload_outlined, color: AppColors.textMuted, size: 18),
                onPressed: () => _play(t),
                tooltip: '串流播放',
              ),
          ]),
        );
      },
    );
  }

}
