import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import '../../services/config_service.dart';
import '../../services/url_opener.dart';
import '../../services/spotify_session.dart';
import '../../services/spotify_gql_client.dart';
import 'package:flutter/foundation.dart';
import '../../app.dart';
import '../../services/player_controller.dart';
import '../../services/playlist_parser.dart';
import '../../services/sync_client.dart';
import '../../services/track_download_service.dart';
import '../../services/search_history_service.dart';
import '../downloads/track_downloads_screen.dart';
import '../../features/playlist_detail/playlist_detail_screen.dart';
import '../../widgets/dark_theme.dart';
import '../../widgets/recent_searches.dart';
import '../../widgets/spotify_login_dialog.dart';
import 'search_viewmodel.dart';

/// Spotify search: native GQL search → check local library → stream or queue.
class SearchPage extends StatefulWidget {
  const SearchPage({super.key});
  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _searchCtrl = TextEditingController();
  final _focus = FocusNode();
  late final SearchViewModel _vm;
  // 手機歷史記錄用 debounce：本機搜尋是逐鍵同步過濾（無送出動作），
  // 比照桌機 debounce 語意——暫停 350ms 才算一次「送出」記進歷史。
  Timer? _histDebounce;

  bool get _isMobile =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  /// 搜尋框有焦點且文字為空 → 顯示「最近搜尋」chips（失焦或輸入非空即隱藏）。
  bool get _showRecentSearches =>
      _focus.hasFocus && _searchCtrl.text.trim().isEmpty;

  @override
  void initState() {
    super.initState();
    _vm = SearchViewModel(isMobile: _isMobile);
    _vm.addListener(_onVm);
    _searchCtrl.addListener(_onQueryChanged);
    _focus.addListener(_onFocusChanged);
    // 歷史載入完成後 notifyListeners，chips／建議列隨 ListenableBuilder 更新。
    unawaited(SearchHistoryService.instance.load());
  }

  void _onVm() {
    if (mounted) setState(() {});
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _histDebounce?.cancel();
    _vm.removeListener(_onVm);
    _vm.dispose();
    _focus.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  /// 重登 Spotify：token 約 40 分鐘過期，sp_dc 也會被 Spotify 淘汰。
  /// 舊版只在「未登入」時顯示登入鈕 → 已登入但 token 過期時無路可走。
  Future<void> _relogin() async {
    await showSpotifyLogin(context);
    await SpotifySession.instance.load();
    if (!mounted) return;
    _vm.clearResults();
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
    _vm.rebuildLocalIndex();
  }

  void _onQueryChanged() {
    if (_isMobile) {
      // 手機本機搜尋是同步過濾（見 _buildMobileLocalSearch），逐鍵即時重繪。
      // 歷史：暫停 350ms 才記一筆（與桌機 debounce 同語意，純本地）。
      _histDebounce?.cancel();
      final q = _searchCtrl.text.trim();
      if (q.isNotEmpty) {
        _histDebounce = Timer(const Duration(milliseconds: 350), () {
          unawaited(SearchHistoryService.instance.add(q));
        });
      }
      // 線上搜尋：接 VM 的 debounce 入口（350ms＋世代守衛，與桌機 GQL
      // 同模式），350ms 後由 VM 依既有條件觸發 searchOnline（手機限定、
      // ≥2 字元）。R4 起線上結果區與歷史鉤隨 _vm 通知自然生效。
      _vm.onQueryChanged(_searchCtrl.text);
      if (mounted) setState(() {});
      return;
    }
    // 建議列＝純本地查表（見 widgets/recent_searches.dart），隨輸入即時重繪，
    // 不等 viewmodel 的 350ms debounce，也不同步觸發網路搜尋。
    if (mounted) setState(() {});
    _vm.onQueryChanged(_searchCtrl.text);
  }


  /// 別名候選＝config.searchNames 的鍵與值（鍵值兩側都可能是人類可讀名稱；
  /// 空字串由 suggestions() 濾除。此機制本身勿動，只讀取）。
  Iterable<String> _aliasCandidates() {
    final m = ConfigService.instance.config.searchNames;
    return [...m.keys, ...m.values];
  }

  /// 最近搜尋 chips＋自動完成建議列（R10 抽成 lib/widgets/recent_searches.dart
  /// 公開可測 widget）：ListenableBuilder 留在畫面端，歷史載入／增刪時重建
  /// 並傳入最新參數；畫面狀態（焦點＋空字、輸入文字）與服務回呼在此接上。
  /// 顯示條件與資料流同款：焦點＋空字 → chips；有字 → 本地建議列。
  Widget _buildRecentSearchesSection() {
    return ListenableBuilder(
      listenable: SearchHistoryService.instance,
      builder: (context, _) => RecentSearches(
        showRecentSearches: _showRecentSearches,
        history: SearchHistoryService.instance.history,
        aliases: _aliasCandidates(),
        query: _searchCtrl.text,
        onPick: _searchByName,
        onRemove: (q) => unawaited(SearchHistoryService.instance.remove(q)),
        onClear: () => unawaited(SearchHistoryService.instance.clear()),
      ),
    );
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
    final pls = _vm.localPlaylists
        .where((n) => q.isEmpty || n.toLowerCase().contains(q))
        .toList();
    final tracks = q.isEmpty
        ? const <MapEntry<String, String>>[]
        : (_vm.localIndex.entries.where((e) => e.key.contains(q)).toList()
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
            focusNode: _focus,
            decoration: InputDecoration(
              hintText: '搜尋歌單、歌曲…',
              isDense: true,
              contentPadding: EdgeInsets.symmetric(vertical: 10),
              border: InputBorder.none,
              icon: Icon(Icons.search_rounded,
                  color: AppColors.textMuted, size: 18),
            ),
            style: TextStyle(fontSize: 13),
          ),
        ),
        SizedBox(height: 16),
        // 手機／桌機同一套：焦點＋空字 → 最近搜尋 chips；有字 → 本地建議列。
        _buildRecentSearchesSection(),
        Expanded(
          child: ListView(children: [
            Text('歌單', style: sectionStyle),
            SizedBox(height: 8),
            if (pls.isEmpty)
              Padding(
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
                      style: TextStyle(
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
              _buildOnlineSection(sectionStyle),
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

  /// 手機線上搜尋（YouTube）：Spotube 式——點列播放，⬇ 下載入離線庫。
  Widget _buildOnlineSection(TextStyle sectionStyle) {
    return ListenableBuilder(
      listenable: TrackDownloadService.instance,
      builder: (context, _) {
        final dl = TrackDownloadService.instance;
        final active = dl.tasks.where(
            (t) => t.state == TrackDlState.running || t.state == TrackDlState.waiting);
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SizedBox(height: 16),
          Row(children: [
            Text('YouTube 線上', style: sectionStyle),
            const Spacer(),
            if (_vm.onlineSearching)
              const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 2)),
          ]),
          const SizedBox(height: 8),
          if (active.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: InkWell(
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const TrackDownloadsScreen())),
                child: Text(
                  active.length == 1
                      ? '⬇ 下載中：${active.first.title}（${(active.first.progress * 100).round()}%）· 查看'
                      : '⬇ 下載中：${active.length} 首 · 查看',
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.accent),
                ),
              ),
            ),
          if (_vm.onlineResults.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text('沒有線上結果', style: TextStyle(
                  fontSize: 12, color: AppColors.textMuted)),
            ),
          for (final r in _vm.onlineResults)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: r.thumbnailUrl.isNotEmpty
                    ? Image.network(r.thumbnailUrl,
                        width: 44, height: 44, fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                            width: 44,
                            height: 44,
                            color: AppColors.surfaceLight))
                    : Container(width: 44, height: 44,
                        color: AppColors.surfaceLight),
              ),
              title: Text(r.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13)),
              subtitle: Text(r.author,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 11, color: AppColors.textMuted)),
              trailing: IconButton(
                icon: const Icon(Icons.download_rounded, size: 20),
                tooltip: '下載（離線）',
                onPressed: () {
                  TrackDownloadService.instance.enqueue(r.title, r.author);
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                      content: Text('排入下載：${r.title}'),
                      duration: const Duration(seconds: 2)));
                },
              ),
              onTap: () => PlayerController.instance.play(
                  '${r.author} - ${r.title}'.trim(),
                  title: r.title,
                  artist: r.author,
                  coverUrl: r.thumbnailUrl),
            ),
        ]);
      },
    );
  }


  /// Play: local file if available, else resolve stream URL.
  Future<void> _play(SpotifyTrackItem t) async {
    final local = _vm.findLocal(t);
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
      padding: EdgeInsets.fromLTRB(24, 16, 24, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (!loggedIn)
          Expanded(
            child: Center(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(Icons.search_rounded, size: 56, color: AppColors.textMuted),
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
                    backgroundColor: AppColors.accent,
                    foregroundColor: AppColors.accentInk,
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
                  focusNode: _focus,
                  autofocus: false,
                  decoration: InputDecoration(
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
                  side: BorderSide(color: AppColors.border),
                  padding:
                      EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                ),
              ),
            ),
          ]),
          SizedBox(height: 12),
          // 手機／桌機同一套：焦點＋空字 → 最近搜尋 chips；有字 → 本地建議列。
          _buildRecentSearchesSection(),
          if (_vm.searching)
            Expanded(child: Center(child: CircularProgressIndicator()))
          else if (_vm.error.isNotEmpty)
            Expanded(child: Center(child: Text('搜尋失敗: ${_vm.error}', style: TextStyle(color: AppColors.error))))
          else if (_vm.tracks.isEmpty && _vm.albums.isEmpty && _vm.artists.isEmpty)
            Expanded(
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
                          selected: _vm.filter == f.$1,
                          onSelected: (_) => _vm.setFilter(f.$1),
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
    _vm.search(name);
  }

  void _openSpotify(String uri) {
    final id = uri.split(':').last;
    String type = 'track';
    if (uri.startsWith('spotify:show:')) type = 'show';
    if (uri.startsWith('spotify:episode:')) type = 'episode';
    if (uri.startsWith('spotify:album:')) type = 'album';
    if (uri.startsWith('spotify:artist:')) type = 'artist';
    final url = 'https://open.spotify.com/$type/$id';
    // 不走 cmd /c start（cmd 是 shell，URL 內容會被特殊字元解析）。
    unawaited(UrlOpener.open(url));
  }

  Widget _buildSearchResults() {
    if (_vm.filter == 'albums') {
      if (_vm.albums.isEmpty) {
        return Center(child: Text('無專輯結果', style: TextStyle(color: AppColors.textMuted)));
      }
      return ListView.builder(
        itemCount: _vm.albums.length,
        itemBuilder: (ctx, i) {
          final a = _vm.albums[i];
          return ListTile(
            dense: true,
            leading: CachedCover(url: a.coverUrl, width: 40, height: 40, radius: 4, label: a.name, subtitle: a.artists.join(', '), icon: Icons.album_rounded),
            title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
            subtitle: Text(a.artists.join(', '), maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10, color: AppColors.textMuted)),
            trailing: Icon(Icons.search_rounded, size: 16, color: AppColors.textMuted),
            onTap: () => _searchByName(a.name),
          );
        },
      );
    }
    if (_vm.filter == 'artists') {
      if (_vm.artists.isEmpty) {
        return Center(child: Text('無藝人結果', style: TextStyle(color: AppColors.textMuted)));
      }
      return ListView.builder(
        itemCount: _vm.artists.length,
        itemBuilder: (ctx, i) {
          final a = _vm.artists[i];
          return ListTile(
            dense: true,
            leading: CachedCover(url: a.coverUrl, width: 40, height: 40, radius: 20, label: a.name, icon: Icons.person_rounded),
            title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
            trailing: Icon(Icons.search_rounded, size: 16, color: AppColors.textMuted),
            onTap: () => _searchByName(a.name),
          );
        },
      );
    }
    if (_vm.filter == 'podcasts') {
      if (_vm.podcastShows.isEmpty && _vm.podcastEpisodes.isEmpty) {
        return Center(child: Text('無 Podcast 結果', style: TextStyle(color: AppColors.textMuted)));
      }
      return ListView(
        children: [
          if (_vm.podcastShows.isNotEmpty) ..._vm.podcastShows.map((s) => ListTile(
            dense: true,
            leading: CachedCover(url: s.coverUrl, width: 40, height: 40, radius: 4, label: s.name, subtitle: s.publisher, icon: Icons.podcasts_rounded),
            title: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
            subtitle: Text(s.publisher, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10, color: AppColors.textMuted)),
            trailing: Icon(Icons.open_in_new_rounded, size: 16, color: AppColors.textMuted),
            onTap: () => _openSpotify(s.uri),
          )),
          if (_vm.podcastEpisodes.isNotEmpty) ...[
            Padding(
              padding: EdgeInsets.fromLTRB(4, 8, 4, 4),
              child: Text('單集', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
            ),
            ..._vm.podcastEpisodes.map((e) => ListTile(
              dense: true,
              leading: CachedCover(url: e.coverUrl, width: 40, height: 40, radius: 4, label: e.name, subtitle: e.showName, icon: Icons.mic_rounded),
              title: Text(e.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
              subtitle: Text('${e.showName}${e.durationMs > 0 ? '  ·  ${(e.durationMs ~/ 60000)} 分鐘' : ''}',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10, color: AppColors.textMuted)),
              trailing: Icon(Icons.open_in_new_rounded, size: 16, color: AppColors.textMuted),
              onTap: () => _openSpotify(e.uri),
            )),
          ],
        ],
      );
    }
    if (_vm.tracks.isEmpty) {
      return Center(child: Text('無歌曲結果', style: TextStyle(color: AppColors.textMuted)));
    }
    return ListView.builder(
      itemCount: _vm.tracks.length,
      itemBuilder: (ctx, i) {
        final t = _vm.tracks[i];
        final local = _vm.findLocal(t);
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
                icon: Icon(Icons.cloud_upload_outlined, color: AppColors.textMuted, size: 18),
                onPressed: () => _play(t),
                tooltip: '串流播放',
              ),
          ]),
        );
      },
    );
  }

}
