import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'config_service.dart';
import 'fs_paths.dart';
import 'sync_server.dart';
import 'audio_exts.dart';
import 'playlist_parser.dart';

/// 區網同步客戶端（手機端）：從電腦把 mp3 拉下來，全程區網、不耗行動數據。
///
/// 流程：discover（UDP）或手輸 IP → ping → tracks → diff（缺檔/大小變/新版）
/// → download（串流寫檔 + .part→改名 + 對齊 mtime）。
class SyncHost {
  final String ip; // 一般是 IP；遠端同步時是完整 https 網址
  final int port;
  final int tracks;
  final String token;
  SyncHost(
      {required this.ip,
      required this.port,
      required this.tracks,
      this.token = ''});
  bool get isRemoteUrl => ip.startsWith('http://') || ip.startsWith('https://');
  String get baseUrl => isRemoteUrl ? ip : 'http://$ip:$port';
  // https 一律經遠端隧道（OpenTunnel/Cloudflare），http 為區網直連負載。
  String get kindLabel => ip.startsWith('https://') ? '遠端隧道' : '區網直連';
  @override
  String toString() =>
      isRemoteUrl ? '$ip（$tracks 首）' : '$ip:$port（$tracks 首）';
}

class SyncTrack {
  final String path; // 相對 music/，`/` 分隔
  final int size;
  final int mtime;
  SyncTrack({required this.path, required this.size, required this.mtime});
  factory SyncTrack.fromJson(Map<String, dynamic> j) => SyncTrack(
        path: (j['p'] ?? '') as String,
        size: (j['size'] as num?)?.toInt() ?? 0,
        mtime: (j['mtime'] as num?)?.toInt() ?? 0,
      );
}

/// 電腦端歌單（m3u8）：n = 歌單名，u = Spotify URL（空=本機歌單）。
class SyncPlaylist {
  final String name;
  final String url;
  SyncPlaylist({required this.name, required this.url});
  factory SyncPlaylist.fromJson(Map<String, dynamic> j) => SyncPlaylist(
        name: (j['n'] ?? '') as String,
        url: (j['u'] ?? '') as String,
      );
}

/// 配對兌換結果：長期 Token ＋ 電腦回的兩條路（區網基址清單、遠端隧道網址）。
class PairResult {
  final String token;
  final List<String> lan;
  final String tunnel;
  PairResult({required this.token, required this.lan, required this.tunnel});
}

class SyncClient {
  static final _http = HttpClient()..connectionTimeout = const Duration(seconds: 8);

  /// 把「ip:port」或完整基址正規成完整基址（帶 scheme、去尾隨斜線）。
  static String baseOf(String host) {
    var h = host.trim().replaceAll(RegExp(r'/+$'), '');
    if (h.startsWith('http://') || h.startsWith('https://')) return h;
    return 'http://$h';
  }

  /// 統一請求入口：有 token 就帶上 x-sync-token（遠端同步驗證用）。
  static Future<HttpClientRequest> _get(SyncHost host, Uri uri) async {
    final req = await _http.getUrl(uri);
    if (host.token.isNotEmpty) req.headers.set('x-sync-token', host.token);
    return req;
  }

  /// UDP 廣播找區網電腦（3 秒）。回傳找到的主機（可能多台）。
  /// token 會存進回傳的主機，點下去同步才不用再填驗證。
  static Future<List<SyncHost>> discover(
      {Duration timeout = const Duration(seconds: 3), String? token}) async {
    final effectiveToken = (token != null && token.isNotEmpty)
        ? token
        : ConfigService.instance.config.syncServerToken;
    final found = <String, SyncHost>{};
    RawDatagramSocket? sock;
    try {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      sock.broadcastEnabled = true;
      sock.send(utf8.encode(SyncServer.discoverMagic),
          InternetAddress('255.255.255.255'), SyncServer.udpPort);
      final doneAt = DateTime.now().add(timeout);
      await for (final e in sock.timeout(timeout + const Duration(seconds: 1))) {
        if (e != RawSocketEvent.read) continue;
        final dg = sock.receive();
        if (dg == null) continue;
        String msg = '';
        try {
          msg = utf8.decode(dg.data).trim();
        } catch (_) {
          continue;
        }
        if (!msg.startsWith(SyncServer.herePrefix)) continue;
        final parts = msg.split('|');
        if (parts.length < 3) continue;
        final port = int.tryParse(parts[1]) ?? 0;
        if (port <= 0) continue;
        final key = '${dg.address.address}:$port';
        found[key] = SyncHost(
          ip: dg.address.address,
          port: port,
          tracks: int.tryParse(parts[2]) ?? 0,
          token: effectiveToken,
        );
        if (DateTime.now().isAfter(doneAt)) break;
      }
    } catch (_) {
    } finally {
      try {
        sock?.close();
      } catch (_) {}
    }
    return found.values.toList();
  }

  static Future<SyncHost?> ping(String ip, int port,
      {String? token,
      String? ipOverride,
      Duration timeout = const Duration(seconds: 5)}) async {
    // 語意：沒傳（null）才用設定存的 Token；明確傳空字串 = 不帶 Token。
    final effectiveToken =
        token ?? ConfigService.instance.config.syncServerToken;
    final url = ipOverride ?? 'http://$ip:$port';
    try {
      final req = await _http
          .getUrl(Uri.parse('$url/api/ping'))
          .timeout(timeout);
      if (effectiveToken.isNotEmpty) {
        req.headers.set('x-sync-token', effectiveToken);
      }
      final resp = await req.close().timeout(timeout);
      if (resp.statusCode != 200) return null;
      final body = await resp.transform(utf8.decoder).join();
      final j = jsonDecode(body) as Map<String, dynamic>;
      if (j['app'] != 'playlist-admin') return null;
      return SyncHost(
          ip: ipOverride ?? ip,
          port: port,
          tracks: (j['tracks'] as num?)?.toInt() ?? 0,
          token: effectiveToken);
    } catch (_) {
      return null;
    }
  }

  /// 用完整基址（http://ip:port 或 https://隧道網址）ping。
  static Future<SyncHost?> pingBaseUrl(String base,
      {String? token, Duration timeout = const Duration(seconds: 5)}) async {
    final b = baseOf(base);
    final uri = Uri.tryParse(b);
    if (uri == null || uri.host.isEmpty) return null;
    final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
    return ping(uri.host, port, ipOverride: b, token: token, timeout: timeout);
  }

  /// 自動選路（比照 OpenCode 的處理）：同一組憑證，區網通就區網直連，
  /// 不通才走遠端隧道。順序：已存的區網基址 → UDP 搜尋區網 → 遠端隧道。
  static Future<SyncHost?> connectBest({bool tryDiscover = true}) async {
    final cfg = ConfigService.instance.config;
    final token = cfg.syncServerToken;
    for (final base in cfg.syncLanHosts) {
      final h = await pingBaseUrl(base,
          token: token, timeout: const Duration(seconds: 2));
      if (h != null) return h;
    }
    if (tryDiscover) {
      final hosts = await discover(token: token);
      for (final found in hosts) {
        final h = await ping(found.ip, found.port,
            token: token, timeout: const Duration(seconds: 2));
        if (h != null) return h;
      }
    }
    // 舊版配對只有存最後連線位址：當備援試一次（升級後不用重掃 QR）。
    if (cfg.lastSyncHost.isNotEmpty &&
        cfg.lastSyncHost != cfg.syncRemoteUrl) {
      final h = await pingBaseUrl(cfg.lastSyncHost,
          token: token, timeout: const Duration(seconds: 4));
      if (h != null) return h;
    }
    if (cfg.syncRemoteUrl.isNotEmpty) {
      return pingBaseUrl(cfg.syncRemoteUrl,
          token: token, timeout: const Duration(seconds: 6));
    }
    return null;
  }

  /// 兌換一次性配對連結（OpenCode 式）：成功回 Token＋兩條路，失敗（過期/已用）回 null。
  static Future<PairResult?> redeemPair(String connectUrl) async {
    try {
      final req = await _http
          .getUrl(Uri.parse(connectUrl))
          .timeout(const Duration(seconds: 15));
      final resp = await req.close().timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) return null;
      final body = await resp.transform(utf8.decoder).join();
      final j = jsonDecode(body) as Map<String, dynamic>;
      final tok = j['token'] as String?;
      if (tok == null || tok.isEmpty) return null;
      final lan = (j['lan'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .where((e) => e.isNotEmpty)
              .toList() ??
          <String>[];
      return PairResult(
          token: tok, lan: lan, tunnel: (j['tunnel'] as String?) ?? '');
    } catch (_) {
      return null;
    }
  }

  /// 兌換一次性配對連結：只回長期 Token（舊呼叫端相容），失敗回 null。
  static Future<String?> redeemPairCode(String connectUrl) async {
    final r = await redeemPair(connectUrl);
    return r?.token;
  }

  static Future<List<SyncTrack>> fetchTracks(SyncHost host) async {
    final req = await _get(host, Uri.parse('${host.baseUrl}/api/tracks'))
        .timeout(const Duration(seconds: 30));
    final resp = await req.close().timeout(const Duration(seconds: 60));
    if (resp.statusCode != 200) {
      throw Exception('電腦回了 ${resp.statusCode}');
    }
    final body = await resp.transform(utf8.decoder).join();
    final list = jsonDecode(body) as List<dynamic>;
    return list
        .map((e) => SyncTrack.fromJson(e as Map<String, dynamic>))
        .where((t) => t.path.isNotEmpty)
        .toList();
  }

  /// 抓電腦歌單清單（m3u8 名＋Spotify URL 對照）。
  static Future<List<SyncPlaylist>> fetchPlaylists(SyncHost host) async {
    final req = await _get(host, Uri.parse('${host.baseUrl}/api/playlists'))
        .timeout(const Duration(seconds: 30));
    final resp = await req.close().timeout(const Duration(seconds: 60));
    if (resp.statusCode != 200) {
      throw Exception('電腦回了 ${resp.statusCode}');
    }
    final body = await resp.transform(utf8.decoder).join();
    final list = jsonDecode(body) as List<dynamic>;
    return list
        .map((e) => SyncPlaylist.fromJson(e as Map<String, dynamic>))
        .where((p) => p.name.isNotEmpty)
        .toList();
  }

  /// 從 m3u8 內容解析歌曲 stem（小寫、去副檔名），與 diff 的比對鍵一致。
  static Set<String> playlistStemsFromContent(String content) {
    final out = <String>{};
    for (final raw in content.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      var name = line.split(RegExp(r'[\\/]')).last.trim();
      try {
        name = Uri.decodeComponent(name);
      } catch (_) {}
      final stem = name.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase();
      if (stem.isNotEmpty) out.add(stem);
    }
    return out;
  }

  /// 只保留歌單上的歌（依 stem），同 stem 只留第一首（避免未分類複本重複下載）。
  static List<SyncTrack> onlyPlaylistTracks(
      List<SyncTrack> remote, Set<String> stems) {
    final seen = <String>{};
    final out = <SyncTrack>[];
    for (final t in remote) {
      final stem = t.path
          .split('/')
          .last
          .replaceAll(RegExp(r'\.\w+$'), '')
          .toLowerCase();
      if (!stems.contains(stem) || !seen.add(stem)) continue;
      out.add(t);
    }
    return out;
  }

  /// 抓電腦端全部（非內部）歌單內容，彙總歌曲 stem 集合。
  /// 全部抓不到時直接拋錯：寧可停手，也不能退回搬整個歌庫。
  static Future<Set<String>> fetchPlaylistStems(SyncHost host) async {
    final lists = await fetchPlaylists(host);
    final out = <String>{};
    var gotAny = false;
    for (final p in lists) {
      if (PlaylistParser.isInternalPlaylist(p.name)) continue;
      final text = await fetchPlaylistText(host, p.name);
      if (text != null) {
        gotAny = true;
        out.addAll(playlistStemsFromContent(text));
      }
    }
    if (!gotAny) throw Exception('抓不到電腦歌單內容');
    return out;
  }

  /// 下單一歌單的 m3u8 原文（不寫檔）。失敗回 null。
  static Future<String?> fetchPlaylistText(SyncHost host, String name) async {
    try {
      final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      if (safe.isEmpty || safe.contains('..')) return null;
      final req = await _get(host, Uri.parse(
              '${host.baseUrl}/playlist/${Uri.encodeComponent(safe)}'))
          .timeout(const Duration(seconds: 15));
      final resp = await req.close().timeout(const Duration(seconds: 60));
      if (resp.statusCode != 200) return null;
      return await resp.transform(utf8.decoder).join();
    } catch (_) {
      return null;
    }
  }

  /// 保證本機歌單目錄存在（新結構 `<base>/library/playlists`）。
  /// 舊 `<base>/playlists` 非空且新目錄不存在時直接改名遷移（內容不搬不刪）；
  /// 改名失敗（跨卷等）退回舊目錄。僅在「新目錄不存在」時觸發。
  static Future<Directory> ensureLocalPlaylists() async {
    await ensureLocalLibrary(); // 順便補 basePath（手機首次是空的）
    final cfg = ConfigService.instance.config;
    final sep = Platform.pathSeparator;
    return _migrateDir(
      Directory(joinPath(joinPath(cfg.basePath, 'library'), 'playlists')),
      Directory('${cfg.basePath}${sep}playlists'),
    );
  }

  /// 下單一歌單檔（覆寫本機同名）。回傳 true=成功。
  static Future<bool> downloadPlaylist(SyncHost host, String name) async {
    try {
      final dir = await ensureLocalPlaylists();
      final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      if (safe.isEmpty || safe.contains('..')) return false;
      final req = await _get(host, Uri.parse(
              '${host.baseUrl}/playlist/${Uri.encodeComponent(safe)}'))
          .timeout(const Duration(seconds: 15));
      final resp = await req.close().timeout(const Duration(seconds: 60));
      if (resp.statusCode != 200) return false;
      final bytes = await resp.fold<List<int>>(
          [], (prev, chunk) => prev..addAll(chunk));
      if (bytes.isEmpty) return false;
      final target = File(
          '${dir.path}${Platform.pathSeparator}$safe.m3u8');
      await target.writeAsBytes(bytes, flush: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  static String _safeFileName(String n) =>
      n.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');

  /// 本機歌單封面檔路徑（同步時從電腦拉下來的圖）；basePath 未定時回 null。
  static String? localPlaylistCoverPath(String name) {
    final cfg = ConfigService.instance.config;
    if (cfg.basePath.isEmpty) return null;
    return joinPath(joinPath(cfg.cachePath, 'playlist_covers'), '${_safeFileName(name)}.img');
  }

  /// 下單一歌單封面圖（電腦端解析 Spotify 歌單圖後轉發位元組）。失敗回 false。
  static Future<bool> downloadPlaylistCover(SyncHost host, String name) async {
    try {
      final safe = _safeFileName(name);
      if (safe.isEmpty || safe.contains('..')) return false;
      final req = await _get(host, Uri.parse(
              '${host.baseUrl}/cover/${Uri.encodeComponent(safe)}'))
          .timeout(const Duration(seconds: 15));
      final resp = await req.close().timeout(const Duration(seconds: 60));
      if (resp.statusCode != 200) return false;
      final bytes = await resp.fold<List<int>>(
          [], (prev, chunk) => prev..addAll(chunk));
      if (bytes.isEmpty) return false;
      await ensureLocalLibrary();
      final dir = Directory(
          '${ConfigService.instance.config.cachePath}${Platform.pathSeparator}playlist_covers');
      await dir.create(recursive: true);
      final target =
          File('${dir.path}${Platform.pathSeparator}$safe.img');
      await target.writeAsBytes(bytes, flush: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 本機單曲封面檔路徑（同步歌曲時一起拉下來的圖）；basePath 未定回 null。
  static String? localTrackCoverPath(String stem) {
    final cfg = ConfigService.instance.config;
    if (cfg.basePath.isEmpty) return null;
    // 統一小寫命名：詳情頁本機比對的 stem 是小寫，大小寫不一致會找不到已同步的圖。
    final safe = _safeFileName(
        stem.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase());
    return joinPath(joinPath(cfg.cachePath, 'track_covers'), '$safe.img');
  }

  /// 下單一首歌的封面圖（電腦端先給嵌入圖、沒有再給 Spotify 搜尋圖）。
  /// 已存在（含 404 的空標記）直接回 true 不重打；404 寫空檔標記，
  /// 之後同步不再對同一首重打端點。真圖到位回 true，404 回 false。
  static Future<bool> downloadTrackCover(SyncHost host, String stem) async {
    try {
      await ensureLocalLibrary();
      final safeStem = _safeFileName(
          stem.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase());
      if (safeStem.isEmpty || safeStem.contains('..')) return false;
      final local = localTrackCoverPath(safeStem);
      // 0-byte 是舊版 404 空標記（或中斷殘檔）：視為缺圖重新下載，
      // 否則 existsSync 恆真會永遠跳過、UI 也永遠空白。
      if (local != null &&
          File(local).existsSync() &&
          File(local).lengthSync() > 0) {
        return true;
      }
      final req = await _get(host, Uri.parse(
              '${host.baseUrl}/trackcover/${Uri.encodeComponent(safeStem)}'))
          .timeout(const Duration(seconds: 15));
      final resp = await req.close().timeout(const Duration(seconds: 60));
      final dir = Directory(
          '${ConfigService.instance.config.cachePath}${Platform.pathSeparator}track_covers');
      await dir.create(recursive: true);
      final target = File('${dir.path}${Platform.pathSeparator}$safeStem.img');
      if (resp.statusCode == 404) {
        await target.writeAsBytes(const [], flush: true);
        return false;
      }
      if (resp.statusCode != 200) return false;
      final bytes = await resp.fold<List<int>>(
          [], (prev, chunk) => prev..addAll(chunk));
      if (bytes.isEmpty) return false;
      await target.writeAsBytes(bytes, flush: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 下單一首歌的歌詞檔（電腦端演出 .lrc/.txt）寫到本機歌詞夾，
  /// 檔名用本機 mp3 的 stem（保留大小寫，與 LyricsPage 本機讀取路徑一致）。
  /// 已有、或電腦端沒有（404）都回 false（不寫空標記：歌詞之後可能才補上）。
  static Future<bool> downloadLyricsSidecar(SyncHost host, String stem) async {
    try {
      await ensureLocalLibrary();
      final cfg = ConfigService.instance.config;
      final localStem = _safeFileName(stem.replaceAll(RegExp(r'\.\w+$'), ''));
      if (localStem.isEmpty) return false;
      final target =
          File('${cfg.lyricsPath}${Platform.pathSeparator}$localStem.lrc');
      if (await target.exists()) return false;
      final req = await _get(
          host,
          Uri.parse(
              '${host.baseUrl}/lyrics/${Uri.encodeComponent(localStem.toLowerCase())}'))
          .timeout(const Duration(seconds: 15));
      final resp = await req.close().timeout(const Duration(seconds: 60));
      if (resp.statusCode != 200) return false;
      final bytes = await resp.fold<List<int>>(
          [], (prev, chunk) => prev..addAll(chunk));
      if (bytes.isEmpty) return false;
      await Directory(cfg.lyricsPath).create(recursive: true);
      await target.writeAsBytes(bytes, flush: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _dirHasEntries(Directory d) async {
    await for (final _ in d.list(followLinks: false)) {
      return true;
    }
    return false;
  }

  /// 目錄改名一次遷移：新目錄不存在、舊目錄存在且非空時直接 rename
  /// （同檔案系統單一操作，不複製不刪除）；失敗（跨卷 EXDEV 等）退回舊目錄。
  static Future<Directory> _migrateDir(
      Directory newDir, Directory oldDir) async {
    if (!await newDir.exists() &&
        await oldDir.exists() &&
        await _dirHasEntries(oldDir)) {
      try {
        await newDir.parent.create(recursive: true);
        await oldDir.rename(newDir.path);
        return newDir;
      } catch (_) {
        return oldDir;
      }
    }
    await newDir.create(recursive: true);
    return newDir;
  }

  /// 保證本機音樂庫目錄存在（手機首次 basePath 是空的 → 指到 app 文件夾）。
  /// 新結構 `<base>/library/tracks`；舊 `<base>/music` 非空時改名遷移一次，
  /// 之後 musicPath getter（新優先）與本函式指向同一目錄，不再自我鎖定舊結構。
  /// 歌詞夾同法：`<base>/<歌詞夾名>` → `<base>/data/lyrics`。
  /// （musicPath 在目錄不存在時會退回 basePath，不能直接拿來用；
  /// 若使用者手動先建了空的 library/tracks，getter 會翻轉優先序——
  /// 本函式維持新優先回新目錄，此邊界情況已在 getter 註解說明。）
  static Future<Directory> ensureLocalLibrary() async {
    final cfg = ConfigService.instance.config;
    if (cfg.basePath.isEmpty) {
      if (await ConfigService.instance.ensureBasePath()) {
        await ConfigService.instance.save();
      } else {
        // 桌面/測試環境 ensureBasePath 不擅自決定路徑：沿用文件目錄保底。
        final docs = await getApplicationDocumentsDirectory();
        cfg.basePath =
            '${docs.path}${Platform.pathSeparator}playlist-admin';
        await ConfigService.instance.save();
      }
    }
    final sep = Platform.pathSeparator;
    final base = cfg.basePath;
    final dir = await _migrateDir(
      Directory(joinPath(joinPath(base, 'library'), 'tracks')),
      Directory('$base${sep}music'),
    );
    await _migrateDir(
      Directory(joinPath(joinPath(base, 'data'), 'lyrics')),
      Directory('$base${sep}${cfg.lyricsFolderName}'),
    );
    return dir;
  }

  /// 本機索引：檔名（小寫 stem）→ (size, mtime)。
  static Future<Map<String, (int size, int mtime)>> localIndex() async {
    final out = <String, (int size, int mtime)>{};
    final dir = await ensureLocalLibrary();
    if (!await dir.exists()) return out;
    await for (final f in dir.list(recursive: true, followLinks: false)) {
      if (f is! File) continue;
      // 全站正規集合：過渡 m4a/webm 計入本地（播得到），同步換成 MP3 後刪舊檔。
      if (!isAudioFile(f.path)) continue;
      try {
        final st = await f.stat();
        final stem = f.uri.pathSegments.last
            .replaceAll(RegExp(r'\.\w+$'), '')
            .toLowerCase();
        out[stem] =
            (st.size, st.modified.millisecondsSinceEpoch);
      } catch (_) {}
    }
    return out;
  }

  /// 本機有、但不在任何歌單上的 stem（清除非歌單歌曲用，只算不刪）。
  static List<String> extraStems(
          Map<String, (int size, int mtime)> local,
          Set<String> playlistStems) =>
      local.keys.where((s) => !playlistStems.contains(s)).toList();

  /// 比對：回傳需要下載的（本機沒有 / 大小不同 / 電腦版新 2 秒以上）。
  /// 用檔名 stem 比（手機可能只有子集；路徑結構不要求一致）。
  static List<SyncTrack> diff(
      List<SyncTrack> remote, Map<String, (int size, int mtime)> local) {
    final out = <SyncTrack>[];
    for (final t in remote) {
      final stem = t.path
          .split('/')
          .last
          .replaceAll(RegExp(r'\.\w+$'), '')
          .toLowerCase();
      final l = local[stem];
      if (l == null) {
        out.add(t);
        continue;
      }
      if (l.$1 != t.size) {
        out.add(t);
        continue;
      }
      if ((t.mtime - l.$2).abs() > 2000 && t.mtime > l.$2) out.add(t);
    }
    return out;
  }

  /// 下載單檔（串流寫 .part → 改名 → 對齊 mtime）。回傳 true=成功。
  /// onError 帶回最後一次失敗原因（UI 可顯示，不再無聲失敗）。
  static Future<bool> download(
    SyncHost host,
    SyncTrack track, {
    void Function(int done, int total)? onProgress,
    void Function(String msg)? onError,
    int retries = 2,
  }) async {
    final dir = await ensureLocalLibrary();
    final target = File(
        '${dir.path}${Platform.pathSeparator}${track.path.replaceAll('/', Platform.pathSeparator)}');
    String lastErr = '';
    for (int attempt = 0; attempt <= retries; attempt++) {
      try {
        await target.parent.create(recursive: true);
        final part = File('${target.path}.part');
        final req = await _get(host, Uri.parse(
                '${host.baseUrl}/file/${track.path.split('/').map(Uri.encodeComponent).join('/')}'))
            .timeout(const Duration(seconds: 15));
        final resp = await req.close();
        if (resp.statusCode != 200) {
          lastErr = 'HTTP ${resp.statusCode}';
          throw Exception(lastErr);
        }
        final total = resp.contentLength;
        var done = 0;
        final sink = part.openWrite();
        try {
          await for (final chunk in resp.timeout(const Duration(seconds: 60))) {
            sink.add(chunk);
            done += chunk.length;
            if (onProgress != null) onProgress(done, total);
          }
        } finally {
          await sink.close();
        }
        if (total > 0 && done != total) {
          lastErr = '傳到一半斷線';
          throw Exception(lastErr);
        }
        if (track.size > 0 && done != track.size) {
          lastErr = '大小不符（要 ${track.size}，實 $done）';
          throw Exception(lastErr);
        }
        try {
          if (await target.exists()) await target.delete();
        } catch (_) {}
        await part.rename(target.path);
        // 全站統一 MP3：同目錄同 stem 的 m4a/webm 過渡檔刪掉，免雙份共存。
        try {
          final stem = target.uri.pathSegments.last
              .replaceAll(RegExp(r'\.\w+$'), '')
              .toLowerCase();
          await for (final f in target.parent.list(followLinks: false)) {
            if (f is! File || f.path == target.path) continue;
            final n = f.uri.pathSegments.last.toLowerCase();
            if ((n.endsWith('.m4a') || n.endsWith('.webm')) &&
                n.replaceAll(RegExp(r'\.\w+$'), '') == stem) {
              try {
                await f.delete();
              } catch (_) {}
            }
          }
        } catch (_) {}
        try {
          if (track.mtime > 0) {
            await target.setLastModified(
                DateTime.fromMillisecondsSinceEpoch(track.mtime));
          }
        } catch (_) {}
        return true;
      } catch (e) {
        lastErr = '$e';
        if (attempt == retries) {
          onError?.call(lastErr);
          return false;
        }
        await Future.delayed(Duration(seconds: 1 + attempt));
      }
    }
    onError?.call(lastErr.isEmpty ? '未知錯誤' : lastErr);
    return false;
  }
}
