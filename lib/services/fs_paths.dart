import 'dart:io';

/// 平台路徑拼接（手機/桌面共用）：Android/iOS 上硬編碼 `\\` 會變成
/// 檔名的一部分（目錄建在奇怪位置、檔案永遠找不到）。
/// 全站新代碼走這裡；舊 `\\` 按「手機是否走得到」逐步替換。
String joinPath(String a, String b) {
  if (a.isEmpty) return b;
  if (b.isEmpty) return a;
  final sep = Platform.pathSeparator;
  final left = a.endsWith(sep) ? a.substring(0, a.length - 1) : a;
  final right = b.startsWith(sep) ? b.substring(1) : b;
  return '$left$sep$right';
}

/// 安全接合（SECURITY_PERF_REVIEW P1 防目錄穿越）：untrusted 是不可信、
/// 可含相對路徑的字串（m3u8 條目等），語意化解析（. 與 ..）後必須落在
/// root 之內，否則回 null（呼叫端略過該條目）。
///
/// [anchor]＝相對條目的解析基準（預設＝root）。實務上條目相對於
/// playlists 目錄（`../music/x.mp3`），但合法範圍是整個 basePath：
/// `safeJoinWithin(basePath, entry, anchor: playlistsPath)`。
/// `../../` 逃出 root、絕對路徑指到 root 外（含其他磁碟）一律被拒。
String? safeJoinWithin(String root, String untrusted, {String? anchor}) {
  if (untrusted.isEmpty) return null;
  final rootAbs = File(root).absolute.path;
  final anchorAbs = File(anchor ?? root).absolute.path;
  final isAbs = untrusted.startsWith(RegExp(r'([A-Za-z]:[\\/]|\\\\|/)'));
  final combined = isAbs ? untrusted : joinPath(anchorAbs, untrusted);
  String resolved;
  try {
    resolved = Uri.directory(combined).normalizePath().toFilePath();
  } catch (_) {
    return null;
  }
  // Uri.directory 會補尾分隔符（把輸入當目錄）：統一去掉，磁碟根（C:\）除外。
  final sep = Platform.pathSeparator;
  if (resolved.length > 3 && resolved.endsWith(sep)) {
    resolved = resolved.substring(0, resolved.length - 1);
  }
  bool within(String p) {
    String norm(String s) => s.replaceAll('/', sep).toLowerCase();
    final a = norm(p);
    final b = norm(rootAbs);
    return a == b || a.startsWith('$b$sep'.toLowerCase());
  }
  if (!within(resolved)) return null;
  return resolved;
}
