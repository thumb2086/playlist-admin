import 'package:media_kit/media_kit.dart';

/// media_kit Player 的薄封裝（Spotube AudioPlayerInterface 對應的 Flutter 版）。
/// 只管原生播放器實例與 mpv 屬性設定，不碰佇列/曲目狀態；
/// 其餘播放邏輯仍在 PlayerController（Phase 3 漸進拆分中）。
class PlayerCore {
  final Player player = Player();
  bool _volumeMaxRaised = false;

  /// mpv 預設 volume 上限 100：響度 boost 需要 >100%，把上限拉高（失敗不影響播放）。
  Future<void> raiseVolumeMax() async {
    if (_volumeMaxRaised) return;
    _volumeMaxRaised = true;
    try {
      await (player.platform as dynamic).setProperty('volume-max', '1000');
    } catch (_) {}
  }

  Future<void> setVolumePercent(double percent) => player.setVolume(percent);
}
