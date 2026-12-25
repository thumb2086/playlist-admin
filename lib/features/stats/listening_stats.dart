// R16 聽歌統計聚合：純函式（無 IO、無狀態，可單測）。
//
// 資料來源＝PlaybackHistory 服務的 typed entries（走服務 API 讀取，
// 不自行 jsonDecode；`{"_repaired":n,"entries":[...]}` 格式相容由服務負責）。
// 聚合時機＝StatsViewModel.load() 尾段算一次存欄位，UI 只讀欄位
// （build 逐幀重算禁止）；時間窗切換（使用者互動）才重算。
import '../../services/playback_history.dart';

/// 空白欄位的統一顯示名。
const String kUnknownLabel = '未知';

/// 歌手聚合列：name＝顯示名（空 artist 歸「未知」）、count＝播放次數。
typedef ArtistStat = ({String name, int count});

/// 歌曲聚合列：key＝分組識別鍵（「曲名 - 歌手」組合，空欄歸「未知」；
/// title 為主、artist 為輔）、display＝列顯示名（原始欄、不綴「未知」）、
/// title／artist＝原始欄值。
typedef TrackStat = ({
  String key,
  String display,
  String title,
  String artist,
  int count
});

/// 每日收聽桶：day＝local 當天 00:00、plays＝當日播放次數。
typedef DailyPlays = ({DateTime day, int plays});

/// 總計：plays＝總播放次數、tracks＝不同曲目數、artists＝不同歌手數、
/// minutes＝累計聆聽分鐘（durationMs 換算）。
typedef ListenTotals = ({int plays, int tracks, int artists, int minutes});

/// 最常聽的歌手：group by artist（空 artist 歸「未知」），
/// 次數降序、同次數字典序，取前 [n]。
List<ArtistStat> topArtists(List<PlaybackEntry> entries, {int n = 10}) {
  final counts = <String, int>{};
  for (final e in entries) {
    final name = e.artist.isEmpty ? kUnknownLabel : e.artist;
    counts[name] = (counts[name] ?? 0) + 1;
  }
  final list =
      counts.entries.map((x) => (name: x.key, count: x.value)).toList();
  list.sort((a, b) {
    final byCount = b.count.compareTo(a.count);
    if (byCount != 0) return byCount;
    return a.name.compareTo(b.name); // 同分字典序
  });
  return list.take(n).toList();
}

/// 「曲名 - 歌手」分組識別鍵（空欄歸「未知」）。
String _trackKey(String title, String artist) =>
    '${title.isEmpty ? kUnknownLabel : title}'
    ' - ${artist.isEmpty ? kUnknownLabel : artist}';

/// 列顯示名：兩欄皆有值＝「曲名 - 歌手」；單欄有值只顯示該欄；全空＝「未知」。
String _trackDisplay(String title, String artist) {
  if (title.isEmpty && artist.isEmpty) return kUnknownLabel;
  if (artist.isEmpty) return title;
  if (title.isEmpty) return artist;
  return '$title - $artist';
}

/// 最常聽的歌曲：以（title, artist）二元組分組（同名不同歌手＝不同曲），
/// 次數降序、同次數以 key 字典序，取前 [n]。顯示名與 key 分開回傳。
List<TrackStat> topTracks(List<PlaybackEntry> entries, {int n = 10}) {
  // 分組內部鍵用 \u0000 接合：避免「A - B」+「C」與「A」+「B - C」
  // 這類字串拼接歧義（與服務層 topTracks 同規則）。
  final counts = <String, int>{};
  final first = <String, PlaybackEntry>{}; // 各組首筆（保留原始欄值）
  for (final e in entries) {
    final k = '${e.title}\u0000${e.artist}';
    counts[k] = (counts[k] ?? 0) + 1;
    first[k] ??= e;
  }
  final list = <TrackStat>[];
  counts.forEach((k, c) {
    final e = first[k]!;
    list.add((
      key: _trackKey(e.title, e.artist),
      display: _trackDisplay(e.title, e.artist),
      title: e.title,
      artist: e.artist,
      count: c,
    ));
  });
  list.sort((a, b) {
    final byCount = b.count.compareTo(a.count);
    if (byCount != 0) return byCount;
    return a.key.compareTo(b.key); // 同分字典序
  });
  return list.take(n).toList();
}

/// 日曆天序號：取年月日組做 UTC 純日曆運算（DST／時區位移皆不影響分桶）。
int _calendarDay(DateTime t) =>
    DateTime.utc(t.year, t.month, t.day).millisecondsSinceEpoch ~/ 86400000;

/// 每日收聽：近 [days] 天（含今天）補零連續，依 playedAt 分
/// local 時區當天桶（當天 00:00 起），回舊→新的連續天列表。
/// 窗口外（更舊）與未來時刻不進桶（仍會計入次數榜，榜與時間桶彼此獨立）。
///
/// playedAt 於 PlaybackEntry 模型為非空欄位（服務層 fromJson 對缺失／
/// 壞時間戳已 fallback 成 now()），故此層不存在「時間戳缺失」案例。
List<DailyPlays> weeklyActivity(List<PlaybackEntry> entries, {int days = 14}) {
  final now = DateTime.now();
  final todayNum = _calendarDay(now);
  final result = List<DailyPlays>.generate(days, (i) {
    final day = DateTime(now.year, now.month, now.day - (days - 1 - i));
    return (day: day, plays: 0);
  });
  for (final e in entries) {
    final offset = days - 1 - (todayNum - _calendarDay(e.playedAt));
    if (offset < 0 || offset >= days) continue; // 窗口外／未來時刻跳過
    final cur = result[offset];
    result[offset] = (day: cur.day, plays: cur.plays + 1);
  }
  return result;
}

/// 總計：plays＝總播放次數；tracks＝不同曲目數（(title, artist) 二元組）；
/// artists＝不同歌手數（空 artist 歸「未知」計入，與 topArtists 榜同規則）；
/// minutes＝累計聆聽分鐘。
ListenTotals listenTotals(List<PlaybackEntry> entries) {
  final tracks = <String>{};
  final artists = <String>{};
  var ms = 0;
  for (final e in entries) {
    tracks.add('${e.title}\u0000${e.artist}');
    artists.add(e.artist.isEmpty ? kUnknownLabel : e.artist);
    ms += e.durationMs;
  }
  return (
    plays: entries.length,
    tracks: tracks.length,
    artists: artists.length,
    minutes: ms ~/ 60000,
  );
}
