/// Jam 與播放器的窄介面埠（Phase 3-J1）：JamService 只認這個介面，
/// 不再 import PlayerController（解雙向 import 與 testMode 繞行）。
abstract class JamPlaybackPort {
  void setFollowMode(bool v);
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
