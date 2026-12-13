import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:logger/logger.dart';

import '../plugins/providers/lyrics_provider.dart';
import '../plugins/providers/lyrics_ovh_provider.dart';
import '../plugins/providers/lyrics_provider_registry.dart';

final _log = Logger(printer: PrettyPrinter(methodCount: 0));

/// LRCLib.net 歌詞服務：同步 LRC + 非同步歌詞。
/// API: https://lrclib.net/api/get?artist_name=X&track_name=Y&duration=Z
class LyricsService {
  LyricsService._();
  static final instance = LyricsService._();

  /// 快取: 正規化 "artist|track" → LyricsResult（LRU 上限 200）。
  final Map<String, LyricsResult> _cache = {};
  static const int _cacheMax = 200;

  /// 進行中的請求合併：預取與歌詞頁同時開同一首時只打一遍網路。
  final Map<String, Future<LyricsResult?>> _inFlight = {};

  /// 負快取：查無歌詞的曲目短時間內不再重打（批次重試路徑可 bypass）。
  final Map<String, DateTime> _missAt = {};
  static const _missTtl = Duration(minutes: 10);

  void _cachePut(String key, LyricsResult v) {
    _cache.remove(key);
    _cache[key] = v;
    while (_cache.length > _cacheMax) {
      _cache.remove(_cache.keys.first);
    }
  }

  /// 查詢正規化：全形轉半形、小寫、空白摺疊、去掉 feat./ft. 段落。
  /// 快取鍵與搜尋評分共用它，避免「A - B」與「A  -  B」各打一份。
  static String normalizeQuery(String s) {
    var t = s.trim();
    t = t.replaceAllMapped(RegExp(r'[\uFF01-\uFF5E]'), (m) {
      return String.fromCharCode(m.group(0)!.codeUnitAt(0) - 0xFEE0);
    });
    t = t.replaceAll('\u3000', ' ');
    t = t.toLowerCase();
    t = t.replaceAll(
        RegExp(r'\s*\([^)]*\b(feat|ft)\.[^)]*\)', caseSensitive: false), '');
    t = t.replaceAll(RegExp(r'\s*-\s*(feat|ft)\..*$', caseSensitive: false), '');
    t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
    return t;
  }

  static String cacheKey(String artist, String track) =>
      '${normalizeQuery(artist)}|${normalizeQuery(track)}';

  /// 取得歌詞。依 LyricsProviderRegistry 註冊的供應商優先順序嘗試，
  /// 第一個回傳有歌詞的 provider 即返回（Spotube 風格的 lyrics provider chain）。
  ///
  /// [interactive] 互動路徑（歌詞頁/預取）：503 不做長退避，直接交棒下一來源。
  /// [localLrcPath] 本機 .lrc 路徑：先讀它，網路抓到同步歌詞後回寫。
  /// [bypassNegativeCache] 批次重試路徑用：429 冷卻後無視負快取重打。
  Future<LyricsResult?> fetch(String artist, String track,
      {String? album,
      int? durationSec,
      bool interactive = false,
      String? localLrcPath,
      bool bypassNegativeCache = false}) {
    final key = cacheKey(artist, track);
    final hit = _cache[key];
    if (hit != null) {
      _cachePut(key, hit); // 命中刷新 LRU 順序
      return Future.value(hit);
    }
    if (!bypassNegativeCache) {
      final miss = _missAt[key];
      if (miss != null && DateTime.now().difference(miss) < _missTtl) {
        return Future.value(null);
      }
    }
    final running = _inFlight[key];
    if (running != null) return running;
    final fut = _fetchNetwork(key, artist, track,
            album: album,
            durationSec: durationSec,
            interactive: interactive,
            localLrcPath: localLrcPath)
        .whenComplete(() => _inFlight.remove(key));
    _inFlight[key] = fut;
    return fut;
  }

  Future<LyricsResult?> _fetchNetwork(String key, String artist, String track,
      {String? album,
      int? durationSec,
      bool interactive = false,
      String? localLrcPath}) async {
    // 先讀本機 .lrc（pipeline/CLI 已下載的離線歌詞，離線也看得到）
    final lp = localLrcPath;
    if (lp != null) {
      try {
        final f = File(lp);
        if (await f.exists()) {
          final content = (await f.readAsString()).trim();
          if (content.isNotEmpty) {
            final local = parseLrc(content).isNotEmpty
                ? LyricsResult(
                    artist: artist,
                    track: track,
                    album: album ?? '',
                    syncedLyrics: content,
                    durationSec: durationSec ?? 0)
                : LyricsResult(
                    artist: artist,
                    track: track,
                    album: album ?? '',
                    plainLyrics: content,
                    durationSec: durationSec ?? 0);
            _cachePut(key, local);
            return local;
          }
        }
      } catch (_) {}
    }

    final reg = LyricsProviderRegistry.instance;
    if (reg.all.isEmpty) {
      // 兩個來源都是非中國服務、都免註冊：
      //   priority 10 LRCLib（有 LRC 時間軸）
      //   priority 30 Lyrics.ovh（只有純歌詞；LRCLib 被 429 時接手）
      reg.register(LrclibLyricsProvider());
      reg.register(LyricsOvhProvider());
    }

    for (final provider in reg.enabledSorted) {
      try {
        final result = await provider.fetch(artist, track,
            album: album, durationSec: durationSec, interactive: interactive);
        if (result != null && result.hasAny) {
          _missAt.remove(key);
          _cachePut(key, result);
          // 同步歌詞回寫本機 .lrc，下次離線/重啟不用重打網路
          if (result.hasSynced && lp != null) {
            try {
              final f = File(lp);
              if (!await f.exists()) {
                await f.parent.create(recursive: true);
                await f.writeAsString(result.syncedLyrics!, flush: true);
              }
            } catch (_) {}
          }
          _log.i('Lyrics via ${provider.id}: $artist - $track');
          return result;
        }
      } catch (_) {}
    }

    // 精確查詢落空時走搜尋備援：藝人名變體（如 Ocean Bomb）要靠它；
    // 搜尋後以評分挑最佳候選，再用候選欄位向 LRCLib 重查一次。
    try {
      // LRCLib 搜尋是關鍵字 AND：加藝人有時反而零結果（如藝人名變體），
      // 所以先「藝人 歌名」再「純歌名」；純歌名那段門檻拉高到 70，
      // 避免同名不同曲（如 Ocean Bomb 的 babyMINT 版）被誤配。
      LyricsSearchResult? best;
      final queries = <String, double>{
        if (artist.trim().isNotEmpty) '$artist $track': 50,
        track: 70,
      };
      for (final entry in queries.entries) {
        final results = await search(entry.key, limit: 20);
        best = bestMatch(results, artist, track,
            durationSec: durationSec, album: album, minScore: entry.value);
        if (best != null) break;
      }
      if (best != null) {
        final r = await LrclibLyricsProvider().fetch(best.artist, best.track,
            album: best.album.isNotEmpty ? best.album : album,
            durationSec: best.durationSec > 0 ? best.durationSec : durationSec,
            interactive: interactive);
        if (r != null && r.hasAny) {
          _missAt.remove(key);
          _cachePut(key, r);
          if (r.hasSynced && lp != null) {
            try {
              final f = File(lp);
              if (!await f.exists()) {
                await f.parent.create(recursive: true);
                await f.writeAsString(r.syncedLyrics!, flush: true);
              }
            } catch (_) {}
          }
          _log.i('Lyrics via lrclib-search: $artist - $track');
          return r;
        }
      }
    } catch (_) {}

    _missAt[key] = DateTime.now();
    return null;
  }

  Future<List<LyricsSearchResult>> search(String query, {int limit = 5}) async {
    // 冷卻中就別再打 search（provider 的冷卻是全域共用的）
    if (LrclibLyricsProvider.isBlocked) return [];
    try {
      final uri = Uri.https('lrclib.net', '/api/search', {'q': query});
      final resp = await http.get(uri, headers: {
        'User-Agent': 'playlist-admin/1.0',
      }).timeout(const Duration(seconds: 10));
      // 429 也要冷卻，否則 search 會變成另一個 hammer 來源
      if (resp.statusCode == 429) {
        final ra = LrclibLyricsProvider.retryAfterSec(resp) ?? 60;
        LrclibLyricsProvider.markBlocked(ra);
        return [];
      }
      if (resp.statusCode != 200) return [];

      final data = jsonDecode(resp.body) as List;
      return data.take(limit).map((item) => LyricsSearchResult(
        artist: item['artistName'] as String? ?? '',
        track: item['trackName'] as String? ?? '',
        album: item['albumName'] as String? ?? '',
        durationSec: (item['duration'] as num?)?.toInt() ?? 0,
        hasSynced: (item['syncedLyrics'] as String? ?? '').trim().isNotEmpty,
      )).toList();
    } catch (e) {
      _log.e('LRCLib 搜尋失敗: $e');
      return [];
    }
  }

  static double _tokenOverlap(String a, String b) {
    if (a.isEmpty || b.isEmpty) return 0;
    final sa = a.split(' ').where((e) => e.isNotEmpty).toSet();
    final sb = b.split(' ').where((e) => e.isNotEmpty).toSet();
    if (sa.isEmpty || sb.isEmpty) return 0;
    final union = sa.union(sb).length;
    return union == 0 ? 0 : sa.intersection(sb).length / union;
  }

  /// 搜尋候選評分：標題/歌手正規化重合 + 時長接近 + 專輯相符 + 有同步歌詞。
  /// 未達門檻（50）回 null，呼叫端不應盲取第一筆（會把 live/remix 誤配寫死）。
  static LyricsSearchResult? bestMatch(List<LyricsSearchResult> results,
      String artist, String track,
      {int? durationSec, String? album, double minScore = 50}) {
    if (results.isEmpty) return null;
    final qa = normalizeQuery(artist);
    final qt = normalizeQuery(track);
    LyricsSearchResult? best;
    var bestScore = -1.0;
    for (final r in results) {
      final rt = normalizeQuery(r.track);
      final ra = normalizeQuery(r.artist);
      var score = 0.0;
      if (qt.isNotEmpty && qt == rt) {
        score += 50;
      } else {
        score += _tokenOverlap(qt, rt) * 30;
      }
      if (qa.isNotEmpty) {
        if (qa == ra) {
          score += 30;
        } else {
          score += _tokenOverlap(qa, ra) * 20;
        }
      }
      if (durationSec != null &&
          durationSec > 0 &&
          r.durationSec > 0) {
        final d = (r.durationSec - durationSec).abs();
        if (d <= 2) {
          score += 20;
        } else if (d <= 5) {
          score += 10;
        } else if (d > 10) {
          score -= 30;
        }
      }
      if (album != null &&
          album.trim().isNotEmpty &&
          r.album.trim().isNotEmpty &&
          normalizeQuery(album) == normalizeQuery(r.album)) {
        score += 10;
      }
      if (r.hasSynced) score += 10;
      if (score > bestScore) {
        bestScore = score;
        best = r;
      }
    }
    return bestScore >= minScore ? best : null;
  }

  /// 解析 LRC 同步歌詞為 (時間, 歌詞) 列表。
  /// 支援：[offset:] 全域偏移、一行多時間戳、無小數時間戳、空文字行（間奏，保留）。
  static List<LyricLine> parseLrc(String lrc) {
    final lines = <LyricLine>[];
    final stampRe = RegExp(r'\[(\d{1,3}):(\d{2})(?:\.(\d{1,3}))?\]');
    var offsetMs = 0;
    final om = RegExp(r'\[offset:\s*([+-]?\d+)\s*\]', caseSensitive: false)
        .firstMatch(lrc);
    if (om != null) offsetMs = int.tryParse(om.group(1)!) ?? 0;
    for (final rawLine in lrc.split('\n')) {
      var rest = rawLine.trim();
      if (rest.isEmpty) continue;
      final stamps = <Duration>[];
      while (true) {
        final m = stampRe.matchAsPrefix(rest);
        if (m == null) break;
        final min = int.parse(m.group(1)!);
        final sec = int.parse(m.group(2)!);
        final ms = int.parse((m.group(3) ?? '').padRight(3, '0'));
        var t = Duration(
            minutes: min, seconds: sec, milliseconds: ms + offsetMs);
        if (t.isNegative) t = Duration.zero;
        stamps.add(t);
        rest = rest.substring(m.end);
      }
      if (stamps.isEmpty) continue;
      final text = rest.trim();
      for (final t in stamps) {
        lines.add(LyricLine(time: t, text: text));
      }
    }
    return lines..sort((a, b) => a.time.compareTo(b.time));
  }

  /// 根據播放位置找到當前行（二分搜尋）。
  static int currentLine(List<LyricLine> lines, Duration position) {
    if (lines.isEmpty) return 0;
    var lo = 0, hi = lines.length - 1, ans = 0;
    while (lo <= hi) {
      final mid = (lo + hi) ~/ 2;
      if (lines[mid].time <= position) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return ans;
  }
}

/// 歌詞結果。
class LyricsResult {
  final String artist;
  final String track;
  final String album;
  final String? syncedLyrics;
  final String? plainLyrics;
  final int durationSec;

  const LyricsResult({
    required this.artist,
    required this.track,
    required this.album,
    this.syncedLyrics,
    this.plainLyrics,
    required this.durationSec,
  });

  bool get hasSynced => syncedLyrics != null && syncedLyrics!.isNotEmpty;
  bool get hasPlain => plainLyrics != null && plainLyrics!.isNotEmpty;
  bool get hasAny => hasSynced || hasPlain;
}

/// 歌詞搜尋結果。
class LyricsSearchResult {
  final String artist;
  final String track;
  final String album;
  final int durationSec;
  final bool hasSynced;

  const LyricsSearchResult({
    required this.artist,
    required this.track,
    required this.album,
    required this.durationSec,
    this.hasSynced = false,
  });
}

/// LRC 解析後的單行歌詞。
class LyricLine {
  final Duration time;
  final String text;

  const LyricLine({required this.time, required this.text});
}
