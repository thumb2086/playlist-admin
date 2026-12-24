import 'package:media_kit/media_kit.dart';

/// media_kit Player 薄封装（Spotube AudioPlayerInterface 同款 Flutter 抽象）。
/// 只负责生態級供應與 mpv 屬性設置，重點在 crossfade/播放的狀態
/// 原始播放邏輯都在 PlayerController（Phase 3 拆解邏輯）。
/// crossfade（Spotube #3291 同款）：雙播放器交替，swapPlayer 後 player 回新位。
class PlayerCore {
  final Player _a = Player();
  final Player _b = Player();
  bool _useA = true;
  bool _volumeMaxRaised = false;

  /// 目前的活動播放器（crossfade 完成後 swapPlayer 會換人）。
  Player get player => _useA ? _a : _b;

  /// 另一顆（crossfade 淡入用）。
  Player get other => _useA ? _b : _a;

  /// crossfade 完成後交換：player 變成淡入中的新播放器。
  void swapPlayer() {
    _useA = !_useA;
  }

  /// mpv 預設 volume 上限 100：三倍 boost 需要 >100%，加高上限（不影響音質）。
  Future<void> raiseVolumeMax() async {
    if (_volumeMaxRaised) return;
    _volumeMaxRaised = true;
    for (final p in [_a, _b]) {
      try {
        await (p.platform as dynamic).setProperty('volume-max', '1000');
      } catch (_) {}
    }
  }

  Future<void> setVolumePercent(double percent) => player.setVolume(percent);

  /// 直接以 mpv 屬性設定音訊輸出裝置（raw 路徑，R3）：
  /// 不經 Player.setAudioDevice 的高階狀態同步，也不持久化——
  /// 還原持久化裝置失敗（已被拔除）把兩顆播放器退回 auto 時用。
  Future<void> setAudioDeviceRaw(String name) async {
    for (final p in [_a, _b]) {
      try {
        await (p.platform as dynamic).setProperty('audio-device', name);
      } catch (_) {}
    }
  }
}
