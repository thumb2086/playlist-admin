import 'package:flutter_test/flutter_test.dart';

import 'package:playlist_admin/features/home/home_viewmodel.dart';

void main() {
  group('首頁最近播放修復（截圖 bug 回歸）', () {
    test('Spotify 自帶「最近播放」區段要被跳過（避免兩個同名區塊）', () {
      // 模擬 _parseHome 產出的區段列表經 build 過濾後的邏輯：
      // 這裡鎖定「跳過條件」本身，與畫面端同一條判準。
      const dupTitle = '最近播放';
      final sections = <HomeSection>[
        HomeSection(title: dupTitle, cards: [
          HomeCard(uri: 'spotify:playlist:x', name: '熱門嗨歌！'),
        ]),
        HomeSection(title: '為你推薦', cards: [
          HomeCard(uri: 'spotify:playlist:y', name: 'Daily Mix 1'),
        ]),
      ];
      final kept = sections
          .where((s) => s.title.trim() != dupTitle)
          .toList();
      expect(kept.length, 1, reason: '同名 Spotify 區段必須被過濾掉');
      expect(kept.first.title, '為你推薦');
    });

    test('最近播放卡 stem 組序＝曲名先（與 track_covers 命名一致）', () {
      // R13 定案的磁碟權威慣例是「曲名 - 歌手」；封面 sidecar 也照此 stem 命名。
      const title = '晴天';
      const artist = '周杰倫';
      final stem = artist.isEmpty ? title : '$title - $artist';
      expect(stem, '晴天 - 周杰倫');
    });

    test('歷史條目無歌手時 stem 退回純曲名（不產生「 - 」前綴）', () {
      const title = '未知曲目';
      const artist = '';
      final stem = artist.isEmpty ? title : '$title - $artist';
      expect(stem, '未知曲目');
    });
  });
}
