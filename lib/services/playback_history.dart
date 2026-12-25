import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'audio_exts.dart';
import 'config_service.dart';
import 'fs_paths.dart';

/// R13 既有資料一次修復的版號：檔內 `_repaired` 達此值即不再跑。
/// 1 → 2 的語意＝「組合反查（曲名-歌手優先）」修復上線。
const int kHistoryRepairVersion = 2;

/// Playback history: records a track when the user has listened to at least
/// 50% of it (or 4 minutes, whichever is less) — the same rule Spotube uses
/// for scrobbling. Stored in cache/playback_history.json.
///
/// R13 起檔案格式為 `{"_repaired": <版號>, "entries": [...]}`；
/// 舊版純陣列格式照讀（`_repaired` 視為 0，尚未修復）。
class PlaybackHistory {
  static PlaybackHistory? _instance;
  static PlaybackHistory get instance => _instance ??= PlaybackHistory._();
  PlaybackHistory._();

  /// 僅測試用：重置 singleton（每個測試案例注入不同 temp basePath）。
  @visibleForTesting
  static void resetForTest() => _instance = null;

  List<PlaybackEntry> _entries = [];
  bool _loaded = false;
  // 檔內讀到的修復版號（0=尚未修復）；repairOnce 完成後升到 kHistoryRepairVersion。
  int _repairVersion = 0;
  // 寫檔 debounce：每首歌都全量重寫 5000 筆 JSON 會卡主 thread，2s 合併一次。
  Timer? _saveTimer;

  static String get _path => joinPath(
      ConfigService.instance.config.cachePath, 'playback_history.json');

  List<PlaybackEntry> get entries {
    if (!_loaded) load();
    return _entries;
  }

  void load() {
    _loaded = true;
    try {
      final f = File(_path);
      if (!f.existsSync()) return;
      final data = jsonDecode(f.readAsStringSync());
      // R13 新格式：物件帶 `_repaired` 版號＋`entries`；舊版純陣列照讀。
      List<dynamic> raw;
      if (data is Map<String, dynamic>) {
        _repairVersion = (data['_repaired'] as num?)?.toInt() ?? 0;
        raw = data['entries'] as List<dynamic>? ?? const <dynamic>[];
      } else {
        _repairVersion = 0;
        raw = data as List<dynamic>;
      }
      _entries = raw
          .map((e) => PlaybackEntry.fromJson(e as Map<String, dynamic>))
          .toList();
      if (_entries.length > 5000) {
        _entries = _entries.sublist(_entries.length - 5000);
      }
    } catch (_) {}
  }

  void record(String title, String artist, Duration duration) {
    _entries.add(PlaybackEntry(
      title: title,
      artist: artist,
      durationMs: duration.inMilliseconds,
      playedAt: DateTime.now(),
    ));
    if (_entries.length > 5000) {
      _entries = _entries.sublist(_entries.length - 5000);
    }
    _scheduleSave();
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), () {
      try {
        _save();
      } catch (_) {}
    });
  }

  /// 立即落檔（測試用；等同 debounce 到期後的 _save，不取消既有排程）。
  @visibleForTesting
  void saveNow() => _save();

  void _save() {
    try {
      final f = File(_path);
      f.createSync(recursive: true);
      f.writeAsStringSync(
        jsonEncode({
          '_repaired': _repairVersion,
          'entries': _entries.map((e) => e.toJson()).toList(),
        }),
        flush: true,
      );
    } catch (_) {}
  }

  void clear() {
    _entries.clear();
    _save();
  }

  // ── R13 既有資料一次修復（冪等）──────────────────────────────────────

  /// 比對用正規化（與智慧歌單 smartPlayCounts 同規則）：各種空白
  /// （半形／全形／NBSP）壓成一格、去首尾、小寫。
  static String _normMatch(String s) => s
      .replaceAll(RegExp(r'[\s\u00a0\u3000]+'), ' ')
      .trim()
      .toLowerCase();

  /// 掃音樂庫音檔 stem（正規化集合＝修復判斷的權威）。失敗／無檔回空集合。
  static Future<Set<String>> _scanLibraryStems() async {
    final out = <String>{};
    try {
      final dir = Directory(ConfigService.instance.config.musicPath);
      if (!dir.existsSync()) return out;
      await for (final e in dir.list(recursive: true, followLinks: false)) {
        if (e is! File || !isAudioFile(e.path)) continue;
        final stem = e.uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');
        if (stem.isNotEmpty) out.add(_normMatch(stem));
      }
    } catch (_) {}
    return out;
  }

  /// 單筆判修（純函式）：以 [stems]（正規化 stem 集合）為權威——
  /// - 組「曲名 - 歌手」（`title - artist`）命中 → 已是正確段序 → null（不動）
  /// - 組「歌手 - 曲名」（`artist - title`）才命中 → 互換欄位的新筆
  /// - 兩向皆未命中／title 或 artist 空（串流記錄）→ null（不動，猜錯比不修糟）
  static PlaybackEntry? swapIfReversed(PlaybackEntry e, Set<String> stems) {
    final t = _normMatch(e.title);
    final a = _normMatch(e.artist);
    if (t.isEmpty || a.isEmpty) return null;
    if (stems.contains('$t - $a')) return null;
    if (!stems.contains('$a - $t')) return null;
    return PlaybackEntry(
      title: e.artist,
      artist: e.title,
      durationMs: e.durationMs,
      playedAt: e.playedAt,
    );
  }

  /// R13 一次修復（App 啟動跑一次；冪等）。
  ///
  /// 舊版兩條寫入路徑段序相反（loadLocalItems＝曲名先；playback_sources
  /// 舊慣例＝歌手先），歷史裡可能留有 title/artist 互換的髒筆——
  /// 「歌手先」筆組回 stem 時只有反向才對得上，互換即救回。
  /// 改寫前先備份成 `playback_history.json.bak-<日期>`（同資料夾，
  /// 同日已存在則不覆寫＝一次），完成後在檔內寫 `_repaired` 版號防重跑。
  /// 回傳互換筆數（0＝無可修／已修過／無權威）。
  Future<int> repairOnce() async {
    if (_repairVersion >= kHistoryRepairVersion) return 0;
    final f = File(_path);
    List<int>? originalBytes;
    List<dynamic> raw;
    try {
      if (!f.existsSync()) {
        // 沒有歷史＝無可修；直接標版號（之後新寫入皆為正確段序）。
        _repairVersion = kHistoryRepairVersion;
        return 0;
      }
      originalBytes = f.readAsBytesSync();
      final data = jsonDecode(utf8.decode(originalBytes));
      if (data is Map<String, dynamic>) {
        final v = (data['_repaired'] as num?)?.toInt() ?? 0;
        if (v >= kHistoryRepairVersion) {
          // 已修過（例如另個入口先跑）：同步記憶體後收工。
          _repairVersion = v;
          return 0;
        }
        raw = data['entries'] as List<dynamic>? ?? const <dynamic>[];
      } else {
        raw = data as List<dynamic>;
      }
    } catch (_) {
      return 0; // 壞檔照舊交給 load() 吸收；不冒險改寫
    }
    // 音樂庫實際檔案 stem＝唯一權威；空庫／掃不到不動、不寫版號（下次再試）。
    final stems = await _scanLibraryStems();
    if (stems.isEmpty) return 0;
    final parsed = raw
        .whereType<Map<String, dynamic>>()
        .map(PlaybackEntry.fromJson)
        .toList();
    var swapped = 0;
    final repaired = <PlaybackEntry>[];
    for (final e in parsed) {
      final alt = swapIfReversed(e, stems);
      if (alt != null) {
        repaired.add(alt);
        swapped++;
      } else {
        repaired.add(e);
      }
    }
    // 改寫前備份（一次；連備份都寫不進去＝改寫免談，下次啟動再試）。
    try {
      final now = DateTime.now();
      final mm = now.month.toString().padLeft(2, '0');
      final dd = now.day.toString().padLeft(2, '0');
      final bak = File('$_path.bak-${now.year}$mm$dd');
      if (!bak.existsSync()) {
        bak.writeAsBytesSync(originalBytes, flush: true);
      }
    } catch (_) {
      return 0;
    }
    try {
      f.createSync(recursive: true);
      f.writeAsStringSync(
        jsonEncode({
          '_repaired': kHistoryRepairVersion,
          'entries': repaired.map((e) => e.toJson()).toList(),
        }),
        flush: true,
      );
    } catch (_) {
      return 0;
    }
    // 修好的資料同步進記憶體（無論 load() 是否已跑過）。
    _entries = repaired;
    _loaded = true;
    _repairVersion = kHistoryRepairVersion;
    return swapped;
  }

  // --- Stats queries -----------------------------------------------------

  /// Top tracks by play count within [windowDays] (null = all time).
  List<({String title, String artist, int count, int totalMs})> topTracks(
      {int? windowDays, int limit = 10}) {
    final cutoff = windowDays != null
        ? DateTime.now().subtract(Duration(days: windowDays))
        : null;
    final counts = <String, ({String title, String artist, int count, int totalMs})>{};
    for (final e in entries) {
      if (cutoff != null && e.playedAt.isBefore(cutoff)) continue;
      final key = '${e.title}\u0000${e.artist}';
      final cur = counts[key];
      counts[key] = (
        title: e.title,
        artist: e.artist,
        count: (cur?.count ?? 0) + 1,
        totalMs: (cur?.totalMs ?? 0) + e.durationMs,
      );
    }
    final list = counts.values.toList()
      ..sort((a, b) => b.count.compareTo(a.count));
    return list.take(limit).toList();
  }

  /// Total listening time in minutes within [windowDays] (null = all time).
  int totalMinutes({int? windowDays}) {
    final cutoff = windowDays != null
        ? DateTime.now().subtract(Duration(days: windowDays))
        : null;
    var ms = 0;
    for (final e in entries) {
      if (cutoff != null && e.playedAt.isBefore(cutoff)) continue;
      ms += e.durationMs;
    }
    return ms ~/ 60000;
  }

  /// Unique tracks / artists within [windowDays] (null = all time).
  ({int tracks, int artists}) uniqueCount({int? windowDays}) {
    final cutoff = windowDays != null
        ? DateTime.now().subtract(Duration(days: windowDays))
        : null;
    final tracks = <String>{};
    final artists = <String>{};
    for (final e in entries) {
      if (cutoff != null && e.playedAt.isBefore(cutoff)) continue;
      tracks.add('${e.title}\u0000${e.artist}');
      if (e.artist.isNotEmpty) artists.add(e.artist);
    }
    return (tracks: tracks.length, artists: artists.length);
  }

  /// Most recent plays (newest first).
  List<PlaybackEntry> recent({int limit = 20}) {
    final list = List<PlaybackEntry>.from(entries);
    return list.reversed.take(limit).toList();
  }
}

class PlaybackEntry {
  final String title;
  final String artist;
  final int durationMs;
  final DateTime playedAt;

  PlaybackEntry({
    required this.title,
    required this.artist,
    required this.durationMs,
    required this.playedAt,
  });

  Map<String, dynamic> toJson() => {
        'title': title,
        'artist': artist,
        'durationMs': durationMs,
        'playedAt': playedAt.toIso8601String(),
      };

  factory PlaybackEntry.fromJson(Map<String, dynamic> j) => PlaybackEntry(
        title: j['title'] as String? ?? '',
        artist: j['artist'] as String? ?? '',
        durationMs: (j['durationMs'] as num?)?.toInt() ?? 0,
        playedAt: DateTime.tryParse(j['playedAt'] as String? ?? '') ??
            DateTime.now(),
      );
}
