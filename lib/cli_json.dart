// --json 唯讀命令的 JSON 組裝：status／check／estimate／playlists／misses／budget
// 六個命令的輸出結構在這裡集中定義。全部是純函式（無 IO、無全域狀態、
// 不碰 ConfigService），測試直接驗鍵名、值型別與 jsonEncode round-trip。
//
// 規則：鍵名一律 snake_case；「取不到」一律 null（不用 -1 哨兵值）；
// 輸出行為與文字版共用同一份資料——文字版（無 --json）逐字不變，
// JSON 只是同一份數字的第二種表述。

/// 判定參數列是否要求 JSON 輸出。
bool wantsJson(List<String> args) => args.contains('--json');

/// status：庫狀態＋引擎即時狀態（引擎沒跑 → engine = null）。
Map<String, dynamic> statusJson({
  required String library,
  required int playlists,
  required int downloaded,
  Map<String, dynamic>? engine,
}) =>
    {
      'library': library,
      'playlists': playlists,
      'downloaded': downloaded,
      'engine': engine,
    };

/// status 的引擎區塊（probe 到控制面伺服器才有；沒 probe 到 → 呼叫端傳 null）。
/// 呼應文字版邏輯：title 非空才顯示 Player、pipeline 在跑才顯示進度。
Map<String, dynamic> engineStateJson({
  required int port,
  required Map<String, dynamic> state,
  required Map<String, dynamic> pipeline,
}) {
  final title = (state['title'] as String?) ?? '';
  final running = pipeline['running'] == true;
  return {
    'port': port,
    'playing': state['isPlaying'] == true,
    'title': title.isEmpty ? null : title,
    'artist': title.isEmpty ? null : (state['artist'] as String?),
    'pipeline_target': running ? (pipeline['target'] as String?) : null,
    'pipeline_progress':
        running ? (pipeline['progress'] as num?)?.toDouble() : null,
  };
}

/// 磁碟／流量合計區塊（check 與 estimate 共用）。
Map<String, dynamic> _sumJson({
  required int musicBytes,
  required int podcastBytes,
  required int freeBytes, // < 0 = 取不到
}) {
  final total = musicBytes + podcastBytes;
  final free = freeBytes >= 0 ? freeBytes : null;
  return {
    'music_bytes': musicBytes,
    'podcast_bytes': podcastBytes,
    'total_bytes': total,
    'free_bytes': free,
    'after_bytes': free == null ? null : (free - total < 0 ? 0 : free - total),
    'disk_enough': free == null ? null : free >= total,
  };
}

/// check：缺漏檢查（what = all／music／podcast；未查的項目為 0）。
Map<String, dynamic> checkJson({
  required String what,
  required int musicMissing,
  required int musicBytes,
  required int podcastEpisodes,
  required int podcastBytes,
  required int freeBytes,
  String? pyError,
}) =>
    {
      'what': what,
      'music_missing': musicMissing,
      'podcast_episodes': podcastEpisodes,
      'py_error': pyError,
      ..._sumJson(
        musicBytes: musicBytes,
        podcastBytes: podcastBytes,
        freeBytes: freeBytes,
      ),
    };

/// estimate：下載用量預估（音樂＋Podcast 全查，沒有 what 概念）。
Map<String, dynamic> estimateJson({
  required int musicMissing,
  required int musicBytes,
  required int podcastEpisodes,
  required int podcastBytes,
  required int freeBytes,
}) =>
    {
      'music_missing': musicMissing,
      'podcast_episodes': podcastEpisodes,
      ..._sumJson(
        musicBytes: musicBytes,
        podcastBytes: podcastBytes,
        freeBytes: freeBytes,
      ),
    };

/// playlists：歌單清單（依名稱排序，與文字版 rows.sort() 對齊）。
Map<String, dynamic> playlistsJson({
  required List<Map<String, dynamic>> rows,
}) {
  final sorted = [...rows]..sort(
      (a, b) => ((a['name'] ?? '') as String)
          .compareTo((b['name'] ?? '') as String),
    );
  return {
    'count': sorted.length,
    'playlists': sorted,
  };
}

/// misses：搜尋失敗記錄（list）。
Map<String, dynamic> missesJson({required List<String> misses}) => {
      'count': misses.length,
      'misses': misses,
    };

/// budget：流量預算總覽（reset 是寫入操作，不走這裡）。
Map<String, dynamic> budgetJson({
  required int? dailyLimitBytes, // null = 不限
  required int todayBytes, // < 0 = 取不到 → null
  required int? limitBytes, // null = 不限
  required int usedBytes,
  required bool usedIsEstimated, // true = 自己累加估算；false = Windows 介面實測
}) =>
    {
      'daily_limit_mb': dailyLimitBytes == null ? null : dailyLimitBytes ~/ 1048576,
      'today_bytes': todayBytes < 0 ? null : todayBytes,
      'limit_mb': limitBytes == null ? null : limitBytes ~/ 1048576,
      'used_bytes': usedBytes,
      'used_source': usedIsEstimated ? 'estimated' : 'windows',
      'has_limit': limitBytes != null,
      'has_daily_limit': dailyLimitBytes != null,
    };

/// budget today：只報今日用量。
Map<String, dynamic> budgetTodayJson({required int todayBytes}) => {
      'today_bytes': todayBytes < 0 ? null : todayBytes,
    };
