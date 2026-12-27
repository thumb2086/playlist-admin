import 'dart:async';

import 'package:flutter/material.dart';
import '../../widgets/dark_theme.dart';
import '../../services/word_lyrics_service.dart' show MxWord;
import 'karaoke.dart';
import 'lyrics_viewmodel.dart';

/// 歌詞頁面（features/lyrics）：只渲染 LyricsViewModel 狀態並回送事件。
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
  late final LyricsViewModel _vm;
  List<GlobalKey> _lineKeys = [];
  final ScrollController _scrollCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    _vm = LyricsViewModel(
      artist: widget.artist,
      track: widget.track,
      album: widget.album,
      durationSec: widget.durationSec,
    );
    _vm.onLineChanged = _scrollToCurrent;
    _vm.addListener(_onVmChanged);
    _vm.fetch();
    // 逐字卡拉 OK 的畫面節拍：有逐字資料時每 150ms 重繪當前行（唱字推進）。
    _wordTick = Timer.periodic(const Duration(milliseconds: 150), (_) {
      if (mounted && _vm.wordLines != null && _vm.showSynced) {
        setState(() {});
      }
    });
  }

  void _onVmChanged() {
    if (!mounted) return;
    setState(() {
      if (_lineKeys.length != _vm.syncedLines.length) {
        _lineKeys =
            List<GlobalKey>.generate(_vm.syncedLines.length, (_) => GlobalKey());
      }
    });
  }

  /// 逐字卡拉 OK 的畫面節拍：有逐字資料時每 150ms 重繪當前行（唱字推進）。
  Timer? _wordTick;

  @override
  void dispose() {
    _vm.removeListener(_onVmChanged);
    _wordTick?.cancel();
    _vm.dispose();
    _scrollCtrl.dispose();
    super.dispose();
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

  @override
  Widget build(BuildContext context) {
    if (_vm.loading) {
      return ColoredBox(
        color: AppColors.bg,
        child: const Center(child: CircularProgressIndicator()),
      );
    }
    if (_vm.result == null || !_vm.result!.hasAny) {
      return ColoredBox(
        color: AppColors.bg,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.lyrics_outlined,
                  size: 48, color: AppColors.textMuted),
              const SizedBox(height: 12),
              Text('找不到歌詞',
                  style: TextStyle(color: AppColors.textMuted, fontSize: 14)),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () => _vm.fetch(retry: true),
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('重試'),
              ),
            ]),
          ),
        ),
      );
    }

    final showSynced = _vm.showSynced && _vm.result!.hasSynced;
    return ColoredBox(
      color: AppColors.bg,
      child: Column(
        children: [
          // 標題列（取代 AppBar）
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            decoration: BoxDecoration(
              color: AppColors.surface,
              border: Border(bottom: BorderSide(color: AppColors.border, width: 1)),
            ),
            child: Column(children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${_vm.track} - ${_vm.artist}',
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (_vm.album != null && _vm.album!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Text(
                        _vm.album!,
                        style: TextStyle(
                            fontSize: 12, color: AppColors.textMuted),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              ),
              if (_vm.result!.hasSynced && _vm.result!.hasPlain) ...[
                const SizedBox(height: 8),
                Row(children: [
                  ChoiceChip(
                    label: const Text('同步歌詞'),
                    selected: showSynced,
                    onSelected: (v) => _vm.setShowSynced(v),
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: const Text('純歌詞'),
                    selected: !showSynced,
                    onSelected: (v) => _vm.setShowSynced(!v),
                  ),
                ]),
              ],
              if (showSynced) ...[
                const SizedBox(height: 4),
                Row(children: [
                  Text('時間偏移',
                      style:
                          TextStyle(fontSize: 12, color: AppColors.textMuted)),
                  TextButton(
                    onPressed: () => _vm.adjustOffset(-0.5),
                    child: const Text('-0.5s'),
                  ),
                  Text(
                    '${_vm.offsetSec >= 0 ? '+' : ''}${_vm.offsetSec.toStringAsFixed(1)}s',
                    style: TextStyle(
                        fontSize: 12, color: AppColors.textSecondary),
                  ),
                  TextButton(
                    onPressed: () => _vm.adjustOffset(0.5),
                    child: const Text('+0.5s'),
                  ),
                  const Spacer(),
                  Text('點任意行可跳轉',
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
    // Spotube SyncedLyricsList：半屏上下 padding 讓首尾行也能置中 + 邊緣漸層淡出。
    final pad = MediaQuery.of(context).size.height * 0.5;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: const [
          Color(0x00000000),
          Color(0xFF000000),
          Color(0xFF000000),
          Color(0x00000000),
        ],
        stops: const [0.0, 0.18, 0.82, 1.0],
      ).createShader(bounds),
      child: ListView.builder(
        controller: _scrollCtrl,
        padding: EdgeInsets.symmetric(vertical: pad),
        itemCount: _vm.syncedLines.length,
        itemBuilder: (context, i) {
          final line = _vm.syncedLines[i];
          final dist = (i - _vm.currentLine).abs();
          final alpha = dist == 0
              ? 1.0
              : dist == 1
                  ? 0.7
                  : dist == 2
                      ? 0.5
                      : 0.32;
          final isCurrent = i == _vm.currentLine;
          final wl = isCurrent ? _vm.wordLineAt() : null;
          return InkWell(
            key: _lineKeys[i],
            onTap: () => _vm.seekLine(line),
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
              alignment: Alignment.center,
              child: AnimatedScale(
                scale: isCurrent ? 1.0 : 0.9,
                duration: const Duration(milliseconds: 300),
                curve: Curves.easeOut,
                child: (wl != null)
                    // 逐字卡拉 OK（R35 對標 Spotube v6.3.0）：漸進填色＋進行中微彈。
                    ? Wrap(
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 4,
                        children: [
                          for (final w in wl.words)
                            _buildKaraokeWord(w, wl.endMs, alpha),
                        ],
                      )
                    : AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOut,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w400,
                    color: (isCurrent ? AppColors.accent : AppColors.text)
                        .withValues(alpha: alpha),
                    height: 1.35,
                  ),
                  textAlign: TextAlign.center,
                  child: Text(line.text.isEmpty ? '♪' : line.text),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// 卡拉 OK 單字：底層灰字＋上層主燈色字依進度裁切；字的邊界＝
  /// 下一字的起點（最後一字用行終點），由 [wordProgress] 純函式決定。
  Widget _buildKaraokeWord(MxWord w, int lineEndMs, double alpha) {
    final words = _vm.wordLineAt()?.words;
    int wordEnd = lineEndMs;
    if (words != null) {
      final idx = words.indexOf(w);
      if (idx >= 0 && idx + 1 < words.length) wordEnd = words[idx + 1].startMs;
    }
    final progress = wordProgress(
      wordStartMs: w.startMs,
      wordEndMs: wordEnd,
      positionMs: _vm.positionMs,
    );
    final base = TextStyle(
      fontSize: 18,
      fontWeight: FontWeight.w700,
      color: AppColors.text.withValues(alpha: alpha * 0.5),
      height: 1.35,
    );
    final fill = TextStyle(
      fontSize: 18,
      fontWeight: FontWeight.w700,
      color: AppColors.accent,
      height: 1.35,
    );
    return KaraokeWord(
      text: w.text,
      progress: progress,
      baseStyle: base,
      fillStyle: fill,
    );
  }

  Widget _buildPlainView() {
    return SingleChildScrollView(
      controller: _scrollCtrl,
      padding: const EdgeInsets.all(24),
      child: Text(
        _vm.result!.plainLyrics ?? _vm.result!.syncedLyrics ?? '',
        style: TextStyle(
            fontSize: 15, height: 1.7, color: AppColors.textSecondary),
      ),
    );
  }
}
