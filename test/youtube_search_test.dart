import 'package:flutter_test/flutter_test.dart';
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
}
