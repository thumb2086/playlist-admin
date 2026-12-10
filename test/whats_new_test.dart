import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/whats_new.dart';

void main() {
  group('cleanReleaseNotes', () {
    test('CI 產出的更新內容格式轉成條列', () {
      const body = '## 更新內容\n\n### 新增\n* 歌單封面同步\n\n'
          '### 修正\n* Gradle 簽名段落補上 import\n';
      expect(WhatsNew.cleanReleaseNotes(body), [
        '__H__更新內容',
        '__H__新增',
        '歌單封面同步',
        '__H__修正',
        'Gradle 簽名段落補上 import',
      ]);
    });

    test('GitHub 自動產生格式去掉 attribution 與貢獻者段', () {
      const body = "## What's Changed\n"
          '* feat(sync): 拉封面 by @thumb2086 in '
          'https://github.com/thumb2086/playlist-admin/commit/abc123\n'
          '* fix(cli): 修版本比對 by @thumb2086 in #42\n'
          '## New Contributors\n'
          '* @someone made their first contribution in #7\n'
          '**Full Changelog**: '
          'https://github.com/thumb2086/playlist-admin/compare/v1...v2\n';
      expect(WhatsNew.cleanReleaseNotes(body), [
        'feat(sync): 拉封面',
        'fix(cli): 修版本比對',
      ]);
    });

    test('空內文回空清單', () {
      expect(WhatsNew.cleanReleaseNotes(''), isEmpty);
      expect(WhatsNew.cleanReleaseNotes('  \n\n '), isEmpty);
    });
  });
}
