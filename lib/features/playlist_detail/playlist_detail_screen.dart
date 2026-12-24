import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import '../../models/playlist_item.dart';
import '../../services/player_controller.dart';
import '../../services/track_download_service.dart';
import '../downloads/track_downloads_screen.dart';
import '../../widgets/dark_theme.dart';
import '../../services/sync_client.dart';
import 'playlist_detail_viewmodel.dart';

/// Unified detail page for music playlists AND podcast shows.
/// Supports per-track download with checkmarks for already-downloaded items.
class PlaylistDetailPage extends StatefulWidget {
  final String title;
  final String? subtitle;
  final String? coverUrl;
  final List<PlaylistItem> items;
  final bool isPodcast;
  final String? spotifyUrl;
  /// Podcast 節目的 RSS feed — 提供時 header 顯示「訂閱」鈕（未訂閱可就地訂閱）。
  final String? subscribeUrl;

  const PlaylistDetailPage({
    super.key,
    required this.title,
    this.subtitle,
    this.coverUrl,
    required this.items,
    this.isPodcast = false,
    this.spotifyUrl,
    this.subscribeUrl,
  });

  @override
  State<PlaylistDetailPage> createState() => _PlaylistDetailPageState();
}

class _PlaylistDetailPageState extends State<PlaylistDetailPage> {
  late final PlaylistDetailViewModel _vm;

  @override
  void initState() {
    super.initState();
    _vm = PlaylistDetailViewModel(
      title: widget.title,
      items: widget.items,
      coverUrl: widget.coverUrl,
      spotifyUrl: widget.spotifyUrl,
      subscribeUrl: widget.subscribeUrl,
    );
    _vm.addListener(_onVm);
    _vm.onMessage = (msg, secs) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(msg),
          duration: Duration(seconds: secs > 0 ? secs : 4)));
    };
  }

  @override
  void dispose() {
    _vm.removeListener(_onVm);
    _vm.dispose();
    super.dispose();
  }

  void _onVm() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(PlaylistDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title == widget.title &&
        identical(oldWidget.items, widget.items)) {
      return;
    }
    _vm.updateParams(
      title: widget.title,
      items: widget.items,
      coverUrl: widget.coverUrl,
      spotifyUrl: widget.spotifyUrl,
      subscribeUrl: widget.subscribeUrl,
    );
  }

  /// 手機是 PC 的離線分身：不下載（歌從電腦同步，串流走轉播/直連）。
  bool get _isMobile => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  void _subscribe() {
    final msg = _vm.subscribe();
    if (msg != null && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  /// 匯出歌單：手機走分享面板（分享檔案本身），桌面寫進匯出資料夾顯示路徑。
  Future<void> _exportPlaylist(String format) async {
    try {
      final (path, _) = await _vm.exportPlaylist(format);
      if (!mounted) return;
      if (_isMobile) {
        await Share.shareXFiles(
            [XFile(path, mimeType: format == 'csv'
                ? 'text/csv'
                : format == 'jspf' ? 'application/json' : 'audio/x-mpegurl')],
            subject: widget.title);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('已匯出：$path'), duration: const Duration(seconds: 5)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('匯出失敗：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final localCount = _vm.localTracks.length + _vm.downloaded.length;
    final totalCount = _vm.items.length;

    return Scaffold(
      backgroundColor: AppColors.bg,
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(child: _buildHeader(context, localCount, totalCount)),
          SliverToBoxAdapter(child: _buildColumnHeader()),
          SliverList(
            delegate: SliverChildBuilderDelegate(
              (ctx, i) => _buildTrackRow(ctx, i),
              childCount: _vm.items.length,
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 80)),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context, int localCount, int totalCount) {
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CachedCover(
            url: _vm.pageCover,
            filePath: SyncClient.localPlaylistCoverPath(widget.title),
            width: 140,
            height: 140,
            radius: 12,
            label: widget.title,
            subtitle: widget.subtitle,
            icon: widget.isPodcast ? Icons.podcasts_rounded : Icons.music_note_rounded,
          ),
          const SizedBox(width: 20),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.isPodcast ? 'Podcast 節目' : '歌單',
                  style: TextStyle(fontSize: 11, color: AppColors.textMuted.withValues(alpha: 0.7)),
                ),
                const SizedBox(height: 4),
                Text(widget.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                if (widget.subtitle != null && widget.subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(widget.subtitle!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: AppColors.textMuted.withValues(alpha: 0.8))),
                ],
                const SizedBox(height: 8),
                Text('$totalCount 首', style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
                const SizedBox(height: 12),
                Row(children: [
                  ElevatedButton.icon(
                    onPressed: () => _playAll(context, 0),
                    icon: const Icon(Icons.play_arrow_rounded, size: 18),
                    label: const Text('播放全部'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.accent,
                      foregroundColor: AppColors.accentInk,
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: () => _playAll(context, -1),
                    icon: const Icon(Icons.shuffle_rounded, size: 16),
                    label: const Text('隨機'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.text,
                      side: BorderSide(color: AppColors.border),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    ),
                  ),
                  // Podcast 節目：可就地訂閱（不用回 Download 頁）。
                  if (widget.isPodcast && (widget.subscribeUrl?.isNotEmpty ?? false)) ...[
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _vm.alreadySubscribed ? null : _subscribe,
                      icon: Icon(_vm.alreadySubscribed ? Icons.check_rounded : Icons.add_rounded, size: 16),
                      label: Text(_vm.alreadySubscribed ? '已訂閱' : '訂閱'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _vm.alreadySubscribed ? AppColors.textMuted : AppColors.accent,
                        side: BorderSide(color: AppColors.border),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      ),
                    ),
                  ],
                  const SizedBox(width: 8),
                  // 手機無下載：歌從電腦同步來。這顆（含整單）只在桌面顯示。
                  // 下載整份：桌面走 yt-dlp 管線；手機走純 Dart 下載服務
                  // （TrackDownloadService，已在庫的歌自動跳過）。
                  if (!_isMobile)
                    OutlinedButton.icon(
                      onPressed: _vm.downloadAll,
                      icon: Icon(_vm.downloadingAll ? Icons.stop_rounded : Icons.download_rounded, size: 16),
                      label: Text(_vm.downloadingAll ? '取消下載' : (localCount > 0 ? '下載 ($localCount/$totalCount)' : '下載全部')),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.text,
                        side: BorderSide(color: AppColors.border),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      ),
                    )
                  else
                    OutlinedButton.icon(
                      onPressed: _downloadAllMobile,
                      icon: const Icon(Icons.download_rounded, size: 16),
                      label: Text(localCount > 0 ? '下載離線 ($localCount/$totalCount)' : '下載離線'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.text,
                        side: BorderSide(color: AppColors.border),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      ),
                    ),
                  // 匯出歌單（Spotube 同款 M3U8/CSV；Podcast 不提供）。
                  if (!widget.isPodcast && widget.title.isNotEmpty)
                    PopupMenuButton<String>(
                      tooltip: '匯出歌單',
                      onSelected: (f) => _exportPlaylist(f),
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'm3u8', child: Text('匯出 M3U8')),
                        PopupMenuItem(value: 'csv', child: Text('匯出 CSV')),
                        PopupMenuItem(value: 'jspf', child: Text('匯出 JSPF（JSON）')),
                      ],
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          border: Border.all(color: AppColors.border),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: const Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.ios_share_rounded, size: 16),
                          SizedBox(width: 6),
                          Text('匯出', style: TextStyle(fontSize: 13)),
                        ]),
                      ),
                    ),
                ]),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildColumnHeader() {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 24, vertical: 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.border, width: 0.5)),
      ),
      child: Row(children: [
        SizedBox(width: 32, child: Text('#', style: TextStyle(fontSize: 11, color: AppColors.textMuted))),
        const SizedBox(width: 48),
        Expanded(flex: 5, child: Text('標題', style: TextStyle(fontSize: 11, color: AppColors.textMuted))),
        if (!widget.isPodcast)
          Expanded(flex: 3, child: Text('專輯', style: TextStyle(fontSize: 11, color: AppColors.textMuted))),
        SizedBox(width: 50, child: Text('時長', textAlign: TextAlign.right,
            style: TextStyle(fontSize: 11, color: AppColors.textMuted))),
        const SizedBox(width: 32),
        const SizedBox(width: 32),
      ]),
    );
  }

  Widget _buildTrackRow(BuildContext context, int index) {
    final item = _vm.items[index];
    final isLocal = _vm.isLocal(index);
    final isDownloading = _vm.isDownloading(index);
    // Cover thumbnail：音樂列沒配對到就放佔位圖，不可拿歌單封面充數
    //（之前全列共用第一首的圖，看起來像一堆錯誤縮圖）。
    // Podcast 單集沒圖才退回節目封面。
    final rowCover =
        item.coverUrl ?? (widget.isPodcast ? _vm.pageCover : null);

    return InkWell(
      onTap: isDownloading ? null : () => _playTrack(context, index),
      onLongPress: widget.isPodcast ? null : () => _rowMenu(context, index),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
        child: Row(children: [
          // Number / play icon
          SizedBox(
            width: 32,
            child: isDownloading
                ? const Icon(Icons.downloading_rounded, size: 16, color: AppColors.accent)
                : Text('${index + 1}',
                    style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
          ),
          // Cover thumbnail (rowCover computed above).
          CachedCover(
            url: rowCover,
            // 本機曲用掃描到的 stem；串流曲（無本機檔）用「曲名 - 歌手」組 stem
            // 找同步封面（同步歌單回填已涵蓋歌單上全部曲目）。
            filePath: SyncClient.localTrackCoverPath(_vm.localStems[index] ??
                '${item.name} - ${item.artist}'),
            width: 40,
            height: 40,
            radius: 4,
            label: item.name,
            subtitle: item.artist,
          ),
          const SizedBox(width: 12),
          // Title + Artist
          Expanded(
            flex: 5,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500,
                        color: isLocal ? AppColors.accent : AppColors.text)),
                if (item.artist.isNotEmpty)
                  Text(item.artist, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
              ],
            ),
          ),
          // Album (music only)
          if (!widget.isPodcast)
            const Expanded(flex: 3, child: SizedBox()),
          // Duration
          SizedBox(
            width: 50,
            child: Text(item.durationText, textAlign: TextAlign.right,
                style: TextStyle(fontSize: 11, color: AppColors.textMuted, fontFamily: 'Consolas')),
          ),
          // Favorite star
          SizedBox(
            width: 32,
            child: IconButton(
              icon: Icon(
                _vm.isFav(item) ? Icons.star_rounded : Icons.star_border_rounded,
                size: 18,
                color: _vm.isFav(item) ? AppColors.accent : AppColors.textMuted,
              ),
              onPressed: () => _vm.toggleFav(item),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32),
            ),
          ),
          // Download / play button：
          // 手機顯示本機狀態（勾勾）但無下載鈕；podcast 列是播放鈕（點列也能播）。
          if (!widget.isPodcast)
            SizedBox(
              width: 32,
              child: isLocal
                  ? const Icon(Icons.check_circle_rounded, size: 18, color: AppColors.accent)
                  : isDownloading
                      ? const SizedBox(width: 18, height: 18)
                      : _isMobile
                          ? IconButton(
                              icon: const Icon(Icons.play_arrow_rounded, size: 18, color: AppColors.accent),
                              onPressed: () => _playTrack(context, index),
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(minWidth: 32),
                            )
                          : IconButton(
                              icon: Icon(Icons.download_rounded, size: 18, color: AppColors.textMuted),
                              onPressed: () => _vm.downloadTrack(index),
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(minWidth: 32),
                            ),
            )
          else if (_isMobile)
            // 手機 Podcast 列：可逐集下載（PodcastService 純 Dart HTTP，手機可用）。
            SizedBox(
              width: 32,
              child: _vm.isLocal(index)
                  ? Icon(Icons.check_circle_rounded,
                      size: 18, color: AppColors.accent)
                  : _vm.isDownloading(index)
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : IconButton(
                          icon: Icon(Icons.download_rounded,
                              size: 18, color: AppColors.textMuted),
                          onPressed: () => _vm.downloadTrack(index),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(minWidth: 32),
                        ),
            )
          else
            IconButton(
              icon: Icon(Icons.play_arrow_rounded, size: 18, color: AppColors.textMuted),
              onPressed: () => _playTrack(context, index),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32),
            ),
        ]),
      ),
    );
  }

  /// 手機下載整份歌單（離線）：歌曲排入純 Dart 下載服務（已在庫自動跳過）；
  /// Podcast 集數走 VM 的 downloadTrack（PodcastService 純 Dart HTTP，手機可用）。
  void _downloadAllMobile() {
    final dl = TrackDownloadService.instance;
    var n = 0;
    for (var i = 0; i < _vm.items.length; i++) {
      final it = _vm.items[i];
      if (widget.isPodcast) {
        _vm.downloadTrack(i);
      } else {
        dl.enqueue(it.name, it.artist);
      }
      n++;
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('排入下載：$n 首（已在庫的自動跳過）'),
        duration: const Duration(seconds: 3),
        action: SnackBarAction(
            label: '查看',
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => const TrackDownloadsScreen())))));
  }

  /// 列長按選單（Spotube 同款佇列操作）：播放下一首／加到佇列尾。
  void _rowMenu(BuildContext context, int index) {
    final item = _vm.items[index];
    final target = _vm.localStems[index] ??
        (item.artist.isEmpty ? item.name : '${item.artist} - ${item.name}');
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.all(14),
            child: Text(item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          ),
          ListTile(
            leading: const Icon(Icons.queue_play_next_rounded, size: 20),
            title: const Text('播放下一首', style: TextStyle(fontSize: 13)),
            onTap: () {
              Navigator.pop(ctx);
              PlayerController.instance
                  .playNext(target, title: item.name, item: item);
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                  content: Text('下一首：${item.name}'),
                  duration: const Duration(seconds: 2)));
            },
          ),
          ListTile(
            leading: const Icon(Icons.playlist_add_rounded, size: 20),
            title: const Text('加到佇列尾', style: TextStyle(fontSize: 13)),
            onTap: () {
              Navigator.pop(ctx);
              PlayerController.instance
                  .addToQueue(target, title: item.name, item: item);
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                  content: Text('已加到佇列：${item.name}'),
                  duration: const Duration(seconds: 2)));
            },
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  void _playAll(BuildContext context, int startIndex) {
    final ctrl = PlayerController.instance;
    final queries = _vm.items.map((i) => i.audioQuery).toList();
    final titles = _vm.items.map((i) => i.name).toList();
    ctrl.setQueue(queries, titles: titles, startIndex: startIndex < 0 ? 0 : startIndex, items: _vm.items);
    final first = _vm.items[startIndex < 0 ? 0 : startIndex];
    ctrl.playItem(first);
  }

  void _playTrack(BuildContext context, int index) {
    final ctrl = PlayerController.instance;
    final queries = _vm.items.map((i) => i.audioQuery).toList();
    final titles = _vm.items.map((i) => i.name).toList();
    ctrl.setQueue(queries, titles: titles, startIndex: index, items: _vm.items);
    ctrl.playItem(_vm.items[index]);
  }
}
