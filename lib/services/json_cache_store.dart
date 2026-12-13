import 'dart:convert';
import 'dart:io';

import 'file_lock.dart';

/// JSON 快取持久化統一層（Phase 5）：記憶體 map + dirty 由呼叫端管理，
/// save 一律 FileLock + 同目錄 tmp 原子改名（改名失敗靜默，沿用舊快取慣例）；
/// load 讀不到/壞檔回空 map；legacyFile 僅供讀取 fallback，寫入永遠寫新位置。
/// 磁碟檔名/目錄/JSON 形狀不變（Python 工具共讀同一批檔案）。
class JsonCacheStore {
  JsonCacheStore({required this.file, this.legacyFile, File? lockFile})
      : _lockFile = lockFile ?? File('${file.path}.lock');

  /// 目前寫入目標。路徑隨 config 變動的快取可在每次 load/save 前更新此欄位。
  File file;
  /// 舊位置 fallback 檔（僅讀取），同樣可在 load 前隨 basePath 更新。
  File? legacyFile;
  File _lockFile;

  Map<String, dynamic>? _mem;

  File get lockFile => _lockFile;
  set lockFile(File f) => _lockFile = f;

  Map<String, dynamic>? get cached => _mem;

  Future<Map<String, dynamic>> load(
      {bool reload = false,
      void Function(Map<String, dynamic> map)? onLoad}) async {
    if (_mem != null && !reload) return _mem!;
    var m = <String, dynamic>{};
    File? src;
    try {
      if (await file.exists()) {
        src = file;
      } else if (legacyFile != null && await legacyFile!.exists()) {
        src = legacyFile;
      }
    } catch (_) {}
    if (src != null) {
      try {
        final d = jsonDecode(await src.readAsString());
        if (d is Map<String, dynamic>) m = d;
      } catch (_) {}
    }
    _mem = m;
    onLoad?.call(m);
    return m;
  }

  Future<void> save(Map<String, dynamic> map) async {
    _mem = map;
    await FileLock.withLock(_lockFile, () async {
      try {
        await file.parent.create(recursive: true);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(jsonEncode(map), flush: true);
        await tmp.rename(file.path);
      } catch (_) {}
    });
  }

  void invalidate() => _mem = null;
}
