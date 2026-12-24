import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hotkey_manager/hotkey_manager.dart';

import 'config_service.dart';
import 'player_controller.dart';

/// Windows 全域快捷鍵（視窗沒焦點也生效）：
/// - `Ctrl+Alt+P`：播放／暫停
/// - `Ctrl+Alt+←`：上一首
/// - `Ctrl+Alt+→`：下一首
///
/// 與 SMTC 的系統媒體鍵互不衝突（SMTC 吃媒體鍵，這裡是自訂組合鍵）。
/// 僅 Windows 註冊；其他平台與 `globalHotkeysEnabled=false` 時全 no-op。
class HotkeyService {
  static final HotkeyService instance = HotkeyService._();
  HotkeyService._();

  static const playPauseId = 'pa_hotkey_play_pause';
  static const prevId = 'pa_hotkey_prev';
  static const nextId = 'pa_hotkey_next';

  bool _registered = false;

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
    try {
      final modifiers = [HotKeyModifier.control, HotKeyModifier.alt];
      await hotKeyManager.register(
        HotKey(
          identifier: playPauseId,
          key: PhysicalKeyboardKey.keyP,
          modifiers: modifiers,
        ),
        keyDownHandler: (_) => PlayerController.instance.togglePlay(),
      );
      await hotKeyManager.register(
        HotKey(
          identifier: prevId,
          key: PhysicalKeyboardKey.arrowLeft,
          modifiers: modifiers,
        ),
        keyDownHandler: (_) => PlayerController.instance.previous(),
      );
      await hotKeyManager.register(
        HotKey(
          identifier: nextId,
          key: PhysicalKeyboardKey.arrowRight,
          modifiers: modifiers,
        ),
        keyDownHandler: (_) => PlayerController.instance.next(),
      );
    } catch (_) {
      // 註冊失敗不致命（組合鍵被其他程式佔用、測試環境沒有平台通道）。
      _registered = false;
      try {
        await hotKeyManager.unregisterAll();
      } catch (_) {}
    }
  }

  Future<void> _unregister() async {
    if (!_registered) return;
    _registered = false;
    try {
      await hotKeyManager.unregisterAll();
    } catch (_) {}
  }
}
