import 'dart:async';
import 'dart:io' as io;
import '../services/discord_rpc_service.dart';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';

import '../services/config_service.dart';
import '../services/groq_service.dart';
import '../services/i18n.dart';
import '../services/log_manager.dart';
import '../services/media_session_service.dart';
import '../services/player_controller.dart';
import '../services/scrobble_service.dart';
import '../services/spotify_session.dart';
import '../services/startup_timing.dart';
import '../plugins/js_host/js_plugin_host.dart';

/// GUI 啟動順序集中點（Phase 5）：main 只留 CLI 分派與 runApp。
///
/// 順序修正（唯一行為差異）：MediaSessionService.init 移到
/// MediaKit.ensureInitialized + PlayerController.init 之後——它的 handler
/// 建構時會訂閱 PlayerController（連帶建立 PlayerCore 的 Player），舊順序
/// 靠 try/catch 吞錯 + 首幀後重試兜底；改順序後 handler 直接對已初始化的
/// controller 訂閱。非 Android 平台 init 本就 no-op。
/// 同步伺服器/隧道不在此啟動（維持 MainShell 非阻塞啟動，避免阻塞 runApp）。
Future<void> bootstrapGui({required void Function() ensureSingleInstance}) async {
  WidgetsFlutterBinding.ensureInitialized();
  // 手機版沉浸模式：狀態列與手勢列（含白色 pill）都藏，從邊緣往內滑
  // 才暫時顯示（immersive，sticky 在部分機型會留手勢線），桌面版不套用。
  if (!kIsWeb && (io.Platform.isAndroid || io.Platform.isIOS)) {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersive);
  }
  // 單一實例鎖（Win32 專用，實作留 main.dart）只在 Windows 桌面執行，手機跳過。
  if (!kIsWeb && io.Platform.isWindows) {
    ensureSingleInstance();
  }
  // R17 啟動計時：config 載入是首幀前同步等待的第一段，量起來。
  await StartupTiming.runAsync('config 載入', ConfigService.instance.load);
  final basePath = ConfigService.instance.config.basePath;
  if (basePath.isNotEmpty) {
    LogManager.instance.enable(basePath);
  }
  // 死開關接線：debug 模式控制 LogManager 是否寫 DEBUG 行。
  LogManager.instance.debugEnabled =
      ConfigService.instance.config.debugMode;
  // R17 啟動計時：config 載入發生在 LogManager 啟用前（無處可記），
  // 補一個累計里程碑讓它現形（main 進入 → 此處的差值即 config 載入）。
  StartupTiming.mark('config 載入完成');
  // JS 插件宿主（插件沙盒 Phase B）：非阻塞載入 <basePath>/plugins/，
  // 載入失敗只記 log，不影響啟動。
  if (basePath.isNotEmpty) {
    unawaited(JsPluginHost.instance
        .loadAll(basePath)
        .catchError((Object e) =>
            LogManager.instance.error('JS 插件宿主載入失敗: $e')));
  }
  // R17 啟動計時：Spotify session 載入（token 過期時內含同步等網路續期，
  // 是首幀前潛在阻塞點）、播放器初始化（media_kit＋mpv 啟動）各量一行。
  await StartupTiming.runAsync('Spotify session 載入',
      () => SpotifySession.instance.load());
  MediaKit.ensureInitialized();
  StartupTiming.run('播放器初始化', PlayerController.instance.init);
  // 等化器（Spotube #3289 同款）：setProperty 內建 waitForInitialization，
  // 在首次播放前先套好設定即可，af 屬性跨檔案持續。
  unawaited(PlayerController.instance.applyEqualizer());
  FlutterError.onError = (details) {
    LogManager.instance.error('FlutterError: ${details.exception}\n${details.stack}');
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    LogManager.instance.error('PlatformDispatcher: $error\n$stack');
    return true;
  };
  await StartupTiming.runAsync('Groq 金鑰接線', syncGroqKey);
  I18N.instance.setLanguage(ConfigService.instance.config.language);
  await StartupTiming.runAsync(
      '媒體工作階段初始化', MediaSessionService.init);
  // R11 Scrobble：掛 PlayerController tick＋連線翻轉接收。總開關關閉或
  // 沒填任何 token 時 tick 內直接返回（零網路請求），開關隨開隨生效。
  StartupTiming.run('Scrobble 掛線', ScrobbleService.instance.attach);
  // Discord Rich Presence（桌面）：依設定值接線；連線逾時由 service 內處理，
  // attach 失敗不影響啟動。
  if (io.Platform.isWindows || io.Platform.isLinux || io.Platform.isMacOS) {
    unawaited(DiscordRpcService.instance.attach(
      enabled: ConfigService.instance.config.discordPresenceEnabled,
      applicationId: ConfigService.instance.config.discordApplicationId,
    ));
  }
}

/// CLI 啟動：config 載入 + media_kit 初始化。
/// LUFS 步驟會透過 PlayerController 檢查「正在播放的檔案」，未初始化會丟
/// "MediaKit.ensureInitialized must be called before using any API"
/// → 4000+ 首全部跳過（GUI 在 bootstrapGui 有呼叫，CLI 之前漏了）。
Future<void> bootstrapCli({bool mediaKit = true}) async {
  await ConfigService.instance.load();
  // mediaKit=false 給純輸出路徑（--help／唯讀 --json）：media_kit 的註冊訊息
  // （package:media_kit_libs_windows_audio registered.）會污染 usage 與單行
  // JSON 輸出，而這些路徑不會碰播放器。
  if (mediaKit) {
    try {
      MediaKit.ensureInitialized();
    } catch (_) {}
  }
  // JS 插件宿主：CLI／引擎也要能用到插件來源（歌詞鏈等）。
  final basePath = ConfigService.instance.config.basePath;
  if (basePath.isNotEmpty) {
    await JsPluginHost.instance.loadAll(basePath).catchError((Object e) {
      LogManager.instance.error('JS 插件宿主載入失敗: $e');
    });
  }
}

/// Groq 金鑰接線（GUI 與 Podcast 管線共用）：env 優先，否則用 config。
/// env 有值時同步寫回 config（僅記憶體，未存檔）。
Future<void> syncGroqKey() async {
  await GroqService.instance.loadFromEnv();
  if (GroqService.instance.apiKey != null &&
      GroqService.instance.apiKey!.isNotEmpty) {
    ConfigService.instance.config.groqApiKey = GroqService.instance.apiKey!;
  } else if (ConfigService.instance.config.groqApiKey.isNotEmpty) {
    GroqService.instance.setApiKey(ConfigService.instance.config.groqApiKey);
  }
}
