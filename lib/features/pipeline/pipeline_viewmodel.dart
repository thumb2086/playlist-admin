import 'dart:async';

import 'package:flutter/foundation.dart';
import '../../models/pipeline_step.dart';
import '../../pipeline/podcast_pipeline.dart';
import '../../pipeline/pipeline_orchestrator.dart';
import '../../services/artwork_embedder.dart';
import '../../services/chinese_converter.dart';
import '../../services/config_service.dart';
import '../../services/cookie_export.dart';
import '../../services/engine_api.dart';
import '../../services/history_recorder.dart';
import '../../services/sync_server.dart';
import '../../services/i18n.dart';
import '../../services/log_manager.dart';
import '../../services/rag_service.dart';
import '../../services/traffic_estimator.dart';
import '../../services/youtube_service.dart';
import '../../version.dart';

/// Pipeline 頁狀態（Phase 4）：音樂/Podcast/RAG/封面四路執行狀態與日誌節流、
/// 流量預估、cookie 取得流程。日誌捲動經 onLogsFlushed 回呼交還 Screen
/// （ScrollController 歸 Screen）；cookie 完成 SnackBar 經 onCookieMessage。
/// 注意：dispose 只停 log flush 定時器，不取消進行中的 pipeline 作業
/// （與舊 State 行為一致：長跑迴圈以 mounted 守衛，搬入後改 _disposed 守衛）。
class PipelineViewModel extends ChangeNotifier {
  PipelineViewModel() {
    _loadTraffic();
    _refreshCookieStatus();
  }

  final List<String> musicLogs = <String>[];
  final List<String> podcastLogs = <String>[];
  PipelineState musicState = PipelineState();
  PipelineState podcastState = PipelineState();
  PipelineState artworkState = PipelineState();
  bool musicRunning = false;
  bool podcastRunning = false;
  bool ragRunning = false;
  bool artworkRunning = false;
  double musicProgress = 0;
  double podcastProgress = 0;
  double ragProgress = 0;
  double artworkProgress = 0;
  int musicStep = 0;
  String traffic = '';
  bool cookieRunning = false;
  int cookieAuth = 0;
  String? cookiePath;

  // ── Log 節流：pipeline 每秒幾十行 log，若每行都 setState + animateTo，
  // 兩條一起跑會直接塞爆主 thread。改為 300ms 批量 flush 一次。
  final _musicPending = <String>[];
  final _podcastPending = <String>[];
  Timer? _logFlushTimer;
  static const int _maxLogLines = 1500;
  DateTime _lastMusicProgress = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastPodcastProgress = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastRagProgress = DateTime.fromMillisecondsSinceEpoch(0);
  bool _disposed = false;

  /// 日誌 flush 後通知 Screen 捲動（ScrollController 歸 Screen）。
  void Function()? onLogsFlushed;

  /// cookie 流程完成/失敗訊息（由 Screen 顯示 SnackBar）。
  void Function(String msg)? onCookieMessage;

  bool get cookieValid => cookiePath != null && cookieAuth >= 3;

  String get cookieStatusText {
    if (cookiePath == null) {
      return '尚未取得 YouTube cookie（音樂下載會跳過）';
    }
    if (cookieAuth < 3) {
      return 'YouTube cookie 登入不足（$cookieAuth/${CookieExport.authCookieCount}）';
    }
    return 'YouTube cookie 已就緒（$cookieAuth/${CookieExport.authCookieCount}）';
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _logFlushTimer?.cancel();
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
      if (!_disposed) {
        traffic = s;
        _notify();
      }
    } catch (_) {}
  }

  void _refreshCookieStatus() {
    final diag = CookieExport.inspect(YoutubeService.cookiesPathForDiag);
    cookiePath = diag.path;
    cookieAuth = diag.auth;
    _notify();
  }

  /// 取得 YouTube cookie 流程：開專用 Chrome，使用者登入一次，
  /// 程式經 CDP 自動匯出到桌面並更新狀態列（之後免登入）。
  Future<void> runCookieExport() async {
    if (cookieRunning) return;
    cookieRunning = true;
    _notify();
    musicLog('🍪 啟動 cookie 取得流程：將開專用 Chrome，請登入 Google…');
    try {
      final (ok, msg) = await CookieExport.interactiveExport(
        basePath: ConfigService.instance.config.basePath,
        onStatus: (s) => musicLog('🍪 $s'),
      );
      musicLog(ok ? '🍪 $msg' : '🍪 取得失敗：$msg');
      if (!_disposed) {
        onCookieMessage?.call(ok ? 'YouTube cookie 取得完成' : 'Cookie 取得失敗，見下方日誌');
      }
    } catch (e) {
      musicLog('🍪 取得錯誤：$e');
    } finally {
      if (!_disposed) {
        cookieRunning = false;
        _notify();
      }
      _refreshCookieStatus();
    }
  }

  void musicLog(String msg) {
    _musicPending.add(msg);
    // 鏡像：GUI 本機執行時讓 TUI/CLI 看到同一份日誌（非 busy 時鏡像自動忽略）。
    ControlApi.instance.mirrorPublish('music', log: msg);
    _scheduleLogFlush();
    // 同時寫檔：UI 只留 1500 行，檔案才是完整證據（含版本號開頭）。
    try { LogManager.instance.info('[music] $msg'); } catch (_) {}
  }

  void podcastLog(String msg) {
    _podcastPending.add(msg);
    ControlApi.instance.mirrorPublish('podcast', log: msg);
    _scheduleLogFlush();
    try { LogManager.instance.info('[podcast] $msg'); } catch (_) {}
  }

  void _scheduleLogFlush() {
    if (_logFlushTimer?.isActive ?? false) return;
    _logFlushTimer = Timer(const Duration(milliseconds: 300), _flushLogs);
  }

  void _flushLogs() {
    if (_disposed) {
      _musicPending.clear();
      _podcastPending.clear();
      return;
    }
    if (_musicPending.isNotEmpty) {
      musicLogs.addAll(_musicPending);
      _musicPending.clear();
      if (musicLogs.length > _maxLogLines) {
        musicLogs.removeRange(0, musicLogs.length - _maxLogLines);
      }
    }
    if (_podcastPending.isNotEmpty) {
      podcastLogs.addAll(_podcastPending);
      _podcastPending.clear();
      if (podcastLogs.length > _maxLogLines) {
        podcastLogs.removeRange(0, podcastLogs.length - _maxLogLines);
      }
    }
    _notify();
    onLogsFlushed?.call();
  }

  /// 進度條節流：250ms 最多一次 notify，完成時一定更新。
  bool _throttleProgress(DateTime last) {
    return DateTime.now().difference(last).inMilliseconds < 250;
  }

  /// 外部引擎（不是本 GUI 自己的控制伺服器）的埠號；沒有回 null。
  /// 有引擎在跑時 GUI 當客戶端轉發，讓 GUI/CLI/TUI 操作同一份狀態（M3）。
  Future<int?> _externalEnginePort() async {
    final port = await ControlClient.probe();
    if (port == null) return null;
    final own = SyncServer.instance.isControlRunning
        ? SyncServer.instance.controlPort
        : 0;
    return port == own ? null : port;
  }

  /// 把工作交給外部引擎並輪詢日誌/進度；取消按鈕（state.cancel）會轉發
  /// /control/pipeline/cancel。暫停按鈕在引擎模式下不支援（引擎沒有 pause）。
  Future<void> _runOnEngine(
    int port,
    String target,
    PipelineState localState,
    void Function(String) log,
    void Function(double) onProgress,
  ) async {
    final start = await ControlClient.call(
        port, 'POST', '/control/pipeline/start', {'target': target});
    if (start.status == 409) {
      log('引擎已有管線在執行（用 GUI/CLI status 查看進度）');
      return;
    }
    if (start.status != 200) {
      log('引擎拒絕啟動（HTTP ${start.status}）');
      return;
    }
    log('已交給引擎執行（127.0.0.1:$port），即時同步日誌如下…');
    var printed = 0;
    var cancelSent = false;
    while (true) {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (localState.isCancelled && !cancelSent) {
        cancelSent = true;
        await ControlClient.call(port, 'POST', '/control/pipeline/cancel', {});
        log('已送出取消（引擎會停止管線）');
      }
      final st = await ControlClient.call(
          port, 'GET', '/control/pipeline/status?from=$printed');
      if (st.status != 200 || st.body == null) {
        log('與引擎失聯（HTTP ${st.status}），停止同步。');
        return;
      }
      final logs = (st.body!['log'] as List?)?.cast<String>() ?? const <String>[];
      for (final l in logs) {
        log(l);
      }
      printed += logs.length;
      onProgress((st.body!['progress'] as num? ?? 0).toDouble());
      if (st.body!['running'] != true) {
        log('引擎管線結束。');
        return;
      }
    }
  }

  Future<void> run({int fromStep = 0, int? toStep}) async {
    if (musicRunning) return;
    // M3：外部引擎在跑就當客戶端（自己的控制伺服器不算）。
    final extPort = await _externalEnginePort();
    if (extPort != null) {
      musicRunning = true;
      musicProgress = 0;
      musicState = PipelineState();
      _notify();
      try {
        await _runOnEngine(extPort, 'music', musicState, musicLog, (p) {
          musicProgress = p;
          if (!_disposed) _notify();
        });
      } finally {
        _flushLogs();
        if (!_disposed) {
          musicRunning = false;
          musicProgress = 0;
          _notify();
        }
      }
      return;
    }
    musicRunning = true;
    musicProgress = 0;
    musicStep = fromStep;
    _notify();
    musicState = PipelineState();
    ControlApi.instance.mirrorPublish('music', busy: true);
    musicLog('${t('pipeline.starting')} (v$appVersion)');
    await Future<void>.delayed(const Duration(milliseconds: 50));

    try {
      try { await ChineseConverter.instance.load(); } catch (e) { musicLog('注意: 中文轉換器載入失敗: $e'); }

      final orch = PipelineOrchestrator(
        config: ConfigService.instance.config,
        onLog: musicLog,
        onProgress: (c, t, stepIdx) {
          final done = t <= 0 || c >= t;
          if (!done && _throttleProgress(_lastMusicProgress)) return;
          _lastMusicProgress = DateTime.now();
          try {
            if (!_disposed) {
              musicProgress = t > 0 ? c / t : 0.0;
              musicStep = stepIdx;
              ControlApi.instance
                  .mirrorPublish('music', progress: musicProgress);
              _notify();
            }
          } catch (_) {}
        },
        state: musicState,
      );
      await orch.run(fromStep: fromStep, toStep: toStep);
      HistoryRecorder.record().ignore();
    } catch (e) {
      musicLog('  ❌ Pipeline 執行錯誤: $e');
    } finally {
      _logFlushTimer?.cancel();
      _flushLogs();
      ControlApi.instance.mirrorPublish('music', busy: false);
      if (!_disposed) {
        musicRunning = false;
        musicProgress = 0;
        _notify();
      }
    }
  }

  Future<void> runRagOnly() async {
    if (ragRunning || musicRunning) return;
    ragRunning = true;
    ragProgress = 0;
    _notify();
    podcastLog('RAG 索引更新啟動中…');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    try {
      final ragStart = DateTime.now();
      await RagService.instance.build((line) {
        podcastLog(line);
        // Parse progress: [50/1668] 3.0% ...
        final match = RegExp(r'\[(\d+)/(\d+)\]\s+([\d.]+)%').firstMatch(line);
        if (match != null) {
          final pct = (double.tryParse(match.group(3) ?? '') ?? 0) / 100;
          final done = pct >= 1.0;
          if (!done && _throttleProgress(_lastRagProgress)) return;
          _lastRagProgress = DateTime.now();
          if (!_disposed) {
            ragProgress = pct;
            _notify();
          }
        }
      });
      final elapsed = DateTime.now().difference(ragStart).inMinutes;
      podcastLog('RAG 完成 ($elapsed分)');
    } catch (e) {
      podcastLog('  ❌ RAG 更新錯誤: $e');
    } finally {
      _logFlushTimer?.cancel();
      _flushLogs();
      if (!_disposed) {
        ragRunning = false;
        ragProgress = 0;
        _notify();
      }
    }
  }

  /// 全庫內嵌封面：有圖跳過，其餘從 Spotify 抓圖嵌入（冪等可重跑、可取消）。
  Future<void> runArtwork() async {
    if (artworkRunning || musicRunning) return;
    artworkRunning = true;
    _notify();
    artworkState = PipelineState();
    musicLog('🖼️ 全庫內嵌封面啟動（有圖跳過，可取消，可重跑）…');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    try {
      int lastLogged = 0;
      final stats = await ArtworkEmbedder.instance.backfill(
        onProgress: (done, total, file) {
          if (!_disposed) {
            artworkProgress = total > 0 ? done / total : 0.0;
            _notify();
          }
          // log 節流：每 100 首一行，否則 4600 行塞爆 1500 行 buffer。
          if (done - lastLogged >= 100 || done >= total) {
            lastLogged = done;
            musicLog('  🖼️ [$done/$total] $file');
          }
        },
        isCancelled: () => artworkState.isCancelled,
      );
      musicLog('  🖼️ 完成：共 ${stats['total']} 首，'
          '已嵌 ${stats['embedded']}，已有圖跳過 ${stats['skipped']}，'
          '無封面 ${stats['noCover']}，失敗 ${stats['failed']}');
    } catch (e) {
      musicLog('  ❌ 內嵌封面錯誤: $e');
    } finally {
      _logFlushTimer?.cancel();
      _flushLogs();
      if (!_disposed) {
        artworkRunning = false;
        artworkProgress = 0;
        _notify();
      }
    }
  }

  Future<void> runPodcast() async {
    if (podcastRunning) return;
    // M3：外部引擎在跑就當客戶端。
    final extPort = await _externalEnginePort();
    if (extPort != null) {
      podcastRunning = true;
      podcastProgress = 0;
      podcastState = PipelineState();
      _notify();
      try {
        await _runOnEngine(extPort, 'podcast', podcastState, podcastLog, (p) {
          podcastProgress = p;
          if (!_disposed) _notify();
        });
      } finally {
        _flushLogs();
        if (!_disposed) {
          podcastRunning = false;
          podcastProgress = 0;
          _notify();
        }
      }
      return;
    }
    podcastRunning = true;
    podcastProgress = 0;
    _notify();
    podcastState = PipelineState();
    ControlApi.instance.mirrorPublish('podcast', busy: true);
    podcastLog('Podcast Pipeline 啟動中… (v$appVersion)');
    await Future<void>.delayed(const Duration(milliseconds: 50));

    try {
      try { await ChineseConverter.instance.load(); } catch (e) { podcastLog('注意: 中文轉換器載入失敗: $e'); }

      final pipeline = PodcastPipeline(
        onLog: podcastLog,
        onProgress: (c, t, stepIdx) {
          final done = t <= 0 || c >= t;
          if (!done && _throttleProgress(_lastPodcastProgress)) return;
          _lastPodcastProgress = DateTime.now();
          try {
            if (!_disposed) {
              podcastProgress = t > 0 ? c / t : 0.0;
              ControlApi.instance
                  .mirrorPublish('podcast', progress: podcastProgress);
              _notify();
            }
          } catch (_) {}
        },
        state: podcastState,
      );
      await pipeline.run();
    } catch (e) {
      podcastLog('  ❌ Podcast Pipeline 錯誤: $e');
    } finally {
      _logFlushTimer?.cancel();
      _flushLogs();
      ControlApi.instance.mirrorPublish('podcast', busy: false);
      if (!_disposed) {
        podcastRunning = false;
        podcastProgress = 0;
        _notify();
      }
    }
  }
}
