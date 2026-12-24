// JS 插件宿主（插件沙盒 Phase B）端到端測試：
// manifest 驗證 → 沙盒載入 → 白名單 fetch → provider 鏈 → 看門狗擊殺。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/plugins/js_host/js_plugin_host.dart';
import 'package:playlist_admin/plugins/js_host/js_plugin_manifest.dart';
import 'package:playlist_admin/plugins/providers/lyrics_provider_registry.dart';
import 'package:playlist_admin/services/lyrics_service.dart';

// flutter test 環境要找得到 quickjs_c_bridge.dll
void _ensureDll() {
  final home = Platform.environment['LOCALAPPDATA'];
  if (home == null) return;
  for (final base in [
    '$home\\Pub\\Cache\\hosted\\pub.dev',
    'C:\\Users\\CPXru\\pub-cache-data\\hosted\\pub.dev',
  ]) {
    final d = Directory(base);
    if (!d.existsSync()) continue;
    for (final p in d.listSync().whereType<Directory>()) {
      if (!p.path.contains('flutter_js-')) continue;
      final dll = File('${p.path}\\windows\\shared\\quickjs_c_bridge.dll');
      if (dll.existsSync()) {
        final dst = File('quickjs_c_bridge.dll');
        // 幂等：與 PoC 測試並行跑時不互搶同一個檔案。
        if (!dst.existsSync() || dst.lengthSync() != dll.lengthSync()) {
          try {
            dll.copySync('quickjs_c_bridge.dll');
          } catch (_) {}
        }
        return;
      }
    }
  }
}

void main() {
  setUpAll(_ensureDll);

  group('JsPluginManifest', () {
    test('缺 plugin.json 回錯誤', () {
      final dir = Directory.systemTemp.createTempSync('jsplug-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final (m, err) = JsPluginManifest.load(dir);
      expect(m, isNull);
      expect(err, contains('plugin.json'));
    });

    test('id 與資料夾名不符回錯誤', () {
      final dir = Directory.systemTemp.createTempSync('jsplug-');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}\\plugin.json').writeAsStringSync(
          jsonEncode({
            'id': 'wrong-id',
            'capability': 'lyrics',
            'allowedDomains': ['example.com']
          }),
          encoding: utf8);
      final (m, err) = JsPluginManifest.load(dir);
      expect(m, isNull);
      expect(err, contains('資料夾名不符'));
    });

    test('歌詞插件 allowedDomains 為空回錯誤', () {
      final dir = Directory.systemTemp.createTempSync('jsplug-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final id = JsPluginManifest.pluginDirId(dir);
      File('${dir.path}\\plugin.json').writeAsStringSync(
          jsonEncode({'id': id, 'capability': 'lyrics', 'allowedDomains': []}),
          encoding: utf8);
      final (m, err) = JsPluginManifest.load(dir);
      expect(m, isNull);
      expect(err, contains('白名單'));
    });

    test('網域核對：精確與子網域', () {
      const m = JsPluginManifest(
          id: 'x',
          name: 'x',
          version: '1',
          api: 1,
          capability: 'lyrics',
          entry: 'main.js',
          allowedDomains: ['lrclib.net']);
      expect(m.isDomainAllowed('lrclib.net'), true);
      expect(m.isDomainAllowed('api.lrclib.net'), true);
      expect(m.isDomainAllowed('evil-lrclib.net'), false);
      expect(m.isDomainAllowed('lrclib.net.evil.com'), false);
    });
  });

  group('沙盒端到端', () {
    late HttpServer server;
    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final body = jsonEncode({
          'synced': '[00:01.00] 測試行',
          'plain': '測試行',
        });
        req.response.headers.contentType = ContentType.json;
        req.response.write(body);
        await req.response.close();
      });
    });
    tearDown(() async {
      await server.close(force: true);
    });

    test('插件註冊 provider 並經白名單 fetch 拿到歌詞', () async {
      final host = JsPluginHost.instance;
      final manifest = JsPluginManifest(
          id: 'test-lyrics',
          name: '測試歌詞來源',
          version: '1.0.0',
          api: 1,
          capability: 'lyrics',
          entry: 'main.js',
          allowedDomains: ['127.0.0.1']);
      final code = '''
pa.registerLyricsProvider({
  id: 'test-lyrics',
  priority: 50,
  fetch: function(artist, track) {
    return pa.fetch('http://127.0.0.1:${server.port}/lyrics?a=' + encodeURIComponent(artist))
      .then(function(r) {
        if (r.status !== 200) { throw new Error('HTTP ' + r.status); }
        var d = JSON.parse(r.body);
        return { syncedLyrics: d.synced, plainLyrics: d.plain };
      });
  }
});
''';
      final err = await host.loadFromMemory(manifest, code);
      expect(err, isNull, reason: '插件載入失敗');
      expect(host.sandboxOf('test-lyrics'), isNotNull);

      // provider 已進註冊表且可取詞
      final provider = LyricsProviderRegistry.instance.all
          .firstWhere((p) => p.id == 'test-lyrics');
      final result = await provider.fetch('告五人', '愛人錯過');
      expect(result, isNotNull);
      expect(result!.syncedLyrics, '[00:01.00] 測試行');
      expect(result.plainLyrics, '測試行');
      host.dispose();
    });

    test('白名單外的網域被擋（fetch reject）', () async {
      final host = JsPluginHost.instance;
      final manifest = JsPluginManifest(
          id: 'test-blocked',
          name: '測試封鎖',
          version: '1.0.0',
          api: 1,
          capability: 'lyrics',
          entry: 'main.js',
          allowedDomains: ['lrclib.net']); // 不含 127.0.0.1
      final code = '''
pa.registerLyricsProvider({
  id: 'test-blocked',
  priority: 50,
  fetch: function() {
    return pa.fetch('http://127.0.0.1:${server.port}/lyrics')
      .then(function() { return { plainLyrics: '不該成功' }; })
      .catch(function(e) { return { plainLyrics: 'BLOCKED:' + e.message }; });
  }
});
''';
      final err = await host.loadFromMemory(manifest, code);
      expect(err, isNull);
      final provider = LyricsProviderRegistry.instance.all
          .firstWhere((p) => p.id == 'test-blocked');
      final result = await provider.fetch('a', 'b');
      expect(result, isNotNull);
      expect(result!.plainLyrics, startsWith('BLOCKED:'));
      expect(result.plainLyrics, contains('白名單'));
      host.dispose();
    });

    test('看門狗：while(true) 插件在逾時後被擊殺', () async {
      final host = JsPluginHost.instance;
      final manifest = JsPluginManifest(
          id: 'test-hang',
          name: '測試掛死',
          version: '1.0.0',
          api: 1,
          capability: 'lyrics',
          entry: 'main.js',
          allowedDomains: ['127.0.0.1']);
      const code = '''
pa.registerLyricsProvider({
  id: 'test-hang',
  priority: 50,
  fetch: function() { while (true) { } }
});
''';
      final err = await host.loadFromMemory(manifest, code);
      expect(err, isNull);
      final sandbox = host.sandboxOf('test-hang')!;
      await expectLater(
        sandbox.callLyricsFetch('a', 'b', null, null, timeout: Duration(seconds: 2)),
        throwsA(isA<TimeoutException>()),
      );
      // 擊殺後沙盒標記為死；再次呼叫快速失敗
      await expectLater(
        sandbox.callLyricsFetch('a', 'b', null, null),
        throwsA(isA<StateError>()),
      );
      host.dispose();
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('沒有註冊 provider 的插件：呼叫回錯誤而非掛住', () async {
      final host = JsPluginHost.instance;
      final manifest = JsPluginManifest(
          id: 'test-empty',
          name: '測試空插件',
          version: '1.0.0',
          api: 1,
          capability: 'lyrics',
          entry: 'main.js',
          allowedDomains: ['127.0.0.1']);
      const code = 'pa.log("hello from plugin");';
      final err = await host.loadFromMemory(manifest, code);
      expect(err, isNull);
      final sandbox = host.sandboxOf('test-empty')!;
      final result = await sandbox.callLyricsFetch('a', 'b', null, null);
      expect(result, isNotNull);
      expect(result!['__error'], contains('未註冊'));
      host.dispose();
    });
  });

  group('音源解析（audioSource）', () {
    late HttpServer server;
    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        req.response.write(jsonEncode({
          'url': 'http://127.0.0.1:${server.port}/audio/track.m4a',
        }));
        await req.response.close();
      });
    });
    tearDown(() async {
      await server.close(force: true);
    });

    test('插件解析出直鏈（經白名單 fetch 查表）', () async {
      final host = JsPluginHost.instance;
      final manifest = JsPluginManifest(
          id: 'test-audio',
          name: '測試音源',
          version: '1.0.0',
          api: 1,
          capability: 'audioSource',
          entry: 'main.js',
          allowedDomains: ['127.0.0.1']);
      final code = '''
pa.registerAudioSourceResolver({
  id: 'test-audio',
  priority: 10,
  resolve: function(query) {
    return pa.fetch('http://127.0.0.1:${server.port}/resolve?q=' + encodeURIComponent(query))
      .then(function(r) { return JSON.parse(r.body); });
  }
});
''';
      final err = await host.loadFromMemory(manifest, code);
      expect(err, isNull);
      final r = await host.resolveAudio('告五人 愛人錯過');
      expect(r, isNotNull);
      expect(r!['url'], contains('/audio/track.m4a'));
      expect(r['plugin'], 'test-audio');
      host.dispose();
    });

    test('非 http url 被 JS 端驗證攔下（回 null）', () async {
      final host = JsPluginHost.instance;
      final manifest = JsPluginManifest(
          id: 'test-audio-bad',
          name: '測試壞音源',
          version: '1.0.0',
          api: 1,
          capability: 'audioSource',
          entry: 'main.js',
          allowedDomains: ['127.0.0.1']);
      const code = '''
pa.registerAudioSourceResolver({
  id: 'test-audio-bad',
  priority: 10,
  resolve: function(query) {
    return Promise.resolve({url: 'file:///C:/Windows/media/ding.wav'});
  }
});
''';
      final err = await host.loadFromMemory(manifest, code);
      expect(err, isNull);
      final r = await host.resolveAudio('anything');
      expect(r, isNull); // bootstrap 的 url 驗證把非 http(s) 視同找不到
      host.dispose();
    });
  });

  group('標籤補充（metadata）', () {
    test('插件補上 Spotify cache 沒有的 album/year', () async {
      final host = JsPluginHost.instance;
      final manifest = JsPluginManifest(
          id: 'test-meta',
          name: '測試標籤',
          version: '1.0.0',
          api: 1,
          capability: 'metadata',
          entry: 'main.js',
          allowedDomains: ['127.0.0.1']);
      const code = '''
pa.registerMetadataProvider({
  id: 'test-meta',
  priority: 10,
  fetch: function(stem, title, artist) {
    return Promise.resolve({album: 'JS 補的專輯', year: '2024'});
  }
});
''';
      final err = await host.loadFromMemory(manifest, code);
      expect(err, isNull);
      final r = await host.resolveMetadata('some-stem', null, null);
      expect(r, isNotNull);
      expect(r!['album'], 'JS 補的專輯');
      expect(r['year'], '2024');
      expect(r['plugin'], 'test-meta');
      host.dispose();
    });
  });
}
