// 引擎 API（M1 前後端分離）：唯一狀態持有者的控制面。
//
// 誰在用：
// - GUI（SyncServer 內嵌）開啟手機同步時順便開一個 loopback 控制伺服器；
// - `playlist-admin engine` 常駐引擎（GUI 關閉時也能持有同一組 API）；
// - CLI/TUI 透過 ControlClient 探測並轉發命令（pipeline、podcast、status）；
// - MCP server（mcp/index.js）也是打這組端點。
//
// 安全：只綁 127.0.0.1（loopback），不經隧道、不對區網開放；
// 驗證與同步伺服器共用 syncServerToken（x-sync-token 標頭或 ?token=）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../models/pipeline_step.dart';
import '../pipeline/pipeline_orchestrator.dart';
import '../pipeline/podcast_pipeline.dart';
import 'audio_exts.dart';
import 'config_service.dart';
import 'lyrics_service.dart';
import 'player_controller.dart';
import 'playlist_parser.dart';
import 'podcast_service.dart';

/// 控制埠起點：與 GUI 內建控制伺服器同一段（15488..15495）。
const int controlPortBase = 15488;

/// 控制面 HTTP 路由：GUI 與引擎共用同一份實作。
class ControlApi {
  static final ControlApi instance = ControlApi._();
  ControlApi._();

  // Pipeline 遠端執行狀態：單工作閘 + 日誌環形緩衝。
  bool _pipeBusy = false;
  String _pipeTarget = '';
  double _pipeProgress = 0;
  PipelineState? _pipeState;
  final List<String> _pipeLog = [];
  int _pipeLogDropped = 0; // 被環形緩衝丟掉的行數（給增量讀取對齊用）

  // GUI 本機執行的管線鏡像：TUI/CLI 經 pipeline/status 看到與 GUI 相同進度。
  // key：'music' | 'podcast'。日誌只在該路 busy 時收（避免雜訊）。
  static final Map<String, bool> _mirrorBusy = {
    'music': false,
    'podcast': false,
  };
  static final Map<String, double> _mirrorProgress = {'music': 0, 'podcast': 0};
  static final Map<String, List<String>> _mirrorLog = {
    'music': <String>[],
    'podcast': <String>[],
  };
  static final Map<String, int> _mirrorDropped = {'music': 0, 'podcast': 0};

  /// GUI 本機管線發布進度／日誌（PipelineViewModel 呼叫；引擎不經此路）。
  void mirrorPublish(String kind,
      {bool? busy, double? progress, String? log}) {
    if (busy != null) _mirrorBusy[kind] = busy;
    if (progress != null) _mirrorProgress[kind] = progress.clamp(0.0, 1.0);
    if (log != null && _mirrorBusy[kind] == true) {
      final buf = _mirrorLog[kind]!;
      buf.add(log);
      if (buf.length > 200) {
        final drop = buf.length - 200;
        buf.removeRange(0, drop);
        _mirrorDropped[kind] = _mirrorDropped[kind]! + drop;
      }
    }
  }

  /// 確保 Token 存在（MCP/CLI 都從 config.json 讀同一組）。
  static Future<void> ensureToken() async {
    final cfg = ConfigService.instance.config;
    if (cfg.syncServerToken.isNotEmpty) return;
    cfg.syncServerToken = base64UrlEncode(
            List<int>.generate(32, (_) => Random.secure().nextInt(256)))
        .replaceAll('=', '');
    await ConfigService.instance.save();
  }

  Future<void> handle(HttpRequest req) async {
    try {
      final segs = req.uri.pathSegments;
      final cfgToken = ConfigService.instance.config.syncServerToken;
      if (cfgToken.isNotEmpty) {
        final given = req.headers.value('x-sync-token') ??
            req.uri.queryParameters['token'] ??
            '';
        if (given != cfgToken) {
          await _replyJson(req, {'error': 'unauthorized'}, status: 401);
          return;
        }
      }
      if (segs.isEmpty || segs[0] != 'control') {
        await _replyJson(req, {'error': 'not found'}, status: 404);
        return;
      }
      final action = segs.length > 1 ? segs[1] : '';
      PlayerController? pc;
      try {
        pc = PlayerController.instance;
      } catch (_) {
        pc = null;
      }
      final c = pc;
      switch (action) {
        case 'state':
          await _replyJson(req, _controlState(c));
        case 'play':
          if (c == null) {
            await _replyJson(req, {'error': '播放器未就緒'}, status: 500);
            return;
          }
          final b = await _readJsonBody(req);
          final q = (b['query'] as String? ?? '').trim();
          if (q.isEmpty) {
            await _replyJson(req, {'error': 'query 必填'}, status: 400);
            return;
          }
          unawaited(c.play(q));
          await _replyJson(req, {'ok': true, 'query': q});
        case 'play-playlist':
          if (c == null) {
            await _replyJson(req, {'error': '播放器未就緒'}, status: 500);
            return;
          }
          final b = await _readJsonBody(req);
          final name = (b['name'] as String? ?? '').trim();
          final startIndex = (b['index'] as num?)?.toInt() ?? 0;
          if (name.isEmpty ||
              name.contains('..') ||
              name.contains('/') ||
              name.contains('\\')) {
            await _replyJson(req, {'error': 'name 不合法'}, status: 400);
            return;
          }
          final items = PlaylistParser.loadLocalItems(
              ConfigService.instance.config.playlistsPath, name);
          if (items.isEmpty) {
            await _replyJson(
                req, {'error': '找不到歌單或歌單是空的'}, status: 404);
            return;
          }
          if (startIndex < 0 || startIndex >= items.length) {
            await _replyJson(req, {'error': 'index 超出範圍'}, status: 400);
            return;
          }
          c.setQueue(items.map((i) => i.audioQuery).toList(),
              titles: items.map((i) => i.name).toList(),
              startIndex: startIndex,
              items: items);
          unawaited(c.playItem(items[startIndex]));
          await _replyJson(req, {
            'ok': true,
            'name': name,
            'tracks': items.length,
            'index': startIndex,
          });
        case 'pause':
          if (c == null) {
            await _replyJson(req, {'error': '播放器未就緒'}, status: 500);
            return;
          }
          await c.pause();
          await _replyJson(req, {'ok': true});
        case 'resume':
          if (c == null) {
            await _replyJson(req, {'error': '播放器未就緒'}, status: 500);
            return;
          }
          await c.resume();
          await _replyJson(req, {'ok': true});
        case 'stop':
          if (c == null) {
            await _replyJson(req, {'error': '播放器未就緒'}, status: 500);
            return;
          }
          await c.stop();
          await _replyJson(req, {'ok': true});
        case 'next':
          if (c == null) {
            await _replyJson(req, {'error': '播放器未就緒'}, status: 500);
            return;
          }
          c.next();
          await _replyJson(req, {'ok': true});
        case 'previous':
          if (c == null) {
            await _replyJson(req, {'error': '播放器未就緒'}, status: 500);
            return;
          }
          c.previous();
          await _replyJson(req, {'ok': true});
        case 'seek':
          if (c == null) {
            await _replyJson(req, {'error': '播放器未就緒'}, status: 500);
            return;
          }
          final b = await _readJsonBody(req);
          final sec = (b['positionSec'] as num?)?.toDouble() ?? 0;
          await c.seek(Duration(milliseconds: (sec * 1000).round()));
          await _replyJson(req, {'ok': true});
        case 'volume':
          if (c == null) {
            await _replyJson(req, {'error': '播放器未就緒'}, status: 500);
            return;
          }
          final b = await _readJsonBody(req);
          final v = (b['value'] as num?)?.toDouble();
          if (v == null || v < 0 || v > 1) {
            await _replyJson(
                req, {'error': 'value 必填且在 0..1'}, status: 400);
            return;
          }
          await c.setVolume(v);
          await _replyJson(req, {'ok': true, 'volume': v});
        case 'queue':
          if (c == null) {
            await _replyJson(req, {'error': '播放器未就緒'}, status: 500);
            return;
          }
          await _replyJson(req, {
            'index': c.index,
            'titles': c.queueTitles,
          });
        case 'search':
          final q =
              (req.uri.queryParameters['q'] ?? '').trim().toLowerCase();
          if (q.isEmpty) {
            await _replyJson(req, {'error': 'q 必填'}, status: 400);
            return;
          }
          final cfg = ConfigService.instance.config;
          final tracks = <Map<String, dynamic>>[];
          try {
            final dir = Directory(cfg.musicPath);
            if (await dir.exists()) {
              await for (final f
                  in dir.list(recursive: true, followLinks: false)) {
                if (f is! File || !isAudioFile(f.path)) continue;
                final stem = f.uri.pathSegments.last
                    .replaceAll(RegExp(r'\.\w+$'), '');
                if (!stem.toLowerCase().contains(q)) continue;
                final parts = stem.split(' - ');
                tracks.add({
                  'title': parts.first,
                  'artist':
                      parts.length > 1 ? parts.sublist(1).join(' - ') : '',
                  'path': f.path,
                });
                if (tracks.length >= 50) break;
              }
            }
          } catch (_) {}
          final names = <String>{};
          try {
            final pdir = Directory(cfg.playlistsPath);
            if (await pdir.exists()) {
              await for (final f in pdir.list(followLinks: false)) {
                if (f is! File) continue;
                final fname = f.uri.pathSegments.last;
                if (!fname.toLowerCase().endsWith('.m3u8')) continue;
                final pname = fname.replaceAll(
                    RegExp(r'\.m3u8$', caseSensitive: false), '');
                if (pname.toLowerCase().contains(q)) names.add(pname);
              }
            }
          } catch (_) {}
          for (final n in cfg.urlNames.values) {
            if (n.toLowerCase().contains(q)) names.add(n);
          }
          await _replyJson(
              req, {'tracks': tracks, 'playlists': names.toList()});
        case 'lyrics':
          final title = (req.uri.queryParameters['title'] ?? '').trim();
          final artist = (req.uri.queryParameters['artist'] ?? '').trim();
          if (title.isEmpty) {
            await _replyJson(req, {'error': 'title 必填'}, status: 400);
            return;
          }
          final r = await LyricsService.instance
              .fetch(artist, title, interactive: false);
          await _replyJson(req, {
            'found': r != null && r.hasAny,
            'syncedLyrics': r?.syncedLyrics,
            'plainLyrics': r?.plainLyrics,
          });
        case 'podcasts':
          final sub = segs.length > 2 ? segs[2] : '';
          if (sub == 'search') {
            final q = (req.uri.queryParameters['q'] ?? '').trim();
            if (q.isEmpty) {
              await _replyJson(req, {'error': 'q 必填'}, status: 400);
              return;
            }
            final results = await PodcastService.instance.searchPodcasts(q);
            await _replyJson(req, {
              'results': [
                for (final r0 in results)
                  {
                    'title': r0.title,
                    'author': r0.author,
                    'feedUrl': r0.feedUrl,
                    'artworkUrl': r0.artworkUrl,
                  }
              ],
            });
          } else {
            await _replyJson(req, {
              'subscriptions': [
                for (final e
                    in ConfigService.instance.config.podcastSubscriptions.entries)
                  {'name': e.key, 'url': e.value}
              ],
            });
          }
        case 'pipeline':
          final sub = segs.length > 2 ? segs[2] : '';
          if (sub == 'status') {
            // GUI 本機執行中的管線優先回鏡像（前端看到的與 GUI 相同）。
            final mk = _mirrorBusy['music'] == true
                ? 'music'
                : (_mirrorBusy['podcast'] == true ? 'podcast' : null);
            if (mk != null) {
              final buf = _mirrorLog[mk]!;
              final mTotal = _mirrorDropped[mk]! + buf.length;
              final mFromRaw =
                  int.tryParse(req.uri.queryParameters['from'] ?? '');
              List<String> mSlice;
              if (mFromRaw == null) {
                mSlice = buf.length > 30
                    ? buf.sublist(buf.length - 30)
                    : List.of(buf);
              } else {
                final mFrom = mFromRaw.clamp(_mirrorDropped[mk]!, mTotal);
                mSlice = buf.sublist(mFrom - _mirrorDropped[mk]!);
              }
              await _replyJson(req, {
                'running': true,
                'target': mk,
                'progress': _mirrorProgress[mk]!.clamp(0.0, 1.0),
                'log': mSlice,
                'logStart': _mirrorDropped[mk]!,
                'logTotal': mTotal,
                'logTail': buf.length > 30
                    ? buf.sublist(buf.length - 30)
                    : List.of(buf),
              });
              return;
            }
            final fromRaw =
                int.tryParse(req.uri.queryParameters['from'] ?? '');
            final total = _pipeLogDropped + _pipeLog.length;
            List<String> slice;
            if (fromRaw == null) {
              slice = _pipeLog.length > 30
                  ? _pipeLog.sublist(_pipeLog.length - 30)
                  : List.of(_pipeLog);
            } else {
              final from = fromRaw.clamp(_pipeLogDropped, total);
              slice = _pipeLog.sublist(from - _pipeLogDropped);
            }
            await _replyJson(req, {
              'running': _pipeBusy,
              'target': _pipeTarget,
              'progress': _pipeProgress.clamp(0.0, 1.0),
              'log': slice,
              'logStart': _pipeLogDropped,
              'logTotal': total,
              // 舊欄位（MCP 相容）
              'logTail': _pipeLog.length > 30
                  ? _pipeLog.sublist(_pipeLog.length - 30)
                  : List.of(_pipeLog),
            });
            return;
          }
          if (sub == 'cancel') {
            _pipeState?.cancel();
            await _replyJson(req, {'ok': true});
            return;
          }
          if (sub == 'start') {
            final b = await _readJsonBody(req);
            final target = (b['target'] as String? ?? '').trim();
            if (target != 'music' && target != 'podcast') {
              await _replyJson(
                  req, {'error': 'target 必須是 music 或 podcast'},
                  status: 400);
              return;
            }
            if (_pipeBusy) {
              await _replyJson(req, {'error': 'pipeline 執行中'},
                  status: 409);
              return;
            }
            _pipeBusy = true;
            _pipeTarget = target;
            _pipeProgress = 0;
            _pipeLog.clear();
            _pipeLogDropped = 0;
            final state = PipelineState();
            _pipeState = state;
            unawaited(_runControlPipeline(target, state));
            await _replyJson(req, {'ok': true, 'target': target});
            return;
          }
          await _replyJson(req, {'error': 'not found'}, status: 404);
        default:
          await _replyJson(req, {'error': 'not found'}, status: 404);
      }
    } catch (e) {
      try {
        await _replyJson(req, {'error': '$e'}, status: 500);
      } catch (_) {}
    }
  }

  Map<String, dynamic> _controlState(PlayerController? c) {
    // 播放器未就緒（測試環境未初始化 media_kit 等）：回閒置預設，不炸掉整個端點。
    if (c == null) {
      return {
        'title': '',
        'artist': '',
        'album': '',
        'isPlaying': false,
        'positionSec': 0,
        'durationSec': 0,
        'volume': 0.0,
        'queueIndex': 0,
        'queueLength': 0,
        'sourceKind': '',
        'hasTrack': false,
      };
    }
    return {
      'title': c.title,
      'artist': c.artist,
      'album': c.album,
      'isPlaying': c.isPlaying,
      'positionSec': c.position.inSeconds,
      'durationSec': c.duration.inSeconds,
      'volume': c.volume,
      'queueIndex': c.index,
      'queueLength': c.queueTitles.length,
      'sourceKind': c.sourceKind,
      'hasTrack': c.hasTrack,
    };
  }

  Future<void> _runControlPipeline(String target, PipelineState state) async {
    void log(String m) {
      _pipeLog.add(m);
      if (_pipeLog.length > 200) {
        final drop = _pipeLog.length - 200;
        _pipeLog.removeRange(0, drop);
        _pipeLogDropped += drop;
      }
    }

    try {
      if (target == 'music') {
        final orch = PipelineOrchestrator(
          config: ConfigService.instance.config,
          onLog: log,
          onProgress: (c, t, step) {
            _pipeProgress = t > 0 ? c / t : 0;
          },
          state: state,
        );
        await orch.run();
      } else {
        final pipe = PodcastPipeline(
          onLog: log,
          onProgress: (c, t, step) {
            _pipeProgress = t > 0 ? c / t : 0;
          },
          state: state,
        );
        await pipe.run();
      }
      log('完成');
    } catch (e) {
      log('錯誤: $e');
    } finally {
      _pipeBusy = false;
      _pipeProgress = 0;
    }
  }

  Future<Map<String, dynamic>> _readJsonBody(HttpRequest req) async {
    final text = await utf8.decoder.bind(req).join();
    if (text.trim().isEmpty) return {};
    try {
      return jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
  }

  Future<void> _replyJson(HttpRequest req, Object body,
      {int status = 200}) async {
    req.response.statusCode = status;
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode(body));
    await req.response.close();
  }
}

/// 控制面客戶端：CLI/TUI 探測既有伺服器（GUI 或引擎）並轉發命令。
/// 埠位在 [controlPortBase] 起 8 個內自動找，Token 一律從設定讀。
class ControlClient {
  /// 探測可用的控制伺服器；回傳埠號，沒有回 null。
  static Future<int?> probe() async {
    final token = ConfigService.instance.config.syncServerToken;
    for (int p = controlPortBase; p < controlPortBase + 8; p++) {
      final client = HttpClient()
        ..connectionTimeout = const Duration(milliseconds: 400);
      try {
        final req = await client
            .getUrl(Uri.parse('http://127.0.0.1:$p/control/state'))
            .timeout(const Duration(seconds: 2));
        if (token.isNotEmpty) req.headers.set('x-sync-token', token);
        final resp = await req.close().timeout(const Duration(seconds: 2));
        await resp.drain<void>();
        if (resp.statusCode == 200 || resp.statusCode == 401) return p;
      } catch (_) {
      } finally {
        client.close(force: true);
      }
    }
    return null;
  }

  /// 單次呼叫：回傳解碼後的 JSON（失敗回 null 並附 error）。
  static Future<({int status, Map<String, dynamic>? body})> call(
      int port, String method, String path,
      [Map<String, dynamic>? body]) async {
    final token = ConfigService.instance.config.syncServerToken;
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 800);
    try {
      final req = await client
          .openUrl(method, Uri.parse('http://127.0.0.1:$port$path'))
          .timeout(const Duration(seconds: 5));
      if (token.isNotEmpty) req.headers.set('x-sync-token', token);
      if (body != null) {
        final data = utf8.encode(jsonEncode(body));
        req.headers.contentType = ContentType.json;
        req.contentLength = data.length;
        req.add(data);
      }
      final resp = await req.close().timeout(const Duration(seconds: 10));
      final text = await utf8.decoder.bind(resp).join();
      Map<String, dynamic>? decoded;
      try {
        decoded = jsonDecode(text) as Map<String, dynamic>;
      } catch (_) {}
      return (status: resp.statusCode, body: decoded);
    } finally {
      client.close(force: true);
    }
  }
}

/// 常駐引擎（M1）：GUI 關閉時仍持有控制面 API，CLI/TUI/MCP 都當客戶端用。
class EngineServer {
  HttpServer? _http;
  int _port = 0;
  bool get isRunning => _http != null;
  int get port => _port;

  Future<int> start({int startPort = controlPortBase}) async {
    if (_http != null) return _port;
    await ControlApi.ensureToken();
    for (int p = startPort; p < startPort + 8; p++) {
      try {
        _http = await HttpServer.bind(InternetAddress.loopbackIPv4, p);
        _port = p;
        _http!.listen(ControlApi.instance.handle);
        return p;
      } catch (_) {}
    }
    throw StateError('沒有可用的控制埠（$startPort 起 8 個全被佔用）');
  }

  Future<void> stop() async {
    await _http?.close(force: true);
    _http = null;
    _port = 0;
  }
}
