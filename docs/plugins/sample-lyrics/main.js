// 範例歌詞插件：查 lrclib.net 的同步歌詞。
//
// 可用介面（沙盒只提供這些）：
//   pa.fetch(url, {headers?, timeoutMs?}) -> Promise<{status, body}>
//       僅允許 manifest.allowedDomains 列出的網域；回應上限 1 MB。
//   pa.log(msg)                            -> 寫進插件日誌
//   pa.registerLyricsProvider({id, priority, fetch})
//       fetch(artist, track, album, durationSec) -> Promise<
//         {syncedLyrics?, plainLyrics?, artist?, track?, album?, durationSec?} | null
//       >；回 null 或沒有歌詞欄位＝找不到，鏈上交棒下一個來源。
//
// 沒有 dart:io、process、require、fetch（未白名單封裝）——沙盒裡不存在。
pa.registerLyricsProvider({
  id: 'sample-lyrics',
  priority: 50, // 數字越小越先試（內建 LRCLib=10、Lyrics.ovh=30）
  fetch: function (artist, track, album, durationSec) {
    var params = [
      'artist_name=' + encodeURIComponent(artist),
      'track_name=' + encodeURIComponent(track)
    ];
    if (album) params.push('album_name=' + encodeURIComponent(album));
    if (durationSec) params.push('duration=' + durationSec);
    return pa
      .fetch('https://lrclib.net/api/get?' + params.join('&'), {
        headers: { 'User-Agent': 'playlist-admin-sample-plugin/1.0.0' }
      })
      .then(function (r) {
        if (r.status !== 200) return null; // 404／429：交棒
        var d = JSON.parse(r.body);
        if (!d || (!d.syncedLyrics && !d.plainLyrics)) return null;
        return {
          syncedLyrics: d.syncedLyrics || null,
          plainLyrics: d.plainLyrics || null,
          artist: d.artistName || artist,
          track: d.trackName || track,
          album: d.albumName || album || '',
          durationSec: Math.round(d.duration || 0)
        };
      })
      .catch(function (e) {
        pa.log('查詢失敗: ' + e.message);
        return null;
      });
  }
});
