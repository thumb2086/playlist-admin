import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/services/config_service.dart';
import 'package:playlist_admin/services/engine_api.dart';

/// 管線鏡像回環測試：GUI 本機執行時 mirrorPublish 的進度/日誌，
/// 必須能從 /control/pipeline/status 增量讀回（TUI/CLI 顯示同一份）。
void main() {
  late HttpServer server;
  late int port;

  setUp(() async {
    final tmp = await Directory.systemTemp.createTemp('pipe_mirror_');
    ConfigService.instance.config =
        AppConfig(basePath: tmp.path, language: 'zh-TW');
    ConfigService.instance.config.syncServerToken = 'test-token-1234567890';
    server = await HttpServer.bind('127.0.0.1', 0);
    port = server.port;
    server.listen((req) async {
      await ControlApi.instance.handle(req);
    });
  });

  tearDown(() async {
    // 重置鏡像，避免影響同程序後續測試。
    ControlApi.instance.mirrorPublish('music', busy: false);
    ControlApi.instance.mirrorPublish('podcast', busy: false);
    await server.close(force: true);
  });

  Future<Map<String, dynamic>> getStatus([int? from]) async {
    final client = HttpClient();
    try {
      final path = from == null
          ? '/control/pipeline/status'
          : '/control/pipeline/status?from=$from';
      final req = await client
          .getUrl(Uri.parse('http://127.0.0.1:$port$path'))
          .timeout(const Duration(seconds: 2));
      req.headers.set('x-sync-token', 'test-token-1234567890');
      final resp = await req.close().timeout(const Duration(seconds: 2));
      expect(resp.statusCode, 200);
      final body = await resp.transform(utf8.decoder).join();
      return jsonDecode(body) as Map<String, dynamic>;
    } finally {
      client.close(force: true);
    }
  }

  test('閒置時回 running:false', () async {
    final st = await getStatus();
    expect(st['running'], false);
  });

  test('鏡像執行中：狀態與日誌可讀回，結束後回閒置', () async {
    final api = ControlApi.instance;
    api.mirrorPublish('podcast', busy: true);
    api.mirrorPublish('podcast', progress: 0.5, log: '第一行');
    api.mirrorPublish('podcast', log: '第二行');

    final st = await getStatus();
    expect(st['running'], true);
    expect(st['target'], 'podcast');
    expect(st['progress'], closeTo(0.5, 0.001));
    expect((st['log'] as List), contains('第一行'));
    expect((st['log'] as List), contains('第二行'));

    // 增量讀取：from=2 之後只有新行。
    api.mirrorPublish('podcast', log: '第三行');
    final inc = await getStatus(2);
    expect((inc['log'] as List), ['第三行']);
    expect(inc['running'], true);

    // 非 busy 時的 log 不收。
    api.mirrorPublish('podcast', busy: false);
    api.mirrorPublish('podcast', log: '不該出現');
    final idle = await getStatus();
    expect(idle['running'], false);
    expect((idle['logTail'] as List), isNot(contains('不該出現')));
  });

  test('音樂優先於 Podcast；logTotal 對齊增量讀取', () async {
    final api = ControlApi.instance;
    api.mirrorPublish('podcast', busy: true);
    api.mirrorPublish('music', busy: true, log: '音樂行');
    final st = await getStatus();
    expect(st['target'], 'music');
    expect((st['log'] as List), ['音樂行']);
    final total = st['logTotal'] as int;
    expect(total, 1);
    api.mirrorPublish('music', busy: false);
    api.mirrorPublish('podcast', busy: false);
  });
}
