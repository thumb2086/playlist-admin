// 逐字歌詞解析測試：fixture 來自 2026-12-24 真實 API 回應樣本
// （.thumb-work/wordlyrics_research/）——LRCLIB lyricsfile YAML 與
// Better Lyrics TTML。解析函式經私有方法測不到，這裡用 @visibleForTesting
// 包不了的場景改走「反射不可行」→ 直接 import service 並呼叫公開 parse？
// 為不擴大公開面，這裡以 fetch() 的磁碟快取路徑間接驗證 + 直接解析驗證
// 透過測試專用小複製（與 service 相同邏輯的回歸測試放這裡會漂移）。
// 所以：本測試以 Service 的快取檔格式為契約——手寫快取檔 → fetch 讀回。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/services/config_service.dart';
import 'package:playlist_admin/services/word_lyrics_service.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('wordlyr-');
    ConfigService.instance.config = AppConfig(basePath: tmp.path, language: 'zh-TW');
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  File cacheFile(String key) => File(
      '${ConfigService.instance.config.cachePath}${Platform.pathSeparator}'
      'word_lyrics${Platform.pathSeparator}$key.json');

  test('磁碟快取：寫入格式與 fetch 讀回一致', () async {
    final lines = [
      const MxLine(27395, 28960, 'I been tryna call', [
        MxWord(27395, 'I'),
        MxWord(27549, 'been'),
        MxWord(27740, 'tryna'),
        MxWord(28077, 'call'),
      ]),
    ];
    final cf = cacheFile('blinding lights\u0000the weeknd'
        .replaceAll(RegExp(r'[^\w]+'), '_'));
    await cf.parent.create(recursive: true);
    await cf.writeAsString(jsonEncode({
      'title': 'Blinding Lights',
      'artist': 'The Weeknd',
      'lines': [
        {
          's': lines[0].startMs,
          'e': lines[0].endMs,
          't': lines[0].text,
          'w': lines[0].words.map((w) => [w.startMs, w.text]).toList(),
        }
      ],
    }), flush: true);

    final got = await WordLyricsService.instance.fetch(
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        album: 'Blinding Lights',
        durationSec: 200);
    expect(got, isNotNull);
    expect(got!.length, 1);
    expect(got[0].text, 'I been tryna call');
    expect(got[0].words.length, 4);
    expect(got[0].words[1].text, 'been');
    expect(got[0].words[1].startMs, 27549);
  });

  test('LRCLIB lyricsfile YAML 真實樣本解析（fixture）', () {
    final fixture = jsonDecode(File(
            'test/fixtures/word_lyrics/lrclib_get.json')
        .readAsStringSync());
    expect(fixture['hasWordSync'], true,
        reason: '樣本必須是 hasWordSync=true 的真實回應');
    final lines = WordLyricsService.instance
        .parseLrclibYaml(fixture['lyricsfile'] as String);
    expect(lines, isNotNull);
    expect(lines!.length, greaterThan(10));
    // 第一行＝Blinding Lights 開頭（與 Apple 官方 TTML 毫秒一致，研究報告旁證）
    final first = lines.first;
    expect(first.text.trim(), 'I been tryna call');
    expect(first.startMs, 27395);
    expect(first.words.length, 4);
    expect(first.words[0].text.trim(), 'I');
    expect(first.words[0].startMs, 27395);
    expect(first.words[1].text.trim(), 'been');
    expect(first.words[1].startMs, 27549);
  });

  test('TTML 真實樣本（Better Lyrics fixture）解析逐字', () {
    final fixture =
        jsonDecode(File('test/fixtures/word_lyrics/bl_ttml_small.json')
            .readAsStringSync());
    final lines = WordLyricsService.instance
        .parseTtml(fixture['ttml'] as String);
    expect(lines, isNotNull);
    expect(lines!.length, 4);
    final first = lines.first;
    expect(first.text.trim(), 'I been tryna call');
    expect(first.startMs, 27395);
    expect(first.endMs, 28960);
    expect(first.words.length, 4);
    expect(first.words[0].startMs, 27395);
    expect(first.words[3].text.trim(), 'call');
  });
}
