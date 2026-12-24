import 'dart:io';

/// 用外部瀏覽器開啟 URL（桌面）。
///
/// 不走 `cmd /c start`：cmd.exe 是 shell，即使用 list 傳參仍會被它的
/// 特殊字元（&、^、%…）解析（經典注入面，SECURITY_PERF_REVIEW 指出）。
/// 改用 explorer.exe（Windows）把 URL 當 argv 直接開預設瀏覽器，
/// 並先驗 scheme 只允許 http/https。手機端維持 no-op（舊行為本來就
/// 只在桌面生效）。
class UrlOpener {
  UrlOpener._();

  /// 只接受 http/https 且有 host 的 URL。
  static bool isHttpUrl(String url) {
    final u = Uri.tryParse(url);
    return u != null &&
        (u.scheme == 'http' || u.scheme == 'https') &&
        u.host.isNotEmpty;
  }

  static Future<void> open(String url) async {
    if (!isHttpUrl(url)) return;
    try {
      if (Platform.isWindows) {
        await Process.run('explorer', [url]);
      } else if (Platform.isMacOS) {
        await Process.run('open', [url]);
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', [url]);
      }
    } catch (_) {}
  }
}
