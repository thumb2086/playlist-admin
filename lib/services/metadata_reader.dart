import 'dart:convert';
import 'fs_paths.dart';
import 'json_cache_store.dart';
import 'dart:io';
import 'dart:typed_data';
import 'config_service.dart';
import 'process_runner.dart';

class TrackMetadata {
  final String? title;
  final String? artist;
  final String? album;
  final double? durationSeconds;
  final Uint8List? artwork;

  TrackMetadata(
      {this.title, this.artist, this.album, this.durationSeconds, this.artwork});

  bool get hasData => title != null || artist != null;
}

class MetadataReader {
  static Future<TrackMetadata> read(String filePath) async {
    try {
      final result = await ProcessRunner.run('ffprobe', [
        '-v', 'quiet',
        '-print_format', 'json',
        '-show_format',
        '-show_streams',
        filePath,
      ], rawBytes: true);
      if (result.exitCode != 0) return TrackMetadata();

      final json =
          jsonDecode(utf8.decode(result.stdout as List<int>)) as Map<String, dynamic>;
      final format = json['format'] as Map<String, dynamic>?;
      final tags = format?['tags'] as Map<String, dynamic>?;
      final streams = json['streams'] as List<dynamic>?;

      Uint8List? artwork;
      if (streams != null) {
        for (final s in streams) {
          if (s is Map<String, dynamic> &&
              (s['codec_type'] == 'image' || s['codec_type'] == 'video')) {
            artwork = await _extractArtwork(filePath);
            break;
          }
        }
      }

      return TrackMetadata(
        title: tags != null ? _first(tags, ['title', 'Title', 'TIT2']) : null,
        artist: tags != null ? _first(tags, ['artist', 'Artist', 'TPE1']) : null,
        album: tags != null ? _first(tags, ['album', 'Album', 'TALB']) : null,
        durationSeconds: format?['duration'] != null
            ? double.tryParse(format!['duration'].toString())
            : null,
        artwork: artwork,
      );
    } catch (_) {
      return TrackMetadata();
    }
  }

  /// 只抽嵌入圖（不跑 ffprobe）：同步單曲封面小批量時用，省一次程序呼叫。
  static Future<Uint8List?> extractArtwork(String filePath) =>
      _extractArtwork(filePath);

  static Future<Uint8List?> _extractArtwork(String filePath) async {
    try {
      final result = await ProcessRunner.run('ffmpeg', [
        '-v', 'quiet',
        '-i', filePath,
        '-map', '0:v:0',
        '-f', 'image2',
        '-c', 'copy',
        'pipe:1',
      ], rawBytes: true);
      if (result.exitCode == 0 && result.stdout is List<int>) {
        final bytes = result.stdout as List<int>;
        if (bytes.isNotEmpty) return Uint8List.fromList(bytes);
      }
    } catch (_) {}
    return null;
  }

  // ── 輕量標籤快取（持久化）─────────────────────────────
  // 全庫掃描（enrich scan / 重新命名）每輪對數千檔 ffprobe 是
  // 第二輪跑的主要浪費。以 path+size+mtime 為鍵存 metadata_cache.json，
  // 寫標籤後 mtime 改變自動失效。只存 title/artist/album/duration，
  // 不存封面（封面仍走 read() 即時抽）。
  static final Map<String, Map<String, dynamic>> _lightCache = {};
  static bool _lightLoaded = false;
  static bool _lightDirty = false;
  // Phase 5：持久化委派 JsonCacheStore（指紋驗證/prune/dirty 留本類）。
  static final JsonCacheStore _lightStore =
      JsonCacheStore(file: File('metadata_cache.json'));

  static Future<void> _ensureLightLoaded() async {
    if (_lightLoaded) return;
    _lightLoaded = true;
    try {
      final base = ConfigService.instance.config.basePath;
      if (base.isEmpty) return;
      _lightStore.file = File(
          joinPath(joinPath(base, 'data'), 'metadata_cache.json'));
      _lightStore.legacyFile = File(joinPath(base, 'metadata_cache.json'));
      await _lightStore.load(onLoad: (decoded) {
        _lightCache.clear();
        decoded.forEach((k, v) {
          if (v is Map<String, dynamic>) _lightCache[k] = v;
        });
      });
    } catch (_) {}
  }

  static Future<TrackMetadata> readLight(String filePath) async {
    try {
      final st = await File(filePath).stat();
      await _ensureLightLoaded();
      final hit = _lightCache[filePath];
      if (hit != null &&
          hit['s'] == st.size &&
          hit['m'] == st.modified.millisecondsSinceEpoch) {
        return TrackMetadata(
          title: hit['t'] as String?,
          artist: hit['a'] as String?,
          album: hit['al'] as String?,
          durationSeconds: (hit['d'] as num?)?.toDouble(),
        );
      }
      final result = await ProcessRunner.run('ffprobe', [
        '-v',
        'quiet',
        '-print_format',
        'json',
        '-show_format',
        filePath,
      ], rawBytes: true);
      if (result.exitCode != 0) return TrackMetadata();
      final json = jsonDecode(utf8.decode(result.stdout as List<int>))
          as Map<String, dynamic>;
      final format = json['format'] as Map<String, dynamic>?;
      final tags = format?['tags'] as Map<String, dynamic>?;
      final meta = TrackMetadata(
        title: tags != null ? _first(tags, ['title', 'Title', 'TIT2']) : null,
        artist:
            tags != null ? _first(tags, ['artist', 'Artist', 'TPE1']) : null,
        album: tags != null ? _first(tags, ['album', 'Album', 'TALB']) : null,
        durationSeconds: format?['duration'] != null
            ? double.tryParse(format!['duration'].toString())
            : null,
      );
      _lightCache[filePath] = {
        's': st.size,
        'm': st.modified.millisecondsSinceEpoch,
        't': meta.title,
        'a': meta.artist,
        'al': meta.album,
        'd': meta.durationSeconds,
      };
      _lightDirty = true;
      return meta;
    } catch (_) {
      return TrackMetadata();
    }
  }

  /// 批次讀完後呼叫：把快取寫回 metadata_cache.json（順手清掉已不存在的舊路徑）。
  static Future<void> saveLightCache() async {
    if (!_lightDirty) return;
    _lightDirty = false;
    try {
      final base = ConfigService.instance.config.basePath;
      if (base.isEmpty) return;
      _lightCache.removeWhere((k, v) => !File(k).existsSync());
      _lightStore.file = File(
          joinPath(joinPath(base, 'data'), 'metadata_cache.json'));
      await _lightStore.save(_lightCache);
    } catch (_) {}
  }

  static String? _first(Map<String, dynamic> map, List<String> keys) {
    for (final k in keys) {
      if (map.containsKey(k) && map[k] != null && (map[k] as String).isNotEmpty) {
        return map[k] as String;
      }
    }
    return null;
  }
}
