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

  test('匯出 JSPF：title/creator 與 CSV 同款切分', () async {
    writePl('清單J.m3u8',
        '#EXTM3U\n#EXTINF:-1,愛人錯過 - 告五人\n../tracks/愛人錯過 - 告五人.mp3\n');
    final path = await PlaylistShare.exportJspf('清單J');
    final data =
        jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
    final pl = data['playlist'] as Map<String, dynamic>;
    expect(pl['title'], '清單J');
    final tracks = pl['track'] as List;
    expect(tracks.length, 1);
    expect((tracks[0] as Map)['title'], '愛人錯過');
    expect((tracks[0] as Map)['creator'], '告五人');
  });

  test('JSPF 匯入：條目為「曲名 - 歌手」、無 creator 只寫曲名', () async {
    final src = File('${tmp.path}${Platform.pathSeparator}外來.jspf');
    src.writeAsStringSync(jsonEncode(<String, dynamic>{
      'playlist': {
        'title': '外部JSPF',
        'track': [
          {'title': '歌A', 'creator': '甲'},
          {'title': '歌B'},
        ],
      },
    }), encoding: utf8);
    final (count, name) = await PlaylistShare.importJspf(src.path);
    expect(count, 2);
    expect(name, '外部JSPF');
    final dst = File(
        '${ConfigService.instance.config.playlistsPath}${Platform.pathSeparator}外部JSPF.m3u8');
    final text = dst.readAsStringSync();
    expect(text, contains('#EXTINF:-1,歌A - 甲'));
    expect(text, contains('#EXTINF:-1,歌B'));
  });

  test('JSPF round-trip：匯出再匯入條目一致＋同名自動 (2)', () async {
    writePl('來回.m3u8',
        '#EXTM3U\n#EXTINF:-1,歌1 - A\n../music/歌1 - A.mp3\n#EXTINF:-1,歌2 - B\n../music/歌2 - B.mp3\n');
    final jspfPath = await PlaylistShare.exportJspf('來回');
    final (count, name) = await PlaylistShare.importJspf(jspfPath);
    expect(count, 2);
    // 原歌單已存在 → 自動 (2)，不覆蓋。
    expect(name, '來回 (2)');
  });

  test('JSPF 匯入內部名（playlist.title=_Unsorted）：加匯入-前綴', () async {
    final src = File('${tmp.path}${Platform.pathSeparator}內部.jspf');
    src.writeAsStringSync(jsonEncode(<String, dynamic>{
      'playlist': {
        'title': '_Unsorted',
        'track': [
          {'title': '歌A', 'creator': '甲'},
        ],
      },
    }), encoding: utf8);
    final (_, name) = await PlaylistShare.importJspf(src.path);
    expect(name, startsWith('匯入-'));
    expect(name, isNot('_Unsorted'));
  });

  test('JSPF 空曲目：拒絕', () async {
    final src = File('${tmp.path}${Platform.pathSeparator}空.jspf');
    src.writeAsStringSync(jsonEncode(<String, dynamic>{
      'playlist': {'title': '空清單', 'track': []},
    }), encoding: utf8);
    await expectLater(
        PlaylistShare.importJspf(src.path), throwsA(isA<Exception>()));
  });

  test('批次匯出：全部非內部歌單進批次資料夾、跳過內部', () async {
    writePl('清單1.m3u8', '#EXTM3U\n#EXTINF:-1,a - b\na - b.mp3\n');
    writePl('清單2.m3u8', '#EXTM3U\n#EXTINF:-1,c - d\nc - d.mp3\n');
    writePl('_Unsorted.m3u8', '#EXTM3U\n#EXTINF:-1,x - y\nx - y.mp3\n');
    final (count, dir) = await PlaylistShare.exportAll();
    expect(count, 2);
    expect(Directory(dir).existsSync(), true);
    final files = Directory(dir)
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .toList();
    expect(files, containsAll(['清單1.m3u8', '清單2.m3u8']));
    expect(files.any((n) => n.startsWith('_')), false);
  });
}
