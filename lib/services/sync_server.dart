import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io';
import '../models/pipeline_step.dart';
import '../pipeline/podcast_pipeline.dart';
import '../pipeline/pipeline_orchestrator.dart';
import 'config_service.dart';
import 'lyrics_service.dart';
import 'player_controller.dart';
import 'playlist_parser.dart';
import 'podcast_service.dart';
import 'stream_server.dart';
import 'audio_exts.dart';
import 'metadata_reader.dart';
import 'spotify_gql_client.dart';

/// 區網同步伺服器（電腦端）：手機一鍵把電腦的 mp3 拉過去，全程走區網、不耗網路流量。
///
/// 協定（v1，全部明文 JSON，僅區網可見）：
/// - UDP 15486：手機廣播 `playlist-admin-discover` → 本機回
///   `playlist-admin-here|<httpPort>|<trackCount>`
/// - HTTP 15487（被佔用自動 +1）：`GET /api/ping` → `{ok,app,version,tracks}`
/// - `GET /api/tracks` → `[{p,size,mtime}]`（p = 相對 music/ 的路徑，`/` 分隔）
/// - `GET /file/<rel...>` → 檔案位元組（附 content-length 供進度條）
/// - `GET /api/playlists` → `[{n,u}]`（n = 歌單名，u = Spotify URL 或空；
///   手機拿去長歌單卡＋開詳情；內部歌單（_Unsorted 等）照給，手機整理用得到）
/// - `GET /playlist/<name>.m3u8` → 歌單檔位元組
/// - `GET /cover/<name>` → 歌單封面圖位元組（電腦端用已登入的 Spotify 解析後轉發並快取）
/// - `GET /trackcover/<stem>` → 單曲封面圖位元組（先讀檔案嵌入圖，
///   沒有再用已登入的 Spotify 搜尋曲目圖；結果快取在 cache/track_covers）
///
/// 只讀 music/ 內的音訊（見 audio_exts）與 playlists/ 內的 .m3u8；
/// 路徑含 `..` 一律拒絕（防目錄穿越）。
class SyncServer {
  static SyncServer? _instance;
  static SyncServer get instance => _instance ??= SyncServer._();
  SyncServer._();

  static const int udpPort = 15486;
  static const int httpPortBase = 15487;
  static const String discoverMagic = 'playlist-admin-discover';
  static const String herePrefix = 'playlist-admin-here';

  HttpServer? _http;
  RawDatagramSocket? _udp;
  StreamSubscription<RawSocketEvent>? _udpSub;
  int _port = 0;
  bool _running = false;

  // MCP/AI 本機控制伺服器（loopback-only、不經隧道）：與同步伺服器同生死，
  // Token 共用 syncServerToken。控制面（播放/佇列/pipeline）只在本機端可用。
  static const int controlPortBase = 15488;
  HttpServer? _controlHttp;
  int _controlPort = 0;
  bool get isControlRunning => _controlHttp != null;
  int get controlPort => _controlPort;

  // Pipeline 遠端執行狀態（MCP pipeline_* 工具）：單工作閘 + 日誌環形緩衝。
  bool _pipeBusy = false;
  String _pipeTarget = '';
  double _pipeProgress = 0;
  PipelineState? _pipeState;
  final List<String> _pipeLog = [];

  bool get isRunning => _running;
  int get port => _port;

  /// 測試/特殊用途覆寫：不讀全域 config，直接指定要服的音樂目錄。
  String? debugMusicRoot;

  /// 同上：歌單目錄覆寫（回環測試 server/client 同行程，config 切換會互相踩）。
  String? debugPlaylistsRoot;

  Directory _musicDir() {
    final o = debugMusicRoot;
    if (o != null && o.isNotEmpty) {
      // 尾部分隔符先清掉，否則拼接路徑會出現雙分隔符（Windows 會找不到檔）。
      var p = o;
      while (p.length > 1 && p.endsWith(Platform.pathSeparator)) {
        p = p.substring(0, p.length - 1);
      }
      return Directory(p);
    }
    return Directory(ConfigService.instance.config.musicPath);
  }

  Directory _playlistsDir() {
    final o = debugPlaylistsRoot;
    if (o != null && o.isNotEmpty) return Directory(o);
    return Directory(ConfigService.instance.config.playlistsPath);
  }

  /// 本機區網 IPv4（沒有就回 127.0.0.1，僅本機可測）。
  static Future<String> lanIp() async {
    final ips = await lanIps();
    return ips.isNotEmpty ? ips.first : '127.0.0.1';
  }

  /// 全部候選區網 IPv4（虛擬網卡已濾掉，否則 QR 常指到 VirtualBox/VMware
  /// 的 192.168.x 導致手機連不上；Windows 行動熱點 192.168.137.x 排最前，
  /// 那是手機熱點情境下唯一可達的地址）。
  static Future<List<String>> lanIps() async {
    final out = <String>[];
    try {
      final ifs = await NetworkInterface.list(
          includeLoopback: false, type: InternetAddressType.IPv4);
      for (final i in ifs) {
        final n = i.name.toLowerCase();
        // 虛擬/隧道介面：VirtualBox、VMware、Hyper-V/vEthernet、WSL、
        // VPN/Teredo/6to4/ISATAP——都不可能是手機要連的那張網卡。
        if (n.contains('virtual') ||
            n.contains('vmware') ||
            n.contains('virtualbox') ||
            n.contains('hyper-v') ||
            n.contains('vethernet') ||
            n.contains('wsl') ||
            n.contains('teredo') ||
            n.contains('6to4') ||
            n.contains('isatap') ||
            n.contains('loopback') ||
            n.contains('pseudo')) {
          continue;
        }
        for (final a in i.addresses) {
          final ip = a.address;
          if (ip.startsWith('192.168.') ||
              ip.startsWith('10.') ||
              RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(ip)) {
            if (!out.contains(ip)) out.add(ip);
          }
        }
      }
      // 行動熱點網段優先（手機連熱點時只有它可達）。
      out.sort((a, b) {
        final ah = a.startsWith('192.168.137.') ? 0 : 1;
        final bh = b.startsWith('192.168.137.') ? 0 : 1;
        return ah.compareTo(bh);
      });
    } catch (_) {}
    return out;
  }

  Future<void> start() async {
    if (_running) return;
    // HTTP：固定 port 優先（QR 才不會失效），被佔用往上找。
    HttpServer? http;
    int port = httpPortBase;
    for (int i = 0; i < 8; i++) {
      try {
        http = await HttpServer.bind(InternetAddress.anyIPv4, port);
        break;
      } catch (_) {
        port++;
      }
    }
    if (http == null) throw Exception('區網同步埠都被佔用（$httpPortBase 起）');
    _http = http;
    _port = port;
    _http!.listen(_handle);
    // UDP 發現回應。
    try {
      _udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, udpPort);
      _udp!.broadcastEnabled = true;
      _udpSub = _udp!.listen((e) {
        if (e != RawSocketEvent.read) return;
        final dg = _udp!.receive();
        if (dg == null) return;
        String msg = '';
        try {
          msg = utf8.decode(dg.data).trim();
        } catch (_) {
          return;
        }
        if (msg != discoverMagic) return;
        _trackCount().then((n) {
          final reply = '$herePrefix|$_port|$n';
          try {
            _udp!.send(utf8.encode(reply), dg.address, dg.port);
          } catch (_) {}
        });
      });
    } catch (_) {
      // UDP 起不來不致命：手機仍可用手輸 IP。
      _udp = null;
    }
    _running = true;
    // 本機控制伺服器（MCP/AI）：只綁 loopback；Token 還是空的就順手產生
    // 一組存進設定（MCP 從 config.json 讀），跟配對碼產生 Token 同路徑。
    try {
      final cfg = ConfigService.instance.config;
      if (cfg.syncServerToken.isEmpty) {
        cfg.syncServerToken = base64UrlEncode(
            List<int>.generate(32, (_) => Random.secure().nextInt(256)))
            .replaceAll('=', '');
        ConfigService.instance.save();
      }
      HttpServer? ch;
      int cport = controlPortBase;
      for (int i = 0; i < 8; i++) {
        try {
          ch = await HttpServer.bind(InternetAddress.loopbackIPv4, cport);
          break;
        } catch (_) {
          cport++;
        }
      }
      if (ch != null) {
        _controlHttp = ch;
        _controlPort = cport;
        ch.listen(_handleControl);
      }
    } catch (_) {}
  }

  Future<void> stop() async {
    _running = false;
    try {
      await _udpSub?.cancel();
    } catch (_) {}
    _udpSub = null;
    try {
      _udp?.close();
    } catch (_) {}
    _udp = null;
    try {
      await _controlHttp?.close(force: true);
    } catch (_) {}
    _controlHttp = null;
    _controlPort = 0;
    try {
      await _http?.close(force: true);
    } catch (_) {}
    _http = null;
  }

  Future<int> _trackCount() async {
    var n = 0;
    try {
      final dir = _musicDir();
      if (await dir.exists()) {
        await for (final f in dir.list(recursive: true, followLinks: false)) {
          if (f is File) {
            // 全站正規集合：m4a/webm 也列（手機過渡檔可被拉回去，同步再換 MP3）。
            if (!isAudioFile(f.path)) continue;
            n++;
          }
        }
      }
    } catch (_) {}
    return n;
  }

  final Map<String, String> _coverUrlCache = {};
  final Map<String, List<int>> _coverBytesCache = {};

  String _safeCoverName(String name) =>
      name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');

  Directory _coverCacheDir() => Directory(
      '${ConfigService.instance.config.cachePath}${Platform.pathSeparator}playlist_covers');

  /// 用歌單名找 Spotify URL，取歌單層級封面網址（只打 limit=1，結果記住）。
  Future<String?> _resolvePlaylistCoverUrl(String name) async {
    final hit = _coverUrlCache[name];
    if (hit != null) return hit;
    final urlNames = ConfigService.instance.config.urlNames;
    String? spotifyUrl;
    for (final e in urlNames.entries) {
      if (e.value == name || _safeCoverName(e.value) == name) {
        spotifyUrl = e.key;
        break;
      }
    }
    if (spotifyUrl == null || spotifyUrl.isEmpty) return null;
    final id =
        RegExp(r'playlist[/:]([A-Za-z0-9]+)').firstMatch(spotifyUrl)?.group(1);
    if (id == null || id.isEmpty) return null;
    try {
      final gql = SpotifyGqlClient();
      final data = await gql.fetchPlaylist(id, offset: 0, limit: 1);
      final pc = SpotifyTrackItem.parsePlaylistCover(data);
      if (pc != null && pc.isNotEmpty) _coverUrlCache[name] = pc;
      return pc;
    } catch (_) {
      return null;
    }
  }

  Future<List<int>?> _loadCoverFromDisk(String stem) async {
    try {
      final f = File(
          '${_coverCacheDir().path}${Platform.pathSeparator}$stem.img');
      if (await f.exists()) return await f.readAsBytes();
    } catch (_) {}
    return null;
  }

  Future<void> _saveCoverToDisk(String stem, List<int> bytes) async {
    try {
      final dir = _coverCacheDir();
      await dir.create(recursive: true);
      await File('${dir.path}${Platform.pathSeparator}$stem.img')
          .writeAsBytes(bytes, flush: true);
    } catch (_) {}
  }

  Future<List<int>?> _downloadCoverBytes(String url) async {
    try {
      final client = HttpClient();
      try {
        final req = await client
            .getUrl(Uri.parse(url))
            .timeout(const Duration(seconds: 15));
        final resp =
            await req.close().timeout(const Duration(seconds: 30));
        if (resp.statusCode != 200) return null;
        final bytes =
            await resp.fold<List<int>>([], (p, c) => p..addAll(c));
        if (bytes.isEmpty || bytes.length > 5 * 1024 * 1024) return null;
        return bytes;
      } finally {
        client.close(force: true);
      }
    } catch (_) {
      return null;
    }
  }

  String _coverContentType(List<int> b) {
    if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8) return 'image/jpeg';
    if (b.length >= 4 && b[0] == 0x89 && b[1] == 0x50) return 'image/png';
    if (b.length >= 12 && b[0] == 0x52 && b[1] == 0x49) return 'image/webp';
    return 'image/jpeg';
  }

  final Map<String, List<int>> _trackCoverBytesCache = {};

  Map<String, String>? _trackPathByStem;
  DateTime? _trackPathByStemAt;

  /// stem -> 檔案路徑索引（快取 60 秒）：避免每首歌都重掃整個音樂庫。
  Future<Map<String, String>> _trackPathIndex() async {
    final hit = _trackPathByStem;
    final at = _trackPathByStemAt;
    if (hit != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 1)) {
      return hit;
    }
    final out = <String, String>{};
    try {
      final dir = _musicDir();
      if (await dir.exists()) {
        await for (final f
            in dir.list(recursive: true, followLinks: false)) {
          if (f is File && isAudioFile(f.path)) {
            out[_stemOfPath(f.path).toLowerCase()] = f.path;
          }
        }
      }
    } catch (_) {}
    _trackPathByStem = out;
    _trackPathByStemAt = DateTime.now();
    return out;
  }

  Directory _trackCoverCacheDir() => Directory(
      '${ConfigService.instance.config.cachePath}${Platform.pathSeparator}track_covers');

  static String _stemOfPath(String path) =>
      path.split(RegExp(r'[\\/]')).last.replaceAll(RegExp(r'\.\w+$'), '');

  Future<List<int>?> _loadTrackCoverFromDisk(String safeStem) async {
    try {
      final f = File(
          '${_trackCoverCacheDir().path}${Platform.pathSeparator}$safeStem.img');
      if (await f.exists() && await f.length() > 0) return await f.readAsBytes();
    } catch (_) {}
    return null;
  }

  Future<void> _saveTrackCoverToDisk(String safeStem, List<int> bytes) async {
    try {
      final dir = _trackCoverCacheDir();
      await dir.create(recursive: true);
      await File('${dir.path}${Platform.pathSeparator}$safeStem.img')
          .writeAsBytes(bytes, flush: true);
    } catch (_) {}
  }

  /// 單曲封面：先讀本機檔案的嵌入圖，沒有再用 Spotify 搜尋曲目圖。
  /// 檔名拆解時兩種順序都試（Artist - Title / Title - Artist 都有）。
  Future<List<int>?> _resolveTrackCoverBytes(String safeStem) async {
    final want = safeStem.toLowerCase();
    final index = await _trackPathIndex();
    final foundPath = index[want];
    if (foundPath == null) return null;

    // 先直接抽嵌入圖（省一次 ffprobe）；沒有才讀標籤走搜圖備援。
    try {
      final art = await MetadataReader.extractArtwork(foundPath);
      if (art != null && art.isNotEmpty) return art;
    } catch (_) {}
    var meta = TrackMetadata();
    try {
      meta = await MetadataReader.read(foundPath);
    } catch (_) {}
    final art = meta.artwork;
    if (art != null && art.isNotEmpty) return art;

    var artist = (meta.artist ?? '').trim();
    var title = (meta.title ?? '').trim();
    final parts = _stemOfPath(foundPath)
        .split(' - ')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (title.isEmpty && parts.isNotEmpty) {
      if (parts.length >= 2) {
        artist = parts[0];
        title = parts.sublist(1).join(' - ');
      } else {
        title = parts[0];
      }
    }
    if (title.isEmpty) return null;

    final queries = <String>{};
    if (artist.isNotEmpty) queries.add('$artist $title');
    queries.add(title);
    if (artist.isNotEmpty) queries.add('$title $artist');
    final gql = SpotifyGqlClient();
    for (final q in queries) {
      try {
        final data = await gql.searchTracks(q, limit: 10);
        final tracks = SpotifyTrackItem.parseSearchTracks(data);
        SpotifyTrackItem? hit;
        for (final t in tracks) {
          if ((t.coverUrl ?? '').isEmpty) continue;
          if (t.name.trim().toLowerCase() == title.toLowerCase()) {
            hit = t;
            break;
          }
          hit ??= t;
        }
        final url = hit?.coverUrl;
        if (url != null && url.isNotEmpty) {
          final bytes = await _downloadCoverBytes(url);
          if (bytes != null) return bytes;
        }
      } catch (_) {}
    }
    return null;
  }

  final Map<String, DateTime> _pairCodes = {};

  /// 產生一次性配對碼（OpenCode 式 `opencode pair`：連結單次有效、5 分鐘過期）。
  /// Token 還沒設定時順手產生一組存在設定裡，兌換時回給手機。
  String createPairCode() {
    final now = DateTime.now();
    _pairCodes.removeWhere((_, exp) => exp.isBefore(now));
    final rnd = Random.secure();
    final code =
        base64UrlEncode(List<int>.generate(18, (_) => rnd.nextInt(256)))
            .replaceAll('=', '');
    _pairCodes[code] = now.add(const Duration(minutes: 5));
    final cfg = ConfigService.instance.config;
    if (cfg.syncServerToken.isEmpty) {
      cfg.syncServerToken = base64UrlEncode(
              List<int>.generate(32, (_) => rnd.nextInt(256)))
          .replaceAll('=', '');
      ConfigService.instance.save();
    }
    return code;
  }

  /// 兌換配對碼：成功回長期 Token（碼立即作廢）；過期/不存在回 null。
  String? redeemPairCode(String code) {
    final exp = _pairCodes.remove(code);
    if (exp == null || DateTime.now().isAfter(exp)) return null;
    final tok = ConfigService.instance.config.syncServerToken;
    return tok.isEmpty ? null : tok;
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      final segs = req.uri.pathSegments;
      if (segs.isEmpty) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      // 配對兌換（OpenCode 式）：GET /auth/connect/<code> 換長期 Token，免驗證但碼單次有效。
      // 一併回區網基址清單與遠端隧道網址：手機之後自動區網優先直連、不通才走隧道。
      if (segs.length == 3 && segs[0] == 'auth' && segs[1] == 'connect') {
        final code = Uri.decodeComponent(segs[2]);
        final tok = redeemPairCode(code);
        req.response.headers.contentType = ContentType.json;
        if (tok == null) {
          req.response.statusCode = HttpStatus.gone;
          req.response.write(
              jsonEncode({'error': '配對碼無效或已過期，請在電腦重新產生'}));
        } else {
          final ips = _port > 0 ? await lanIps() : const <String>[];
          req.response.write(jsonEncode({
            'ok': true,
            'token': tok,
            'port': _port,
            'lan': [for (final ip in ips) 'http://$ip:$_port'],
            'tunnel': ConfigService.instance.config.syncRemoteUrl,
          }));
        }
        await req.response.close();
        return;
      }
      // 遠端同步 token：電腦端設定後所有端點都要帶（區網直連也要）。
      final cfgToken = ConfigService.instance.config.syncServerToken;
      if (cfgToken.isNotEmpty) {
        final given = req.headers.value('x-sync-token') ??
            req.uri.queryParameters['token'] ??
            '';
        if (given != cfgToken) {
          req.response.statusCode = HttpStatus.unauthorized;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'error': 'unauthorized'}));
          await req.response.close();
          return;
        }
      }
      if (segs[0] == 'api' && segs.length >= 2 && segs[1] == 'ping') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'ok': true,
          'app': 'playlist-admin',
          'tracks': await _trackCount(),
        }));
        await req.response.close();
        return;
      }
      if (segs[0] == 'api' && segs.length >= 2 && segs[1] == 'tracks') {
        final out = <Map<String, dynamic>>[];
        try {
          final dir = _musicDir();
          if (await dir.exists()) {
            await for (final f
                in dir.list(recursive: true, followLinks: false)) {
              if (f is! File) continue;
              if (!isAudioFile(f.path)) continue;
              final st = await f.stat();
              var rel = f.path;
              final base = dir.path;
              if (rel.startsWith(base)) {
                rel = rel.substring(base.length);
              }
              rel = rel
                  .replaceAll('\\', '/')
                  .replaceAll(RegExp(r'^/+'), '');
              if (rel.contains('..')) continue;
              out.add({
                'p': rel,
                'size': st.size,
                'mtime': st.modified.millisecondsSinceEpoch,
              });
            }
          }
        } catch (_) {}
        out.sort((a, b) => (a['p'] as String).compareTo(b['p'] as String));
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(out));
        await req.response.close();
        return;
      }
      if (segs[0] == 'file' && segs.length >= 2) {
        final rel = segs
            .sublist(1)
            .map((s) {
              try {
                return Uri.decodeComponent(s);
              } catch (_) {
                return s;
              }
            })
            .join('/');
        // 防目錄穿越：拒 ..、絕對路徑、非音訊副檔名。
        if (rel.contains('..') ||
            rel.startsWith('/') ||
            !isAudioFile(rel)) {
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
          return;
        }
        final base = _musicDir();
        final file = File(
            '${base.path}${Platform.pathSeparator}${rel.replaceAll('/', Platform.pathSeparator)}');
        if (!await file.exists()) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }
        final len = await file.length();
        req.response.headers.contentType = ContentType('audio', 'mpeg');
        req.response.headers.set('Content-Length', len);
        await req.response.addStream(file.openRead());
        await req.response.close();
        return;
      }
      // ── 歌單同步（手機是 PC 的離線分身：歌單也要過去，否則音樂庫是空的）──
      // GET /api/playlists → [{n,u}]；GET /playlist/<name>.m3u8 → 檔位元組。
      if (segs[0] == 'api' && segs.length >= 2 && segs[1] == 'playlists') {
        final out = <Map<String, String>>[];
        try {
          final dir = _playlistsDir();
          final urlNames = ConfigService.instance.config.urlNames;
          final nameToUrl = <String, String>{};
          for (final e in urlNames.entries) {
            nameToUrl[e.value] = e.key;
          }
          if (await dir.exists()) {
            await for (final f in dir.list(followLinks: false)) {
              if (f is! File) continue;
              final fname = f.uri.pathSegments.last;
              if (!fname.toLowerCase().endsWith('.m3u8')) continue;
              final name =
                  fname.replaceAll(RegExp(r'\.m3u8$', caseSensitive: false), '');
              if (name.isEmpty || name.contains('..')) continue;
              out.add({'n': name, 'u': nameToUrl[name] ?? ''});
            }
          }
        } catch (_) {}
        out.sort((a, b) => a['n']!.compareTo(b['n']!));
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(out));
        await req.response.close();
        return;
      }
      if (segs[0] == 'playlist' && segs.length == 2) {
        var name = segs[1];
        try {
          name = Uri.decodeComponent(name);
        } catch (_) {}
        // 只允許單純歌單名（防目錄穿越）；副檔名一律當 .m3u8。
        if (name.isEmpty ||
            name.contains('..') ||
            name.contains('/') ||
            name.contains('\\')) {
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
          return;
        }
        final stem =
            name.replaceAll(RegExp(r'\.m3u8$', caseSensitive: false), '');
        final file = File(
            '${_playlistsDir().path}${Platform.pathSeparator}$stem.m3u8');
        if (!await file.exists()) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }
        final len = await file.length();
        req.response.headers.contentType = ContentType('text', 'plain');
        req.response.headers.set('Content-Length', len);
        await req.response.addStream(file.openRead());
        await req.response.close();
        return;
      }
      // 歌單封面：手機同步時順便拉（電腦已登入 Spotify，手機不用登入也有圖）。
      if (segs[0] == 'cover' && segs.length == 2) {
        var name = segs[1];
        try {
          name = Uri.decodeComponent(name);
        } catch (_) {}
        if (name.isEmpty ||
            name.contains('..') ||
            name.contains('/') ||
            name.contains('\\')) {
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
          return;
        }
        final stem = _safeCoverName(name.replaceAll(
            RegExp(r'\.(img|jpg|jpeg|png|webp)$', caseSensitive: false), ''));
        var bytes = _coverBytesCache[stem] ?? await _loadCoverFromDisk(stem);
        if (bytes == null) {
          final url = await _resolvePlaylistCoverUrl(stem);
          if (url == null) {
            req.response.statusCode = HttpStatus.notFound;
            await req.response.close();
            return;
          }
          bytes = await _downloadCoverBytes(url);
          if (bytes == null) {
            req.response.statusCode = HttpStatus.badGateway;
            await req.response.close();
            return;
          }
          _coverBytesCache[stem] = bytes;
          await _saveCoverToDisk(stem, bytes);
        }
        final data = bytes;
        req.response.headers.contentType =
            ContentType.parse(_coverContentType(data));
        req.response.headers.set('Content-Length', data.length);
        req.response.add(data);
        await req.response.close();
        return;
      }
      // 單曲封面：同步歌曲時順便拉（先嵌入圖、後 Spotify 搜圖，電腦端快取）。
      if (segs[0] == 'trackcover' && segs.length == 2) {
        var name = segs[1];
        try {
          name = Uri.decodeComponent(name);
        } catch (_) {}
        if (name.isEmpty ||
            name.contains('..') ||
            name.contains('/') ||
            name.contains('\\')) {
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
          return;
        }
        final stem = _safeCoverName(name.replaceAll(
            RegExp(r'\.(img|jpg|jpeg|png|webp)$', caseSensitive: false), ''));
        var bytes =
            _trackCoverBytesCache[stem] ?? await _loadTrackCoverFromDisk(stem);
        if (bytes == null) {
          bytes = await _resolveTrackCoverBytes(stem);
          if (bytes == null) {
            req.response.statusCode = HttpStatus.notFound;
            await req.response.close();
            return;
          }
          _trackCoverBytesCache[stem] = bytes;
          await _saveTrackCoverToDisk(stem, bytes);
        }
        final data = bytes;
        req.response.headers.contentType =
            ContentType.parse(_coverContentType(data));
        req.response.headers.set('Content-Length', data.length);
        req.response.add(data);
        await req.response.close();
        return;
      }
      if (segs[0] == 'lyrics' && segs.length == 2) {
        final stem =
            Uri.decodeComponent(segs[1]).replaceAll(RegExp(r'\.\w+$'), '');
        if (stem.contains('..') ||
            stem.contains('/') ||
            stem.contains(r'\')) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }
        final want = stem.toLowerCase();
        File? found;
        try {
          final dir = Directory(ConfigService.instance.config.lyricsPath);
          if (await dir.exists()) {
            await for (final f in dir.list(followLinks: false)) {
              if (f is! File) continue;
              final lower = f.path.toLowerCase();
              if (!lower.endsWith('.lrc') && !lower.endsWith('.txt')) continue;
              if (_stemOfPath(f.path).toLowerCase() == want) {
                found = f;
                break;
              }
            }
          }
        } catch (_) {}
        if (found == null) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }
        final bytes = await found.readAsBytes();
        req.response.headers.contentType =
            ContentType('text', 'plain', charset: 'utf-8');
        req.response.contentLength = bytes.length;
        req.response.add(bytes);
        await req.response.close();
        return;
      }

      // 經電腦轉播：手機直連播不動（IP 被 YouTube 擋）時，
      // 經區網吃電腦的 yt-dlp+cookies 管線（保證能播）。
      // 用法：GET /relay-stream?q=<歌名>（mpv 直接開這個 URL）。
      if (segs[0] == 'relay-stream') {
        final q = (req.uri.queryParameters['q'] ?? '').trim();
        if (q.isEmpty) {
          req.response.statusCode = HttpStatus.badRequest;
          await req.response.close();
          return;
        }
        await StreamServer.instance.serveRelay(req, q);
        return;
      }
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    } catch (_) {
      try {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      } catch (_) {}
    }
  }

  // ── MCP/AI 本機控制端點（loopback-only，不經隧道；Token 與同步伺服器共用）──

  Future<Map<String, dynamic>> _readJsonBody(HttpRequest req) async {
    try {
      final text = await utf8.decoder.bind(req).join();
      if (text.trim().isEmpty) return {};
      final d = jsonDecode(text);
      return d is Map<String, dynamic> ? d : {};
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

  Future<void> _runControlPipeline(
      String target, PipelineState state) async {
    void log(String m) {
      _pipeLog.add(m);
      if (_pipeLog.length > 200) {
        _pipeLog.removeRange(0, _pipeLog.length - 200);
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

  Future<void> _handleControl(HttpRequest req) async {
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
          final items =
              PlaylistParser.loadLocalItems(_playlistsDir().path, name);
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
          final tracks = <Map<String, dynamic>>[];
          try {
            final dir = _musicDir();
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
            final pdir = _playlistsDir();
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
          for (final n
              in ConfigService.instance.config.urlNames.values) {
            if (n.toLowerCase().contains(q)) names.add(n);
          }
          await _replyJson(req, {'tracks': tracks, 'playlists': names.toList()});
        case 'lyrics':
          final title =
              (req.uri.queryParameters['title'] ?? '').trim();
          final artist =
              (req.uri.queryParameters['artist'] ?? '').trim();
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
            final q =
                (req.uri.queryParameters['q'] ?? '').trim();
            if (q.isEmpty) {
              await _replyJson(req, {'error': 'q 必填'}, status: 400);
              return;
            }
            final results =
                await PodcastService.instance.searchPodcasts(q);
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
                for (final e in ConfigService
                    .instance.config.podcastSubscriptions.entries)
                  {'name': e.key, 'url': e.value}
              ],
            });
          }
        case 'pipeline':
          final sub = segs.length > 2 ? segs[2] : '';
          if (sub == 'status') {
            await _replyJson(req, {
              'running': _pipeBusy,
              'target': _pipeTarget,
              'progress': _pipeProgress.clamp(0.0, 1.0),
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
}
