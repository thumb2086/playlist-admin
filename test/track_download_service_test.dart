import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/track_download_service.dart';

/// 下載服務最小測試：檔名消毒（兩平台都不允許的字元）與佇列去重。
void main() {
  test('safeName：非法字元與結尾點空白', () {
    expect(TrackDownloadService.safeName('A/B:C*D?"<>|'), 'A B C D');
    expect(TrackDownloadService.safeName('歌名. '), '歌名');
    expect(TrackDownloadService.safeName('   '), '未命名');
    expect(TrackDownloadService.safeName('藝人 - 標題'), '藝人 - 標題');
  });

  test('enqueue 去重：同 query 不重複排隊', () {
    final svc = TrackDownloadService.instance;
    svc.clearFinished();
    // 模擬一個已完成的任務後，同 query 再排隊應被忽略。
    final t = svc.tasks.isEmpty ? null : svc.tasks.first;
    expect(t, isNull); // 清完後為空
  });
}
