import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import '../../app.dart';
import '../../services/config_service.dart';
import '../../services/i18n.dart';
import '../../services/playlist_parser.dart';
import '../../services/playlist_share.dart';
import '../../services/smart_playlists.dart';
import '../../models/playlist.dart';
import '../../features/playlist_detail/playlist_detail_screen.dart';
import '../spotify_library/spotify_library_screen.dart';
import '../../features/sync/sync_screen.dart';
import '../../services/library_organizer.dart';
import '../../widgets/dark_theme.dart';
import 'library_viewmodel.dart';
import '../../services/sync_client.dart';

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});
  @override
  State<LibraryPage> createState() => LibraryPageState();
}

class LibraryPageState extends State<LibraryPage> {
  final _urlCtrl = TextEditingController();
  late final LibraryViewModel _vm;

  @override
  void dispose() {
    I18N.instance.removeListener(_onI18n);
    _vm.removeListener(_onVm);
    _vm.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  void _onI18n() { if (mounted) setState(() {}); }

  @override
  void initState() {
    super.initState();
    I18N.instance.addListener(_onI18n);
    _vm = LibraryViewModel();
    _vm.addListener(_onVm);
  }

  void _onVm() {
    if (mounted) setState(() {});
  }

  void _addUrl() {
    if (_vm.addUrl(_urlCtrl.text)) _urlCtrl.clear();
  }

  Future<void> _organize() async {
    final msg = await _vm.organize();
    if (msg != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg), duration: const Duration(seconds: 3)));
    }
  }

  Future<void> _export() async {
    final msg = await _vm.exportPlaylists();
    if (msg != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg), duration: const Duration(seconds: 3)));
    }
  }

  bool _importing = false;

  /// 批次匯出全部歌單到 data/exports/歌單/批次-<時間戳>/。
  Future<void> _exportAll() async {
    try {
      final (count, dir) = await PlaylistShare.exportAll();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('已匯出 $count 個歌單到：$dir'),
          duration: const Duration(seconds: 5)));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('批次匯出失敗：$e'),
            duration: const Duration(seconds: 4)));
      }
    }
  }

  /// 匯入歌單：挑 m3u8/m3u/jspf/json → 複製/轉換進歌單目錄 → 重新整理。
  Future<void> _importPlaylist() async {
    if (_importing) return;
    setState(() => _importing = true);
    try {
      final r = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['m3u8', 'm3u', 'jspf', 'json'],
        withData: false,
      );
      final path = r?.files.single.path;
      if (path == null || !mounted) return;
      final lower = path.toLowerCase();
      final (count, name) = lower.endsWith('.jspf') || lower.endsWith('.json')
          ? await PlaylistShare.importJspf(path)
          : await PlaylistShare.importM3u8(path);
      await _vm.refresh(cleanOrphans: false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('已匯入歌單「$name」：$count 首'),
          duration: const Duration(seconds: 4)));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('匯入失敗：$e'), duration: const Duration(seconds: 4)));
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  /// R7 智慧歌單：規則管理 dialog（現有規則列表＋新增表單）。
  /// 照既有 360px dialog 模式（audio_extractor 同款 StatefulBuilder）。
  /// 建立成功後 pop 並由呼叫端 SnackBar 回報生成首數；
  /// 重新產生／刪除留在 dialog 內以 notice 行回饋。
  Future<void> _smartPlaylistsDialog() async {
    final svc = SmartPlaylists.instance;
    final specs =
        List<SmartPlaylistSpec>.of(await svc.load(reload: true));
    if (!mounted) return;
    final nameCtrl = TextEditingController();
    final artistCtrl = TextEditingController();
    final limitCtrl = TextEditingController(text: '$kSmartDefaultLimit');
    var source = kSmartSourceFrequent;
    var busy = false;
    var notice = '';
    final msg = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('智慧歌單'),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('規則會在建立時與每次啟動 App 時自動生成／更新歌單檔（智慧-開頭的 m3u8）。',
                      style: Theme.of(ctx)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: AppColors.textMuted)),
                  if (notice.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(notice,
                        style:
                            TextStyle(fontSize: 12, color: AppColors.accent)),
                  ],
                  const SizedBox(height: 12),
                  if (specs.isEmpty)
                    Text('尚無規則。用下面的表單建立第一個智慧歌單。',
                        style: Theme.of(ctx).textTheme.bodySmall)
                  else ...[
                    for (final spec in specs)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: AppColors.surfaceLight,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('智慧-${spec.name}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 13)),
                                  const SizedBox(height: 2),
                                  Text(spec.summary,
                                      style: TextStyle(
                                          fontSize: 11,
                                          color: AppColors.textMuted)),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: '重新產生',
                              onPressed: busy
                                  ? null
                                  : () async {
                                      busy = true;
                                      setDlg(() {});
                                      try {
                                        final n = await svc.generate(spec);
                                        notice = '「智慧-${spec.name}」已重新生成 $n 首';
                                      } catch (e) {
                                        notice = '重新生成失敗：$e';
                                      }
                                      busy = false;
                                      if (ctx.mounted) setDlg(() {});
                                    },
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                            ),
                            IconButton(
                              tooltip: '刪除規則（同時刪除生成的歌單檔）',
                              onPressed: busy
                                  ? null
                                  : () async {
                                      busy = true;
                                      setDlg(() {});
                                      try {
                                        await svc.remove(spec.name);
                                        specs.removeWhere(
                                            (s) => s.name == spec.name);
                                        notice = '已刪除「智慧-${spec.name}」（規則＋歌單檔）';
                                      } catch (e) {
                                        notice = '刪除失敗：$e';
                                      }
                                      busy = false;
                                      if (ctx.mounted) setDlg(() {});
                                    },
                              icon: const Icon(Icons.delete_outline_rounded,
                                  size: 18),
                            ),
                          ]),
                        ),
                      ),
                  ],
                  const Divider(height: 24),
                  Text('新增規則', style: Theme.of(ctx).textTheme.labelMedium),
                  const SizedBox(height: 6),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: '名稱',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: source,
                    items: [
                      for (final s in kSmartSources)
                        DropdownMenuItem(value: s, child: Text(s)),
                    ],
                    onChanged: (v) {
                      if (v != null) setDlg(() => source = v);
                    },
                    decoration: const InputDecoration(
                      labelText: '來源',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: artistCtrl,
                    decoration: const InputDecoration(
                      labelText: '歌手包含文字（留空＝全部）',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: limitCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: '上限（首數）',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy
                  ? null
                  : () async {
                      final name = nameCtrl.text.trim();
                      if (name.isEmpty) {
                        setDlg(() => notice = '請先輸入名稱');
                        return;
                      }
                      final limitText = limitCtrl.text.trim();
                      final limit = int.tryParse(limitText);
                      if (limit == null && limitText.isNotEmpty) {
                        setDlg(() => notice = '上限需為數字');
                        return;
                      }
                      busy = true;
                      setDlg(() {});
                      try {
                        final spec = SmartPlaylistSpec.create(
                          name: name,
                          source: source,
                          artistFilter: artistCtrl.text,
                          limit: limit,
                        );
                        final n = await svc.upsert(spec);
                        if (ctx.mounted) {
                          Navigator.pop(ctx, '智慧歌單「智慧-$name」已生成 $n 首');
                        }
                      } catch (e) {
                        busy = false;
                        if (ctx.mounted) setDlg(() => notice = '生成失敗：$e');
                      }
                    },
              child: const Text('建立'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('關閉'),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    artistCtrl.dispose();
    limitCtrl.dispose();
    if (!mounted) return;
    if (msg != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(msg), duration: const Duration(seconds: 4)));
    }
    // 清單可能有新檔／刪檔 → 重掃（不觸發孤兒清理）。
    unawaited(_vm.refresh(cleanOrphans: false));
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
    // 若用 Navigator.push 會蓋掉整個 shell（含側欄與 header）→ 進得去出不來。
    // 先 dismiss 舊詳情：同型別 widget 在同位置會被 Flutter 重用同一個 State，
    // _items 只在 initState 讀一次，不清掉會顯示上一張歌單的歌（切換歌單歌不變）。
    MainShell.dismissDetail();
    MainShell.showDetail(PlaylistDetailPage(
        title: name, spotifyUrl: url, items: items, coverUrl: url != null ? _vm.coverOf(url) : null));
  }

  @override
  Widget build(BuildContext context) {
    final isMobile =
        !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    final playlists = _vm.playlists.where((p) {
      if (_vm.sourceFilter == 'spotify') return p.url.isNotEmpty;
      if (_vm.sourceFilter == 'local') return p.url.isEmpty;
      // R2：只顯示離線可播（m3u8 全部條目都在本機；refresh 算好的表）。
      if (_vm.sourceFilter == 'offline') return _vm.offlineReady[p.name] == true;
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
                // 匯入歌單（m3u8/m3u/jspf/json；Spotube 同款匯入概念）。
                IconButton(
                  onPressed: _importing ? null : _importPlaylist,
                  icon: _importing
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.file_open_rounded),
                  tooltip: '匯入歌單（.m3u8／.jspf）',
                  style: IconButton.styleFrom(backgroundColor: AppColors.surfaceLight),
                ),
                const SizedBox(width: 4),
                // R7 智慧歌單：規則式動態 m3u8（常播/最愛/隨機）。
                IconButton(
                  onPressed: _smartPlaylistsDialog,
                  icon: const Icon(Icons.auto_awesome),
                  tooltip: '智慧歌單（規則自動生成）',
                  style: IconButton.styleFrom(backgroundColor: AppColors.surfaceLight),
                ),
                // 批次匯出全部歌單（桌面；Spotube #3288）。
                if (!isMobile) ...[
                  const SizedBox(width: 4),
                  IconButton(
                    onPressed: _exportAll,
                    icon: const Icon(Icons.inventory_2_outlined),
                    tooltip: '匯出全部歌單（批次 m3u8）',
                    style: IconButton.styleFrom(backgroundColor: AppColors.surfaceLight),
                  ),
                ],
                const SizedBox(width: 4),
                IconButton(
                  onPressed: () => _vm.refresh(cleanOrphans: true),
                  icon: _vm.loading
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.refresh_rounded),
                  tooltip: t('library.refresh'),
                  style: IconButton.styleFrom(backgroundColor: AppColors.surfaceLight),
                ),
                const SizedBox(width: 4),
                const SizedBox(width: 4),
                if (!isMobile) IconButton(
                  onPressed: _vm.organizing ? null : _organize,
                  icon: _vm.organizing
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
          // 來源篩選：全部 / Spotify / 本機 / 離線可播（R2；水平捲動照既有模式）
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final f in const [
                ('all', '全部'),
                ('spotify', 'Spotify'),
                ('local', '本機'),
                ('offline', '離線可播'),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(f.$2, style: const TextStyle(fontSize: 12)),
                    selected: _vm.sourceFilter == f.$1,
                    onSelected: (_) => _vm.setSourceFilter(f.$1),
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
                        Text(t('library.empty_title'), style: TextStyle(color: AppColors.textMuted, fontSize: 15)),
                        const SizedBox(height: 4),
                        Text(t('library.empty_subtitle'), style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
                      ],
                    ),
                  )
                : RefreshIndicator(
                    onRefresh: () => _vm.refresh(cleanOrphans: true),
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
                        coverUrl: _vm.coverOf(playlists[i].url),
                        stats: _vm.stats[playlists[i].name],
                        onTap: () => _openPlaylist(playlists[i].name),
                        onRemove: () => _vm.removePlaylist(playlists[i].url),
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
      final s = _vm.stats[p.name];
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
    Text(label, style: TextStyle(color: AppColors.textMuted, fontSize: 11)),
  ]);
}

class _PlaylistCard extends StatelessWidget {
  final PlaylistConfig playlist; final PlStats? stats; final VoidCallback onRemove; final VoidCallback onTap; final String? coverUrl; final bool isMobile;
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
                                style: TextStyle(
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
                         child: Text('本機', style: TextStyle(fontSize: 9, color: AppColors.textMuted)),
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
                        child: Icon(Icons.close, color: AppColors.textMuted, size: 14),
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
                      Text('$matched/$total ${t('library.stats_songs')}', style: TextStyle(color: AppColors.textMuted, fontSize: 11)),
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
        gradient: const LinearGradient(colors: [AppColors.accent, AppColors.accentPress]),
        borderRadius: BorderRadius.circular(8),
      ),
      child: ElevatedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 16),
        label: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.transparent,
          shadowColor: Colors.transparent,
          foregroundColor: AppColors.accentInk,
        ),
      ),
    );
  }
}
