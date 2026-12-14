import 'dart:io';
import 'metadata_reader.dart';

class RenameResult {
  final bool success;
  final String oldPath;
  final String newPath;
  final String? message;
  RenameResult({required this.success, required this.oldPath, required this.newPath, this.message});
}

class FileRenamer {
  final String libraryPath;
  final void Function(String) log;

  FileRenamer({required this.libraryPath, required this.log});

  /// 決定重新命名後的檔名：desiredName 沒被佔用就用它，被佔住時
  /// 依序試 (2)(3)…；候選若就是目前檔名（自己）回傳 null 表示不用改。
  /// 這是防無限跳號的關鍵：舊邏輯把自己也當成被佔用，(2) 永遠被推到 (3)、
  /// 下次 (2) 空出來又換回去。
  static String? resolveTargetName({
    required String desiredName,
    required String currentName,
    required bool Function(String name) exists,
  }) {
    if (desiredName.toLowerCase() == currentName.toLowerCase()) return null;
    if (!exists(desiredName)) return desiredName;
    final dot = desiredName.lastIndexOf('.');
    final stem = dot > 0 ? desiredName.substring(0, dot) : desiredName;
    final ext = dot > 0 ? desiredName.substring(dot) : '';
    for (var n = 2; n < 10000; n++) {
      final cand = '$stem ($n)$ext';
      if (cand.toLowerCase() == currentName.toLowerCase()) return null;
      if (!exists(cand)) return cand;
    }
    return null;
  }

  Future<RenameResult> renameFile(String filePath, {bool dryRun = false}) async {
    final meta = await MetadataReader.readLight(filePath);
    if ((meta.title == null || meta.title!.isEmpty) && (meta.artist == null || meta.artist!.isEmpty)) {
      return RenameResult(success: false, oldPath: filePath, newPath: filePath, message: '無 metadata');
    }

    final artist = meta.artist?.trim() ?? '';
    final title = meta.title?.trim() ?? '';
    // 副檔名取檔名段的最後一段：路徑目錄含點時 split('.').last 會取錯。
    final fileName = File(filePath).uri.pathSegments.last;
    final dotIdx = fileName.lastIndexOf('.');
    final ext = (dotIdx > 0) ? fileName.substring(dotIdx + 1) : '';

    String newName;
    if (artist.isNotEmpty && title.isNotEmpty) {
      newName = '$title - $artist.$ext';
    } else if (title.isNotEmpty) {
      newName = '$title.$ext';
    } else {
      newName = '$artist.$ext';
    }

    newName = newName.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    final dir = Directory(filePath).parent.path;
    var newPath = '$dir\\$newName';

    bool isSelf(String p) => p.toLowerCase() == filePath.toLowerCase();

    if (isSelf(newPath)) {
      return RenameResult(success: true, oldPath: filePath, newPath: filePath, message: '檔名已正確');
    }

    if (await File(newPath).exists()) {
      // 同名家族（正本＋(2)(3)…）去重：同錄音判定＝同大小或時長差 <=10 秒
      // （YouTube 不同上傳的片頭沉默可差數秒，2 秒太嚴；實測同首歌
      // 221.2s 與 224.9s 是同一錄音的不同 rip）。家族裡有同錄音且
      // 不比自己小的 → 自己進待刪區；自己最大 → 同錄音舊份進待刪區。
      // 不同錄音才走專輯名區隔／後綴規則。
      try {
        final selfSize = await File(filePath).length();
        final family = <String>[newPath];
        final dotN = newName.lastIndexOf('.');
        final stemN = dotN > 0 ? newName.substring(0, dotN) : newName;
        final extN = dotN > 0 ? newName.substring(dotN) : '';
        for (var n = 2; n <= 20; n++) {
          final candPath = '$dir\\$stemN ($n)$extN';
          if (!await File(candPath).exists()) break;
          if (!isSelf(candPath)) family.add(candPath);
        }
        final sameRec = <String>[];
        String? sameRecBiggerOrEqual;
        for (final famPath in family) {
          if (isSelf(famPath)) continue;
          final famSize = await File(famPath).length();
          var same = famSize == selfSize;
          if (!same && meta.durationSeconds != null) {
            final famMeta = await MetadataReader.readLight(famPath);
            final fd = famMeta.durationSeconds;
            same = fd != null && (meta.durationSeconds! - fd).abs() <= 10.0;
          }
          if (same) {
            sameRec.add(famPath);
            if (famSize >= selfSize) sameRecBiggerOrEqual = famPath;
          }
        }
        if (sameRecBiggerOrEqual != null) {
          if (dryRun) {
            log('  📝 將移至待刪區（重複檔）: ${filePath.split('\\').last}');
          } else {
            final q = await _quarantine(filePath);
            log('  🧹 重複檔移至待刪區: ${filePath.split('\\').last} → $q');
          }
          return RenameResult(
              success: true,
              oldPath: filePath,
              newPath: filePath,
              message: '重複檔，已移至待刪區');
        }
        for (final famPath in sameRec) {
          if (dryRun) {
            log('  📝 將移至待刪區（重複舊檔）: ${famPath.split('\\').last}');
          } else {
            final q = await _quarantine(famPath);
            log('  🧹 重複檔移至待刪區: ${famPath.split('\\').last} → $q（保留較大份）');
          }
        }
        // 家族同錄音舊份移走後若正本名空出，下方 resolveTargetName 會用正本名；
        // 正本仍是不同錄音時，專輯名不同才用專輯區隔（不用括號後綴）。
        if (!sameRec.contains(newPath) &&
            await File(newPath).exists() &&
            artist.isNotEmpty &&
            title.isNotEmpty &&
            (meta.album ?? '').trim().isNotEmpty) {
          final otherMeta = await MetadataReader.readLight(newPath);
          final album = meta.album!.trim();
          final otherAlbum = (otherMeta.album ?? '').trim();
          if (album.toLowerCase() != otherAlbum.toLowerCase()) {
            final altName = '$title - $artist - $album.$ext'
                .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')
                .replaceAll(RegExp(r'\s+'), ' ')
                .trim();
            final altPath = '$dir\\$altName';
            if (!await File(altPath).exists() && !isSelf(altPath)) {
              if (!dryRun) {
                await File(filePath).rename(altPath);
                log('  ✅ 已重新命名: ${filePath.split('\\').last} → $altName');
              } else {
                log('  📝 將重新命名: ${filePath.split('\\').last} → $altName');
              }
              return RenameResult(
                  success: true, oldPath: filePath, newPath: altPath, message: 'OK');
            }
          }
        }
      } catch (_) {}
    }

    final resolved = resolveTargetName(
      desiredName: newName,
      currentName: fileName,
      exists: (name) => File('$dir\\$name').existsSync(),
    );
    if (resolved == null) {
      // 基名被佔住而自己已是正確後綴（例如自己就是 (2)）→ 原地停住，
      // 不再被推到 (3) 下次又換回 (2)。
      return RenameResult(success: true, oldPath: filePath, newPath: filePath, message: '檔名已正確');
    }
    newPath = '$dir\\$resolved';
    newName = resolved;

    if (!dryRun) {
      await File(filePath).rename(newPath);
      log('  ✅ 已重新命名: ${filePath.split('\\').last} → $newName');
    } else {
      log('  📝 將重新命名: ${filePath.split('\\').last} → $newName');
    }

    return RenameResult(success: true, oldPath: filePath, newPath: newPath, message: 'OK');
  }

  /// 重複檔待刪區：libraryPath 上層的 duplicates/（在音樂庫掃描範圍外），
  /// 只移出庫不刪除，可還原；區內檔名撞了才加後綴。
  Future<String> _quarantine(String path) async {
    final qDir = Directory('${Directory(libraryPath).parent.path}\\duplicates');
    if (!qDir.existsSync()) qDir.createSync(recursive: true);
    final name = File(path).uri.pathSegments.last;
    var target = '${qDir.path}\\$name';
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    var n = 2;
    while (File(target).existsSync()) {
      target = '${qDir.path}\\$stem ($n)$ext';
      n++;
    }
    await File(path).rename(target);
    return target;
  }

  Future<Map<String, int>> batchRename(
      {bool dryRun = false, List<String>? providedFiles}) async {
    final dir = Directory(libraryPath);
    if (!await dir.exists()) return {'total': 0, 'renamed': 0, 'errors': 0, 'skipped': 0};

    int total = 0, renamed = 0, errors = 0, skipped = 0;
    bool accept(String path) {
      final low = path.toLowerCase();
      // 過濾暫存檔：enrich 失敗會留下 .meta_tmp2.mp3 / .tags.mp3 / .withart.mp3，
      // 這些不是真實音檔，掃進來只會產生一堆假錯誤（實測 323 個錯誤裡大多是它們）
      if (low.contains('.meta_tmp') ||
          low.contains('.tags.mp3') ||
          low.contains('.withart')) {
        return false;
      }
      return low.endsWith('.mp3') || low.endsWith('.m4a') || low.endsWith('.flac');
    }

    // providedFiles：管線 step4 共用 enrich 的掃描結果（路徑在 enrich 後不變），
    // 省一次全庫遞迴列舉；過濾條件與自掃完全相同。
    final List<String> files;
    if (providedFiles != null) {
      files = providedFiles.where(accept).toList();
    } else {
      files = <String>[];
      await for (final e in dir.list(recursive: true, followLinks: false)) {
        if (e is File && accept(e.path)) {
          files.add(e.path);
        }
      }
    }

    total = files.length;
    log('🔍 掃描到 $total 個音檔');

    for (int i = 0; i < files.length; i++) {
      // 單檔 throw（保留名/權限/被佔用）不可中斷整批：計錯繼續。
      RenameResult r;
      try {
        r = await renameFile(files[i], dryRun: dryRun);
      } catch (e) {
        errors++;
        log('  ❌ ${files[i].split('\\').last}: $e');
        continue;
      }
      if (r.success) {
        if (r.newPath != r.oldPath) {
          renamed++;
        } else {
          skipped++;
        }
      } else {
        errors++;
        log('  ❌ ${files[i].split('\\').last}: ${r.message}');
      }
      if ((i + 1) % 50 == 0 || i == files.length - 1) { log('  進度: ${i + 1}/$total (重新命名: $renamed)'); }
    }

    await MetadataReader.saveLightCache();
    log('✅ 完成: $renamed 個重新命名, $skipped 個跳過, $errors 個錯誤');
    return {'total': total, 'renamed': renamed, 'errors': errors, 'skipped': skipped};
  }
}
