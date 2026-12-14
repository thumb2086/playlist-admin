import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:open_filex/open_filex.dart';
import 'version_checker.dart';

enum UpdateState { idle, downloading, ready, error }

class UpdateService extends ChangeNotifier {
  static final UpdateService _instance = UpdateService._();
  static UpdateService get instance => _instance;
  UpdateService._();

  UpdateState state = UpdateState.idle;
  VersionInfo? info;
  double progress = 0;
  int receivedBytes = 0;
  int totalBytes = 0;
  bool _cancelled = false;
  String? _savedPath;

  /// 人看的進度：有總量顯示「已下載 / 總量 MB · %」，看得出是不是卡住。
  String get progressLabel {
    String mb(int b) => (b / 1048576).toStringAsFixed(1);
    if (totalBytes > 0) {
      return '${mb(receivedBytes)} / ${mb(totalBytes)} MB · ${(progress * 100).toStringAsFixed(0)}%';
    }
    return '已下載 ${mb(receivedBytes)} MB';
  }

  Future<void> startDownload(VersionInfo info) async {
    if (info.downloadUrl == null) return;
    // 10 分鐘 timer 會重複觸發：下載中/已就緒不重下。
    if (state == UpdateState.downloading || state == UpdateState.ready) {
      return;
    }
    this.info = info;
    state = UpdateState.downloading;
    progress = 0;
    receivedBytes = 0;
    totalBytes = 0;
    _cancelled = false;
    notifyListeners();

    _savedPath = await VersionChecker.downloadUpdate(info.downloadUrl!,
      onProgress: (received, total) {
        receivedBytes = received;
        totalBytes = total;
        progress = total > 0 ? received / total : 0;
        notifyListeners();
      },
      isCancelled: () => _cancelled,
    );

    if (_cancelled) {
      state = UpdateState.idle;
      progress = 0;
      receivedBytes = 0;
      totalBytes = 0;
    } else if (_savedPath != null) {
      state = UpdateState.ready;
    } else {
      state = UpdateState.error;
    }
    notifyListeners();
    // 桌面全自動更新：下載完成稍等一下（讓進度停在 100%）就靜默安裝並重啟，
    // 免再按安裝精靈。Android 例外：系統安裝器一定要使用者親點，維持手動。
    if (state == UpdateState.ready &&
        !kIsWeb &&
        (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      unawaited(Future<void>.delayed(const Duration(milliseconds: 1200),
          () async {
        if (state == UpdateState.ready) await launchInstaller();
      }));
    }
  }

  /// Android：走系統安裝器（ACTION_VIEW + FileProvider，需 REQUEST_INSTALL_PACKAGES）。
  /// 桌面：直接跑 installer exe。
  Future<bool> launchInstaller() async {
    if (_savedPath == null || !File(_savedPath!).existsSync()) return false;
    if (!kIsWeb &&
        (Platform.isAndroid || Platform.isIOS)) {
      try {
        final r = await OpenFilex.open(
          _savedPath!,
          type: 'application/vnd.android.package-archive',
        );
        return r.type == ResultType.done;
      } catch (_) {
        return false;
      }
    }
    try {
      // 桌面全自動：per-user 安裝免提權，靜默安裝零按鍵；
      // 安裝完由 iss [Run] 自動拉起新版（已拿掉 skipifsilent）。
      await Process.start(_savedPath!, const [
        '/VERYSILENT',
        '/SUPPRESSMSGBOXES',
        '/NORESTART',
      ]);
      // Give the process a moment to start, then exit
      Future.delayed(const Duration(milliseconds: 500), () => exit(0));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 取消下載：旗標在下一個 chunk 被讀到後中止並刪檔，狀態回到 idle。
  /// （卡在無 chunk 的等待時，要等 stream timeout 才會真正結束。）
  void cancelDownload() {
    if (state != UpdateState.downloading) return;
    _cancelled = true;
  }

  void reset() {
    state = UpdateState.idle;
    info = null;
    progress = 0;
    receivedBytes = 0;
    totalBytes = 0;
    _cancelled = false;
    _savedPath = null;
    notifyListeners();
  }
}
