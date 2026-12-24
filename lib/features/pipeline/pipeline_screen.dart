import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/i18n.dart';
import '../../widgets/dark_theme.dart';
import '../../features/audio_extractor/audio_extractor_screen.dart';
import '../../features/download/download_screen.dart';
import 'pipeline_viewmodel.dart';

class PipelinePage extends StatefulWidget {
  const PipelinePage({super.key});
  @override
  State<PipelinePage> createState() => _PipelinePageState();
}

class _PipelinePageState extends State<PipelinePage> with AutomaticKeepAliveClientMixin {
  late final PipelineViewModel _vm;
  final _musicScrollCtrl = ScrollController();
  final _podcastScrollCtrl = ScrollController();

  late List<String> _stepLabels;

  @override
  void initState() {
    super.initState();
    _rebuildStepLabels();
    I18N.instance.addListener(_rebuildStepLabels);
    _vm = PipelineViewModel();
    _vm.addListener(_onVm);
    _vm.onLogsFlushed = () {
      _autoScroll(_musicScrollCtrl);
      _autoScroll(_podcastScrollCtrl);
    };
    _vm.onCookieMessage = (msg) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
    };
  }

  void _onVm() {
    if (mounted) setState(() {});
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _vm.removeListener(_onVm);
    _vm.dispose();
    I18N.instance.removeListener(_rebuildStepLabels);
    _musicScrollCtrl.dispose();
    _podcastScrollCtrl.dispose();
    super.dispose();
  }


  void _rebuildStepLabels() {
    setState(() {
      _stepLabels = [
        t('pipeline.step_convert'),
        t('pipeline.step_scrape'),
        t('pipeline.step_prune'),
        t('pipeline.step_unsorted'),
        t('pipeline.step_metadata'),
        t('pipeline.step_lufs'),
        t('pipeline.step_rag'),
        t('pipeline.step_srt'),
      ];
    });
  }

  /// 安全取步驟名稱：stepIndex 超出範圍時回退（避免任何來源的越界炸掉整頁）。
  String _stepLabel(int i) =>
      (i >= 0 && i < _stepLabels.length) ? _stepLabels[i] : '—';

  void _autoScroll(ScrollController ctrl) {
    if (!ctrl.hasClients) return;
    final pos = ctrl.position;
    if (!pos.hasContentDimensions) return;
    // 使用者已往上翻看舊 log 時不硬拉到底；貼底才跟隨，且用 jumpTo
    // 避免數百個 animateTo 動畫疊加卡死 UI。
    if (pos.maxScrollExtent - pos.pixels > 200) return;
    try {
      // 貼齊列高再捲：直接 jumpTo 最大值時視窗頂端會落在半行，第一行看起來被切掉。
      const lineH = 20.8;
      const topPad = 10.0;
      final target = pos.maxScrollExtent;
      final snapped =
          topPad + ((target - topPad) / lineH).floor() * lineH;
      ctrl.jumpTo(snapped > 0 ? snapped : 0);
    } catch (_) {}
  }

  void _openExtractor() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => Scaffold(appBar: AppBar(title: const Text('音軌抽取')), body: const AudioExtractorPage()),
    ));
  }

  /// 訂閱管理入口：貼 RSS / YouTube 頻址（YT 頻道 → 逐字稿進 RAG）。
  /// 頁面本身無 Scaffold → 包一層給返回鍵。
  void _openDownload() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => Scaffold(
        appBar: AppBar(title: const Text('下載與訂閱', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
        body: const DownloadPage(),
      ),
    ));
  }

  Widget _buildLogPanel({
    required List<String> logs,
    required ScrollController scrollCtrl,
    required String title,
    required Color accentColor,
    bool empty = false,
    VoidCallback? onCopy,
  }) {
    return Expanded(
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(14),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 6),
              child: Row(children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                      color: accentColor, shape: BoxShape.circle),
                ),
                const SizedBox(width: 8),
                Text(title,
                    style: TextStyle(
                        color: AppColors.text,
                        fontSize: 13,
                        fontWeight: FontWeight.w600)),
                const Spacer(),
                if (onCopy != null && logs.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.copy_rounded, size: 14),
                    color: AppColors.textMuted,
                    tooltip: '複製日誌',
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 28, minHeight: 28),
                    onPressed: onCopy,
                  ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Divider(height: 1, color: AppColors.border),
            ),
            Expanded(
              child: logs.isEmpty
                  ? Center(
                      child: Text(empty ? '' : t('pipeline.log_placeholder'),
                          style: TextStyle(
                              color: AppColors.textMuted, fontSize: 12)))
                  : SelectionArea(
                      child: ListView.builder(
                      controller: scrollCtrl,
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                      itemCount: logs.length,
                      itemBuilder: (ctx, i) {
                        final line = logs[i];
                        Color color = AppColors.textSecondary;
                        FontWeight? weight;
                        if (line.contains('❌')) {
                          color = AppColors.error;
                        } else if (line.contains('✅') ||
                            line.contains('完成')) {
                          color = accentColor;
                        } else if (line.contains('---')) {
                          weight = FontWeight.w600;
                        }
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(line,
                              style: TextStyle(
                                  fontSize: 12,
                                  fontFamily: 'Consolas',
                                  color: color,
                                  fontWeight: weight,
                                  height: 1.4)),
                        );
                      },
                    )),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 下載用量預估（執行前先給數字，免得跑完才知道吃了多少流量）
          // ── 執行區（卡片）：預估量 + 主操作 + 工具列 + 執行中控制 ──
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_vm.traffic.isNotEmpty) ...[
                  Row(children: [
                    Icon(Icons.data_usage_rounded,
                        size: 16, color: AppColors.textMuted),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(_vm.traffic,
                          style: TextStyle(
                              fontSize: 11, color: AppColors.textSecondary)),
                    ),
                  ]),
                  SizedBox(height: 14),
                  Divider(height: 1, color: AppColors.border),
                  const SizedBox(height: 14),
                ],
                Row(children: [
                  Icon(
                      _vm.cookieValid
                          ? Icons.check_circle_rounded
                          : Icons.warning_amber_rounded,
                      size: 16,
                      color: _vm.cookieValid
                          ? AppColors.accent
                          : AppColors.warning),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(_vm.cookieStatusText,
                        style: TextStyle(
                            fontSize: 11,
                            color: AppColors.textSecondary)),
                  ),
                  if (!_vm.cookieValid)
                    TextButton(
                      onPressed: _vm.cookieRunning ? null : _vm.runCookieExport,
                      child: Text(_vm.cookieRunning ? '取得中…' : '取得 Cookie',
                          style: TextStyle(
                              fontSize: 12, color: AppColors.accent)),
                    ),
                ]),
                const SizedBox(height: 12),
                Row(children: [
                  _PButton(t('pipeline.run_all'), Icons.play_arrow_rounded,
                      () => _vm.run(), _vm.musicRunning, isPrimary: true),
                  const SizedBox(width: 10),
                  _PButton(t('pipeline.run_podcast'), Icons.podcasts,
                      _vm.runPodcast, _vm.podcastRunning),
                  const SizedBox(width: 10),
                  _PButton(t('pipeline.run_rag'), Icons.auto_awesome,
                      _vm.runRagOnly, _vm.ragRunning || _vm.musicRunning),
                ]),
                const SizedBox(height: 14),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  _PButton('補嵌封面', Icons.image_rounded, _vm.runArtwork,
                      _vm.artworkRunning || _vm.musicRunning),
                  _PButton('音軌抽取', Icons.audio_file_outlined,
                      _openExtractor, false),
                  _PButton('下載與訂閱', Icons.download_outlined,
                      _openDownload, false),
                  _PButton('取得 YouTube Cookie', Icons.cookie_outlined,
                      _vm.runCookieExport, _vm.cookieRunning),
                ]),
                if (_vm.artworkRunning || _vm.musicRunning || _vm.podcastRunning) ...[
                  SizedBox(height: 14),
                  Divider(height: 1, color: AppColors.border),
                  const SizedBox(height: 12),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    if (_vm.artworkRunning)
                      _PButton('取消補嵌封面', Icons.stop_rounded, () {
                        _vm.artworkState.cancel();
                        _vm.musicLog('正在取消補嵌封面…');
                        setState(() {});
                      }, false, color: AppColors.error),
                    if (_vm.musicRunning) ...[
                      _PButton(t('pipeline.pause'), Icons.pause_rounded, () {
                        _vm.musicState.pause();
                        _vm.musicLog('Pipeline 已暫停');
                        setState(() {});
                      }, false),
                      _PButton(t('pipeline.cancel'), Icons.stop_rounded, () {
                        _vm.musicState.cancel();
                        _vm.musicLog('正在取消 Pipeline…');
                        setState(() {});
                      }, false, color: AppColors.error),
                    ],
                    if (_vm.podcastRunning) ...[
                      _PButton('暫停 Podcast', Icons.pause_rounded, () {
                        _vm.podcastState.pause();
                        _vm.podcastLog('Podcast Pipeline 已暫停');
                        setState(() {});
                      }, false),
                      _PButton('取消 Podcast', Icons.stop_rounded, () {
                        _vm.podcastState.cancel();
                        _vm.podcastLog('正在取消 Podcast Pipeline…');
                        setState(() {});
                      }, false, color: AppColors.error),
                    ],
                  ]),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          AnimatedSize(duration: const Duration(milliseconds: 300), curve: Curves.easeOut,
            child: (_vm.musicRunning || _vm.musicProgress > 0 || _vm.podcastRunning || _vm.podcastProgress > 0 || _vm.ragRunning || _vm.ragProgress > 0 || _vm.artworkRunning || _vm.artworkProgress > 0)
                ? Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Column(children: [
                      if (_vm.artworkRunning || _vm.artworkProgress > 0) ...[
                        _progressRow('補嵌封面', _vm.artworkProgress,
                            AppColors.accent, _vm.artworkRunning),
                        const SizedBox(height: 10),
                      ],
                      if (_vm.musicRunning || _vm.musicProgress > 0) ...[
                        _progressRow(_stepLabel(_vm.musicStep), _vm.musicProgress,
                            AppColors.accent, _vm.musicRunning),
                        const SizedBox(height: 10),
                      ],
                      if (_vm.podcastRunning || _vm.podcastProgress > 0) ...[
                        _progressRow('Podcast', _vm.podcastProgress,
                            AppColors.accent, _vm.podcastRunning),
                        const SizedBox(height: 10),
                      ],
                      if (_vm.ragRunning || _vm.ragProgress > 0) ...[
                        _progressRow('RAG 向量索引', _vm.ragProgress,
                            AppColors.accent, _vm.ragRunning),
                      ],
                    ]),
                  )
                : const SizedBox.shrink(),
          ),
          if (_vm.musicRunning || _vm.musicProgress > 0) const SizedBox(height: 16),
          if (_vm.musicRunning || _vm.musicProgress > 0)
            Row(
              children: List.generate(_stepLabels.length, (i) {
                final active = i == _vm.musicStep && _vm.musicRunning;
                final done = i < _vm.musicStep;
                return Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Column(children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 300),
                        height: 5,
                        decoration: BoxDecoration(
                          color: done ? AppColors.accent : (active ? AppColors.accent.withValues(alpha: 0.6) : AppColors.surfaceLight),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(_stepLabels[i], textAlign: TextAlign.center, style: TextStyle(
                        color: done ? AppColors.accent : (active ? AppColors.text : AppColors.textMuted),
                        fontSize: 11, fontWeight: done || active ? FontWeight.w600 : FontWeight.normal,
                      )),
                    ]),
                  ),
                );
              }),
            ),
          const SizedBox(height: 12),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildLogPanel(
                  logs: _vm.musicLogs, scrollCtrl: _musicScrollCtrl,
                  title: '音樂 Pipeline', accentColor: AppColors.accent,
                  onCopy: _vm.musicLogs.isNotEmpty
                      ? () {
                          Clipboard.setData(
                              ClipboardData(text: _vm.musicLogs.join('\n')));
                          ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                  content: Text('已複製'),
                                  duration: Duration(seconds: 1)));
                        }
                      : null,
                ),
                const SizedBox(width: 12),
                _buildLogPanel(
                  logs: _vm.podcastLogs, scrollCtrl: _podcastScrollCtrl,
                  title: 'Podcast Pipeline', accentColor: AppColors.accent,
                  onCopy: _vm.podcastLogs.isNotEmpty
                      ? () {
                          Clipboard.setData(
                              ClipboardData(text: _vm.podcastLogs.join('\n')));
                          ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                  content: Text('已複製'),
                                  duration: Duration(seconds: 1)));
                        }
                      : null,
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }
}

/// 單列進度：標籤 + 百分比 + 細條（音樂/Podcast/RAG/補封面共用）。
  Widget _progressRow(String label, double value, Color color, bool running) {
    return Column(children: [
      Row(children: [
        Text(label,
            style: TextStyle(color: AppColors.textSecondary, fontSize: 12)),
        const SizedBox(width: 8),
        Text('${(value * 100).toStringAsFixed(0)}%',
            style: TextStyle(
                color: running ? color : AppColors.textMuted,
                fontSize: 12,
                fontWeight: FontWeight.w600)),
      ]),
      const SizedBox(height: 6),
      ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: LinearProgressIndicator(
          value: value, backgroundColor: AppColors.border,
          valueColor: AlwaysStoppedAnimation(color), minHeight: 6,
        ),
      ),
    ]);
  }

class _PButton extends StatelessWidget {
  final String label; final IconData icon; final VoidCallback onPressed;
  final bool disabled; final bool isPrimary; final Color? color;
  const _PButton(this.label, this.icon, this.onPressed, this.disabled,
      {this.isPrimary = false, this.color});

  @override
  Widget build(BuildContext context) {
    return ElevatedButton.icon(
      onPressed: disabled ? null : onPressed,
      icon: Icon(icon, size: 15),
      label: Text(label, style: const TextStyle(fontSize: 12)),
      style: ElevatedButton.styleFrom(
        backgroundColor: isPrimary
            ? AppColors.accent
            : (color != null ? Colors.transparent : AppColors.cardHover),
        foregroundColor:
            isPrimary ? AppColors.accentInk : (color ?? AppColors.text),
        side: color != null && !isPrimary
            ? BorderSide(color: color!.withValues(alpha: 0.65))
            : (isPrimary
                ? BorderSide.none
                : BorderSide(color: AppColors.border)),
        disabledBackgroundColor: AppColors.cardHover.withValues(alpha: 0.55),
        disabledForegroundColor: AppColors.textSecondary,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      ),
    );
  }
}
