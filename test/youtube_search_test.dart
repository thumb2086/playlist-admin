import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/chinese_converter.dart';
import 'package:playlist_admin/services/youtube_service.dart';

/// 下載搜尋防下錯首歌：標題核心吻合才算高分（實測案例）。
void main() {
  test('Fly Away Pt. 2 官方音訊高分、BOYNEXTDOOR 別首歌低分', () {
    const q = 'Fly Away Pt. 2 (feat. Summer Walker) - Wale, Summer Walker';
    final good = YoutubeService.scoreSearchEntry(q, {
      'title': 'Wale - Fly Away Pt. 2 ft. Summer Walker (Official Audio)',
      'channel': 'Wale',
    });
    final bad = YoutubeService.scoreSearchEntry(q, {
      'title': 'BOYNEXTDOOR (보이넥스트도어) - Fly Away (Official MV)',
      'channel': 'BOYNEXTDOOR',
    });
    expect(good, greaterThanOrEqualTo(90));
    expect(bad, lessThan(60));
  });

  test("Don't Wanna Lie 正確版高分、BIDO 別首歌低分", () {
    const q = "Don't Wanna Lie - 派偉俊, 8lak 張鈞, Hosea";
    final good = YoutubeService.scoreSearchEntry(q, {
      'title': "派偉俊 Patrick Brasca - Don't Wanna Lie (feat. 8lak, Hosea)",
      'channel': '派偉俊 Patrick Brasca',
    });
    final bad = YoutubeService.scoreSearchEntry(q, {
      'title': "Don't wanna",
      'channel': 'BIDO 曾愷妤',
    });
    expect(good, greaterThanOrEqualTo(60));
    expect(bad, lessThan(60));
  });

  test('全形括號與書名號不吞掉核心標題（棠棣賦 官方 MV）', () {
    const q = '棠棣賦（黎明曙光版） [電視劇《兩京十五日》主題曲] - 五月天 阿信';
    final good = YoutubeService.scoreSearchEntry(q, {
      'title':
          '五月天阿信 Ashin [ 棠棣賦 Blood Beyond Blood ] Official Music Video 黎明曙光版｜電視劇《兩京十五日》主題曲',
      'channel': '五月天阿信',
    });
    expect(good, greaterThanOrEqualTo(60));
  });

  test('別名查詢排在最前（エクレアボーイ → Eclair Boy 7co）', () {
    final qs = YoutubeService.buildQueries(
        'エクレアボーイ - 7co', {'エクレアボーイ': 'Eclair Boy'});
    expect(qs.first, 'Eclair Boy - 7co');
    expect(qs, contains('エクレアボーイ - 7co'));
  });

  test('簡體標題視為同一首（手卷烟 = 手卷煙）', () async {
    // 轉換器要載入才真的會轉；未載入時 toTraditional 原樣回傳。
    await ChineseConverter.instance.load();
    const q = '手卷煙 - Capper';
    final simp = YoutubeService.scoreSearchEntry(q, {
      'title': '手卷烟 Rollmantic Lyric Video',
      'channel': 'Capper',
    });
    expect(simp, greaterThanOrEqualTo(60));
  });
}
