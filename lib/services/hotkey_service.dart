import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hotkey_manager/hotkey_manager.dart';

import 'config_service.dart';
import 'log_manager.dart';
import 'player_controller.dart';
import 'mini_mode.dart';

/// 組「全域快捷鍵註冊失敗」的中文錯誤訊息（純函式，單測格式用；
/// hotKeyManager 是真單例，錯誤注入不可行，訊息組字抽這裡測）。
String hotkeyErrorMessage(String keyLabel) =>
    '全域快捷鍵註冊失敗（可能被其他程式佔用）：$keyLabel';

/// Windows 全域快捷鍵（視窗沒焦點也生效）：
/// - `Ctrl+Alt+P`：播放／暫停
/// - `Ctrl+Alt+←`：上一首
/// - `Ctrl+Alt+→`：下一首
/// - `Ctrl+Alt+M`：迷你模式切換（R24）
///
/// 與 SMTC 的系統媒體鍵互不衝突（SMTC 吃媒體鍵，這裡是自訂組合鍵）。
/// 僅 Windows 註冊；其他平台與 `globalHotkeysEnabled=false` 時全 no-op。
class HotkeyService {
  static final HotkeyService instance = HotkeyService._();
  HotkeyService._();

  static const playPauseId = 'pa_hotkey_play_pause';
  static const prevId = 'pa_hotkey_prev';
  static const nextId = 'pa_hotkey_next';
  static const miniId = 'pa_hotkey_mini';

  bool _registered = false;

  /// 最近一次註冊失敗的說明；成功註冊時清為 null。
  /// 設定頁「系統整合」區在快捷鍵 toggle 下方顯示這行小字（R3）。
  String? lastRegisterError;

  bool get isSupported => !kIsWeb && Platform.isWindows;
  bool get isEnabled =>
      isSupported && ConfigService.instance.config.globalHotkeysEnabled;

  /// 依 config 現值註冊／解除（App 啟動與設定頁切換都呼叫這個）。
  Future<void> sync() async {
    if (isEnabled) {
      await _register();
    } else {
      await _unregister();
    }
  }

  /// App 關閉時解除（不論 config，服務內部已防重複）。
  Future<void> shutdown() async => await _unregister();

  Future<void> _register() async {
    if (!isSupported || _registered) return;
    _registered = true;
    // 逐鍵註冊：哪個組合鍵被佔用就記哪個（R3：失敗不再靜默吞掉）。
    final failed = <String>[];
    final modifiers = [HotKeyModifier.control, HotKeyModifier.alt];
    Future<void> one(String id, PhysicalKeyboardKey key, String label,
        void Function() action) async {
      try {
        await hotKeyManager.register(
          HotKey(identifier: id, key: key, modifiers: modifiers),
          keyDownHandler: (_) => action(),
        );
      } catch (_) {
        failed.add(label);
      }
    }

    await one(playPauseId, PhysicalKeyboardKey.keyP, 'Ctrl+Alt+P',
        () => PlayerController.instance.togglePlay());
    await one(prevId, PhysicalKeyboardKey.arrowLeft, 'Ctrl+Alt+←',
        () => PlayerController.instance.previous());
    await one(nextId, PhysicalKeyboardKey.arrowRight, 'Ctrl+Alt+→',
        () => PlayerController.instance.next());
    // R24：迷你模式切換（與既有組合同 modifiers，不撞 Intel 旋轉鍵——
    // 那是 Ctrl+Alt+方向，此處是字母 M）。
    await one(miniId, PhysicalKeyboardKey.keyM, 'Ctrl+Alt+M',
        () => MiniModeService.instance.toggle());

    if (failed.isEmpty) {
      lastRegisterError = null;
      return;
    }
    // 註冊失敗不致命（組合鍵被其他程式佔用、測試環境沒有平台通道）：
    // 拆乾淨，並留下可見訊息（設定頁小字＋日誌）。
    _registered = false;
    lastRegisterError = hotkeyErrorMessage(failed.join('、'));
    LogManager.instance.error(lastRegisterError!);
    try {
      await hotKeyManager.unregisterAll();
    } catch (_) {}
  }

  Future<void> _unregister() async {
    if (!_registered) return;
    _registered = false;
    try {
      await hotKeyManager.unregisterAll();
    } catch (_) {}
  }
}
