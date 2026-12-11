import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import '../services/config_service.dart';
import '../services/lyrics_service.dart';
import '../services/player_controller.dart';
import '../widgets/dark_theme.dart';

/// 歌詞頁面：同步 LRC 滾動 + 非同步歌詞。
/// 設計為側邊欄詳細視圖（Detail Widget），不使用 Scaffold/AppBar。
class LyricsPage extends StatefulWidget {
  final String artist;
  final String track;
  final String? album;
  final int? durationSec;

  const LyricsPage({
    super.key,
    required this.artist,
    required this.track,
    this.album,
    this.durationSec,
  });

  @override
  State<LyricsPage> createState() => _LyricsPageState();
}

class _LyricsPageState extends State<LyricsPage> {
  LyricsResult? _result;
  List<LyricLine> _syncedLines = [];
  List<GlobalKey> _lineKeys = [];
  int _currentLine = 0;
  bool _loading = true;
  bool _showSynced = true;
  double _offsetSec = 0;
  Timer? _lineTimer;
  final ScrollController _scrollCtrl = ScrollController();

  String get _offsetKey =>
      LyricsService.cacheKey(widget.artist, widget.track);

  @override
  void initState() {
    super.initState();
    _offsetSec =
        ConfigService.instance.config.lyricsOffsets[_offsetKey] ?? 0;
    _fetchLyrics();
    _lineTimer = Timer.periodic(const Duration(milliseconds: 200), _updateLine);
  }

  @override
  void dispose() {
    _lineTimer?.cancel();
    _scrollCtrl.dispose();
    super.dispose();
  }

  String? _localLyricsPath() {
    final cp = PlayerController.instance.currentPlayingPath;
    if (cp == null) return null;
    final stem = cp
        .split(RegExp(r'[\\/]'))
        .last
        .replaceAll(RegExp(r'\.\w+$'), '');
    if (stem.isEmpty) return null;
    return '${ConfigService.instance.config.lyricsPath}${Platform.pathSeparator}$stem.lrc';
  }

  Future<void> _fetchLyrics({bool retry = false}) async {
    if (mounted && !_loading) setState(() => _loading = true);
    try {
      final result = await LyricsService.instance.fetch(
        widget.artist, widget.track,
        album: widget.album,
        durationSec: widget.durationSec,
        interactive: true,
        localLrcPath: _localLyricsPath(),
        bypassNegativeCache: retry,
      ).timeout(const Duration(seconds: 20));
      if (!mounted) return;
      setState(() {
        _result = result;
        _loading = false;
        if (result?.hasSynced == true) {
          _syncedLines = LyricsService.parseLrc(result!.syncedLyrics!);
          _lineKeys =
              List<GlobalKey>.generate(_syncedLines.length, (_) => GlobalKey());
          _showSynced = true;
        } else {
          _syncedLines = [];
          _lineKeys = [];
        }
      });
      _updateLine(null);
    } catch (_) {
      // 失敗/逾時不可永遠轉圈。
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  void _updateLine(Timer? _) {
    if (_syncedLines.isEmpty || !_showSynced) return;
    var pos = PlayerController.instance.position +
        Duration(milliseconds: (_offsetSec * 1000).round());
    if (pos.isNegative) pos = Duration.zero;
    final newLine = LyricsService.currentLine(_syncedLines, pos);
    if (newLine != _currentLine) {
      setState(() => _currentLine = newLine);
      _scrollToCurrent(newLine);
    }
  }

  void _scrollToCurrent(int line) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || line < 0 || line >= _lineKeys.length) return;
      final ctx = _lineKeys[line].currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(ctx,
          duration: const Duration(milliseconds: 300),
          alignment: 0.5,
          curve: Curves.easeOut);
    });
  }

  Future<void> _adjustOffset(double delta) async {
    final v = (_offsetSec + delta).clamp(-10.0, 10.0);
    setState(() => _offsetSec = v);
    try {
      ConfigService.instance.config.lyricsOffsets[_offsetKey] = v;
      await ConfigService.instance.save();
    } catch (_) {}
    _updateLine(null);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const ColoredBox(
        color: AppColors.bg,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_result == null || !_result!.hasAny) {
      return ColoredBox(
        color: AppColors.bg,
        child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.lyrics_outlined, size: 48, color: AppColors.textMuted),
            const SizedBox(height: 12),
            const Text('找不到歌詞',
                style: TextStyle(color: AppColors.textMuted, fontSize: 14)),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: () => _fetchLyrics(retry: true),
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('重試'),
            ),
          ]),
        ),
      ),
      );
    }

    final showSynced = _showSynced && _result!.hasSynced;
    return ColoredBox(
      color: AppColors.bg,
      child: Column(
      children: [
        // 標題列（取代 AppBar）
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          decoration: const BoxDecoration(
            color: AppColors.surface,
            border: Border(bottom: BorderSide(color: AppColors.border, width: 1)),
          ),
          child: Column(children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${widget.track} - ${widget.artist}',
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (widget.album != null && widget.album!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(
                      widget.album!,
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.textMuted),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
            if (_result!.hasSynced && _result!.hasPlain) ...[
              const SizedBox(height: 8),
              Row(children: [
                ChoiceChip(
                  label: const Text('同步歌詞'),
                  selected: showSynced,
                  onSelected: (v) {
                    setState(() => _showSynced = v);
                    if (v) _updateLine(null);
                  },
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('純歌詞'),
                  selected: !showSynced,
                  onSelected: (v) {
                    setState(() => _showSynced = !v);
                  },
                ),
              ]),
            ],
            if (showSynced) ...[
              const SizedBox(height: 4),
              Row(children: [
                const Text('時間偏移',
                    style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
                TextButton(
                  onPressed: () => _adjustOffset(-0.5),
                  child: const Text('-0.5s'),
                ),
                Text(
                  '${_offsetSec >= 0 ? '+' : ''}${_offsetSec.toStringAsFixed(1)}s',
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.textSecondary),
                ),
                TextButton(
                  onPressed: () => _adjustOffset(0.5),
                  child: const Text('+0.5s'),
                ),
                const Spacer(),
                const Text('點任意行可跳轉',
                    style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
              ]),
            ],
          ]),
        ),
        Expanded(
          child: showSynced ? _buildSyncedList() : _buildPlainView(),
        ),
      ],
      ),
    );
  }

  Widget _buildSyncedList() {
    final pad = MediaQuery.of(context).size.height * 0.35;
    return ListView.builder(
      controller: _scrollCtrl,
      padding: EdgeInsets.symmetric(vertical: pad),
      itemCount: _syncedLines.length,
      itemBuilder: (context, i) {
        final line = _syncedLines[i];
        final dist = (i - _currentLine).abs();
        final alpha = dist == 0
            ? 1.0
            : dist == 1
                ? 0.75
                : dist == 2
                    ? 0.55
                    : 0.38;
        final isCurrent = i == _currentLine;
        return InkWell(
          key: _lineKeys[i],
          onTap: () => PlayerController.instance.seek(line.time),
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            alignment: Alignment.center,
            child: AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 200),
              style: TextStyle(
                fontSize: isCurrent ? 20 : 16,
                fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w400,
                color: (isCurrent ? AppColors.accent : AppColors.text)
                    .withValues(alpha: alpha),
                height: 1.35,
              ),
              textAlign: TextAlign.center,
              child: Text(line.text.isEmpty ? '♪' : line.text),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPlainView() {
    return SingleChildScrollView(
      controller: _scrollCtrl,
      padding: const EdgeInsets.all(24),
      child: Text(
        _result!.plainLyrics ?? _result!.syncedLyrics ?? '',
        style: const TextStyle(
            fontSize: 15, height: 1.7, color: AppColors.textSecondary),
      ),
    );
  }
}
