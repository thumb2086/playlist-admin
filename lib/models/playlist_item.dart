/// Generic track/episode item for PlaylistDetailPage.
/// Works for both music playlists (GQL) and podcast shows (RSS).
class PlaylistItem {
  final String name;
  final String artist;
  final int durationMs;
  final String? coverUrl;
  final String audioQuery;  // Music: "Title - Artist"; Podcast: episode title
  final String? audioUrl;   // Podcast: direct RSS mp3 URL (null for music)
  final String? isrc;       // Spotify ISRC for accurate matching
  final String? album;      // Spotify album name (detail panel 顯示用)
  /// 明確標記「這是 Podcast 單集」（RSS 路徑）。歌曲一律 false。
  /// 沒有這個旗標前，下載器用「無 ISRC」猜單集——本地歌單／熱門曲目
  /// 的歌曲也不帶 ISRC，全部被誤判，在 podcasts\ 下留下一堆
  /// 「歌手, 歌手」空資料夾（2026-12-28 實際案例）。
  final bool isEpisode;

  const PlaylistItem({
    required this.name,
    this.artist = '',
    this.durationMs = 0,
    this.coverUrl,
    required this.audioQuery,
    this.audioUrl,
    this.isrc,
    this.album,
    this.isEpisode = false,
  });

  String get durationText {
    final m = (durationMs ~/ 60000).toString();
    final s = ((durationMs ~/ 1000) % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  // ── R1 佇列持久化：JSON 序列化（純函式，可單測）──

  /// 序列化：null 欄位省略（檔案小、還原端補預設）。
  Map<String, dynamic> toJson() => {
        'name': name,
        'artist': artist,
        'durationMs': durationMs,
        'audioQuery': audioQuery,
        if (coverUrl != null) 'coverUrl': coverUrl,
        if (audioUrl != null) 'audioUrl': audioUrl,
        if (isrc != null) 'isrc': isrc,
        if (album != null) 'album': album,
        if (isEpisode) 'isEpisode': true,
      };

  /// 還原：必要欄位（name／audioQuery）缺失或型別不對 → 回 null，
  /// 讓呼叫端「壞筆跳過」而不丟例外。其餘欄位壞值一律退回預設。
  static PlaylistItem? fromJson(Map<dynamic, dynamic> json) {
    final name = json['name'];
    final query = json['audioQuery'];
    if (name is! String || query is! String) return null;
    return PlaylistItem(
      name: name,
      artist: json['artist'] is String ? json['artist'] as String : '',
      durationMs:
          json['durationMs'] is num ? (json['durationMs'] as num).toInt() : 0,
      coverUrl: json['coverUrl'] is String ? json['coverUrl'] as String : null,
      audioQuery: query,
      audioUrl: json['audioUrl'] is String ? json['audioUrl'] as String : null,
      isrc: json['isrc'] is String ? json['isrc'] as String : null,
      album: json['album'] is String ? json['album'] as String : null,
      isEpisode: json['isEpisode'] == true,
    );
  }
}
