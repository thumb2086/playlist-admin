import 'dart:async';

import 'package:flutter/foundation.dart';
import '../../services/jam_service.dart';
import '../../services/player_controller.dart';

/// 一起聽頁面狀態（Phase 4）：房間狀態本身已在 JamService 單例（ChangeNotifier），
/// 本 VM 只做轉呼層：訂閱 JamService + PlayerController 並合併通知、
/// 搜尋 debounce 與加入中的 joining 旗標。
class JamViewModel extends ChangeNotifier {
  JamViewModel() {
    _jam.addListener(_onChanged);
    _player.addListener(_onChanged);
  }

  final JamService _jam = JamService.instance;
  final PlayerController _player = PlayerController.instance;
  Timer? _searchDebounce;
  bool joining = false;
  bool _disposed = false;

  JamService get jam => _jam;

  void _onChanged() => _notify();

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void onSearchChanged(String raw) {
    _searchDebounce?.cancel();
    final q = raw.trim();
    if (q.isEmpty) return;
    _searchDebounce = Timer(const Duration(milliseconds: 400), () {
      unawaited(_jam.search(q));
    });
  }

  Future<void> startHost(String name) => _jam.startHost(name: name);

  Future<void> connect({required String code, required String name}) async {
    joining = true;
    _notify();
    await _jam.connect(code: code, name: name);
    joining = false;
    _notify();
  }

  Future<void> leaveRoom() => _jam.leaveRoom();
  void togglePlay() => _jam.togglePlay();
  void toggleSkip() => _jam.toggleSkip();
  Future<void> hostAddTrack(Map<String, dynamic> raw) =>
      _jam.hostAddTrack(raw);
  void addTrackFromSearch(Map<String, dynamic> item) =>
      _jam.addTrackFromSearch(item);
  Future<void> hostPlayTrack(Map<String, dynamic> track) =>
      _jam.hostPlayTrack(track);
  void vote(String? trackId, int delta) => _jam.vote(trackId, delta);
  void removeTrack(String trackId) => _jam.removeTrack(trackId);
  void sendChat(String text) => _jam.sendChat(text);

  @override
  void dispose() {
    _disposed = true;
    _searchDebounce?.cancel();
    _jam.removeListener(_onChanged);
    _player.removeListener(_onChanged);
    super.dispose();
  }
}
