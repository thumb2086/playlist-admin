import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/services/config_service.dart';
import 'package:playlist_admin/services/sync_client.dart';
import 'package:playlist_admin/services/sync_server.dart';

/// 區網同步回環測試：本機起 SyncServer，走 127.0.0.1 測 ping/tracks/下載/比對。
/// 全程 loopback，不耗外部流量；不依賴手機。
void main() {
  late Directory musicDir;
  late Directory phoneDir;

  setUp(() async {
    final tmp = await Directory.systemTemp.createTemp('sync_test_');
    musicDir = Directory('${tmp.path}${Platform.pathSeparator}music');
    await musicDir.create(recursive: true);
    phoneDir = Directory('${tmp.path}${Platform.pathSeparator}phone');
    await phoneDir.create(recursive: true);
    // 3 首假 mp3（內容不重要，測的是位元組一致）。
    await File('${musicDir.path}${Platform.pathSeparator}歌手A - 歌1.mp3')
        .writeAsBytes(List.generate(3000, (i) => i % 256));
    await File('${musicDir.path}${Platform.pathSeparator}歌2.mp3')
        .writeAsBytes(List.generate(5000, (i) => (i * 7) % 256));
    final sub = Directory(
        '${musicDir.path}${Platform.pathSeparator}未分類');
    await sub.create();
    await File('${sub.path}${Platform.pathSeparator}歌手B - 歌3.mp3')
        .writeAsBytes(List.generate(4000, (i) => (i * 13) % 256));
    ConfigService.instance.config =
        AppConfig(basePath: tmp.path, language: 'zh-TW');
    // musicPath 在 music/ 不存在時退回 basePath：強制建出來。
    await Directory(ConfigService.instance.config.musicPath)
        .create(recursive: true);
  });

  tearDown(() async {
    SyncServer.instance.debugMusicRoot = null;
    SyncServer.instance.debugPlaylistsRoot = null;
    SyncServer.instance.debugUdpPort = null;
    await SyncServer.instance.stop();
  });

  test('ping + tracks + 目錄穿越拒絕', () async {
    await SyncServer.instance.start();
    final port = SyncServer.instance.port;
    expect(port, greaterThan(0));

    final host = await SyncClient.ping('127.0.0.1', port);
    expect(host, isNotNull);
    expect(host!.tracks, 3);

    final tracks = await SyncClient.fetchTracks(host);
    expect(tracks.length, 3);
    expect(tracks.map((t) => t.size).toSet(), {3000, 5000, 4000});

    // 目錄穿越必須 403。
    final client = HttpClient();
    try {
      final req = await client.getUrl(
          Uri.parse('http://127.0.0.1:$port/file/..%2Fsecret.mp3'));
      req.headers.set(
          'x-sync-token', ConfigService.instance.config.syncServerToken);
      final resp = await req.close();
      expect(resp.statusCode, HttpStatus.forbidden);
      await resp.drain();
    } finally {
      client.close();
    }
  });

  test('配對碼：產生→兌換換 Token→同碼第二次兌換失敗', () async {
    // 預設 Token 避開 createPairCode 的自動產生+存檔（測試不寫真實設定）。
    ConfigService.instance.config.syncServerToken = 'test-token-1234567890';
    await SyncServer.instance.start();
    final port = SyncServer.instance.port;
    final code = SyncServer.instance.createPairCode();
    expect(code.isNotEmpty, true);
    final url = 'http://127.0.0.1:$port/auth/connect/$code';
    final tok = await SyncClient.redeemPairCode(url);
    expect(tok, 'test-token-1234567890');
    // 同一碼只能用一次。
    final again = await SyncClient.redeemPairCode(url);
    expect(again, isNull);
    // 沒帶 Token 的 ping 被擋（401→null）；帶 Token 才通。
    // ping 明確傳空字串 = 不帶標頭（同行程測試不能清設定，伺服器讀同一份）。
    expect(await SyncClient.ping('127.0.0.1', port, token: ''), isNull);
    final host = await SyncClient.ping('127.0.0.1', port, token: tok);
    expect(host, isNotNull);
  });

  test('轉播路由存在：/relay-stream 不帶 q 回 400（不斷 yt-dlp）', () async {
    await SyncServer.instance.start();
    final port = SyncServer.instance.port;
    final client = HttpClient();
    try {
      final req =
          await client.getUrl(Uri.parse('http://127.0.0.1:$port/relay-stream'));
      req.headers.set(
          'x-sync-token', ConfigService.instance.config.syncServerToken);
      final resp = await req.close();
      expect(resp.statusCode, HttpStatus.badRequest);
      await resp.drain();
    } finally {
      client.close();
    }
  });

  test('UDP 發現回應', () async {
    // 本機若已有執行中的 App，UDP 15486 會被它佔用並搶先回應（實測收到
    // 外部執行個體的 15487）。測試改綁隨機高埠（debugUdpPort），
    // 確保收到的 herePrefix 回應來自本次測試的 server，斷言維持強等值。
    final probe = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    final testUdpPort = probe.port;
    probe.close(); // RawSocket.close() 是同步 void，不可 await。
    SyncServer.instance.debugUdpPort = testUdpPort;
    await SyncServer.instance.start();
    final sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    try {
      sock.send(utf8.encode(SyncServer.discoverMagic),
          InternetAddress.loopbackIPv4, testUdpPort);
      final completer = Completer<String>();
      final sub = sock.listen((e) {
        if (e != RawSocketEvent.read) return;
        final dg = sock.receive();
        if (dg == null) return;
        try {
          completer.complete(utf8.decode(dg.data).trim());
        } catch (_) {}
      });
      final msg = await completer.future
          .timeout(const Duration(seconds: 5), onTimeout: () => '');
      await sub.cancel();
      expect(msg.startsWith(SyncServer.herePrefix), true, reason: msg);
      final parts = msg.split('|');
      expect(int.tryParse(parts[1]), SyncServer.instance.port);
    } finally {
      sock.close();
    }
  });

  test('下載 + diff 收斂 + mtime 對齊', () async {
    await SyncServer.instance.start();
    final host = await SyncClient.ping('127.0.0.1', SyncServer.instance.port);
    expect(host, isNotNull);
    final remote = await SyncClient.fetchTracks(host!);

    // 本機是空的 → 全缺。
    final localEmpty = <String, (int size, int mtime)>{};
    expect(SyncClient.diff(remote, localEmpty).length, 3);

    // 切到「手機」目錄，跑真正的下載（server 用 override 續服電腦目錄）。
    ConfigService.instance.config =
        AppConfig(basePath: phoneDir.path, language: 'zh-TW');
    SyncServer.instance.debugMusicRoot =
        '${musicDir.path}${Platform.pathSeparator}';
    for (final t in remote) {
      String? err;
      final ok = await SyncClient.download(host, t, onError: (m) => err = m);
      // ignore: avoid_print
      print('DL ${t.path} ok=$ok err=$err');
      expect(ok, true, reason: t.path);
    }

    // 位元組與電腦端一致。
    for (final t in remote) {
      final relParts = t.path.split('/');
      final src = File(
          '${musicDir.path}${Platform.pathSeparator}${relParts.join(Platform.pathSeparator)}');
      final dst = File(
          '${phoneDir.path}${Platform.pathSeparator}library${Platform.pathSeparator}tracks${Platform.pathSeparator}${relParts.join(Platform.pathSeparator)}');
      expect(await dst.exists(), true);
      expect(await dst.length(), await src.length());
    }

    // 索引重建 → diff 為空；再跑一次依然為空（冪等）。
    var idx = await SyncClient.localIndex();
    expect(SyncClient.diff(remote, idx), isEmpty);
    idx = await SyncClient.localIndex();
    expect(SyncClient.diff(remote, idx), isEmpty);
  });

  test('歌單同步：清單＋下載 m3u8（含目錄穿越拒絕）', () async {
    // 電腦端擺兩個歌單（含一個 urlNames 對照）。
    final plDir =
        Directory('${musicDir.parent.path}${Platform.pathSeparator}playlists');
    await plDir.create(recursive: true);
    await File('${plDir.path}${Platform.pathSeparator}我的歌單.m3u8')
        .writeAsString('#EXTM3U\n#EXTINF:-1,歌1\n../music/歌1.mp3\n');
    await File('${plDir.path}${Platform.pathSeparator}_Unsorted.m3u8')
        .writeAsString('#EXTM3U\n');
    ConfigService.instance.config = AppConfig(
      basePath: musicDir.parent.path,
      language: 'zh-TW',
      urlNames: {'https://open.spotify.com/playlist/abc': '我的歌單'},
    );
    await SyncServer.instance.start();
    final port = SyncServer.instance.port;
    final host = await SyncClient.ping('127.0.0.1', port);
    expect(host, isNotNull);

    final lists = await SyncClient.fetchPlaylists(host!);
    expect(lists.length, 2);
    final mine = lists.firstWhere((p) => p.name == '我的歌單');
    expect(mine.url, 'https://open.spotify.com/playlist/abc');

    // 切到「手機」目錄下載。
    ConfigService.instance.config =
        AppConfig(basePath: phoneDir.path, language: 'zh-TW');
    SyncServer.instance.debugMusicRoot =
        '${musicDir.path}${Platform.pathSeparator}';
    SyncServer.instance.debugPlaylistsRoot = plDir.path;
    final ok = await SyncClient.downloadPlaylist(host, '我的歌單');
    expect(ok, true);
    final saved = File(
        '${phoneDir.path}${Platform.pathSeparator}library${Platform.pathSeparator}playlists${Platform.pathSeparator}我的歌單.m3u8');
    expect(await saved.exists(), true);
    expect(await saved.length(), greaterThan(0));

    // 目錄穿越必須拒絕（403/404，不吐檔案）。
    final client = HttpClient();
    try {
      final req = await client.getUrl(
          Uri.parse('http://127.0.0.1:$port/playlist/..%2Fsecret'));
      final resp = await req.close();
      expect(resp.statusCode == HttpStatus.forbidden ||
          resp.statusCode == HttpStatus.notFound, true);
      await resp.drain();
      final req2 = await client.getUrl(
          Uri.parse('http://127.0.0.1:$port/playlist/不存在的歌單'));
      final resp2 = await req2.close();
      expect(resp2.statusCode, HttpStatus.notFound);
      await resp2.drain();
    } finally {
      client.close();
    }
  });

  test('配對回應帶區網清單與隧道網址，connectBest 區網優先命中', () async {
    ConfigService.instance.config.syncServerToken = 'test-token-1234567890';
    ConfigService.instance.config.syncRemoteUrl = 'https://sync.example.invalid';
    await SyncServer.instance.start();
    final port = SyncServer.instance.port;
    final code = SyncServer.instance.createPairCode();
    final url = 'http://127.0.0.1:$port/auth/connect/$code';
    final r = await SyncClient.redeemPair(url);
    expect(r, isNotNull);
    expect(r!.token, 'test-token-1234567890');
    expect(r.tunnel, 'https://sync.example.invalid');
    expect(r.lan, isA<List<String>>());
    // 存下區網基址後自動選路應命中本機（不需 UDP、不走假隧道）。
    ConfigService.instance.config.syncLanHosts = ['http://127.0.0.1:$port'];
    final h = await SyncClient.connectBest(tryDiscover: false);
    expect(h, isNotNull);
    expect(h!.kindLabel, '區網直連');
    // 基址正規化：裸 ip:port 補 http，完整網址去尾斜線。
    expect(SyncClient.baseOf('127.0.0.1:15487/'), 'http://127.0.0.1:15487');
    expect(SyncClient.baseOf('https://sync.example.com/'),
        'https://sync.example.com');
  });

  test('舊版只有最後連線位址時 connectBest 也能續連', () async {
    ConfigService.instance.config.syncServerToken = 'test-token-1234567890';
    await SyncServer.instance.start();
    final port = SyncServer.instance.port;
    // 模擬升級前：沒有區網清單與遠端網址，只有 lastSyncHost。
    ConfigService.instance.config.syncLanHosts = [];
    ConfigService.instance.config.syncRemoteUrl = '';
    ConfigService.instance.config.lastSyncHost = '127.0.0.1:$port';
    final h = await SyncClient.connectBest(tryDiscover: false);
    expect(h, isNotNull);
    expect(h!.kindLabel, '區網直連');
  });

  test('MCP 控制伺服器：auth 與唯讀端點', () async {
    await SyncServer.instance.start();
    final srv = SyncServer.instance;
    expect(srv.isControlRunning, isTrue);
    expect(srv.controlPort, greaterThan(0));
    final token = ConfigService.instance.config.syncServerToken;
    expect(token, isNotEmpty);

    // 歌單搜尋夾具（setUp 只建音樂目錄，歌單目錄自己補）。
    final plDir = Directory(ConfigService.instance.config.playlistsPath);
    await plDir.create(recursive: true);
    await File('${plDir.path}${Platform.pathSeparator}我的歌單.m3u8')
        .writeAsString('#EXTM3U\n');

    final client = HttpClient();
    try {
      Future<(int, dynamic)> req(String path,
          {bool authed = true, String? body}) async {
        final r = await client.openUrl(body != null ? 'POST' : 'GET',
            Uri.parse('http://127.0.0.1:${srv.controlPort}$path'));
        if (authed) r.headers.set('x-sync-token', token);
        if (body != null) {
          r.headers.contentType = ContentType.json;
          r.write(body);
        }
        final resp = await r.close();
        final text = await resp.transform(utf8.decoder).join();
        dynamic decoded;
        try {
          decoded = jsonDecode(text);
        } catch (_) {
          decoded = text;
        }
        return (resp.statusCode, decoded);
      }

      final (c401, _) = await req('/control/state', authed: false);
      expect(c401, 401);

      final (cState, state) = await req('/control/state');
      expect(cState, 200);
      expect(state['isPlaying'], isFalse);

      final (cSearch, search) =
          await req('/control/search?q=${Uri.encodeComponent('歌1')}');
      expect(cSearch, 200);
      expect((search['tracks'] as List).length, 1);
      expect(search['tracks'][0]['title'], '歌手A');

      final (cPl, pl) = await req(
          '/control/search?q=${Uri.encodeComponent('我的')}');
      expect(cPl, 200);
      expect(pl['playlists'], contains('我的歌單'));

      final (cPipe, pipe) = await req('/control/pipeline/status');
      expect(cPipe, 200);
      expect(pipe['running'], isFalse);

      final (cBad, _) = await req('/control/pipeline/start',
          body: '{"target":"bogus"}');
      expect(cBad, 400);
    } finally {
      client.close(force: true);
    }
  });

  test('舊佈局遷移：music/playlists/Lyrics 改名至新結構', () async {
    final tmp = await Directory.systemTemp.createTemp('sync_migrate_');
    try {
      final base = tmp.path;
      final sep = Platform.pathSeparator;
      final oldMusic = Directory('$base${sep}music');
      await oldMusic.create(recursive: true);
      await File('$base${sep}music${sep}歌A.mp3').writeAsBytes([1, 2, 3]);
      final oldPl = Directory('$base${sep}playlists');
      await oldPl.create(recursive: true);
      await File('$base${sep}playlists${sep}清單.m3u8')
          .writeAsString('#EXTM3U\n');
      final oldLyrics = Directory('$base${sep}Lyrics');
      await oldLyrics.create(recursive: true);
      await File('$base${sep}Lyrics${sep}x.lrc')
          .writeAsString('[00:01.00]hi');

      ConfigService.instance.config =
          AppConfig(basePath: base, language: 'zh-TW');

      final lib = await SyncClient.ensureLocalLibrary();
      expect(lib.path, '$base${sep}library${sep}tracks');
      expect(File('${lib.path}${sep}歌A.mp3').existsSync(), true);
      final idx = await SyncClient.localIndex();
      expect(idx.keys, contains('歌a'));

      final pls = await SyncClient.ensureLocalPlaylists();
      expect(pls.path, '$base${sep}library${sep}playlists');
      expect(File('${pls.path}${sep}清單.m3u8').existsSync(), true);

      expect(
          File('$base${sep}data${sep}lyrics${sep}x.lrc').existsSync(), true);
      expect(ConfigService.instance.config.lyricsPath,
          '$base${sep}data${sep}lyrics');
      expect(ConfigService.instance.config.musicPath, lib.path);
    } finally {
      await tmp.delete(recursive: true);
    }
  });
}
