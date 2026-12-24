import 'dart:convert';
import 'dart:io';

import 'config_service.dart';
import 'fs_paths.dart';
import 'playlist_parser.dart';
import 'spotify_scraper.dart';

/// 歌單匯入匯出（Spotube 同款 M3U8/CSV）：
/// - 匯出：把 `<playlistsPath>/<name>.m3u8` 複製成可分享檔（M3U8 原樣、
///   CSV 轉 title/artist 兩欄），放 `<basePath>/data/exports/歌單/`。
/// - 匯入：把外部 m3u8/m3u 複製進 playlistsPath（檔名去重、內部名保護）；
///   條目只取 stem 對本機檔案，相對路徑來自他機也無妨。
class PlaylistShare {
  PlaylistShare._();

  /// 匯出目錄：`<basePath>/data/exports/歌單/`。
  static String exportDir() {
    final cfg = ConfigService.instance.config;
    return joinPath(cfg.exportPath, '歌單');
  }

  /// 與 SpotifyScraper／Pipeline 寫 m3u8 用同一套消毒（含空字串 fallback）。
  static String _safeName(String name) =>
      SpotifyScraper.safePlaylistName(name);

  /// 匯出 M3U8（原樣複製）；回輸出檔路徑。
  static Future<String> exportM3u8(String playlistName) async {
    final cfg = ConfigService.instance.config;
    final src = File(joinPath(cfg.playlistsPath, '$playlistName.m3u8'));
    if (!src.existsSync()) {
      throw Exception('找不到歌單檔: $playlistName.m3u8');
    }
    final dir = Directory(exportDir());
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final dst = File(joinPath(exportDir(), '${_safeName(playlistName)}.m3u8'));
    await src.copy(dst.path);
    return dst.path;
  }

  /// 匯出 CSV（title,artist 兩欄；UTF-8 BOM 讓 Excel 直接開）。
  static Future<String> exportCsv(String playlistName) async {
    final cfg = ConfigService.instance.config;
    final stems = PlaylistParser.parseTrackNames(
        joinPath(cfg.playlistsPath, '$playlistName.m3u8'));
    if (stems.isEmpty) {
      throw Exception('歌單沒有可匯出的條目: $playlistName');
    }
    final dir = Directory(exportDir());
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final dst = File(joinPath(exportDir(), '${_safeName(playlistName)}.csv'));
    final buf = StringBuffer('\uFEFFtitle,artist\n');
    for (final stem in stems) {
      final parts = stem.split(' - ');
      final title = parts.first;
      final artist = parts.length > 1 ? parts.sublist(1).join(' - ') : '';
      String esc(String v) =>
          v.contains(',') || v.contains('"') || v.contains('\n')
              ? '"${v.replaceAll('"', '""')}"'
              : v;
      buf.writeln('${esc(title)},${esc(artist)}');
    }
    await dst.writeAsString(buf.toString(), encoding: utf8);
    return dst.path;
  }

  /// 匯出 JSPF（JSON Simple Playlist Format；Spotube #3288 同款跨界格式）：
  /// `{"playlist":{"title","creator","track":[{"title","creator","location":[]}]}}`。
  /// stem 慣例同 CSV：第一段＝曲名、其餘＝歌手。
  static Future<String> exportJspf(String playlistName) async {
    final cfg = ConfigService.instance.config;
    final stems = PlaylistParser.parseTrackNames(
        joinPath(cfg.playlistsPath, '$playlistName.m3u8'));
    if (stems.isEmpty) {
      throw Exception('歌單沒有可匯出的條目: $playlistName');
    }
    final dir = Directory(exportDir());
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final tracks = <Map<String, dynamic>>[];
    for (final stem in stems) {
      final parts = stem.split(' - ');
      tracks.add({
        'title': parts.first,
        'creator': parts.length > 1 ? parts.sublist(1).join(' - ') : '',
        'location': const <String>[],
      });
    }
    final jspf = <String, dynamic>{
      'playlist': {
        'title': playlistName,
        'creator': 'playlist-admin',
        'annotation': '由 playlist-admin 匯出（JSPF，與 XSPF 生態互通）',
        'track': tracks,
      },
    };
    final dst =
        File(joinPath(exportDir(), '${_safeName(playlistName)}.jspf'));
    await dst.writeAsString(
        const JsonEncoder.withIndent('  ').convert(jspf),
        encoding: utf8);
    return dst.path;
  }

  /// 匯入 JSPF（.jspf/.json）：轉成本機 m3u8（條目「曲名 - 歌手」＝
  /// 既有匯入慣例），回 (匯入條目數, 新歌單名)。同名自動 (2)(3)…、
  /// 內部名保護，與 importM3u8 同規則。
  static Future<(int, String)> importJspf(String sourcePath) async {
    final lower = sourcePath.toLowerCase();
    if (!lower.endsWith('.jspf') && !lower.endsWith('.json')) {
      throw Exception('只支援 .jspf / .json');
    }
    final src = File(sourcePath);
    if (!src.existsSync()) throw Exception('檔案不存在: $sourcePath');
    dynamic decoded;
    try {
      decoded = jsonDecode(src.readAsStringSync(encoding: utf8));
    } catch (e) {
      throw Exception('JSPF 解析失敗: $e');
    }
    final pl = decoded is Map ? decoded['playlist'] : null;
    if (pl is! Map) throw Exception('缺少 playlist 物件');
    var name = _safeName((pl['title'] ?? '').toString());
    if (name.isEmpty) name = '匯入歌單';
    if (name.startsWith('_') ||
        PlaylistParser.isInternalPlaylist('$name.m3u8')) {
      name = '匯入-$name';
    }
    final lines = <String>['#EXTM3U'];
    var trackCount = 0;
    for (final it in (pl['track'] as List? ?? const [])) {
      if (it is! Map) continue;
      final title = (it['title'] ?? '').toString().trim();
      if (title.isEmpty) continue;
      final creator = (it['creator'] ?? '').toString().trim();
      final entry = creator.isEmpty ? title : '$title - $creator';
      lines.add('#EXTINF:-1,$entry');
      lines.add('../music/$entry.mp3');
      trackCount++;
    }
    if (trackCount == 0) throw Exception('JSPF 裡沒有歌曲條目');
    final cfg = ConfigService.instance.config;
    await Directory(cfg.playlistsPath).create(recursive: true);
    var dst = File(joinPath(cfg.playlistsPath, '$name.m3u8'));
    var n = 2;
    while (dst.existsSync()) {
      dst = File(joinPath(cfg.playlistsPath, '$name ($n).m3u8'));
      n++;
    }
    final finalName =
        dst.uri.pathSegments.last.replaceAll(RegExp(r'\.m3u8$'), '');
    await dst.writeAsString(lines.join('\n') + '\n', encoding: utf8);
    return (trackCount, finalName);
  }

  /// 批次匯出全部歌單（Spotube #3288）：非內部歌單原樣複製成 m3u8 到
  /// `<exportDir>/批次-YYYYMMDD-HHmmss/`。回 (數量, 目錄)。
  static Future<(int, String)> exportAll() async {
    final cfg = ConfigService.instance.config;
    final dir = Directory(cfg.playlistsPath);
    if (!dir.existsSync()) throw Exception('歌單目錄不存在');
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) =>
            f.path.toLowerCase().endsWith('.m3u8') &&
            !PlaylistParser.isInternalPlaylist(f.uri.pathSegments.last))
        .toList()
      ..sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
    if (files.isEmpty) throw Exception('沒有可匯出的歌單');
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final stamp =
        '${now.year}${two(now.month)}${two(now.day)}-${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final out = Directory(joinPath(exportDir(), '批次-$stamp'));
    if (!out.existsSync()) out.createSync(recursive: true);
    for (final f in files) {
      await f.copy(joinPath(out.path, f.uri.pathSegments.last));
    }
    return (files.length, out.path);
  }

  /// 匯入 m3u8/m3u：複製進 playlistsPath，回 (匯入條目數, 新歌單名)。
  /// 同名歌單自動加 (2)(3)…；內部歌單名（_開頭／_Unsorted 等）改名「匯入-」前綴。
  static Future<(int, String)> importM3u8(String sourcePath) async {
    if (!sourcePath.toLowerCase().endsWith('.m3u8') &&
        !sourcePath.toLowerCase().endsWith('.m3u')) {
      throw Exception('只支援 .m3u8 / .m3u');
    }
    final src = File(sourcePath);
    if (!src.existsSync()) throw Exception('檔案不存在: $sourcePath');
    final stems = PlaylistParser.parseTrackNames(sourcePath);
    if (stems.isEmpty) throw Exception('檔案裡沒有歌曲條目');
    final cfg = ConfigService.instance.config;

    var name = _safeName(File(sourcePath).uri.pathSegments.last
        .replaceAll(RegExp(r'\.m3u8?$', caseSensitive: false), ''));
    if (name.isEmpty) name = '匯入歌單';
    if (name.startsWith('_') || PlaylistParser.isInternalPlaylist('$name.m3u8')) {
      name = '匯入-$name';
    }
    await Directory(cfg.playlistsPath).create(recursive: true);
    var dst = File(joinPath(cfg.playlistsPath, '$name.m3u8'));
    var n = 2;
    while (dst.existsSync()) {
      dst = File(joinPath(cfg.playlistsPath, '$name ($n).m3u8'));
      n++;
    }
    final finalName = dst.uri.pathSegments.last.replaceAll(RegExp(r'\.m3u8$'), '');
    await src.copy(dst.path);
    return (stems.length, finalName);
  }
}
