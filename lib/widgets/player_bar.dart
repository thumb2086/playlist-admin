import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter/services.dart';
import '../app.dart';
import '../features/lyrics/lyrics_screen.dart';
import '../services/player_controller.dart';
import '../services/queue_state.dart' show RepeatMode;
import '../services/sleep_timer.dart' show SleepTimerKind;
import '../services/track_download_service.dart';
import '../features/downloads/track_downloads_screen.dart';
import '../services/favorites_service.dart';
import '../services/config_service.dart';
import '../services/sync_client.dart';
import 'dark_theme.dart';
import '../features/queue/queue_screen.dart';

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
    final bytes = ctrl.getArtworkBytes();
    if (bytes != null) {
      return Image.memory(bytes, width: size, height: size, fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => placeholder());
    }
    // coverPath 為空時也要查同步封面：手機本機播放的 item.coverUrl 常為空，
    // 提前 return 會讓下面同步圖備援永遠走不到（現在播放頁全黑那個 bug）。
    final playingPath0 = ctrl.currentPlayingPath;
    if (playingPath0 != null) {
      final stem0 = playingPath0
          .split(RegExp(r'[\\/]'))
          .last
          .replaceAll(RegExp(r'\.\w+$'), '');
      final synced0 = SyncClient.localTrackCoverPath(stem0);
      if (synced0 != null && File(synced0).existsSync()) {
        return Image.file(File(synced0),
            width: size,
            height: size,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => placeholder());
      }
    }
    // 串流曲（無本機檔、playingPath 為 null）：用「曲名 - 歌手」stem 找同步封面
    // （同步歌單的封面回填已涵蓋歌單上全部曲目，含未下載到手機的串流曲）。
    final byTitle = SyncClient.localTrackCoverPath('${ctrl.title} - ${ctrl.artist}');
    if (byTitle != null &&
        File(byTitle).existsSync() &&
        File(byTitle).lengthSync() > 0) {
      return Image.file(File(byTitle),
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => placeholder());
    }
    final cp = ctrl.coverPath;
    if (cp == null) return placeholder();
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

  /// 點縮圖/歌名 → 全螢幕現在播放頁（手機與桌面共用，比照 Spotube）：
  /// 大封面、播放控制、歌詞/佇列入口，桌面版另含音質資訊列。
  void _showTrackDetail() {
    Navigator.of(context).push(
      MaterialPageRoute(
          fullscreenDialog: true, builder: (_) => const _NowPlayingPage()),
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
      decoration: BoxDecoration(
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
                          style: TextStyle(fontSize: 10, color: AppColors.textMuted)),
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
                size: 24, color: AppColors.accentInk),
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
        // --- Repeat（R15 三態：關 → 全部 → 單曲 → 關） ---
        IconButton(
          icon: Icon(
              _ctrl.repeatMode == RepeatMode.one
                  ? Icons.repeat_one_rounded
                  : Icons.repeat_rounded,
              size: 16,
              color: _ctrl.repeatMode == RepeatMode.off
                  ? AppColors.textMuted.withValues(alpha: 0.5)
                  : AppColors.accent),
          onPressed: canPlay ? _ctrl.toggleRepeat : null,
          tooltip: switch (_ctrl.repeatMode) {
            RepeatMode.off => '重複播放 (關)：播完佇列就停',
            RepeatMode.all => '重複播放 (全部)',
            RepeatMode.one => '重複播放 (單曲)',
          },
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
            Text(_fmt(pos), style: TextStyle(fontSize: 10, fontFamily: 'Consolas', color: AppColors.textMuted)),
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
            Text(_fmt(dur), style: TextStyle(fontSize: 10, fontFamily: 'Consolas', color: AppColors.textMuted)),
          ]),
        ),

        // --- Volume ---
        SizedBox(width: 4),
        Icon(Icons.volume_up_rounded, size: 16, color: AppColors.textMuted),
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
        // --- Sleep timer（R15：分鐘制＋曲末／本輪播完） ---
        IconButton(
          icon: Icon(Icons.bedtime_outlined, size: 18,
              color: _ctrl.sleepKind != SleepTimerKind.off ? Colors.orange : AppColors.textMuted),
          onPressed: canPlay ? () => _showSleepMenu(context) : null,
          tooltip: _ctrl.sleepKind != SleepTimerKind.off ? '睡眠定時器 (${_ctrl.sleepRemainingText})' : '睡眠定時器',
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
          leading: Icon(Icons.timer_outlined, color: AppColors.textMuted, size: 18),
          title: Text('$m 分鐘', style: const TextStyle(fontSize: 13)),
          onTap: () { Navigator.pop(ctx); _ctrl.setSleepTimer(Duration(minutes: m)); },
        )),
        // R15：曲末／本輪播完停止（與重複模式共用播放端權威點）。
        ListTile(
          dense: true,
          leading: const Icon(Icons.music_off_rounded, color: Colors.orange, size: 18),
          title: const Text('曲末停止', style: TextStyle(fontSize: 13)),
          subtitle: Text('這首播完就停', style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
          onTap: () { Navigator.pop(ctx); _ctrl.setSleepTimerEndOfTrack(); },
        ),
        ListTile(
          dense: true,
          leading: const Icon(Icons.playlist_remove_rounded, color: Colors.orange, size: 18),
          title: const Text('本輪播完停止', style: TextStyle(fontSize: 13)),
          subtitle: Text(
              _ctrl.repeatMode == RepeatMode.off
                  ? '佇列播到盡頭就停'
                  : '佇列播到盡頭就停（重複播放會自動切為「關」）',
              style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
          onTap: () { Navigator.pop(ctx); _ctrl.setSleepTimerEndOfQueue(); },
        ),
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
          padding: EdgeInsets.fromLTRB(20, 14, 12, 4),
          child: Row(children: [
            Icon(Icons.queue_music_rounded, color: AppColors.textMuted, size: 18),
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
              icon: Icon(Icons.close_rounded, color: AppColors.textMuted, size: 18),
              onPressed: () => Navigator.of(context).pop(),
            ),
          ]),
        ),
        const Expanded(child: QueueList()),
      ]),
    );
  }
}

/// 全螢幕現在播放頁（比照 Spotube，手機與桌面共用）：
/// 手機置中版；桌面雙欄版（左大封面、右控制與音質標籤），
/// 背景以模糊封面鋪底，Esc 可關閉。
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

  /// 把目前播放的歌排入下載佇列（Spotube 同款離線鍵；兩平台通用）。
  Future<void> _downloadCurrent() async {
    final title = _ctrl.title.trim();
    if (title.isEmpty) return;
    TrackDownloadService.instance.enqueue(title, _ctrl.artist.trim());
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('排入下載：$title'),
        duration: const Duration(seconds: 3),
        action: SnackBarAction(
            label: '查看',
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => const TrackDownloadsScreen())))));
  }

  static String _fmtRate(double r) =>
      r == r.roundToDouble() ? '${r.round()}.0x' : '${r}x';

  static const _eqFrequencies = [
    '31', '63', '125', '250', '500', '1k', '2k', '4k', '8k', '16k',
  ];
  static const _eqPresets = <String, List<double>>{
    'Flat': [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    'Bass Boost': [6, 5, 4, 2, 0, 0, 0, 0, 0, 0],
    'Treble Boost': [0, 0, 0, 0, 0, 1, 2, 4, 5, 6],
    'Rock': [4.4, 3.6, 2.4, -0.4, -1.6, 0.8, 3.6, 4.8, 4.8, 4.4],
    'Pop': [-1.2, 0.8, 2.4, 3.6, 2.8, 0.4, -1.2, -1.6, -1.2, -0.8],
    'Jazz': [3.2, 2.4, 0.8, 1.6, -1.2, -1.6, -0.4, 1.2, 2.4, 3.2],
    'Classical': [3.6, 3.2, 2.4, 1.6, -0.8, -0.8, 0.4, 1.6, 2.4, 3.2],
    'Dance': [5.6, 4.4, 2.0, 0.4, 0.4, 1.6, 3.6, 4.4, 5.2, 4.4],
    'Vocal': [-2.4, -1.2, 0.4, 2.4, 3.6, 3.6, 2.4, 0.8, -0.4, -2.0],
    'Electronic': [4.8, 3.6, 1.2, 0.4, -1.6, 1.6, 0.8, 1.2, 4.4, 5.2],
    'Hip-Hop': [4.8, 4.4, 2.0, 2.4, -0.8, -1.2, 0.8, 2.0, 3.2, 3.6],
    'Soft': [3.2, 2.0, 0.4, -1.2, 0.4, 1.6, 2.0, 2.8, 3.6, 4.0],
  };

  /// 等化器面板（Spotube #3289 同款）：ISO 十段縱向滑桿＋前級＋預設。
  void _showEqualizerSheet() {
    final cfg = ConfigService.instance.config;
    var bands = List<double>.from(cfg.eqBands);
    var preamp = cfg.eqPreamp;
    var preset = cfg.eqPreset;
    var enabled = cfg.eqEnabled;
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        Future<void> apply() => _ctrl.updateEqualizer(
            enabled: enabled, preamp: preamp, bands: bands, preset: preset);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                const Text('等化器',
                    style:
                        TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                const Spacer(),
                Switch(
                    value: enabled,
                    activeColor: AppColors.accent,
                    onChanged: (v) {
                      enabled = v;
                      setSheet(() {});
                      apply();
                    }),
              ]),
              const SizedBox(height: 8),
              SizedBox(
                height: 190,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: List.generate(10, (i) {
                    return Column(children: [
                      Expanded(
                        child: RotatedBox(
                          quarterTurns: -1,
                          child: Slider(
                            value: bands[i].clamp(-12.0, 12.0),
                            min: -12,
                            max: 12,
                            activeColor: AppColors.accent,
                            onChanged: enabled
                                ? (v) {
                                    bands[i] = v;
                                    preset = '自訂';
                                    setSheet(() {});
                                  }
                                : null,
                            onChangeEnd: (v) {
                              bands[i] = v;
                              setSheet(() {});
                              apply();
                            },
                          ),
                        ),
                      ),
                      Text(_eqFrequencies[i],
                          style: TextStyle(
                              fontSize: 10, color: AppColors.textMuted)),
                    ]);
                  }),
                ),
              ),
              Row(children: [
                const Text('前級',
                    style: TextStyle(fontSize: 12)),
                Expanded(
                  child: Slider(
                    value: preamp.clamp(-12.0, 12.0),
                    min: -12,
                    max: 12,
                    activeColor: AppColors.accent,
                    onChanged: enabled
                        ? (v) {
                            preamp = v;
                            setSheet(() {});
                          }
                        : null,
                    onChangeEnd: (v) {
                      preamp = v;
                      setSheet(() {});
                      apply();
                    },
                  ),
                ),
                SizedBox(
                    width: 52,
                    child: Text('${preamp.toStringAsFixed(1)} dB',
                        style: TextStyle(
                            fontSize: 11, color: AppColors.textMuted))),
              ]),
              const SizedBox(height: 4),
              Row(children: [
                Expanded(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    value: _eqPresets.containsKey(preset) ? preset : '自訂',
                    items: [
                      if (!_eqPresets.containsKey(preset))
                        const DropdownMenuItem(
                            value: '自訂', child: Text('自訂', style: TextStyle(fontSize: 13))),
                      for (final name in _eqPresets.keys)
                        DropdownMenuItem(
                            value: name,
                            child: Text(name, style: const TextStyle(fontSize: 13))),
                    ],
                    onChanged: enabled
                        ? (v) {
                            if (v == null) return;
                            preset = v;
                            if (_eqPresets.containsKey(v)) {
                              bands = List.from(_eqPresets[v]!);
                            }
                            setSheet(() {});
                            apply();
                          }
                        : null,
                  ),
                ),
                TextButton(
                  onPressed: () {
                    preset = 'Flat';
                    bands = List.from(_eqPresets['Flat']!);
                    setSheet(() {});
                    apply();
                  },
                  child: const Text('重設',
                      style: TextStyle(fontSize: 12)),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('關閉',
                      style: TextStyle(fontSize: 12)),
                ),
              ]),
            ]),
          ),
        );
      }),
    );
  }

  /// 播放速度（Spotube 同款）：0.5~3.0，跨曲持續。
  void _showSpeedSheet() {
    const rates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0];
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Padding(
            padding: EdgeInsets.all(14),
            child: Text('播放速度',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          ),
          for (final r in rates)
            ListTile(
              dense: true,
              leading: Icon(
                _ctrl.playbackRate == r
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                size: 18,
                color: _ctrl.playbackRate == r
                    ? AppColors.accent
                    : AppColors.textMuted,
              ),
              title: Text(_fmtRate(r), style: const TextStyle(fontSize: 13)),
              onTap: () {
                _ctrl.setPlaybackRate(r);
                Navigator.pop(ctx);
              },
            ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  Widget _topBar() {
    return Row(children: [
      IconButton(
        icon: const Icon(Icons.keyboard_arrow_down_rounded),
        onPressed: () => Navigator.of(context).pop(),
      ),
      const Expanded(
        child: Text('現在播放',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
      ),
      IconButton(
        icon: const Icon(Icons.lyrics_rounded),
        tooltip: '歌詞',
        onPressed: _openLyrics,
      ),
      IconButton(
        icon: const Icon(Icons.download_rounded),
        tooltip: '下載此曲（離線）',
        onPressed: _downloadCurrent,
      ),
      IconButton(
        icon: Icon(Icons.equalizer_rounded,
            color: _ctrl.isEqualizerActive
                ? AppColors.accent
                : AppColors.textMuted),
        tooltip: '等化器',
        onPressed: _showEqualizerSheet,
      ),
      IconButton(
        icon: Icon(Icons.speed_rounded,
            color: _ctrl.playbackRate != 1.0
                ? AppColors.accent
                : AppColors.textMuted),
        tooltip: _ctrl.playbackRate == 1.0
            ? '播放速度'
            : '播放速度（${_fmtRate(_ctrl.playbackRate)}）',
        onPressed: _showSpeedSheet,
      ),
      IconButton(
        icon: const Icon(Icons.queue_music_rounded),
        tooltip: '佇列',
        onPressed: _showQueue,
      ),
    ]);
  }

  Widget _sliderSection({double paddingH = 24}) {
    final dur = _ctrl.duration;
    final pos =
        _seeking ? Duration(seconds: _seekValue.toInt()) : _ctrl.position;
    final maxDur =
        dur.inMilliseconds > 0 ? dur.inMilliseconds.toDouble() : 1.0;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: paddingH),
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
              style: TextStyle(
                  fontSize: 12,
                  color: AppColors.textMuted,
                  fontFamily: 'Consolas')),
          const Spacer(),
          Text(_fmt(dur),
              style: TextStyle(
                  fontSize: 12,
                  color: AppColors.textMuted,
                  fontFamily: 'Consolas')),
        ]),
      ]),
    );
  }

  Widget _controlsRow({double paddingH = 16}) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: paddingH),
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
                  colors: [AppColors.accent, AppColors.accentPress]),
              shape: BoxShape.circle,
            ),
            child: IconButton(
              icon: Icon(
                  _ctrl.isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  size: 34,
                  color: AppColors.accentInk),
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
                _ctrl.repeatMode == RepeatMode.one
                    ? Icons.repeat_one_rounded
                    : Icons.repeat_rounded,
                color: _ctrl.repeatMode == RepeatMode.off
                    ? AppColors.textMuted.withValues(alpha: 0.5)
                    : AppColors.accent),
            tooltip: switch (_ctrl.repeatMode) {
              RepeatMode.off => '重複播放 (關)：播完佇列就停',
              RepeatMode.all => '重複播放 (全部)',
              RepeatMode.one => '重複播放 (單曲)',
            },
            onPressed: _ctrl.toggleRepeat,
          ),
        ],
      ),
    );
  }

  Widget _qualityChips() {
    Widget chip(String label) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: AppColors.border),
          ),
          child: Text(label,
              style: TextStyle(
                  fontSize: 11, color: AppColors.textSecondary)),
        );
    final chips = <Widget>[];
    if (_ctrl.bitrateKbps != null) {
      chips.add(chip('${_ctrl.bitrateKbps!.toStringAsFixed(0)} kbps'));
    }
    if (_ctrl.sampleRate != null) {
      chips.add(chip(_ctrl.sampleRate! >= 1000
          ? '${(_ctrl.sampleRate! / 1000).toStringAsFixed(1)} kHz'
          : '${_ctrl.sampleRate} Hz'));
    }
    if (_ctrl.channelCount != null) {
      chips.add(chip(_ctrl.channelCount == 1
          ? '單聲道'
          : _ctrl.channelCount == 2
              ? '立體聲（2ch）'
              : '${_ctrl.channelCount} ch'));
    }
    if (_ctrl.audioFormat != null && _ctrl.audioFormat!.isNotEmpty) {
      chips.add(chip(_ctrl.audioFormat!));
    }
    if (_ctrl.sourceKind.isNotEmpty) chips.add(chip(_ctrl.sourceKind));
    if (chips.isEmpty) return const SizedBox.shrink();
    return Wrap(spacing: 8, runSpacing: 8, children: chips);
  }

  Widget? _ambientImage(Size mq) {
    final bytes = _ctrl.getArtworkBytes();
    if (bytes != null) return Image.memory(bytes, fit: BoxFit.cover);
    // 同步封面備援優先於 coverPath 判空（手機本機播放 coverPath 常為空）
    final playingPath = _ctrl.currentPlayingPath;
    if (playingPath != null) {
      final stem = playingPath
          .split(RegExp(r'[\\/]'))
          .last
          .replaceAll(RegExp(r'\.\w+$'), '');
      final syncedCover = SyncClient.localTrackCoverPath(stem);
      if (syncedCover != null && File(syncedCover).existsSync()) {
        return Image.file(File(syncedCover), fit: BoxFit.cover);
      }
    }
    // 串流曲備援：以「曲名 - 歌手」stem 找同步封面（見 _coverWidget）。
    final byTitle =
        SyncClient.localTrackCoverPath('${_ctrl.title} - ${_ctrl.artist}');
    if (byTitle != null &&
        File(byTitle).existsSync() &&
        File(byTitle).lengthSync() > 0) {
      return Image.file(File(byTitle), fit: BoxFit.cover);
    }
    final cp = _ctrl.coverPath;
    if (cp == null) return null;
    if (cp.startsWith('http')) {
      return CachedCover(
          url: cp,
          width: mq.width,
          height: mq.height,
          radius: 0,
          label: _ctrl.title,
          subtitle: _ctrl.artist);
    }
    if (File(cp).existsSync()) return Image.file(File(cp), fit: BoxFit.cover);
    return null;
  }

  double _mobileCoverSize(Size mq) {
    var s = mq.width - 64;
    final byHeight = mq.height - 345;
    if (s > byHeight) s = byHeight;
    if (s > 520) s = 520;
    if (s < 140) s = 140;
    return s;
  }

  double _desktopCoverSize(Size mq) {
    var s = mq.height * 0.62;
    final byWidth = mq.width * 0.38;
    if (s > byWidth) s = byWidth;
    if (s > 520) s = 520;
    if (s < 220) s = 220;
    return s;
  }

  Widget _mobileBody(Size mq) {
    final coverSize = _mobileCoverSize(mq);
    return GestureDetector(
      onVerticalDragEnd: (d) {
        if (d.primaryVelocity != null && d.primaryVelocity! > 400) {
          Navigator.of(context).pop();
        }
      },
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: double.infinity),
          child: Column(children: [
            _topBar(),
            const SizedBox(height: 16),
            Center(child: _coverWidget(_ctrl, coverSize, 20)),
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
                        style: TextStyle(
                            fontSize: 14, color: AppColors.textMuted)),
                    if (_ctrl.album.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(_ctrl.album,
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12, color: AppColors.textMuted)),
                    ],
                  ]),
                ),
                const SizedBox(width: 12),
                _circleBtn(Icons.queue_music_rounded, _showQueue),
              ]),
            ),
            const SizedBox(height: 20),
            _sliderSection(),
            const SizedBox(height: 12),
            _controlsRow(),
          ]),
        ),
      ),
    );
  }

  Widget _desktopBody(Size mq) {
    final coverSize = _desktopCoverSize(mq);
    return Column(children: [
      _topBar(),
      Expanded(
        child: Center(
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            _coverWidget(_ctrl, coverSize, 16),
            const SizedBox(width: 56),
            SizedBox(
              width: 380,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_ctrl.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w700,
                          height: 1.25)),
                  const SizedBox(height: 6),
                  Text(_ctrl.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 15, color: AppColors.textMuted)),
                  if (_ctrl.album.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(_ctrl.album,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 13, color: AppColors.textMuted)),
                  ],
                  const SizedBox(height: 18),
                  Row(children: [
                    _circleBtn(
                      _isFav
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                      _toggleFav,
                      active: _isFav,
                      color: _isFav ? AppColors.accent : null,
                    ),
                    const SizedBox(width: 10),
                    _circleBtn(Icons.queue_music_rounded, _showQueue),
                  ]),
                  const SizedBox(height: 20),
                  _sliderSection(paddingH: 0),
                  const SizedBox(height: 4),
                  _controlsRow(paddingH: 0),
                  const SizedBox(height: 20),
                  _qualityChips(),
                ],
              ),
            ),
          ]),
        ),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context).size;
    final isMobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    final ambient = isMobile ? null : _ambientImage(mq);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: AppColors.bg,
          body: Stack(children: [
            if (ambient != null) ...[
              Positioned.fill(
                child: ClipRect(
                  child: Transform.scale(
                    scale: 1.25,
                    child: ImageFiltered(
                      imageFilter:
                          ui.ImageFilter.blur(sigmaX: 48, sigmaY: 48),
                      child: ambient,
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child:
                    Container(color: AppColors.bg.withValues(alpha: 0.74)),
              ),
            ],
            SafeArea(
              child: isMobile ? _mobileBody(mq) : _desktopBody(mq),
            ),
          ]),
        ),
      ),
    );
  }
}
