// 歌單匯入匯出（Spotube 同款 M3U8/CSV）測試：匯出複製、CSV 欄位、
// 匯入去重與內部名保護。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/services/config_service.dart';
import 'package:playlist_admin/services/playlist_share.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('plshare-');
    ConfigService.instance.config = AppConfig(basePath: tmp.path, language: 'zh-TW');
    Directory(ConfigService.instance.config.playlistsPath)
        .createSync(recursive: true);
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  File writePl(String name, String content) {
    final f = File(
        '${ConfigService.instance.config.playlistsPath}${Platform.pathSeparator}$name');
    f.writeAsStringSync(content, encoding: utf8);
    return f;
  }

  test('匯出 M3U8：原樣複製到 data/exports/歌單/', () async {
    writePl('測試清單.m3u8', '#EXTM3U\n#EXTINF:-1,歌名 - 歌手\n../tracks/歌名 - 歌手.mp3\n');
    final path = await PlaylistShare.exportM3u8('測試清單');
    expect(File(path).existsSync(), true);
    expect(path, contains('歌單'));
    expect(File(path).readAsStringSync(), contains('#EXTM3U'));
  });

  test('匯出 CSV：title,artist 欄位與逗號跳脫', () async {
    // 條目 stem 取自路徑行（檔名慣例「曲名 - 歌手」），不是 EXTINF 標籤。
    writePl('清單A.m3u8',
        '#EXTM3U\n#EXTINF:-1,愛人錯過 - 告五人\n../tracks/愛人錯過 - 告五人.mp3\n#EXTINF:-1,A, B - C\n../tracks/A, B - C.mp3\n');
    final path = await PlaylistShare.exportCsv('清單A');
    final bytes = File(path).readAsBytesSync();
    // BOM（EF BB BF）在檔頭：Dart 的 utf8.decode 會吃掉它，用 bytes 驗。
    expect(bytes[0], 0xEF);
    expect(bytes[1], 0xBB);
    expect(bytes[2], 0xBF);
    final text = File(path).readAsStringSync();
    expect(text, contains('愛人錯過,告五人'));
    expect(text, contains('"A, B",C'));
  });

  test('匯入：複製進歌單目錄並回報條目數', () async {
    final src = File('${tmp.path}${Platform.pathSeparator}外部清單.m3u8');
    src.writeAsStringSync('#EXTM3U\n#EXTINF:-1,歌1 - A\n../tracks/歌1 - A.mp3\n',
        encoding: utf8);
    final (count, name) = await PlaylistShare.importM3u8(src.path);
    expect(count, 1);
    expect(name, '外部清單');
    final dst = File(
        '${ConfigService.instance.config.playlistsPath}${Platform.pathSeparator}外部清單.m3u8');
    expect(dst.existsSync(), true);
  });

  test('匯入同名：自動加 (2)', () async {
    writePl('同名清單.m3u8', '#EXTM3U\n#EXTINF:-1,x - y\nx - y.mp3\n');
    final src = File('${tmp.path}${Platform.pathSeparator}同名清單.m3u8');
    src.writeAsStringSync('#EXTM3U\n#EXTINF:-1,a - b\na - b.mp3\n', encoding: utf8);
    final (count, name) = await PlaylistShare.importM3u8(src.path);
    expect(count, 1);
    expect(name, '同名清單 (2)');
  });

  test('匯入內部名（_Unsorted）：加匯入-前綴保護', () async {
    final src = File('${tmp.path}${Platform.pathSeparator}_Unsorted.m3u8');
    src.writeAsStringSync('#EXTM3U\n#EXTINF:-1,a - b\na - b.mp3\n', encoding: utf8);
    final (count, name) = await PlaylistShare.importM3u8(src.path);
    expect(count, 1);
    expect(name, startsWith('匯入-'));
    expect(name, isNot('_Unsorted'));
  });

  test('匯入空檔案：拒絕', () async {
    final src = File('${tmp.path}${Platform.pathSeparator}空清單.m3u8');
    src.writeAsStringSync('#EXTM3U\n', encoding: utf8);
    await expectLater(
        PlaylistShare.importM3u8(src.path), throwsA(isA<Exception>()));
  });
}
