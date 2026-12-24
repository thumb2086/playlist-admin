import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/features/library/library_viewmodel.dart';
import 'package:playlist_admin/services/playlist_parser.dart';

/// R2「只顯示離線可播」判定純函式：暫存目錄造假 m3u8＋音檔，
/// 三案例：全在本機／缺一／空清單（另加寫法變體一例）。
/// 判同邏輯與 pipeline step3 同款（精確 stem → 強正規化 → 標題核心|歌手），
/// 與 LibraryViewModel.refresh 計算走同一套純函式。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late String musicDir;
  late String plDir;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('pa_offline_filter');
    final sep = Platform.pathSeparator;
    musicDir = '${tmp.path}${sep}music';
    plDir = '${tmp.path}${sep}playlists';
    Directory(musicDir).createSync(recursive: true);
    Directory(plDir).createSync(recursive: true);
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  /// 造假的 m3u8：#EXTINF 名 + 相對路徑行（parseTrackNames 取最後段去副檔名）。
  File writeM3u(String name, List<String> trackFiles) {
    final sep = Platform.pathSeparator;
    final f = File('$plDir$sep$name.m3u8');
    final buf = StringBuffer('#EXTM3U\n');
    for (final t in trackFiles) {
      buf
        ..writeln('#EXTINF:-1,${t.replaceAll(RegExp(r'\.\w+$'), '')}')
        ..writeln('music$sep$t');
    }
    f.writeAsStringSync(buf.toString());
    return f;
  }

  Future<OfflineTrackIndex> scan() =>
      LibraryViewModel.scanOfflineTrackIndex([musicDir]);

  test('全在本機 → 離線可播', () async {
    File('$musicDir${Platform.pathSeparator}周杰倫 - 晴天.mp3')
        .writeAsStringSync('');
    File('$musicDir${Platform.pathSeparator}五月天 - 天使.flac')
        .writeAsStringSync('');
    final m3u = writeM3u('全在本機', ['周杰倫 - 晴天.mp3', '五月天 - 天使.flac']);
    final entries = PlaylistParser.parseTrackNames(m3u.path);
    expect(entries.length, 2);
    expect(LibraryViewModel.playlistFullyOffline(entries, await scan()), true);
  });

  test('缺一首 → 不算離線可播（v1 從嚴）', () async {
    File('$musicDir${Platform.pathSeparator}周杰倫 - 晴天.mp3')
        .writeAsStringSync('');
    final m3u =
        writeM3u('缺一首', ['周杰倫 - 晴天.mp3', '五月天 - 天使.flac']);
    final entries = PlaylistParser.parseTrackNames(m3u.path);
    expect(entries.length, 2);
    expect(LibraryViewModel.playlistFullyOffline(entries, await scan()), false);
  });

  test('空清單（無條目／m3u8 不存在）→ 不算離線可播', () async {
    File('$musicDir${Platform.pathSeparator}周杰倫 - 晴天.mp3')
        .writeAsStringSync('');
    final idx = await scan();
    // 無條目 m3u8：parseTrackNames 回空 → false（手機沒 m3u8 不能誤標可播）
    final empty = writeM3u('空清單', []);
    final entries = PlaylistParser.parseTrackNames(empty.path);
    expect(entries, isEmpty);
    expect(LibraryViewModel.playlistFullyOffline(entries, idx), false);
    // m3u8 檔不存在：同樣回空 → false
    final missing =
        PlaylistParser.parseTrackNames('$plDir${Platform.pathSeparator}不存在.m3u8');
    expect(LibraryViewModel.playlistFullyOffline(missing, idx), false);
  });

  test('判同容許寫法變體（pipeline 同款正規化）', () async {
    // 本機檔名帶重複下載後綴 (2)；歌單條目是乾淨寫法 → 強正規化層仍判同。
    File('$musicDir${Platform.pathSeparator}周杰倫 - 晴天 (2).mp3')
        .writeAsStringSync('');
    final m3u = writeM3u('變體', ['周杰倫 - 晴天.mp3']);
    final entries = PlaylistParser.parseTrackNames(m3u.path);
    expect(LibraryViewModel.playlistFullyOffline(entries, await scan()), true);
  });
}
