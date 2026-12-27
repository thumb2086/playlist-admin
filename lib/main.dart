import 'dart:convert';
import 'dart:ffi';
import 'dart:io' as io; // dk: Platform 與 Flutter 的 Platform 衝突，用別名
import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:win32/win32.dart';
import 'package:window_manager/window_manager.dart';
import 'app.dart';
import 'cli_main.dart' show runCli;
import 'core/bootstrap.dart';
import 'services/crash_report.dart';
import 'services/shutdown_flush.dart';
import 'services/whats_new.dart';
import 'services/media_session_service.dart';
import 'services/startup_timing.dart';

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

/// R37：全域崩潰攔截在 main() 第一行就裝（Zone／FlutterError／
/// PlatformDispatcher 三軌），不等 config／MediaKit／播放器初始化——
/// 啟動早期與 CLI 分支的例外也都會同步落 data/crashes/。
void main() => CrashReporter.instance.install(_main);

Future<void> _main() async {
  // R17 啟動計時錨點：第一次碰 StartupTiming 即開錶，之後的 mark 都是
  // 「距 main() 進入」的累計毫秒（DEBUG 級，release 且 debug 模式關時靜默）。
  StartupTiming.mark('main 進入');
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

  await bootstrapGui(ensureSingleInstance: _ensureSingleInstance);
  StartupTiming.mark('bootstrap 完成');
  // 桌面：window_manager 初始化（托盤「顯示視窗」與全域快捷鍵的視窗控制需要；
  // CLI 分支在上方已 exit，不會走到這裡）。
  if (!io.Platform.isAndroid && !io.Platform.isIOS) {
    await windowManager.ensureInitialized();
    // R9 關閉收尾：視窗 X 不直接關——setPreventClose 攔下，先落檔
    // （設定＋佇列斷點，逾時保護）再 destroy。掛在 ensureInitialized
    // 之後、runApp 之前：視窗一出現就受保護，不等第一幀。
    await ShutdownService.instance.init();
  }
  StartupTiming.mark('runApp 前');
  runApp(const PlaylistAdminApp());
  StartupTiming.mark('runApp 已返回');
  // R17 啟動計時：第一幀渲染完成的里程碑（排在最前，不影響後兩個回呼）。
  WidgetsBinding.instance.addPostFrameCallback(
      (_) => StartupTiming.mark('第一幀'));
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
