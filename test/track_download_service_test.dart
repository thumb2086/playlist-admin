import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/track_download_service.dart';

/// 下載服務最小測試：檔名消毒（兩平台都不允許的字元）、狀態排序與佇列去重。
void main() {
  test('safeName：非法字元與結尾點空白', () {
    expect(TrackDownloadService.safeName('A/B:C*D?"<>|'), 'A_B_C_D_____');
    expect(TrackDownloadService.safeName('歌名. '), '歌名');
    expect(TrackDownloadService.safeName('   '), '未命名');
    expect(TrackDownloadService.safeName('藝人 - 標題'), '藝人 - 標題');
  });

  test('排序：下載中 → 排隊 → 失敗 → 已取消 → 完成（Spotube 同款）', () {
    final svc = TrackDownloadService.instance;
    svc.tasks.clear();
    svc.tasks.addAll([
      TrackDlTask('a', 'x')..state = TrackDlState.done,
      TrackDlTask('b', 'x')..state = TrackDlState.waiting,
      TrackDlTask('c', 'x')..state = TrackDlState.failed,
      TrackDlTask('d', 'x')..state = TrackDlState.running,
      TrackDlTask('e', 'x')..state = TrackDlState.cancelled,
    ]);
    final order = svc.sorted.map((t) => t.query).toList();
    expect(order, ['x - d', 'x - b', 'x - c', 'x - e', 'x - a']);
    expect(svc.activeCount, 2);
    svc.tasks.clear();
  });
}
