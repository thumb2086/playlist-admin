import 'dart:convert';
import 'dart:ffi';
import 'dart:io' as io; // dk: Platform 與 Flutter 的 Platform 衝突，用別名
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:win32/win32.dart';
import 'package:media_kit/media_kit.dart';
import 'app.dart';
import 'cli_main.dart' show runCli;
import 'services/config_service.dart';
import 'services/groq_service.dart';
import 'services/i18n.dart';
import 'services/log_manager.dart';
import 'services/spotify_session.dart';
import 'services/player_controller.dart';
import 'services/whats_new.dart';
import 'services/media_session_service.dart';

int _foundHwnd = 0;

int _enumFindFlutter(int h, int _) {
  final len = GetWindowTextLength(h) + 1;
  final buf = calloc<Uint16>(len);
  GetWindowText(h, buf.cast<Utf16>(), len);
  final title = buf.cast<Utf16>().toDartString();
  calloc.free(buf);
  if (title.toLowerCase().contains('playlist') || title.contains('播放清單')) {
    _foundHwnd = h;
    return FALSE;
  }
  return TRUE;
}

void _bringToFront() {
  _foundHwnd = 0;
  final callback = Pointer.fromFunction<WNDENUMPROC>(_enumFindFlutter, FALSE);
  EnumWindows(callback, 0);
  if (_foundHwnd != 0) {
    if (IsIconic(_foundHwnd) != 0) ShowWindow(_foundHwnd, SW_RESTORE);
    SetForegroundWindow(_foundHwnd);
  }
}

io.RandomAccessFile? _lockFile;

void _ensureSingleInstance() {
  final lockPath = '${io.Directory.systemTemp.path}\\PlaylistAdmin.lock';
  try {
    _lockFile = io.File(lockPath).openSync(mode: io.FileMode.write);
    _lockFile!.lockSync();
  } catch (_) {
    _bringToFront();
    io.exit(0);
  }
}

/// CLI args are delivered via the PA_CLI_ARGS environment variable
/// (JSON array): Flutter's Dart `Platform.executableArguments` is empty in
/// release on this SDK, so the `playlist-admin` npm wrapper passes args
/// through env instead. Kept in the app so GUI and CLI share one binary.
List<String> _cliArgs() {
  final raw = io.Platform.environment['PA_CLI_ARGS'];
  if (raw == null || raw.trim().isEmpty) return const [];
  try {
    final list = (jsonDecode(raw) as List<dynamic>).cast<String>();
    return list;
  } catch (_) {
    return raw.split(' ').where((s) => s.isNotEmpty).toList();
  }
}

void main() async {
  // Single binary, three surfaces:
  // 1. GUI (default, no args)
  // 2. CLI (PA_CLI_ARGS with commands like pipeline, status, podcast...)
  // 3. TUI (PA_CLI_ARGS = ["tui"])
  final args = _cliArgs();
  if (args.isNotEmpty) {
    if (args.first == 'tui') {
      io.stdout.writeln('TUI 已全面改用 OpenTUI，請執行：playlist-admin tui（npm 啟動器）或 bun run tui-opentui/index.ts');
      io.exit(0);
    }
    await runCli(args);
    // The runner keeps a window message loop alive even without runApp —
    // force-exit so the CLI returns to the caller.
    io.exit(0);
  }

  WidgetsFlutterBinding.ensureInitialized();
  // 手機版沉浸模式：狀態列與手勢列（含白色 pill）都藏，從邊緣往內滑
  // 才暫時顯示（immersive，sticky 在部分機型會留手勢線），桌面版不套用。
  if (!kIsWeb && (io.Platform.isAndroid || io.Platform.isIOS)) {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersive);
  }
  // Android 系統媒體控制面板（通知欄/鎖屏）：接上 audio_service。
  await MediaSessionService.init();
  // 單一實例鎖（Win32 專用）只在 Windows 桌面執行，手機上跳過。
  if (!kIsWeb && io.Platform.isWindows) {
    _ensureSingleInstance();
  }
  await ConfigService.instance.load();
  final basePath = ConfigService.instance.config.basePath;
  if (basePath.isNotEmpty) {
    LogManager.instance.enable(basePath);
  }
  // 死開關接線：debug 模式控制 LogManager 是否寫 DEBUG 行。
  LogManager.instance.debugEnabled =
      ConfigService.instance.config.debugMode;
  await SpotifySession.instance.load();
  MediaKit.ensureInitialized();
  PlayerController.instance.init();
  FlutterError.onError = (details) {
    LogManager.instance.error('FlutterError: ${details.exception}\n${details.stack}');
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    LogManager.instance.error('PlatformDispatcher: $error\n$stack');
    return true;
  };
  await GroqService.instance.loadFromEnv();
  if (GroqService.instance.apiKey != null && GroqService.instance.apiKey!.isNotEmpty) {
    ConfigService.instance.config.groqApiKey = GroqService.instance.apiKey!;
  } else if (ConfigService.instance.config.groqApiKey.isNotEmpty) {
    GroqService.instance.setApiKey(ConfigService.instance.config.groqApiKey);
  }
  I18N.instance.setLanguage(ConfigService.instance.config.language);
  runApp(const PlaylistAdminApp());
  // 第一幀後請求通知權限（Android 13+ 媒體面板需要，沒授權通知欄不會出現）。
  WidgetsBinding.instance.addPostFrameCallback(
      (_) => MediaSessionService.requestNotificationPermission());
  // 更新後首次啟動：跳一次「這次更新了什麼」。
  // 必須等第一個 frame，否則在 build 期間 showDialog 會炸。
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final ctx = navigatorKey.currentContext;
    if (ctx != null) WhatsNew.show(ctx);
  });
}
