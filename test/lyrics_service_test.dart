import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/lyrics_service.dart';
import 'package:playlist_admin/plugins/providers/lyrics_provider.dart';

void main() {
  group('parseLrc', () {
    test('基本時間戳與排序', () {
      final lines = LyricsService.parseLrc(
          '[00:02.00]第二行\n[00:01.00]第一行\n');
      expect(lines.length, 2);
      expect(lines[0].text, '第一行');
      expect(lines[0].time, const Duration(seconds: 1));
      expect(lines[1].text, '第二行');
    });

    test('一行多時間戳各產生一行；無小數也接受', () {
      final lines = LyricsService.parseLrc('[00:01][00:05.5]同一句\n');
      expect(lines.length, 2);
      expect(lines[0].time, const Duration(seconds: 1));
      expect(lines[1].time, const Duration(seconds: 5, milliseconds: 500));
      expect(lines[1].text, '同一句');
    });

    test('[offset:] 套用到所有行（負偏移夾到零）', () {
      final lines = LyricsService.parseLrc(
          '[offset:-1500]\n[00:01.00]甲\n[00:05.00]乙\n');
      // offset 只認第一個；甲 1s-1.5s <0 夾到 0，乙 5s-1.5s=3.5s
      expect(lines[0].time, Duration.zero);
      expect(lines[1].time, const Duration(milliseconds: 3500));
    });

    test('空文字行保留為間奏行', () {
      final lines = LyricsService.parseLrc('[00:01.00]\n[00:02.00]有字\n');
      expect(lines.length, 2);
      expect(lines[0].text, '');
    });

    test('元資料行與純文字不產生行', () {
      final lines =
          LyricsService.parseLrc('[ti:標題]\n[ar:歌手]\n這不是歌詞\n');
      expect(lines, isEmpty);
    });
  });

  group('currentLine', () {
    final lines = [
      const LyricLine(time: Duration(seconds: 1), text: 'a'),
      const LyricLine(time: Duration(seconds: 5), text: 'b'),
      const LyricLine(time: Duration(seconds: 9), text: 'c'),
    ];
    test('二分搜尋各區間', () {
      expect(LyricsService.currentLine(lines, const Duration(seconds: 0)), 0);
      expect(LyricsService.currentLine(lines, const Duration(seconds: 1)), 0);
      expect(LyricsService.currentLine(lines, const Duration(seconds: 4)), 0);
      expect(LyricsService.currentLine(lines, const Duration(seconds: 5)), 1);
      expect(LyricsService.currentLine(lines, const Duration(seconds: 100)), 2);
      expect(LyricsService.currentLine(const [], const Duration(seconds: 3)), 0);
    });
  });

  group('normalizeQuery / cacheKey', () {
    test('全形轉半形與空白摺疊', () {
      expect(LyricsService.normalizeQuery('Ｈｅｌｌｏ　Ｗｏｒｌｄ '),
          'hello world');
    });
    test('去掉 feat. 段落', () {
      expect(LyricsService.normalizeQuery('Song (feat. Someone)'), 'song');
      expect(LyricsService.normalizeQuery('Song - feat. Someone'), 'song');
    });
    test('cacheKey 正規化後相同', () {
      expect(LyricsService.cacheKey('A  B', 'Song (feat. X)'),
          LyricsService.cacheKey('a b', 'song'));
    });
  });

  group('bestMatch', () {
    const results = [
      LyricsSearchResult(
          artist: 'Someone Else',
          track: 'Song (Live)',
          album: 'Live Album',
          durationSec: 300,
          hasSynced: true),
      LyricsSearchResult(
          artist: 'The Artist',
          track: 'Song',
          album: 'Album',
          durationSec: 182,
          hasSynced: true),
    ];
    test('選標題歌手都吻合且時長接近的那筆', () {
      final best = LyricsService.bestMatch(results, 'The Artist', 'Song',
          durationSec: 180, album: 'Album');
      expect(best, isNotNull);
      expect(best!.artist, 'The Artist');
    });
    test('全不吻合回 null 不盲取第一筆', () {
      final best =
          LyricsService.bestMatch(results, 'Nobody', 'Nothing Here');
      expect(best, isNull);
    });
    test('純歌名備援門檻 70：同名異曲無時長證據時不通過', () {
      const only = [
        LyricsSearchResult(
            artist: 'Other',
            track: 'Song',
            album: '',
            durationSec: 196,
            hasSynced: true),
      ];
      // 標題全合(50) + 同步(10) = 60，未達 70
      expect(
          LyricsService.bestMatch(only, 'The Artist', 'Song', minScore: 70),
          isNull);
      // 時長吻合 +20 => 80，通過
      expect(
          LyricsService.bestMatch(only, 'The Artist', 'Song',
              durationSec: 197, minScore: 70),
          isNotNull);
    });
  });

  group('artistVariants', () {
    test('完整名 -> feat 前 -> 第一位歌手，去重', () {
      expect(
          LrclibLyricsProvider.artistVariants('A feat. B, C'),
          ['A feat. B, C', 'A']);
      expect(LrclibLyricsProvider.artistVariants('A, B & C'),
          ['A, B & C', 'A']);
      expect(LrclibLyricsProvider.artistVariants('Solo'), ['Solo']);
    });
  });
}
