import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/mini_mode.dart';
import '../services/player_controller.dart';
import 'dark_theme.dart';

/// 迷你播放條（R24，形態 B 帶框小窗內容）。
///
/// [MiniBar] 是純展示 widget——參數全注入，方便 widget 測試；
/// [MiniShell] 是薄接線層，把 [PlayerController] 的即時狀態餵進來。
class MiniBar extends StatelessWidget {
  final String title;
  final String artist;
  final bool isPlaying;
  final double progress; // 0.0 ~ 1.0
  final VoidCallback? onTogglePlay;
  final VoidCallback? onPrev;
  final VoidCallback? onNext;
  final VoidCallback? onExpand;
  final ValueChanged<double>? onSeek;

  const MiniBar({
    super.key,
    required this.title,
    required this.artist,
    required this.isPlaying,
    required this.progress,
    this.onTogglePlay,
    this.onPrev,
    this.onNext,
    this.onExpand,
    this.onSeek,
  });

  @override
  Widget build(BuildContext context) {
    final hasTrack = title.trim().isNotEmpty;
    final p = progress.isFinite ? progress.clamp(0.0, 1.0) : 0.0;
    return Material(
      color: AppColors.darkBg,
      child: Column(
        children: [
          Expanded(
            child: Row(
              children: [
                const SizedBox(width: 10),
                CoverPlaceholder(
                  label: hasTrack ? title : '未播放',
                  width: 44,
                  radius: AppRadius.sm.toDouble(),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        hasTrack ? title : '未播放',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.darkText,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        artist.trim().isEmpty ? '—' : artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.darkDim,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                _CtlBtn(
                    icon: Icons.skip_previous_rounded,
                    onTap: onPrev,
                    tooltip: '上一首'),
                _CtlBtn(
                  icon: isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  onTap: onTogglePlay,
                  tooltip: isPlaying ? '暫停' : '播放',
                  primary: true,
                ),
                _CtlBtn(
                    icon: Icons.skip_next_rounded,
                    onTap: onNext,
                    tooltip: '下一首'),
                _CtlBtn(
                    icon: Icons.open_in_full_rounded,
                    onTap: onExpand,
                    tooltip: '返回完整視窗'),
                const SizedBox(width: 6),
              ],
            ),
          ),
          // 底部細進度條：點擊／拖曳 seek（0~全寬）。
          SizedBox(
            height: 6,
            child: LayoutBuilder(builder: (context, c) {
              final w = math.max(c.maxWidth, 1.0);
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanUpdate: onSeek == null
                    ? null
                    : (d) => onSeek!(
                        (d.localPosition.dx / w).clamp(0.0, 1.0)),
                onTapDown: onSeek == null
                    ? null
                    : (d) => onSeek!(
                        (d.localPosition.dx / w).clamp(0.0, 1.0)),
                child: Container(
                  color: AppColors.darkSurface2,
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: p,
                    child: Container(color: AppColors.accent),
                  ),
                ),
              );
            }),
          ),
        ],
      ),
    );
  }
}

class _CtlBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final String tooltip;
  final bool primary;

  const _CtlBtn({
    required this.icon,
    this.onTap,
    required this.tooltip,
    this.primary = false,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      icon: Icon(icon,
          size: primary ? 30 : 22,
          color: primary ? AppColors.accentHover : AppColors.darkDim),
    );
  }
}

/// 薄接線層：把 PlayerController 的狀態餵進 MiniBar。
/// 不放業務邏輯（好讓 MiniBar 可獨立測試）。
class MiniShell extends StatefulWidget {
  const MiniShell({super.key});

  @override
  State<MiniShell> createState() => _MiniShellState();
}

class _MiniShellState extends State<MiniShell> {
  PlayerController get _pc => PlayerController.instance;

  @override
  void initState() {
    super.initState();
    _pc.addListener(_onChange);
  }

  @override
  void dispose() {
    _pc.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final dur = _pc.duration;
    final pos = _pc.position;
    final progress =
        dur.inMilliseconds > 0 ? pos.inMilliseconds / dur.inMilliseconds : 0.0;
    return MiniBar(
      title: _pc.title,
      artist: _pc.artist,
      isPlaying: _pc.isPlaying,
      progress: progress,
      onTogglePlay: () => _pc.togglePlay(),
      onPrev: () => _pc.previous(),
      onNext: () => _pc.next(),
      onExpand: () => MiniModeService.instance.exitMini(),
      onSeek: (f) => _pc.seek(Duration(
          milliseconds: (f * dur.inMilliseconds).round())),
    );
  }
}
