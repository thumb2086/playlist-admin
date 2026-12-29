import 'dart:io';

import '../services/player_controller.dart';
import '../services/sync_client.dart';

/// 封面解析（R49 自 player_bar.dart 原封抽出成公開可測單元）：
/// stem 計算、封面存在性快取、同步封面 fallback 順序——R41 熱路徑重構
/// 的三件組。行為與 player_bar 內聯版逐字相同（只改可見性與注入點）。

/// 由本機播放路徑取檔名 stem（去副檔名）— 封面解析共用。
String stemOfPath(String path) => path
    .split(RegExp(r'[\\/]'))
    .last
    .replaceAll(RegExp(r'\.\w+$'), '');

/// 封面檔存在性快取：build 熱路徑每幀呼叫，逐幀 statSync 是同步磁碟探測。
/// 陽性結果快取 5 分鐘（圖被刪由 Image.file 的 errorBuilder 兜底回 placeholder），
/// 陰性結果只快取 30 秒（同步剛補下來的封面很快能被看到）。
/// 單次 statSync 取代舊寫法的 existsSync（＋lengthSync 兩次探測）。
class CoverFileCache {
  static final _entries = <String, (bool, DateTime)>{};

  static bool exists(String path, {required bool nonEmpty}) {
    final now = DateTime.now();
    final hit = _entries[path];
    if (hit != null && now.isBefore(hit.$2)) return hit.$1;
    final st = File(path).statSync();
    final ok = st.type == FileSystemEntityType.file && (!nonEmpty || st.size > 0);
    _entries[path] = (ok, now.add(Duration(seconds: ok ? 300 : 30)));
    return ok;
  }

  /// 測試用：清快取（單例 static 跨測試會殘留）。
  static void debugClear() => _entries.clear();
}

/// 同步封面 fallback 的純決策函式（依賴全注入，測試可不碰磁碟/單例）：
/// 1) 現在播放路徑的 stem（存在即可，含 0-byte 檔，與舊 existsSync 語意相同）
/// 2) 「曲名 - 歌手」stem（須存在且非空；涵蓋未下載到本機的串流曲）
String? resolveSyncedCover({
  required String? playingPath,
  required String title,
  required String artist,
  required String? Function(String stem) coverPathOf,
  required bool Function(String path, {required bool nonEmpty}) exists,
}) {
  if (playingPath != null) {
    final p = coverPathOf(stemOfPath(playingPath));
    if (p != null && exists(p, nonEmpty: false)) return p;
  }
  final byTitle = coverPathOf('$title - $artist');
  if (byTitle != null && exists(byTitle, nonEmpty: true)) return byTitle;
  return null;
}

/// 實際接線（與舊 player_bar 私有版逐字同序）：
/// [PlayerController] 的三個 getter → [SyncClient.localTrackCoverPath] →
/// [CoverFileCache.exists]。
String? syncedCoverFor(PlayerController ctrl) => resolveSyncedCover(
      playingPath: ctrl.currentPlayingPath,
      title: ctrl.title,
      artist: ctrl.artist,
      coverPathOf: SyncClient.localTrackCoverPath,
      exists: CoverFileCache.exists,
    );
