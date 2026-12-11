import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/cover_cache.dart';

/// 正規化要保留韓文/日文假名：刪掉會讓韓文標題變空、封面永遠配不到，
/// 快取 key 只剩歌手名互相撞名（ILLIT「체포하겠어」實測案例）。
void main() {
  test('韓文與假名標題不被刪光', () {
    expect(CoverCache.norm('체포하겠어'), '체포하겠어');
    expect(CoverCache.norm('체포하겠어 - ILLIT'), '체포하겠어illit');
    expect(CoverCache.norm('桜色 - RADWIMPS'), contains('桜色'));
    expect(CoverCache.norm('カタカナ'), 'カタカナ');
  });

  test('不同韓文歌的快取 key 不撞名', () {
    final a = CoverCache.key(null, '체포하겠어', 'ILLIT');
    final b = CoverCache.key(null, '다른노래', 'ILLIT');
    final c = CoverCache.key(null, 'Magnetic', 'ILLIT');
    expect(a, isNot(b));
    expect(a, isNot(c));
    expect(a, 't:체포하겠어illit');
  });

  test('英數與中文行為不變', () {
    expect(CoverCache.norm('Hello, World!'), 'helloworld');
    expect(CoverCache.norm('陽光彩虹小白馬'), '陽光彩虹小白馬');
  });
}
