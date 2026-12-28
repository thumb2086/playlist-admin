import 'package:flutter_test/flutter_test.dart';

import 'package:playlist_admin/models/playlist_item.dart';

void main() {
  group('單集判別回歸（podcasts\\ 歌手空資料夾 bug，2026-12-28）', () {
    test('本地歌單歌曲（無 isrc、無 audioUrl）不是單集候選', () {
      // playlist_parser.loadLocalItems 產的形狀：name/artist/audioQuery，
      // 不帶 isrc/audioUrl。舊判別「無 ISRC 即單集」會誤判。
      const song = PlaylistItem(
        name: '晴天',
        artist: '周杰倫',
        audioQuery: '晴天 - 周杰倫',
      );
      expect(song.isEpisode, isFalse);
      final isCandidate = song.isEpisode ||
          (song.audioUrl != null && song.audioUrl!.isNotEmpty);
      expect(isCandidate, isFalse, reason: '歌曲絕不能走 podcast 下載路徑');
    });

    test('熱門曲目歌曲（isrc 空字串）不是單集候選', () {
      // spotify_library_viewmodel 實際產的形狀：isrc 是 ''.toString() 非 null。
      const song = PlaylistItem(
        name: 'ONE MORE TIME',
        artist: 'TRASH',
        audioQuery: 'ONE MORE TIME - TRASH',
        isrc: '',
      );
      expect(song.isEpisode, isFalse);
      final isCandidate = song.isEpisode ||
          (song.audioUrl != null && song.audioUrl!.isNotEmpty);
      expect(isCandidate, isFalse);
    });

    test('RSS 單集（isEpisode 旗標）是單集候選', () {
      const ep = PlaylistItem(
        name: 'EP123 某主題',
        artist: '科技浪 Tech.wav',
        audioQuery: 'EP123 某主題',
        audioUrl: 'https://example.com/ep123.mp3',
        isEpisode: true,
      );
      final isCandidate = ep.isEpisode ||
          (ep.audioUrl != null && ep.audioUrl!.isNotEmpty);
      expect(isCandidate, isTrue);
    });

    test('isEpisode 序列化：預設 false 省略、true 寫出、還原一致', () {
      const song = PlaylistItem(name: '歌', audioQuery: '歌');
      final songJson = song.toJson();
      expect(songJson.containsKey('isEpisode'), isFalse,
          reason: '舊佇列檔相容：false 不寫鍵');
      final songBack = PlaylistItem.fromJson(songJson);
      expect(songBack!.isEpisode, isFalse);

      const ep = PlaylistItem(
        name: '單集', audioQuery: '單集', isEpisode: true,
      );
      final epJson = ep.toJson();
      expect(epJson['isEpisode'], isTrue);
      final epBack = PlaylistItem.fromJson(epJson);
      expect(epBack!.isEpisode, isTrue);
    });

    test('舊版佇列檔（無 isEpisode 鍵）還原為 false——不誤判舊資料', () {
      final legacy = {
        'name': '舊歌',
        'artist': '某歌手',
        'durationMs': 200000,
        'audioQuery': '舊歌 - 某歌手',
      };
      final item = PlaylistItem.fromJson(legacy);
      expect(item, isNotNull);
      expect(item!.isEpisode, isFalse);
    });
  });
}
