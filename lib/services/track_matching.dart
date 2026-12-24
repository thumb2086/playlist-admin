import 'cover_cache.dart';

/// 曲目判同純函式（R5 判同共用化）：pipeline 下載判同（step3 缺檔判定、
/// m3u8 重解析）與音樂庫「離線可播」過濾的**唯一真相來源**。
///
/// 三層判同：精確小寫 stem → 強正規化 [normSong] → 「標題核心|第一歌手」
/// [songKey]。R2 起兩處各持一份分叉過（改一邊忘一邊），R5 逐行比對確認
/// 完全同款後合併——本體逐字自兩處原版搬移，行為凍結（測試為證）：
/// 改這裡＝兩邊同步改；寧可不合併也不可改行為。
///
/// 歷史教訓（原 pipeline 註解保留）：
/// - 下載時 `song.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')`
///   但「已有」比對時只對 `toLowerCase()` 這個替換缺失 →
///   `24/7 Shining - AKB48 Team TP` 盤面變 `24_7 Shining - AKB48 Team TP`
///   比對永遠失敗 → 每次 pipeline 重複下載同一批（實測三輪
///   都「6 成功」，音檔庫數量卻一直停在 4971）。
/// - 標題核心鍵：標題內的括號/方括號段（feat./ft./from…）與第一位歌手
///   之後的歌手都不影響同一首歌的認定，避免寫法變體被判缺檔而重複
///   下載（實測 Fly Away / Flower 同輪下了兩份）。
///
/// 不含 traffic_estimator 的 `_normText`（podcast 集名用途，正規化
/// 需求不同，不入本檔）。
class TrackMatching {
  /// 強正規化：先去結尾的重複後綴 (2)(3)，再用 CoverCache.norm
  /// （小寫、只留英數與中日韓文字）：NBSP/標點/全半形差異都消掉，
  /// 否則同一首歌因寫法差異被判缺檔、每輪重複下載再靠後綴區隔。
  static String normSong(String s) {
    var t = s.replaceAll(RegExp(r'\s+\(\d+\)\s*$'), '').trim();
    t = t.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    return CoverCache.norm(t);
  }

  /// 「標題核心|第一歌手」鍵的成分：回傳 (標題核心, 第一歌手)。
  static (String, String) songKeyParts(String s) {
    var t = s.replaceAll(RegExp(r'\s+\(\d+\)\s*$'), '').trim();
    t = t.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final parts = t.split(' - ');
    final coreTitle = parts.first
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ');
    var firstArtist = '';
    if (parts.length > 1) {
      firstArtist =
          parts.sublist(1).join(' - ').split(RegExp(r'[,，、]')).first;
    }
    return (CoverCache.norm(coreTitle), CoverCache.norm(firstArtist));
  }

  /// 「標題核心|第一歌手」鍵（括號/方括號段與第二位之後的歌手
  /// 不影響同一首歌認定，寫法變體仍判同）。
  static String songKey(String s) {
    final (tc, fa) = songKeyParts(s);
    return '$tc|$fa';
  }
}
