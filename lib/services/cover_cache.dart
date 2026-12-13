import 'dart:io';
import 'config_service.dart';
import 'fs_paths.dart';
import 'json_cache_store.dart';

/// 封面/時長/專輯磁碟快取（cache/spotify/cover_cache.json）。
/// 詳情頁 enrichment 寫入；播放器讀取（播放列/SMTC 不再全靠呼叫端帶圖）。
class CoverCache {
  static Map<String, dynamic>? _mem;

  /// 封面快取 key：ISRC 優先（統一小寫，防大小寫分叉），否則正規化「曲名 - 歌手」。
  static String key(String? isrc, String name, String artist) {
    if (isrc != null && isrc.isNotEmpty) {
      return 'isrc:${isrc.toLowerCase()}';
    }
    return 't:${norm("$name - $artist")}';
  }

  /// 正規化：小寫，只留英數 + 中日韓文字與假名等主要文字（檔名 sanitizer
  /// 換掉的標點兩邊一起消掉）。韓文/假名若刪掉，標題會變空或只剩歌手名，
  /// 封面配對永遠失敗且快取 key 撞名（曾實測 ILLIT 韓文歌）。
  static String norm(String s) => s.toLowerCase().replaceAll(
      RegExp(r'[^a-z0-9\u4e00-\u9fff\u3400-\u4dbf\uf900-\ufadf\u3040-\u30ff\u31f0-\u31ff\uac00-\ud7a3\u1100-\u11ff\u0400-\u04ff\u0370-\u03ff\u0600-\u06ff\u0590-\u05ff]'),
      '');

  // Phase 5：持久化委派 JsonCacheStore。_mem 與呼叫端拿到的 map 必須是
  // 同一個參照（呼叫端直接 mutate 後 save），故 load 的回傳值直接指派 _mem，
  // save 時三者（_mem/store 記憶體/呼叫端）共用同一 map，別名語意保留。
  static final JsonCacheStore _store =
      JsonCacheStore(file: File('cover_cache.json'));

  static String get _filePath => joinPath(
      ConfigService.instance.config.spotifyCachePath, 'cover_cache.json');

  static File _lockFile() {
    return File(joinPath(
        ConfigService.instance.config.spotifyCachePath, 'cover_cache.lock'));
  }

  static Future<Map<String, dynamic>> load() async {
    if (_mem != null) return _mem!;
    try {
      _store.file = File(_filePath);
      _store.lockFile = _lockFile();
      _mem = await _store.load();
      // 一次性遷移：舊 key `isrc:大寫` 改小寫（key() 已統一小寫，
      // 不遷則舊條目永遠 miss、白白重抓一次 GQL）。
      var dirty = false;
      for (final k in _mem!.keys.toList()) {
        if (k.startsWith('isrc:') && k != k.toLowerCase()) {
          if (!_mem!.containsKey(k.toLowerCase())) {
            _mem![k.toLowerCase()] = _mem![k];
          }
          _mem!.remove(k);
          dirty = true;
        }
      }
      if (dirty) {
        try {
          await _store.save(_mem!);
        } catch (_) {}
      }
      return _mem!;
    } catch (_) {}
    _mem = {};
    return _mem!;
  }

  /// 清掉記憶體快取（不動磁碟）。切換 app 語言時呼叫：
  /// Spotify 回的 artist/專輯名語言跟著變，不清的話沿用舊譯名。
  static void invalidate() {
    _mem = null;
    _store.invalidate();
  }

  static Future<void> save(Map<String, dynamic> cache) async {
    _mem = cache;
    try {
      _store.file = File(_filePath);
      _store.lockFile = _lockFile();
      await _store.save(cache);
    } catch (_) {}
  }
}