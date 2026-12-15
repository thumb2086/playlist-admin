import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import '../../services/audio_exts.dart';
import '../../services/config_service.dart';
import '../../services/sync_client.dart';
import '../../services/sync_server.dart';

/// 同步頁狀態（Phase 4）：自動選路連線、區網搜尋、配對兌換、手動連線、
/// 比對差異、歌單同步、封面/歌詞補齊、清除非歌單歌曲、一鍵同步。
/// 相機掃碼頁、清除確認對話框與 SnackBar 留 Screen（token 欄同步經 callback）。
class SyncViewModel extends ChangeNotifier {
  SyncViewModel() {
    // 開頁自動選路：區網通就直連，不通走遠端隧道（不用每次重新掃碼）。
    WidgetsBinding.instance.addPostFrameCallback((_) => autoConnect());
  }

  List<SyncHost> hosts = [];
  SyncHost? host;
  bool busy = false;
  String status = '';
  List<SyncTrack> missing = [];
  // 本機有、但不在任何歌單的檔案（比對時算出，只列不自動刪）。
  List<String> extraFiles = [];
  int extraBytes = 0;
  int done = 0, total = 0, failed = 0;
  int plsDone = 0, plsTotal = 0;
  String current = '';
  double fileProgress = 0;
  bool cancel = false;
  bool _disposed = false;

  /// 已連線/配對後的 token 同步回 Screen 的 token 輸入框。
  void Function(String token)? onTokenSynced;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void say(String s) {
    status = s;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// 有配對紀錄時自動連線（區網優先、隧道備援）；沒配對過不打擾。
  Future<void> autoConnect() async {
    if (_disposed || host != null || busy) return;
    final cfg = ConfigService.instance.config;
    if (cfg.syncServerToken.isEmpty &&
        cfg.syncRemoteUrl.isEmpty &&
        cfg.syncLanHosts.isEmpty &&
        cfg.lastSyncHost.isEmpty) {
      return;
    }
    busy = true;
    _notify();
    try {
      final h = await SyncClient.connectBest();
      if (_disposed) return;
      if (h != null) {
        await connect(h);
        say('已自動連線（${h.kindLabel}）${h.baseUrl}（電腦共 ${h.tracks} 首），按「比對差異」。');
      }
    } finally {
      if (!_disposed) {
        busy = false;
        _notify();
      }
    }
  }

  /// 長期配對：按同步動作時若還沒連線，先自動選路續連（區網優先、隧道備援），
  /// 連得上就直接繼續，不用回去重掃 QR。
  Future<SyncHost?> _ensureHost() async {
    final cur = host;
    if (cur != null) return cur;
    if (busy) return null;
    say('自動連線中…');
    final h = await SyncClient.connectBest();
    if (_disposed) return null;
    if (h == null) {
      say('連不上電腦：同區網會自動直連，不在區網走遠端隧道；都連不上請確認電腦同步開關已開，必要時重掃設定頁配對 QR。');
      return null;
    }
    await connect(h);
    return h;
  }

  Future<void> discover(String tokenText) async {
    if (busy) return;
    busy = true;
    hosts = [];
    host = null;
    missing = [];
    _notify();
    say('正在搜尋區網電腦…（手機電腦須連同一個 Wi-Fi）');
    try {
      final hosts = await SyncClient.discover(token: tokenText.trim());
      if (_disposed) return;
      this.hosts = hosts;
      _notify();
      say(hosts.isEmpty
          ? '沒找到區網電腦。電腦不在同區網時掃配對 QR 走遠端隧道。'
          : '找到 ${hosts.length} 台，點一台連線。');
    } finally {
      if (!_disposed) {
        busy = false;
        _notify();
      }
    }
  }

  Future<void> connect(SyncHost h) async {
    host = h;
    missing = [];
    done = 0;
    total = 0;
    failed = 0;
    plsDone = 0;
    plsTotal = 0;
    _notify();
    // 記住電腦位址：直連播不動時，播放器經這台轉播（免再掃描）。
    try {
      final c = ConfigService.instance.config;
      c.lastSyncHost = h.baseUrl;
      if (h.token.isNotEmpty) c.syncServerToken = h.token;
      await ConfigService.instance.save();
    } catch (_) {}
    if (h.token.isNotEmpty) onTokenSynced?.call(h.token);
    say('已連線（${h.kindLabel}）${h.baseUrl}（電腦共 ${h.tracks} 首），按「比對差異」。');
  }

  /// 掃到的碼分派：配對連結走兌換，其餘當明碼基址直接 ping。
  Future<void> handleScannedCode(String code, {required String tokenText}) async {
    if (code.contains('/auth/connect/')) {
      await connectFromPairLink(code);
      return;
    }
    // 舊版明碼 QR（http://ip:port 或 https://隧道網址）：直接 ping 該基址。
    final trimmed = code.trim();
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      say('這個 QR 不是配對 QR（要掃電腦設定頁「手機同步」的配對 QR）');
      return;
    }
    busy = true;
    _notify();
    say('QR 掃到 $trimmed，連線中…');
    try {
      // Token 欄位空白時用設定存的長期 Token（null 才會自動帶入）。
      final fieldToken = tokenText.trim();
      final h = await SyncClient.pingBaseUrl(trimmed,
          token: fieldToken.isEmpty ? null : fieldToken);
      if (_disposed) return;
      if (h == null) {
        say('連不上（電腦同步沒開？不在同區網且隧道未就緒？重看電腦配對 QR）');
      } else {
        await connect(h);
      }
    } finally {
      if (!_disposed) {
        busy = false;
        _notify();
      }
    }
  }

  /// 統一 QR 配對：掃到 /auth/connect/<碼> 連結 → 兌換 Token 與兩條路 →
  /// 存進設定，之後開頁自動選路（同區網直連優先、遠端隧道備援）。
  Future<void> connectFromPairLink(String raw) async {
    final url = raw.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) {
      say('配對連結格式不對。');
      return;
    }
    if (busy) return;
    busy = true;
    _notify();
    say('配對中…');
    try {
      final r = await SyncClient.redeemPair(url);
      if (_disposed) return;
      if (r == null) {
        say('配對碼無效或已過期（5 分鐘、只能用一次）。看電腦設定頁的新 QR 重掃。');
        return;
      }
      onTokenSynced?.call(r.token);
      // 存兩條路：之後開頁自動選路就靠它們，不用再掃碼。
      try {
        final c = ConfigService.instance.config;
        c.syncServerToken = r.token;
        if (r.lan.isNotEmpty) c.syncLanHosts = r.lan;
        if (r.tunnel.isNotEmpty) c.syncRemoteUrl = r.tunnel;
        await ConfigService.instance.save();
      } catch (_) {}
      final scannedBase = uri.hasPort && uri.port != 0
          ? '${uri.scheme}://${uri.host}:${uri.port}'
          : '${uri.scheme}://${uri.host}';
      // 選路：兌換回來的區網清單優先，其次掃到的基址，最後遠端隧道。
      SyncHost? h;
      for (final base in r.lan) {
        h = await SyncClient.pingBaseUrl(base,
            token: r.token, timeout: const Duration(seconds: 3));
        if (h != null) break;
      }
      h ??= await SyncClient.pingBaseUrl(scannedBase,
          token: r.token, timeout: const Duration(seconds: 5));
      if (h == null && r.tunnel.isNotEmpty) {
        h = await SyncClient.pingBaseUrl(r.tunnel,
            token: r.token, timeout: const Duration(seconds: 6));
      }
      if (_disposed) return;
      if (h == null) {
        say('配對成功但連不上伺服器（電腦同步沒開？隧道未就緒？）');
      } else {
        await connect(h);
        say('配對完成（${h.kindLabel}）${h.baseUrl}。之後開頁會自動連線，不用再掃 QR。');
      }
    } finally {
      if (!_disposed) {
        busy = false;
        _notify();
      }
    }
  }

  Future<void> connectManual(
      {required String raw,
      required String portText,
      required String tokenText}) async {
    final trimmedRaw = raw.trim();
    // Token 欄位留空時自動用設定存的長期 Token，不用重填。
    final fieldToken = tokenText.trim();
    final token = fieldToken.isNotEmpty
        ? fieldToken
        : ConfigService.instance.config.syncServerToken;
    if (trimmedRaw.contains('/auth/connect/')) {
      await connectFromPairLink(trimmedRaw);
      return;
    }
    if (trimmedRaw.isEmpty) {
      say('IP 或遠端網址不能空。');
      return;
    }
    if (busy) return;
    busy = true;
    _notify();
    say('連線中…');
    try {
      SyncHost? h;
      String targetLabel;
      if (trimmedRaw.startsWith('http://') || trimmedRaw.startsWith('https://')) {
        // 遠端同步（Cloudflare Tunnel 等）：整串網址直接用，port 欄不用填。
        final url = trimmedRaw.replaceAll(RegExp(r'/+$'), '');
        final uri = Uri.tryParse(url);
        if (uri == null || uri.host.isEmpty) {
          say('網址格式不對（要像 https://sync.example.com）。');
          return;
        }
        final port =
            uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
        targetLabel = url;
        h = await SyncClient.ping(uri.host, port,
            ipOverride: url, token: token);
      } else {
        final port = int.tryParse(portText.trim()) ?? 0;
        if (port <= 0) {
          say('port 不對。預設 ${SyncServer.httpPortBase}，遠端網址可直接貼 https://… 不用填 port。');
          return;
        }
        targetLabel = '$trimmedRaw:$port';
        h = await SyncClient.ping(trimmedRaw, port, token: token);
      }
      if (_disposed) return;
      if (h == null) hipSay('連不上 $targetLabel（電腦開關沒開？網址/token 不對？）');
      else await connect(h);
    } finally {
      if (!_disposed) {
        busy = false;
        _notify();
      }
    }
  }

  // say 的別名（上方 connectManual 分支用，避免與區域變數混淆時好讀）。
  void hipSay(String s) => say(s);

  Future<void> diff() async {
    if (busy) return;
    final h = await _ensureHost();
    if (h == null || _disposed) return;
    busy = true;
    missing = [];
    _notify();
    say('抓電腦歌單、掃本機…');
    try {
      // 只處理歌單上的歌：先彙總全部歌單的歌曲集合，再從電腦清單交集。
      final stems = await SyncClient.fetchPlaylistStems(h);
      final remoteAll = await SyncClient.fetchTracks(h);
      final remote = SyncClient.onlyPlaylistTracks(remoteAll, stems);
      final local = await SyncClient.localIndex();
      final missing = SyncClient.diff(remote, local);
      // 非歌單歌曲只算不刪：列出來讓使用者自己決定要不要清除。
      final extraStems = SyncClient.extraStems(local, stems);
      final extraFiles = <String>[];
      var extraBytes = 0;
      if (extraStems.isNotEmpty) {
        final musicDir = await SyncClient.ensureLocalLibrary();
        final byStem = <String, String>{};
        await for (final f
            in musicDir.list(recursive: true, followLinks: false)) {
          if (f is! File || !isAudioFile(f.path)) continue;
          final stem = f.uri.pathSegments.last
              .replaceAll(RegExp(r'\.\w+$'), '')
              .toLowerCase();
          byStem[stem] = f.path;
        }
        for (final s in extraStems) {
          final p = byStem[s];
          if (p != null) {
            extraFiles.add(p);
            extraBytes += local[s]?.$1 ?? 0;
          }
        }
      }
      if (_disposed) return;
      this.missing = missing;
      this.extraFiles = extraFiles;
      this.extraBytes = extraBytes;
      _notify();
      final baseMsg = missing.isEmpty
          ? '歌單上的歌已經完全同步，不缺歌。'
          : '歌單共 ${remote.length} 首（不含未分類），手機缺 ${missing.length} 首，按「一鍵同步」。';
      say(extraFiles.isNotEmpty
          ? '$baseMsg 另有 ${extraFiles.length} 首不在歌單（約 ${(extraBytes / 1048576).toStringAsFixed(1)} MB），可按「清除非歌單歌曲」。'
          : baseMsg);
    } catch (e) {
      say('比對失敗：$e');
    } finally {
      if (!_disposed) {
        busy = false;
        _notify();
      }
    }
  }

  /// 歌單同步：清單→逐一下載 m3u8→urlNames 補上缺的（音樂庫卡片靠它長出來）。
  /// 覆寫本機同名歌單（電腦是唯一真相來源）。
  Future<void> syncPlaylists() async {
    if (busy) return;
    final h = await _ensureHost();
    if (h == null || _disposed) return;
    busy = true;
    plsDone = 0;
    plsTotal = 0;
    _notify();
    say('抓電腦歌單清單…');
    try {
      final remote = await SyncClient.fetchPlaylists(h);
      if (_disposed) return;
      if (remote.isEmpty) {
        say('電腦沒有歌單。');
        return;
      }
      plsTotal = remote.length;
      _notify();
      var ok = 0;
      var urlAdded = 0;
      var covers = 0;
      for (final p in remote) {
        if (_disposed) break;
        final good = await SyncClient.downloadPlaylist(h, p.name);
        if (_disposed) break;
        if (good) {
          ok++;
          // 關鍵修正：同步歌單時同步註冊 Spotify URL（去重、自動存檔）
          if (p.url.isNotEmpty) {
            await ConfigService.registerSpotifyUrl(p.url, p.name);
            urlAdded++;
          }
          if (await SyncClient.downloadPlaylistCover(h, p.name)) covers++;
        }
        plsDone = ok;
        _notify();
      }
      // 單曲封面補齊：只打還沒有圖的（404 留空標記，之後不再重打）
      var trackCovers = 0;
      var lyricCount = 0;
      List<String> mine = const [];
      try {
        final stems = await SyncClient.fetchPlaylistStems(h);
        final local = await SyncClient.localIndex();
        mine = local.keys.where(stems.contains).toList();
        // 封面回填涵蓋歌單上全部曲目（串流曲的列縮圖/播放列也靠它）；
        // 歌詞仍只補已下載到手機的曲目。
        trackCovers = await _backfillTrackCovers(h, stems.toList());
        lyricCount = await _backfillLyrics(h, mine);
      } catch (_) {}
      if (_disposed) return;
      say('歌單同步完成：$ok/${remote.length}（音樂庫多了 $urlAdded 個歌單/URL，封面 $covers 張${trackCovers > 0 ? '，單曲封面 $trackCovers 張' : ''}${lyricCount > 0 ? '，歌詞 $lyricCount 首' : ''}）');
    } catch (e) {
      say('歌單同步失敗：$e');
    } finally {
      if (!_disposed) {
        busy = false;
        _notify();
      }
    }
  }

  /// 補單曲封面：本地還沒有圖檔的 stem 才打端點（404 會留空標記不再重打）。
  /// 4 路並行（伺服器端每首要抽圖，逐首等會太久），過程顯示進度。
  Future<int> _backfillTrackCovers(SyncHost h, List<String> stems) async {
    var added = 0;
    var processed = 0;
    for (var i = 0; i < stems.length; i += 4) {
      if (_disposed) break;
      final batch = stems.skip(i).take(4).toList();
      final results = await Future.wait(batch.map((stem) async {
        final local = SyncClient.localTrackCoverPath(stem);
        // 0-byte 空標記視為缺圖（見 downloadTrackCover 註解）。
        if (local != null &&
            File(local).existsSync() &&
            File(local).lengthSync() > 0) {
          return false;
        }
        return SyncClient.downloadTrackCover(h, stem);
      }));
      added += results.where((e) => e).length;
      processed += batch.length;
      if (processed < stems.length) {
        say('補單曲封面中… $processed/${stems.length}');
      }
    }
    return added;
  }

  /// 補歌詞檔：本地還沒有 .lrc 的 stem 才打端點，4 路並行。
  Future<int> _backfillLyrics(SyncHost h, List<String> stems) async {
    var added = 0;
    var processed = 0;
    for (var i = 0; i < stems.length; i += 4) {
      if (_disposed) break;
      final batch = stems.skip(i).take(4).toList();
      final results = await Future.wait(
          batch.map((stem) => SyncClient.downloadLyricsSidecar(h, stem)));
      added += results.where((e) => e).length;
      processed += batch.length;
      if (processed < stems.length) {
        say('補歌詞中… $processed/${stems.length}');
      }
    }
    return added;
  }

  /// 清除非歌單歌曲（確認對話框由 Screen 先跳）：只刪 App 音樂資料夾內的檔案
  /// （含歌詞與單曲封面）。
  Future<void> cleanupExtras() async {
    if (busy || extraFiles.isEmpty) return;
    busy = true;
    _notify();
    var done = 0, failed = 0;
    final cfg = ConfigService.instance.config;
    final musicRoot = (await SyncClient.ensureLocalLibrary()).path;
    for (final path in List.of(extraFiles)) {
      try {
        if (!path.startsWith(musicRoot)) {
          failed++;
          continue;
        }
        final stem = path
            .split(RegExp(r'[\\/]'))
            .last
            .replaceAll(RegExp(r'\.\w+$'), '');
        await File(path).delete();
        for (final ext in const ['.lrc', '.txt']) {
          final side =
              File('${cfg.lyricsPath}${Platform.pathSeparator}$stem$ext');
          if (await side.exists()) await side.delete();
        }
        final cov = SyncClient.localTrackCoverPath(stem);
        if (cov != null && await File(cov).exists()) {
          await File(cov).delete();
        }
        done++;
      } catch (_) {
        failed++;
      }
    }
    if (_disposed) return;
    busy = false;
    if (failed == 0) {
      extraFiles = [];
      extraBytes = 0;
    }
    _notify();
    say('已清除 $done 首非歌單歌曲${failed > 0 ? '，失敗 $failed 首（再按一次重新比對）' : ''}');
  }

  void cancelRun() {
    cancel = true;
    _notify();
  }

  /// 回傳最終 SnackBar 訊息（null=無事發生），由 Screen 顯示。
  Future<String?> syncAll() async {
    final h = host;
    if (h == null || busy) return null;
    // 先同步歌單（更新手機 m3u8 的檔名/路徑）再比對下載：電腦端重新命名過的
    // 檔案，舊歌單路徑對不上新檔名，只拉歌不更新歌單會讓手機播不到
    // （走串流失敗跳歌、匹配率看起來不到 100%）。
    await syncPlaylists();
    await diff();
    if (missing.isEmpty || _disposed) return null;
    busy = true;
    cancel = false;
    done = 0;
    failed = 0;
    total = missing.length;
    fileProgress = 0;
    _notify();
    // 封面補齊清單 = 歌單上的歌（先試全量，拿不到就退回本次要下載的）
    var coverStems = missing
        .map((t) => t.path
            .split('/')
            .last
            .replaceAll(RegExp(r'\.\w+$'), ''))
        .toList();
    try {
      final stems = await SyncClient.fetchPlaylistStems(h);
      final remoteAll = await SyncClient.fetchTracks(h);
      final remote = SyncClient.onlyPlaylistTracks(remoteAll, stems);
      coverStems = remote
          .map((t) => t.path
              .split('/')
              .last
              .replaceAll(RegExp(r'\.\w+$'), ''))
          .toList();
    } catch (_) {}
    if (_disposed) return null;
    for (final t in List.of(missing)) {
      if (cancel || _disposed) break;
      current = t.path.split('/').last;
      _notify();
      final ok = await SyncClient.download(h, t,
          onProgress: (d, total) {
        if (_disposed) return;
        // 每 5% 更新一次就好，一直 setState 會卡。
        final p = total > 0 ? d / total : 0.0;
        if ((p - fileProgress).abs() > 0.05 || p >= 1) {
          fileProgress = p;
          _notify();
        }
      });
      if (_disposed) break;
      if (ok) {
        done++;
        missing.remove(t);
      } else {
        failed++;
        done++;
      }
      fileProgress = 0;
      _notify();
    }
    if (_disposed) return null;
    busy = false;
    _notify();
    var coverAdded = 0;
    var lyricAdded = 0;
    if (!cancel) {
      try {
        coverAdded = await _backfillTrackCovers(h, coverStems);
        lyricAdded = await _backfillLyrics(h, coverStems);
      } catch (_) {}
    }
    if (_disposed) return null;
    final msg = cancel
        ? '已取消：成功 $done 首、失敗 $failed 首'
        : '同步完成：成功 $done 首${failed > 0 ? '、失敗 $failed 首' : ''}${coverAdded > 0 ? '，封面補了 $coverAdded 張' : ''}${lyricAdded > 0 ? '，歌詞 $lyricAdded 首' : ''}';
    say(msg);
    return msg;
  }
}
