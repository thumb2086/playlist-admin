import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_js/flutter_js.dart';
import 'package:http/http.dart' as http;

import 'js_plugin_manifest.dart';
import 'pa_bootstrap.dart';

/// 每插件一個 isolate 的 QuickJS 沙盒。
///
/// 安全模型：
/// - 插件 JS 跑在獨立 isolate 的 QuickJS 裡，能力只限 pa.* 介面。
/// - 網路僅限 manifest.allowedDomains（沙盒 Dart 端核對，JS 繞不過）。
/// - 看門狗：ready 逾時／呼叫逾時就 isolate.kill——QuickJS 的 timeout
///   參數在現行 DLL 對 while(true) 無效（PoC 實測掛死），isolate 擊殺是唯一可靠防線。
class JsPluginSandbox {
  final JsPluginManifest manifest;

  /// 各能力已註冊的 provider 清單（kind、id、priority）。
  List<Map<String, dynamic>> providers = [];

  Isolate? _iso;
  SendPort? _toSandbox;
  final _ready = Completer<Map<String, dynamic>>();
  final _pendingCalls = <int, Completer<Map<String, dynamic>?>>{};
  int _callSeq = 0;
  bool _dead = false;

  JsPluginSandbox._(this.manifest);

  static const _readyTimeout = Duration(seconds: 8);
  static const _callTimeout = Duration(seconds: 40);

  /// 產生沙盒：載入插件程式碼、等 provider 註冊。
  static Future<JsPluginSandbox> spawn(
      JsPluginManifest manifest, String code) async {
    final s = JsPluginSandbox._(manifest);
    final port = ReceivePort();
    final errorPort = ReceivePort();
    try {
      final iso = await Isolate.spawn(
        _sandboxEntry,
        {
          'main': port.sendPort,
          'manifest': <String, dynamic>{
            'id': manifest.id,
            'name': manifest.name,
            'version': manifest.version,
            'api': manifest.api,
            'capability': manifest.capability,
            'entry': manifest.entry,
            'allowedDomains': manifest.allowedDomains,
          },
          'code': code,
        },
        errorsAreFatal: true,
        onError: errorPort.sendPort,
        debugName: 'js-plugin:${manifest.id}',
      );
      s._iso = iso;

      late StreamSubscription sub;
      sub = port.listen((msg) {
        final m = msg as Map;
        switch (m['type'] as String) {
          case 'port':
            s._toSandbox = m['port'] as SendPort;
            break;
          case 'ready':
            if (!s._ready.isCompleted) {
              s.providers = ((m['providers'] as List?) ?? const [])
                  .whereType<Map>()
                  .map((e) => e.cast<String, dynamic>())
                  .toList();
              // 沒註冊 provider 也是合法載入完成（呼叫時回「未註冊」錯誤）。
              s._ready.complete(<String, dynamic>{});
            }
            break;
          case 'callResult':
            final c = s._pendingCalls.remove((m['callId'] as num).toInt());
            c?.complete((m['value'] as Map?)?.cast<String, dynamic>());
            break;
          case 'log':
            // 預設靜默；host 層可轉發到 LogManager。
            break;
          case 'fatal':
            if (!s._ready.isCompleted) {
              s._ready.completeError(StateError('${m['error']}'));
            }
            for (final c in s._pendingCalls.values) {
              c.completeError(StateError('${m['error']}'));
            }
            s._pendingCalls.clear();
            break;
        }
      }, onError: (Object e) {
        if (!s._ready.isCompleted) s._ready.completeError(e);
      });
      errorPort.listen((msg) {
        if (!s._ready.isCompleted) {
          s._ready.completeError(StateError('沙盒未捕捉錯誤: $msg'));
        }
      });
      s._cleanupSub = sub;
      s._errorPort = errorPort;

      // ready 看門狗
      final timer = Timer(_readyTimeout, () {
        if (!s._ready.isCompleted) {
          s.kill();
          s._ready.completeError(TimeoutException(
              '插件 ${manifest.id} 初始化逾時（$_readyTimeout）'));
        }
      });
      try {
        await s._ready.future;
      } finally {
        timer.cancel();
      }
      return s;
    } catch (e) {
      port.close();
      errorPort.close();
      s._iso?.kill(priority: Isolate.immediate);
      rethrow;
    }
  }

  StreamSubscription? _cleanupSub;
  ReceivePort? _errorPort;

  /// 呼叫插件的 lyrics fetch；逾時擊殺整個沙盒。
  Future<Map<String, dynamic>?> callLyricsFetch(
      String artist, String track, String? album, int? durationSec,
      {Duration? timeout}) {
    return call('lyrics', <String, dynamic>{
      'artist': artist,
      'track': track,
      'album': album,
      'durationSec': durationSec,
    }, timeout: timeout);
  }

  /// 泛化呼叫：kind ∈ lyrics｜audioSource｜metadata；逾時擊殺整個沙盒。
  Future<Map<String, dynamic>?> call(String kind, Map<String, dynamic> args,
      {Duration? timeout}) async {
    if (_dead || _iso == null || _toSandbox == null) {
      throw StateError('插件 ${manifest.id} 沙盒已停止');
    }
    final callId = ++_callSeq;
    final c = Completer<Map<String, dynamic>?>();
    _pendingCalls[callId] = c;
    _toSandbox!.send({
      'type': 'call',
      'kind': kind,
      'callId': callId,
      'args': args,
    });
    final timer = Timer(timeout ?? _callTimeout, () {
      final pending = _pendingCalls.remove(callId);
      if (pending != null && !pending.isCompleted) {
        _dead = true;
        kill();
        pending.completeError(TimeoutException(
            '插件 ${manifest.id} 呼叫逾時（$_callTimeout），沙盒已終止'));
      }
    });
    try {
      return await c.future;
    } finally {
      timer.cancel();
    }
  }

  void kill() {
    _dead = true;
    _iso?.kill(priority: Isolate.immediate);
    _iso = null;
    _cleanupSub?.cancel();
    _cleanupSub = null;
    _errorPort?.close();
    _errorPort = null;
    for (final c in _pendingCalls.values) {
      if (!c.isCompleted) c.completeError(StateError('沙盒已終止'));
    }
    _pendingCalls.clear();
  }

  void dispose() => kill();
}

// ================= isolate 內部 =================

const int _maxResponseBytes = 1 << 20; // 1 MB

/// 進入點必須是 top-level 函式。
void _sandboxEntry(Map msg) {
  try {
    _sandboxEntryInner(msg);
  } catch (e, st) {
    (msg['main'] as SendPort).send({'type': 'fatal', 'error': '$e\n$st'});
  }
}

void _sandboxEntryInner(Map msg) {
  final SendPort main = msg['main'] as SendPort;
  final raw = (msg['manifest'] as Map).cast<String, dynamic>();
  final manifest = JsPluginManifest.fromJson(raw, raw['id'] as String? ?? '');
  final code = msg['code'] as String;

  void fatal(String error) {
    main.send({'type': 'fatal', 'error': error});
  }

  final rt = getJavascriptRuntime(xhr: false);
  final receive = ReceivePort();

  // Dart→JS 投遞一律走 __paDeliver（雙引號字面值安全）。
  void deliver(Map payload) {
    rt.evaluate('__paDeliver(${jsonEncode(jsonEncode(payload))})');
  }

  // JS→Dart：白名單 fetch
  rt.onMessage('PA_FETCH', (args) {
    final m = (args as Map).cast<String, dynamic>();
    final reqId = m['reqId'] as String? ?? '';
    final url = Uri.tryParse(m['url'] as String? ?? '');
    if (url == null || (url.scheme != 'https' && url.scheme != 'http')) {
      Future.microtask(() => deliver(
          {'ch': 'fetch_res', 'reqId': reqId, 'ok': false, 'error': '僅允許 http(s)'}));
      return null;
    }
    if (!manifest.isDomainAllowed(url.host)) {
      Future.microtask(() => deliver({
            'ch': 'fetch_res',
            'reqId': reqId,
            'ok': false,
            'error': '網域不在白名單: ${url.host}'
          }));
      return null;
    }
    final timeoutMs = (m['timeoutMs'] as num?)?.toInt() ?? 0;
    final timeout = timeoutMs > 0
        ? Duration(milliseconds: timeoutMs.clamp(100, 15000))
        : const Duration(seconds: 15);
    final headers = <String, String>{
      'User-Agent': 'playlist-admin-js-plugin/${manifest.version}',
      ...(m['headers'] as Map?)?.cast<String, String>() ?? const {},
    };
    http
        .get(url, headers: headers)
        .timeout(timeout)
        .then((resp) {
      if (resp.bodyBytes.length > _maxResponseBytes) {
        deliver({'ch': 'fetch_res', 'reqId': reqId, 'ok': false, 'error': '回應超過 1 MB 上限'});
        return;
      }
      deliver({
        'ch': 'fetch_res',
        'reqId': reqId,
        'ok': true,
        'value': <String, dynamic>{'status': resp.statusCode, 'body': resp.body}
      });
    }).catchError((Object e) {
      deliver({'ch': 'fetch_res', 'reqId': reqId, 'ok': false, 'error': 'fetch 失敗: $e'});
    });
    return null;
  });

  rt.onMessage('PA_LOG', (args) {
    main.send({'type': 'log', 'msg': (args as Map)['msg']});
    return null;
  });

  rt.onMessage('PA_CALL_DONE', (args) {
    final m = (args as Map).cast<String, dynamic>();
    if (m['ok'] == true) {
      main.send({
        'type': 'callResult',
        'callId': m['callId'],
        'value': (m['value'] as Map?)?.cast<String, dynamic>(),
      });
    } else {
      main.send({
        'type': 'callResult',
        'callId': m['callId'],
        'value': <String, dynamic>{'__error': m['error']},
      });
    }
    return null;
  });

  // bootstrap + 插件程式碼
  final setup = rt.evaluate(paBootstrapJs);
  if (setup.isError) {
    fatal('pa bootstrap 失敗: ${setup.stringResult}');
    return;
  }
  final r = rt.evaluate(code, sourceUrl: 'plugin:${manifest.id}');
  if (r.isError) {
    fatal('插件程式碼載入失敗: ${r.stringResult}');
    return;
  }

  // 事件幫浦：推進 JS microtask／promise。
  Timer.periodic(const Duration(milliseconds: 5), (_) {
    try {
      rt.executePendingJob();
    } catch (_) {}
  });

  // 主 isolate 的呼叫
  receive.listen((msg) {
    final m = msg as Map;
    if (m['type'] == 'call') {
      final callId = (m['callId'] as num).toInt();
      final kind = m['kind'] as String? ?? 'lyrics';
      final argsJson = jsonEncode(m['args']);
      final rr = rt.evaluate(
          '__paInvoke($callId, ${jsonEncode(kind)}, ${jsonEncode(argsJson)})',
          sourceUrl: 'pa-invoke');
      if (rr.isError) {
        main.send({
          'type': 'callResult',
          'callId': callId,
          'value': <String, dynamic>{'__error': rr.stringResult},
        });
      }
    }
  });
  main.send({'type': 'port', 'port': receive.sendPort});
  // ready＝程式碼評估完成（含各能力已註冊的 provider 清單）。
  final info = rt.evaluate('JSON.stringify(__PA.providers)');
  final providers = <Map<String, dynamic>>[];
  try {
    final decoded = jsonDecode(info.stringResult) as Map;
    decoded.forEach((kind, list) {
      for (final d in (list as List)) {
        if (d is Map) {
          providers.add(<String, dynamic>{
            'kind': kind,
            'id': d['id'],
            'priority': (d['priority'] as num?)?.toInt() ?? 50,
          });
        }
      }
    });
  } catch (_) {}
  main.send({'type': 'ready', 'providers': providers});
}
