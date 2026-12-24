import 'package:media_kit/media_kit.dart';

/// 音訊裝置還原的三態（R3：拔裝置情境的分支抽純函式，三案例單測）。
enum AudioDeviceRestoreStatus { found, missing, waiting }

/// 判斷持久化的音訊裝置（want）對照目前 mpv 裝置清單（devs）的狀態：
/// - [AudioDeviceRestoreStatus.waiting]：清單尚未就緒（mpv 非同步），
///   不能下結論，呼叫端稍後重試。
/// - [AudioDeviceRestoreStatus.found]：want 還在清單中，可以套用。
/// - [AudioDeviceRestoreStatus.missing]：清單已就緒但沒有 want
///   （裝置已被拔除），呼叫端退回系統預設播放並留下跡證，
///   不覆寫 config 的選擇（使用者可能稍後插回）。
AudioDeviceRestoreStatus audioDeviceRestoreStatus(
    String want, List<AudioDevice> devs) {
  if (devs.isEmpty) return AudioDeviceRestoreStatus.waiting;
  return devs.any((d) => d.name == want)
      ? AudioDeviceRestoreStatus.found
      : AudioDeviceRestoreStatus.missing;
}
