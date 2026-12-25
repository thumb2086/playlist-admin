import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/services/config_service.dart';
import 'package:playlist_admin/services/log_manager.dart';
import 'package:playlist_admin/services/scrobble_service.dart';
import 'package:playlist_admin/services/secret_protector.dart';

/// R11 Scrobble：
/// - 觸發判定純函式（Last.fm 官方 50%／4 分鐘標準，先到者）
/// - LB／LFM payload 組裝（LFM api_sig＝md5(字母序參數+secret)，
///   authspec §8 手寫期望字串斷言字序）
/// - 紅線：未開總開關／無 token＝零網路請求（注入 fake client 計數）
/// - 每曲一次（_lastScrobbledKey＝path+title，換曲重置）
/// - 離線進緩衝、回線補送、失敗保留、500 筆 FIFO 截斷
/// - config 新欄位 round-trip＋敏感清單（protectSensitive 行為）
/// 真實網路不測（CI 環境網路不可控）；服務走 R6 建構注入模式。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('pa_scrobble_');
  });

  tearDown(() async {
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  /// 服務方法皆回傳 Future，直接 await 即可等上報與緩衝寫檔落地。

  AppConfig makeCfg({
    bool enabled = true,
    String lb = 'lb-token-測試',
    String lfmKey = 'lfm-key',
    String lfmSecret = 'lfm-secret',
    String lfmSk = 'lfm-sk',
  }) =>
      AppConfig(
        basePath: tmp.path,
        scrobbleEnabled: enabled,
        scrobbleLbToken: lb,
        scrobbleLfmApiKey: lfmKey,
        scrobbleLfmSecret: lfmSecret,
        scrobbleLfmSk: lfmSk,
      );

  ScrobbleTrackState state({
    String path = 'a.mp3',
    String title = '晴天',
    String artist = '周杰倫',
    bool playing = true,
    int positionMs = 60000,
    int durationMs = 100000,
  }) =>
      ScrobbleTrackState(
        path: path,
        title: title,
        artist: artist,
        album: '',
        isPlaying: playing,
        positionMs: positionMs,
        durationMs: durationMs,
      );

  String queuePath() =>
      '${tmp.path}${Platform.pathSeparator}data${Platform.pathSeparator}scrobble_queue.json';

  List<dynamic> readQueue() =>
      jsonDecode(File(queuePath()).readAsStringSync()) as List<dynamic>;

  group('scrobbleEligible（Last.fm 官方 50%／4 分鐘標準）', () {
    test('長度未知（<=0，如部分串流）→ 只看 4 分鐘門檻', () {
      expect(scrobbleEligible(playedMs: 0, durationMs: 0), isFalse);
      expect(scrobbleEligible(playedMs: 239999, durationMs: 0), isFalse);
      expect(scrobbleEligible(playedMs: 240000, durationMs: 0), isTrue);
      expect(scrobbleEligible(playedMs: 240001, durationMs: -1), isTrue);
    });

    test('短歌（3 分鐘）：一半 90 秒先到', () {
      const d = 180000; // 50% = 90000ms
      expect(scrobbleEligible(playedMs: 89999, durationMs: d), isFalse);
      expect(scrobbleEligible(playedMs: 90000, durationMs: d), isTrue);
    });

    test('長歌（10 分鐘）：4 分鐘先於一半觸發（先到者）', () {
      const d = 600000; // 50% = 300000ms > 4min
      expect(scrobbleEligible(playedMs: 239999, durationMs: d), isFalse);
      expect(scrobbleEligible(playedMs: 240000, durationMs: d), isTrue);
      // 播到一半當然也算（4 分鐘早已過）。
      expect(scrobbleEligible(playedMs: 300000, durationMs: d), isTrue);
    });

    test('邊界：零播放不觸發；極短音檔播 1ms 即過半', () {
      expect(scrobbleEligible(playedMs: 0, durationMs: 100000), isFalse);
      expect(scrobbleEligible(playedMs: 1, durationMs: 1), isTrue);
    });
  });

  group('payload 組裝', () {
    test('ListenBrainz：listen_type=single、恰一筆、官方欄位齊全', () {
      final body = buildListenBrainzBody(
        track: '晴天',
        artist: '周杰倫',
        album: '葉惠美',
        durationMs: 269000,
        listenedAt: 1700000000,
      );
      expect(body['listen_type'], 'single');
      final payload = body['payload'] as List<dynamic>;
      expect(payload, hasLength(1));
      final l = payload.first as Map<String, dynamic>;
      expect(l['listened_at'], 1700000000);
      final meta = l['track_metadata'] as Map<String, dynamic>;
      expect(meta['track_name'], '晴天');
      expect(meta['artist_name'], '周杰倫');
      expect(meta['release_name'], '葉惠美');
      final add = meta['additional_info'] as Map<String, dynamic>;
      expect(add['duration_ms'], 269000);
      expect(add['submission_client'], 'playlist-admin');
    });

    test('ListenBrainz：空專輯／零長度不帶選用欄位', () {
      final body = buildListenBrainzBody(
        track: 'T',
        artist: 'A',
        durationMs: 0,
        listenedAt: 1,
      );
      final meta =
          (body['payload'] as List<dynamic>).first as Map<String, dynamic>;
      final m = meta['track_metadata'] as Map<String, dynamic>;
      expect(m.containsKey('release_name'), isFalse);
      expect((m['additional_info'] as Map).containsKey('duration_ms'), isFalse);
    });

    test('Last.fm：api_sig＝md5(字母序 name+value 串接＋secret)，'
        'api_sig 自身不參與', () {
      final params = buildLastfmParams(
        apiKey: 'key123',
        secret: 's3cret',
        sk: 'sk456',
        artist: '周杰倫',
        track: '晴天',
        timestamp: 1700000000,
        album: '葉惠美',
        durationSec: 269,
      );
      // 鍵字母序（ASCII）：album, api_key, artist, duration, method, sk,
      // timestamp, track——手寫期望串證明字序與串接規則（authspec §8）。
      const expectedPlain =
          'album葉惠美api_keykey123artist周杰倫duration269methodtrack.scrobble'
          'sksk456timestamp1700000000track晴天s3cret';
      expect(
        params['api_sig'],
        md5.convert(utf8.encode(expectedPlain)).toString(),
        reason: '簽名字串應為字母序參數＋secret 的 md5',
      );
      expect(params['api_sig'], hasLength(32));
      expect(params['method'], 'track.scrobble');
      expect(params['sk'], 'sk456');
      expect(params['timestamp'], '1700000000');
      expect(expectedPlain.contains('api_sig'), isFalse,
          reason: 'api_sig 不參與自身簽章');
    });

    test('Last.fm：無專輯／零長度時選用參數缺席（簽名隨之改變）', () {
      final withAlbum = buildLastfmParams(
        apiKey: 'k',
        secret: 's',
        sk: 'sk',
        artist: 'A',
        track: 'T',
        timestamp: 5,
        album: 'AL',
      );
      final withoutAlbum = buildLastfmParams(
        apiKey: 'k',
        secret: 's',
        sk: 'sk',
        artist: 'A',
        track: 'T',
        timestamp: 5,
      );
      expect(withAlbum['api_sig'], isNot(equals(withoutAlbum['api_sig'])));
      expect(withoutAlbum.containsKey('album'), isFalse);
      expect(withoutAlbum.containsKey('duration'), isFalse);
    });
  });

  group('紅線：未開關或無 token＝零網路請求', () {
    test('總開關關閉（token 都在）→ tick 到達門檻也零請求、零緩衝', () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response('{"status":"ok"}', 200);
      });
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(enabled: false),
        online: () => true,
        player: () => state(positionMs: 60000),
      );
      for (var i = 0; i < 3; i++) {
        await svc.handleTick();
      }
      expect(requests, isEmpty, reason: '未開總開關＝零網路請求');
      expect(File(queuePath()).existsSync(), isFalse, reason: '也不進緩衝');
    });

    test('開關開但沒填任何 token → 零請求', () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response('{"status":"ok"}', 200);
      });
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(lb: '', lfmKey: '', lfmSecret: '', lfmSk: ''),
        online: () => true,
        player: () => state(positionMs: 60000),
      );
      await svc.handleTick();
      expect(requests, isEmpty, reason: '無任何憑證＝零網路請求');
    });

    test('只填 ListenBrainz → 只打 ListenBrainz 一個請求', () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response('{"status":"ok"}', 200);
      });
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(lfmKey: '', lfmSecret: '', lfmSk: ''),
        online: () => true,
        player: () => state(positionMs: 60000),
      );
      await svc.handleTick();
      expect(requests, hasLength(1));
      expect(requests.first.url.host, 'api.listenbrainz.org');
      expect(requests.first.headers['authorization'], 'Token lb-token-測試');
    });

    test('Last.fm 三件套缺 secret → 視同沒填（不打 LFM）', () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response('{"status":"ok"}', 200);
      });
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(lfmSecret: ''), // key＋sk 在、secret 缺
        online: () => true,
        player: () => state(positionMs: 60000),
      );
      await svc.handleTick();
      expect(requests, hasLength(1));
      expect(requests.first.url.host, 'api.listenbrainz.org');
    });
  });

  group('每曲一次（_lastScrobbledKey＝path+title，換曲重置）', () {
    test('同一首連續 tick 只報一次；未達門檻前不報', () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response('{"status":"ok"}', 200);
      });
      var st = state(positionMs: 10000); // 未過半
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(lfmKey: '', lfmSecret: '', lfmSk: ''),
        online: () => true,
        player: () => st,
      );
      await svc.handleTick();
      expect(requests, isEmpty, reason: '未達 50% 不報');

      st = state(positionMs: 60000); // 過半 → 報
      await svc.handleTick();
      expect(requests, hasLength(1));

      st = state(positionMs: 70000); // 同一首再 tick → 不重複
      await svc.handleTick();
      expect(requests, hasLength(1));

      st = state(positionMs: 500); // 同一首回跳（seek）也不重報
      await svc.handleTick();
      expect(requests, hasLength(1));

      // 換曲：新 path+title → 重新可報。
      st = state(path: 'b.mp3', title: '七里香', positionMs: 90000);
      await svc.handleTick();
      expect(requests, hasLength(2));
      final body =
          jsonDecode(requests.last.body) as Map<String, dynamic>;
      final meta = ((body['payload'] as List<dynamic>).first
          as Map<String, dynamic>)['track_metadata'] as Map<String, dynamic>;
      expect(meta['track_name'], '七里香');
    });

    test('暫停狀態不觸發；空標題不觸發', () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response('{"status":"ok"}', 200);
      });
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(),
        online: () => true,
        player: () => state(playing: false, positionMs: 60000),
      );
      await svc.handleTick();
      final svc2 = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(),
        online: () => true,
        player: () => const ScrobbleTrackState(
            path: 'a.mp3', title: '', isPlaying: true, positionMs: 60000),
      );
      await svc2.handleTick();
      expect(requests, isEmpty);
    });
  });

  group('離線緩衝與補送', () {
    test('離線 → 零請求、進緩衝；回線上事件 → 補送成功並清空', () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        // LB 回 JSON；LFM 2.0 回 XML（成功 root 帶 status="ok"）。
        return req.url.host == 'api.listenbrainz.org'
            ? http.Response('{"status":"ok"}', 200)
            : http.Response(
                '<?xml version="1.0"?><lfm status="ok"><scrobbles/></lfm>',
                200);
      });
      var online = false;
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(),
        online: () => online,
        player: () => state(positionMs: 60000),
      );
      await svc.handleTick();
      expect(requests, isEmpty, reason: '離線不打網路');
      expect(readQueue(), hasLength(1));

      online = true;
      await svc.handleConnectivityChange(); // ConnectivityService 翻轉同款入口
      expect(requests, hasLength(2), reason: '補送 LB＋LFM 各一筆');
      expect(requests.first.url.host, 'api.listenbrainz.org');
      expect(requests.last.url.host, 'ws.audioscrobbler.com');
      expect(File(queuePath()).existsSync(), isFalse,
          reason: '全成功後緩衝清空');
      expect(await svc.queuedCount, 0);
    });

    test('補送失敗 → 保留在緩衝（下輪回線再試）', () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        // 兩筆緩衝：第一筆成功、第二筆 500。
        final ok = requests.length == 1;
        return http.Response(
            ok ? '{"status":"ok"}' : 'error', ok ? 200 : 500);
      });
      var online = false;
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(lfmKey: '', lfmSecret: '', lfmSk: ''),
        online: () => online,
        player: () => state(positionMs: 60000),
      );
      await svc.handleTick(); // 進緩衝第 1 筆
      await svc.handleTick(); // key 已記 → 不會再報
      await svc.enqueueAll([
        const ScrobbleListen(
          track: '第二首',
          artist: '乙',
          durationMs: 100000,
          listenedAt: 1700000001,
          pending: [ScrobbleService.kTargetLb],
        ),
      ]);
      expect(readQueue(), hasLength(2));

      online = true;
      await svc.flushQueue();
      expect(requests, hasLength(2));
      final left = readQueue();
      expect(left, hasLength(1), reason: '失敗筆保留');
      expect(left.first['track'], '第二首');
    });

    test('緩衝上限 500 筆 FIFO 截斷（舊的先掉）', () async {
      final client = MockClient((req) async => http.Response('{}', 200));
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(),
        online: () => false,
        player: () => state(),
      );
      await svc.enqueueAll(List.generate(
        kScrobbleQueueLimit + 5,
        (i) => ScrobbleListen(
          track: '歌$i',
          artist: '藝人',
          durationMs: 1000,
          listenedAt: i,
          pending: const [ScrobbleService.kTargetLb],
        ),
      ));
      final q = readQueue();
      expect(q, hasLength(kScrobbleQueueLimit));
      expect(q.first['track'], '歌5', reason: '最舊 5 筆被 FIFO 砍掉');
      expect(q.last['track'], '歌${kScrobbleQueueLimit + 4}');
      expect(await svc.queuedCount, kScrobbleQueueLimit);
    });

    test('離線期間總開關被關 → 回線上補送直接跳過（零請求）', () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response('{"status":"ok"}', 200);
      });
      final cfg = makeCfg();
      var online = false;
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: cfg,
        online: () => online,
        player: () => state(positionMs: 60000),
      );
      await svc.handleTick();
      expect(readQueue(), hasLength(1));

      cfg.scrobbleEnabled = false; // 離線期間關掉總開關
      online = true;
      await svc.handleConnectivityChange();
      expect(requests, isEmpty, reason: '開關關＝補送也零請求');
      expect(readQueue(), hasLength(1), reason: '緩衝原封保留待重開');
    });
  });

  group('config 新欄位與 DPAPI 敏感清單', () {
    test('round-trip：5 個新欄位 toJson→fromJson 不變', () {
      final c = makeCfg();
      final back = AppConfig.fromJson(
          jsonDecode(jsonEncode(c.toJson())) as Map<String, dynamic>);
      expect(back.scrobbleEnabled, true);
      expect(back.scrobbleLbToken, 'lb-token-測試');
      expect(back.scrobbleLfmApiKey, 'lfm-key');
      expect(back.scrobbleLfmSecret, 'lfm-secret');
      expect(back.scrobbleLfmSk, 'lfm-sk');
    });

    test('舊設定檔（無 scrobble 鍵）→ 預設關＋空憑證', () {
      final back = AppConfig.fromJson(jsonDecode('{}') as Map<String, dynamic>);
      expect(back.scrobbleEnabled, isFalse);
      expect(back.scrobbleLbToken, '');
      expect(back.scrobbleLfmApiKey, '');
      expect(back.scrobbleLfmSecret, '');
      expect(back.scrobbleLfmSk, '');
    });

    test('4 個憑證欄位在敏感清單內（protectSensitive 行為）', () {
      final json = <String, dynamic>{
        'base_path': 'C:\\不該被加密',
        'groq_api_key': 'gsk_x',
        'scrobble_lb_token': 'lb-tok',
        'scrobble_lfm_api_key': 'lfm-key',
        'scrobble_lfm_secret': 'lfm-sec',
        'scrobble_lfm_sk': 'lfm-sk',
        'scrobble_enabled': true,
      };
      ConfigService.protectSensitive(json);
      // 非 Windows 維持明文；Windows（DPAPI 支援）加密成 dpapi: 前綴值。
      if (SecretProtector.isSupported) {
        expect(json['scrobble_lb_token'].toString(), startsWith('dpapi:'));
        expect(json['scrobble_lfm_api_key'].toString(), startsWith('dpapi:'));
        expect(json['scrobble_lfm_secret'].toString(), startsWith('dpapi:'));
        expect(json['scrobble_lfm_sk'].toString(), startsWith('dpapi:'));
      } else {
        expect(json['scrobble_lb_token'], 'lb-tok');
      }
      // 清單外的欄位永不被動。
      expect(json['base_path'], 'C:\\不該被加密');
      expect(json['scrobble_enabled'], isTrue);
    });

    test('unprotectSensitive：dpapi 值解回明文／明文照用', () {
      final stored = SecretProtector.protect('明文金鑰');
      final cfg = AppConfig(
        scrobbleEnabled: true,
        scrobbleLbToken: stored ?? '明文金鑰',
        scrobbleLfmSk: '舊明文照用',
      );
      ConfigService.unprotectSensitive(cfg);
      expect(cfg.scrobbleLbToken, '明文金鑰');
      expect(cfg.scrobbleLfmSk, '舊明文照用');
    });
  });

  group('日誌紅線：不輸出 token 值', () {
    test('上報與離線緩衝的 log 行不含任何憑證值', () async {
      LogManager.instance.enable(tmp.path);
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        // LB 回 JSON；LFM 2.0 回 XML（成功 root 帶 status="ok"）。
        return req.url.host == 'api.listenbrainz.org'
            ? http.Response('{"status":"ok"}', 200)
            : http.Response(
                '<?xml version="1.0"?><lfm status="ok"><scrobbles/></lfm>',
                200);
      });
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(),
        online: () => true,
        player: () => state(positionMs: 60000),
      );
      await svc.handleTick();
      expect(requests, isNotEmpty);
      // LogManager 常駐 sink 5 秒才批次落盤：手動 flush 後再讀。
      await LogManager.instance.flushNow();
      final logDir = Directory('${tmp.path}${Platform.pathSeparator}data'
          '${Platform.pathSeparator}logs');
      final logText = logDir.listSync().firstWhere((f) => f is File).path;
      final content = File(logText).readAsStringSync();
      expect(content, contains('晴天'));
      for (final secret in [
        'lb-token-測試',
        'lfm-key',
        'lfm-secret',
        'lfm-sk',
      ]) {
        expect(content.contains(secret), isFalse,
            reason: 'log 不得出現 token 值');
      }
    });
  });
}
