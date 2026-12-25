import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import '../../services/config_service.dart';
import '../../services/history_recorder.dart';
import '../../services/playback_history.dart';
import '../../services/playlist_parser.dart';
import '../../services/fs_paths.dart';
import 'listening_stats.dart' as ls;

/// 統計頁狀態（Phase 4）：唯讀載入（目錄掃描計數/下載紀錄/LUFS 快取），無事件。
/// 載入函式自 _StatsPageState 原樣搬入，setState 改為欄位指派 + notifyListeners。
class StatsViewModel extends ChangeNotifier {
  StatsViewModel() {
    history = HistoryRecorder.load();
    load();
  }

  int mp3 = 0, flac = 0, txt = 0, podcast = 0, playlists = 0, entries = 0,
      duplicates = 0, crossDup = 0;
  double sizeGb = 0, savedGb = 0;
  bool loading = false;
  List<Snapshot> history = [];
  List<double> mp3Lufs = [];
  bool lufsReady = false;
  // 下載統計：原本在 build() 內每次同步讀檔，改為 load() 一次載入。
  List<Map<String, dynamic>> dlRuns = [];

  // R16 聽歌統計：load() 尾段一次聚合存欄位（build 逐幀重算禁止），
  // 僅時間窗切換（使用者互動）經 setHistoryWindow 重算。
  bool hasHistory = false;
  int historyWindowDays = 0; // 0＝全部；7／30＝近 N 天視窗
  List<ls.ArtistStat> topArtists = const [];
  List<ls.TrackStat> topTracks = const [];
  List<ls.DailyPlays> dailyPlays = const [];
  ls.ListenTotals listenTotals =
      const (plays: 0, tracks: 0, artists: 0, minutes: 0);
  List<PlaybackEntry> recentPlays = const [];

  bool _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> load() async {
    loading = true;
    _notify();
    try {
      final lib = ConfigService.instance.config.libraryPath;
      final pl = ConfigService.instance.config.playlistsPath;
      int mp3 = 0, flac = 0, txt = 0, podcast = 0;

      final podcastDir = Directory(ConfigService.instance.config.podcastsPath);
      if (await podcastDir.exists()) {
        await for (final e in podcastDir.list(recursive: true, followLinks: false)) {
          if (e is File) {
            final low = e.path.toLowerCase();
            if (low.endsWith('.mp3') || low.endsWith('.m4a') || low.endsWith('.wav') || low.endsWith('.flac')) {
              podcast++;
            } else if (low.endsWith('.txt')) {
              txt++;
            }
          }
        }
      }
      double size = 0, savedGb = 0;
      final nameCount = <String, int>{};  // stem -> total occurrences
      final firstSize = <String, double>{};  // stem -> size of first occurrence

      if (await Directory(lib).exists()) {
        await for (final e in Directory(lib).list(recursive: true, followLinks: false)) {
          if (e is File) {
            final low = e.path.toLowerCase();
            final lenGb = await e.length() / (1024 * 1024 * 1024);
            size += lenGb;
            final stem = e.uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');
            final cnt = nameCount[stem] ?? 0;
            nameCount[stem] = cnt + 1;
            // First occurrence: record size; subsequent: add to saved
            if (cnt == 0) {
              firstSize[stem] = lenGb;
            } else {
              savedGb += lenGb;
            }
            if (low.endsWith('.mp3')) { mp3++; }
            else if (low.endsWith('.flac')) { flac++; }
            else if (low.endsWith('.txt')) { txt++; }
          }
        }
      }

      int duplicates = 0;
      for (final cnt in nameCount.values) { if (cnt > 1) duplicates += cnt - 1; }

      int plCount = 0, entries = 0, crossDup = 0;
      final stemRefs = <String, int>{}; // stem -> 出現在幾份「非內部」歌單
      if (await Directory(pl).exists()) {
        await for (final e in Directory(pl).list()) {
          if (e is File && e.path.toLowerCase().endsWith('.m3u8')) {
            plCount++;
            final isInternal =
                PlaylistParser.isInternalPlaylist(e.uri.pathSegments.last);
            final stemsHere = <String>{};
            for (final line in await e.readAsLines()) {
              if (line.startsWith('#') || line.trim().isEmpty) continue;
              entries++;
              if (isInternal) continue; // _Unsorted 等不算「歌單內」
              var raw = line;
              try { raw = Uri.decodeComponent(raw); } catch (_) {}
              final base = raw.split(RegExp(r'[\\/]')).last;
              final stem = base.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase();
              if (stem.isNotEmpty) stemsHere.add(stem);
            }
            for (final s in stemsHere) {
              stemRefs[s] = (stemRefs[s] ?? 0) + 1;
            }
          }
        }
        // 同一首歌同時出現在 ≥2 份歌單 = 跨歌單重複（引用層，非實體檔）。
        for (final c in stemRefs.values) { if (c > 1) crossDup++; }
      }
      this.mp3 = mp3; this.flac = flac; this.txt = txt; this.podcast = podcast;
      playlists = plCount; this.entries = entries; sizeGb = size;
      this.savedGb = savedGb; this.duplicates = duplicates;
      this.crossDup = crossDup; loading = false;
      _notify();
    } catch (_) {
      if (!_disposed) {
        loading = false;
        _notify();
      }
    }
    _loadDownloadRuns();
    _loadLufsCache();
    _loadListening();
  }

  Future<void> _loadDownloadRuns() async {
    try {
      final f = File(joinPath(
          ConfigService.instance.config.cachePath, 'downloads_log.json'));
      if (!await f.exists()) {
        dlRuns = [];
        _notify();
        return;
      }
      final log = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      final runs = (log['runs'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
      dlRuns = runs;
      _notify();
    } catch (_) {
      dlRuns = [];
      _notify();
    }
  }

  Future<void> _loadLufsCache() async {
    final base = ConfigService.instance.config.basePath;
    List<double> loadOne(String name) {
      try {
        final f = File(joinPath(base, '${name}_lufs_cache.json'));
        if (!f.existsSync()) return [];
        final json = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
        return json.values.whereType<num>().map((e) => e.toDouble()).toList();
      } catch (_) { return []; }
    }
    final mp3 = loadOne('mp3');
    mp3Lufs = mp3;
    lufsReady = true;
    _notify();
  }

  /// R16 聽歌統計聚合：經 PlaybackHistory 服務 API 讀歷史 →
  /// 算榜／每日收聽／總計存欄位。榜與總計隨 [historyWindowDays] 視窗；
  /// 每日收聽固定 14 天補零（不隨視窗）；最近播放固定取全部最新 8 筆
  /// （與既有服務 recent() 行為一致）。
  void _loadListening() {
    final all = PlaybackHistory.instance.entries;
    hasHistory = all.isNotEmpty;
    final cutoff = historyWindowDays == 0
        ? null
        : DateTime.now().subtract(Duration(days: historyWindowDays));
    final scoped = cutoff == null
        ? all
        : all.where((e) => !e.playedAt.isBefore(cutoff)).toList();
    topArtists = ls.topArtists(scoped, n: 10);
    topTracks = ls.topTracks(scoped, n: 10);
    listenTotals = ls.listenTotals(scoped);
    dailyPlays = ls.weeklyActivity(all, days: 14);
    recentPlays = PlaybackHistory.instance.recent(limit: 8);
    _notify();
  }

  /// 聽歌統計時間窗切換（使用者互動；load() 之外唯一重算入口）。
  void setHistoryWindow(int days) {
    if (days == historyWindowDays) return;
    historyWindowDays = days;
    _loadListening();
  }
}
