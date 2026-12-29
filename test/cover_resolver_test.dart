import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:playlist_admin/widgets/cover_resolver.dart';

/// 造一個 temp 檔（每案例獨立目錄，不互撞、快取路徑也不互撞）。
File tempCoverFile(List<int> bytes) {
  final dir = Directory.systemTemp.createTempSync('pa_cover_');
  final f = File('${dir.path}${Platform.pathSeparator}cover.img');
  f.writeAsBytesSync(bytes);
  return f;
}

/// 封面解析三件組測試（R49 自 player_bar 抽出後的行為凍結網）。
/// CoverFileCache 用真實 temp 檔（與 track_download 測試同手法）；
/// resolveSyncedCover 依賴全注入，零磁碟零單例。
void main() {
  group('stemOfPath（純函式）', () {
    test('Windows 路徑去目錄與副檔名', () {
      expect(stemOfPath(r'C:\Music\test\曲名 - 歌手.mp3'), '曲名 - 歌手');
    });

    test('正斜線路徑', () {
      expect(stemOfPath('/home/user/song.flac'), 'song');
    });

    test('無副檔名原樣', () {
      expect(stemOfPath(r'D:\a\b\noext'), 'noext');
    });

    test('多層副檔名只剝最後一段（舊行為）', () {
      expect(stemOfPath(r'E:\x\file.tar.gz'), 'file.tar');
    });

    test('純檔名（無目錄）', () {
      expect(stemOfPath('name.mp3'), 'name');
    });
  });

  group('CoverFileCache（真實 temp 檔）', () {
    test('存在的檔案 → true（nonEmpty:false）', () {
      final f = tempCoverFile([1, 2, 3]);
      CoverFileCache.debugClear();
      expect(CoverFileCache.exists(f.path, nonEmpty: false), isTrue);
      f.deleteSync();
    });

    test('0-byte 檔：nonEmpty:false 過、nonEmpty:true 擋', () {
      final f = tempCoverFile([]);
      CoverFileCache.debugClear();
      expect(CoverFileCache.exists(f.path, nonEmpty: false), isTrue);
      // 快取鍵只有路徑、不含 nonEmpty 旗標（R41 既有設計）：同路徑第二次
      // 查 nonEmpty:true 會吃到第一次的陽性快取。實際 fallback 流程兩來源
      // 路徑必不同（stem vs 「曲名 - 歌手」），不會互撞——在此如實凍結語意。
      expect(CoverFileCache.exists(f.path, nonEmpty: true), isTrue);
      // 清快取後單獨驗 nonEmpty:true 對 0-byte 檔的判定。
      CoverFileCache.debugClear();
      expect(CoverFileCache.exists(f.path, nonEmpty: true), isFalse);
      f.deleteSync();
    });

    test('不存在的路徑 → false（statSync 對不存在回 notFound）', () {
      CoverFileCache.debugClear();
      expect(
          CoverFileCache.exists(
              r'C:\definitely\missing\path\pa_cover_test.img',
              nonEmpty: false),
          isFalse);
    });

    test('快取命中：第二次同路徑不再探測（刪檔後仍回 true＝陽性 5 分鐘快取語意）',
        () {
      final f = tempCoverFile([1]);
      CoverFileCache.debugClear();
      expect(CoverFileCache.exists(f.path, nonEmpty: false), isTrue);
      f.deleteSync(); // 快取期內檔案消失 → 仍 true（errorBuilder 兜底設計）
      expect(CoverFileCache.exists(f.path, nonEmpty: false), isTrue);
    });
  });

  group('resolveSyncedCover（fallback 順序凍結）', () {
    // 注入樁：coverPathOf 只認指定 stem；exists 由旗標表決定。
    String? coverPathOf(String stem) =>
        stem == 'PLAYER' || stem == '曲名 - 歌手' ? 'covers/$stem.img' : null;

    test('1) 播放路徑 stem 命中 → 直接回（不問第二來源）', () {
      final calls = <String>[];
      expect(
          resolveSyncedCover(
            playingPath: r'C:\x\PLAYER.mp3',
            title: '曲名',
            artist: '歌手',
            coverPathOf: (s) {
              calls.add(s);
              return coverPathOf(s);
            },
            exists: (_, {required nonEmpty}) => true,
          ),
          'covers/PLAYER.img');
      expect(calls, ['PLAYER']); // 沒走到第二來源
    });

    test('2) 播放路徑 miss → 「曲名 - 歌手」命中且非空', () {
      expect(
          resolveSyncedCover(
            playingPath: r'C:\x\OTHER.mp3',
            title: '曲名',
            artist: '歌手',
            coverPathOf: coverPathOf,
            exists: (_, {required nonEmpty}) => nonEmpty,
          ),
          'covers/曲名 - 歌手.img');
    });

    test('兩個來源都 miss → null', () {
      expect(
          resolveSyncedCover(
            playingPath: r'C:\x\OTHER.mp3',
            title: '別的',
            artist: '人',
            coverPathOf: coverPathOf,
            exists: (_, {required nonEmpty}) => true,
          ),
          isNull);
    });

    test('playingPath null（串流）→ 只走第二來源', () {
      final calls = <String>[];
      resolveSyncedCover(
        playingPath: null,
        title: '曲名',
        artist: '歌手',
        coverPathOf: (s) {
          calls.add(s);
          return coverPathOf(s);
        },
        exists: (_, {required nonEmpty}) => false,
      );
      expect(calls, ['曲名 - 歌手']);
    });

    test('第二來源須 nonEmpty=true：0-byte 檔被擋 → null', () {
      expect(
          resolveSyncedCover(
            playingPath: null,
            title: '曲名',
            artist: '歌手',
            coverPathOf: coverPathOf,
            exists: (_, {required nonEmpty}) => !nonEmpty, // 只有 nonEmpty:false 才回 true
          ),
          isNull);
    });
  });
}
