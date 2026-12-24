import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:html/parser.dart' show parse;
import 'config_service.dart';
import 'artist_names.dart';
import 'fs_paths.dart';
import 'playlist_parser.dart';

class SpotifyTrackMeta {
  final String title;
  final String artist;
  final String? album;
  final String? releaseDate;
  final String? coverUrl;
  SpotifyTrackMeta({
    required this.title,
    required this.artist,
    this.album,
    this.releaseDate,
    this.coverUrl,
  });

  Map<String, dynamic> toJson() => {
    'title': title,
    'artist': artist,
    if (album != null) 'album': album,
    if (releaseDate != null) 'release_date': releaseDate,
    if (coverUrl != null) 'cover_url': coverUrl,
  };
}

class SpotifyScraper {
  /// Spotify embed 回的是英文 artist 名（Bestards / Claire Kuo…）。
  /// 舊版用 _cn2en 把它「轉成英文」寫進檔名——方向相反，
  /// 害全庫中英不一（同樣 _cn2en 裡有「理想混蛋→Bestards」）。
  /// 現在反向用 ArtistNames 轉回中文顯示；對照表移至 artist_names.dart。
  String _toChinese(String name) => ArtistNames.toDisplayList(name.trim());

  String _chineseDisplayName(String raw) {
    if (!raw.contains(' - ')) return _toChinese(raw);
    final idx = raw.lastIndexOf(' - ');
    final title = raw.substring(0, idx);
    final artist = raw.substring(idx + 3).trim();
    return '$title - ${_toChinese(artist)}';
  }

  final void Function(String) log;
  final String playlistsPath;
  final String libraryPath;
  Map<String, String>? _mp3Index;

  /// 每張歌單去重前的原始曲目數（key = 原始歌單名），供管線輸出檢查摘要使用。
  final Map<String, int> rawTrackCounts = {};

  /// 每張歌單因重複而移除的筆數（key = 原始歌單名）。
  final Map<String, int> dedupRemovedCounts = {};

  SpotifyScraper({required this.log, required this.playlistsPath, this.libraryPath = ''});

  Future<void> _buildIndex() async {
    if (_mp3Index != null || libraryPath.isEmpty) return;
    log('  掃描音樂庫建立檔案索引…');
    final mp3 = <String, String>{};

    Future<void> scanDir(Directory dir) async {
      if (!await dir.exists()) return;
      await for (final f in dir.list(recursive: true, followLinks: false)) {
        if (f is File) {
          final low = f.path.toLowerCase();
          if (!low.endsWith('.mp3')) continue;
          // Podcast audio is not part of the music library.
          if (low.contains('podcasts') || low.contains('podcast_rag')) continue;
          final stem = File(f.path).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase();
          if (!mp3.containsKey(stem)) mp3[stem] = f.path;
        }
      }
    }

    // 子目錄 mp3/flac 已被上面的 recursive 掃描覆蓋（舊版再掃一次只是
    // 靠首勝守衛變成 no-op），直接刪掉重複列舉。
    await scanDir(Directory(libraryPath));
    _mp3Index = mp3;
    log('  音檔索引完成: MP3 ${mp3.length}');
  }

  String? _findAudioFile(String trackName, {Map<String, String>? index}) {
    final ix = index ?? _mp3Index;
    if (ix == null) return null;
    final stem = trackName.toLowerCase().trim();
    if (ix.containsKey(stem)) return ix[stem];
    if (stem.contains(' - ')) {
      final parts = stem.split(' - ');
      if (parts.length >= 2) {
        final reversed = '${parts[1]} - ${parts[0]}';
        if (ix.containsKey(reversed)) return ix[reversed];
        final titlePart = parts[0].trim();
        if (titlePart.length >= 2) {
          final matchedKey = ix.keys.cast<String>().where((k) =>
              k.startsWith(titlePart) || k.contains(' $titlePart ')).firstOrNull;
          if (matchedKey != null) return ix[matchedKey];
        }
      }
    }
    return null;
  }

  Future<Map<String, List<String>>> scrapeAll(List<String> urls, {bool writeM3u8 = true}) async {
    final results = <String, List<String>>{};
    int processed = 0;
    for (final url in urls) {
      processed++;
      log('[$processed/${urls.length}] 處理: $url');
      // Embed 偶發 timeout / 瞬時回空（曾導致 Daily Mix 6 等解析失敗）：失敗再試一次。
      (String, List<String>)? result;
      Object? lastErr;
      for (int attempt = 0; attempt < 2; attempt++) {
        if (attempt > 0) {
          log('  ⏳ 解析失敗，3s 後重試…');
          await Future<void>.delayed(const Duration(seconds: 3));
        }
        lastErr = null;
        try {
          result = await _scrapeOne(url, writeM3u8: writeM3u8);
        } catch (e) {
          lastErr = e;
          log('  錯誤: $e');
        }
        if (result != null) break;
      }
      if (result != null) {
        results[result.$1] = result.$2;
      } else if (lastErr != null) {
        log('  ❌ 重試後仍失敗，保留舊歌單資料');
      } else {
        log('  ❌ 重試後仍失敗，保留舊歌單資料');
      }
    }
    return results;
  }

  Map<String, dynamic>? _getPath(Map<String, dynamic> obj, List<String> keys) {
    var current = obj;
    for (final k in keys) {
      if (current.containsKey(k) && current[k] is Map<String, dynamic>) {
        current = current[k] as Map<String, dynamic>;
      } else {
        return null;
      }
    }
    return current;
  }

  /// 歌單名消毒後的 fallback（全空白／空字串）。
  static const String fallbackPlaylistName = '未命名歌單';

  /// 歌單名進檔案系統前消毒（可共用於所有寫 m3u8 的地方）：
  /// - Windows 非法字元 `[<>:"/\\|?*]` → `_`
  ///   （尤其是 `:`：不換掉會被 NTFS 當成 NTFS Alternate Data Stream，
  ///   `a: b.m3u8` 會變成 0 bytes 的 `a` 主檔）
  /// - 控制字元移除、連續空白壓成一格、trim
  /// - 結果為空時回傳 [fallbackPlaylistName]
  /// 只用在拼實體檔名，map key／config.urlNames 仍沿用原始名（rename 比對不變）。
  static String safePlaylistName(String name) {
    final cleaned = name
        .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'[\u0000-\u001f\u007f]'), '')
        .trim();
    return cleaned.isEmpty ? fallbackPlaylistName : cleaned;
  }

  /// 一次處理多個歌單名：先各自消毒，若兩個不同原始名消毒後撞名
  /// （不分大小寫，Windows 檔名不分大小寫），第二個起加 `_2`、`_3`…
  /// 保證不靜默互相覆蓋。回傳原始名 → 含安全後綴的檔名（不含 `.m3u8`）。
  static Map<String, String> resolveSafePlaylistNames(
    Iterable<String> names, {
    void Function(String)? log,
  }) {
    final result = <String, String>{};
    final used = <String>{};
    for (final raw in names) {
      final base = safePlaylistName(raw);
      var candidate = base;
      var n = 2;
      while (!used.add(candidate.toLowerCase())) {
        candidate = '${base}_$n';
        n++;
      }
      if (candidate != base) {
        log?.call('  ⚠️ 歌單檔名衝突:「$raw」消毒後與其他歌單同名，改用 $candidate.m3u8');
      }
      result[raw] = candidate;
    }
    return result;
  }

  /// 清除已改名／已移除的遠端歌單 m3u8 檔。
  ///
  /// 只處理 [prevRemoteNames]（抓取前 config.urlNames 的遠端名單）與
  /// [extraStaleNames]（例如 SnapshotManager 清掉的 stale entry）中、
  /// 不在 [currentNames] 的名字；不在名單內的本機歌單一律不動。
  /// - 內部歌單（`_Unsorted.m3u8`、`_Favorites.m3u8` 等）不刪。
  /// - [fetchComplete] 為 false 時不刪任何檔案（抓取不完整避免誤刪）。
  /// - 消毒後若與目前任一歌單同名（撞名），保留不刪，避免刪掉現行歌單的檔。
  /// 回傳實際刪除的檔名（不含目錄）。
  static Future<List<String>> cleanupStaleRemotePlaylists({
    required String playlistsPath,
    required Set<String> prevRemoteNames,
    required Set<String> currentNames,
    Set<String> extraStaleNames = const <String>{},
    bool fetchComplete = true,
    void Function(String)? log,
  }) async {
    final deleted = <String>[];
    if (!fetchComplete) {
      log?.call('  ⏭️ 遠端抓取不完整，跳過舊歌單檔清理');
      return deleted;
    }
    final currentSafeLower = currentNames
        .map((n) => safePlaylistName(n).toLowerCase())
        .toSet();
    final candidates = <String>{...prevRemoteNames, ...extraStaleNames}
        .where((n) => n.trim().isNotEmpty && !currentNames.contains(n))
        .toList();
    for (final name in candidates) {
      final safe = safePlaylistName(name);
      final fileName = '$safe.m3u8';
      if (PlaylistParser.isInternalPlaylist(fileName) ||
          PlaylistParser.isInternalPlaylist('${name.trim()}.m3u8')) {
        log?.call('  ⏭️ 保留內部歌單檔: $fileName');
        continue;
      }
      if (currentSafeLower.contains(safe.toLowerCase())) {
        log?.call('  ⚠️ 舊歌單「$name」消毒後與目前歌單同名（$fileName），保留不刪');
        continue;
      }
      final file = File(joinPath(playlistsPath, fileName));
      if (await file.exists()) {
        try {
          await file.delete();
          deleted.add(fileName);
          log?.call('  🧹 已清除舊歌單檔: $fileName');
        } catch (e) {
          log?.call('  ⚠️ 清除舊歌單檔失敗: $fileName（$e）');
        }
      }
    }
    return deleted;
  }

  Future<(String, List<String>)?> _scrapeOne(String url, {bool writeM3u8 = true}) async {
    final spId = url.split('playlist/').last.split('?').first;
    final embedUrl = 'https://open.spotify.com/embed/playlist/$spId';

    log('  連線到 Spotify Embed…');
    final resp = await http.get(Uri.parse(embedUrl), headers: {
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
      'Accept-Language': 'zh-TW,zh;q=0.9,en;q=0.5',
    }).timeout(const Duration(seconds: 20));

    if (resp.statusCode != 200) {
      log('  HTTP ${resp.statusCode}');
      return null;
    }

    final doc = parse(resp.body);
    String? plName;
    final tracks = <String>[];
    // 擷取當下就去重（保留 Spotify 原始順序）：任何 writeM3u8:true 路徑都不會
    // 寫出重複曲目，也讓管線輸出檢查能回報原始首數與移除的重複數。
    final seenTracks = <String>{};
    int dupCount = 0;
    void addTrack(String cnName) {
      if (!seenTracks.add(cnName)) {
        dupCount++;
        return;
      }
      tracks.add(cnName);
    }

    // Try __NEXT_DATA__ first (newer Spotify embed format)
    final nextData = doc.querySelector('script#__NEXT_DATA__');
    if (nextData != null) {
      try {
        final data = jsonDecode(nextData.text) as Map<String, dynamic>;
        final entity = _getPath(data, ['props', 'pageProps', 'state', 'data', 'entity']);
        if (entity != null) {
          plName = (entity['name'] as String?)?.replaceAll(RegExp(r'[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202f\u2060-\u206f\ufeff]'), '').trim();
          final trackList = (entity['trackList'] ?? entity['tracks']) as List<dynamic>?;
          if (trackList != null) {
            _ensureCacheDir();
            for (final item in trackList) {
              final track = (item is Map<String, dynamic>) ? (item['track'] as Map<String, dynamic>? ?? item) : null;
              if (track == null) continue;
              final name = track['name'] as String? ?? track['title'] as String?;
              if (name == null || name.isEmpty) continue;
              final artists = (track['artists'] as List<dynamic>?)
                      ?.map((a) => (a as Map<String, dynamic>)['name'] as String?)
                      .where((a) => a != null)
                      .join(', ') ??
                  (track['subtitle'] as String?);
              final displayName = (artists != null && artists.isNotEmpty) ? '$name - $artists' : name;
              final cnName = _chineseDisplayName(displayName);
              addTrack(cnName);
              await _saveTrackCache(cnName, name, _toChinese(artists?.trim() ?? ''), track);
            }
          }
        }
      } catch (_) {
      }
    }

    // Fallback: try old script[type="application/json"] format
    if (plName == null || tracks.isEmpty) {
      final scripts = doc.querySelectorAll('script[type="application/json"]');
      for (final script in scripts) {
        try {
          final json = jsonDecode(script.text) as Map<String, dynamic>;
          final state = json['state'] as Map<String, dynamic>?;
          if (state == null) continue;
          final playlist = state['playlist'] as Map<String, dynamic>?;
          if (playlist == null) continue;
          plName = (playlist['name'] as String?)?.replaceAll(RegExp(r'[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202f\u2060-\u206f\ufeff]'), '').trim();
          final items = playlist['items'] as List<dynamic>?;
          if (items == null) continue;

          _ensureCacheDir();
          for (final item in items) {
            final track = item['track'] as Map<String, dynamic>?;
            if (track == null) continue;
            final artists = (track['artists'] as List<dynamic>?)
                    ?.map((a) => (a as Map<String, dynamic>)['name'] as String?)
                    .where((a) => a != null)
                    .join(', ') ?? '';
            final title = track['name'] as String? ?? '';
            final displayName = artists.isNotEmpty ? '$title - $artists' : title;
            if (displayName.trim().isEmpty) continue;
            final cnName = _chineseDisplayName(displayName);
            addTrack(cnName);
            await _saveTrackCache(cnName, title, _toChinese(artists.trim()), track);
          }
          break;
        } catch (_) {}
      }
    }

    if (plName == null || tracks.isEmpty) {
      log('  無法解析歌單');
      if (plName != null) {
        final emptyFile =
            File(joinPath(playlistsPath, '${safePlaylistName(plName)}.m3u8'));
        if (await emptyFile.exists()) {
          await emptyFile.delete();
        }
      }
      return null;
    }

    final rawCount = tracks.length + dupCount;
    rawTrackCounts[plName] = rawCount;
    dedupRemovedCounts[plName] = dupCount;
    log('  歌單: $plName, ${tracks.length} 首'
        '${dupCount > 0 ? '（已去除 $dupCount 首重複，原始 $rawCount 首）' : ''}');

    if (writeM3u8) {
      // Build audio index to resolve track names to file paths
      await _buildIndex();

      final safeName = safePlaylistName(plName);
      final m3uPath = joinPath(playlistsPath, '$safeName.m3u8');
      await Directory(playlistsPath).create(recursive: true);

      // Clean up old M3U8 file if playlist was renamed
      final oldName = ConfigService.instance.config.urlNames[url];
      if (oldName != null && oldName != plName) {
        final oldSafe = safePlaylistName(oldName);
        if (oldSafe != safeName &&
            !PlaylistParser.isInternalPlaylist('$oldSafe.m3u8')) {
          final oldFile = File(joinPath(playlistsPath, '$oldSafe.m3u8'));
          if (await oldFile.exists()) {
            await oldFile.delete();
            log('  已清理舊歌單檔: $oldSafe.m3u8');
          }
        }
      }

      final buffer = StringBuffer('#EXTM3U\n');
      int resolved = 0;
      for (final t in tracks) {
        final matched = _findAudioFile(t);
        if (matched != null) {
          // Use local filename (no ext) as EXTINF title — avoids commas & encoding issues
          final localName = File(matched).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');
          buffer.writeln('#EXTINF:-1,$localName');
          // Write raw relative path from Playlists dir — Echo Nightly does NOT
          // decode %XX escapes, so percent-encoding breaks playback.
          final absPath = File(matched).absolute.path;
          final absPl = File(m3uPath).parent.absolute.path;
          String relPath;
          try {
            relPath = _relativePath(absPath, absPl);
          } catch (_) {
            relPath = matched;
          }
          buffer.writeln(relPath);
          resolved++;
        } else {
          // Write unmatched track too — snapshot needs full track list for download step.
          buffer.writeln('#EXTINF:-1,$t');
          buffer.writeln('#NEEDS_DOWNLOAD:$t');
        }
      }
      await File(m3uPath).writeAsString(buffer.toString(), flush: true);
      log('  已儲存: $safeName.m3u8 (已解析路徑: $resolved/${tracks.length})');
    }

    // Update config with the real playlist name
    ConfigService.instance.config.urlNames[url] = plName;
    // 必須 await：併發 scrape 下不 await 會丟失 urlNames 更新。
    await ConfigService.instance.save();
    return (plName, tracks);
  }

  String _relativePath(String absPath, String relativeTo) {
    final absParts = absPath.replaceAll('\\', '/').split('/');
    final relParts = relativeTo.replaceAll('\\', '/').split('/');
    int common = 0;
    while (common < absParts.length && common < relParts.length &&
        absParts[common].toLowerCase() == relParts[common].toLowerCase()) {
      common++;
    }
    final up = List.filled(relParts.length - common, '..');
    final down = absParts.sublist(common);
    return [...up, ...down].join('/');
  }

  void _ensureCacheDir() {
    final base = ConfigService.instance.config.basePath;
    if (base.isEmpty) return;
    final dir = Directory('$base\\data\\spotify_cache');
    if (!dir.existsSync()) dir.createSync(recursive: true);
  }

  String _cacheDir() =>
      '${ConfigService.instance.config.basePath}\\data\\spotify_cache';

  Future<void> _saveTrackCache(String displayName, String title, String artists, Map<String, dynamic> track) async {
    try {
      final album = track['album'] as Map<String, dynamic>?;
      String? albumName;
      String? releaseDate;
      String? coverUrl;

      if (album != null) {
        albumName = album['name'] as String?;
        releaseDate = (album['release_date'] ?? album['date']) as String?;
        final images = album['images'] as List<dynamic>?;
        if (images != null && images.isNotEmpty) {
          final img = images[0] as Map<String, dynamic>?;
          coverUrl = img?['url'] as String?;
        }
      }

      final meta = SpotifyTrackMeta(
        title: title,
        artist: artists,
        album: albumName,
        releaseDate: releaseDate,
        coverUrl: coverUrl,
      );

      final cleanName = _sanitize(displayName);
      final file = File('${_cacheDir()}\\$cleanName.json');
      // Phase 5：同目錄 tmp 原子改名（讀取端不會讀到半截檔）；佈局不變。
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(meta.toJson()), flush: true);
      await tmp.rename(file.path);
    } catch (_) {}
  }

  String _sanitize(String name) {
    return name.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}
