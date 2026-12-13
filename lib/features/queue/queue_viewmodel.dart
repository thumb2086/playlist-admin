import 'package:flutter/foundation.dart';
import '../../services/player_controller.dart';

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
