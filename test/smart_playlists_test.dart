// R7 智慧歌單測試：evaluate 各來源與過濾截斷、m3u8 格式、規則 json round-trip、
// 暫存目錄端到端（假 music 檔＋假 history/favorites → 生成 → parseTrackNames 讀回）。
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/services/config_service.dart';
import 'package:playlist_admin/services/fs_paths.dart';
import 'package:playlist_admin/services/playback_history.dart';
import 'package:playlist_admin/services/playlist_parser.dart';
import 'package:playlist_admin/services/smart_playlists.dart';

SmartPlaylistSpec spec(String source, {String? artistFilter, int? limit}) =>
    SmartPlaylistSpec.create(
        name: '測試', source: source, artistFilter: artistFilter, limit: limit);

void main() {
  // ─────────────────────────── 純函式：evaluateSmartPlaylist ───────────────────────────

  group('evaluateSmartPlaylist', () {
    // 磁碟真實 stem（本庫慣例「曲名 - 歌手」：歌手在末段）。
    final stems = ['晴天 - 周杰倫', '告白氣球 - 周杰倫', 'Lion - 告五人', 'SUN - 告五人'];

    test('常播：次數降序、0 分不入、同分 stem 字母序（可重現）', () {
      final counts = {
        '晴天 - 周杰倫': 3,
        '告白氣球 - 周杰倫': 5,
        'Lion - 告五人': 3, // 與晴天同分 → 字母序在前（'lion' < '晴天'）
        'SUN - 告五人': 0, // 0 次不入
      };
      final out =
          evaluateSmartPlaylist(spec('常播'), stems, counts, <String>{});
      expect(out, ['告白氣球 - 周杰倫', 'Lion - 告五人', '晴天 - 周杰倫']);
    });

    test('常播：playCounts 吃小寫鍵（大小寫不敏感查表）', () {
      final out = evaluateSmartPlaylist(
          spec('常播'), stems, {'晴天 - 周杰倫'.toLowerCase(): 2}, <String>{});
      expect(out, ['晴天 - 周杰倫']);
    });

    test('最愛：絕對路徑正規化集合交集（不分大小寫、去副檔名）', () {
      final favs = {
        // FavoritesService.load() 的形狀：正規化小寫絕對路徑。
        'c:/users/x/music/playlist-admin/library/tracks/晴天 - 周杰倫.mp3',
        'c:/users/x/music/playlist-admin/library/tracks/sun - 告五人.m4a',
        'c:/users/x/music/playlist-admin/library/tracks/本庫沒有的歌 - 某某.mp3',
      };
      final out = evaluateSmartPlaylist(spec('最愛'), stems, <String, int>{}, favs);
      expect(out.toSet(), {'晴天 - 周杰倫', 'SUN - 告五人'});
    });

    test('隨機：注入 rng 同 seed 同結果、取樣不超過池', () {
      final a = evaluateSmartPlaylist(spec('隨機', limit: 2), stems,
          <String, int>{}, <String>{}, rng: Random(42));
      final b = evaluateSmartPlaylist(spec('隨機', limit: 2), stems,
          <String, int>{}, <String>{}, rng: Random(42));
      expect(a, b);
      expect(a.length, 2);
      expect(stems.toSet().containsAll(a), true);
      // limit > 池 → 全部（洗牌後原集合）
      final c = evaluateSmartPlaylist(
          spec('隨機', limit: 999), stems, <String, int>{}, <String>{});
      expect(c.toSet(), stems.toSet());
    });

    test('artistFilter：全 stem 不分大小寫包含（歌手在末段也命中）', () {
      // 真實慣例歌手在末段：過濾「告五人」應命中其兩首。
      final out = evaluateSmartPlaylist(spec('常播', artistFilter: '告五人'),
          stems, {'Lion - 告五人': 2, '晴天 - 周杰倫': 9}, <String>{});
      expect(out, ['Lion - 告五人']);
      // 不分大小寫。
      final out2 = evaluateSmartPlaylist(spec('常播', artistFilter: 'JAY CHOU'),
          ['晴天 - Jay Chou', 'SUN - 告五人'], {'晴天 - Jay Chou': 1}, <String>{});
      expect(out2, ['晴天 - Jay Chou']);
      // 過濾字不存在 → 空。
      final out3 = evaluateSmartPlaylist(spec('隨機', artistFilter: '某某某某'),
          stems, <String, int>{}, <String>{}, rng: Random(1));
      expect(out3, isEmpty);
    });

    test('limit 截斷（各來源皆截）', () {
      final counts = {
        '晴天 - 周杰倫': 4,
        '告白氣球 - 周杰倫': 3,
        'Lion - 告五人': 2,
        'SUN - 告五人': 1,
      };
      expect(
          evaluateSmartPlaylist(spec('常播', limit: 2), stems, counts, <String>{})
              .length,
          2);
      final favs = stems.map((s) => 'c:/x/$s.mp3').toSet();
      expect(
          evaluateSmartPlaylist(spec('最愛', limit: 3), stems,
              <String, int>{}, favs)
              .length,
          3);
      expect(
          evaluateSmartPlaylist(spec('隨機', limit: 1), stems,
              <String, int>{}, <String>{}, rng: Random(7))
              .length,
          1);
    });

    test('空輸入不爆炸', () {
      expect(evaluateSmartPlaylist(spec('常播'), [], <String, int>{}, <String>{}), isEmpty);
      expect(evaluateSmartPlaylist(spec('最愛'), [], <String, int>{}, {'a/b.mp3'}), isEmpty);
      expect(
          evaluateSmartPlaylist(spec('隨機'), [], <String, int>{}, <String>{},
              rng: Random(1)),
          isEmpty);
      // 有池但資料源空：常播/最愛空、隨機全池。
      expect(
          evaluateSmartPlaylist(spec('常播'), stems, <String, int>{}, <String>{}),
          isEmpty);
      expect(
          evaluateSmartPlaylist(spec('最愛'), stems, <String, int>{}, <String>{}),
          isEmpty);
    });
  });

  // ─────────────────────────── 純函式：m3u8 內容與相對路徑 ───────────────────────────

  test('smartM3u8Content：預設 ../music、逐筆 #EXTINF＋相對路徑、真實 stem', () {
    final text = smartM3u8Content('常聽的', ['晴天 - 周杰倫', 'SUN - 告五人']);
    final lines = text.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    expect(lines.first, '#EXTM3U');
    expect(lines[1], startsWith('# playlist-admin 智慧歌單自動生成：常聽的'));
    expect(text, contains('#EXTINF:-1,晴天 - 周杰倫'));
    expect(text, contains('../music/晴天 - 周杰倫.mp3'));
    expect(text, contains('#EXTINF:-1,SUN - 告五人'));
    expect(text, contains('../music/SUN - 告五人.mp3'));
    // 空清單也有檔頭（非 0-byte，避免誤踩 0-byte 防護）。
    expect(smartM3u8Content('空', []).startsWith('#EXTM3U'), true);
  });

  test('smartM3u8Content：musicRelDir 可換新結構（../tracks）', () {
    final text =
        smartM3u8Content('x', ['A - B'], musicRelDir: '../tracks');
    expect(text, contains('../tracks/A - B.mp3'));
    expect(text, isNot(contains('../music/')));
  });

  test('smartMusicRelDir：新舊結構、反斜線與大小寫差都算對', () {
    // 新結構（使用者實機）：library/playlists ↔ library/tracks
    expect(smartMusicRelDir('C:/b/library/playlists', 'C:/b/library/tracks'),
        '../tracks');
    // 舊結構：playlists ↔ music
    expect(smartMusicRelDir('C:/b/playlists', 'C:/b/music'), '../music');
    // 反斜線＋大小寫不一致（Windows 檔案系統不分大小寫）
    expect(smartMusicRelDir(r'C:\B\library\playlists', r'c:\b\library\tracks'),
        '../tracks');
  });

  // ─────────────────────────── 純函式：歷史 → playCounts ───────────────────────────

  test('smartPlayCounts：三種記錄形狀都對得上（實證自真實歷史分佈）', () {
    final stems = ['晴天 - 周杰倫', '告白氣球 - 周杰倫', 'SUN - 告五人'];
    final entries = [
      // ① loadLocalItems 形狀（title=曲名段、artist=歌手段）→ 直接重組命中
      PlaybackEntry(
          title: '晴天', artist: '周杰倫', durationMs: 1, playedAt: DateTime(2026)),
      // ③ 佇列推進髒資料（artist 欄被塞成第一段）→ 第一段唯一對應
      PlaybackEntry(
          title: '告白氣球',
          artist: '告白氣球',
          durationMs: 1,
          playedAt: DateTime(2026)),
      // ② 舊慣例反序（title=歌手段、artist=曲名段）→ 反向重組備援
      PlaybackEntry(
          title: '告五人', artist: 'SUN', durationMs: 1, playedAt: DateTime(2026)),
      // NBSP（\u00a0）污染歌手欄 → 正規化後仍 ① 命中
      PlaybackEntry(
          title: 'SUN',
          artist: '告五人\u00a0',
          durationMs: 1,
          playedAt: DateTime(2026)),
      // 本庫沒有的歌（串流播放）→ 不計
      PlaybackEntry(
          title: '不存在', artist: '某某', durationMs: 1, playedAt: DateTime(2026)),
    ];
    final counts = smartPlayCounts(entries, stems);
    expect(counts['晴天 - 周杰倫'], 1);
    expect(counts['告白氣球 - 周杰倫'], 1);
    expect(counts['SUN - 告五人'], 2);
  });

  test('smartPlayCounts：第一段歧義（兩首同名曲）不亂猜、過渡檔重複 stem 不干擾', () {
    final stems = ['同名曲 - 甲', '同名曲 - 乙', 'X - Y', 'X - Y']; // X - Y 重複＝mp3+m4a
    final entries = [
      PlaybackEntry(
          title: '同名曲', artist: '', durationMs: 1, playedAt: DateTime(2026)),
      PlaybackEntry(
          title: 'X', artist: '', durationMs: 1, playedAt: DateTime(2026)),
    ];
    final counts = smartPlayCounts(entries, stems);
    expect(counts.containsKey('同名曲 - 甲'), false);
    expect(counts.containsKey('同名曲 - 乙'), false);
    expect(counts['X - Y'], 1); // 重複 stem（過渡檔）不誤判成歧義
  });

  // ─────────────────────────── 規則 json round-trip ───────────────────────────

  test('規則 json round-trip：欄位齊全、artistFilter 正規化、來源/上限夾持', () {
    final s = SmartPlaylistSpec.create(
        name: ' 常聽的 ', source: '常播', artistFilter: ' 周杰倫 ', limit: 30);
    expect(s.name, '常聽的');
    expect(s.artistFilter, '周杰倫');
    final j = s.toJson();
    final back = SmartPlaylistSpec.fromJson(j);
    expect(back.toJson(), j); // round-trip 等值
    // 空白過濾字 → null（不過濾）
    expect(
        SmartPlaylistSpec.create(name: 'x', source: '最愛', artistFilter: '   ')
            .artistFilter,
        isNull);
    // 非法來源 → 夾回「隨機」
    expect(
        SmartPlaylistSpec.fromJson({'name': 'y', 'source': '亂寫'}).source,
        '隨機');
    // 上限夾 1..500；預設 50
    expect(SmartPlaylistSpec.fromJson({'name': 'y', 'limit': 9999}).limit, 500);
    expect(SmartPlaylistSpec.fromJson({'name': 'y', 'limit': 0}).limit, 1);
    expect(SmartPlaylistSpec.fromJson({'name': 'y'}).limit, 50);
    // 檔名消毒：非法字元換底線（沿用 SpotifyScraper.safePlaylistName）
    expect(SmartPlaylistSpec.create(name: 'a:b/c?', source: '隨機').fileName,
        '智慧-a_b_c_.m3u8');
  });

  // ─────────────────────────── 服務：暫存目錄端到端 ───────────────────────────

  group('SmartPlaylists 服務（暫存目錄端到端）', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('smartpl-');
      ConfigService.instance.config =
          AppConfig(basePath: tmp.path, language: 'zh-TW');
    });

    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('端到端：假音檔＋假歷史/最愛 → 生成 → parseTrackNames 讀回全可解析', () async {
      // 使用者實機同款新結構。
      final musicDir = Directory(joinPath(joinPath(tmp.path, 'library'), 'tracks'))
        ..createSync(recursive: true);
      final plDir = Directory(joinPath(joinPath(tmp.path, 'library'), 'playlists'))
        ..createSync(recursive: true);
      // 假音檔（m4a 過渡檔也要認）。
      for (final n in [
        '晴天 - 周杰倫.mp3',
        '告白氣球 - 周杰倫.mp3',
        'SUN - 告五人.m4a',
        '沒聽過 - 路人甲.mp3',
      ]) {
        File(joinPath(musicDir.path, n)).writeAsStringSync('x');
      }
      // 假播放歷史（PlaybackHistory 讀 cache/playback_history.json）。
      Directory(joinPath(tmp.path, 'cache')).createSync(recursive: true);
      File(joinPath(joinPath(tmp.path, 'cache'), 'playback_history.json'))
          .writeAsStringSync(jsonEncode([
        {'title': '晴天', 'artist': '周杰倫', 'durationMs': 1, 'playedAt': '2026-12-01T00:00:00'},
        {'title': '晴天', 'artist': '周杰倫', 'durationMs': 1, 'playedAt': '2026-12-02T00:00:00'},
        {'title': '晴天', 'artist': '周杰倫', 'durationMs': 1, 'playedAt': '2026-12-03T00:00:00'},
        {'title': 'SUN', 'artist': '告五人', 'durationMs': 1, 'playedAt': '2026-12-04T00:00:00'},
      ]), encoding: utf8);
      PlaybackHistory.instance.load();
      // 假最愛（_Favorites.m3u8；條目相對 playlists 目錄）。
      File(joinPath(plDir.path, '_Favorites.m3u8')).writeAsStringSync(
          '#EXTM3U\n'
          '#EXTINF:-1,SUN - 告五人\n'
          '../tracks/SUN - 告五人.m4a\n'
          '#EXTINF:-1,沒聽過 - 路人甲\n'
          '../tracks/沒聽過 - 路人甲.mp3\n',
          encoding: utf8);

      final svc = SmartPlaylists();

      // ① 常播規則：次數降序、0 分不入。
      final n1 = await svc.upsert(SmartPlaylistSpec.create(
          name: '常聽的', source: '常播', limit: 50));
      expect(n1, 2); // 晴天×3、SUN×1；沒聽過 0 分不入
      final f1 = File(joinPath(plDir.path, '智慧-常聽的.m3u8'));
      expect(f1.existsSync(), true);
      final text1 = f1.readAsStringSync(encoding: utf8);
      // 新結構：條目相對路徑指向 ../tracks/。
      expect(text1, contains('../tracks/晴天 - 周杰倫.mp3'));
      final names1 = PlaylistParser.parseTrackNames(f1.path);
      expect(names1, ['晴天 - 周杰倫', 'SUN - 告五人']);

      // ② 最愛規則：與 _Favorites 交集。
      final n2 = await svc.upsert(
          SmartPlaylistSpec.create(name: '我的最愛精選', source: '最愛'));
      expect(n2, 2);
      final names2 = PlaylistParser.parseTrackNames(
          joinPath(plDir.path, '智慧-我的最愛精選.m3u8'));
      expect(names2.toSet(), {'SUN - 告五人', '沒聽過 - 路人甲'});

      // 條目全可解析：讀回的每個 stem 都對得上磁碟真實檔。
      bool stemOnDisk(String stem) => Directory(musicDir.path)
          .listSync()
          .whereType<File>()
          .any((f) => f.uri.pathSegments.last
              .replaceAll(RegExp(r'\.\w+$'), '') == stem);
      for (final name in [...names1, ...names2]) {
        expect(stemOnDisk(name), true, reason: '讀回條目應對得上磁碟檔：$name');
      }

      // ③ 規則持久化：新實例（模擬重開 App）讀回規則。
      final svc2 = SmartPlaylists();
      final reloaded = await svc2.load();
      expect(reloaded.length, 2);
      expect(reloaded.map((s) => s.name).toSet(), {'常聽的', '我的最愛精選'});

      // ④ 啟動重生成（模擬重開 App 內容自動更新）。
      final total = await svc2.regenerateAll();
      expect(total, 4);
      expect(
          PlaylistParser.parseTrackNames(joinPath(plDir.path, '智慧-常聽的.m3u8')),
          ['晴天 - 周杰倫', 'SUN - 告五人']);

      // ⑤ 刪除規則 → 對應 m3u8 一併刪除、另一份保留。
      await svc2.remove('常聽的');
      expect(File(joinPath(plDir.path, '智慧-常聽的.m3u8')).existsSync(), false);
      expect(
          File(joinPath(plDir.path, '智慧-我的最愛精選.m3u8')).existsSync(), true);
      final after = await SmartPlaylists().load(reload: true);
      expect(after.length, 1);
      expect(after.first.name, '我的最愛精選');
    });


    test('同名規則覆蓋：重名 upsert 只留一條、m3u8 只一份', () async {
      final plDir = Directory(joinPath(tmp.path, 'playlists'))
        ..createSync(recursive: true);
      final svc = SmartPlaylists();
      await svc.upsert(
          SmartPlaylistSpec.create(name: '清單', source: '隨機', limit: 5));
      await svc.upsert(
          SmartPlaylistSpec.create(name: '清單', source: '最愛', limit: 9));
      final specs = await svc.load(reload: true);
      expect(specs.length, 1);
      expect(specs.first.source, '最愛');
      expect(specs.first.limit, 9);
      final files = plDir
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .where((n) => n.startsWith(kSmartPlaylistPrefix))
          .toList();
      expect(files, ['智慧-清單.m3u8']);
    });
  });
}
