import 'dart:convert';
import 'package:http/http.dart' as http;

import '../../services/config_service.dart';
import '../../services/lyrics_service.dart';
import '../../version.dart';

abstract class LyricsProvider {
  String get id;
  String get displayName;
  bool get enabled;
  int get priority;
  Future<LyricsResult?> fetch(String artist, String track,
      {String? album, int? durationSec, bool interactive = false});
}

class LrclibLyricsProvider implements LyricsProvider {
  LrclibLyricsProvider({this.priority = 10});

  @override
  String get id => 'lrclib';

  @override
  String get displayName => 'LRCLib.net';

  // 來源管理（設定頁／CLI sources）可停用：停用後鏈上直接跳過。
  @override
  bool get enabled =>
      !ConfigService.instance.config.disabledSources.contains(id);

  @override
  final int priority;

  static const int _maxAttempts = 3;

  /// 全域冷卻：lrclib 回 429 時，所有 provider 呼叫都先等到這個時間點。
  /// 沒有這個，5520 個檔案會把 429 打得更兇（實測：一次 pipeline 之後
  /// 連單純的 curl 都吃 429），而且看起來像「卡住」但其實每檔都在失敗。
  static DateTime? _blockedUntil;

  /// 外部（例如 search 回 429）要標記冷卻時用這個。
  static void markBlocked(int seconds) {
    _blockedUntil = DateTime.now().add(Duration(seconds: seconds));
  }

  static bool get isBlocked {
    final b = _blockedUntil;
    return b != null && DateTime.now().isBefore(b);
  }

  static DateTime? get blockedUntil => _blockedUntil;

  static int? retryAfterSec(http.Response resp) {
    final v = resp.headers['retry-after'];
    if (v == null || v.isEmpty) return null;
    final n = int.tryParse(v.trim());
    if (n != null) return n;
    final t = DateTime.tryParse(v.trim());
    if (t != null) return t.difference(DateTime.now()).inSeconds;
    return null;
  }

  /// 查詢用歌手變體：完整名 -> feat. 之前的部分 -> 第一個歌手。
  /// LRCLib 目錄多以主歌手登錄（Spotube 插件也只送第一位歌手），
  /// 完整名落空時用變體再查一次。
  static List<String> artistVariants(String artist) {
    final out = <String>[];
    void add(String s) {
      final t = s.trim();
      if (t.isNotEmpty && !out.contains(t)) out.add(t);
    }

    add(artist);
    var main = artist.trim();
    final feat = RegExp(r'\b(feat|ft)\b', caseSensitive: false).firstMatch(main);
    if (feat != null) main = main.substring(0, feat.start).trim();
    add(main);
    add(main.split(RegExp(r'[,&]')).first);
    return out;
  }

  @override
  Future<LyricsResult?> fetch(String artist, String track,
      {String? album, int? durationSec, bool interactive = false}) async {
    // 全域 429 冷卻中就不打，直接放棄這一筆（讓上層繼續下一個檔案）
    final blocked = _blockedUntil;
    if (blocked != null && DateTime.now().isBefore(blocked)) return null;

    // 參數放寬策略：LRCLib /api/get 要求所有給的參數都吻合才回 200，
    // 專輯名或時長差一點就整筆落空。所以依嚴格程度依序放寬：
    // 完整參數 -> 去掉時長 -> 只留歌手+歌名；歌手同時試完整名與主歌手變體。
    final hasAlbum = album != null && album.isNotEmpty;
    final hasDur = durationSec != null && durationSec > 0;
    final paramSets = <Map<String, String>>[];
    void addParams(String a, bool useAlbum, bool useDur) {
      final m = <String, String>{'artist_name': a, 'track_name': track};
      if (useAlbum) m['album_name'] = album!;
      if (useDur) m['duration'] = '$durationSec';
      final key = m.entries.map((e) => '${e.key}=${e.value}').join('|');
      final exists = paramSets.any((e) =>
          e.entries.map((x) => '${x.key}=${x.value}').join('|') == key);
      if (!exists) paramSets.add(m);
    }

    final levels = <(bool, bool)>[
      (hasAlbum, hasDur),
      if (hasDur) (hasAlbum, false),
      if (hasAlbum || hasDur) (false, false),
    ];
    for (final (useAlbum, useDur) in levels) {
      for (final a in artistVariants(artist)) {
        addParams(a, useAlbum, useDur);
      }
    }

    // 互動路徑（歌詞頁/預取）不做 503 長退避：打一發就交棒下一個來源，
    // 批次路徑才用完整的 2/4/8 秒退避（只退避第一組參數，避免整批被 503 拖住）。
    final firstAttempts = interactive ? 0 : _maxAttempts;
    for (var pi = 0; pi < paramSets.length; pi++) {
      final params = paramSets[pi];
      final maxAttempts = pi == 0 ? firstAttempts : 0;
      for (int attempt = 0; attempt <= maxAttempts; attempt++) {
        try {
          final uri = Uri.https('lrclib.net', '/api/get', params);
          final resp = await http
              .get(uri, headers: {'User-Agent': 'playlist-admin/$appVersion'})
              .timeout(Duration(seconds: interactive ? 8 : 15));

          if (resp.statusCode == 200) {
            final data = jsonDecode(resp.body);
            return LyricsResult(
              artist: data['artistName'] as String? ?? artist,
              track: data['trackName'] as String? ?? track,
              album: data['albumName'] as String? ?? album ?? '',
              syncedLyrics: data['syncedLyrics'] as String?,
              plainLyrics: data['plainLyrics'] as String?,
              // LRCLib 的 duration 是浮點數（292.0），`as int?` 會拋例外被吞掉整筆回 null
              durationSec:
                  (data['duration'] as num?)?.toInt() ?? durationSec ?? 0,
            );
          } else if (resp.statusCode == 429) {
            // 被限流：撐住全域冷卻（預設 60s，尊重 Retry-After），別再硬打
            final wait = retryAfterSec(resp) ?? 60;
            _blockedUntil = DateTime.now().add(Duration(seconds: wait));
            return null;
          } else if (resp.statusCode == 503) {
            if (attempt < maxAttempts) {
              await Future.delayed(Duration(seconds: 2 * (1 << attempt)));
              continue;
            }
            break;
          } else {
            break;
          }
        } catch (_) {
          // 單一參數組例外（逾時/連線）只跳過這一組，繼續試下一組參數，
          // 不要整段回 null（舊寫法讓第一組逾時就整首歌詞放棄）。
          continue;
        }
      }
    }
    return null;
  }
}
