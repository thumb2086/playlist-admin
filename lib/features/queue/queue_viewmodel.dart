import 'dart:io';

import 'package:flutter/foundation.dart';
import '../../services/player_controller.dart';
import '../../services/stream_server.dart';

/// 佇列面板狀態（Phase 4）：訂閱 PlayerController 並轉呼佇列操作。
/// Screen 只渲染 titles/currentIndex 並回送事件（拖序/跳播/移除/清除）。
class QueueViewModel extends ChangeNotifier {
  QueueViewModel() {
    _ctrl.addListener(_onPlayer);
  }

  final PlayerController _ctrl = PlayerController.instance;

  List<String> get titles => _ctrl.queueTitles;
  int get currentIndex => _ctrl.index;
  String? coverAt(int i) => _ctrl.queueCoverAt(i);

  /// 第 i 首是否「離線可播」：佇列路徑是本機檔，或串流快取已有完整檔。
  /// 斷網時佇列照常出聲的判定就是它（純讀，不觸碰播放器狀態）。
  bool availableOffline(int i) {
    final paths = _ctrl.queue;
    if (i < 0 || i >= paths.length) return false;
    final p = paths[i];
    if (p.isEmpty) return false;
    if (File(p).existsSync()) return true;
    try {
      return StreamServer.instance.findCached(p) != null;
    } catch (_) {
      return false;
    }
  }

  void move(int oldIndex, int newIndex) =>
      _ctrl.moveInQueue(oldIndex, newIndex);
  void jump(int i) => _ctrl.jumpTo(i);
  void remove(int i) => _ctrl.removeFromQueue(i);
  void clear() => _ctrl.clearQueue();

  void _onPlayer() => notifyListeners();

  @override
  void dispose() {
    _ctrl.removeListener(_onPlayer);
    super.dispose();
  }
}
