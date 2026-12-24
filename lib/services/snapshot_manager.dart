import 'dart:convert';
import 'dart:io';
import 'config_service.dart';
import 'file_lock.dart';

class SnapshotManager {
  static const _cacheFile = 'snapshot_cache.json';

  static String get _cachePath =>
      '${ConfigService.instance.config.basePath}\\data\\$_cacheFile';

  /// 解析快取檔位置：新位置 (data/) 優先，否則舊根位置（遷移期相容）。
  static String resolvePath(String basePath) {
    final nw = '$basePath\\data\\$_cacheFile';
    if (File(nw).existsSync()) return nw;
    final old = '$basePath\\$_cacheFile';
    return File(old).existsSync() ? old : nw;
  }

  static Future<T> _withLock<T>(File lockFile, Future<T> Function() action) =>
      FileLock.withLock(lockFile, action);

  static Map<String, dynamic> _loadCache() {
    try {
      final f = File(resolvePath(ConfigService.instance.config.basePath));
      if (!f.existsSync()) return {'playlists': <String, dynamic>{}, 'version': '1.0'};
      final data = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      if (data.containsKey('playlists')) return data;
      return {'playlists': <String, dynamic>{}, 'version': '1.0'};
    } catch (_) {
      return {'playlists': <String, dynamic>{}, 'version': '1.0'};
    }
  }

  static void _saveCache(Map<String, dynamic> cache) {
    try {
      File(_cachePath).parent.createSync(recursive: true);
      File(_cachePath).writeAsStringSync(jsonEncode(cache), flush: true);
    } catch (_) {}
  }

  static List<String> detectRemovedSongs(String playlistName, List<String> currentTracks) {
    final cache = _loadCache();
    final playlists = cache['playlists'] as Map<String, dynamic>;
    final old = playlists[playlistName];
    if (old == null) return [];

    final oldTracks = (old['tracks'] as List<dynamic>?)?.cast<String>() ?? [];
    final oldSet = oldTracks.toSet();
    final currentSet = currentTracks.toSet();
    return oldSet.difference(currentSet).toList();
  }

  static void updateSnapshot(String playlistName, List<String> tracks) {
    final cache = _loadCache();
    final playlists = cache['playlists'] as Map<String, dynamic>;
    playlists[playlistName] = {
      'tracks': tracks,
      'last_updated': DateTime.now().toIso8601String(),
    };
    _saveCache(cache);
  }

  static int appendRemovedSongs(List<String> removedTracks) {
    if (removedTracks.isEmpty) return 0;
    return removedTracks.length;
  }

  static int processPlaylist(String playlistName, List<String> currentTracks) {
    final removed = detectRemovedSongs(playlistName, currentTracks);
    int count = 0;
    if (removed.isNotEmpty) {
      count = appendRemovedSongs(removed);
    }
    updateSnapshot(playlistName, currentTracks);
    return count;
  }

  /// [prevRemoteNames] 抓取前 config 裡的遠端歌單名：本次沒抓到、且
  /// （entry 有 remote 標記或舊名在 prevRemoteNames 裡）的舊 entry 一併
  /// 清除（歌單在 Spotify 改名後舊名殘留、UI 永遠多一張舊卡片的修正）。
  /// 無標記又不在舊名單的 legacy entry 不自動清，避免誤刪本機歌單。
  /// 抓取不完整時呼叫端應傳 null 不要清，避免誤刪。
  ///
  /// [purgedNames]（可選）：把被清除的 stale entry 原始名收集起來，
  /// 讓呼叫端（Pipeline 的舊 m3u8 清理）沿用同一份名單，避免重複計算。
  static Future<Map<String, int>> processAll(Map<String, List<String>> playlists,
      {Set<String>? prevRemoteNames, List<String>? purgedNames}) async {
    final result = <String, int>{};
    if (playlists.isEmpty) return result;

    return _withLock(File('${ConfigService.instance.config.basePath}\\snapshot_cache.lock'), () async {
      final result = <String, int>{};
      if (playlists.isEmpty) return result;
      final cache = _loadCache();
      final all = cache['playlists'] as Map<String, dynamic>;
      if (prevRemoteNames != null) {
        final stale = all.keys.where((k) {
          if (playlists.containsKey(k)) return false;
          final e = all[k];
          final isRemote = e is Map && e['remote'] == true;
          return isRemote || prevRemoteNames.contains(k);
        }).toList();
        for (final k in stale) {
          all.remove(k);
        }
        if (stale.isNotEmpty) {
          result['__purged__'] = stale.length;
          purgedNames?.addAll(stale);
        }
      }
      for (final entry in playlists.entries) {
        final name = entry.key;
        final raw = entry.value;
        // 同一歌單內依原始順序去重（LinkedHashSet 保留插入順序）並濾掉空白歌名；
        // 跨歌單重複（Daily Mix 等）不處理，各自保留。
        final current = raw.where((t) => t.trim().isNotEmpty).toSet().toList();
        int count = 0;
        try {
          final old = all[name];
          if (old != null) {
            final oldTracks = (old['tracks'] as List<dynamic>?)?.cast<String>() ?? [];
            final removed = oldTracks.toSet().difference(current.toSet());
            count = removed.length;
          }
          all[name] = {
            'tracks': current,
            'remote': true,
            'last_updated': DateTime.now().toIso8601String(),
          };
        } catch (_) {}
        result[name] = count;
      }
      _saveCache(cache);
      return result;
    });
  }

  
}