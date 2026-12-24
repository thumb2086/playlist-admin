import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:playlist_admin/services/audio_device_restore.dart';

/// R3：音訊裝置還原的分支判斷抽成純函式（want＋devs→三態），
/// 三案例單測——熱鍵佔用／拔裝置這類錯誤注入不可行，靠純函式鎖行為。
void main() {
  group('audioDeviceRestoreStatus：三分支', () {
    test('want 在清單中 → found（可套用）', () {
      final devs = [
        const AudioDevice('auto', ''),
        const AudioDevice('wasapi:喇叭', '喇叭'),
      ];
      expect(audioDeviceRestoreStatus('wasapi:喇叭', devs),
          AudioDeviceRestoreStatus.found);
    });

    test('清單已就緒但 want 不在 → missing（裝置已被拔除）', () {
      final devs = [
        const AudioDevice('auto', ''),
        const AudioDevice('wasapi:喇叭', '喇叭'),
      ];
      expect(audioDeviceRestoreStatus('wasapi:USB耳機', devs),
          AudioDeviceRestoreStatus.missing);
    });

    test('清單尚未就緒（mpv 非同步）→ waiting（稍後重試）', () {
      expect(audioDeviceRestoreStatus('wasapi:喇叭', const <AudioDevice>[]),
          AudioDeviceRestoreStatus.waiting);
    });
  });
}
