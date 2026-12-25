import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/cli_json.dart';
import 'package:playlist_admin/cli_usage.dart';

/// R8 CLI 硬化測試：--help 全樹＋--json 唯讀命令。
///
/// 只測純函式，不直呼 runCli：它開頭就 bootstrapCli()（初始化 ConfigService、
/// 讀寫真實 data 目錄）並觸及 MediaKit／win32，在 flutter test 環境不安全；
/// test/ 也沒有任何直呼 CLI 的先例（grep runCli 零命中）。
/// --help／--json 的實際「行為」由建置後的 CLI smoke 驗證（見驗收流程）。
void main() {
  // 22 個命令全集（cli_main.dart 的 switch 20 case ＋ version／where 兩個 if 分支）。
  const allCommands = [
    'version', 'where', 'engine', 'pipeline', 'podcast',
    'check', 'estimate', 'status', 'play', 'playlists',
    'search', 'alias', 'misses', 'sources', 'organize',
    'artwork', 'cookie', 'doctor', 'budget', 'lyrics',
    'metadata', 'favorite',
  ];

  Map<String, dynamic> roundTrip(Map<String, dynamic> m) =>
      jsonDecode(jsonEncode(m)) as Map<String, dynamic>;

  group('wantsHelp（top-level 判定：--help／-h／help 各型）', () {
    test('三種寫法都成立', () {
      expect(wantsHelp(['--help']), isTrue);
      expect(wantsHelp(['-h']), isTrue);
      expect(wantsHelp(['help']), isTrue);
    });
    test('一般命令與空參數不成立', () {
      expect(wantsHelp([]), isFalse);
      expect(wantsHelp(['status']), isFalse);
      expect(wantsHelp(['pipeline', '--local']), isFalse);
    });
  });

  group('wantsCommandHelp（命令分支內：只認 --help／-h）', () {
    test('help 不是 help 請求（play help 的 help 是歌名關鍵字）', () {
      expect(wantsCommandHelp(['--help']), isTrue);
      expect(wantsCommandHelp(['-h']), isTrue);
      expect(wantsCommandHelp(['help']), isFalse);
      expect(wantsCommandHelp(['play', 'help']), isFalse);
      expect(wantsCommandHelp([]), isFalse);
      expect(wantsCommandHelp(['status']), isFalse);
    });
  });

  group('commandUsages（22 命令全覆蓋）', () {
    test('鍵集合與 22 命令完全一致', () {
      expect(commandUsages.keys.toSet(), allCommands.toSet());
      expect(commandUsages.length, 22);
    });
    test('每份 usage 非空且四段齊全（用途行／用法／參數／範例）', () {
      for (final e in commandUsages.entries) {
        expect(e.value.trim(), isNotEmpty, reason: '${e.key} usage 是空的');
        expect(e.value, contains('playlist-admin ${e.key}'),
            reason: '${e.key} usage 開頭命令名不符');
        expect(e.value, contains('用法'), reason: '${e.key} 缺用法段');
        expect(e.value, contains('參數'), reason: '${e.key} 缺參數段');
        expect(e.value, contains('範例'), reason: '${e.key} 缺範例段');
      }
    });
  });

  group('topUsage', () {
    test('列出全部 22 個命令且分組標題齊全', () {
      for (final c in allCommands) {
        expect(topUsage.contains(RegExp('^\\s+$c\\b', multiLine: true)), isTrue,
            reason: 'topUsage 沒列到命令 $c');
      }
      for (final g in ['管理', '查詢', '下載與播放', '維護']) {
        expect(topUsage, contains(g));
      }
    });
  });

  group('wantsJson', () {
    test('只認 --json', () {
      expect(wantsJson(['status', '--json']), isTrue);
      expect(wantsJson(['--json']), isTrue);
      expect(wantsJson(['status']), isFalse);
      expect(wantsJson([]), isFalse);
      expect(wantsJson(['json']), isFalse);
    });
  });

  group('statusJson', () {
    test('引擎沒跑：engine 為 null，四鍵齊全、可 round-trip', () {
      final m = statusJson(
        library: r'C:\lib',
        playlists: 12,
        downloaded: 3400,
        engine: null,
      );
      expect(m.keys.toSet(), {'library', 'playlists', 'downloaded', 'engine'});
      expect(m['library'], r'C:\lib');
      expect(m['playlists'], 12);
      expect(m['downloaded'], 3400);
      expect(m['engine'], isNull);
      expect(roundTrip(m), m);
    });
    test('引擎在跑：engine 帶即時狀態', () {
      final eng = engineStateJson(
        port: 8123,
        state: {'isPlaying': true, 'title': '夜曲', 'artist': '周杰倫'},
        pipeline: {'running': true, 'target': 'music', 'progress': 0.42},
      );
      final m = statusJson(
        library: 'lib', playlists: 1, downloaded: 2, engine: eng);
      expect(m['engine'], isNotNull);
      expect(m['engine']['port'], 8123);
      expect(m['engine']['playing'], isTrue);
      expect(m['engine']['title'], '夜曲');
      expect(m['engine']['pipeline_target'], 'music');
      expect(m['engine']['pipeline_progress'], 0.42);
      expect(roundTrip(m), m);
    });
  });

  group('engineStateJson', () {
    test('title 空 → 不出 Player 欄位值（null）；pipeline 沒跑 → target/progress null', () {
      final m = engineStateJson(
        port: 1,
        state: {'isPlaying': false, 'title': '', 'artist': ''},
        pipeline: {'running': false},
      );
      expect(m['title'], isNull);
      expect(m['artist'], isNull);
      expect(m['playing'], isFalse);
      expect(m['pipeline_target'], isNull);
      expect(m['pipeline_progress'], isNull);
      expect(roundTrip(m), m);
    });
  });

  group('checkJson', () {
    test('基本鍵與磁碟計算', () {
      final m = checkJson(
        what: 'all',
        musicMissing: 3,
        musicBytes: 3000,
        podcastEpisodes: 4,
        podcastBytes: 4000,
        freeBytes: 10000,
      );
      expect(m['what'], 'all');
      expect(m['music_missing'], 3);
      expect(m['music_bytes'], 3000);
      expect(m['podcast_episodes'], 4);
      expect(m['podcast_bytes'], 4000);
      expect(m['total_bytes'], 7000);
      expect(m['free_bytes'], 10000);
      expect(m['after_bytes'], 3000);
      expect(m['disk_enough'], isTrue);
      expect(m['py_error'], isNull);
      expect(roundTrip(m), m);
    });
    test('空間不足：after_bytes 截 0、disk_enough false', () {
      final m = checkJson(
        what: 'music', musicMissing: 1, musicBytes: 900,
        podcastEpisodes: 0, podcastBytes: 0, freeBytes: 500,
        pyError: 'Python 委派未生效',
      );
      expect(m['what'], 'music');
      expect(m['after_bytes'], 0);
      expect(m['disk_enough'], isFalse);
      expect(m['py_error'], 'Python 委派未生效');
    });
    test('free < 0（取不到）→ free/after/enough 為 null', () {
      final m = checkJson(
        what: 'podcast', musicMissing: 0, musicBytes: 0,
        podcastEpisodes: 2, podcastBytes: 200, freeBytes: -1,
      );
      expect(m['free_bytes'], isNull);
      expect(m['after_bytes'], isNull);
      expect(m['disk_enough'], isNull);
      expect(roundTrip(m), m);
    });
  });

  group('estimateJson', () {
    test('沒有 what 鍵（estimate 一律全查）', () {
      final m = estimateJson(
        musicMissing: 5, musicBytes: 500,
        podcastEpisodes: 6, podcastBytes: 600, freeBytes: 2000,
      );
      expect(m.containsKey('what'), isFalse);
      expect(m['total_bytes'], 1100);
      expect(m['after_bytes'], 900);
      expect(roundTrip(m), m);
    });
  });

  group('playlistsJson', () {
    test('依名稱排序＋count', () {
      final m = playlistsJson(rows: [
        {'name': 'b歌單', 'tracks': 2},
        {'name': 'a歌單', 'tracks': 1},
      ]);
      expect(m['count'], 2);
      expect((m['playlists'] as List).first['name'], 'a歌單');
      expect((m['playlists'] as List).last['tracks'], 2);
      expect(roundTrip(m), m);
    });
    test('空清單', () {
      final m = playlistsJson(rows: const []);
      expect(m['count'], 0);
      expect(m['playlists'], isEmpty);
    });
  });

  group('missesJson', () {
    test('count 與清單一致', () {
      final m = missesJson(misses: ['q1', 'q2']);
      expect(m['count'], 2);
      expect(m['misses'], ['q1', 'q2']);
      expect(roundTrip(m), m);
      expect(missesJson(misses: const [])['count'], 0);
    });
  });

  group('budgetJson', () {
    test('有限制：MB 換算與實測來源', () {
      final m = budgetJson(
        dailyLimitBytes: 2 * 1024 * 1024 * 1024,
        todayBytes: 500,
        limitBytes: 500 * 1048576,
        usedBytes: 1234,
        usedIsEstimated: false,
      );
      expect(m['daily_limit_mb'], 2048);
      expect(m['today_bytes'], 500);
      expect(m['limit_mb'], 500);
      expect(m['used_bytes'], 1234);
      expect(m['used_source'], 'windows');
      expect(m['has_limit'], isTrue);
      expect(m['has_daily_limit'], isTrue);
      expect(roundTrip(m), m);
    });
    test('無限制＋今日取不到：null 鍵', () {
      final m = budgetJson(
        dailyLimitBytes: null, todayBytes: -1, limitBytes: null,
        usedBytes: 0, usedIsEstimated: true,
      );
      expect(m['daily_limit_mb'], isNull);
      expect(m['today_bytes'], isNull);
      expect(m['limit_mb'], isNull);
      expect(m['used_source'], 'estimated');
      expect(m['has_limit'], isFalse);
      expect(roundTrip(m), m);
    });
  });

  group('budgetTodayJson', () {
    test('today < 0 → null；正常值照回', () {
      expect(budgetTodayJson(todayBytes: -1)['today_bytes'], isNull);
      expect(budgetTodayJson(todayBytes: 123)['today_bytes'], 123);
    });
  });
}
