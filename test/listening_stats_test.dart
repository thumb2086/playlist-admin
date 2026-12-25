// R16 聽歌統計：
// - 聚合純函式（listening_stats.dart）：topArtists／topTracks 的排序與
//   同分字典序、空欄歸「未知」、n 截斷、weeklyActivity 補零連續天＋local
//   當天桶＋窗口外不進桶（仍計次數榜）、listenTotals、空輸入。
//   （時間戳缺失由服務層保證不發生：PlaybackEntry.playedAt 非空，
//   fromJson 對缺失／壞值 fallback now()——見 playback_history.dart。）
// - StatsViewModel 整合：temp basePath 造假歷史 → load() → 聚合欄位正確；
//   setHistoryWindow 時間窗重算（榜／總計隨視窗、每日收聽固定 14 天）。
//   測試全 temp，不碰真實資料目錄。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/features/stats/listening_stats.dart';
import 'package:playlist_admin/features/stats/stats_viewmodel.dart';
import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/services/config_service.dart';
import 'package:playlist_admin/services/fs_paths.dart';
import 'package:playlist_admin/services/playback_history.dart';

/// 測試用 entry 工廠（預設 playedAt＝固定舊日，不落在任何時間桶）。
PlaybackEntry e(String title, String artist, {DateTime? at, int ms = 1}) =>
    PlaybackEntry(
        title: title,
        artist: artist,
        durationMs: ms,
        playedAt: at ?? DateTime(2026, 12, 1));

void main() {
  group('topArtists（次數降序＋同分字典序＋空欄歸未知）', () {
    test('次數降序；空 artist 歸「未知」；同分字典序', () {
      final top = topArtists([
        e('晴天', '周杰倫'),
        e('告白氣球', '周杰倫'),
        e('晴天', '周杰倫'),
        e('串流甲', ''),
        e('串流乙', ''),
        e('First Love', '宇多田'),
      ]);
      expect(top, [
        (name: '周杰倫', count: 3),
        (name: '未知', count: 2),
        (name: '宇多田', count: 1),
      ]);
    });

    test('同分完全按字典序（count 全 1）', () {
      final top = topArtists([e('x', 'C'), e('x', 'A'), e('x', 'B')]);
      expect(top.map((a) => a.name).toList(), ['A', 'B', 'C']);
    });

    test('n 截斷；空輸入回空', () {
      expect(topArtists([e('x', 'B'), e('x', 'A'), e('x', 'C')], n: 2).length, 2);
      expect(topArtists([], n: 10), isEmpty);
    });
  });

  group('topTracks（(title, artist) 分組＋key/display 分開回傳）', () {
    test('同名不同歌手＝不同曲；分組計數正確', () {
      final top = topTracks([
        e('晴天', '周杰倫'),
        e('晴天', '五月天'),
        e('晴天', '周杰倫'),
      ]);
      expect(top.first, (
        key: '晴天 - 周杰倫',
        display: '晴天 - 周杰倫',
        title: '晴天',
        artist: '周杰倫',
        count: 2,
      ));
      expect(top.length, 2);
      expect(top[1].key, '晴天 - 五月天');
    });

    test('key 與 display 分開：空欄時 key 綴「未知」、display 只顯示有值欄', () {
      final top = topTracks([e('逆光', ''), e('', '周杰倫'), e('', '')]);
      // 全部同分（各 1 次）→ 以 key 字典序排序。
      expect(top.map((t) => t.key).toList(),
          ['未知 - 周杰倫', '未知 - 未知', '逆光 - 未知']);
      expect(top.map((t) => t.display).toList(), ['周杰倫', '未知', '逆光']);
    });

    test('同分以 key 字典序；n 截斷；空輸入回空', () {
      final top = topTracks([e('B曲', 'Y'), e('A曲', 'X')]);
      expect(top.first.key.compareTo(top[1].key), lessThan(0));
      expect(topTracks(List.generate(5, (i) => e('曲$i', '歌$i')), n: 3).length, 3);
      expect(topTracks([]), isEmpty);
    });
  });

  group('weeklyActivity（補零連續＋local 當天桶＋窗口外不進桶）', () {
    test('空輸入：14 天補零連續、舊→新、今天在最後、當天 00:00 起', () {
      final now = DateTime.now();
      final days = weeklyActivity([]);
      expect(days.length, 14);
      for (int i = 0; i < 14; i++) {
        expect(days[i].plays, 0);
        final expectDay = DateTime(now.year, now.month, now.day - (13 - i));
        expect(days[i].day.year, expectDay.year);
        expect(days[i].day.month, expectDay.month);
        expect(days[i].day.day, expectDay.day);
      }
    });

    test('local 當天桶：今天 00:01 與昨天 23:59 分屬不同桶', () {
      final now = DateTime.now();
      final today00 = DateTime(now.year, now.month, now.day);
      final days = weeklyActivity([
        e('甲', 'A', at: today00.add(const Duration(minutes: 1))),
        e('乙', 'B', at: today00.subtract(const Duration(minutes: 1))),
      ]);
      expect(days[13].plays, 1); // 今天
      expect(days[12].plays, 1); // 昨天
    });

    test('窗口外（更舊／未來）不進桶，但仍計次數榜（榜與時間桶獨立）', () {
      final now = DateTime.now();
      final entries = [
        e('舊歌', '舊歌手', at: now.subtract(const Duration(days: 15))),
        e('未來歌', '未來歌手', at: now.add(const Duration(days: 1))),
      ];
      final days = weeklyActivity(entries);
      expect(days.fold(0, (s, d) => s + d.plays), 0);
      expect(topArtists(entries).map((a) => a.name).toList(),
          containsAll(['舊歌手', '未來歌手']));
      expect(listenTotals(entries).plays, 2);
    });

    test('days 參數：3 → 3 桶；2 天前落在首桶', () {
      final now = DateTime.now();
      final days = weeklyActivity(
          [e('甲', 'A', at: now.subtract(const Duration(days: 2)))],
          days: 3);
      expect(days.length, 3);
      expect(days[0].plays, 1);
      expect(days.sublist(1).every((d) => d.plays == 0), true);
    });
  });

  group('listenTotals（總播放／不同曲目／不同歌手／聆聽分鐘）', () {
    test('plays／tracks／artists／minutes（空 artist 歸「未知」計入歌手數）', () {
      final totals = listenTotals([
        e('晴天', '周杰倫', ms: 120000),
        e('晴天', '周杰倫', ms: 60000),
        e('逆光', '', ms: 30000),
      ]);
      expect(totals, (plays: 3, tracks: 2, artists: 2, minutes: 3));
    });

    test('空輸入全 0', () {
      expect(listenTotals([]), (plays: 0, tracks: 0, artists: 0, minutes: 0));
    });
  });

  group('StatsViewModel 整合（temp basePath 造假歷史）', () {
    late Directory tmp;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('pa_listen_vm_');
      ConfigService.instance.config = AppConfig(basePath: tmp.path);
      PlaybackHistory.resetForTest();
    });

    tearDown(() async {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    });

    /// 造歷史檔（服務相容格式：`{"_repaired":n,"entries":[...]}`）。
    void seedHistory(List<Map<String, dynamic>> entries) {
      Directory(joinPath(tmp.path, 'cache')).createSync(recursive: true);
      File(joinPath(joinPath(tmp.path, 'cache'), 'playback_history.json'))
          .writeAsStringSync(jsonEncode({
        '_repaired': kHistoryRepairVersion,
        'entries': entries,
      }), encoding: utf8);
    }

    Map<String, dynamic> entry(String title, String artist, int durationMs,
            DateTime playedAt) =>
        {
          'title': title,
          'artist': artist,
          'durationMs': durationMs,
          'playedAt': playedAt.toIso8601String(),
        };

    test('造歷史 → load() → 聚合欄位正確', () async {
      final now = DateTime.now();
      // 依播放時間順序寫入（recent()＝檔序反轉，檔序即播放序）。
      seedHistory([
        entry('晴天', '周杰倫', 180000, now.subtract(const Duration(days: 3))),
        entry('First Love', '宇多田', 300000,
            now.subtract(const Duration(days: 2))),
        entry('晴天', '周杰倫', 180000, now.subtract(const Duration(days: 1))),
        entry('晴天', '周杰倫', 180000, now.subtract(const Duration(days: 1))),
      ]);
      final vm = StatsViewModel();
      await vm.load();

      expect(vm.hasHistory, true);
      expect(vm.listenTotals.plays, 4);
      expect(vm.listenTotals.tracks, 2);
      expect(vm.listenTotals.artists, 2);
      expect(vm.listenTotals.minutes, 14); // (180000*3+300000)/60000
      expect(vm.topArtists.first, (name: '周杰倫', count: 3));
      expect(vm.topTracks.first.key, '晴天 - 周杰倫');
      expect(vm.topTracks.first.count, 3);
      expect(vm.recentPlays.first.title, '晴天'); // 最新一筆在最前
      expect(vm.recentPlays.length, 4);
      // 每日收聽：14 天補零、四筆全在窗口內。
      expect(vm.dailyPlays.length, 14);
      expect(vm.dailyPlays.fold(0, (s, d) => s + d.plays), 4);
      expect(vm.dailyPlays[13].plays, 0); // 今天沒有紀錄
      vm.dispose();
    });

    test('setHistoryWindow：榜與總計隨視窗重算、每日收聽固定 14 天不隨視窗', () async {
      final now = DateTime.now();
      seedHistory([
        entry('舊歌', '舊歌手', 60000, now.subtract(const Duration(days: 20))),
        entry('晴天', '周杰倫', 180000, now.subtract(const Duration(days: 3))),
      ]);
      final vm = StatsViewModel();
      await vm.load();
      expect(vm.listenTotals.plays, 2);

      vm.setHistoryWindow(7); // 20 天前那筆掉出視窗
      expect(vm.historyWindowDays, 7);
      expect(vm.listenTotals.plays, 1);
      expect(vm.topTracks.single.key, '晴天 - 周杰倫');
      expect(vm.topArtists.single.name, '周杰倫');
      expect(vm.dailyPlays.length, 14); // 每日收聽吃全部歷史
      expect(vm.dailyPlays.fold(0, (s, d) => s + d.plays), 1); // 20 天前不進桶
      expect(vm.recentPlays.length, 2); // 最近播放不隨視窗

      vm.setHistoryWindow(0); // 切回全部
      expect(vm.listenTotals.plays, 2);
      vm.setHistoryWindow(0); // 同值不重算（防抖）
      expect(vm.listenTotals.plays, 2);
      vm.dispose();
    });

    test('無歷史檔：hasHistory=false、聚合空、每日 14 天補零', () async {
      final vm = StatsViewModel();
      await vm.load();
      expect(vm.hasHistory, false);
      expect(vm.listenTotals, (plays: 0, tracks: 0, artists: 0, minutes: 0));
      expect(vm.topArtists, isEmpty);
      expect(vm.topTracks, isEmpty);
      expect(vm.recentPlays, isEmpty);
      expect(vm.dailyPlays.length, 14);
      expect(vm.dailyPlays.every((d) => d.plays == 0), true);
      vm.dispose();
    });
  });
}
