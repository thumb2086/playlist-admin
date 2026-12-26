import 'dart:async';
import 'dart:io';

import 'config_service.dart';
import 'fs_paths.dart';
import 'playback_sources.dart';
import 'scrobble_service.dart';

class FavoritesService {
  static const playlistName = '_Favorites';

  /// R18：♥ 同步 Last.fm 的接線點。null＝預設走 ScrobbleService 單例
  /// （GUI／CLI 正式路徑）；測試注入 fake 記錄呼叫或接管服務。
  /// 介面：(title, artist, loved) → 是否成功（非同步）。
  static Future<bool> Function(String title, String artist, bool loved)?
      loveSyncHook;

  // toggle 是 load→改→write：連點兩下會交錯丟失一次更新，串行化。
  static Future<void> _mutex = Future.value();
  static Future<T> _locked<T>(Future<T> Function() fn) {
    final next = _mutex.then((_) => fn());
    _mutex = next.then((_) {}, onError: (_) {});
    return next;
  }

  static String get _filePath => joinPath(
      ConfigService.instance.config.playlistsPath, '$playlistName.m3u8');

  static Future<Set<String>> load() async {
    final path = _filePath;
    final file = File(path);
    if (!await file.exists()) return {};
    final favs = <String>{};
    try {
      final lines = await file.readAsLines();
      for (final line in lines) {
        final raw = line.trim();
        if (raw.isEmpty || raw.startsWith('#')) continue;
        String decoded;
        try {
          decoded = Uri.decodeComponent(raw);
        } catch (_) {
          decoded = raw;
        }
        // 防目錄穿越（條目來自使用者可編輯的 m3u8）：條目相對 playlists
        // 目錄解析（../music/... 合法），但解析結果必須落在 basePath 之內。
        final cfg = ConfigService.instance.config;
        final resolved =
            safeJoinWithin(cfg.basePath, decoded, anchor: cfg.playlistsPath);
        if (resolved == null) continue;
        favs.add(_norm(resolved));
      }
    } catch (_) {}
    return favs;
  }

  static Future<bool> isFavorite(String songPath) async {
    final favs = await load();
    return favs.contains(_norm(File(songPath).absolute.path));
  }

  static Future<bool> toggle(String songPath) {
    return _locked(() async {
      final favs = await load();
      final target = _norm(File(songPath).absolute.path);
      if (favs.contains(target)) {
        favs.remove(target);
      } else {
        favs.add(target);
      }
      await _write(favs);
      final nowFav = favs.contains(target);
      // R18：本機 ♥ 已落地才 best-effort 同步 Last.fm（失敗不回滾）。
      _syncLoveBestEffort(songPath, nowFav);
      return nowFav;
    });
  }

  /// ♥ 同步 Last.fm（fire-and-forget）：本機狀態先落地，這裡只做
  /// best-effort 上報，任何失敗都不影響本機 ♥。title/artist 用 R13
  /// 校正後的 [PlaybackSources.titleFromPath]/[artistFromPath]
  /// （「曲名 - 歌手」；兩種入口形態——絕對路徑與「曲名 - 歌手」字串
  /// ——切分結果一致）。切不出 title 或 artist（串流 artist 空等）
  /// 就零請求，服務層閘門（scrobbleLove／憑證）亦會再擋一層。
  static void _syncLoveBestEffort(String songPath, bool loved) {
    final title = PlaybackSources.titleFromPath(songPath);
    final artist = PlaybackSources.artistFromPath(songPath);
    if (title.trim().isEmpty || artist.trim().isEmpty) return;
    final hook = loveSyncHook ?? _loveSyncDefault;
    // unawaited＋onError：例外吃掉（防進 zone），不回滾、不重試。
    unawaited(hook(title.trim(), artist.trim(), loved)
        .then((_) {}, onError: (Object _) {}));
  }

  static Future<bool> _loveSyncDefault(
      String title, String artist, bool loved) {
    final svc = ScrobbleService.instance;
    return loved
        ? svc.loveTrack(title, artist)
        : svc.unloveTrack(title, artist);
  }

  static String normalize(String p) => _norm(p);

  static String _norm(String p) {
    final segs = p.replaceAll('\\', '/').split('/');
    final parts = <String>[];
    for (final seg in segs) {
      if (seg == '..') {
        if (parts.isNotEmpty &&
            parts.last != '..' &&
            !parts.last.contains(':')) {
          parts.removeLast();
        }
      } else if (seg.isNotEmpty && seg != '.') {
        parts.add(seg);
      }
    }
    return parts.join('/').toLowerCase();
  }

  static Future<void> _write(Set<String> favs) async {
    final plAbs = Directory(ConfigService.instance.config.playlistsPath).absolute.path;
    final sb = StringBuffer('#EXTM3U\n');
    for (final fav in favs) {
      String rel;
      try {
        rel = _relativePath(File(fav).path, plAbs);
      } catch (_) {
        rel = File(fav).path.replaceAll('\\', '/');
      }
      final name = File(fav).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');
      sb.writeln('#EXTINF:-1,$name');
      sb.writeln(rel);
    }
    final file = File(_filePath);
    await file.parent.create(recursive: true);
    await file.writeAsString(sb.toString());
  }

  static String _relativePath(String absPath, String relativeTo) {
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
}