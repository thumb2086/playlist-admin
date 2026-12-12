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
    final meta = await MetadataReader.read(filePath);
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
      // 目標被別的檔案佔住：同錄音（同大小，或時長差 <=2 秒）是重複下載，
      // 把多餘那份移去待刪區、保留較大那份當正本，音樂庫只留一份；
      // 不同錄音才用專輯名區隔（不用括號後綴），專輯一樣才落回後綴規則。
      final existing = File(newPath);
      try {
        final a = await existing.length();
        final b = await File(filePath).length();
        final otherMeta = await MetadataReader.read(newPath);
        final sameRecording = a == b ||
            (meta.durationSeconds != null &&
                otherMeta.durationSeconds != null &&
                (meta.durationSeconds! - otherMeta.durationSeconds!).abs() <=
                    2.0);
        if (sameRecording) {
          if (b > a) {
            // 自己較大：舊檔進待刪區，自己改名佔正本名。
            if (dryRun) {
              log('  📝 將移至待刪區（重複舊檔）: ${existing.path.split('\\').last}');
            } else {
              final q = await _quarantine(existing.path);
              log('  🧹 重複檔移至待刪區: ${existing.path.split('\\').last} → $q（保留較大份）');
            }
          } else {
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
        } else if (artist.isNotEmpty &&
            title.isNotEmpty &&
            (meta.album ?? '').trim().isNotEmpty) {
          final album = meta.album!.trim();
          final otherAlbum = (otherMeta.album ?? '').trim();
          if (album.toLowerCase() != otherAlbum.toLowerCase()) {
            final altName = '$title - $artist - $album.$ext'
                .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')
                .replaceAll(RegExp(r'\s+'), ' ')
                .trim();
            final altPath = '$dir\\$altName';
            if (!await File(altPath).exists() && !isSelf(altPath)) {
              newPath = altPath;
              newName = altName;
              if (!dryRun) {
                await File(filePath).rename(newPath);
                log('  ✅ 已重新命名: ${filePath.split('\\').last} → $newName');
              } else {
                log('  📝 將重新命名: ${filePath.split('\\').last} → $newName');
              }
              return RenameResult(
                  success: true, oldPath: filePath, newPath: newPath, message: 'OK');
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

  Future<Map<String, int>> batchRename({bool dryRun = false}) async {
    final dir = Directory(libraryPath);
    if (!await dir.exists()) return {'total': 0, 'renamed': 0, 'errors': 0, 'skipped': 0};

    int total = 0, renamed = 0, errors = 0, skipped = 0;
    final files = <String>[];
    await for (final e in dir.list(recursive: true, followLinks: false)) {
      if (e is File) {
        final low = e.path.toLowerCase();
        // 過濾暫存檔：enrich 失敗會留下 .meta_tmp2.mp3 / .tags.mp3 / .withart.mp3，
        // 這些不是真實音檔，掃進來只會產生一堆假錯誤（實測 323 個錯誤裡大多是它們）
        if (low.contains('.meta_tmp') ||
            low.contains('.tags.mp3') ||
            low.contains('.withart')) {
          continue;
        }
        if (low.endsWith('.mp3') || low.endsWith('.m4a') || low.endsWith('.flac')) {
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

    log('✅ 完成: $renamed 個重新命名, $skipped 個跳過, $errors 個錯誤');
    return {'total': total, 'renamed': renamed, 'errors': errors, 'skipped': skipped};
  }
}
