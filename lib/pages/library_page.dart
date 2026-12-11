import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../app.dart';
import '../services/config_service.dart';
import '../services/i18n.dart';
import '../services/playlist_parser.dart';
import '../services/usb_exporter.dart';
import '../services/fs_paths.dart';
import '../models/playlist.dart';
import 'playlist_detail_page.dart';
import 'spotify_library_page.dart';
import 'sync_page.dart';
import '../services/history_recorder.dart';
import '../services/chinese_converter.dart';
import '../services/library_organizer.dart';
import '../widgets/dark_theme.dart';
import '../services/spotify_gql_client.dart';
import '../services/spotify_session.dart';
import '../services/sync_client.dart';

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});
  @override
  State<LibraryPage> createState() => LibraryPageState();
}

class LibraryPageState extends State<LibraryPage> {
  bool _exporting = false;
  bool _organizing = false;
  final _urlCtrl = TextEditingController();
  Map<String, _PlStats> _stats = {};
  List<PlaylistConfig> _playlists = [];
  String _sourceFilter = 'all'; // all / spotify / local
  bool _loading = false;
  int _refreshVersion = 0;
  Timer? _refreshDebounce;
  final Map<String, String> _covers = {};
  final Set<String> _coverLoading = {};

  @override
  void dispose() {
    _refreshDebounce?.cancel();
    I18N.instance.removeListener(_onI18n);
    _urlCtrl.dispose();
    ConfigService.instance.removeListener(_onConfigChanged);
    super.dispose();
  }

  void _onI18n() { if (mounted) setState(() {}); }

  @override
  void initState() {
    super.initState();
    I18N.instance.addListener(_onI18n);
    ConfigService.instance.addListener(_onConfigChanged);
    _refresh();
  }

  void _onConfigChanged() {
    // 每次存檔都全量掃描太傷：debounce 500ms 合併。
    _refreshDebounce?.cancel();
    _refreshDebounce = Timer(const Duration(milliseconds: 500), () {
      if (mounted) _refresh();
    });
  }

  Future<void> _refresh({bool cleanOrphans = false}) async {
    final version = ++_refreshVersion;
    setState(() => _loading = true);
    final cfg = ConfigService.instance.config;
    final plDir = Directory(cfg.playlistsPath);
    final libDir = Directory(cfg.libraryPath);
    final stats = <String, _PlStats>{};

    // Build a set of all audio file stems from the library (recursive)
    // Only match MP3 & FLAC in playlists; M4A stays as source only
    final libStems = <String>{};
    if (await libDir.exists()) {
      await for (final f in libDir.list(recursive: true, followLinks: false)) {
        if (f is File) {
          final low = f.path.toLowerCase();
          if (low.endsWith('.mp3') || low.endsWith('.flac')) {
            libStems.add(File(f.path).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase());
          }
        }
      }
    }

    // Also scan mp3/m4a/flac subdirectories of basePath if libraryPath doesn't contain them
    final baseDir = Directory(cfg.basePath);
    if (baseDir.path.toLowerCase() != libDir.path.toLowerCase() && await baseDir.exists()) {
      for (final sub in ['mp3', 'm4a', 'flac']) {
        final subDir = Directory(joinPath(cfg.basePath, sub));
        if (await subDir.exists()) {
          await for (final f in subDir.list(recursive: true, followLinks: false)) {
            if (f is File) {
              final low = f.path.toLowerCase();
              if (low.endsWith('.mp3') || low.endsWith('.flac')) {
                libStems.add(File(f.path).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase());
              }
            }
          }
        }
      }
    }

    final knownNames = cfg.urlNames.values.map((n) => n.toLowerCase()).toSet();
    if (await plDir.exists()) {
      final toDelete = <String>[];
      await for (final e in plDir.list()) {
        if (e is File && e.path.toLowerCase().endsWith('.m3u8')) {
          try {
            final baseName = File(e.path).uri.pathSegments.last;
            if (PlaylistParser.isInternalPlaylist(baseName)) continue;
            final nameNoExt = baseName.replaceAll('.m3u8', '').toLowerCase();

            // Orphan deletion only on explicit manual refresh
            if (cleanOrphans && !knownNames.contains(nameNoExt)) {
              toDelete.add(e.path);
              continue;
            }

            final stat = await e.stat();
            if (stat.size == 0) continue;

            final lines = await e.readAsLines();
            int total = 0, matched = 0;
            for (final line in lines) {
              if (!line.startsWith('#') && line.trim().isNotEmpty) {
                total++;
                // 歌單路徑是 URI-encoded（Echo 相容），先解碼再比對
                var raw = line;
                try { raw = Uri.decodeComponent(raw); } catch (_) {}
                final sep = raw.contains('\\') || raw.contains('/');
                final name = sep ? raw.split(RegExp(r'[\\/]')).last : raw;
                final stem = name.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase();
                if (libStems.contains(stem)) { matched++; continue; }
                if (stem.contains(' - ')) {
                  final parts = stem.split(' - ');
                  if (parts.length >= 2) {
                    final reversed = '${parts[1]} - ${parts[0]}';
                    if (libStems.contains(reversed)) { matched++; continue; }
                    final titlePart = parts[0].trim();
                    if (titlePart.length >= 2 &&
                        libStems.any((s) => s.startsWith(titlePart) || s.contains(' $titlePart '))) {
                      matched++; continue;
                    }
                  }
                }
              }
            }
            stats[baseName.replaceAll('.m3u8', '')] = _PlStats(total, matched);
          } catch (e) {
            debugPrint('[LibraryPage] 處理檔案失敗: $e');
          }
        }
      }
      for (final path in toDelete) {
        try { await File(path).delete(); } catch (e) {
          debugPrint('[LibraryPage] 刪除 $path 失敗: $e');
        }
      }
    }
    if (version != _refreshVersion) return;
    // 合併 Spotify 訂閱（remote）與本機 m3u8（local-only），加來源標記
    // 簡繁正規化後比對：舊管線曾寫出簡體檔名的同名歌單，會與遠端歌單重複顯示
    if (!ChineseConverter.instance.isLoaded) {
      try { await ChineseConverter.instance.load(); } catch (_) {}
    }
    if (version != _refreshVersion) return;
    String normKey(String s) {
      var t = s.trim().toLowerCase();
      if (ChineseConverter.instance.isLoaded) {
        t = ChineseConverter.instance.toTraditional(t);
      }
      return t;
    }
    final remoteNames = cfg.urlNames.values.map(normKey).toSet();
    final combined = <PlaylistConfig>[];
    final seenKeys = <String>{};
    for (final e in cfg.urlNames.entries) {
      if (!seenKeys.add(normKey(e.value))) continue;
      combined.add(PlaylistConfig(url: e.key, name: e.value));
    }
    final localNames = <String>[];
    final seenLocal = <String>{};
    if (await plDir.exists()) {
      await for (final e in plDir.list()) {
        if (e is File && e.path.toLowerCase().endsWith('.m3u8')) {
          final base = File(e.path).uri.pathSegments.last.replaceAll('.m3u8', '');
          if (PlaylistParser.isInternalPlaylist(base + '.m3u8')) continue;
          if (!remoteNames.contains(normKey(base)) && seenLocal.add(normKey(base))) localNames.add(base);
        }
      }
    }
    for (final n in localNames) combined.add(PlaylistConfig(url: '', name: n));

    if (mounted) setState(() { _stats = stats; _playlists = combined; _loading = false; });
    unawaited(_loadCovers(combined));
    HistoryRecorder.record().ignore();
  }

  /// 歌單真封面（Spotify URL -> parsePlaylistCover），只抓還沒有的，
  /// 已在載入中的跳過；沒登入/失敗維持卡片漸層佔位。
  Future<void> _loadCovers(List<PlaylistConfig> list) async {
    if (!SpotifySession.instance.isLoggedIn) return;
    final gql = SpotifyGqlClient();
    final targets = list
        .where((p) =>
            p.url.isNotEmpty &&
            !_covers.containsKey(p.url) &&
            !_coverLoading.contains(p.url))
        .toList();
    if (targets.isEmpty) return;
    await Future.wait(targets.map((p) async {
      _coverLoading.add(p.url);
      final id =
          RegExp(r'playlist[/:]([A-Za-z0-9]+)').firstMatch(p.url)?.group(1);
      if (id == null || id.isEmpty) {
        _coverLoading.remove(p.url);
        return;
      }
      try {
        final data = await gql.fetchPlaylist(id, offset: 0, limit: 1);
        final pc = SpotifyTrackItem.parsePlaylistCover(data);
        if (pc != null && pc.isNotEmpty && mounted) {
          setState(() => _covers[p.url] = pc);
        }
      } catch (_) {
      } finally {
        _coverLoading.remove(p.url);
      }
    }));
  }

  void _addUrl() {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) return;
    final cfg = ConfigService.instance.config;
    final id = url.split('/').last.split('?').first;
    cfg.urlNames[url] = id.substring(0, id.length.clamp(0, 12)).replaceAll(RegExp(r'[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202f\u2060-\u206f\ufeff]'), '').trim();
    ConfigService.instance.save();
    _urlCtrl.clear();
    setState(() {});
  }

  /// 歌單整理：歌單外歌曲 → 未分類\（歌單原位，m3u8 路徑不變）。
  Future<void> _organize() async {
    if (_organizing) return;
    // 手機通常沒有 m3u8（同步只拉音樂檔）：一點整理全庫搬進未分類，擋下。
    try {
      final plDir = Directory(ConfigService.instance.config.playlistsPath);
      var hasM3u8 = false;
      if (await plDir.exists()) {
        await for (final e in plDir.list(followLinks: false)) {
          if (e is File && e.path.toLowerCase().endsWith('.m3u8')) {
            hasM3u8 = true;
            break;
          }
        }
      }
      if (!hasM3u8) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('沒有本機歌單（m3u8），整理會把全部歌曲搬走，已拒絕'),
              duration: Duration(seconds: 3)));
        }
        return;
      }
    } catch (_) {}
    setState(() => _organizing = true);
    try {
      final r = await LibraryOrganizer.organize(log: (m) => debugPrint(m));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                '整理完成：歌單保留 ${r.kept} 首、移入${LibraryOrganizer.unsortedDirName} ${r.moved} 首'),
            duration: const Duration(seconds: 3)));
        await _refresh();
      }
    } finally {
      if (mounted) setState(() => _organizing = false);
    }
  }

  Future<void> _export() async {
    if (_exporting) return;
    final plDir = Directory(ConfigService.instance.config.playlistsPath);
    if (!await plDir.exists()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('播放清單資料夾不存在')));
      }
      return;
    }

    final files = <String>[];
    await for (final e in plDir.list()) {
      if (e is File && e.path.toLowerCase().endsWith('.m3u8')) {
        files.add(e.path);
      }
    }

    if (files.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('沒有可匯出的播放清單')));
      }
      return;
    }

    setState(() => _exporting = true);
    final exporter = UsbExporter(log: (msg) => debugPrint(msg));
    final result = await exporter.exportPlaylists(files);
    setState(() => _exporting = false);

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('匯出完成: ${result.copied}/${result.total} 首 → ${result.targetPath}'),
        duration: const Duration(seconds: 3),
      ));
    }
  }

  /// 開本機歌單（與側欄同一套，見 PlaylistParser.loadLocalItems）。
  /// 卡片 onTap 原本是空的死 UI，這裡接上。
  void _openPlaylist(String name) {
    final cfg = ConfigService.instance.config;
    final items =
        PlaylistParser.loadLocalItems(cfg.playlistsPath, name);
    String? url;
    try {
      url = cfg.urlNames.entries.firstWhere((e) => e.value == name).key;
    } catch (_) {}
    // 必須走 showDetail（shell 內的詳情層，header 會出現「返回」）。
    // 若用 Navigator.push 會蓋掉整個 shell（含側欄與 header）→ 進得去出不来。
    // 先 dismiss 舊詳情：同型別 widget 在同位置會被 Flutter 重用同一個 State，
    // _items 只在 initState 讀一次，不清掉會顯示上一張歌單的歌（切換歌單歌不變）。
    MainShell.dismissDetail();
    MainShell.showDetail(PlaylistDetailPage(
        title: name, spotifyUrl: url, items: items, coverUrl: url != null ? _covers[url] : null));
  }

  @override
  Widget build(BuildContext context) {
    final isMobile =
        !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    final playlists = _playlists.where((p) {
      if (_sourceFilter == 'spotify') return p.url.isNotEmpty;
      if (_sourceFilter == 'local') return p.url.isEmpty;
      return true;
    }).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // URL input
          Container(
            // 手機版：不畫桌面那個大空框，只留右側兩個圖示鈕。
            padding: isMobile ? EdgeInsets.zero : const EdgeInsets.all(16),
            decoration: isMobile
                ? null
                : BoxDecoration(
                    color: AppColors.card,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.border),
                  ),
            child: Row(
              mainAxisAlignment:
                  isMobile ? MainAxisAlignment.end : MainAxisAlignment.start,
              children: [
                if (!isMobile) Expanded(
                  child: TextField(
                    controller: _urlCtrl,
                    decoration: InputDecoration(
                      hintText: t('library.url_hint'),
                      prefixIcon: const Icon(Icons.link, size: 18),
                      border: const OutlineInputBorder(),
                    ),
                    style: const TextStyle(fontSize: 13),
                    onSubmitted: (_) => _addUrl(),
                  ),
                ),
                if (!isMobile) const SizedBox(width: 10),
                if (!isMobile) _GradientBtn(t('library.add_btn'), Icons.add, _addUrl),
                if (!isMobile) const SizedBox(width: 8),
                if (!isMobile) IconButton(
                  onPressed: () => MainShell.showDetail(const SpotifyLibraryPage()),
                  icon: const Icon(Icons.spa_rounded),
                  tooltip: 'Spotify 官方音樂庫（登入 PKCE）',
                  style: IconButton.styleFrom(backgroundColor: AppColors.surfaceLight),
                ),
                const SizedBox(width: 4),
                IconButton(
                  onPressed: () => _refresh(cleanOrphans: true),
                  icon: _loading
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.refresh_rounded),
                  tooltip: t('library.refresh'),
                  style: IconButton.styleFrom(backgroundColor: AppColors.surfaceLight),
                ),
                const SizedBox(width: 4),
                const SizedBox(width: 4),
                if (!isMobile) IconButton(
                  onPressed: _organizing ? null : _organize,
                  icon: _organizing
                      ? const SizedBox(
                          width: 18, height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.folder_special_outlined),
                  tooltip: '歌單外歌曲移到「${LibraryOrganizer.unsortedDirName}」資料夾',
                  style: IconButton.styleFrom(backgroundColor: AppColors.surfaceLight),
                ),
                // USB 匯出是桌面功能（插隨身碟），手機上不顯示；
                // 區網同步是手機功能（從電腦拉檔），桌面上不顯示。
                if (!isMobile)
                  IconButton(
                    onPressed: _export,
                    icon: const Icon(Icons.usb_rounded),
                    tooltip: '匯出到 USB',
                    style: IconButton.styleFrom(backgroundColor: AppColors.surfaceLight),
                  ),
                if (!isMobile) const SizedBox(width: 4),
                if (isMobile)
                  IconButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const SyncPage()),
                    ),
                    icon: const Icon(Icons.sync_rounded),
                    tooltip: '從電腦同步（區網，不耗流量）',
                    style: IconButton.styleFrom(backgroundColor: AppColors.surfaceLight),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          // 來源篩選：全部 / Spotify / 本機
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final f in const [('all', '全部'), ('spotify', 'Spotify'), ('local', '本機')])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(f.$2, style: const TextStyle(fontSize: 12)),
                    selected: _sourceFilter == f.$1,
                    onSelected: (_) => setState(() => _sourceFilter = f.$1),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 12),
          // Stats bar
          _buildStatsBar(playlists),
          const SizedBox(height: 14),
          // Grid
          Expanded(
            child: playlists.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.library_music_outlined, size: 64, color: AppColors.textMuted.withValues(alpha: 0.3)),
                        const SizedBox(height: 12),
                        Text(t('library.empty_title'), style: const TextStyle(color: AppColors.textMuted, fontSize: 15)),
                        const SizedBox(height: 4),
                        Text(t('library.empty_subtitle'), style: const TextStyle(color: AppColors.textMuted, fontSize: 12)),
                      ],
                    ),
                  )
                : RefreshIndicator(
                    onRefresh: () => _refresh(cleanOrphans: true),
                    child: GridView.builder(
                      padding: const EdgeInsets.only(bottom: 24),
                      gridDelegate: isMobile
                          ? const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 2,
                              crossAxisSpacing: 12,
                              mainAxisSpacing: 12,
                              childAspectRatio: 0.9,
                            )
                          : const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 240,
                              mainAxisExtent: 190,
                              crossAxisSpacing: 14,
                              mainAxisSpacing: 14,
                            ),
                      itemCount: playlists.length,
                      itemBuilder: (ctx, i) => _PlaylistCard(
                        playlist: playlists[i],
                        isMobile: isMobile,
                        coverUrl: _covers[playlists[i].url],
                        stats: _stats[playlists[i].name],
                        onTap: () => _openPlaylist(playlists[i].name),
                        onRemove: () {
                          ConfigService.instance.config.urlNames.remove(playlists[i].url);
                          ConfigService.instance.save();
                          setState(() {});
                        },
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatsBar(List<PlaylistConfig> playlists) {
    int totalTracks = 0, totalMatched = 0;
    for (final p in playlists) {
      final s = _stats[p.name];
      if (s != null) { totalTracks += s.total; totalMatched += s.matched; }
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Row(children: [
        _Chip(Icons.playlist_play, '${playlists.length}', t('library.stats_playlists')),
        const SizedBox(width: 20),
        _Chip(Icons.music_note, '$totalTracks', t('library.stats_songs')),
        const SizedBox(width: 20),
        _Chip(Icons.check_circle, '$totalMatched', t('library.stats_matched'), color: AppColors.accent),
        if (totalTracks > 0) ...[
          const SizedBox(width: 20),
          _Chip(Icons.trending_up, totalTracks > 0 ? '${(totalMatched / totalTracks * 100).toStringAsFixed(0)}%' : '0%', t('library.stats_completion')),
        ],
        ]),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  final IconData icon; final String value; final String label; final Color? color;
  const _Chip(this.icon, this.value, this.label, {this.color});
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
    Icon(icon, size: 14, color: color ?? AppColors.textMuted),
    const SizedBox(width: 6),
    Text(value, style: TextStyle(color: color ?? AppColors.text, fontWeight: FontWeight.bold, fontSize: 13)),
    const SizedBox(width: 4),
    Text(label, style: const TextStyle(color: AppColors.textMuted, fontSize: 11)),
  ]);
}

class _PlStats { final int total; final int matched; _PlStats(this.total, this.matched); }

class _PlaylistCard extends StatelessWidget {
  final PlaylistConfig playlist; final _PlStats? stats; final VoidCallback onRemove; final VoidCallback onTap; final String? coverUrl; final bool isMobile;
  const _PlaylistCard({required this.playlist, this.stats, this.coverUrl, required this.onRemove, required this.onTap, this.isMobile = false});

  @override
  Widget build(BuildContext context) {
    final total = stats?.total ?? 0;
    final matched = stats?.matched ?? 0;
    final pct = total > 0 ? matched / total : 0.0;
    final full = total > 0 && matched >= total;

    if (isMobile) {
      // 手機卡：大封面橫幅 + 標題 + 進度（桌面管理用的標籤/× 不出現）。
      return Container(
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: full
                  ? AppColors.accent.withValues(alpha: 0.3)
                  : AppColors.border),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ClipRRect(
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(14)),
                  child: SizedBox(
                    height: 104,
                    child: CachedCover(
                      url: coverUrl,
                      filePath:
                          SyncClient.localPlaylistCoverPath(playlist.name),
                      width: double.infinity,
                      height: 104,
                      radius: 0,
                      label: playlist.name,
                      icon: Icons.playlist_play_rounded,
                    ),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(playlist.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontWeight: FontWeight.w600, fontSize: 13)),
                        const SizedBox(height: 6),
                        if (total > 0) ...[
                          Row(children: [
                            Text('$matched/$total ${t('library.stats_songs')}',
                                style: const TextStyle(
                                    color: AppColors.textMuted, fontSize: 11)),
                            const Spacer(),
                            Text('${(pct * 100).toStringAsFixed(0)}%',
                                style: TextStyle(
                                    color: full
                                        ? AppColors.accent
                                        : AppColors.textMuted,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600)),
                          ]),
                          const SizedBox(height: 6),
                          TweenAnimationBuilder<double>(
                            tween: Tween(begin: 0, end: pct),
                            duration: const Duration(milliseconds: 800),
                            curve: Curves.easeOutCubic,
                            builder: (ctx, v, _) => ClipRRect(
                              borderRadius: BorderRadius.circular(3),
                              child: LinearProgressIndicator(
                                value: v,
                                backgroundColor: AppColors.surfaceLight,
                                valueColor: AlwaysStoppedAnimation(
                                    full
                                        ? AppColors.accent
                                        : AppColors.textMuted
                                            .withValues(alpha: 0.4)),
                                minHeight: 5,
                              ),
                            ),
                          ),
                        ] else
                          Row(children: [
                            Icon(Icons.cloud_download_outlined,
                                size: 12,
                                color: AppColors.textMuted
                                    .withValues(alpha: 0.5)),
                            const SizedBox(width: 4),
                            Text('尚未同步',
                                style: TextStyle(
                                    color: AppColors.textMuted
                                        .withValues(alpha: 0.5),
                                    fontSize: 11)),
                          ]),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: full ? AppColors.accent.withValues(alpha: 0.3) : AppColors.border),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 44, height: 44,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                            color: full
                                ? AppColors.accent.withValues(alpha: 0.5)
                                : AppColors.border),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: CachedCover(
                          url: coverUrl,
                          filePath: SyncClient.localPlaylistCoverPath(playlist.name),
                          width: 44,
                          height: 44,
                          radius: 10,
                          label: playlist.name,
                          icon: Icons.playlist_play_rounded,
                        ),
                      ),
                    ),
                     if (playlist.url.isEmpty) ...[
                       const SizedBox(width: 4),
                       Container(
                         padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                         decoration: BoxDecoration(color: AppColors.surfaceLight, borderRadius: BorderRadius.circular(6)),
                         child: const Text('本機', style: TextStyle(fontSize: 9, color: AppColors.textMuted)),
                       ),
                     ] else ...[
                       const SizedBox(width: 4),
                       Container(
                         padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                         decoration: BoxDecoration(color: AppColors.accent.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
                         child: const Text('Spotify', style: TextStyle(fontSize: 9, color: AppColors.accent)),
                       ),
                     ],
                    const Spacer(),
                    InkWell(
                      onTap: onRemove,
                      borderRadius: BorderRadius.circular(6),
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        child: const Icon(Icons.close, color: AppColors.textMuted, size: 14),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(playlist.name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, height: 1.3),
                    maxLines: 2, overflow: TextOverflow.ellipsis),
                const Spacer(),
                if (total > 0) ...[
                  Row(
                    children: [
                      Text('$matched/$total ${t('library.stats_songs')}', style: const TextStyle(color: AppColors.textMuted, fontSize: 11)),
                      const Spacer(),
                      Text('${(pct * 100).toStringAsFixed(0)}%',
                          style: TextStyle(color: full ? AppColors.accent : AppColors.textMuted, fontSize: 11, fontWeight: FontWeight.w600)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: pct),
                    duration: const Duration(milliseconds: 800),
                    curve: Curves.easeOutCubic,
                    builder: (ctx, v, _) => ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        value: v,
                        backgroundColor: AppColors.surfaceLight,
                        valueColor: AlwaysStoppedAnimation(full ? AppColors.accent : AppColors.textMuted.withValues(alpha: 0.4)),
                        minHeight: 5,
                      ),
                    ),
                  ),
                ] else ...[
                  const Spacer(),
                  Row(
                    children: [
                      Icon(Icons.cloud_download_outlined, size: 12, color: AppColors.textMuted.withValues(alpha: 0.5)),
                      const SizedBox(width: 4),
                      Text('尚未同步', style: TextStyle(color: AppColors.textMuted.withValues(alpha: 0.5), fontSize: 11)),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GradientBtn extends StatelessWidget {
  final String label; final IconData icon; final VoidCallback onPressed;
  const _GradientBtn(this.label, this.icon, this.onPressed);

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(colors: [AppColors.accent, Color(0xFF169C46)]),
        borderRadius: BorderRadius.circular(8),
      ),
      child: ElevatedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 16),
        label: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.transparent,
          shadowColor: Colors.transparent,
          foregroundColor: Colors.black,
        ),
      ),
    );
  }
}
