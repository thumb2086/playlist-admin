import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:window_manager/window_manager.dart';

/// 迷你模式（R24）：主窗縮小成「帶框置頂小窗」（360×140），播放不中斷，
/// 再按一次／托盤「返回完整視窗」還原原尺寸與位置。
///
/// 形態判定（R24 原始碼查證）：window_manager 0.5.2 的 `setAsFrameless`
/// 原生端 `is_frameless_` **單向不可逆**（只有設 true 的路徑、沒有反設），
/// 退出迷你後無法還原主窗系統邊框，因此不做無邊框小條——採帶框形態。
/// 視窗可拖曳由系統邊框提供，不需要 DragToMoveArea。
///
/// - 迷你模式是 session 狀態：不寫 config，App 重啟回主窗。
/// - 只在桌面生效（手機 no-op）。
class MiniModeService with ChangeNotifier {
  static final MiniModeService instance = MiniModeService._();
  MiniModeService._();

  /// 帶框小窗的目標尺寸。
  static const Size miniSize = Size(360, 140);

  Rect? _savedBounds;
  bool _savedMaximized = false;
  bool _active = false;
  bool _busy = false;

  bool get isSupported => !kIsWeb && (Platform.isWindows || Platform.isMacOS);
  bool get active => _active;

  /// 還原計畫（純函式，供測試）：進迷你前若為最大化，退出時鋪回最大化；
  /// 否則 setBounds 還原原位置與尺寸。
  static MiniRestorePlan restorePlanFor(Rect bounds, bool wasMaximized) {
    if (wasMaximized) return const MiniRestorePlan.remaximize();
    if (bounds.isEmpty || bounds.width < 50 || bounds.height < 50) {
      return const MiniRestorePlan.keepCurrent();
    }
    return MiniRestorePlan.restore(bounds);
  }

  Future<void> toggle() => active ? exitMini() : enterMini();

  Future<void> enterMini() async {
    if (!isSupported || _active || _busy) return;
    _busy = true;
    try {
      _savedBounds = await windowManager.getBounds();
      _savedMaximized = await windowManager.isMaximized();
      await windowManager.setAlwaysOnTop(true);
      await windowManager.setSize(miniSize);
      _active = true;
      notifyListeners();
    } catch (_) {
      // 視窗操作失敗（極少見）不擋播放——維持主窗狀態就好。
      _active = false;
    } finally {
      _busy = false;
    }
  }

  Future<void> exitMini() async {
    if (!isSupported || !_active || _busy) return;
    _busy = true;
    try {
      await windowManager.setAlwaysOnTop(false);
      final plan =
          restorePlanFor(_savedBounds ?? Rect.zero, _savedMaximized);
      switch (plan.kind) {
        case MiniRestoreKind.remaximize:
          await windowManager.maximize();
          break;
        case MiniRestoreKind.setBounds:
          await windowManager.setBounds(plan.bounds!);
          break;
        case MiniRestoreKind.keepCurrent:
          break; // 沒有可信的保存值，就留在小窗尺寸（罕見路徑）
      }
      _active = false;
      _savedBounds = null;
      _savedMaximized = false;
      notifyListeners();
    } catch (_) {
      // 還原失敗至少把 active 關掉，UI 回主殼；視窗尺寸交給使用者手動調。
      _active = false;
      _savedBounds = null;
      _savedMaximized = false;
      notifyListeners();
    } finally {
      _busy = false;
    }
  }
}

enum MiniRestoreKind { remaximize, setBounds, keepCurrent }

class MiniRestorePlan {
  final MiniRestoreKind kind;
  final Rect? bounds;
  const MiniRestorePlan.remaximize()
      : kind = MiniRestoreKind.remaximize,
        bounds = null;
  const MiniRestorePlan.restore(this.bounds)
      : kind = MiniRestoreKind.setBounds;
  const MiniRestorePlan.keepCurrent()
      : kind = MiniRestoreKind.keepCurrent,
        bounds = null;
}
