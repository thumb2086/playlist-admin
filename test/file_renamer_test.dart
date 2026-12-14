import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/file_renamer.dart';

/// 跳號迴圈迴歸：自己就是 (2) 時不能再被推到 (3)，下次又換回 (2)。
void main() {
  bool Function(String) existsOf(Set<String> names) =>
      (name) => names.contains(name);

  test('基名空著就用基名', () {
    final r = FileRenamer.resolveTargetName(
      desiredName: 'Song - Artist.mp3',
      currentName: 'wrong.mp3',
      exists: existsOf({'wrong.mp3'}),
    );
    expect(r, 'Song - Artist.mp3');
  });

  test('基名就是自己 -> 不用改', () {
    final r = FileRenamer.resolveTargetName(
      desiredName: 'Song - Artist.mp3',
      currentName: 'Song - Artist.mp3',
      exists: existsOf({'Song - Artist.mp3'}),
    );
    expect(r, isNull);
  });

  test('(2) 是自己 -> 停住不跳 (3)', () {
    final r = FileRenamer.resolveTargetName(
      desiredName: 'Song - Artist.mp3',
      currentName: 'Song - Artist (2).mp3',
      exists: existsOf({'Song - Artist.mp3', 'Song - Artist (2).mp3'}),
    );
    expect(r, isNull);
  });

  test('基名與 (2) 都被別人佔 -> 用 (3)', () {
    final r = FileRenamer.resolveTargetName(
      desiredName: 'Song - Artist.mp3',
      currentName: 'wrong.mp3',
      exists: existsOf({
        'Song - Artist.mp3',
        'Song - Artist (2).mp3',
        'wrong.mp3',
      }),
    );
    expect(r, 'Song - Artist (3).mp3');
  });

  test('大小寫不同也認得自己', () {
    final r = FileRenamer.resolveTargetName(
      desiredName: 'Song - Artist.mp3',
      currentName: 'song - artist (2).mp3',
      exists: existsOf({'Song - Artist.mp3'}),
    );
    expect(r, isNull);
  });

  test('batchRename 接受外部清單且照常過濾暫存檔', () async {
    final tmp = await Directory.systemTemp.createTemp('renamer_files_');
    try {
      final keep =
          File('${tmp.path}${Platform.pathSeparator}Song - Artist.mp3');
      await keep.writeAsBytes([1, 2, 3]);
      final artifact =
          File('${tmp.path}${Platform.pathSeparator}x.meta_tmp.mp3');
      await artifact.writeAsBytes([1]);
      final renamer = FileRenamer(log: (_) {}, libraryPath: tmp.path);
      final r = await renamer.batchRename(
          dryRun: true, providedFiles: [keep.path, artifact.path]);
      expect(r['total'], 1);
    } finally {
      await tmp.delete(recursive: true);
    }
  });
}
