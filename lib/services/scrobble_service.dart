import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../models/config_model.dart';
import 'config_service.dart';
import 'connectivity_service.dart';
import 'fs_paths.dart';
import 'log_manager.dart';
import 'player_controller.dart';

/// R11 Scrobble：把聽過的歌上報到 ListenBrainz＋Last.fm（填哪個報哪個，
/// 兩個都填就都報；不填任何 token 或總開關關閉＝零上報）。
///
/// 觸發標準＝Last.fm 官方：播滿曲目一半或 4 分鐘（先到者）。
/// 單發失敗或離線 → 進 `data/scrobble_queue.json` 緩衝（上限 500 筆 FIFO），
/// 回線上事件一次補完、失敗保留。全程只讀 PlayerController 狀態（addListener），
/// 不動播放核心；失敗不炸播放。
///
/// 紅線：未開關或無 token＝零網路請求（tick 與發送層雙重保證＋測試斷言）；
/// 日誌不含任何 token 值。
const int kScrobbleQueueLimit = 500;

/// 觸發判定（純函式，Last.fm 官方 scrobble 標準）：
/// - [durationMs] <= 0（長度未知，如部分串流）→ 只看 4 分鐘；
/// - 否則 `playedMs >= durationMs*0.5` 或 `>= 4min`，先到者觸發。
bool scrobbleEligible({required int playedMs, required int durationMs}) {
  const fourMinMs = 4 * 60 * 1000;
  if (playedMs >= fourMinMs) return true;
  if (durationMs <= 0) return false;
  // 整數運算等價 playedMs >= durationMs * 0.5（避免浮點誤差）。
  return playedMs * 2 >= durationMs;
}

/// Last.fm 2.0 簽章（authspec §8）：參數按鍵名字母排序（ASCII）、
/// 以 `<name><value>` 串接、尾接 secret，取 md5（32 字元小寫 hex）。
/// `format`／`callback` 不參與（本服務不送這兩個參數）；
/// `api_sig` 本身也不參與（它由本函式產出後才附加）。
String lastfmApiSignature(Map<String, String> params, String secret) {
  final keys = params.keys.toList()..sort();
  final buf = StringBuffer();
  for (final k in keys) {
    buf.write(k);
    buf.write(params[k]);
  }
  buf.write(secret);
  return md5.convert(utf8.encode(buf.toString())).toString();
}

/// ListenBrainz submit-listens請求體（官方 JSON 文件格式）：
/// listen_type=single、payload 恰一筆，含 track_name／artist_name／
/// listened_at（播放開始的 UNIX 秒）。
Map<String, dynamic> buildListenBrainzBody({
  required String track,
  required String artist,
  String album = '',
  int durationMs = 0,
  required int listenedAt,
}) {
  return {
    'listen_type': 'single',
    'payload': [
      {
        'listened_at': listenedAt,
        'track_metadata': {
          'track_name': track,
          'artist_name': artist,
          if (album.isNotEmpty) 'release_name': album,
          'additional_info': {
            'media_player': 'playlist-admin',
            'submission_client': 'playlist-admin',
            if (durationMs > 0) 'duration_ms': durationMs,
          },
        },
      }
    ],
  };
}

/// Last.fm track.scrobble 參數組裝（單筆免陣列註標）：
/// 回傳含 `api_sig` 的完整參數表（POST body 用，method 一併入 body）。
Map<String, String> buildLastfmParams({
  required String apiKey,
  required String secret,
  required String sk,
  required String artist,
  required String track,
  required int timestamp,
  String album = '',
  int durationSec = 0,
}) {
  final params = <String, String>{
    'method': 'track.scrobble',
    'api_key': apiKey,
    'sk': sk,
    'artist': artist,
    'track': track,
    'timestamp': '$timestamp',
    if (album.isNotEmpty) 'album': album,
    if (durationSec > 0) 'duration': '$durationSec',
  };
  params['api_sig'] = lastfmApiSignature(params, secret);
  return params;
}

/// R18 Last.fm track.love／track.unlove 參數組裝：與 buildLastfmParams
/// 同款組法（api_sig 由 [lastfmApiSignature] 產出後附加）。
/// `format=json` 不參與簽名（authspec §8；R11 註解同款規則），
/// 簽名算完才附加進 body。
Map<String, String> buildLastfmLoveParams({
  required String apiKey,
  required String secret,
  required String sk,
  required String artist,
  required String track,
  required String method, // track.love／track.unlove
}) {
  final params = <String, String>{
    'method': method,
    'api_key': apiKey,
    'sk': sk,
    'artist': artist,
    'track': track,
  };
  params['api_sig'] = lastfmApiSignature(params, secret);
  params['format'] = 'json';
  return params;
}

/// Last.fm 2.0 回應判定（love/unlove 用；pylast 同款寬鬆度）：
/// 錯誤體 JSON=`{"error":N,...}`（新行為伴隨非 200；舊行為 200）或
/// 舊 XML `<lfm status="failed">`；成功＝200 且無錯誤特徵
/// （成功體形狀隨版本可能是 `{"ok":1}`、空物件或 XML ok，皆容）。
bool lastfmOk(http.Response resp) {
  if (resp.statusCode != 200) return false;
  if (resp.body.contains('"error"')) return false;
  if (resp.body.contains('status="failed"')) return false;
  return true;
}

/// 播放器狀態快照（tick 讀取用；測試注入替代來源，見 [ScrobbleService]）。
class ScrobbleTrackState {
  final String path; // 目前播放檔案路徑（無佇列時空字串）
  final String title;
  final String artist;
  final String album;
  final bool isPlaying;
  final int positionMs;
  final int durationMs;
  const ScrobbleTrackState({
    this.path = '',
    required this.title,
    this.artist = '',
    this.album = '',
    this.isPlaying = false,
    this.positionMs = 0,
    this.durationMs = 0,
  });
}

/// 緩衝佇列的一筆聽歌紀錄：[pending] 是還沒送成功的服務代號
/// （`lb`／`lfm`），全送成功後從佇列移除。
class ScrobbleListen {
  final String track;
  final String artist;
  final String album;
  final int durationMs;
  final int listenedAt; // 播放開始的 UNIX 秒
  final List<String> pending;
  const ScrobbleListen({
    required this.track,
    required this.artist,
    this.album = '',
    this.durationMs = 0,
    required this.listenedAt,
    required this.pending,
  });

  ScrobbleListen withPending(List<String> value) => ScrobbleListen(
        track: track,
        artist: artist,
        album: album,
        durationMs: durationMs,
        listenedAt: listenedAt,
        pending: value,
      );

  Map<String, dynamic> toJson() => {
        'track': track,
        'artist': artist,
        'album': album,
        'durationMs': durationMs,
        'listenedAt': listenedAt,
        'pending': pending,
      };

  factory ScrobbleListen.fromJson(dynamic raw) {
    final m = raw is Map ? raw : const <String, dynamic>{};
    final p = m['pending'];
    return ScrobbleListen(
      track: m['track'] as String? ?? '',
      artist: m['artist'] as String? ?? '',
      album: m['album'] as String? ?? '',
      durationMs: (m['durationMs'] as num?)?.toInt() ?? 0,
      listenedAt: (m['listenedAt'] as num?)?.toInt() ?? 0,
      pending: p is List ? p.whereType<String>().toList() : const [],
    );
  }
}

class ScrobbleService {
  static ScrobbleService? _instance;
  static ScrobbleService get instance => _instance ??= ScrobbleService();

  static const String kTargetLb = 'lb';
  static const String kTargetLfm = 'lfm';
  static const String _lbUrl = 'https://api.listenbrainz.org/1/submit-listens';
  // 官方文件寫 http://，這裡升級 https：sk 在 POST body 內，明文傳輸太裸。
  static const String _lfmUrl = 'https://ws.audioscrobbler.com/2.0/';

  /// 建構注入（R6 模式）：
  /// - [client]：測試用 fake http（null＝發送時建真實 client）；
  /// - [basePath]：緩衝檔根目錄（null＝跟隨 config.basePath）；
  /// - [config]：組態來源（null＝跟隨 ConfigService 單例）；
  /// - [online]：連線狀態（null＝跟隨 ConnectivityService）；
  /// - [player]：播放狀態來源（null＝跟隨 PlayerController）。
  ScrobbleService({
    http.Client? client,
    String? basePath,
    AppConfig? config,
    bool Function()? online,
    ScrobbleTrackState Function()? player,
  })  : _client = client,
        _basePathOverride = basePath,
        _configOverride = config,
        _onlineOverride = online,
        _playerOverride = player;

  final http.Client? _client;
  final String? _basePathOverride;
  final AppConfig? _configOverride;
  final bool Function()? _onlineOverride;
  final ScrobbleTrackState Function()? _playerOverride;

  http.Client get _effectiveClient => _client ?? http.Client();
  AppConfig get _cfg =>
      _configOverride ?? ConfigService.instance.config;
  bool get _online =>
      _onlineOverride?.call() ?? ConnectivityService.instance.lastKnownOnline;

  String get _queuePath {
    final base = _basePathOverride ?? _cfg.basePath;
    return joinPath(joinPath(base, 'data'), 'scrobble_queue.json');
  }

  /// 緩衝檔目前筆數（測試／診斷用；讀檔失敗回 0）。
  Future<int> get queuedCount async => (await _loadQueue()).length;

  bool _attached = false;
  bool _flushing = false;

  /// 每曲只報一次的鑰匙＝path+title（換曲／清佇列自然重置）。
  String _lastScrobbledKey = '';
  String get lastScrobbledKey => _lastScrobbledKey;

  /// GUI 啟動時掛線：PlayerController tick＋連線翻轉（bootstrapGui 呼叫）。
  /// 未開總開關時照樣掛線——零請求保證在 tick 內每次檢查，
  /// 這樣設定頁開啟開關後不用重啟即生效。
  void attach() {
    if (_attached) return;
    _attached = true;
    PlayerController.instance.addListener(handleTick);
    ConnectivityService.instance.addListener(handleConnectivityChange);
  }

  void detach() {
    if (!_attached) return;
    _attached = false;
    PlayerController.instance.removeListener(handleTick);
    ConnectivityService.instance.removeListener(handleConnectivityChange);
  }

  ScrobbleTrackState _readPlayer() {
    final override = _playerOverride;
    if (override != null) return override();
    final pc = PlayerController.instance;
    return ScrobbleTrackState(
      path: pc.currentPlayingPath ?? '',
      title: pc.title,
      artist: pc.artist,
      album: pc.album,
      isPlaying: pc.isPlaying,
      positionMs: pc.position.inMilliseconds,
      durationMs: pc.duration.inMilliseconds,
    );
  }

  /// 每個 PlayerController tick：讀狀態→判定→上報。
  /// 紅線第一道閘：未開總開關或無任何憑證＝直接返回（零網路請求）。
  /// 回傳 Future（測試可 await 到上報／緩衝寫檔落地；作為 VoidCallback
  /// 掛到 PlayerController 時 fire-and-forget，行為不變）。
  Future<void> handleTick() async {
    final st = _readPlayer();
    if (!st.isPlaying || st.title.isEmpty) return;
    final cfg = _cfg;
    if (!cfg.scrobbleEnabled) return;
    if (_enabledTargets(cfg).isEmpty) return;
    final key = '${st.path}\u0000${st.title}';
    if (key == _lastScrobbledKey) return;
    if (!scrobbleEligible(
        playedMs: st.positionMs, durationMs: st.durationMs)) {
      return;
    }
    _lastScrobbledKey = key;
    // listened_at＝播放開始時間（現在回推已播放秒數，官方欄位語意）。
    final listenedAt =
        DateTime.now().millisecondsSinceEpoch ~/ 1000 - st.positionMs ~/ 1000;
    await _report(ScrobbleListen(
      track: st.title,
      artist: st.artist,
      album: st.album,
      durationMs: st.durationMs,
      listenedAt: listenedAt,
      pending: _enabledTargets(cfg),
    ));
  }

  /// 連線翻轉（ConnectivityService ChangeNotifier）：回線上→補送緩衝。
  Future<void> handleConnectivityChange() async {
    if (_online) await flushQueue();
  }

  /// 目前有憑證可報的服務代號。Last.fm 三件套（key＋secret＋sk）缺一即略過。
  static List<String> _enabledTargets(AppConfig cfg) => [
        if (cfg.scrobbleLbToken.trim().isNotEmpty) kTargetLb,
        if (cfg.scrobbleLfmApiKey.trim().isNotEmpty &&
            cfg.scrobbleLfmSecret.trim().isNotEmpty &&
            cfg.scrobbleLfmSk.trim().isNotEmpty)
          kTargetLfm,
      ];

  /// 上報一筆：離線→直接進緩衝；線上→逐服務送，失敗者進緩衝。
  /// 紅線第二道閘（發送層，補送路徑共用）：未開關／無憑證＝零請求。
  Future<void> _report(ScrobbleListen listen) async {
    final cfg = _cfg;
    if (!cfg.scrobbleEnabled) return;
    if (_enabledTargets(cfg).isEmpty) return;
    if (!_online) {
      await enqueueAll([listen]);
      LogManager.instance
          .info('[Scrobble] 離線，「${listen.track}」已存入緩衝待補');
      return;
    }
    final failed = await _submitListen(listen, cfg);
    if (failed.isEmpty) {
      LogManager.instance
          .info('[Scrobble] 已上報「${listen.track}」到 ${listen.pending.join('+')}');
    } else if (failed.length == listen.pending.length) {
      await enqueueAll([listen.withPending(failed)]);
      LogManager.instance
          .info('[Scrobble] 上報失敗，「${listen.track}」已存入緩衝待補');
    } else {
      await enqueueAll([listen.withPending(failed)]);
      LogManager.instance.info(
          '[Scrobble] 部分上報失敗（${failed.join('+')}），已存入緩衝待補');
    }
  }

  /// 逐服務送一筆，回傳送失敗的服務代號（空＝全成功）。
  /// 憑證在緩衝期間被清掉的服務直接視同完成（不再補送）。
  Future<List<String>> _submitListen(
      ScrobbleListen listen, AppConfig cfg) async {
    final failed = <String>[];
    for (final t in listen.pending) {
      var ok = true;
      try {
        if (t == kTargetLb) {
          final token = cfg.scrobbleLbToken.trim();
          if (token.isEmpty) continue;
          ok = await _submitListenBrainz(token, listen);
        } else if (t == kTargetLfm) {
          final apiKey = cfg.scrobbleLfmApiKey.trim();
          final secret = cfg.scrobbleLfmSecret.trim();
          final sk = cfg.scrobbleLfmSk.trim();
          if (apiKey.isEmpty || secret.isEmpty || sk.isEmpty) continue;
          ok = await _submitLastfm(
              apiKey: apiKey, secret: secret, sk: sk, listen: listen);
        }
      } catch (_) {
        ok = false;
      }
      if (!ok) failed.add(t);
    }
    return failed;
  }

  Future<bool> _submitListenBrainz(String token, ScrobbleListen listen) async {
    final resp = await _effectiveClient.post(
      Uri.parse(_lbUrl),
      headers: {
        'Authorization': 'Token $token',
        'Content-Type': 'application/json',
      },
      body: jsonEncode(buildListenBrainzBody(
        track: listen.track,
        artist: listen.artist,
        album: listen.album,
        durationMs: listen.durationMs,
        listenedAt: listen.listenedAt,
      )),
    );
    return resp.statusCode == 200;
  }

  Future<bool> _submitLastfm({
    required String apiKey,
    required String secret,
    required String sk,
    required ScrobbleListen listen,
  }) async {
    final params = buildLastfmParams(
      apiKey: apiKey,
      secret: secret,
      sk: sk,
      artist: listen.artist,
      track: listen.track,
      timestamp: listen.listenedAt,
      album: listen.album,
      durationSec: listen.durationMs ~/ 1000,
    );
    final resp = await _effectiveClient.post(
      Uri.parse(_lfmUrl),
      headers: {'Content-Type': 'application/x-www-form-urlencoded'},
      body: params,
    );
    // 2.0 REST 回 XML：成功 root 帶 status="ok"；失敗（新行為）回非 200
    // 或（舊行為）status="failed"。兩種都抓。
    return resp.statusCode == 200 && resp.body.contains('status="ok"');
  }

  // ── R18 Love 同步（track.love／track.unlove）─────────────────

  /// ♥ 加入最愛 → Last.fm track.love；[unloveTrack] 移除 → track.unlove。
  /// 與 scrobble 同一組 LFM 憑證（同服務，不新增供應商）。
  /// 閘門未過（scrobbleEnabled／scrobbleLove 關、LFM 三欄未齊、
  /// title／artist 空、離線）＝零網路請求直接回 false。
  Future<bool> loveTrack(String title, String artist) =>
      _loveToggle('track.love', title, artist);

  Future<bool> unloveTrack(String title, String artist) =>
      _loveToggle('track.unlove', title, artist);

  /// fire-and-forget：失敗記一條 log 回 false，**不進離線緩衝**——
  /// love/unlove 冪等且使用者可重按 ♥ 補同步，v1 保持簡單
  /// （R11 的緩衝機制是給「聽歌記錄」的時間序列用，love 沒有時間性）。
  Future<bool> _loveToggle(String method, String title, String artist) async {
    final t = title.trim();
    final a = artist.trim();
    final cfg = _cfg;
    if (!cfg.scrobbleEnabled || !cfg.scrobbleLove) return false;
    if (t.isEmpty || a.isEmpty) return false;
    final apiKey = cfg.scrobbleLfmApiKey.trim();
    final secret = cfg.scrobbleLfmSecret.trim();
    final sk = cfg.scrobbleLfmSk.trim();
    if (apiKey.isEmpty || secret.isEmpty || sk.isEmpty) return false;
    if (!_online) return false;
    try {
      final resp = await _effectiveClient.post(
        Uri.parse(_lfmUrl),
        headers: {'Content-Type': 'application/x-www-form-urlencoded'},
        body: buildLastfmLoveParams(
          apiKey: apiKey,
          secret: secret,
          sk: sk,
          artist: a,
          track: t,
          method: method,
        ),
      );
      if (lastfmOk(resp)) {
        LogManager.instance.info(
            '[Last.fm Love] ${method == 'track.love' ? '已同步最愛' : '已取消最愛'}「$t」');
        return true;
      }
      LogManager.instance
          .info('[Last.fm Love] 同步「$t」失敗（不重試，可再按一次 ♥）');
      return false;
    } catch (_) {
      LogManager.instance
          .info('[Last.fm Love] 同步「$t」失敗（網路異常，不重試）');
      return false;
    }
  }

  // ── 離線緩衝（data/scrobble_queue.json）──────────────────────

  Future<List<ScrobbleListen>> _loadQueue() async {
    try {
      final f = File(_queuePath);
      if (!await f.exists()) return [];
      final data = jsonDecode(await f.readAsString());
      if (data is! List) return [];
      return data.map(ScrobbleListen.fromJson).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _saveQueue(List<ScrobbleListen> q) async {
    // FIFO 截斷：保留最新 kScrobbleQueueLimit 筆（舊的先掉）。
    if (q.length > kScrobbleQueueLimit) {
      q = q.sublist(q.length - kScrobbleQueueLimit);
    }
    try {
      final f = File(_queuePath);
      if (q.isEmpty) {
        // 清空＝刪檔（不留空 JSON 殘骸；不存在也不報錯）。
        if (await f.exists()) await f.delete();
        return;
      }
      await f.parent.create(recursive: true);
      await f.writeAsString(
          jsonEncode(q.map((e) => e.toJson()).toList()), flush: true);
    } catch (_) {}
  }

  /// 進緩衝（離線與單發失敗共用；可批次）。寫檔失敗靜默（不炸播放）。
  Future<void> enqueueAll(Iterable<ScrobbleListen> items) async {
    final list = items.toList();
    if (list.isEmpty) return;
    final q = await _loadQueue();
    q.addAll(list);
    await _saveQueue(q);
  }

  /// 回線上補送：一次補完、失敗保留（下個回線事件再試）。
  Future<void> flushQueue() async {
    if (_flushing) return;
    _flushing = true;
    try {
      final cfg = _cfg;
      if (!cfg.scrobbleEnabled) return;
      final q = await _loadQueue();
      if (q.isEmpty) return;
      final remaining = <ScrobbleListen>[];
      for (final listen in q) {
        final failed = _online
            ? await _submitListen(listen, cfg)
            : List<String>.of(listen.pending);
        if (failed.isEmpty) {
          LogManager.instance.info('[Scrobble] 補送成功「${listen.track}」');
        } else {
          remaining.add(listen.withPending(failed));
        }
      }
      await _saveQueue(remaining);
      if (remaining.isNotEmpty) {
        LogManager.instance
            .info('[Scrobble] 補送後緩衝仍剩 ${remaining.length} 筆（下輪再試）');
      }
    } finally {
      _flushing = false;
    }
  }
}
