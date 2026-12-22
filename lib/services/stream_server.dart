import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'config_service.dart';
import 'fs_paths.dart';
import 'json_cache_store.dart';
import 'youtube_service.dart';

/// Local streaming server: resolves a song query via YoutubeService (native Dart)
/// and serves the audio bytes over http://127.0.0.1:PORT/stream.
class StreamServer {
  static StreamServer? _instance;
  static StreamServer get instance => _instance ??= StreamServer._();
  StreamServer._();

  static File _lockFile() {
    return File(joinPath(_cacheDir, 'stream_index.lock'));
  }

  HttpServer? _server;
  int _port = 0;
  bool _started = false;

  String publicBase = 'http://127.0.0.1:0';

  int get port => _port;

  // 播放/預取統一走 yt-dlp（簽章/UA/cookies 內部搞定）；不再持有 URL 快取
  //（googlevideo 直鏈給外部程式會 403，快取也沒意義）。
  Process? _activeProc;
  final Map<String, String> _cacheIndex = {};

  // Phase 5：索引持久化委派 JsonCacheStore（鎖檔名沿用舊名 stream_index.lock）。
  late final JsonCacheStore _indexStore = JsonCacheStore(
    file: File(_indexPath),
    lockFile: _lockFile(),
  );

  bool get isRunning => _started;
  String get baseUrl => 'http://127.0.0.1:$_port';

  static String get _cacheDir => ConfigService.instance.config.streamCachePath;
  static String get _indexPath => joinPath(_cacheDir, 'stream_index.json');

  Future<void> start() async {
    if (_started) return;
    await _loadIndex();
    try {
      final dir = Directory(_cacheDir);
      if (dir.existsSync()) {
        for (final f in dir.listSync().whereType<File>()) {
          if (f.uri.pathSegments.last.startsWith('stream_')) f.deleteSync();
        }
      }
    } catch (_) {}
    _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    _port = _server!.port;
    _server!.listen(_handle);
    _started = true;
  }

  Future<void> stop() async {
    _started = false;
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _loadIndex() async {
    try {
      final data = await _indexStore.load(reload: true);
      for (final e in data.entries) {
        final p = e.value as String;
        if (File(p).existsSync()) _cacheIndex[e.key] = p;
      }
    } catch (_) {}
  }

  Future<void> _saveIndex() async {
    try {
      await _indexStore.save(_cacheIndex);
    } catch (_) {}
  }

  String? cachedPathFor(String query) => _cacheIndex[query];

  void stopActive() {
    _activeProc?.kill();
    _activeProc = null;
  }

  /// Search cache\stream\ for a file matching the query name.
  /// stem 全等比對：前綴 contains 會讓 EP10 命中 EP100.mp3 播錯集。
  String? findCached(String query) {
    final dir = Directory(_cacheDir);
    if (!dir.existsSync()) return null;
    final stem = _stemOf(query);
    if (stem.isEmpty) return null;
    for (final f in dir.listSync().whereType<File>()) {
      if (f.path.endsWith('.mp3') && f.lengthSync() > 65536) {
        final name = f.path.split(Platform.pathSeparator).last.toLowerCase();
        final nameStem = name.replaceAll(RegExp(r'\.\w+$'), '');
        if (nameStem == stem) return f.path;
      }
    }
    return null;
  }

  static String _stemOf(String query) => query
      .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .toLowerCase();

  /// 串流音質（設定頁 streamQuality）→ yt-dlp format selector（Spotube 式選項）。
  String get _qualityFormat {
    switch (ConfigService.instance.config.streamQuality) {
      case 'low': // 省流量：優先 ≤96kbps
        return 'ba[abr<=96]/b[abr<=96]/ba/b';
      case 'high': // 高音質：優先 webm/opus ≥160k
        return 'ba[ext=webm]/ba[abr>=160]/ba/b';
      default: // standard：現行行為
        return 'ba/b';
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.pathSegments;
    if (path.isNotEmpty && path[0] == 'stream' && path.length >= 2) {
      // 診斷：印出客戶端（mpv vs 探針）實際送出的請求。
      final hdrs = request.headers.toString().replaceAll('\r\n', ' ~ ');
      print('[stream] ${request.method} ${request.uri} :: ${hdrs.substring(0, hdrs.length.clamp(0, 360))}');
      // pathSegments 已解碼過一次；mpv 可能重編碼，二次 decodeComponent 會
      // 對殘留的裸 % 拋 ArgumentError — 必須包住（歷史炸點：未捕獲 →
      // 連線斷 → mpv "Failed to open" → 單集播不出來）。
      String query = path.sublist(1).join('/');
      try {
        final dec = Uri.decodeComponent(query);
        if (dec.isNotEmpty) query = dec;
      } catch (_) {}
      try {
        final cached = _cacheIndex[query];
        if (cached != null && File(cached).existsSync()) {
          await _serveFile(request, File(cached));
          return;
        }
        await serveRelay(request, query);
      } catch (e) {
        print('[stream] handler error: $e');
        try {
          request.response.statusCode = HttpStatus.internalServerError;
          await request.response.close();
        } catch (_) {}
      }
      return;
    }
    if (path.isNotEmpty && path[0] == 'tee' && path.length >= 2) {
      // 手機邊播邊快取：/tee/<videoId>?q=<query>&ext=<ext>
      try {
        await _handleTee(
            request,
            path[1],
            request.uri.queryParameters['q'] ?? '',
            request.uri.queryParameters['ext'] ?? 'm4a');
      } catch (e) {
        try {
          request.response.statusCode = HttpStatus.internalServerError;
          await request.response.close();
        } catch (_) {}
      }
      return;
    }
    request.response.statusCode = HttpStatus.notFound;
    await request.response.close();
  }

  Future<String?> _freshAudioUrl(String videoId) async {
    final d = await YoutubeService.instance
        .getAudioDirect(videoId, quality: ConfigService.instance.config.streamQuality);
    return d?.url;
  }

  /// 手機邊播邊快取（Spotube 同款）：解析直鏈 → 串流給播放器同時寫入串流快取，
  /// 完整下載（大小核對）才原子入索引；之後同曲直接回快取檔。
  /// mpv seek 會帶 Range 重開 → 穿透直連（快取只收完整起播，不收片段）。
  Future<void> _handleTee(
      HttpRequest request, String id, String query, String ext) async {
    if (query.isEmpty || id.isEmpty) {
      request.response.statusCode = HttpStatus.badRequest;
      await request.response.close();
      return;
    }
    final hasRange =
        request.headers.value(HttpHeaders.rangeHeader) != null;
    final cached = _cacheIndex[query];
    if (cached != null && File(cached).existsSync()) {
      await _serveFile(request, File(cached));
      return;
    }
    final cacheEnabled = ConfigService.instance.config.streamCacheEnabled;
    if (hasRange || !cacheEnabled) {
      // 穿透：重新解析直鏈（舊直鏈易 403，等效 Spotube 的 403 刷新一次）。
      final url = await _freshAudioUrl(id);
      if (url == null) {
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
        return;
      }
      final client = HttpClient();
      try {
        final up = await client.openUrl('GET', Uri.parse(url));
        final range = request.headers.value(HttpHeaders.rangeHeader);
        if (range != null) up.headers.set(HttpHeaders.rangeHeader, range);
        final ur = await up.close();
        request.response.statusCode = ur.statusCode;
        final cr = ur.headers.value(HttpHeaders.contentRangeHeader);
        if (cr != null) {
          request.response.headers.set(HttpHeaders.contentRangeHeader, cr);
        }
        final cl = ur.headers.value(HttpHeaders.contentLengthHeader);
        if (cl != null) {
          request.response.headers.contentLength = int.tryParse(cl) ?? 0;
        }
        await request.response.addStream(ur);
        await request.response.close();
      } finally {
        client.close();
      }
      return;
    }
    // 正常起播（無 Range）：上游 200 全檔 → 邊串流邊寫快取。
    final url = await _freshAudioUrl(id);
    if (url == null) {
      request.response.statusCode = HttpStatus.badGateway;
      await request.response.close();
      return;
    }
    final dir = Directory(_cacheDir);
    await dir.create(recursive: true);
    final stem = _stemOf(query);
    final cacheFile = File(joinPath(_cacheDir, '$stem.$ext'));
    final client = HttpClient();
    IOSink? cacheSink;
    try {
      final up = await client.openUrl('GET', Uri.parse(url));
      final ur = await up.close();
      if (ur.statusCode != 200) {
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
        return;
      }
      final total = ur.contentLength ?? -1;
      cacheSink = cacheFile.openWrite();
      var received = 0;
      await for (final chunk in ur) {
        received += chunk.length;
        cacheSink.add(chunk);
        try {
          request.response.add(chunk);
        } catch (_) {}
      }
      await cacheSink.flush();
      await cacheSink.close();
      cacheSink = null;
      try {
        await request.response.close();
      } catch (_) {}
      // 大小核對通過才入索引（Spotube SIZE MISMATCH 檢查同款）。
      if ((total <= 0 || received == total) && received > 65536) {
        _cacheIndex[query] = cacheFile.path;
        await _saveIndex();
        await _enforceCacheLimit();
      } else {
        try {
          if (await cacheFile.exists()) await cacheFile.delete();
        } catch (_) {}
      }
    } catch (_) {
      try {
        await cacheSink?.close();
      } catch (_) {}
      try {
        if (await cacheFile.exists()) await cacheFile.delete();
      } catch (_) {}
      try {
        await request.response.close();
      } catch (_) {}
    } finally {
      client.close();
    }
  }

  /// Resolve → download via yt-dlp one-shot → return local mp3 path.
  Future<String> resolveToFile(String query, {String? isrc}) async {
    final cacheDir = Directory(_cacheDir);
    await cacheDir.create(recursive: true);

    final safeName = query.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').replaceAll(RegExp(r'\s+'), ' ').trim();
    // 全等比對（見 findCached）：前綴 contains 會播錯集。
    final wantStem = safeName.toLowerCase();
    if (wantStem.isNotEmpty) {
      for (final f in cacheDir.listSync().whereType<File>()) {
        final name = f.path.split(Platform.pathSeparator).last.toLowerCase();
        if (name.replaceAll(RegExp(r'\.\w+$'), '') == wantStem &&
            f.path.endsWith('.mp3') && f.lengthSync() > 65536) {
          return f.path;
        }
      }
    }

    // 不跨請求 kill：每請求獨立 tmp，併發同 query 各下各的。
    // （stopActive 照樣能停掉「最新」那個。）

    try {
      // yt-dlp one-shot: search + sign + transcode to mp3, all internal.
      // (old path: _resolve -> ffmpeg -i URL: 403 no headers + & split by cmd)

      // 2. Download to mp3 via yt-dlp (one process: search+sign+transcode).
      // 先寫 .part、成功才改名：失敗殘檔不可被下次當命中。
      // tmp 每請求唯一（micros），併發同 query 不互蓋。
      final outBase = '${cacheDir.path}\\dl_${safeName.hashCode.toRadixString(16)}_${DateTime.now().microsecondsSinceEpoch}';
      final partPath = '$outBase.mp3';
      final cookies = YoutubeService.cookiesPathForDiag;
      final ytdlpArgs = <String>[
        '-x', '--audio-format', 'mp3',
        '-f', _qualityFormat,
        '--no-playlist', '--no-overwrites',
        '--no-check-certificates',
        '--retries', '3', '--fragment-retries', '10', '--socket-timeout', '60',
        // android：實測3.0s下載完成（mweb 10.4s）；android_vr 會403。
        '--extractor-args', 'youtube:player_client=android',
        if (cookies != null) ...['--cookies', cookies],
        '-o', '$outBase.%(ext)s',
        'ytsearch1:$query',
      ];
      final proc = await Process.start('yt-dlp', ytdlpArgs, runInShell: false);
      _activeProc = proc;
      proc.stderr.transform(const SystemEncoding().decoder).listen((_) {}); // drain

      final code = await proc.exitCode.timeout(
        const Duration(seconds: 90),
        onTimeout: () { proc.kill(); return -1; },
      );
      _activeProc = null;

      if (code == 0 && File(partPath).existsSync()) {
        final finalPath = '${cacheDir.path}\\$safeName.mp3';
        // Windows rename 不覆蓋：legacy 截斷殘檔先刪，否則拋錯整筆失敗。
        try { if (await File(finalPath).exists()) await File(finalPath).delete(); } catch (_) {}
        if (partPath != finalPath) await File(partPath).rename(finalPath);
        _cacheIndex[query] = finalPath;
        _saveIndex();
        return finalPath;
      }
      try { if (await File(partPath).exists()) await File(partPath).delete(); } catch (_) {}
      print('[StreamServer] yt-dlp failed (exit $code) for: $query');
      return '';
    } catch (e) {
      _activeProc?.kill();
      _activeProc = null;
      print('[StreamServer] resolveToFile error: $e');
      return '';
    }
  }

  /// True streaming: yt-dlp 管線輸出（搜尋+簽章+位元組一氣呵成）→ HTTP response。
  /// public：區網轉播（SyncServer 的 /relay-stream）複用同一套管線，
  /// 手機播不動時經電腦轉碼（電腦有 cookies，保證能播）。
  Future<void> serveRelay(HttpRequest request, String query) async {
    // 三層雷的終極解：yt-dlp 直接 `ytsearch1:query -o -`：
    // ① ffmpeg 直餵 googlevideo 403（缺 header/簽章配套）
    // ② googlevideo 直鏈交給外部 extractor（UA 不符）也失敗
    // ③ runInShell 經 cmd 把 URL 的 & 當分隔符
    // yt-dlp 內部全搞定，倒原始音訊位元組給 mpv 自行解碼。
    final cookies = YoutubeService.cookiesPathForDiag;
    final ytArgs = <String>[
      '--no-warnings',
      // 優先 webm/opus：EBML 標頭在檔頭、天生可管線播放；
      // m4a(mp4) 的 moov 在尾端，pipe 場景 mpv 拿不到 moov 無法開啟（Failed to open）。
      // 優先 webm/opus（可管線播放 + 高音質）；fallback ba/b。
      '-f', _qualityFormat,
      '-o', '-',
      '--retries', '3',
      // android client：實測完整下載9.7MB僅3.0s（冷啟動遠低於mpv~10s底線)；
      // mweb 要10.4s會讓mpv等不及；android_vr(另一個)拿資料會403。
      '--extractor-args', 'youtube:player_client=android',
      if (cookies != null) ...['--cookies', cookies],
      'ytsearch1:$query',
    ];
    final ff = await Process.start('yt-dlp', ytArgs, runInShell: false);
    _activeProc = ff;
    // stderr 必須排空 + 留樣本：沒人讀會塞滿 pipe 卡死 ffmpeg，失敗也無從得知。
    final ffErr = <String>[];
    ff.stderr.transform(const SystemEncoding().decoder).transform(const LineSplitter()).listen((l) {
      // 留最後6行：錯誤訊息在橫幅之後。
      if (ffErr.length >= 6) ffErr.removeAt(0);
      ffErr.add(l);
    });

    final cacheEnabled = ConfigService.instance.config.streamCacheEnabled;
    IOSink? cacheSink;
    File? cacheFile;
    if (cacheEnabled) {
      try {
        final dir = Directory(_cacheDir);
        await dir.create(recursive: true);
        final safeName = query.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').replaceAll(RegExp(r'\s+'), ' ').trim();
        cacheFile = File('$_cacheDir\\$safeName.mp3');
        cacheSink = cacheFile.openWrite();
      } catch (_) {}
    }

    // ── 手管 socket：Dart 的 header 必須等第一個 body 位元組才 flush
    //（flush() 實測無效：headers 延遲 = yt-dlp 冷啟動 ~10s > mpv stream-open
    // 耐心 → mpv 必死 "Failed to open"；python/ffprobe 能忍所以一直沒事）。
    // detachSocket → 立刻手寫 200 OK → yt-dlp 位元組 Connection: close 裸流。
    final socket = await request.response.detachSocket(writeHeaders: false);
    const headerStr = 'HTTP/1.1 200 OK\r\n'
        'Content-Type: application/octet-stream\r\n'
        'Cache-Control: no-store\r\n'
        'Connection: close\r\n'
        '\r\n';
    socket.add(headerStr.codeUnits);
    await socket.flush();
    print('[stream] raw headers sent instantly, query=$query port=$_port');
    final sw = Stopwatch()..start();
    bool firstLogged = false;

    final bodyDone = Completer<void>();
    bool stdoutDone = false;
    socket.done.then((_) {
      print('[stream] socket done at ${sw.elapsedMilliseconds}ms firstByte=$firstLogged');
      if (!bodyDone.isCompleted) bodyDone.complete();
      // 客戶端真的提前斷才 kill：正常播完(stdoutDone)不可殺，exit 0 才能入快取。
      if (!stdoutDone) {
        try { ff.kill(); } catch (_) {}
      }
    }).catchError((_) {
      if (!bodyDone.isCompleted) bodyDone.complete();
    });

    ff.stdout.listen(
      (data) {
        if (!firstLogged) {
          firstLogged = true;
          print('[stream] first byte after ${sw.elapsedMilliseconds}ms');
        }
        try { socket.add(data); } catch (_) {}
        cacheSink?.add(data);
      },
      onDone: () async {
        stdoutDone = true;
        try { await socket.flush(); } catch (_) {}
        try { await socket.close(); } catch (_) {}
        if (!bodyDone.isCompleted) bodyDone.complete();
      },
      onError: (e) {
        print('[stream] ytdlp stdout error: $e');
        if (!bodyDone.isCompleted) bodyDone.complete();
      },
      cancelOnError: true,
    );

    // 等 yt-dlp 結束（或 socket 斷被 kill）。
    final ffCode = await ff.exitCode.timeout(const Duration(seconds: 300),
        onTimeout: () { ff.kill(); return -1; });
    await bodyDone.future.timeout(const Duration(seconds: 5), onTimeout: () {});
    _activeProc = null;
    await cacheSink?.close();
    final errTail = ffErr.isEmpty
        ? ''
        : (ffErr.last.length > 240 ? ffErr.last.substring(ffErr.last.length - 240) : ffErr.last);
    print('[stream] yt-dlp exit=$ffCode lastErr=$errTail');

    // 只有 exit 0 且 >65KB 才入庫；失敗殘檔刪（截斷檔不可命中）。
    if (cacheEnabled && cacheFile != null && ffCode == 0 &&
        cacheFile.existsSync() && cacheFile.lengthSync() > 65536) {
      _cacheIndex[query] = cacheFile.path;
      _saveIndex();
      _enforceCacheLimit();
    } else if (cacheFile != null) {
      try { if (await cacheFile.exists()) await cacheFile.delete(); } catch (_) {}
    }
  }

  Future<void> _serveFile(HttpRequest request, File file) async {
    request.response.headers.contentType = ContentType('audio', 'mpeg');
    await request.response.addStream(file.openRead());
    await request.response.close();
  }

  /// 清空串流快取（設定頁按鈕用）：刪檔＋清索引。
  Future<void> clearCache() async {
    _cacheIndex.clear();
    await _saveIndex();
    try {
      final dir = Directory(_cacheDir);
      if (dir.existsSync()) {
        for (final f in dir.listSync().whereType<File>()) {
          try {
            f.deleteSync();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// 目前快取佔用（bytes）。
  int cacheBytes() {
    try {
      var total = 0;
      for (final e in _cacheIndex.values) {
        final f = File(e);
        if (f.existsSync()) total += f.lengthSync();
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  Future<void> _enforceCacheLimit() async {
    final maxBytes = ConfigService.instance.config.streamCacheMaxMb * 1024 * 1024;
    final files = <File>[];
    var total = 0;
    for (final e in _cacheIndex.entries) {
      final f = File(e.value);
      if (!f.existsSync()) continue;
      total += await f.length();
      files.add(f);
    }
    if (total <= maxBytes) return;
    files.sort((a, b) => a.lastModifiedSync().compareTo(b.lastModifiedSync()));
    for (final f in files) {
      if (total <= maxBytes) break;
      final len = await f.length();
      try { await f.delete(); } catch (_) {}
      total -= len;
      _cacheIndex.removeWhere((k, v) => v == f.path);
    }
    _saveIndex();
  }
}
