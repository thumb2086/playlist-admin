import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:yaml/yaml.dart';

import 'config_service.dart';
import 'fs_paths.dart';

/// 逐字歌詞（word-level 時間軸，卡拉 OK 顯示用）。
class MxWord {
  final int startMs;
  final String text;
  const MxWord(this.startMs, this.text);
}

class MxLine {
  final int startMs;
  final int endMs;
  final String text;
  final List<MxWord> words;
  const MxLine(this.startMs, this.endMs, this.text, this.words);
}

/// 逐字歌詞來源鏈（2026-12 實測調研，見 .thumb-work/wordlyrics_research/REPORT.md）：
/// 1. **LRCLIB lyricsfile**——主來源：/api/get 回 `hasWordSync` + `lyricsfile`
///    （YAML，每字毫秒 start_ms/end_ms；2026-10 起大量 backfill，與 Apple
///    官方 TTML 毫秒級一致）。免 key、免註冊。
/// 2. **Better Lyrics API**——快取歌免 key：`{"ttml": "..."}`（Apple 式 TTML
///    Word timing）。cache miss 回 401（key 目前不發）→ 靜默跳過。
/// 3. **Unison**（Better Lyrics 社群庫）——`data.lyrics` 同款 TTML；免 key，
///    授權限個人／開源專案（本 App 符合），社群庫有 confidence 標示。
///
/// 全鏈結果落磁碟快取（cache/word_lyrics/），同曲只查一次。
class WordLyricsService {
  WordLyricsService._();
  static final instance = WordLyricsService._();

  final Map<String, List<MxLine>> _mem = {}; // key: norm(title)\u0000artist

  String _norm(String s) =>
      s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  String _key(String title, String artist) =>
      '${_norm(title)}\u0000${_norm(artist)}';

  File _cacheFile(String key) => File(joinPath(joinPath(
      ConfigService.instance.config.cachePath,
      'word_lyrics'),
      '${key.replaceAll(RegExp(r'[^\w]+'), '_')}.json'));

  static const _ua = 'playlist-admin/word-lyrics';

  /// 抓逐字歌詞；全鏈找不到 → null（呼叫端退回行級歌詞）。
  /// [durationSec] 用於 LRCLIB 精確查詢與錯配防護。
  Future<List<MxLine>?> fetch(
      {required String title,
      required String artist,
      String? album,
      required int durationSec}) async {
    final key = _key(title, artist);
    final mem = _mem[key];
    if (mem != null) return mem;
    if (title.trim().isEmpty) return null;
    try {
      final cf = _cacheFile(key);
      if (cf.existsSync()) {
        final lines = _decodeCache(cf.readAsStringSync());
        if (lines != null) {
          _mem[key] = lines;
          return lines;
        }
      }
    } catch (_) {}

    List<MxLine>? lines;
    lines = await _fromLrclib(title, artist, album, durationSec) ??
        await _fromBetterLyrics(title, artist, album, durationSec) ??
        await _fromUnison(title, artist);
    if (lines == null || lines.isEmpty) return null;
    _mem[key] = lines;
    try {
      final cf = _cacheFile(key);
      await cf.parent.create(recursive: true);
      await cf.writeAsString(jsonEncode({
        'title': title,
        'artist': artist,
        'lines': lines
            .map((l) => {
                  's': l.startMs,
                  'e': l.endMs,
                  't': l.text,
                  'w': l.words.map((w) => [w.startMs, w.text]).toList(),
                })
            .toList(),
      }), flush: true);
    } catch (_) {}
    return lines;
  }

  // ---------- 1. LRCLIB lyricsfile ----------

  Future<List<MxLine>?> _fromLrclib(
      String title, String artist, String? album, int durationSec) async {
    try {
      final params = <String, String>{
        'artist_name': artist.trim(),
        'track_name': title.trim(),
      };
      if (album != null && album.isNotEmpty) params['album_name'] = album;
      if (durationSec > 0) params['duration'] = '$durationSec';
      final resp = await http
          .get(Uri.https('lrclib.net', '/api/get', params),
              headers: const {'User-Agent': _ua})
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return null;
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      if (json['hasWordSync'] != true) return null;
      final y = json['lyricsfile'];
      if (y is! String || y.isEmpty) return null;
      return parseLrclibYaml(y);
    } catch (_) {
      return null;
    }
  }

  /// lyricsfile YAML（version 1.0）：lines[].{text,start_ms,end_ms,words[]}.
  /// 沒有 words[] 的行（純間奏）保留行級起訖、words 退化為整行一個 word。
  /// 公開給測試（真實樣本 fixture 回歸）。
  List<MxLine>? parseLrclibYaml(String body) {
    try {
      final doc = loadYaml(body);
      final rawLines = doc['lines'];
      if (rawLines is! List) return null;
      final lines = <MxLine>[];
      for (final e in rawLines) {
        if (e is! Map) continue;
        final text = (e['text'] ?? '').toString().trim();
        final startMs = (e['start_ms'] as num?)?.toInt() ?? 0;
        var endMs = (e['end_ms'] as num?)?.toInt() ?? startMs + 5000;
        if (text.isEmpty) continue;
        final words = <MxWord>[];
        final rawWords = e['words'];
        if (rawWords is List) {
          for (final w in rawWords) {
            if (w is! Map) continue;
            final wt = (w['text'] ?? '').toString();
            if (wt.trim().isEmpty) continue;
            words.add(MxWord((w['start_ms'] as num?)?.toInt() ?? startMs, wt));
          }
        }
        if (endMs <= startMs) endMs = startMs + 5000;
        lines.add(MxLine(startMs, endMs, text,
            words.isEmpty ? [MxWord(startMs, text)] : words));
      }
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].endMs <= lines[i].startMs) {
          lines[i] = MxLine(
              lines[i].startMs,
              i + 1 < lines.length
                  ? lines[i + 1].startMs
                  : lines[i].startMs + 5000,
              lines[i].text,
              lines[i].words);
        }
      }
      return lines.isEmpty ? null : lines;
    } catch (_) {
      return null;
    }
  }

  // ---------- 2/3. TTML（Better Lyrics／Unison 共用解析） ----------

  Future<List<MxLine>?> _fromBetterLyrics(
      String title, String artist, String? album, int durationSec) async {
    try {
      final q = <String, String>{'s': title.trim(), 'a': artist.trim()};
      if (album != null && album.isNotEmpty) q['al'] = album;
      if (durationSec > 0) q['d'] = '$durationSec';
      final resp = await http
          .get(Uri.https('api.betterlyrics.org', '/getLyrics', q),
              headers: const {'User-Agent': _ua})
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return null;
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      final ttml = json['ttml'];
      if (ttml is! String || ttml.isEmpty) return null;
      return parseTtml(ttml);
    } catch (_) {
      return null;
    }
  }

  Future<List<MxLine>?> _fromUnison(String title, String artist) async {
    try {
      final q = <String, String>{'song': title.trim(), 'artist': artist.trim()};
      final resp = await http
          .get(Uri.https('unison.betterlyrics.org', '/lyrics', q),
              headers: const {'User-Agent': _ua})
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return null;
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      if (json['success'] != true) return null;
      final data = json['data'];
      if (data is! Map) return null;
      final ttml = data['lyrics'];
      if (ttml is! String || ttml.isEmpty) return null;
      return parseTtml(ttml);
    } catch (_) {
      return null;
    }
  }

  /// Apple 式 TTML：`<p begin="27.395" end="28.960">` 內含
  /// `<span begin="27.395" end="27.549">I</span>`（時間為秒）。
  /// 沒有 span 的行退化為整行一個 word。公開給測試（真實樣本 fixture 回歸）。
  List<MxLine>? parseTtml(String ttml) {
    try {
      final lines = <MxLine>[];
      final pRe = RegExp(r'<p\b([^>]*)>(.*?)</p>', dotAll: true);
      final beginRe = RegExp(r'begin="([\d.:]+)"');
      final endRe = RegExp(r'end="([\d.:]+)"');
      final spanRe = RegExp(r'<span\b[^>]*begin="([\d.:]+)"[^>]*>(.*?)</span>',
          dotAll: true);
      final tagRe = RegExp(r'<[^>]+>');
      for (final m in pRe.allMatches(ttml)) {
        final attrs = m.group(1) ?? '';
        final b = beginRe.firstMatch(attrs)?.group(1);
        if (b == null) continue;
        final startMs = _ttmlTimeToMs(b);
        final e = endRe.firstMatch(attrs)?.group(1);
        final endMs = e != null ? _ttmlTimeToMs(e) : startMs + 5000;
        final inner = m.group(2) ?? '';
        final words = <MxWord>[];
        final buf = StringBuffer();
        for (final sm in spanRe.allMatches(inner)) {
          final wStart = _ttmlTimeToMs(sm.group(1)!);
          final wText =
              sm.group(2)!.replaceAll(tagRe, '').replaceAll('&amp;', '&');
          buf.write(wText);
          if (wText.trim().isNotEmpty) {
            words.add(MxWord(wStart, wText));
          } else {
            buf.write(' ');
          }
        }
        final text =
            (inner.replaceAll(tagRe, '').replaceAll('&amp;', '&')).trim();
        if (text.isEmpty) continue;
        lines.add(MxLine(startMs, endMs, text,
            words.isEmpty ? [MxWord(startMs, text)] : words));
      }
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].endMs <= lines[i].startMs) {
          lines[i] = MxLine(
              lines[i].startMs,
              i + 1 < lines.length
                  ? lines[i + 1].startMs
                  : lines[i].startMs + 5000,
              lines[i].text,
              lines[i].words);
        }
      }
      return lines.isEmpty ? null : lines;
    } catch (_) {
      return null;
    }
  }

  /// TTML 時間碼：`27.395`（秒）或 `1:02.500`／`0:01:02.500`。
  int _ttmlTimeToMs(String v) {
    final t = v.trim();
    if (!t.contains(':')) {
      final sec = double.tryParse(t) ?? 0.0;
      return (sec * 1000).round();
    }
    final parts = t.split(':');
    var sec = 0.0;
    for (final p in parts) {
      sec = sec * 60 + (double.tryParse(p) ?? 0.0);
    }
    return (sec * 1000).round();
  }

  List<MxLine>? _decodeCache(String raw) {
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final rawLines = data['lines'] as List<dynamic>;
      final lines = rawLines.map((l) {
        final m = l as Map<String, dynamic>;
        return MxLine(
          (m['s'] as num).toInt(),
          (m['e'] as num).toInt(),
          m['t'] as String? ?? '',
          (m['w'] as List<dynamic>)
              .map((w) => MxWord((w[0] as num).toInt(), w[1] as String))
              .toList(),
        );
      }).toList();
      return lines.isEmpty ? null : lines;
    } catch (_) {
      return null;
    }
  }
}
