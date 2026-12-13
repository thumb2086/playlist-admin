import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/config_service.dart';
import '../services/i18n.dart';
import '../services/chinese_converter.dart';
import '../services/rag_service.dart';
import '../services/artwork_embedder.dart';
import '../services/history_recorder.dart';
import '../services/log_manager.dart';
import '../services/traffic_estimator.dart';
import '../services/cookie_export.dart';
import '../services/youtube_service.dart';
import '../version.dart';
import '../pipeline/pipeline_orchestrator.dart';
import '../pipeline/podcast_pipeline.dart';
import '../models/pipeline_step.dart';
import '../widgets/dark_theme.dart';
import '../features/audio_extractor/audio_extractor_screen.dart';
import '../features/download/download_screen.dart';

class PipelinePage extends StatefulWidget {
  const PipelinePage({super.key});
  @override
  State<PipelinePage> createState() => _PipelinePageState();
}

class _PipelinePageState extends State<PipelinePage> with AutomaticKeepAliveClientMixin {
  final _musicLogs = <String>[];
  final _podcastLogs = <String>[];
  final _musicScrollCtrl = ScrollController();
  final _podcastScrollCtrl = ScrollController();
  PipelineState _musicState = PipelineState();
  PipelineState _podcastState = PipelineState();
  PipelineState _artworkState = PipelineState();
  bool _musicRunning = false;
  bool _podcastRunning = false;
  bool _ragRunning = false;
  bool _artworkRunning = false;
  double _musicProgress = 0;
  double _podcastProgress = 0;
  double _ragProgress = 0;
  double _artworkProgress = 0;
  int _musicStep = 0;
  String _traffic = '';
  bool _cookieRunning = false;
  int _cookieAuth = 0;
  String? _cookiePath;

  // ── Log 節流：pipeline 每秒幾十行 log，若每行都 setState + animateTo，
  // 兩條一起跑會直接塞爆主 thread。改為 300ms 批量 flush 一次。
  final _musicPending = <String>[];
  final _podcastPending = <String>[];
  Timer? _logFlushTimer;
  static const int _maxLogLines = 1500;
  DateTime _lastMusicProgress = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastPodcastProgress = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastRagProgress = DateTime.fromMillisecondsSinceEpoch(0);

  late List<String> _stepLabels;

  @override
  void initState() {
    super.initState();
    _rebuildStepLabels();
    I18N.instance.addListener(_rebuildStepLabels);
    _loadTraffic();
    _refreshCookieStatus();
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _logFlushTimer?.cancel();
    I18N.instance.removeListener(_rebuildStepLabels);
    _musicScrollCtrl.dispose();
    _podcastScrollCtrl.dispose();
    super.dispose();
  }

  /// 估算本次下載要用的網路量 / 磁碟（非同步，失敗就不顯示）。
  Future<void> _loadTraffic() async {
    try {
      final m = await TrafficEstimator.estimateMusic();
      final p = await TrafficEstimator.estimatePodcasts();
      final free = await TrafficEstimator.freeDiskBytes(
          ConfigService.instance.config.basePath);
      final total = m.bytes + p.bytes;
      var s = '預估下載：音樂缺 ${m.missing} 首 ${TrafficEstimator.fmt(m.bytes)}'
          ' · Podcast ${p.episodes} 集 ${TrafficEstimator.fmt(p.bytes)}'
          ' · 合計 ${TrafficEstimator.fmt(total)}';
      if (free >= 0) {
        final after = free - total;
        s += ' · 磁碟 ${TrafficEstimator.fmt(free)}'
            '${after < 0 ? '（⚠ 空間不足）' : ''}';
      }
      if (mounted) setState(() => _traffic = s);
    } catch (_) {}
  }

  bool get _cookieValid => _cookiePath != null && _cookieAuth >= 3;

  String get _cookieStatusText {
    if (_cookiePath == null) {
      return '尚未取得 YouTube cookie（音樂下載會跳過）';
    }
    if (_cookieAuth < 3) {
      return 'YouTube cookie 登入不足（$_cookieAuth/${CookieExport.authCookieCount}）';
    }
    return 'YouTube cookie 已就緒（$_cookieAuth/${CookieExport.authCookieCount}）';
  }

  void _refreshCookieStatus() {
    final diag = CookieExport.inspect(YoutubeService.cookiesPathForDiag);
    _cookiePath = diag.path;
    _cookieAuth = diag.auth;
    if (mounted) setState(() {});
  }

  /// 取得 YouTube cookie 流程：開專用 Chrome，使用者登入一次，
  /// 程式經 CDP 自動匯出到桌面並更新狀態列（之後免登入）。
  Future<void> _runCookieExport() async {
    if (_cookieRunning) return;
    setState(() => _cookieRunning = true);
    _musicLog('🍪 啟動 cookie 取得流程：將開專用 Chrome，請登入 Google…');
    try {
      final (ok, msg) = await CookieExport.interactiveExport(
        basePath: ConfigService.instance.config.basePath,
        onStatus: (s) => _musicLog('🍪 $s'),
      );
      _musicLog(ok ? '🍪 $msg' : '🍪 取得失敗：$msg');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(ok ? 'YouTube cookie 取得完成' : 'Cookie 取得失敗，見下方日誌'),
          duration: const Duration(seconds: 2),
        ));
      }
    } catch (e) {
      _musicLog('🍪 取得錯誤：$e');
    } finally {
      if (mounted) setState(() => _cookieRunning = false);
      _refreshCookieStatus();
    }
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

  void _musicLog(String msg) {
    _musicPending.add(msg);
    _scheduleLogFlush();
    // 同時寫檔：UI 只留 1500 行，檔案才是完整證據（含版本號開頭）。
    try { LogManager.instance.info('[music] $msg'); } catch (_) {}
  }

  void _podcastLog(String msg) {
    _podcastPending.add(msg);
    _scheduleLogFlush();
    try { LogManager.instance.info('[podcast] $msg'); } catch (_) {}
  }

  void _scheduleLogFlush() {
    if (_logFlushTimer?.isActive ?? false) return;
    _logFlushTimer = Timer(const Duration(milliseconds: 300), _flushLogs);
  }

  void _flushLogs() {
    if (!mounted) {
      _musicPending.clear();
      _podcastPending.clear();
      return;
    }
    setState(() {
      if (_musicPending.isNotEmpty) {
        _musicLogs.addAll(_musicPending);
        _musicPending.clear();
        if (_musicLogs.length > _maxLogLines) {
          _musicLogs.removeRange(0, _musicLogs.length - _maxLogLines);
        }
      }
      if (_podcastPending.isNotEmpty) {
        _podcastLogs.addAll(_podcastPending);
        _podcastPending.clear();
        if (_podcastLogs.length > _maxLogLines) {
          _podcastLogs.removeRange(0, _podcastLogs.length - _maxLogLines);
        }
      }
    });
    _autoScroll(_musicScrollCtrl);
    _autoScroll(_podcastScrollCtrl);
  }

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

  /// 進度條節流：250ms 最多一次 setState，完成時一定更新。
  bool _throttleProgress(DateTime last) {
    return DateTime.now().difference(last).inMilliseconds < 250;
  }

  Future<void> _run({int fromStep = 0, int? toStep}) async {
    if (_musicRunning) return;
    setState(() { _musicRunning = true; _musicProgress = 0; _musicStep = fromStep; });
    _musicState = PipelineState();
    _musicLog('${t('pipeline.starting')} (v$appVersion)');
    await Future<void>.delayed(const Duration(milliseconds: 50));

    try {
      try { await ChineseConverter.instance.load(); } catch (e) { _musicLog('注意: 中文轉換器載入失敗: $e'); }

      final orch = PipelineOrchestrator(
        config: ConfigService.instance.config,
        onLog: _musicLog,
        onProgress: (c, t, stepIdx) {
          final done = t <= 0 || c >= t;
          if (!done && _throttleProgress(_lastMusicProgress)) return;
          _lastMusicProgress = DateTime.now();
          try { if (mounted) setState(() { _musicProgress = t > 0 ? c / t : 0.0; _musicStep = stepIdx; }); } catch (_) {}
        },
        state: _musicState,
      );
      await orch.run(fromStep: fromStep, toStep: toStep);
      HistoryRecorder.record().ignore();
    } catch (e) {
      _musicLog('  ❌ Pipeline 執行錯誤: $e');
    } finally {
      _logFlushTimer?.cancel();
      _flushLogs();
      if (mounted) setState(() { _musicRunning = false; _musicProgress = 0; });
    }
  }

  void _openExtractor() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => Scaffold(appBar: AppBar(title: const Text('音軌抽取')), body: const AudioExtractorPage()),
    ));
  }

  /// 訂閱管理入口：貼 RSS / YouTube 頻道網址（YT 頻道 → 逐字稿進 RAG）。
  /// 頁面本身無 Scaffold → 包一層給返回鍵。
  void _openDownload() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => Scaffold(
        appBar: AppBar(title: const Text('下載與訂閱', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
        body: const DownloadPage(),
      ),
    ));
  }

  Future<void> _runRagOnly() async {
    if (_ragRunning || _musicRunning) return;
    setState(() { _ragRunning = true; _ragProgress = 0; });
    _podcastLog('RAG 索引更新啟動中…');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    try {
      final ragStart = DateTime.now();
      await RagService.instance.build((line) {
        _podcastLog(line);
        // Parse progress: [50/1668] 3.0% ...
        final match = RegExp(r'\[(\d+)/(\d+)\]\s+([\d.]+)%').firstMatch(line);
        if (match != null) {
          final pct = (double.tryParse(match.group(3) ?? '') ?? 0) / 100;
          final done = pct >= 1.0;
          if (!done && _throttleProgress(_lastRagProgress)) return;
          _lastRagProgress = DateTime.now();
          if (mounted) setState(() => _ragProgress = pct);
        }
      });
      final elapsed = DateTime.now().difference(ragStart).inMinutes;
      _podcastLog('RAG 完成 ($elapsed分)');
    } catch (e) {
      _podcastLog('  ❌ RAG 更新錯誤: $e');
    } finally {
      _logFlushTimer?.cancel();
      _flushLogs();
      if (mounted) setState(() { _ragRunning = false; _ragProgress = 0; });
    }
  }

  /// 全庫內嵌封面：有圖跳過，其餘從 Spotify 抓圖嵌入（冪等可重跑、可取消）。
  Future<void> _runArtwork() async {
    if (_artworkRunning || _musicRunning) return;
    setState(() => _artworkRunning = true);
    _artworkState = PipelineState();
    _musicLog('🖼️ 全庫內嵌封面啟動（有圖跳過，可取消，可重跑）…');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    try {
      int lastLogged = 0;
      final stats = await ArtworkEmbedder.instance.backfill(
        onProgress: (done, total, file) {
          if (mounted) {
            setState(() {
              _artworkProgress = total > 0 ? done / total : 0.0;
            });
          }
          // log 節流：每 100 首一行，否則 4600 行塞爆 1500 行 buffer。
          if (done - lastLogged >= 100 || done >= total) {
            lastLogged = done;
            _musicLog('  🖼️ [$done/$total] $file');
          }
        },
        isCancelled: () => _artworkState.isCancelled,
      );
      _musicLog('  🖼️ 完成：共 ${stats['total']} 首，'
          '已嵌 ${stats['embedded']}，已有圖跳過 ${stats['skipped']}，'
          '無封面 ${stats['noCover']}，失敗 ${stats['failed']}');
    } catch (e) {
      _musicLog('  ❌ 內嵌封面錯誤: $e');
    } finally {
      _logFlushTimer?.cancel();
      _flushLogs();
      if (mounted) {
        setState(() {
          _artworkRunning = false;
          _artworkProgress = 0;
        });
      }
    }
  }

  Future<void> _runPodcast() async {
    if (_podcastRunning) return;
    setState(() { _podcastRunning = true; _podcastProgress = 0; });
    _podcastState = PipelineState();
    _podcastLog('Podcast Pipeline 啟動中… (v$appVersion)');
    await Future<void>.delayed(const Duration(milliseconds: 50));

    try {
      try { await ChineseConverter.instance.load(); } catch (e) { _podcastLog('注意: 中文轉換器載入失敗: $e'); }

      final pipeline = PodcastPipeline(
        onLog: _podcastLog,
        onProgress: (c, t, stepIdx) {
          final done = t <= 0 || c >= t;
          if (!done && _throttleProgress(_lastPodcastProgress)) return;
          _lastPodcastProgress = DateTime.now();
          try { if (mounted) setState(() { _podcastProgress = t > 0 ? c / t : 0.0; }); } catch (_) {}
        },
        state: _podcastState,
      );
      await pipeline.run();
    } catch (e) {
      _podcastLog('  ❌ Podcast Pipeline 錯誤: $e');
    } finally {
      _logFlushTimer?.cancel();
      _flushLogs();
      if (mounted) setState(() { _podcastRunning = false; _podcastProgress = 0; });
    }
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
                if (_traffic.isNotEmpty) ...[
                  Row(children: [
                    Icon(Icons.data_usage_rounded,
                        size: 16, color: AppColors.textMuted),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(_traffic,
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
                      _cookieValid
                          ? Icons.check_circle_rounded
                          : Icons.warning_amber_rounded,
                      size: 16,
                      color: _cookieValid
                          ? AppColors.accent
                          : AppColors.warning),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(_cookieStatusText,
                        style: TextStyle(
                            fontSize: 11,
                            color: AppColors.textSecondary)),
                  ),
                  if (!_cookieValid)
                    TextButton(
                      onPressed: _cookieRunning ? null : _runCookieExport,
                      child: Text(_cookieRunning ? '取得中…' : '取得 Cookie',
                          style: TextStyle(
                              fontSize: 12, color: AppColors.accent)),
                    ),
                ]),
                const SizedBox(height: 12),
                Row(children: [
                  _PButton(t('pipeline.run_all'), Icons.play_arrow_rounded,
                      () => _run(), _musicRunning, isPrimary: true),
                  const SizedBox(width: 10),
                  _PButton(t('pipeline.run_podcast'), Icons.podcasts,
                      _runPodcast, _podcastRunning),
                  const SizedBox(width: 10),
                  _PButton(t('pipeline.run_rag'), Icons.auto_awesome,
                      _runRagOnly, _ragRunning || _musicRunning),
                ]),
                const SizedBox(height: 14),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  _PButton('補嵌封面', Icons.image_rounded, _runArtwork,
                      _artworkRunning || _musicRunning),
                  _PButton('音軌抽取', Icons.audio_file_outlined,
                      _openExtractor, false),
                  _PButton('下載與訂閱', Icons.download_outlined,
                      _openDownload, false),
                  _PButton('取得 YouTube Cookie', Icons.cookie_outlined,
                      _runCookieExport, _cookieRunning),
                ]),
                if (_artworkRunning || _musicRunning || _podcastRunning) ...[
                  SizedBox(height: 14),
                  Divider(height: 1, color: AppColors.border),
                  const SizedBox(height: 12),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    if (_artworkRunning)
                      _PButton('取消補嵌封面', Icons.stop_rounded, () {
                        _artworkState.cancel();
                        _musicLog('正在取消補嵌封面…');
                        setState(() {});
                      }, false, color: AppColors.error),
                    if (_musicRunning) ...[
                      _PButton(t('pipeline.pause'), Icons.pause_rounded, () {
                        _musicState.pause();
                        _musicLog('Pipeline 已暫停');
                        setState(() {});
                      }, false),
                      _PButton(t('pipeline.cancel'), Icons.stop_rounded, () {
                        _musicState.cancel();
                        _musicLog('正在取消 Pipeline…');
                        setState(() {});
                      }, false, color: AppColors.error),
                    ],
                    if (_podcastRunning) ...[
                      _PButton('暫停 Podcast', Icons.pause_rounded, () {
                        _podcastState.pause();
                        _podcastLog('Podcast Pipeline 已暫停');
                        setState(() {});
                      }, false),
                      _PButton('取消 Podcast', Icons.stop_rounded, () {
                        _podcastState.cancel();
                        _podcastLog('正在取消 Podcast Pipeline…');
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
            child: (_musicRunning || _musicProgress > 0 || _podcastRunning || _podcastProgress > 0 || _ragRunning || _ragProgress > 0 || _artworkRunning || _artworkProgress > 0)
                ? Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Column(children: [
                      if (_artworkRunning || _artworkProgress > 0) ...[
                        _progressRow('補嵌封面', _artworkProgress,
                            AppColors.accent, _artworkRunning),
                        const SizedBox(height: 10),
                      ],
                      if (_musicRunning || _musicProgress > 0) ...[
                        _progressRow(_stepLabel(_musicStep), _musicProgress,
                            AppColors.accent, _musicRunning),
                        const SizedBox(height: 10),
                      ],
                      if (_podcastRunning || _podcastProgress > 0) ...[
                        _progressRow('Podcast', _podcastProgress,
                            AppColors.accent, _podcastRunning),
                        const SizedBox(height: 10),
                      ],
                      if (_ragRunning || _ragProgress > 0) ...[
                        _progressRow('RAG 向量索引', _ragProgress,
                            AppColors.accent, _ragRunning),
                      ],
                    ]),
                  )
                : const SizedBox.shrink(),
          ),
          if (_musicRunning || _musicProgress > 0) const SizedBox(height: 16),
          if (_musicRunning || _musicProgress > 0)
            Row(
              children: List.generate(_stepLabels.length, (i) {
                final active = i == _musicStep && _musicRunning;
                final done = i < _musicStep;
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
                  logs: _musicLogs, scrollCtrl: _musicScrollCtrl,
                  title: '音樂 Pipeline', accentColor: AppColors.accent,
                  onCopy: _musicLogs.isNotEmpty
                      ? () {
                          Clipboard.setData(
                              ClipboardData(text: _musicLogs.join('\n')));
                          ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                  content: Text('已複製'),
                                  duration: Duration(seconds: 1)));
                        }
                      : null,
                ),
                const SizedBox(width: 12),
                _buildLogPanel(
                  logs: _podcastLogs, scrollCtrl: _podcastScrollCtrl,
                  title: 'Podcast Pipeline', accentColor: AppColors.accent,
                  onCopy: _podcastLogs.isNotEmpty
                      ? () {
                          Clipboard.setData(
                              ClipboardData(text: _podcastLogs.join('\n')));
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
            isPrimary ? Colors.black : (color ?? AppColors.text),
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
