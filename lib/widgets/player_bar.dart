import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../app.dart';
import '../pages/lyrics_page.dart';
import '../services/config_service.dart';
import '../services/player_controller.dart';
import '../services/favorites_service.dart';
import '../services/sync_client.dart';
import 'dark_theme.dart';
import 'queue_panel.dart';

/// Spotube-style persistent bottom player bar: cover + title/artist +
/// seek bar + controls (shuffle/prev/play/next/repeat) + volume + queue.
Widget _coverWidget(PlayerController ctrl, double size, double radius) {
    // iconSize 是舊參數：播放列預設 24 實際要填滿 48 容器；
    // 詳情面板傳入的是大圖邊長，直接當寬高。
    // 不顯示代替圖：沒封面／解碼失敗就空白（真圖到位才出現）。
    Widget placeholder() => ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: SizedBox(width: size, height: size),
        );
    final cp = ctrl.coverPath;
    if (cp == null) return placeholder();
    final bytes = ctrl.getArtworkBytes();
    if (bytes != null) {
      return Image.memory(bytes, width: size, height: size, fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => placeholder());
    }
    if (cp.startsWith('http')) {
      return CachedCover(
        url: cp,
        width: size,
        height: size,
        radius: radius,
        label: ctrl.title,
        subtitle: ctrl.artist,
      );
    }
    // 同步來的單曲封面（手機）：嵌入圖/網址都沒有時，讀同步快取的圖檔。
    final playingPath = ctrl.currentPlayingPath;
    if (playingPath != null) {
      final stem = playingPath
          .split(RegExp(r'[\\/]'))
          .last
          .replaceAll(RegExp(r'\.\w+$'), '');
      final syncedCover = SyncClient.localTrackCoverPath(stem);
      if (syncedCover != null && File(syncedCover).existsSync()) {
        return Image.file(
            File(syncedCover),
            width: size,
            height: size,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => placeholder());
      }
    }
    if (File(cp).existsSync()) {
      return Image.file(File(cp), width: size, height: size, fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => placeholder());
    }
    return placeholder();
  }


class PlayerBar extends StatefulWidget {
  const PlayerBar({super.key});
  @override
  State<PlayerBar> createState() => _PlayerBarState();
}

class _PlayerBarState extends State<PlayerBar> {
  final _ctrl = PlayerController.instance;
  bool _seeking = false;
  double _seekValue = 0;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_onState);
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onState);
    super.dispose();
  }

  void _onState() => setState(() {});

  Widget _buildCover({double iconSize = 24, double radius = 6}) {
    final size = iconSize < 48 ? 48.0 : iconSize;
    return _coverWidget(_ctrl, size, radius);
  }

  /// 點縮圖 → Spotify 式詳細面板：大封面 + 曲目資訊 + 品質。
  /// 面板是 Stateful：訂閱 PlayerController，位元率/取樣率等 mpv 稍後
  /// 才回報的值會即時補上（開在 00:00 時不會永遠空著）。
  void _showTrackDetail() {
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      // 手機：全螢幕現在播放頁（大封面置中，比照 Spotube 手機版）。
      Navigator.of(context).push(
        MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => const _NowPlayingPage()),
      );
      return;
    }
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => _TrackDetailSheet(coverBuilder: (s) => _buildCover(iconSize: s)),
    );
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final hasTrack = _ctrl.hasTrack;
    // 直接點歌（首頁卡片）不設 queue：title 已載入就該能控制播放，
    // 否則暫停/seek/循環全部停用 =「播放控制失效」。
    final canPlay = hasTrack || _ctrl.title.isNotEmpty;
    final statusText = _ctrl.statusText;
    final dur = _ctrl.duration;
    final pos = _seeking ? Duration(seconds: _seekValue.toInt()) : _ctrl.position;
    final maxDur = dur.inMilliseconds > 0 ? dur.inMilliseconds.toDouble() : 1.0;

    return Container(
      height: 72,
      decoration: const BoxDecoration(
        color: AppColors.card,
        border: Border(top: BorderSide(color: AppColors.border, width: 0.5)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(children: [
        // --- Cover + Title/Artist ---
        // 顯示也用 canPlay：直接播放（首頁卡/show▶）沒設 queue，舊的 hasTrack
        // 分支會掉進「無封面槽＋灰字」的 else（診斷已證 art URL 有送到）。
        if (canPlay) ...[
          // Spotify 式：點封面或歌名 → 播放頁（手機全螢幕/桌面詳情面板）。
          GestureDetector(
            onTap: _showTrackDetail,
            behavior: HitTestBehavior.opaque,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Container(
                    width: 48, height: 48,
                    color: AppColors.surfaceLight,
                    child: _buildCover(),
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  width: 140,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_ctrl.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                      Text(_ctrl.artist, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 10, color: AppColors.textMuted)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
        ] else ...[
          const SizedBox(width: 58, height: 48),
          const SizedBox(width: 10),
          SizedBox(
            width: 140,
            child: Text(
              statusText.isNotEmpty ? statusText : (_ctrl.title.isNotEmpty ? _ctrl.title : '未播放'),
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: statusText.isNotEmpty ? Colors.orange : (canPlay ? AppColors.text : AppColors.textMuted.withValues(alpha: 0.5)),
              ),
            ),
          ),
          const SizedBox(width: 16),
        ],

        // --- Previous ---
        IconButton(
          icon: const Icon(Icons.skip_previous_rounded, size: 22),
          onPressed: canPlay ? _ctrl.previous : null,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 28),
        ),

        // --- Play/Pause ---
        Container(
          width: 40, height: 40,
          decoration: BoxDecoration(
            color: canPlay ? Colors.white : AppColors.surfaceLight,
            shape: BoxShape.circle,
          ),
          child: IconButton(
            icon: Icon(_ctrl.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                size: 24, color: Colors.black),
            onPressed: canPlay ? _ctrl.togglePlay : null,
            padding: EdgeInsets.zero,
          ),
        ),

        // --- Next ---
        IconButton(
          icon: const Icon(Icons.skip_next_rounded, size: 22),
          onPressed: canPlay ? _ctrl.next : null,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 28),
        ),

        // --- Shuffle + Loop ---
        IconButton(
          icon: Icon(Icons.shuffle_rounded, size: 16,
              color: _ctrl.shuffle ? AppColors.accent : AppColors.textMuted),
          onPressed: canPlay ? _ctrl.toggleShuffle : null,
          tooltip: _ctrl.shuffle ? '隨機播放 (開)' : '隨機播放 (關)',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 24),
        ),
        IconButton(
          icon: Icon(_ctrl.loop ? Icons.repeat_rounded : Icons.repeat_one_rounded, size: 16,
              color: _ctrl.loop ? AppColors.accent : AppColors.textMuted),
          onPressed: canPlay ? _ctrl.toggleLoop : null,
          tooltip: _ctrl.loop ? '循環播放' : '單曲循環',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 24),
        ),
        IconButton(
          icon: Icon(Icons.radio_rounded, size: 16,
              color: _ctrl.autoplay ? AppColors.accent : AppColors.textMuted),
          onPressed: _ctrl.toggleAutoplay,
          tooltip: _ctrl.autoplay ? '自動接歌 (開)：播完播相似歌曲' : '自動接歌 (關)',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 24),
        ),

        // --- Seek bar ---
        Expanded(
          child: Row(children: [
            Text(_fmt(pos), style: const TextStyle(fontSize: 10, fontFamily: 'Consolas', color: AppColors.textMuted)),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
                  overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
                  activeTrackColor: AppColors.accent, inactiveTrackColor: AppColors.surfaceLight,
                  thumbColor: Colors.white,
                ),
                child: Slider(
                  value: _seeking ? _seekValue : pos.inMilliseconds.toDouble().clamp(0, maxDur),
                  max: maxDur,
                  onChanged: canPlay ? (v) => setState(() { _seeking = true; _seekValue = v; }) : null,
                  onChangeEnd: (v) {
                    _seeking = false;
                    _ctrl.seek(Duration(milliseconds: v.toInt()));
                  },
                ),
              ),
            ),
            Text(_fmt(dur), style: const TextStyle(fontSize: 10, fontFamily: 'Consolas', color: AppColors.textMuted)),
          ]),
        ),

        // --- Volume ---
        const SizedBox(width: 4),
        const Icon(Icons.volume_up_rounded, size: 16, color: AppColors.textMuted),
        SizedBox(
          width: 110,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              // 2px 軌+4px 拇指太難抓：加粗加寬到 4/6，overlay 14 擴大拖拽命中區。
              trackHeight: 4, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              activeTrackColor: AppColors.textSecondary, inactiveTrackColor: AppColors.surfaceLight,
              thumbColor: Colors.white,
            ),
            child: Slider(
              value: _ctrl.volume,
              onChanged: _ctrl.setVolume,
            ),
          ),
        ),

        // --- Lyrics（Spotify 式：播放列直接開，不用鑽進詳情面板） ---
        IconButton(
          icon: const Icon(Icons.lyrics_rounded, size: 18),
          onPressed: _ctrl.title.isEmpty
              ? null
              : () => MainShell.showDetail(LyricsPage(
                    artist: _ctrl.artist,
                    track: _ctrl.title,
                    album: _ctrl.album.isEmpty ? null : _ctrl.album,
                    durationSec: _ctrl.duration.inSeconds,
                  )),
          tooltip: '歌詞',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 28),
        ),
        // --- Queue button ---
        IconButton(
          icon: ValueListenableBuilder<bool>(
            valueListenable: MainShell.queueOpen,
            builder: (_, open, __) => Icon(Icons.queue_music_rounded,
                size: 18, color: open ? AppColors.accent : null),
          ),
          onPressed: () {
            // 桌機：右側常駐佇列面板；手機：抽屜。空佇列也開（顯示空提示）。
            if (MediaQuery.sizeOf(context).width < 760) {
              _showQueueDrawer(context);
            } else {
              MainShell.toggleQueue();
            }
          },
          tooltip: '播放佇列',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 28),
        ),
        // --- Sleep timer ---
        IconButton(
          icon: Icon(Icons.bedtime_outlined, size: 18,
              color: _ctrl.sleepEndsAt != null ? Colors.orange : AppColors.textMuted),
          onPressed: canPlay ? () => _showSleepMenu(context) : null,
          tooltip: _ctrl.sleepEndsAt != null ? '睡眠定時器 (${_ctrl.sleepRemainingText})' : '睡眠定時器',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 28),
        ),
        // --- Crossfade toggle ---
        IconButton(
          icon: Icon(Icons.linear_scale_rounded, size: 18,
              color: ConfigService.instance.config.crossfadeEnabled ? AppColors.accent : AppColors.textMuted),
          onPressed: () {
            final c = ConfigService.instance.config;
            c.crossfadeEnabled = !c.crossfadeEnabled;
            ConfigService.instance.save();
            setState(() {});
          },
          tooltip: ConfigService.instance.config.crossfadeEnabled ? 'Crossfade 開' : 'Crossfade 關',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 28),
        ),
      ]),
    );
  }

  void _showQueueDrawer(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.card,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      isScrollControlled: true,
      builder: (_) => const _QueueDrawer(),
    );
  }

  void _showSleepMenu(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.card,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Padding(padding: EdgeInsets.all(14), child: Text('睡眠定時器', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600))),
        ...const [15, 30, 60, 120].map((m) => ListTile(
          dense: true,
          leading: const Icon(Icons.timer_outlined, color: AppColors.textMuted, size: 18),
          title: Text('$m 分鐘', style: const TextStyle(fontSize: 13)),
          onTap: () { Navigator.pop(ctx); _ctrl.setSleepTimer(Duration(minutes: m)); },
        )),
        ListTile(
          dense: true,
          leading: const Icon(Icons.stop_circle_outlined, color: Colors.redAccent, size: 18),
          title: const Text('取消定時器', style: TextStyle(fontSize: 13)),
          onTap: () { Navigator.pop(ctx); _ctrl.setSleepTimer(null); },
        ),
      ])),
    );
  }
}

/// 詳細面板本體：訂閱 PlayerController 即時刷新（位元率/取樣率稍後回報會補上）。
class _TrackDetailSheet extends StatefulWidget {
  final Widget Function(double size) coverBuilder;
  const _TrackDetailSheet({required this.coverBuilder});

  @override
  State<_TrackDetailSheet> createState() => _TrackDetailSheetState();
}

class _TrackDetailSheetState extends State<_TrackDetailSheet> {
  final _c = PlayerController.instance;

  @override
  void initState() {
    super.initState();
    _c.addListener(_onChange);
  }

  @override
  void dispose() {
    _c.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    if (mounted) setState(() {});
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Widget _row(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        SizedBox(
            width: 56,
            child: Text(label,
                style: const TextStyle(fontSize: 12, color: AppColors.textMuted))),
        Expanded(
            child: Text(value,
                style: const TextStyle(fontSize: 12, fontFamily: 'Consolas'))),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final kbps = c.bitrateKbps;
    final sr = c.sampleRate;
    final ch = c.channelCount;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                  child: Center(
                      child: Container(
                          width: 36, height: 4,
                          decoration: BoxDecoration(
                              color: AppColors.border,
                              borderRadius: BorderRadius.circular(2))))),
              // 歌詞入口（Spotube 招牌：同步 LRC）→ 全螢幕歌詞頁。
              IconButton(
                onPressed: () {
                  Navigator.of(context).pop();
                  MainShell.showDetail(LyricsPage(
                    artist: c.artist,
                    track: c.title,
                    album: c.album.isEmpty ? null : c.album,
                    durationSec: c.duration.inSeconds,
                  ));
                },
                icon: const Icon(Icons.lyrics_rounded, size: 18),
                color: AppColors.textMuted,
                tooltip: '歌詞',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 24),
              ),
              // 明確的關閉鈕：點外部之外的回頭路。
              IconButton(
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.close_rounded, size: 18),
                color: AppColors.textMuted,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 24),
              ),
            ]),
            const SizedBox(height: 8),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Container(
                    width: 120, height: 120,
                    color: AppColors.surfaceLight,
                    child: widget.coverBuilder(48)),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(c.title, maxLines: 3, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w700, height: 1.3)),
                      const SizedBox(height: 6),
                      if (c.artist.isNotEmpty)
                        Text(c.artist, maxLines: 2, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13, color: AppColors.textMuted)),
                      if (c.album.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text('專輯：${c.album}', maxLines: 2, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12, color: AppColors.textMuted)),
                      ],
                      const SizedBox(height: 4),
                      Text('${_fmt(c.position)} / ${_fmt(c.duration)}',
                          style: const TextStyle(
                              fontSize: 12, fontFamily: 'Consolas',
                              color: AppColors.textMuted)),
                    ]),
              ),
            ]),
            const SizedBox(height: 16),
            const Divider(height: 1, color: AppColors.border),
            const SizedBox(height: 12),
            const Text('品質', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            _row('位元率', kbps != null ? '${kbps.toStringAsFixed(0)} kbps' : '—（尚未回報）'),
            _row('取樣率',
                sr != null ? (sr >= 1000 ? '${(sr / 1000).toStringAsFixed(1)} kHz' : '$sr Hz') : '—'),
            _row('聲道',
                ch == null ? '—' : (ch == 1 ? '單聲道' : ch == 2 ? '立體聲（2ch）' : '$ch ch')),
            _row('格式', c.audioFormat ?? '—'),
            _row('來源', c.sourceKind.isEmpty ? '—' : c.sourceKind),
            if (c.sourceDetail.isNotEmpty) _row('細節', c.sourceDetail),
          ]),
        ),
      ),
    );
  }
}

class _QueueDrawer extends StatefulWidget {
  const _QueueDrawer();
  @override
  State<_QueueDrawer> createState() => _QueueDrawerState();
}

class _QueueDrawerState extends State<_QueueDrawer> {
  final _ctrl = PlayerController.instance;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_onState);
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onState);
    super.dispose();
  }

  void _onState() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final queue = _ctrl.queueTitles;
    return SizedBox(
      height: (queue.length * 48.0 + 70).clamp(200.0, 560.0),
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 12, 4),
          child: Row(children: [
            const Icon(Icons.queue_music_rounded, color: AppColors.textMuted, size: 18),
            const SizedBox(width: 8),
            Text('播放佇列 (${queue.length})', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            const Spacer(),
            if (queue.isNotEmpty) IconButton(
              icon: const Icon(Icons.delete_outline_rounded, color: AppColors.error, size: 18),
              tooltip: '清除佇列',
              onPressed: () {
                _ctrl.clearQueue();
                Navigator.of(context).pop();
              },
            ),
            IconButton(
              icon: const Icon(Icons.close_rounded, color: AppColors.textMuted, size: 18),
              onPressed: () => Navigator.of(context).pop(),
            ),
          ]),
        ),
        const Expanded(child: QueueList()),
      ]),
    );
  }
}

/// 手機全螢幕現在播放頁（比照 Spotube 手機版）：
/// 大封面置中、標題/藝人置中、愛心與佇列圓鈕、拖曳進度條、大播放鈕。
/// 桌面版不走這頁（維持原本詳情面板）。
class _NowPlayingPage extends StatefulWidget {
  const _NowPlayingPage();

  @override
  State<_NowPlayingPage> createState() => _NowPlayingPageState();
}

class _NowPlayingPageState extends State<_NowPlayingPage> {
  final _ctrl = PlayerController.instance;
  bool _seeking = false;
  double _seekValue = 0;
  bool _isFav = false;
  String _favLoadedKey = '';

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_onChanged);
    _loadFav();
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onChanged);
    super.dispose();
  }

  String get _favKey => '${_ctrl.title} - ${_ctrl.artist}';

  static String _normFav(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  void _onChanged() {
    if (mounted) setState(() {});
    final key = _favKey;
    if (key != _favLoadedKey) {
      _favLoadedKey = key;
      _loadFav();
    }
  }

  Future<void> _loadFav() async {
    final favs = await FavoritesService.load();
    if (!mounted) return;
    final isFav = favs.any((f) => _normFav(f) == _normFav(_favKey));
    if (isFav != _isFav) setState(() => _isFav = isFav);
  }

  Future<void> _toggleFav() async {
    await FavoritesService.toggle(_favKey);
    _favLoadedKey = '';
    await _loadFav();
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  void _openLyrics() {
    Navigator.of(context).pop();
    MainShell.showDetail(LyricsPage(
      artist: _ctrl.artist,
      track: _ctrl.title,
      album: _ctrl.album.isEmpty ? null : _ctrl.album,
      durationSec: _ctrl.duration.inSeconds,
    ));
  }

  void _showQueue() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.75,
        child: QueuePanel(onClose: () => Navigator.of(ctx).pop()),
      ),
    );
  }

  Widget _circleBtn(IconData icon, VoidCallback? onTap,
      {bool active = false, Color? color}) {
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: AppColors.border),
      ),
      child: IconButton(
        icon: Icon(icon,
            size: 20,
            color: color ?? (active ? AppColors.accent : AppColors.text)),
        onPressed: onTap,
        padding: EdgeInsets.zero,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dur = _ctrl.duration;
    final pos =
        _seeking ? Duration(seconds: _seekValue.toInt()) : _ctrl.position;
    final maxDur =
        dur.inMilliseconds > 0 ? dur.inMilliseconds.toDouble() : 1.0;
    final coverSize = MediaQuery.of(context).size.width - 64;
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: GestureDetector(
          onVerticalDragEnd: (d) {
            if (d.primaryVelocity != null && d.primaryVelocity! > 400) {
              Navigator.of(context).pop();
            }
          },
          child: Column(children: [
            Row(children: [
              IconButton(
                icon: const Icon(Icons.keyboard_arrow_down_rounded),
                onPressed: () => Navigator.of(context).pop(),
              ),
              const Expanded(
                child: Text('現在播放',
                    textAlign: TextAlign.center,
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              ),
              IconButton(
                icon: const Icon(Icons.lyrics_rounded),
                tooltip: '歌詞',
                onPressed: _openLyrics,
              ),
              IconButton(
                icon: const Icon(Icons.queue_music_rounded),
                tooltip: '佇列',
                onPressed: _showQueue,
              ),
            ]),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: AspectRatio(
                aspectRatio: 1,
                child: _coverWidget(_ctrl, coverSize, 20),
              ),
            ),
            const SizedBox(height: 28),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Row(children: [
                _circleBtn(
                  _isFav
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  _toggleFav,
                  active: _isFav,
                  color: _isFav ? AppColors.accent : null,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(children: [
                    Text(_ctrl.title,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 20, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 4),
                    Text(_ctrl.artist,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 14,
                            color: AppColors.textMuted,
                            decoration: TextDecoration.underline)),
                  ]),
                ),
                const SizedBox(width: 12),
                _circleBtn(Icons.queue_music_rounded, _showQueue),
              ]),
            ),
            const SizedBox(height: 20),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(children: [
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 6),
                    overlayShape:
                        const RoundSliderOverlayShape(overlayRadius: 12),
                    activeTrackColor: AppColors.accent,
                    inactiveTrackColor: AppColors.surfaceLight,
                    thumbColor: Colors.white,
                  ),
                  child: Slider(
                    value: _seeking
                        ? _seekValue
                        : pos.inMilliseconds.toDouble().clamp(0, maxDur),
                    max: maxDur,
                    onChanged: (v) => setState(() {
                      _seeking = true;
                      _seekValue = v;
                    }),
                    onChangeEnd: (v) {
                      _seeking = false;
                      _ctrl.seek(Duration(milliseconds: v.toInt()));
                    },
                  ),
                ),
                Row(children: [
                  Text(_fmt(pos),
                      style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textMuted,
                          fontFamily: 'Consolas')),
                  const Spacer(),
                  Text(_fmt(dur),
                      style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textMuted,
                          fontFamily: 'Consolas')),
                ]),
              ]),
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  IconButton(
                    icon: Icon(Icons.shuffle_rounded,
                        color: _ctrl.shuffle
                            ? AppColors.accent
                            : AppColors.textMuted),
                    tooltip: _ctrl.shuffle ? '隨機播放 (開)' : '隨機播放 (關)',
                    onPressed: _ctrl.toggleShuffle,
                  ),
                  IconButton(
                    icon: const Icon(Icons.skip_previous_rounded, size: 30),
                    onPressed: _ctrl.previous,
                  ),
                  Container(
                    width: 64,
                    height: 64,
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                          colors: [AppColors.accent, Color(0xFF169C46)]),
                      shape: BoxShape.circle,
                    ),
                    child: IconButton(
                      icon: Icon(
                          _ctrl.isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 34,
                          color: Colors.black),
                      onPressed: _ctrl.togglePlay,
                      padding: EdgeInsets.zero,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.skip_next_rounded, size: 30),
                    onPressed: _ctrl.next,
                  ),
                  IconButton(
                    icon: Icon(
                        _ctrl.loop
                            ? Icons.repeat_rounded
                            : Icons.repeat_one_rounded,
                        color: _ctrl.loop
                            ? AppColors.accent
                            : AppColors.textMuted),
                    tooltip: _ctrl.loop ? '循環播放' : '單曲循環',
                    onPressed: _ctrl.toggleLoop,
                  ),
                ],
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
