import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../services/audio_exts.dart';
import '../services/sync_client.dart';
import '../services/sync_server.dart';
import '../services/config_service.dart';
import '../widgets/dark_theme.dart';

/// 手機一鍵同步：從區網電腦把 mp3 拉下來（全程區網、不耗行動數據）。
/// 電腦端先在「設定 → 手機同步（區網）」打開開關。
class SyncPage extends StatefulWidget {
  const SyncPage({super.key});
  @override
  State<SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends State<SyncPage> {
  final _ipCtrl = TextEditingController();
  final _portCtrl = TextEditingController(text: '${SyncServer.httpPortBase}');
  final _tokenCtrl = TextEditingController(
      text: ConfigService.instance.config.syncServerToken);
  List<SyncHost> _hosts = [];
  SyncHost? _host;
  bool _busy = false;
  String _status = '';
  List<SyncTrack> _missing = [];
  // 本機有、但不在任何歌單的檔案（比對時算出，只列不自動刪）。
  List<String> _extraFiles = [];
  int _extraBytes = 0;
  int _done = 0, _total = 0, _failed = 0;
  int _plsDone = 0, _plsTotal = 0;
  String _current = '';
  double _fileProgress = 0;
  bool _cancel = false;

  @override
  void initState() {
    super.initState();
    // 開頁自動選路：區網通就直連，不通走遠端隧道（不用每次重新掃碼）。
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoConnect());
  }

  /// 有配對紀錄時自動連線（區網優先、隧道備援）；沒配對過不打擾。
  Future<void> _autoConnect() async {
    if (!mounted || _host != null || _busy) return;
    final cfg = ConfigService.instance.config;
    if (cfg.syncServerToken.isEmpty &&
        cfg.syncRemoteUrl.isEmpty &&
        cfg.syncLanHosts.isEmpty &&
        cfg.lastSyncHost.isEmpty) {
      return;
    }
    setState(() => _busy = true);
    try {
      final h = await SyncClient.connectBest();
      if (!mounted) return;
      if (h != null) {
        await _connect(h);
        _say('已自動連線（${h.kindLabel}）${h.baseUrl}（電腦共 ${h.tracks} 首），按「比對差異」。');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 長期配對：按同步動作時若還沒連線，先自動選路續連（區網優先、隧道備援），
  /// 連得上就直接繼續，不用回去重掃 QR。
  Future<SyncHost?> _ensureHost() async {
    final cur = _host;
    if (cur != null) return cur;
    if (_busy) return null;
    _say('自動連線中…');
    final h = await SyncClient.connectBest();
    if (!mounted) return null;
    if (h == null) {
      _say('連不上電腦：同區網會自動直連，不在區網走遠端隧道；都連不上請確認電腦同步開關已開，必要時重掃設定頁配對 QR。');
      return null;
    }
    await _connect(h);
    return h;
  }

  @override
  void dispose() {
    _ipCtrl.dispose();
    _portCtrl.dispose();
    _tokenCtrl.dispose();
    super.dispose();
  }

  void _say(String s) {
    if (!mounted) return;
    setState(() => _status = s);
  }

  Future<void> _discover() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _hosts = [];
      _host = null;
      _missing = [];
    });
    _say('正在搜尋區網電腦…（手機電腦須連同一個 Wi-Fi）');
    try {
      final hosts = await SyncClient.discover(token: _tokenCtrl.text.trim());
      if (!mounted) return;
      setState(() => _hosts = hosts);
      _say(hosts.isEmpty
          ? '沒找到區網電腦。電腦不在同區網時掃配對 QR 走遠端隧道。'
          : '找到 ${hosts.length} 台，點一台連線。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connect(SyncHost h) async {
    setState(() {
      _host = h;
      _missing = [];
      _done = 0;
      _total = 0;
      _failed = 0;
      _plsDone = 0;
      _plsTotal = 0;
    });
    // 記住電腦位址：直連播不動時，播放器經這台轉播（免再掃描）。
    try {
      final c = ConfigService.instance.config;
      c.lastSyncHost = h.baseUrl;
      if (h.token.isNotEmpty) c.syncServerToken = h.token;
      await ConfigService.instance.save();
    } catch (_) {}
    if (h.token.isNotEmpty) _tokenCtrl.text = h.token;
    _say('已連線（${h.kindLabel}）${h.baseUrl}（電腦共 ${h.tracks} 首），按「比對差異」。');
  }

  /// 掃電腦設定頁的 QR（內容就是 http://ip:port）：掃到→ping→連線。
  /// 相機被拒/掃到別的東西都有文字回報，不靜默失敗。
  Future<void> _scanQr() async {
    if (_busy) return;
    String? code;
    try {
      code = await Navigator.of(context).push<String>(
        MaterialPageRoute(builder: (_) => const _ScanPage()),
      );
    } catch (e) {
      _say('開相機失敗：$e（檢查相機權限）');
      return;
    }
    if (!mounted || code == null || code.isEmpty) return;
    if (code.contains('/auth/connect/')) {
      await _connectFromPairLink(code);
      return;
    }
    // 舊版明碼 QR（http://ip:port 或 https://隧道網址）：直接 ping 該基址。
    final trimmed = code.trim();
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      _say('這個 QR 不是配對 QR（要掃電腦設定頁「手機同步」的配對 QR）');
      return;
    }
    setState(() => _busy = true);
    _say('QR 掃到 $trimmed，連線中…');
    try {
      // Token 欄位空白時用設定存的長期 Token（null 才會自動帶入）。
      final fieldToken = _tokenCtrl.text.trim();
      final h = await SyncClient.pingBaseUrl(trimmed,
          token: fieldToken.isEmpty ? null : fieldToken);
      if (!mounted) return;
      if (h == null) {
        _say('連不上（電腦同步沒開？不在同區網且隧道未就緒？重看電腦配對 QR）');
      } else {
        await _connect(h);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 統一 QR 配對：掃到 /auth/connect/<碼> 連結 → 兌換 Token 與兩條路 →
  /// 存進設定，之後開頁自動選路（同區網直連優先、遠端隧道備援）。
  Future<void> _connectFromPairLink(String raw) async {
    final url = raw.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) {
      _say('配對連結格式不對。');
      return;
    }
    if (_busy) return;
    setState(() => _busy = true);
    _say('配對中…');
    try {
      final r = await SyncClient.redeemPair(url);
      if (!mounted) return;
      if (r == null) {
        _say('配對碼無效或已過期（5 分鐘、只能用一次）。看電腦設定頁的新 QR 重掃。');
        return;
      }
      _tokenCtrl.text = r.token;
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
      if (!mounted) return;
      if (h == null) {
        _say('配對成功但連不上伺服器（電腦同步沒開？隧道未就緒？）');
      } else {
        await _connect(h);
        _say('配對完成（${h.kindLabel}）${h.baseUrl}。之後開頁會自動連線，不用再掃 QR。');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connectManual() async {
    final raw = _ipCtrl.text.trim();
    // Token 欄位留空時自動用設定存的長期 Token，不用重填。
    final fieldToken = _tokenCtrl.text.trim();
    final token = fieldToken.isNotEmpty
        ? fieldToken
        : ConfigService.instance.config.syncServerToken;
    if (raw.contains('/auth/connect/')) {
      await _connectFromPairLink(raw);
      return;
    }
    if (raw.isEmpty) {
      _say('IP 或遠端網址不能空。');
      return;
    }
    if (_busy) return;
    setState(() => _busy = true);
    _say('連線中…');
    try {
      SyncHost? h;
      String targetLabel;
      if (raw.startsWith('http://') || raw.startsWith('https://')) {
        // 遠端同步（Cloudflare Tunnel 等）：整串網址直接用，port 欄不用填。
        final url = raw.replaceAll(RegExp(r'/+$'), '');
        final uri = Uri.tryParse(url);
        if (uri == null || uri.host.isEmpty) {
          _say('網址格式不對（要像 https://sync.example.com）。');
          return;
        }
        final port =
            uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
        targetLabel = url;
        h = await SyncClient.ping(uri.host, port,
            ipOverride: url, token: token);
      } else {
        final port = int.tryParse(_portCtrl.text.trim()) ?? 0;
        if (port <= 0) {
          _say('port 不對。預設 ${SyncServer.httpPortBase}，遠端網址可直接貼 https://… 不用填 port。');
          return;
        }
        targetLabel = '$raw:$port';
        h = await SyncClient.ping(raw, port, token: token);
      }
      if (!mounted) return;
      if (h == null) {
        _say('連不上 $targetLabel（電腦開關沒開？網址/token 不對？）');
      } else {
        await _connect(h);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _diff() async {
    if (_busy) return;
    final h = await _ensureHost();
    if (h == null || !mounted) return;
    setState(() {
      _busy = true;
      _missing = [];
    });
    _say('抓電腦歌單、掃本機…');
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
      if (!mounted) return;
      setState(() {
        _missing = missing;
        _extraFiles = extraFiles;
        _extraBytes = extraBytes;
      });
      final baseMsg = missing.isEmpty
          ? '歌單上的歌已經完全同步，不缺歌。'
          : '歌單共 ${remote.length} 首（不含未分類），手機缺 ${missing.length} 首，按「一鍵同步」。';
      _say(extraFiles.isNotEmpty
          ? '$baseMsg 另有 ${extraFiles.length} 首不在歌單（約 ${(extraBytes / 1048576).toStringAsFixed(1)} MB），可按「清除非歌單歌曲」。'
          : baseMsg);
    } catch (e) {
      _say('比對失敗：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 歌單同步：清單→逐一下載 m3u8→urlNames 補上缺的（音樂庫卡片靠它長出來）。
  /// 覆寫本機同名歌單（電腦是唯一真相來源）。
  Future<void> _syncPlaylists() async {
    if (_busy) return;
    final h = await _ensureHost();
    if (h == null || !mounted) return;
    setState(() {
      _busy = true;
      _plsDone = 0;
      _plsTotal = 0;
    });
    _say('抓電腦歌單清單…');
    try {
      final remote = await SyncClient.fetchPlaylists(h);
      if (!mounted) return;
      if (remote.isEmpty) {
        _say('電腦沒有歌單。');
        return;
      }
      setState(() => _plsTotal = remote.length);
      var ok = 0;
      var urlAdded = 0;
      var covers = 0;
      for (final p in remote) {
        if (!mounted) break;
        final good = await SyncClient.downloadPlaylist(h, p.name);
        if (!mounted) break;
        if (good) {
          ok++;
          // 關鍵修正：同步歌單時同步註冊 Spotify URL（去重、自動存檔）
          if (p.url.isNotEmpty) {
            await ConfigService.registerSpotifyUrl(p.url, p.name);
            urlAdded++;
          }
          if (await SyncClient.downloadPlaylistCover(h, p.name)) covers++;
        }
        if (mounted) setState(() => _plsDone = ok);
      }
      // 單曲封面補齊：只打還沒有圖的（404 留空標記，之後不再重打）
      var trackCovers = 0;
      var lyricCount = 0;
      List<String> mine = const [];
      try {
        final stems = await SyncClient.fetchPlaylistStems(h);
        final local = await SyncClient.localIndex();
        mine = local.keys.where(stems.contains).toList();
        trackCovers = await _backfillTrackCovers(h, mine);
        lyricCount = await _backfillLyrics(h, mine);
      } catch (_) {}
      if (!mounted) return;
      _say('歌單同步完成：$ok/${remote.length}（音樂庫多了 $urlAdded 個歌單/URL，封面 $covers 張${trackCovers > 0 ? '，單曲封面 $trackCovers 張' : ''}${lyricCount > 0 ? '，歌詞 $lyricCount 首' : ''}）');
    } catch (e) {
      _say('歌單同步失敗：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 補單曲封面：本地還沒有圖檔的 stem 才打端點（404 會留空標記不再重打）。
  /// 4 路並行（伺服器端每首要抽圖，逐首等會太久），過程顯示進度。
  Future<int> _backfillTrackCovers(SyncHost h, List<String> stems) async {
    var added = 0;
    var processed = 0;
    for (var i = 0; i < stems.length; i += 4) {
      if (!mounted) break;
      final batch = stems.skip(i).take(4).toList();
      final results = await Future.wait(batch.map((stem) async {
        final local = SyncClient.localTrackCoverPath(stem);
        if (local != null && File(local).existsSync()) return false;
        return SyncClient.downloadTrackCover(h, stem);
      }));
      added += results.where((e) => e).length;
      processed += batch.length;
      if (processed < stems.length) {
        _say('補單曲封面中… $processed/${stems.length}');
      }
    }
    return added;
  }

  /// 清除非歌單歌曲：確認後只刪 App 音樂資料夾內的檔案（含歌詞與單曲封面）。
  /// 補歌詞檔：本地還沒有 .lrc 的 stem 才打端點，4 路並行。
  Future<int> _backfillLyrics(SyncHost h, List<String> stems) async {
    var added = 0;
    var processed = 0;
    for (var i = 0; i < stems.length; i += 4) {
      if (!mounted) break;
      final batch = stems.skip(i).take(4).toList();
      final results = await Future.wait(
          batch.map((stem) => SyncClient.downloadLyricsSidecar(h, stem)));
      added += results.where((e) => e).length;
      processed += batch.length;
      if (processed < stems.length) {
        _say('補歌詞中… $processed/${stems.length}');
      }
    }
    return added;
  }

  Future<void> _cleanupExtras() async {
    if (_busy || _extraFiles.isEmpty) return;
    final mb = (_extraBytes / 1048576).toStringAsFixed(1);
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('清除非歌單歌曲？'),
        content: Text(
            '將刪除手機 App 音樂資料夾中 ${_extraFiles.length} 首不在任何歌單的歌曲（約 $mb MB），連同它們的歌詞檔與單曲封面快取。\n\n只刪 App 資料夾內的檔案，不影響電腦端的音樂庫。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消')),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.error,
                foregroundColor: Colors.black),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    var done = 0, failed = 0;
    final cfg = ConfigService.instance.config;
    final musicRoot = (await SyncClient.ensureLocalLibrary()).path;
    for (final path in List.of(_extraFiles)) {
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
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (failed == 0) {
        _extraFiles = [];
        _extraBytes = 0;
      }
    });
    _say('已清除 $done 首非歌單歌曲${failed > 0 ? '，失敗 $failed 首（再按一次重新比對）' : ''}');
  }

  Future<void> _syncAll() async {
    final h = _host;
    if (h == null || _busy || _missing.isEmpty) return;
    setState(() {
      _busy = true;
      _cancel = false;
      _done = 0;
      _failed = 0;
      _total = _missing.length;
      _fileProgress = 0;
    });
    // 封面補齊清單 = 歌單上的歌（先試全量，拿不到就退回本次要下載的）
    var coverStems = _missing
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
    if (!mounted) return;
    for (final t in List.of(_missing)) {
      if (_cancel || !mounted) break;
      setState(() => _current = t.path.split('/').last);
      final ok = await SyncClient.download(h, t,
          onProgress: (d, total) {
        if (!mounted) return;
        // 每 5% 更新一次就好，一直 setState 會卡。
        final p = total > 0 ? d / total : 0.0;
        if ((p - _fileProgress).abs() > 0.05 || p >= 1) {
          setState(() => _fileProgress = p);
        }
      });
      if (!mounted) break;
      setState(() {
        if (ok) {
          _done++;
          _missing.remove(t);
        } else {
          _failed++;
          _done++;
        }
        _fileProgress = 0;
      });
    }
    if (!mounted) return;
    setState(() => _busy = false);
    var coverAdded = 0;
    var lyricAdded = 0;
    if (!_cancel) {
      try {
        coverAdded = await _backfillTrackCovers(h, coverStems);
        lyricAdded = await _backfillLyrics(h, coverStems);
      } catch (_) {}
    }
    if (!mounted) return;
    final msg = _cancel
        ? '已取消：成功 $_done 首、失敗 $_failed 首'
        : '同步完成：成功 $_done 首${_failed > 0 ? '、失敗 $_failed 首' : ''}${coverAdded > 0 ? '，封面補了 $coverAdded 張' : ''}${lyricAdded > 0 ? '，歌詞 $lyricAdded 首' : ''}';
    _say(msg);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final h = _host;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('從電腦同步',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        backgroundColor: AppColors.bg,
      ),
      body: Padding(
        padding: EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('掃電腦配對 QR 一鍵連線：同區網自動直連，不在區網走遠端隧道。電腦端先開「設定 → 手機同步」。',
                style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _busy ? null : _scanQr,
                  icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                  label: const Text('掃 QR 配對'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.accent,
                    foregroundColor: Colors.black,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _discover,
                  icon: _busy
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.radar_rounded, size: 16),
                  label: const Text('搜尋區網電腦'),
                ),
              ),
            ]),
            if (_hosts.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final host in _hosts)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: InkWell(
                    onTap: _busy ? null : () => _connect(host),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: h?.ip == host.ip && h?.port == host.port
                            ? AppColors.accentDim
                            : AppColors.surfaceLight,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(children: [
                        Icon(Icons.computer_rounded,
                            size: 16, color: AppColors.textMuted),
                        const SizedBox(width: 8),
                        Expanded(
                            child: Text('$host',
                                style: const TextStyle(fontSize: 13))),
                        if (h?.ip == host.ip && h?.port == host.port)
                          const Icon(Icons.check_circle,
                              size: 16, color: AppColors.accent),
                      ]),
                    ),
                  ),
                ),
            ],
            const SizedBox(height: 4),
            // 手動連線收進進階區：主流程是掃 QR 配對，手輸只當備援。
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text('手動連線（進階）',
                  style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
              children: [
                Row(children: [
                  Expanded(
                      flex: 3,
                      child: TextField(
                        controller: _ipCtrl,
                        keyboardType: TextInputType.text,
                        style: const TextStyle(fontSize: 13),
                        decoration: const InputDecoration(
                          hintText: 'IP 或遠端網址（https://…）',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      )),
                  const SizedBox(width: 8),
                  Expanded(
                      flex: 1,
                      child: TextField(
                        controller: _portCtrl,
                        keyboardType: TextInputType.number,
                        style: const TextStyle(fontSize: 13),
                        decoration: const InputDecoration(
                          hintText: 'port',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly
                        ],
                      )),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: _busy ? null : _connectManual,
                    child: const Text('連線'),
                  ),
                ]),
                const SizedBox(height: 8),
                TextField(
                  controller: _tokenCtrl,
                  obscureText: true,
                  style: const TextStyle(fontSize: 13),
                  decoration: const InputDecoration(
                    hintText: 'Token（掃 QR 配對後自動帶入；手輸時才填）',
                    isDense: true,
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.key_rounded, size: 16),
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
            const SizedBox(height: 12),
            if (_status.isNotEmpty)
              Text(_status,
                  style: TextStyle(
                      fontSize: 12, color: AppColors.textMuted)),
            const SizedBox(height: 8),
            if (h != null) ...[
              Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _diff,
                    icon: const Icon(Icons.compare_arrows_rounded, size: 16),
                    label: Text(_missing.isEmpty ? '比對差異' : '重新比對'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: (_busy || _missing.isEmpty) ? null : _syncAll,
                    icon: const Icon(Icons.download_rounded, size: 16),
                    label: Text(_missing.isEmpty
                        ? '一鍵同步'
                        : '一鍵同步（${_missing.length}）'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.accent,
                      foregroundColor: Colors.black,
                    ),
                  ),
                ),
              ]),
              const SizedBox(height: 8),
              // 歌單同步：m3u8 拉回來＋urlNames 補上，音樂庫卡片才長得出來。
              // （之前只同步音樂檔，手機音乐庫永遠是空的。）
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _syncPlaylists,
                  icon: const Icon(Icons.playlist_add_check_rounded, size: 16),
                  label: Text(_plsTotal > 0
                      ? '同步歌單（$_plsDone/$_plsTotal）'
                      : '同步歌單'),
                ),
              ),
              if (_extraFiles.isNotEmpty) ...[
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _cleanupExtras,
                    icon: const Icon(Icons.delete_sweep_rounded, size: 16),
                    label: Text('清除非歌單歌曲（${_extraFiles.length}）'),
                    style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.error),
                  ),
                ),
              ],
              if (_busy && _total > 0) ...[
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: _total > 0 ? _done / _total : 0,
                    minHeight: 5,
                    backgroundColor: AppColors.surfaceLight,
                    valueColor:
                        const AlwaysStoppedAnimation(AppColors.accent),
                  ),
                ),
                const SizedBox(height: 4),
                Text('$_done/$_total${_failed > 0 ? '（失敗 $_failed）' : ''} · $_current',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11, color: AppColors.textMuted)),
                const SizedBox(height: 4),
                TextButton.icon(
                  onPressed: () => setState(() => _cancel = true),
                  icon: const Icon(Icons.stop_rounded, size: 14),
                  label: const Text('取消',
                      style: TextStyle(fontSize: 12)),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

/// QR 掃描頁（同步電腦用）：對準電腦設定頁的 QR 即自動回傳網址。
class _ScanPage extends StatefulWidget {
  const _ScanPage();
  @override
  State<_ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<_ScanPage> {
  final _ctl = MobileScannerController(detectionSpeed: DetectionSpeed.noDuplicates);
  bool _done = false;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('掃電腦 QR', style: TextStyle(fontSize: 15)),
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
      ),
      body: MobileScanner(
        controller: _ctl,
        onDetect: (cap) {
          if (_done || cap.barcodes.isEmpty) return;
          final v = cap.barcodes.first.rawValue;
          if (v == null || v.isEmpty) return;
          _done = true;
          Navigator.of(context).pop(v);
        },
      ),
    );
  }
}
