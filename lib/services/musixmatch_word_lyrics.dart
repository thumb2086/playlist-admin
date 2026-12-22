import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'config_service.dart';
import 'fs_paths.dart';

/// 逐字歌詞（Spotube 新版 word-sync 同款能力）：Musixmatch richsync。
/// 流程＝公開桌面 API 慣例：token.get（自動續期，拒收 UpgradeOnly）→
/// matcher.track.get（時長護欄）→ track.richsync.get → JSON 逐字陣列。
/// 來源參考：spotiflac-better-lyrics（public desktop-app API 慣例）。
///
/// ⚠️ 2026-12-22 實測（curl 全流程）：公開無登入流程已被伺服器端閘門化——
/// token.get 回 56 個 0 的 placeholder、matcher/richsync 端點 404
/// endpoint not found。本供應商因此目前恆為靜默失敗（回 null，行級歌詞不受影響）；
/// 保留程式以備：真桌面 App session token 或其他逐字來源核准後接入。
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

class MusixmatchWordLyrics {
  MusixmatchWordLyrics._();
  static final instance = MusixmatchWordLyrics._();

  static const _base = 'https://apic-desktop.musixmatch.com/ws/1.1/';
  static const _appId = 'web-desktop-app-v1.0';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36';

  String? _token;
  final Map<String, List<MxLine>> _mem = {}; // key: norm(title)\u0000artist
  bool _loadedTokenFile = false;

  String _norm(String s) =>
      s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  String _key(String title, String artist) =>
      '${_norm(title)}\u0000${_norm(artist)}';

  File get _tokenFile => File(joinPath(
      ConfigService.instance.config.cachePath, 'mxm_token.txt'));

  File _cacheFile(String key) => File(joinPath(joinPath(
      ConfigService.instance.config.cachePath,
      'word_lyrics'),
      '${key.replaceAll(RegExp(r'[^\w]+'), '_')}.json'));

  void _loadToken() {
    if (_loadedTokenFile) return;
    _loadedTokenFile = true;
    try {
      final f = _tokenFile;
      if (f.existsSync()) {
        final t = f.readAsStringSync().trim();
        if (t.isNotEmpty && !t.contains('UpgradeOnly')) _token = t;
      }
    } catch (_) {}
  }

  Future<void> _saveToken(String t) async {
    try {
      final f = _tokenFile;
      await f.parent.create(recursive: true);
      await f.writeAsString(t, flush: true);
    } catch (_) {}
  }

  Future<String?> _getToken({bool forceNew = false}) async {
    if (!forceNew) {
      if (_token != null) return _token;
      _loadToken();
      if (_token != null) return _token;
    }
    try {
      final resp = await http
          .get(Uri.parse('${_base}token.get?app_id=$_appId'),
              headers: const {'User-Agent': _ua})
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return null;
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      final header = json['message']['header'] as Map<String, dynamic>;
      if (header['status_code'] != 200) return null;
      final token = json['message']['body']['user_token'] as String?;
      if (token == null || token.isEmpty || token.contains('UpgradeOnly')) {
        return null;
      }
      _token = token;
      await _saveToken(token);
      return token;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> _call(String pathAndQuery,
      {bool retried = false}) async {
    final token = await _getToken(forceNew: retried);
    if (token == null) return null;
    try {
      final resp = await http
          .get(
              Uri.parse(
                  '$_base$pathAndQuery&app_id=$_appId&usertoken=$token'),
              headers: const {'User-Agent': _ua})
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) return null;
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      final header = json['message']['header'] as Map<String, dynamic>;
      final status = header['status_code'] as int? ?? 0;
      if (status == 401 && !retried) {
        _token = null;
        return _call(pathAndQuery, retried: true);
      }
      if (status != 200) return null;
      return json['message']['body'] as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// 抓逐字歌詞；找不到／被擋／時長不符 → null（呼叫端退回行級歌詞）。
  /// [durationSec] 用於錯配防護（±5 秒）。
  Future<List<MxLine>?> fetch(
      {required String title,
      required String artist,
      required int durationSec}) async {
    final key = _key(title, artist);
    final mem = _mem[key];
    if (mem != null) return mem;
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
    if (title.trim().isEmpty) return null;

    final qTrack = Uri.encodeComponent(title.trim());
    final qArtist = Uri.encodeComponent(artist.trim());
    final match = await _call('matcher.track.get?q_track=$qTrack'
        '${artist.trim().isEmpty ? '' : '&q_artist=$qArtist'}');
    final track = match?['track'] as Map<String, dynamic>?;
    if (track == null) return null;
    final trackLen = (track['track_length'] as num?)?.toInt() ?? 0;
    if (trackLen > 0 &&
        durationSec > 0 &&
        (trackLen - durationSec).abs() > 5) {
      return null; // 時長護欄：錯配防護（寧可沒有逐字，不給錯歌）
    }
    if (track['has_richsync'] != true) return null;
    final trackId = track['track_id']?.toString() ?? '';
    if (trackId.isEmpty) return null;

    final rsBody = await _call('track.richsync.get?track_id=$trackId');
    final rich = rsBody?['richsync']?['richsync_body'];
    if (rich is! String || rich.isEmpty) return null;
    final lines = _parseRichsync(rich);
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

  /// richsync JSON：[{ts, te, x, l: [{c, o}]}]（秒；o = chunk 位移秒）。
  List<MxLine>? _parseRichsync(String body) {
    try {
      final rich = jsonDecode(body) as List<dynamic>;
      final lines = <MxLine>[];
      for (final e in rich) {
        if (e is! Map<String, dynamic>) continue;
        final ts = (e['ts'] as num?)?.toDouble();
        if (ts == null) continue;
        final te = (e['te'] as num?)?.toDouble() ?? ts + 5.0;
        final chunks = e['l'] as List<dynamic>?;
        final words = <MxWord>[];
        final buf = StringBuffer();
        if (chunks != null) {
          for (final ch in chunks) {
            if (ch is! Map<String, dynamic>) continue;
            final c = ch['c'] as String? ?? '';
            final o = (ch['o'] as num?)?.toDouble() ?? 0.0;
            buf.write(c);
            if (c.trim().isNotEmpty) {
              words.add(MxWord(((ts + o) * 1000).round(), c));
            }
          }
        }
        final text = (e['x'] as String? ?? buf.toString()).trim();
        if (text.isEmpty) continue;
        lines.add(MxLine((ts * 1000).round(), (te * 1000).round(), text,
            words.isEmpty ? [MxWord((ts * 1000).round(), text)] : words));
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
}
