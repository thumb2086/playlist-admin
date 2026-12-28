import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../app.dart';
import '../../models/playlist_item.dart';
import '../../services/config_service.dart';
import '../../services/playlist_parser.dart';
import '../../services/spotify_session.dart';
import '../../services/podcast_service.dart';
import '../../services/player_controller.dart';
import '../../services/playback_history.dart';
import '../../services/sync_client.dart';
import '../../widgets/dark_theme.dart';
import '../../widgets/spotify_login_dialog.dart';
import 'home_viewmodel.dart';
import '../../features/playlist_detail/playlist_detail_screen.dart';
import '../../features/library/library_screen.dart';

/// Spotify-style home: greeting + sections (Made For You, Daily Mixes…),
/// new releases and browse categories — all via the native Spotify GQL API.
class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late final HomeViewModel _vm;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _vm = HomeViewModel();
    _vm.addListener(_onVm);
  }

  @override
  void dispose() {
    _vm.removeListener(_onVm);
    _vm.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onVm() {
    if (mounted) setState(() {});
  }


  @override
  Widget build(BuildContext context) {
    final loggedIn = _vm.loggedIn;
    final isMobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    // 分類篩選後的區段（卡片層級過濾，空區段隱藏）。
    final homeSections = <HomeSection>[];
    for (final s in _vm.sections) {
      // Spotify 自己的「最近播放」區段跳過：我們已用本機播放歷史畫了同名區塊，
      // 兩者並列會出現兩個「最近播放」標題（下方那個還是空卡）。
      // 中英兩種 locale 都擋（Spotify 帳號語系可切換）。
      final sTitle = s.title.trim().toLowerCase();
      if (sTitle == '最近播放' || sTitle == 'recently played') continue;
      final cards = s.cards.where(_cardPasses).toList();
      if (cards.isNotEmpty) {
        homeSections.add(HomeSection(title: s.title, cards: cards));
      }
    }
    final showNew = _vm.homeFilter != 'podcast' && _vm.newReleases.isNotEmpty;
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 16, 24, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (!loggedIn || isMobile)
          _buildLoginPrompt()
        else if (_vm.loading)
          Expanded(child: Center(child: CircularProgressIndicator()))
        else if (_vm.error.isNotEmpty)
          Expanded(child: Center(child: Text('載入失敗: ${_vm.error}', style: TextStyle(color: AppColors.error))))
        else if (_vm.sections.isEmpty && _vm.newReleases.isEmpty && _vm.browse.isEmpty)
          Expanded(child: Center(child: Text('沒有可顯示的內容', style: TextStyle(color: AppColors.textMuted))))
        else
          Expanded(
            child: RefreshIndicator(
              onRefresh: _vm.load,
              child: ListView(
                controller: _scroll,
                children: [
                  _filterChips(),
                  // 本機歌單永遠排在 Spotify 推薦之前：有自己的東西就先看到。
                  if (_vm.homeFilter != 'podcast' &&
                      _vm.localPlaylists.isNotEmpty)
                    _sectionRow('你的歌單', _vm.localPlaylists),
                  if (_vm.homeFilter != 'podcast') _recentSection(),
                  for (final s in homeSections) _sectionRow(s.title, s.cards),
                  if (showNew) ...[
                    const SizedBox(height: 8),
                    _sectionRow('新發行',
                        _vm.newReleases.map((r) => HomeCard(uri: r.uri, name: r.name, subtitle: r.artists, coverUrl: r.coverUrl)).toList()),
                  ],
                  if (_vm.homeFilter == 'all')
                    for (final b in _vm.browse) ...[
                      const SizedBox(height: 8),
                      _sectionRow(b.title, b.cards),
                    ],
                  const SizedBox(height: 20),
                ],
              ),
            ),
          ),
      ]),
    );
  }

  Widget _buildLoginPrompt() {
    final isMobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    if (isMobile) {
      // 手機首頁直接是歌單庫（同步來的歌單卡），不再是一片黑的引導頁。
      return Expanded(child: const LibraryPage());
    }
    return Expanded(
      child: ListView(
        padding: EdgeInsets.only(bottom: 24),
        children: [
          SizedBox(height: 20),
          // 沒登入也看得到本機歌單。
          if (_vm.localPlaylists.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: _sectionRow('你的歌單', _vm.localPlaylists),
            ),
          SizedBox(height: 20),
          // Spotify 登入區
          Center(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(Icons.music_note_rounded, size: 56, color: AppColors.textMuted),
              const SizedBox(height: 16),
              const Text('連接你的 Spotify 帳號', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              Text('登入後即可瀏覽個人化主頁、你的歌單並搜尋串流',
                  style: TextStyle(fontSize: 12, color: AppColors.textMuted.withValues(alpha: 0.8))),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: () async {
                  await showSpotifyLogin(context);
                  await SpotifySession.instance.load();
                  _vm.load();
                },
                icon: const Icon(Icons.login_rounded, size: 18),
                label: const Text('Spotify 登入'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.accent,
                  foregroundColor: AppColors.accentInk,
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 32),
          // 快速操作
          const Text('快速操作', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          Row(children: [
            _quickAction(Icons.groups_rounded, '一起聽', () {
              // Switch to Jam tab
            }),
            const SizedBox(width: 12),
            _quickAction(Icons.search_rounded, '搜尋', () {
              // Switch to Search tab
            }),
            const SizedBox(width: 12),
            _quickAction(Icons.library_music_rounded, '音樂庫', () {
              // Switch to Library tab
            }),
            const SizedBox(width: 12),
            _quickAction(Icons.school_outlined, '新手導引', () {
              MainShell.startTour(); // 逐頁導覽
            }),
          ]),
        ],
      ),
    );
  }

  Widget _quickAction(IconData icon, String label, VoidCallback onTap) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 20),
          decoration: BoxDecoration(
            color: AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(children: [
            Icon(icon, size: 28, color: AppColors.accent),
            const SizedBox(height: 8),
            Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
          ]),
        ),
      ),
    );
  }

  Widget _sectionRow(String title, List<HomeCard> cards) =>
      _SectionRow(title: title, cards: cards, cardBuilder: _card);

  /// 最近播放（Spotube 首頁的 personalized 區塊同款）：本機播放歷史，
  /// 連續重複去重，點卡片直接播同一首（本機查找優先、無檔走串流）。
  Widget _recentSection() {
    final cards = _recentCards();
    if (cards.isEmpty) return const SizedBox.shrink();
    return _SectionRow(title: '最近播放', cards: cards, cardBuilder: _recentCard);
  }

  List<HomeCard> _recentCards() {
    final cards = <HomeCard>[];
    var lastKey = '';
    for (final e in PlaybackHistory.instance.recent(limit: 80)) {
      final key = '${e.title}\u0000${e.artist}';
      if (key == lastKey) continue;
      lastKey = key;
      // 磁碟命名權威慣例是「曲名 - 歌手」（R13 統一），track_covers 也照這個
      // stem 存檔；反過來寫會讓 localTrackCoverPath 全 miss → 封面空白。
      final stem = e.artist.isEmpty ? e.title : '${e.title} - ${e.artist}';
      cards.add(HomeCard(
        uri: 'local:track:${Uri.encodeComponent(stem)}',
        name: e.title,
        subtitle: e.artist,
        coverFile: SyncClient.localTrackCoverPath(stem.toLowerCase()),
      ));
      if (cards.length >= 15) break;
    }
    return cards;
  }

  /// 最近播放卡片：封面用本機 cover sidecar，點了就播。
  Widget _recentCard(HomeCard c) {
    final stem = Uri.decodeComponent(c.uri.replaceFirst('local:track:', ''));
    return GestureDetector(
      onTap: () {
        final artist = c.subtitle.trim();
        PlayerController.instance.play(
          stem,
          title: c.name,
          artist: artist,
          coverUrl: c.coverFile,
        );
      },
      child: Container(
        width: 130,
        margin: const EdgeInsets.only(right: 10),
        decoration: BoxDecoration(
          color: AppColors.surfaceLight,
          borderRadius: BorderRadius.circular(10),
        ),
        padding: const EdgeInsets.all(10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 110,
              height: 110,
              child: CachedCover(
                url: c.coverUrl,
                filePath: c.coverFile,
                width: 110,
                height: 110,
                radius: 8,
                label: c.name,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(c.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w600)),
          if (c.subtitle.isNotEmpty)
            Text(c.subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 11, color: AppColors.textMuted)),
        ]),
      ),
    );
  }

  /// 分類篩選是否放行這張卡（show/episode = podcast，其餘 = 歌單/音樂）。
  static bool _isPodcastCard(HomeCard c) =>
      _uriHas(c.uri, 'show') || _uriHas(c.uri, 'episode');

  bool _cardPasses(HomeCard c) {
    final pod = _isPodcastCard(c);
    if (_vm.homeFilter == 'podcast') return pod;
    if (_vm.homeFilter == 'music') return !pod;
    return true;
  }

  Widget _filterChips() {
    Widget chip(String label, String v) {
      final active = _vm.homeFilter == v;
      return GestureDetector(
        onTap: () => _vm.setFilter(v),
        child: Container(
          margin: const EdgeInsets.only(right: 8),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: active ? AppColors.accentDim : AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(label,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: active ? AppColors.accent : AppColors.textMuted)),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 2),
      child: Row(children: [
        chip('全部', 'all'),
        chip('歌單', 'music'),
        chip('Podcast', 'podcast'),
      ]),
    );
  }

  /// Spotify 給的 uri 形式不定：`spotify:episode:xxx` / `https://…/episode/xxx`
  /// 都有，冒號檢查會漏 → 掉進 else 被當音樂串流（歷史 bug）。
  static bool _uriHas(String uri, String kind) =>
      uri.contains(':$kind:') || uri.contains('/$kind/');

  Widget _card(HomeCard c) {
    final isPodcast = _uriHas(c.uri, 'show') || _uriHas(c.uri, 'episode');
    return Stack(
      children: [
        // Main card body — tap navigates to detail page.
        GestureDetector(
          onTap: () => _openDetail(c),
          child: Container(
            width: 130,
            margin: const EdgeInsets.only(right: 10),
            decoration: BoxDecoration(
              color: AppColors.surfaceLight,
              borderRadius: BorderRadius.circular(10),
            ),
            padding: const EdgeInsets.all(10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Stack(children: [
                  SizedBox(
                    width: 110, height: 110,
                    child: CachedCover(
                      url: c.coverUrl,
                      filePath: c.coverFile,
                      width: 110, height: 110, radius: 8,
                      label: c.name, subtitle: c.subtitle,
                      icon: isPodcast ? Icons.podcasts_rounded : Icons.music_note_rounded,
                    ),
                  ),
                ]),
              ),
              const SizedBox(height: 6),
              Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
              if (c.subtitle.isNotEmpty)
                Text(c.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 9, color: AppColors.textMuted.withValues(alpha: 0.8))),
            ]),
          ),
        ),
        // Play button overlay — tap plays directly (queues entire playlist).
        Positioned(
          right: 16, bottom: 50,
          child: GestureDetector(
            onTap: () => _onQuickPlay(c),
            child: Container(
              width: 36, height: 36,
              decoration: BoxDecoration(
                color: AppColors.accent,
                shape: BoxShape.circle,
                boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.3), blurRadius: 6)],
              ),
              child: const Icon(Icons.play_arrow_rounded, color: AppColors.accentInk, size: 22),
            ),
          ),
        ),
      ],
    );
  }

/// Card body tap → navigate to PlaylistDetailPage.
  Future<void> _openDetail(HomeCard c) async {
    final uri = c.uri;
    if (uri.isEmpty) return;

    // 本機歌單（首頁「你的歌單」）：直接開本機詳情，不經 Spotify。
    if (uri.startsWith('local:')) {
      final name = uri.substring('local:'.length);
      final cfg = ConfigService.instance.config;
      final items = PlaylistParser.loadLocalItems(cfg.playlistsPath, name);
      if (items.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('歌單是空的或檔案不存在')));
        }
        return;
      }
      if (mounted) {
        MainShell.showDetail(PlaylistDetailPage(title: name, items: items));
      }
      return;
    }

    if (_uriHas(uri, 'playlist')) {
      final id = uri.split(':').last;
      try {
        final tracks = await _vm.fetchPlaylistTracks(id);
        if (tracks.isNotEmpty && mounted) {
          final spotifyUrl = 'https://open.spotify.com/playlist/$id';
          MainShell.showDetail(PlaylistDetailPage(
            title: c.name, subtitle: c.subtitle, coverUrl: c.coverUrl,
            spotifyUrl: spotifyUrl,
            items: tracks.map((t) => PlaylistItem(
              name: t.name, artist: t.artists.join(', '),
              durationMs: t.durationMs, coverUrl: t.coverUrl,
              audioQuery: t.displayName, isrc: t.isrc, album: t.album,
            )).toList(),
          ));
          return;
        }
      } catch (_) {}
      final episodes = await _vm.fetchPodcastEpisodes(c.name);
      if (episodes.isNotEmpty && mounted) {
        MainShell.showDetail(PlaylistDetailPage(
          title: c.name, coverUrl: c.coverUrl, items: episodes, isPodcast: true,
        ));
        return;
      }
      // Both playlist and RSS failed — show error.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('歌單載入失敗')));
      }

    } else if (_uriHas(uri, 'show')) {
      var episodes = await _vm.fetchPodcastEpisodes(c.name);
      String? feedUrl = ConfigService.instance.config.podcastSubscriptions[c.name];
      // 未訂閱的節目：iTunes 找 feed → 抓集數列表（跟播放的兜底對稱），
      // 讓沒訂閱的也能進列表自己選集，不再被踢回。
      if (episodes.isEmpty) {
        try {
          final shows = await PodcastService.instance.searchPodcasts(c.name);
          feedUrl = shows
              .map((s) => s.feedUrl)
              .where((u) => u.isNotEmpty)
              .firstOrNull;
          if (feedUrl != null) episodes = await _vm.fetchEpisodesByFeed(feedUrl, c.name);
        } catch (_) {}
      }
      if (episodes.isNotEmpty && mounted) {
        MainShell.showDetail(PlaylistDetailPage(
          title: c.name, coverUrl: c.coverUrl, items: episodes, isPodcast: true,
          subscribeUrl: feedUrl,
        ));
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('找不到此節目的集數（未訂閱且 iTunes 無結果）')));
      }

    } else if (_uriHas(uri, 'episode')) {
      await _playEpisodeCard(c);

    } else {
      // Album, Artist, or unknown — try streaming.
      PlayerController.instance.play(c.name, title: c.name, coverUrl: c.coverUrl);
    }
  }

  /// Episode 卡片：Spotify 只給單集標題，拿標題去已訂閱 RSS 裡找（有 cache）。
  /// 找到 → 整個節目入 queue 並播該集；找不到 → 明確提示，不拿標題騙 YouTube。
  Future<void> _playEpisodeCard(HomeCard c) async {
    PlaylistItem? hit;
    final subs = ConfigService.instance.config.podcastSubscriptions;
    final all = await Future.wait(subs.keys.map((show) async {
      try {
        return await _vm.fetchPodcastEpisodes(show);
      } catch (_) {
        return <PlaylistItem>[];
      }
    }));
    for (final eps in all) {
      for (final e in eps) {
        if (e.name == c.name) { hit = e; break; }
      }
      if (hit != null) break;
    }
    if (hit == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('找不到此單集（可能未訂閱該節目）: ${c.name}')));
      }
      return;
    }
    final episode = hit; // final：closure 內才享有非空提升
    final showName = episode.artist;
    final eps = await _vm.fetchPodcastEpisodes(showName);
    final idx = eps.indexWhere((e) => e.name == episode.name);
    PlayerController.instance.setQueue(
      eps.map((e) => e.audioQuery).toList(),
      titles: eps.map((e) => e.name).toList(),
      startIndex: idx < 0 ? 0 : idx,
      items: eps,
    );
    // RSS 沒帶封面時用卡片封面（播放條縮圖）。
    var playTarget = episode;
    if (playTarget.coverUrl == null && c.coverUrl != null) {
      playTarget = PlaylistItem(
        name: episode.name, artist: episode.artist,
        audioQuery: episode.audioQuery, audioUrl: episode.audioUrl,
        coverUrl: c.coverUrl, isEpisode: episode.isEpisode,
      );
    }
    PlayerController.instance.playItem(playTarget);
  }


  /// Play button tap → quick play (queue entire list + play first).
  Future<void> _onQuickPlay(HomeCard c) async {
    final uri = c.uri;
    if (uri.isEmpty) return;
    // 本機歌單：整份入佇列並從第一首播。
    if (uri.startsWith('local:')) {
      final name = uri.substring('local:'.length);
      final cfg = ConfigService.instance.config;
      final items = PlaylistParser.loadLocalItems(cfg.playlistsPath, name);
      if (items.isEmpty) return;
      PlayerController.instance.setQueue(
          items.map((i) => i.audioQuery).toList(),
          titles: items.map((i) => i.name).toList(),
          startIndex: 0,
          items: items);
      PlayerController.instance.playItem(items.first);
      return;
    }
    if (_uriHas(uri, 'playlist')) {
      final id = uri.split(':').last;
      try {
        final tracks = await _vm.fetchPlaylistTracks(id);
        if (tracks.isNotEmpty) {
          final paths = tracks.map((t) => t.displayName).toList();
          final titles = tracks.map((t) => t.name).toList();
          PlayerController.instance.setQueue(paths, titles: titles, startIndex: 0);
          PlayerController.instance.play(tracks.first.displayName,
              title: tracks.first.name, artist: tracks.first.artists.join(', '),
              coverUrl: tracks.first.coverUrl, album: tracks.first.album);
          return;
        }
      } catch (e) { print('[HOME] quickPlay err: $e'); }
      // Playlist fetch failed — don't stream the playlist name.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('歌單載入失敗')));
      }
    } else if (_uriHas(uri, 'show')) {
      PlayerController.instance.playPodcastShow(c.name, coverUrl: c.coverUrl);
    } else if (_uriHas(uri, 'episode')) {
      await _playEpisodeCard(c);
    } else {
      // Album / Artist — stream as music.
      PlayerController.instance.play(c.name, title: c.name, coverUrl: c.coverUrl);
    }
  }


}


/// 單一橫向卡片列：自帶**可見捲動桿**（看得到、可直接拖 = 「無法滑動到右側」的解法）。
class _SectionRow extends StatefulWidget {
  final String title;
  final List<HomeCard> cards;
  final Widget Function(HomeCard) cardBuilder;
  const _SectionRow(
      {required this.title, required this.cards, required this.cardBuilder});

  @override
  State<_SectionRow> createState() => _SectionRowState();
}

class _SectionRowState extends State<_SectionRow> {
  final _ctrl = ScrollController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.cards.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Text(widget.title,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
      ),
      SizedBox(
        height: 170,
        child: Scrollbar(
          controller: _ctrl,
          thumbVisibility: true,
          child: ListView.builder(
            controller: _ctrl,
            scrollDirection: Axis.horizontal,
            itemCount: widget.cards.length,
            itemBuilder: (ctx, i) => widget.cardBuilder(widget.cards[i]),
          ),
        ),
      ),
    ]);
  }
}
