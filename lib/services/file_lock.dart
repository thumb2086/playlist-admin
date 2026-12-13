import 'dart:io';

/// 統一檔案鎖（原本 snapshot/lufs/cover/stream/podcast 五處各一份相同忙等實作）。
/// 語意與舊實作一致：最多等 50x100ms 建立鎖檔，逾時仍執行 action，結束刪鎖。
class FileLock {
  static Future<T> withLock<T>(
      File lockFile, Future<T> Function() action) async {
    const maxRetries = 50;
    for (int i = 0; i < maxRetries; i++) {
      if (!await lockFile.exists()) {
        try {
          await lockFile.create(recursive: true);
          break;
        } catch (_) {}
      }
      await Future.delayed(const Duration(milliseconds: 100));
    }
    try {
      return await action();
    } finally {
      try {
        await lockFile.delete();
      } catch (_) {}
    }
  }
}
