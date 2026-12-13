/// Jam 命令閘門快照（Phase 3-J2）：由 JamService 推送，取代 PlayerController
/// 對 JamService.instance 模式的直接 poll。none=本地控制照常；
/// follower=成員（控制動作改送 relay）；host=房主且房間正在播。
enum JamGateMode { none, host, follower }

/// Jam 與播放器的窄介面埠（Phase 3-J1）：JamService 只認這個介面，
/// 不再 import PlayerController（解雙向 import 與 testMode 繞行）。
abstract class JamPlaybackPort {
  void setGateMode(JamGateMode mode);
  void registerJamHandlers({
    required void Function() onNext,
    required void Function() onPrevious,
    required void Function() onTogglePlay,
    required void Function(Duration pos) onSeek,
  });
  Future<void> playJamUrl(String url,
      {String? title, String? artist, String? coverUrl});
  Future<void> resume();
  Future<void> pause();
  Future<void> stop();
  Future<void> seekLocal(Duration pos);
  bool get isPlaying;
  Duration get position;
  String get title;
}
