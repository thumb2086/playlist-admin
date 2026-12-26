import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/services/config_service.dart';
import 'package:playlist_admin/services/favorites_service.dart';
import 'package:playlist_admin/services/fs_paths.dart';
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
    bool love = true,
    String lb = 'lb-token-測試',
    String lfmKey = 'lfm-key',
    String lfmSecret = 'lfm-secret',
    String lfmSk = 'lfm-sk',
  }) =>
      AppConfig(
        basePath: tmp.path,
        scrobbleEnabled: enabled,
        scrobbleLove: love,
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
    test('round-trip：新欄位 toJson→fromJson 不變（含 R18 scrobbleLove）', () {
      final c = makeCfg();
      final back = AppConfig.fromJson(
          jsonDecode(jsonEncode(c.toJson())) as Map<String, dynamic>);
      expect(back.scrobbleEnabled, true);
      expect(back.scrobbleLove, true);
      expect(back.scrobbleLbToken, 'lb-token-測試');
      expect(back.scrobbleLfmApiKey, 'lfm-key');
      expect(back.scrobbleLfmSecret, 'lfm-secret');
      expect(back.scrobbleLfmSk, 'lfm-sk');
      // scrobbleLove=false 也要 round-trip 不變。
      final c2 = makeCfg(love: false);
      final back2 = AppConfig.fromJson(
          jsonDecode(jsonEncode(c2.toJson())) as Map<String, dynamic>);
      expect(back2.scrobbleLove, isFalse);
    });

    test('舊設定檔（無 scrobble 鍵）→ 預設關＋空憑證', () {
      final back = AppConfig.fromJson(jsonDecode('{}') as Map<String, dynamic>);
      expect(back.scrobbleEnabled, isFalse);
      expect(back.scrobbleLove, isFalse);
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
        'scrobble_love': true,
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
      // R18：scrobble_love 是旗標非憑證——不在敏感清單，保持明文。
      expect(json['scrobble_love'], isTrue);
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

  // ────────────── R18 Love 同步（track.love／track.unlove）──────────────

  group('R18 Love：payload 組裝', () {
    test('track.love：api_sig＝md5(字母序 name+value＋secret)；'
        'format 不參與簽名（authspec §8）', () {
      final params = buildLastfmLoveParams(
        apiKey: 'key123',
        secret: 's3cret',
        sk: 'sk456',
        artist: '周杰倫',
        track: '晴天',
        method: 'track.love',
      );
      // 鍵字母序（ASCII）：api_key, artist, method, sk, track——手寫期望
      // 串證明字序與串接規則（照 R11 track.scrobble 同款作法）。
      const expectedPlain =
          'api_keykey123artist周杰倫methodtrack.lovesksk456track晴天s3cret';
      expect(
        params['api_sig'],
        md5.convert(utf8.encode(expectedPlain)).toString(),
        reason: '簽名字串應為字母序參數＋secret 的 md5',
      );
      expect(params['api_sig'], hasLength(32));
      expect(params['method'], 'track.love');
      expect(params['api_key'], 'key123');
      expect(params['sk'], 'sk456');
      expect(params['artist'], '周杰倫');
      expect(params['track'], '晴天');
      expect(params['format'], 'json', reason: 'format=json 隨 body 送出');
      expect(expectedPlain.contains('format'), isFalse,
          reason: 'format 不參與簽章');
      expect(expectedPlain.contains('api_sig'), isFalse,
          reason: 'api_sig 不參與自身簽章');
    });

    test('track.unlove：僅 method 不同 → 簽名隨之不同', () {
      final love = buildLastfmLoveParams(
        apiKey: 'k', secret: 's', sk: 'sk',
        artist: 'A', track: 'T', method: 'track.love',
      );
      final unlove = buildLastfmLoveParams(
        apiKey: 'k', secret: 's', sk: 'sk',
        artist: 'A', track: 'T', method: 'track.unlove',
      );
      expect(unlove['method'], 'track.unlove');
      expect(love['api_sig'], isNot(equals(unlove['api_sig'])));
    });
  });

  group('R18 Love：閘門未過＝零網路請求', () {
    test('scrobbleLove 關（總開關開＋憑證齊）→ 零請求回 false', () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response('{"ok":1}', 200);
      });
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(love: false),
        online: () => true,
      );
      expect(await svc.loveTrack('晴天', '周杰倫'), isFalse);
      expect(await svc.unloveTrack('晴天', '周杰倫'), isFalse);
      expect(requests, isEmpty, reason: 'love 獨立開關關＝零網路請求');
    });

    test('scrobbleEnabled 關（love 開＋憑證齊）→ 零請求', () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response('{"ok":1}', 200);
      });
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(enabled: false),
        online: () => true,
      );
      expect(await svc.loveTrack('晴天', '周杰倫'), isFalse);
      expect(requests, isEmpty, reason: '總開關關＝零網路請求');
    });

    test('LFM 三欄缺一（sk 空）→ 零請求', () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response('{"ok":1}', 200);
      });
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(lfmSk: ''),
        online: () => true,
      );
      expect(await svc.loveTrack('晴天', '周杰倫'), isFalse);
      expect(requests, isEmpty, reason: '憑證不齊＝零網路請求');
    });

    test('title 空／artist 空 → 零請求', () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response('{"ok":1}', 200);
      });
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(),
        online: () => true,
      );
      expect(await svc.loveTrack('', '周杰倫'), isFalse);
      expect(await svc.loveTrack('晴天', ''), isFalse);
      expect(await svc.unloveTrack('  ', '周杰倫'), isFalse,
          reason: '空白字串視同空');
      expect(requests, isEmpty, reason: '空欄＝零網路請求');
    });

    test('離線（已量測）→ 零請求回 false', () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response('{"ok":1}', 200);
      });
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(),
        online: () => false,
      );
      expect(await svc.loveTrack('晴天', '周杰倫'), isFalse);
      expect(requests, isEmpty, reason: '離線不打 love 請求（也不進緩衝）');
    });
  });

  group('R18 Love：發送與 fire-and-forget 取捨', () {
    test('成功：loveTrack→track.love、unloveTrack→track.unlove，'
        '都 POST 到 ws.audioscrobbler.com', () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response('{"ok":1}', 200);
      });
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(),
        online: () => true,
      );
      expect(await svc.loveTrack('晴天', '周杰倫'), isTrue);
      expect(await svc.unloveTrack('晴天', '周杰倫'), isTrue);
      expect(requests, hasLength(2));
      expect(
          requests.every((r) => r.url.host == 'ws.audioscrobbler.com'),
          isTrue);
      final b1 = Uri.splitQueryString(requests.first.body);
      expect(b1['method'], 'track.love');
      expect(b1['track'], '晴天');
      expect(b1['artist'], '周杰倫');
      expect(b1['api_key'], 'lfm-key');
      expect(b1['sk'], 'lfm-sk');
      expect(b1['api_sig'], hasLength(32));
      expect(b1['format'], 'json');
      expect(
          Uri.splitQueryString(requests.last.body)['method'], 'track.unlove');
    });

    test('失敗：HTTP 500 → 回 false 且不進離線緩衝（冪等可重按，v1 不補送）',
        () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response('{"error":11,"message":"Service Offline"}', 500);
      });
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(),
        online: () => true,
      );
      expect(await svc.loveTrack('晴天', '周杰倫'), isFalse);
      expect(requests, hasLength(1));
      expect(File(queuePath()).existsSync(), isFalse,
          reason: 'love 不進離線緩衝（與聽歌記錄不同）');
      expect(await svc.queuedCount, 0);
    });

    test('love/unlove 的 log 不含任何憑證值', () async {
      LogManager.instance.enable(tmp.path);
      final client = MockClient((req) async => http.Response('{"ok":1}', 200));
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(),
        online: () => true,
      );
      expect(await svc.loveTrack('晴天', '周杰倫'), isTrue);
      expect(await svc.unloveTrack('晴天', '周杰倫'), isTrue);
      await LogManager.instance.flushNow();
      final logDir = Directory('${tmp.path}${Platform.pathSeparator}data'
          '${Platform.pathSeparator}logs');
      final logText = logDir.listSync().firstWhere((f) => f is File).path;
      final content = File(logText).readAsStringSync();
      expect(content, contains('晴天'));
      for (final secret in ['lfm-key', 'lfm-secret', 'lfm-sk']) {
        expect(content.contains(secret), isFalse,
            reason: 'love log 不得出現 token 值');
      }
    });
  });

  group('R18 Love：FavoritesService 整合（toggle 單一入口接線）', () {
    setUp(() {
      // FavoritesService._filePath 讀 ConfigService.instance.config
      // 的 playlistsPath——指到暫存目錄（照 smart_playlists_test 同款）。
      ConfigService.instance.config =
          AppConfig(basePath: tmp.path, language: 'zh-TW');
      FavoritesService.loveSyncHook = null;
    });

    tearDown(() {
      FavoritesService.loveSyncHook = null;
    });

    test('temp 造檔 → toggle 加入 → fake 收到 track.love'
        '（track＝stem 前段）；回移除 → track.unlove', () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response('{"ok":1}', 200);
      });
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(),
        online: () => true,
      );
      // _syncLoveBestEffort 是 fire-and-forget：toggle 的 future 先完成、
      // love 請求後到（http mock 鏈有 microtask 跳躍，實測 toggle 返回時
      // handler 未進場）。hook 記下回傳的 future，斷言前 await——驗證
      // 「本機先落地→稍後上報」的接線，不賭排程時序。
      final loveFutures = <Future<bool>>[];
      FavoritesService.loveSyncHook = (title, artist, loved) {
        final f = loved
            ? svc.loveTrack(title, artist)
            : svc.unloveTrack(title, artist);
        loveFutures.add(f);
        return f;
      };

      // 使用者實機同款新結構：library/tracks/，檔名慣例「曲名 - 歌手」。
      final tracksDir = Directory(
          joinPath(joinPath(tmp.path, 'library'), 'tracks'))
        ..createSync(recursive: true);
      final songPath = joinPath(tracksDir.path, '晴天 - 周杰倫.mp3');
      File(songPath).writeAsStringSync('x');

      final nowFav = await FavoritesService.toggle(songPath);
      expect(nowFav, isTrue, reason: '本機 ♥ 加入照常');
      await Future.wait(loveFutures);
      expect(requests, hasLength(1));
      final b = Uri.splitQueryString(requests.first.body);
      expect(b['method'], 'track.love');
      expect(b['track'], '晴天',
          reason: 'title＝titleFromPath 取 stem 前段（R13 段序）');
      expect(b['artist'], '周杰倫');
      expect(requests.first.url.host, 'ws.audioscrobbler.com');

      final nowFav2 = await FavoritesService.toggle(songPath);
      expect(nowFav2, isFalse, reason: '本機 ♥ 移除照常');
      await Future.wait(loveFutures);
      expect(requests, hasLength(2));
      expect(
          Uri.splitQueryString(requests.last.body)['method'], 'track.unlove');
    });

    test('服務閘門關（scrobbleLove=false）→ toggle 照常改本機、零網路請求',
        () async {
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response('{"ok":1}', 200);
      });
      // 總開關開＋憑證齊，但 love 獨立開關關——服務內部閘門直接 no-op。
      final svc = ScrobbleService(
        client: client,
        basePath: tmp.path,
        config: makeCfg(love: false),
        online: () => true,
      );
      FavoritesService.loveSyncHook = (title, artist, loved) =>
          loved ? svc.loveTrack(title, artist) : svc.unloveTrack(title, artist);

      final songPath = joinPath(tmp.path, '晴天 - 周杰倫.mp3');
      expect(await FavoritesService.toggle(songPath), isTrue);
      expect(await FavoritesService.toggle(songPath), isFalse);
      expect(requests, isEmpty, reason: 'love 開關關＝fake 零呼叫');
      // 本機 ♥ 狀態確實有落地（與網路無關）。
      expect(await FavoritesService.isFavorite(songPath), isFalse);
    });

    test('「曲名 - 歌手」字串入口（player bar 同款形狀）→ 切分一致', () async {
      final calls = <String>[];
      FavoritesService.loveSyncHook = (title, artist, loved) async {
        calls.add('$title|$artist|$loved');
        return true;
      };
      await FavoritesService.toggle('晴天 - 周杰倫');
      expect(calls, ['晴天|周杰倫|true'],
          reason: '字串入口切分與絕對路徑入口一致（R13 段序）');
      // 純字串經 File().absolute 落在 basePath（tmp）之外：safeJoinWithin
      // 防目錄穿越（ddd5a41 安全加固，R18 前既有行為）會在 load() 丟掉
      // 該條目——第二次 toggle 讀回空集合＝再次「加入＋love」。
      // Last.fm track.love 冪等無害；本機 ♥ 行為與 v2.18.31 完全相同
      // （R18 紅線：零改變，此斷言如實鎖定現況）。
      await FavoritesService.toggle('晴天 - 周杰倫');
      expect(calls, ['晴天|周杰倫|true', '晴天|周杰倫|true']);
    });

    test('artist 切空（串流形狀「晴天 - 」）→ hook 零呼叫', () async {
      var called = 0;
      FavoritesService.loveSyncHook = (title, artist, loved) async {
        called++;
        return true;
      };
      await FavoritesService.toggle('晴天 - ');
      expect(called, 0, reason: 'artistFromPath 切空＝服務層前攔截');
    });
  });
}
