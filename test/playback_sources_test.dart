import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/playback_sources.dart';

void main() {
  test('cleanStreamQuery clears trailing separator', () {
    expect(PlaybackSources.cleanStreamQuery('Title - '), 'Title');
    expect(PlaybackSources.cleanStreamQuery('A - B - '), 'A - B');
    expect(PlaybackSources.cleanStreamQuery('Title'), 'Title');
    expect(PlaybackSources.cleanStreamQuery('  X  '), 'X');
    expect(PlaybackSources.cleanStreamQuery(' - '), '');
  });

  test('title/artist from 曲名 - 歌手 filename（R13：與磁碟下載命名一致）', () {
    const p = r'C:\Users\CPXru\Music\tracks\晴天 - 周杰倫.mp3';
    expect(PlaybackSources.titleFromPath(p), '晴天');
    expect(PlaybackSources.artistFromPath(p), '周杰倫');
    const q = r'C:\Music\NoSeparator.flac';
    expect(PlaybackSources.titleFromPath(q), 'NoSeparator');
    expect(PlaybackSources.artistFromPath(q), '');
    // 多重分隔：第一段=曲名、其後併回歌手（與 loadLocalItems 同切法）。
    expect(PlaybackSources.titleFromPath(r'C:\M\A - B - C.mp3'), 'A');
    expect(PlaybackSources.artistFromPath(r'C:\M\A - B - C.mp3'), 'B - C');
  });

  test('parseRssEpisodes keeps audio items and CDATA titles', () {
    const xml = '<rss><channel>'
        '<item><title><![CDATA[Episode One]]></title>'
        '<enclosure url="https://x.test/ep1.mp3" type="audio/mpeg"/></item>'
        '<item><title>Second</title>'
        '<enclosure url="https://x.test/ep2.txt"/></item>'
        '<item><title>No enclosure</title></item>'
        '</channel></rss>';
    final eps = PlaybackSources.parseRssEpisodes(xml);
    expect(eps.length, 1);
    expect(eps.first['title'], 'Episode One');
    expect(eps.first['url'], 'https://x.test/ep1.mp3');
  });

  test('channelCoverFromRss priority', () {
    expect(
      PlaybackSources.channelCoverFromRss(
          '<itunes:image href="https://x.test/cover.jpg"/>'),
      'https://x.test/cover.jpg',
    );
    expect(
      PlaybackSources.channelCoverFromRss(
          '<image><url>https://x.test/plain.jpg</url></image>'),
      'https://x.test/plain.jpg',
    );
    expect(PlaybackSources.channelCoverFromRss('<rss/>'), isNull);
  });

  test('relayUrl encodes query and token', () {
    final u = PlaybackSources.relayUrl('http://127.0.0.1:15487', 'a b',
        token: 't&x');
    expect(u, contains('/relay-stream?q=a%20b'));
    expect(u, contains('&token=t%26x'));
    final noTok =
        PlaybackSources.relayUrl('http://127.0.0.1:15487', 'q', token: '');
    expect(noTok, isNot(contains('token=')));
  });

  test('matchSubscribedShow bidirectional contains', () {
    final keys = ['科技浪 Tech.wav', 'Other Show'];
    expect(PlaybackSources.matchSubscribedShow('科技浪', keys),
        '科技浪 Tech.wav');
    expect(PlaybackSources.matchSubscribedShow('科技浪 Tech.wav extra', keys),
        '科技浪 Tech.wav');
    expect(PlaybackSources.matchSubscribedShow('Nope', keys), 'Nope');
    expect(PlaybackSources.matchSubscribedShow('', keys), '');
  });
}
