import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import '../../models/playlist.dart';
import '../../services/chinese_converter.dart';
import '../../services/config_service.dart';
import '../../services/cover_cache.dart';
import '../../services/fs_paths.dart';
import '../../services/history_recorder.dart';
import '../../services/library_organizer.dart';
import '../../services/playlist_parser.dart';
import '../../services/spotify_gql_client.dart';
import '../../services/spotify_session.dart';
import '../../services/usb_exporter.dart';

/// 單張歌單的統計（Phase 4 自 library_page 搬入，改公開命名）。
class PlStats {
  final int total;
  final int matched;
  PlStats(this.total, this.matched);
}

/// R2「只顯示離線可播」用的本機音檔三層索引（與 pipeline step3 同款判同：
/// 精確小寫 stem → 強正規化 → 「標題核心|第一歌手」鍵）。
class OfflineTrackIndex {
  final Set<String> exact = {}; // 小寫完整 stem（pipeline audioIndex）
  final Set<String> norm = {}; // 強正規化（pipeline normIndex）
  final Set<String> keys = {}; // 標題核心|第一歌手（pipeline keyIndex）

  /// 單一條目判同：三層任一命中＝本機有這首（pipeline 同款短路）。
  bool contains(String track) =>
      exact.contains(track.toLowerCase()) ||
      norm.contains(LibraryViewModel.normSongForOffline(track)) ||
      keys.contains(LibraryViewModel.songKeyForOffline(track));
}

/// 音樂庫/歌單庫頁面狀態（Phase 4）：目錄掃描統計、遠端+本機歌單合併、
/// 封面補齊、整理/匯出。URL 輸入框與 SnackBar 留 Screen
/// （addUrl 接受原文回傳是否新增；organize/exportPlaylists 回傳訊息）。
class LibraryViewModel extends ChangeNotifier {
  LibraryViewModel() {
    ConfigService.instance.addListener(_onConfigChanged);
    refresh();
  }

  bool exporting = false;
  bool organizing = false;
  final Map<String, PlStats> stats = {};
  List<PlaylistConfig> playlists = [];
  String sourceFilter = 'all'; // all / spotify / local / offline
  /// R2 離線可播過濾：歌單名 → m3u8 全部條目都在本機。refresh 算一次，
  /// build 只查表（禁止逐幀算）；空清單/無 m3u8 一律不算（從嚴）。
  final Map<String, bool> offlineReady = {};
  bool loading = false;
  int _refreshVersion = 0;
  Timer? _refreshDebounce;
  final Map<String, String> _covers = {};
  final Set<String> _coverLoading = {};
  bool _disposed = false;

  String? coverOf(String url) => _covers[url];

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _refreshDebounce?.cancel();
    ConfigService.instance.removeListener(_onConfigChanged);
    super.dispose();
  }

  void _onConfigChanged() {
    // 每次存檔都全量掃描太傷：debounce 500ms 合併。
    _refreshDebounce?.cancel();
    _refreshDebounce = Timer(const Duration(milliseconds: 500), () {
      if (!_disposed) refresh();
    });
  }

  void setSourceFilter(String v) {
    sourceFilter = v;
    _notify();
  }

  // ── R2 離線可播判定（純函式，見 test/library_offline_filter_test.dart）──
  // 判同邏輯與 PipelineOrchestrator._normSong/_songKey 完全同款
  // （traffic_estimator 亦是各持一份的既有模式）；兩處必須一起改，
  // 否則「離線可播」會與 pipeline 判同分叉。

  /// pipeline 同款：去結尾重複後綴 (2)/(3)、Windows 非法字元→_、
  /// CoverCache.norm 強正規化（小寫、只留英數與主要文字系）。
  static String normSongForOffline(String s) {
    var t = s.replaceAll(RegExp(r'\s+\(\d+\)\s*$'), '').trim();
    t = t.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    return CoverCache.norm(t);
  }

  /// pipeline 同款：「標題核心|第一歌手」鍵（括號/方括號段與第二位之後
  /// 的歌手不影響同一首歌認定，寫法變體仍判同）。
  static String songKeyForOffline(String s) {
    var t = s.replaceAll(RegExp(r'\s+\(\d+\)\s*$'), '').trim();
    t = t.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final parts = t.split(' - ');
    final coreTitle = parts.first
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ');
    var firstArtist = '';
    if (parts.length > 1) {
      firstArtist =
          parts.sublist(1).join(' - ').split(RegExp(r'[,，、]')).first;
    }
    return '${CoverCache.norm(coreTitle)}|${CoverCache.norm(firstArtist)}';
  }

  /// 單檔入索引（pipeline 同款副檔名集 mp3/m4a/flac/wav＋三層正規化）。
  /// refresh 的掃描迴圈與 [scanOfflineTrackIndex] 共用——正規化只有這一份。
  static void indexOfflineFile(
      OfflineTrackIndex idx, String lowerPath, File f) {
    if (!(lowerPath.endsWith('.mp3') ||
        lowerPath.endsWith('.m4a') ||
        lowerPath.endsWith('.flac') ||
        lowerPath.endsWith('.wav'))) {
      return;
    }
    final stem = f.uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');
    idx.exact.add(stem.toLowerCase());
    idx.norm.add(normSongForOffline(stem));
    idx.keys.add(songKeyForOffline(stem));
  }

  /// 掃 [dirs]（musicPath＋舊結構子目錄）建離線索引（測試用獨立掃描）。
  static Future<OfflineTrackIndex> scanOfflineTrackIndex(
      Iterable<String> dirs) async {
    final idx = OfflineTrackIndex();
    for (final d in dirs) {
      final dir = Directory(d);
      if (!await dir.exists()) continue;
      await for (final f in dir.list(recursive: true, followLinks: false)) {
        if (f is File) indexOfflineFile(idx, f.path.toLowerCase(), f);
      }
    }
    return idx;
  }

  /// 歌單是否「離線可播」（R2，純函式）：[entries]（通常來自
  /// PlaylistParser.parseTrackNames）全在本機索引才算——v1 從嚴，
  /// 缺一首就不算；空清單 → false（手機常沒 m3u8，不能誤標可播）。
  static bool playlistFullyOffline(
      List<String> entries, OfflineTrackIndex local) {
    if (entries.isEmpty) return false;
    for (final t in entries) {
      if (!local.contains(t)) return false;
    }
    return true;
  }

  Future<void> refresh({bool cleanOrphans = false}) async {
    final version = ++_refreshVersion;
    loading = true;
    _notify();
    final cfg = ConfigService.instance.config;
    final plDir = Directory(cfg.playlistsPath);
    final libDir = Directory(cfg.libraryPath);
    final stats = <String, PlStats>{};
    // R2 離線索引：與 stats 同一批 walk 順手累積（免第二次全庫掃描）。
    final offline = <String, bool>{};
    final offlineIdx = OfflineTrackIndex();

    // Build a set of all audio file stems from the library (recursive)
    // Only match MP3 & FLAC in playlists; M4A stays as source only
    final libStems = <String>{};
    if (await libDir.exists()) {
      await for (final f in libDir.list(recursive: true, followLinks: false)) {
        if (f is File) {
          final low = f.path.toLowerCase();
          if (low.endsWith('.mp3') || low.endsWith('.flac')) {
            libStems.add(File(f.path).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase());
          }
          indexOfflineFile(offlineIdx, low, f);
        }
      }
    }

    // Also scan mp3/m4a/flac subdirectories of basePath if libraryPath doesn't contain them
    final baseDir = Directory(cfg.basePath);
    if (baseDir.path.toLowerCase() != libDir.path.toLowerCase() && await baseDir.exists()) {
      for (final sub in ['mp3', 'm4a', 'flac']) {
        final subDir = Directory(joinPath(cfg.basePath, sub));
        if (await subDir.exists()) {
          await for (final f in subDir.list(recursive: true, followLinks: false)) {
            if (f is File) {
              final low = f.path.toLowerCase();
              if (low.endsWith('.mp3') || low.endsWith('.flac')) {
                libStems.add(File(f.path).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase());
              }
              indexOfflineFile(offlineIdx, low, f);
            }
          }
        }
      }
    }

    final knownNames = cfg.urlNames.values.map((n) => n.toLowerCase()).toSet();
    if (await plDir.exists()) {
      final toDelete = <String>[];
      await for (final e in plDir.list()) {
        if (e is File && e.path.toLowerCase().endsWith('.m3u8')) {
          try {
            final baseName = File(e.path).uri.pathSegments.last;
            if (PlaylistParser.isInternalPlaylist(baseName)) continue;
            final nameNoExt = baseName.replaceAll('.m3u8', '').toLowerCase();

            // Orphan deletion only on explicit manual refresh
            if (cleanOrphans && !knownNames.contains(nameNoExt)) {
              toDelete.add(e.path);
              continue;
            }

            final stat = await e.stat();
            if (stat.size == 0) continue;

            final lines = await e.readAsLines();
            int total = 0, matched = 0;
            for (final line in lines) {
              if (!line.startsWith('#') && line.trim().isNotEmpty) {
                total++;
                // 歌單路徑是 URI-encoded（Echo 相容），先解碼再比對
                var raw = line;
                try { raw = Uri.decodeComponent(raw); } catch (_) {}
                final sep = raw.contains('\\') || raw.contains('/');
                final name = sep ? raw.split(RegExp(r'[\\/]')).last : raw;
                final stem = name.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase();
                if (libStems.contains(stem)) { matched++; continue; }
                if (stem.contains(' - ')) {
                  final parts = stem.split(' - ');
                  if (parts.length >= 2) {
                    final reversed = '${parts[1]} - ${parts[0]}';
                    if (libStems.contains(reversed)) { matched++; continue; }
                    final titlePart = parts[0].trim();
                    if (titlePart.length >= 2 &&
                        libStems.any((s) => s.startsWith(titlePart) || s.contains(' $titlePart '))) {
                      matched++; continue;
                    }
                  }
                }
              }
            }
            stats[baseName.replaceAll('.m3u8', '')] = PlStats(total, matched);
            // R2：m3u8 條目全在本機才算離線可播（refresh 算一次存表，
            // 空清單→false；過濾只影響顯示，不動資料）。
            offline[baseName.replaceAll('.m3u8', '')] = playlistFullyOffline(
                PlaylistParser.parseTrackNames(e.path), offlineIdx);
          } catch (e) {
            debugPrint('[LibraryPage] 處理檔案失敗: $e');
          }
        }
      }
      for (final path in toDelete) {
        try { await File(path).delete(); } catch (e) {
          debugPrint('[LibraryPage] 刪除 $path 失敗: $e');
        }
      }
    }
    if (version != _refreshVersion) return;
    // 合併 Spotify 訂閱（remote）與本機 m3u8（local-only），加來源標記
    // 簡繁正規化後比對：舊管線曾寫出簡體檔名的同名歌單，會與遠端歌單重複顯示
    if (!ChineseConverter.instance.isLoaded) {
      try { await ChineseConverter.instance.load(); } catch (_) {}
    }
    if (version != _refreshVersion) return;
    String normKey(String s) {
      var t = s.trim().toLowerCase();
      if (ChineseConverter.instance.isLoaded) {
        t = ChineseConverter.instance.toTraditional(t);
      }
      return t;
    }
    final remoteNames = cfg.urlNames.values.map(normKey).toSet();
    final combined = <PlaylistConfig>[];
    final seenKeys = <String>{};
    for (final e in cfg.urlNames.entries) {
      if (!seenKeys.add(normKey(e.value))) continue;
      combined.add(PlaylistConfig(url: e.key, name: e.value));
    }
    final localNames = <String>[];
    final seenLocal = <String>{};
    if (await plDir.exists()) {
      await for (final e in plDir.list()) {
        if (e is File && e.path.toLowerCase().endsWith('.m3u8')) {
          final base = File(e.path).uri.pathSegments.last.replaceAll('.m3u8', '');
          if (PlaylistParser.isInternalPlaylist(base + '.m3u8')) continue;
          if (!remoteNames.contains(normKey(base)) && seenLocal.add(normKey(base))) localNames.add(base);
        }
      }
    }
    for (final n in localNames) combined.add(PlaylistConfig(url: '', name: n));

    if (!_disposed) {
      this.stats
        ..clear()
        ..addAll(stats);
      offlineReady
        ..clear()
        ..addAll(offline);
      playlists = combined;
      loading = false;
      _notify();
    }
    unawaited(_loadCovers(combined));
    HistoryRecorder.record().ignore();
  }

  /// 歌單真封面（Spotify URL -> parsePlaylistCover），只抓還沒有的，
  /// 已在載入中的跳過；沒登入/失敗維持卡片漸層佔位。
  Future<void> _loadCovers(List<PlaylistConfig> list) async {
    if (!SpotifySession.instance.isLoggedIn) return;
    final gql = SpotifyGqlClient();
    final targets = list
        .where((p) =>
            p.url.isNotEmpty &&
            !_covers.containsKey(p.url) &&
            !_coverLoading.contains(p.url))
        .toList();
    if (targets.isEmpty) return;
    await Future.wait(targets.map((p) async {
      _coverLoading.add(p.url);
      final id =
          RegExp(r'playlist[/:]([A-Za-z0-9]+)').firstMatch(p.url)?.group(1);
      if (id == null || id.isEmpty) {
        _coverLoading.remove(p.url);
        return;
      }
      try {
        final data = await gql.fetchPlaylist(id, offset: 0, limit: 1);
        final pc = SpotifyTrackItem.parsePlaylistCover(data);
        if (pc != null && pc.isNotEmpty && !_disposed) {
          _covers[p.url] = pc;
          _notify();
        }
      } catch (_) {
      } finally {
        _coverLoading.remove(p.url);
      }
    }));
  }

  /// 回傳是否新增（空字串不新增、呼叫端不清除輸入框）。
  bool addUrl(String rawUrl) {
    final url = rawUrl.trim();
    if (url.isEmpty) return false;
    final cfg = ConfigService.instance.config;
    final id = url.split('/').last.split('?').first;
    cfg.urlNames[url] = id.substring(0, id.length.clamp(0, 12)).replaceAll(RegExp(r'[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202f\u2060-\u206f\ufeff]'), '').trim();
    ConfigService.instance.save();
    _notify();
    return true;
  }

  void removePlaylist(String url) {
    ConfigService.instance.config.urlNames.remove(url);
    ConfigService.instance.save();
    _notify();
  }

  /// 歌單整理：歌單外歌曲 → 未分類（歌單原位，m3u8 路徑不變）。
  /// 回傳要顯示的 SnackBar 訊息（null=無事發生）。
  Future<String?> organize() async {
    if (organizing) return null;
    // 手機通常沒有 m3u8（同步只拉音樂檔）：一點整理全庫搬進未分類，擋下。
    bool hasM3u8 = false;
    try {
      final plDir = Directory(ConfigService.instance.config.playlistsPath);
      if (await plDir.exists()) {
        await for (final e in plDir.list(followLinks: false)) {
          if (e is File && e.path.toLowerCase().endsWith('.m3u8')) {
            hasM3u8 = true;
            break;
          }
        }
      }
    } catch (_) {}
    if (!hasM3u8) {
      return '沒有本機歌單（m3u8），整理會把全部歌曲搬走，已拒絕';
    }
    organizing = true;
    _notify();
    try {
      final r = await LibraryOrganizer.organize(log: (m) => debugPrint(m));
      if (_disposed) return null;
      await refresh();
      return '整理完成：歌單保留 ${r.kept} 首、移入${LibraryOrganizer.unsortedDirName} ${r.moved} 首';
    } finally {
      organizing = false;
      _notify();
    }
  }

  /// USB 匯出，回傳要顯示的 SnackBar 訊息（null=無事發生）。
  Future<String?> exportPlaylists() async {
    if (exporting) return null;
    final plDir = Directory(ConfigService.instance.config.playlistsPath);
    if (!await plDir.exists()) {
      return '播放清單資料夾不存在';
    }

    final files = <String>[];
    await for (final e in plDir.list()) {
      if (e is File && e.path.toLowerCase().endsWith('.m3u8')) {
        files.add(e.path);
      }
    }

    if (files.isEmpty) {
      return '沒有可匯出的播放清單';
    }

    exporting = true;
    _notify();
    final exporter = UsbExporter(log: (msg) => debugPrint(msg));
    final result = await exporter.exportPlaylists(files);
    exporting = false;
    _notify();
    return '匯出完成: ${result.copied}/${result.total} 首 → ${result.targetPath}';
  }
}
