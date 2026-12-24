// Spotify 管線輸出檢查測試：
// 1. 歌單名消毒（Windows 非法字元，特別是會造成 NTFS ADS 的 `:`）
// 2. _stepBuildM3u8 實際產出的 m3u8 檔名／路徑（不產生 ADS 主檔）
// 3. SnapshotManager.processAll 同歌單去重保留順序、跨歌單保留、stale 名稱回傳
// 4. 舊遠端 m3u8 清理規則（本機／內部歌單保留、抓取不完整不清理、撞名不刪）
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/pipeline/pipeline_orchestrator.dart';
import 'package:playlist_admin/services/config_service.dart';
import 'package:playlist_admin/services/snapshot_manager.dart';
import 'package:playlist_admin/services/spotify_scraper.dart';

void main() {
  final temps = <Directory>[];

  Directory newTemp(String prefix) {
    final d = Directory.systemTemp.createTempSync(prefix);
    temps.add(d);
    ConfigService.instance.config =
        AppConfig(basePath: d.path, language: 'zh-TW');
    return d;
  }

  tearDown(() {
    for (final d in temps) {
      try {
        if (d.existsSync()) d.deleteSync(recursive: true);
      } catch (_) {}
    }
    temps.clear();
  });

  group('safePlaylistName（m3u8 檔名消毒）', () {
    test('含 `:` 的歌單名會被替換，不會產生 NTFS ADS', () {
      final safe = SpotifyScraper.safePlaylistName('華語熱播排行: 2026華語年終榜');
      expect(safe, '華語熱播排行_ 2026華語年終榜');
      expect(safe.contains(':'), false);
    });

    test('所有 Windows 非法字元都被替換', () {
      final safe = SpotifyScraper.safePlaylistName(r'a/b\c:d*e?f"g<h>i|j');
      expect(safe, 'a_b_c_d_e_f_g_h_i_j');
      expect(RegExp(r'[<>:"/\\|?*]').hasMatch(safe), false);
    });

    test('連續空白壓成一格並 trim', () {
      expect(SpotifyScraper.safePlaylistName('  a    b\t\nc  '), 'a b c');
    });

    test('空字串與全空白走 fallback', () {
      expect(SpotifyScraper.safePlaylistName(''), SpotifyScraper.fallbackPlaylistName);
      expect(SpotifyScraper.safePlaylistName('   '), SpotifyScraper.fallbackPlaylistName);
      expect(SpotifyScraper.fallbackPlaylistName.isNotEmpty, true);
      expect(RegExp(r'[<>:"/\\|?*]').hasMatch(SpotifyScraper.fallbackPlaylistName), false);
    });

    test('消毒後撞名時加 _2 後綴並警告，不靜默覆蓋', () {
      final logs = <String>[];
      final map = SpotifyScraper.resolveSafePlaylistNames(
        ['a:b', 'a?b', 'A:B', '正常'],
        log: logs.add,
      );
      expect(map['a:b'], 'a_b');
      expect(map['a?b'], 'a_b_2');
      // Windows 檔名不分大小寫，'A:B' 也算撞名（保留原樣大小寫，後綴 _3）。
      expect(map['A:B'], 'A_B_3');
      expect(map['正常'], '正常');
      expect(logs.length, 2);
      expect(logs.any((l) => l.contains('歌單檔名衝突')), true);
    });
  });

  group('_stepBuildM3u8 產出檔名', () {
    test('含 `:` 的歌單寫成安全檔名，不產生 ADS 主檔', () async {
      final tmp = newTemp('plbuild-');
      final cfg = ConfigService.instance.config;
      Directory('${tmp.path}\\library\\tracks').createSync(recursive: true);
      Directory('${tmp.path}\\library\\playlists').createSync(recursive: true);
      Directory('${tmp.path}\\data').createSync(recursive: true);
      File('${tmp.path}\\library\\tracks\\歌曲A - 歌手.mp3')
          .writeAsBytesSync(<int>[]);

      final snapshot = {
        'version': '1.0',
        'playlists': {
          '華語熱播排行: 2026華語年終榜': {
            'tracks': ['歌曲A - 歌手', '不在本機 - 某人'],
            'remote': true,
          },
          r'a/b\c:d*e?f"g<h>i|j': {
            'tracks': ['歌曲A - 歌手'],
            'remote': true,
          },
          '華語熱播排行_ 2026華語年終榜': {
            'tracks': ['歌曲A - 歌手'],
            'remote': true,
          },
        },
      };
      File('${tmp.path}\\data\\snapshot_cache.json')
          .writeAsStringSync(jsonEncode(snapshot));

      final logs = <String>[];
      final orch = PipelineOrchestrator(
        config: cfg,
        onLog: logs.add,
        onProgress: (_, __, ___) {},
      );
      await orch.run(fromStep: 2, toStep: 2);

      final plDir = Directory(cfg.playlistsPath);
      final names = plDir
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .toList();
      // 不含任何 `:`（NTFS ADS）。
      expect(names.any((n) => n.contains(':')), false);
      // 原始名 `華語熱播排行: 2026華語年終榜` → 安全檔名。
      expect(names, contains('華語熱播排行_ 2026華語年終榜.m3u8'));
      // 非法字元全部替換。
      expect(names, contains('a_b_c_d_e_f_g_h_i_j.m3u8'));
      // 撞名者加後綴，不覆蓋前一個。
      expect(names, contains('華語熱播排行_ 2026華語年終榜_2.m3u8'));
      // 舊 bug 的 ADS 主檔（0 bytes、無副檔名）不該出現。
      expect(names, isNot(contains('華語熱播排行')));
      expect(
        plDir.listSync().whereType<File>().where((f) => f.path.endsWith('華語熱播排行')).isEmpty,
        true,
      );

      final content =
          File('${plDir.path}\\華語熱播排行_ 2026華語年終榜.m3u8').readAsStringSync();
      expect(content, contains('#EXTM3U'));
      expect(content, contains('#EXTINF:-1,歌曲A - 歌手'));
      expect(content, contains('歌曲A - 歌手.mp3'));
      // 每張歌單只寫自己的曲目，撞名後綴的檔內容完整（1/1 而非被覆寫成 1/2）。
      final second =
          File('${plDir.path}\\華語熱播排行_ 2026華語年終榜_2.m3u8').readAsStringSync();
      expect(second, contains('#EXTM3U'));
      expect(second, contains('#EXTINF:-1,歌曲A - 歌手'));
      // 撞名警告有印出。
      expect(logs.any((l) => l.contains('歌單檔名衝突')), true);
    });
  });

  group('SnapshotManager.processAll', () {
    test('同一歌單去重（含空白）保留順序；跨歌單重複各自保留', () async {
      final tmp = newTemp('plsnap-');
      Directory('${tmp.path}\\data').createSync(recursive: true);

      await SnapshotManager.processAll({
        '清單A': [
          '甲 - 一',
          '乙 - 二',
          '甲 - 一',
          '   ',
          '',
          '丙 - 三',
          '乙 - 二',
        ],
        '清單B': ['甲 - 一', '丁 - 四'],
      });

      final saved = jsonDecode(
          File('${tmp.path}\\data\\snapshot_cache.json').readAsStringSync())
          as Map<String, dynamic>;
      final playlists = saved['playlists'] as Map<String, dynamic>;
      expect(
        (playlists['清單A']['tracks'] as List).cast<String>(),
        ['甲 - 一', '乙 - 二', '丙 - 三'],
      );
      expect(
        (playlists['清單B']['tracks'] as List).cast<String>(),
        ['甲 - 一', '丁 - 四'],
      );
      expect(playlists['清單A']['remote'], true);
      expect(playlists['清單B']['remote'], true);
    });

    test('清除 stale 遠端 entry 並透過 purgedNames 回報原始名；本機 entry 保留', () async {
      final tmp = newTemp('plsnap2-');
      Directory('${tmp.path}\\data').createSync(recursive: true);
      File('${tmp.path}\\data\\snapshot_cache.json').writeAsStringSync(jsonEncode({
        'version': '1.0',
        'playlists': {
          '舊遠端: A': {
            'tracks': ['x - y'],
            'remote': true,
          },
          '保留歌單': {
            'tracks': ['z - w'],
            'remote': true,
          },
          '本機歌單': {
            'tracks': ['m - n'],
          },
        },
      }));

      final purgedNames = <String>[];
      final removedMap = await SnapshotManager.processAll(
        {
          '保留歌單': ['z - w', '新 - 歌'],
        },
        prevRemoteNames: {'舊遠端: A', '保留歌單'},
        purgedNames: purgedNames,
      );

      expect(purgedNames, ['舊遠端: A']);
      expect(removedMap['__purged__'], 1);
      final saved = jsonDecode(
          File('${tmp.path}\\data\\snapshot_cache.json').readAsStringSync())
          as Map<String, dynamic>;
      final playlists = saved['playlists'] as Map<String, dynamic>;
      expect(playlists.containsKey('舊遠端: A'), false);
      expect(playlists.containsKey('本機歌單'), true);
      expect((playlists['保留歌單']['tracks'] as List).cast<String>(),
          ['z - w', '新 - 歌']);
    });
  });

  group('cleanupStaleRemotePlaylists', () {
    test('只刪舊遠端名的消毒檔；本機歌單與內部歌單保留；撞名不刪；不完整不清理', () async {
      final tmp = newTemp('plclean-');
      final dir = tmp.path;
      File('$dir\\舊歌單_ 2025.m3u8').writeAsStringSync('#EXTM3U\n');
      File('$dir\\新歌單.m3u8').writeAsStringSync('#EXTM3U\n');
      File('$dir\\我的本機歌單.m3u8').writeAsStringSync('#EXTM3U\n');
      File('$dir\\_Unsorted.m3u8').writeAsStringSync('#EXTM3U\n');
      File('$dir\\_Favorites.m3u8').writeAsStringSync('#EXTM3U\n');
      File('$dir\\a_b.m3u8').writeAsStringSync('#EXTM3U\n');

      final logs = <String>[];
      final deleted = await SpotifyScraper.cleanupStaleRemotePlaylists(
        playlistsPath: dir,
        prevRemoteNames: {
          '舊歌單: 2025',
          '新歌單',
          '_Unsorted',
          '_Favorites',
          'a:b', // 消毒後與目前歌單 a_b 撞名 → 不可刪
        },
        currentNames: {'新歌單', 'a_b'},
        fetchComplete: true,
        log: logs.add,
      );
      expect(deleted, ['舊歌單_ 2025.m3u8']);
      expect(File('$dir\\舊歌單_ 2025.m3u8').existsSync(), false);
      expect(File('$dir\\新歌單.m3u8').existsSync(), true);
      expect(File('$dir\\我的本機歌單.m3u8').existsSync(), true);
      expect(File('$dir\\_Unsorted.m3u8').existsSync(), true);
      expect(File('$dir\\_Favorites.m3u8').existsSync(), true);
      expect(File('$dir\\a_b.m3u8').existsSync(), true);
      expect(logs.any((l) => l.contains('已清除舊歌單檔: 舊歌單_ 2025.m3u8')), true);
      expect(logs.any((l) => l.contains('保留內部歌單檔')), true);
      expect(logs.any((l) => l.contains('同名')), true);

      // 抓取不完整：即使有可刪的舊名也不刪任何檔案。
      File('$dir\\舊歌單_ 2025.m3u8').writeAsStringSync('#EXTM3U\n');
      final logs2 = <String>[];
      final deleted2 = await SpotifyScraper.cleanupStaleRemotePlaylists(
        playlistsPath: dir,
        prevRemoteNames: {'舊歌單: 2025'},
        currentNames: <String>{},
        fetchComplete: false,
        log: logs2.add,
      );
      expect(deleted2, isEmpty);
      expect(File('$dir\\舊歌單_ 2025.m3u8').existsSync(), true);
      expect(logs2.any((l) => l.contains('跳過舊歌單檔清理')), true);
    });

    test('extraStaleNames（processAll 清掉的 stale 名）也會被清理', () async {
      final tmp = newTemp('plclean2-');
      final dir = tmp.path;
      // 實體檔名是消毒後的 `舊快取名_ 2024.m3u8`（原始名含 `:`）。
      File('$dir\\舊快取名_ 2024.m3u8').writeAsStringSync('#EXTM3U\n');
      File('$dir\\本機歌單.m3u8').writeAsStringSync('#EXTM3U\n');

      final deleted = await SpotifyScraper.cleanupStaleRemotePlaylists(
        playlistsPath: dir,
        prevRemoteNames: <String>{},
        currentNames: {'目前歌單'},
        extraStaleNames: {'舊快取名: 2024'},
        fetchComplete: true,
      );
      expect(deleted, ['舊快取名_ 2024.m3u8']);
      expect(File('$dir\\舊快取名_ 2024.m3u8').existsSync(), false);
      expect(File('$dir\\本機歌單.m3u8').existsSync(), true);
    });
  });
}
