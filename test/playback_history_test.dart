// R13 playback_history：
// - 寫入段序：兩條記錄路徑（playback_sources 切分／loadLocalItems 重組）
//   record 後皆「曲名先、歌手後」（temp basePath，不碰真實資料）
// - 檔案格式：R13 新格式 {"_repaired": n, "entries": [...]}、
//   舊版純陣列照讀、saveNow 落檔帶版號
// - 一次修復 repairOnce：只互換「反向組合才對得上」的髒筆、
//   串流／artist 空／已正確筆不動、改寫前 .bak-<日期> 備份一次、
//   版號防重跑（同實例與重啟新實例皆冪等）、空音樂庫不動不寫版號
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/services/config_service.dart';
import 'package:playlist_admin/services/fs_paths.dart';
import 'package:playlist_admin/services/playback_history.dart';
import 'package:playlist_admin/services/playback_sources.dart';
import 'package:playlist_admin/services/playlist_parser.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('pa_history_');
    ConfigService.instance.config = AppConfig(basePath: tmp.path);
    PlaybackHistory.resetForTest();
  });

  tearDown(() async {
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  /// 歷史檔路徑（閉包取 tmp，全檔統一用它）。
  String histPath() => joinPath(
      joinPath(tmp.path, 'cache'), 'playback_history.json');

  /// 假音樂庫（修復判斷的權威 stem 來源；使用者實機同款新結構）。
  void seedLibrary(List<String> fileNames) {
    final musicDir =
        Directory(joinPath(joinPath(tmp.path, 'library'), 'tracks'))
          ..createSync(recursive: true);
    for (final n in fileNames) {
      File(joinPath(musicDir.path, n)).writeAsStringSync('x');
    }
  }

  group('寫入段序（兩條記錄路徑皆曲名先）', () {
    test('路徑A：playback_sources 由檔名 stem 切分（佇列推進／playFile）', () {
      const file = r'C:\M\晴天 - 周杰倫.mp3';
      final hist = PlaybackHistory.instance;
      hist.record(
        PlaybackSources.titleFromPath(file),
        PlaybackSources.artistFromPath(file),
        const Duration(minutes: 3),
      );
      expect(hist.entries.single.title, '晴天');
      expect(hist.entries.single.artist, '周杰倫');
    });

    test('路徑B：loadLocalItems 重組（本機歌單 → PlaylistItem name/artist）', () {
      File(joinPath(tmp.path, 'pl.m3u8'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
            '#EXTM3U\n#EXTINF:-1,告白氣球 - 周杰倫\n../x/告白氣球 - 周杰倫.mp3\n',
            encoding: utf8);
      final items = PlaylistParser.loadLocalItems(tmp.path, 'pl');
      final hist = PlaybackHistory.instance;
      hist.record(items.first.name, items.first.artist,
          const Duration(minutes: 3));
      expect(hist.entries.single.title, '告白氣球');
      expect(hist.entries.single.artist, '周杰倫');
    });

    test('saveNow 落檔：新格式帶 _repaired 版號與 entries（曲名先）', () {
      final hist = PlaybackHistory.instance;
      hist.record('晴天', '周杰倫', const Duration(minutes: 3));
      hist.saveNow();
      final j =
          jsonDecode(File(histPath()).readAsStringSync()) as Map<String, dynamic>;
      expect(j['_repaired'], 0); // 未跑修復前版號為 0
      final es = j['entries'] as List<dynamic>;
      expect(es.single['title'], '晴天');
      expect(es.single['artist'], '周杰倫');
    });

    test('load：舊版純陣列格式照讀（_repaired 視為 0）', () {
      Directory(joinPath(tmp.path, 'cache')).createSync(recursive: true);
      File(histPath()).writeAsStringSync(jsonEncode([
        {'title': '晴天', 'artist': '周杰倫', 'durationMs': 1,
            'playedAt': '2026-12-01T00:00:00'},
      ]), encoding: utf8);
      final hist = PlaybackHistory.instance;
      expect(hist.entries.single.title, '晴天');
      expect(hist.entries.single.artist, '周杰倫');
    });
  });

  group('swapIfReversed（單筆判修純函式）', () {
    final stems = {'晴天 - 周杰倫', '告白氣球 - 周杰倫'};
    PlaybackEntry e(String t, String a) => PlaybackEntry(
        title: t, artist: a, durationMs: 1, playedAt: DateTime(2026));

    test('反向組合才命中 → 互換', () {
      final alt = PlaybackHistory.swapIfReversed(e('周杰倫', '告白氣球'), stems);
      expect(alt, isNotNull);
      expect(alt!.title, '告白氣球');
      expect(alt.artist, '周杰倫');
      // durationMs/playedAt 原樣保留。
      expect(alt.durationMs, 1);
    });

    test('正向命中／兩向皆無／空欄 → 不動', () {
      expect(PlaybackHistory.swapIfReversed(e('晴天', '周杰倫'), stems), isNull);
      expect(
          PlaybackHistory.swapIfReversed(e('不存在', '某某'), stems), isNull);
      expect(PlaybackHistory.swapIfReversed(e('逆光', ''), stems), isNull);
      expect(PlaybackHistory.swapIfReversed(e('', '周杰倫'), stems), isNull);
    });

    test('兩向都命中（歧義 stem）→ 正向優先，不互換', () {
      final both = {'a - b', 'b - a'};
      expect(PlaybackHistory.swapIfReversed(e('a', 'b'), both), isNull);
      expect(PlaybackHistory.swapIfReversed(e('b', 'a'), both), isNull);
    });

    test('NBSP／大小寫／空白正規化後仍命中（互換保留原始欄值）', () {
      final alt =
          PlaybackHistory.swapIfReversed(e('周杰倫 ', '晴天\u00a0'), stems);
      expect(alt, isNotNull); // '周杰倫 - 晴天' 正規化後命中 '晴天 - 周杰倫'
      // 互換搬「原始欄值」——正規化只用於比對，不清洗資料
      //（NBSP 留給下游消費端自行正規化，與 smartPlayCounts 同規則）。
      expect(alt!.title, '晴天\u00a0');
      expect(alt.artist, '周杰倫 ');
    });
  });

  group('repairOnce（一次修復：冪等＋備份＋版號）', () {
    test('互換髒筆、串流不動、備份一次、同實例重跑冪等', () async {
      seedLibrary(['晴天 - 周杰倫.mp3', '告白氣球 - 周杰倫.mp3']);
      final legacy = jsonEncode([
        // ① 已正確（曲名先）
        {'title': '晴天', 'artist': '周杰倫', 'durationMs': 1,
            'playedAt': '2026-12-01T00:00:00'},
        // ② 反向（歌手先）→ 互換救回
        {'title': '周杰倫', 'artist': '告白氣球', 'durationMs': 2,
            'playedAt': '2026-12-02T00:00:00'},
        // ③ 串流記錄（兩向皆無）→ 不動
        {'title': '不存在', 'artist': '某某', 'durationMs': 3,
            'playedAt': '2026-12-03T00:00:00'},
        // ④ artist 空（舊串流筆）→ 不動
        {'title': '逆光', 'artist': '', 'durationMs': 4,
            'playedAt': '2026-12-04T00:00:00'},
      ]);
      Directory(joinPath(tmp.path, 'cache')).createSync(recursive: true);
      File(histPath()).writeAsStringSync(legacy, encoding: utf8);

      final hist = PlaybackHistory.instance;
      expect(await hist.repairOnce(), 1); // 只互換 ②

      // 檔案：新格式＋版號＋僅 ② 被互換。
      final j =
          jsonDecode(File(histPath()).readAsStringSync()) as Map<String, dynamic>;
      expect(j['_repaired'], kHistoryRepairVersion);
      final es = j['entries'] as List<dynamic>;
      expect((es[0] as Map)['title'], '晴天');
      expect((es[1] as Map)['title'], '告白氣球');
      expect((es[1] as Map)['artist'], '周杰倫');
      expect((es[1] as Map)['durationMs'], 2);
      expect((es[2] as Map)['title'], '不存在');
      expect((es[3] as Map)['title'], '逆光');

      // 備份：同資料夾、帶日期、恰一份、內容＝修復前原檔。
      final cacheDir = Directory(joinPath(tmp.path, 'cache'));
      final baks = cacheDir
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .where((n) => n.startsWith('playback_history.json.bak-'))
          .toList();
      expect(baks.length, 1);
      expect(File(joinPath(cacheDir.path, baks.single)).readAsStringSync(),
          legacy);

      // 記憶體同步為修復後形狀。
      expect(hist.entries.length, 4);
      expect(hist.entries[1].title, '告白氣球');
      expect(hist.entries[1].artist, '周杰倫');

      // 同實例重跑：版號防重跑（0 筆、檔案不再變）。
      final before = File(histPath()).readAsStringSync();
      expect(await hist.repairOnce(), 0);
      expect(File(histPath()).readAsStringSync(), before);
      expect(
          Directory(joinPath(tmp.path, 'cache'))
              .listSync()
              .whereType<File>()
              .where((f) =>
                  f.uri.pathSegments.last
                      .startsWith('playback_history.json.bak-'))
              .length,
          1);
    });

    test('重啟（新實例）：_repaired 版號直接跳過、不掃不寫', () async {
      seedLibrary(['晴天 - 周杰倫.mp3']);
      Directory(joinPath(tmp.path, 'cache')).createSync(recursive: true);
      final repaired = jsonEncode({
        '_repaired': kHistoryRepairVersion,
        'entries': [
          {'title': '晴天', 'artist': '周杰倫', 'durationMs': 1,
              'playedAt': '2026-12-01T00:00:00'},
        ],
      });
      File(histPath()).writeAsStringSync(repaired, encoding: utf8);

      final hist = PlaybackHistory.instance;
      expect(hist.entries.single.title, '晴天'); // load 讀到版號
      expect(await hist.repairOnce(), 0);
      expect(File(histPath()).readAsStringSync(), repaired); // 原封不動
    });

    test('音樂庫無檔：不修、不備份、不寫版號（下次啟動再試）', () async {
      final legacy = jsonEncode([
        {'title': '周杰倫', 'artist': '晴天', 'durationMs': 1,
            'playedAt': '2026-12-01T00:00:00'},
      ]);
      Directory(joinPath(tmp.path, 'cache')).createSync(recursive: true);
      File(histPath()).writeAsStringSync(legacy, encoding: utf8);

      final hist = PlaybackHistory.instance;
      expect(await hist.repairOnce(), 0);
      expect(File(histPath()).readAsStringSync(), legacy); // 原封不動
      // 目錄裡只有歷史檔本身，沒有 .bak 備份。
      expect(
          Directory(joinPath(tmp.path, 'cache'))
              .listSync()
              .whereType<File>()
              .where((f) => f.uri.pathSegments.last
                  .startsWith('playback_history.json.bak-'))
              .isEmpty,
          true);
    });

    test('無歷史檔：直接標版號，之後 record 落檔即帶版號', () async {
      seedLibrary(['晴天 - 周杰倫.mp3']);
      final hist = PlaybackHistory.instance;
      expect(await hist.repairOnce(), 0);
      hist.record('晴天', '周杰倫', const Duration(minutes: 3));
      hist.saveNow();
      final j =
          jsonDecode(File(histPath()).readAsStringSync()) as Map<String, dynamic>;
      expect(j['_repaired'], kHistoryRepairVersion);
      expect((j['entries'] as List).single['title'], '晴天');
    });
  });
}
