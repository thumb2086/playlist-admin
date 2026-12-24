import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/services/config_service.dart';
import 'package:playlist_admin/services/hotkey_service.dart';
import 'package:playlist_admin/services/tray_service.dart';

/// Windows 系統托盤＋全域快捷鍵：
/// config 兩個新開關的預設／持久化，以及 service 的平台守衛。
/// 測試宿主是 Windows，但 flutter_test 環境沒有真正的托盤／視窗，
/// 平台通道呼叫會丟 MissingPluginException——service 必須吞掉不炸。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    // 測試結束還原 config，避免影響其他測試（ConfigService 是單例）。
    ConfigService.instance.config = AppConfig(basePath: '', language: 'zh-TW');
  });

  group('config：托盤與全域快捷鍵開關', () {
    test('預設兩者皆開', () {
      final c = AppConfig(basePath: '', language: 'zh-TW');
      expect(c.trayEnabled, true);
      expect(c.globalHotkeysEnabled, true);
    });

    test('json 往返保留使用者設定（關→關）', () {
      final c = AppConfig(basePath: '', language: 'zh-TW')
        ..trayEnabled = false
        ..globalHotkeysEnabled = false;
      final back = AppConfig.fromJson(
          jsonDecode(jsonEncode(c.toJson())) as Map<String, dynamic>);
      expect(back.trayEnabled, false);
      expect(back.globalHotkeysEnabled, false);
    });

    test('舊設定檔缺欄位吃預設值（開）', () {
      final c = AppConfig.fromJson(<String, dynamic>{
        'basePath': '',
        'language': 'zh-TW',
      });
      expect(c.trayEnabled, true);
      expect(c.globalHotkeysEnabled, true);
    });
  });

  group('service：平台與開關守衛', () {
    test('關閉時 sync() 完全 no-op（不觸碰平台通道）', () async {
      ConfigService.instance.config = AppConfig(basePath: '', language: 'zh-TW')
        ..trayEnabled = false
        ..globalHotkeysEnabled = false;
      expect(TrayService.instance.isEnabled, false);
      expect(HotkeyService.instance.isEnabled, false);
      // 不丟例外即過：dispose/unregister 在未初始化時直接返回。
      await TrayService.instance.sync();
      await HotkeyService.instance.sync();
    });

    test('測試環境（無視窗）開啟時 init/register 不炸', () async {
      // 宿主是 Windows、config 開啟 → 走真正 init/register 路徑，
      // 平台通道 MissingPluginException 應被吞掉（托盤起不來不致命）。
      ConfigService.instance.config = AppConfig(basePath: '', language: 'zh-TW')
        ..trayEnabled = true
        ..globalHotkeysEnabled = true;
      await TrayService.instance.sync();
      await HotkeyService.instance.sync();
      // 再跑一次同步路徑（冪等）也不炸。
      await TrayService.instance.sync();
      await HotkeyService.instance.sync();
    });
  });
}
