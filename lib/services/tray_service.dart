import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'config_service.dart';
import 'player_controller.dart';
import 'shutdown_flush.dart';
import 'mini_mode.dart';

/// Windows 系統托盤（Spotube 桌面同款）：常駐圖示＋快速播放控制。
///
/// - 僅 Windows 初始化；其他平台與 `trayEnabled=false` 時全 no-op。
/// - 不改 PlayerController 行為：只讀 `title`／`artist`／`isPlaying`，
///   只呼叫 `togglePlay()`／`next()`／`previous()`。
/// - 單一實例（main.dart 的鎖檔）不受影響：這裡只操作自己這個視窗。
class TrayService with TrayListener {
  static final TrayService instance = TrayService._();
  TrayService._();

  bool _inited = false;

  bool get isSupported => !kIsWeb && Platform.isWindows;
  bool get isEnabled =>
      isSupported && ConfigService.instance.config.trayEnabled;

  /// 依 config 現值啟用／停用（App 啟動與設定頁切換都呼叫這個）。
  Future<void> sync() async {
    if (isEnabled) {
      await init();
    } else {
      await dispose();
    }
  }

  Future<void> init() async {
    if (!isSupported || _inited) return;
    _inited = true;
    try {
      trayManager.addListener(this);
      await trayManager.setIcon('assets/app_icon.ico');
      await trayManager.setToolTip('playlist-admin');
      await trayManager.setContextMenu(Menu(items: _menuItems()));
      // 曲目／播放狀態變更時刷新選單（成功建立托盤之後才掛 listener，
      // 測試環境在 setIcon 就會失敗，不會走到這裡）。
      PlayerController.instance.addListener(_refresh);
      // R24：迷你模式進出時，托盤選單文字要跟著切換。
      MiniModeService.instance.addListener(_refresh);
    } catch (_) {
      // 托盤起不來不致命（測試環境、無視窗模式）。
      _inited = false;
      try {
        trayManager.removeListener(this);
      } catch (_) {}
    }
  }

  Future<void> dispose() async {
    if (!_inited) return;
    _inited = false;
    try {
      PlayerController.instance.removeListener(_refresh);
    } catch (_) {}
    try {
      MiniModeService.instance.removeListener(_refresh);
    } catch (_) {}
    trayManager.removeListener(this);
    try {
      await trayManager.destroy();
    } catch (_) {}
  }

  /// 從托盤離開 App：先拆托盤，再走 R9 關閉收尾——與視窗 X 同一條
  /// 路徑（設定＋佇列斷點落檔，逾時保護後 destroy；原 R3 的 save
  /// flush 由收尾函式負責，兩個關閉入口行為一致）。鎖檔由 OS 在
  /// 行程結束時釋放。
  Future<void> exitApp() async {
    await dispose();
    await ShutdownService.instance.flushAndDestroy();
  }

  static const _kShow = 'tray_show';
  static const _kPlayPause = 'tray_play_pause';
  static const _kPrev = 'tray_prev';
  static const _kNext = 'tray_next';
  static const _kMini = 'tray_mini';
  static const _kExit = 'tray_exit';

  List<MenuItem> _menuItems() {
    final pc = PlayerController.instance;
    final label = pc.title.trim();
    return [
      // 目前曲目（唯讀列；沒播歌時不顯示）。
      if (label.isNotEmpty)
        MenuItem(key: 'tray_now', label: label, disabled: true),
      MenuItem(key: _kShow, label: '顯示視窗'),
      MenuItem(key: _kPlayPause, label: pc.isPlaying ? '暫停' : '播放'),
      MenuItem(key: _kPrev, label: '上一首'),
      MenuItem(key: _kNext, label: '下一首'),
      // R24 迷你模式：依目前狀態切換選單文字（純函式供測試）。
      MenuItem(key: _kMini, label: miniMenuLabel(MiniModeService.instance.active)),
      MenuItem.separator(),
      MenuItem(key: _kExit, label: '離開'),
    ];
  }

  Future<void> _refresh() async {
    if (!_inited) return;
    try {
      await trayManager.setContextMenu(Menu(items: _menuItems()));
    } catch (_) {}
  }

  @override
  void onTrayIconMouseDown() {
    // 左鍵單擊＝顯示視窗（右鍵彈選單；此版本無雙擊事件）。
    // 迷你模式下左鍵＝回完整視窗（使用者的直覺行為）。
    _showWindow();
  }

  @override
  void onTrayIconRightMouseDown() {
    try {
      trayManager.popUpContextMenu();
    } catch (_) {}
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    final pc = PlayerController.instance;
    switch (menuItem.key) {
      case _kShow:
        _showWindow();
        break;
      case _kPlayPause:
        pc.togglePlay();
        _refresh();
        break;
      case _kPrev:
        pc.previous();
        break;
      case _kNext:
        pc.next();
        break;
      case _kMini:
        MiniModeService.instance.toggle();
        break;
      case _kExit:
        exitApp();
        break;
    }
  }

  void _showWindow() {
    final mini = MiniModeService.instance;
    if (mini.active) {
      // 迷你模式：左鍵／「顯示視窗」＝先回完整視窗再顯示。
      mini.exitMini().then((_) {
        try {
          windowManager.show(inactive: false);
          windowManager.focus();
        } catch (_) {}
      });
      return;
    }
    try {
      windowManager.show(inactive: false);
      windowManager.restore();
      windowManager.focus();
    } catch (_) {}
  }
}

/// 托盤選單的迷你模式文字（純函式，供測試）。
String miniMenuLabel(bool active) => active ? '返回完整視窗' : '迷你模式';
