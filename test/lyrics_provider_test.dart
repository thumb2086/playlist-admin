import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:playlist_admin/plugins/providers/lyrics_provider.dart';
import 'package:playlist_admin/services/lyrics_service.dart';

/// LRCLib 的 duration 是浮點數（292.0）：舊寫法 `as int?` 會拋例外被
/// catch 吞掉，整首歌詞回 null（電腦+手機都無法載入的主因）。
void main() {
  test('provider: duration 浮點數時回傳同步歌詞不丟例外', () async {
    final client = MockClient((req) async {
      return http.Response(
        jsonEncode({
          'trackName': '愛人錯過',
          'artistName': '告五人',
          'albumName': '我肯定在幾百年前就說過愛你',
          'duration': 292.0,
          'syncedLyrics': '[00:01.00]測試歌詞',
          'plainLyrics': '測試歌詞',
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    final r = await http.runWithClient(
      () => LrclibLyricsProvider()
          .fetch('告五人', '愛人錯過', interactive: true),
      () => client,
    );
    expect(r, isNotNull);
    expect(r!.hasSynced, isTrue);
    expect(r.durationSec, 292);
  });

  test('search: duration 浮點數不丟例外', () async {
    final client = MockClient((req) async {
      return http.Response(
        jsonEncode([
          {
            'artistName': '告五人',
            'trackName': '愛人錯過',
            'albumName': 'x',
            'duration': 318.0,
            'syncedLyrics': '[00:01.00]a',
          },
        ]),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    final res = await http.runWithClient(
      () => LyricsService.instance.search('告五人 愛人錯過'),
      () => client,
    );
    expect(res, hasLength(1));
    expect(res.first.durationSec, 318);
  });
}
