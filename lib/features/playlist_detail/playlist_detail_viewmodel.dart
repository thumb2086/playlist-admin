import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import '../../models/playlist_item.dart';
import '../../services/artwork_embedder.dart';
import '../../services/audio_exts.dart';
import '../../services/config_service.dart';
import '../../services/cover_cache.dart';
import '../../services/favorites_service.dart';
import '../../services/fs_paths.dart';
import '../../services/player_controller.dart';
import '../../services/podcast_service.dart';
import '../../services/playlist_share.dart';
import '../../services/spotify_gql_client.dart';
import '../../services/spotify_session.dart';
import '../../services/youtube_service.dart';

/// 歌單詳情頁狀態（Phase 4）：曲目副本與封面補齊（世代守衛）、本機掃描比對、
/// 收藏、訂閱、逐曲/整單下載。SnackBar 經 onMessage 回呼交還 Screen 顯示；
/// 播放（playAll）等導覽操作留 Screen，builder 只讀本 VM 欄位。
class PlaylistDetailViewModel extends ChangeNotifier {
  PlaylistDetailViewModel({
    required String title,
    required List<PlaylistItem> items,
    String? coverUrl,
    String? spotifyUrl,
    String? subscribeUrl,
  })  : _title = title,
        _coverUrlParam = coverUrl,
        _spotifyUrl = spotifyUrl,
        _subscribeUrl = subscribeUrl {
    _items = List.of(items);
    _loadFavorites();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scanLocalTracks();
      _enrichCovers();
    });
  }

  String _title;
  final String? _coverUrlParam;
  String? _spotifyUrl;
  final String? _subscribeUrl;
  bool _disposed = false;

  /// Track indices currently being downloaded.
  final Set<int> downloading = {};
  /// Track indices that have been downloaded in this session.
  final Set<int> downloaded = {};
  /// Download progress per track (0.0 - 1.0).
  final Map<int, double> progress = {};
  /// Which tracks are already on disk (filled async after first frame).
  Set<int> localTracks = {};
  // index -> 對應的本機檔 stem（單曲封面檔名與它對齊用）。
  Map<int, String> localStems = {};
  Set<String> favorites = {};
  bool subscribed = false;
  bool downloadingAll = false;
  // 封面/時長補齊用的可變副本（widget.items 是 final，enrichment 只加
  // coverUrl/durationMs/album，name/artist/audioQuery 絕不動 → 播放匹配不受影響）。
  late List<PlaylistItem> _items;
  String? _headerCover;
  int _coverGen = 0;

  /// 訊息回呼：(訊息, 秒數>0 時顯示秒數，0=預設) — 由 Screen 顯示 SnackBar。
  void Function(String msg, int secs)? onMessage;

  List<PlaylistItem> get items => _items;

  /// 頁面封面：補齊後的 header 封面 > 呼叫端給的 > null（佔位圖）。
  String? get pageCover => _headerCover ?? _coverUrlParam;

  /// 已訂閱狀態：進頁面即判 config（不只依賴點過訂閱鈕的 flag）。
  bool get alreadySubscribed =>
      subscribed ||
      ConfigService.instance.config.podcastSubscriptions.containsKey(_title);

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// 同一 State 被重用時整份重置（見 Screen.didUpdateWidget 轉呼）。
  void updateParams({
    required String title,
    required List<PlaylistItem> items,
    String? coverUrl,
    String? spotifyUrl,
    String? subscribeUrl,
  }) {
    if (title == _title &&
        _lastItemsIdentical(items)) {
      return;
    }
    _title = title;
    _spotifyUrl = spotifyUrl;
    _coverGen++;
    _items = List.of(items);
    _headerCover = null;
    downloading.clear();
    downloaded.clear();
    progress.clear();
    localTracks = {};
    subscribed = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      _scanLocalTracks();
      _enrichCovers();
    });
  }

  bool _lastItemsIdentical(List<PlaylistItem> items) =>
      identical(_items, items);

  /// 封面快取 key：ISRC 優先，否則正規化「曲名 - 歌手」（共用 CoverCache）。
  static String _coverKey(String? isrc, String name, String artist) =>
      CoverCache.key(isrc, name, artist);

  static String _normName(String name, String artist) =>
      CoverCache.norm('$name - $artist');

  static String? _playlistIdFromUrl(String? url) {
    if (url == null || url.isEmpty) return null;
    return RegExp(r'playlist[/:]([A-Za-z0-9]+)').firstMatch(url)?.group(1);
  }

  Future<Map<String, dynamic>> _loadCoverCache() => CoverCache.load();

  Future<void> _saveCoverCache(Map<String, dynamic> cache) =>
      CoverCache.save(cache);

  /// 背景補封面+時長：先套磁碟快取（秒開、離線可看），再一次 playlist
  /// fetch 補缺的（單次呼叫覆蓋整單，非逐曲打 API）。未登入/無 URL/
  /// 斷網 → 靜默維持佔位圖，不報錯不洗畫面。
  Future<void> _enrichCovers() async {
    final gen = ++_coverGen;
    if (_items.isEmpty) return;
    if (_headerCover == null) {
      final first = _items
          .map((e) => e.coverUrl)
          .firstWhere((c) => c != null && c.isNotEmpty, orElse: () => null);
      if (first != null) _headerCover = first;
    }
    if (_items.every((e) => (e.coverUrl ?? '').isNotEmpty)) {
      return;
    }
    var url = _spotifyUrl;
    if (url == null || url.isEmpty) {
      try {
        url = ConfigService.instance.config.urlNames.entries
            .firstWhere((e) => e.value == _title)
            .key;
      } catch (_) {
        url = null;
      }
    }
    final id = _playlistIdFromUrl(url);
    if (id == null || id.isEmpty) return;
    if (!SpotifySession.instance.isLoggedIn) return;
    final cache = await _loadCoverCache();
    if (gen != _coverGen || _disposed) return;
    var changed = _applyCoverCache(cache);
    if (changed && gen == _coverGen) _notify();
    final missing =
        _items.where((e) => (e.coverUrl ?? '').isEmpty).length;
    if (missing == 0) return;
    final gql = SpotifyGqlClient();
    try {
      final all = <SpotifyTrackItem>[];
      var offset = 0;
      const step = 50;
      while (true) {
        final data = await gql.fetchPlaylist(id, offset: offset, limit: step);
        if (gen != _coverGen || _disposed) return;
        if (offset == 0) {
          final pc = SpotifyTrackItem.parsePlaylistCover(data);
          if (pc != null) {
            _headerCover = pc;
            _notify();
          }
        }
        final tracks = SpotifyTrackItem.parsePlaylistTracks(data);
        if (tracks.isEmpty) break;
        all.addAll(tracks);
        if (tracks.length < step || all.length >= _items.length) break;
        offset += step;
      }
      if (gen != _coverGen || _disposed) return;
      if (_matchAndApply(all, cache)) {
        if (_headerCover == null) {
          final first = _items
              .map((e) => e.coverUrl)
              .firstWhere((c) => c != null && c.isNotEmpty, orElse: () => null);
          if (first != null) _headerCover = first;
        }
        await _saveCoverCache(cache);
        if (!_disposed && gen == _coverGen) _notify();
      }
      // 輪替掉的曲目（playlist fetch 沒有）→ 逐曲搜尋兜底。
      // 3 並行、可取消、結果寫透快取（一次成本，之後秒開）。
      // playlist 整單失敗也不影響：search 照跑（內層各自 try）。
      try {
        await _enrichMissingBySearch(gql, cache, gen);
      } catch (_) {}
      if (!_disposed && gen == _coverGen) _notify();
    } catch (_) {}
  }

  /// 逐曲搜尋補封面（playlist 輪替後不在名單內的曲目用）。
  Future<void> _enrichMissingBySearch(
      SpotifyGqlClient gql, Map<String, dynamic> cache, int gen) async {
    final missing = <int>[];
    for (int i = 0; i < _items.length; i++) {
      if ((_items[i].coverUrl ?? '').isEmpty) missing.add(i);
    }
    var saved = false;
    for (int k = 0; k < missing.length; k += 3) {
      if (gen != _coverGen || _disposed) return;
      final chunk = missing.sublist(k, (k + 3).clamp(0, missing.length));
      final results = await Future.wait(chunk.map((i) async {
        final it = _items[i];
        final q = '${it.name} ${it.artist}'.trim();
        if (q.isEmpty) return <SpotifyTrackItem>[];
        try {
          final data = await gql.searchTracks(q, limit: 5);
          return SpotifyTrackItem.parseSearchTracks(data);
        } catch (_) {
          return <SpotifyTrackItem>[];
        }
      }));
      if (gen != _coverGen || _disposed) return;
      var changed = false;
      for (int j = 0; j < chunk.length; j++) {
        if (results[j].isEmpty) continue;
        // 驗收：首個「曲名相符」的結果才收（防搜尋第一名是別的歌）。
        SpotifyTrackItem? pick;
        final want = _norm(_items[chunk[j]].name);
        for (final t in results[j]) {
          final nt = _norm(t.name);
          if (want.length >= 2 &&
              nt.length >= 2 &&
              (nt.contains(want) || want.contains(nt))) {
            pick = t;
            break;
          }
        }
        pick ??= results[j].first;
        if (_matchOne(chunk[j], [pick], {}, {}, cache)) changed = true;
      }
      if (changed) {
        await _saveCoverCache(cache);
        saved = true;
        if (!_disposed && gen == _coverGen) _notify();
      }
    }
    if (!saved) await _saveCoverCache(cache);
  }

  /// 套用磁碟快取。回傳是否有變動。
  bool _applyCoverCache(Map<String, dynamic> cache) {
    var changed = false;
    for (int i = 0; i < _items.length; i++) {
      final it = _items[i];
      if ((it.coverUrl ?? '').isNotEmpty && it.durationMs > 0) continue;
      final e = cache[_coverKey(it.isrc, it.name, it.artist)];
      if (e is Map) {
        _items[i] = PlaylistItem(
          name: it.name,
          artist: it.artist,
          durationMs:
              (e['d'] as num?)?.toInt() ?? it.durationMs,
          coverUrl: (e['c'] as String?) ?? it.coverUrl,
          audioQuery: it.audioQuery,
          audioUrl: it.audioUrl,
          isrc: it.isrc,
          album: (e['a'] as String?) ?? it.album,
        );
        changed = true;
      }
    }
    return changed;
  }

  /// Spotify 曲目配對到本機條目（只補 cover/duration/album）。
  /// 檔名「曲名 - 歌手」順序與 Spotify displayName 一致時走精確比對；
  /// Daily Mix 每日輪替、m3u8 快照是舊的，另有不分順序的 both-parts 兜底。
  /// 回傳是否有變動（同時寫透磁碟快取 map，呼叫端負責存檔）。
  bool _matchAndApply(
      List<SpotifyTrackItem> tracks, Map<String, dynamic> cache,
      {Set<int>? only}) {
    final byIsrc = <String, SpotifyTrackItem>{};
    final full = <String, SpotifyTrackItem>{};
    for (final t in tracks) {
      if ((t.isrc ?? '').isNotEmpty) {
        byIsrc[t.isrc!.toLowerCase()] = t;
      }
      final disp = _normName(t.name, t.artists.join(', '));
      full.putIfAbsent(disp, () => t);
      full.putIfAbsent(_normName(t.artists.join(', '), t.name), () => t);
    }
    var changed = false;
    for (int i = 0; i < _items.length; i++) {
      if (only != null && !only.contains(i)) continue;
      if (_matchOne(i, tracks, byIsrc, full, cache)) changed = true;
    }
    return changed;
  }

  /// 單條目配對（供 playlist 整批與逐曲搜尋共用）。
  bool _matchOne(int i, List<SpotifyTrackItem> tracks,
      Map<String, SpotifyTrackItem> byIsrc, Map<String, SpotifyTrackItem> full,
      Map<String, dynamic> cache) {
    final it = _items[i];
    final needCover = (it.coverUrl ?? '').isEmpty;
    final needDur = it.durationMs <= 0;
    if (!needCover && !needDur) return false;
    SpotifyTrackItem? hit;
    if ((it.isrc ?? '').isNotEmpty) {
      hit = byIsrc[it.isrc!.toLowerCase()];
    }
    final stem = _normName(it.name, it.artist);
    hit ??= full[stem];
    // both-parts（不分順序）：曲名與首位歌手同時出現在 stem 裡。
    if (hit == null) {
      for (final t in tracks) {
        final nt = _norm(t.name);
        final na = _norm(t.artists.isNotEmpty ? t.artists.first : '');
        if (nt.length >= 2 &&
            na.length >= 2 &&
            stem.contains(nt) &&
            stem.contains(na)) {
          hit = t;
          break;
        }
      }
    }
    // 曲名單獨出現（len>=3，避開單字誤配）。
    if (hit == null) {
      for (final t in tracks) {
        final nt = _norm(t.name);
        if (nt.length >= 3 && stem.contains(nt)) {
          hit = t;
          break;
        }
      }
    }
    if (hit == null) return false;
    _items[i] = PlaylistItem(
      name: it.name,
      artist: it.artist,
      durationMs:
          needDur && hit.durationMs > 0 ? hit.durationMs : it.durationMs,
      coverUrl: needCover ? hit.coverUrl : it.coverUrl,
      audioQuery: it.audioQuery,
      audioUrl: it.audioUrl,
      isrc: it.isrc,
      album: (it.album ?? '').isEmpty ? hit.album : it.album,
    );
    cache[_coverKey(it.isrc, it.name, it.artist)] = {
      'c': hit.coverUrl,
      'd': hit.durationMs,
      'a': hit.album,
    };
    return true;
  }

  static String _norm(String s) => CoverCache.norm(s);

  Future<void> _scanLocalTracks() async {
    final found = await _findLocalTracksAsync();
    if (!_disposed) {
      localTracks = found;
      _notify();
    }
  }

  Future<void> _loadFavorites() async {
    final favs = await FavoritesService.load();
    if (!_disposed) {
      favorites = favs;
      _notify();
    }
  }

  static String _favKey(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  bool isFav(PlaylistItem item) {
    final key = _favKey('${item.name} - ${item.artist}');
    return favorites.any((f) => _favKey(f) == key);
  }

  Future<void> toggleFav(PlaylistItem item) async {
    final key = '${item.name} - ${item.artist}';
    final favs = await FavoritesService.load();
    final match = favs.firstWhere(
      (f) => _favKey(f) == _favKey(key),
      orElse: () => '',
    );
    if (match.isNotEmpty) {
      await FavoritesService.toggle(match);
    } else {
      await FavoritesService.toggle(key);
    }
    await _loadFavorites();
  }

  /// Check which tracks already exist in the local music library.
  /// 全 async：本來在 initState 同步掃目錄，且快取目錄被每首歌重列一次 O(N×M)。
  /// 現在兩個目錄各只列一次，之後全是記憶體比對。
  Future<Set<int>> _findLocalTracksAsync() async {
    final result = <int>{};
    final stemMap = <int, String>{};
    if (_items.isEmpty) return result;
    final cfg = ConfigService.instance.config;
    final musicDir = Directory(cfg.musicPath);
    final localFiles = <String>{};
    if (await musicDir.exists()) {
      await for (final f in musicDir.list(recursive: true, followLinks: false)) {
        // 全站正規集合（見 audio_exts）：過渡 m4a/webm 也認，免得誤判缺檔。
        if (f is File && isAudioFile(f.path)) {
          localFiles.add(f.uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase());
        }
      }
    }
    // Stream cache: scan ONCE (was re-listed per track).
    final cacheNames = <String>[];
    final cacheDir = Directory(cfg.streamCachePath);
    if (await cacheDir.exists()) {
      await for (final f in cacheDir.list()) {
        if (f is File && f.path.endsWith('.mp3')) {
          try {
            if (await f.length() > 65536) {
              cacheNames.add(f.path.split(Platform.pathSeparator).last.toLowerCase());
            }
          } catch (_) {}
        }
      }
    }
    for (int i = 0; i < _items.length; i++) {
      final query = _items[i].audioQuery.toLowerCase();
      var hit = false;
      String? matchedStem;
      for (final local in localFiles) {
        if (local == query || local.contains(query) || query.contains(local)) {
          hit = true;
          matchedStem = local;
          break;
        }
      }
      if (!hit && query.isNotEmpty) {
        // 空 query 的 prefix 是 ''，contains('') 恆真會誤標：直接跳過。
        final prefix = query.substring(0, query.length.clamp(0, 20));
        if (prefix.isNotEmpty) {
          for (final name in cacheNames) {
            if (name.contains(prefix)) { hit = true; break; }
          }
        }
      }
      // 單集候選（有 audioUrl 或無 ISRC）→ podcasts\ 資料夾也算已下載。
      if (!hit) {
        final it = _items[i];
        final isEp = (it.audioUrl != null && it.audioUrl!.isNotEmpty) ||
            (it.isrc ?? '').isEmpty;
        if (isEp) {
          final shows = <String>{
            it.artist,
            PlayerController.instance.matchSubscribedShow(it.artist),
          };
          for (final s in shows) {
            if (s.isEmpty) continue;
            if (PodcastService.instance
                .isEpisodeDownloaded(it.name, it.audioUrl ?? '',
                    podcastName: s)) { hit = true; break; }
          }
        }
      }
      if (hit) {
        result.add(i);
        if (matchedStem != null) stemMap[i] = matchedStem;
      }
    }
    localStems = stemMap;
    return result;
  }

  bool isLocal(int index) => localTracks.contains(index) || downloaded.contains(index);
  bool isDownloading(int index) => downloading.contains(index);

  /// Register the Spotify playlist URL in config so Pipeline can scrape it.
  void registerSpotifyUrl() {
    if (_spotifyUrl == null) return;
    ConfigService.registerSpotifyUrl(_spotifyUrl!, _title);
  }

  Future<void> downloadTrack(int index) async {
    if (isLocal(index) || isDownloading(index)) return;
    final item = _items[index];
    downloading.add(index);
    progress[index] = 0;
    _notify();
    try {
      // ── 單集判別：有 audioUrl，或無 ISRC（Spotify episode 沒有 isrc）→
      //    RSS 解析 → 下載到 podcasts\<節目>\（跟 podcast pipeline 同資料夾），
      //    絕不混進音樂庫（否則會被 _Unsorted 收進歌單）。
      final isEpisodeCandidate = (item.audioUrl != null && item.audioUrl!.isNotEmpty) ||
          ((item.isrc ?? '').isEmpty && item.audioUrl == null);
      PlaylistItem? ep;
      if (item.audioUrl != null && item.audioUrl!.isNotEmpty) {
        ep = item;
      } else if (isEpisodeCandidate) {
        ep = await PlayerController.instance
            .findEpisodeByTitle(item.name, showHint: item.artist);
      }
      if (ep != null) {
        final show = PlayerController.instance.matchSubscribedShow(ep.artist);
        debugPrint('[DL] $index episode -> podcasts\\$show');
        await PodcastService.instance.downloadEpisode(
          '',
          0,
          (p) { if (!_disposed) { progress[index] = p * 0.95; _notify(); } },
          podcastName: show,
          knownTitle: ep.name,
          knownAudioUrl: ep.audioUrl,
        );
        final ok = PodcastService.instance
            .isEpisodeDownloaded(ep.name, ep.audioUrl ?? '', podcastName: show);
        if (ok) {
          if (!_disposed) {
            downloaded.add(index);
            progress[index] = 1.0;
            _notify();
          }
        } else if (!_disposed) {
          onMessage?.call('單集下載失敗: ${ep.name}', 2);
        }
        return;
      }
      // ── 非單集（真歌）→ 原音樂下載路徑（進音樂庫，歌單 m3u8 會收錄）。
      final cfg = ConfigService.instance.config;
      final musicDir = Directory(cfg.musicPath);
      await musicDir.create(recursive: true);
      final finalName = '${item.name} - ${item.artist}'.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      // 同 stem 任一副檔名（mp3/m4a/webm）都算已下載：手機下的 m4a
      // 同步回電腦後，桌面不該再重下一份 mp3。
      final stemLower = finalName.toLowerCase();
      var haveLocal = File(joinPath(musicDir.path, '$finalName.mp3')).existsSync();
      if (!haveLocal) {
        try {
          await for (final f in musicDir.list(followLinks: false)) {
            if (f is! File) continue;
            final n = f.uri.pathSegments.last.toLowerCase();
            if ((n.endsWith('.m4a') || n.endsWith('.webm')) &&
                n.replaceAll(RegExp(r'\.\w+$'), '') == stemLower) {
              haveLocal = true;
              break;
            }
          }
        } catch (_) {}
      }
      final finalPath = joinPath(musicDir.path, '$finalName.mp3');
      if (haveLocal) {
        if (!_disposed) {
          localTracks.add(index);
          downloaded.add(index);
          progress[index] = 1.0;
          _notify();
        }
        return;
      }
      // Prefer artist+title for better YouTube matching, not ISRC.
      // （手機無下載：下載鈕已隱藏，這裡只剩桌面走。下面是 ffmpeg 轉 mp3＋嵌封面。）
      final searchQuery = '${item.artist} ${item.name}'.trim();
      debugPrint('[DL] $index start: query="$searchQuery" isrc=${item.isrc}');
      final streamResult = await YoutubeService.instance.resolveStream(searchQuery)
          .timeout(const Duration(seconds: 30), onTimeout: () {
        debugPrint('[DL] $index TIMEOUT resolving: $searchQuery');
        return null;
      });
      if (streamResult == null) {
        debugPrint('[DL] $index NOT FOUND: ${item.name}');
        if (!_disposed) {
          onMessage?.call('找不到: ${item.name}', 2);
        }
        return;
      }
      debugPrint('[DL] $index resolved: ${streamResult.title}');
      if (!_disposed) {
        progress[index] = 0.3;
        _notify();
      }
      final tmpPath = joinPath(musicDir.path, 'dl_${finalName.hashCode.toRadixString(16)}.mp3');
      final ffmpeg = cfg.resolvedFfmpegPath;
      debugPrint('[DL] $index ffmpeg: $ffmpeg');
      final proc = await Process.start(
        ffmpeg,
        ['-y', '-i', streamResult.audioUrl, '-vn', '-acodec', 'libmp3lame', '-q:a', '0', '-ac', '2', tmpPath],
        runInShell: false, // URL 含 &：不可經 cmd（分隔符會腰斬 ffmpeg 參數）
        );
      // stderr 也要排空，否則輸出大時 pipe 塞住 deadlock；
      // 先掛 exitCode timeout 再收 stderr，避免 ffmpeg 僵住時 join 永遠等不到。
      unawaited(proc.stdout.drain());
      final codeFuture = proc.exitCode.timeout(
        const Duration(seconds: 90), onTimeout: () { proc.kill(); return -1; },
      );
      final stderrFuture = proc.stderr.transform(utf8.decoder).join();
      final code = await codeFuture;
      // Capture stderr for debugging.
      final stderrOutput = await stderrFuture.timeout(
        const Duration(seconds: 10), onTimeout: () => '');
      if (!_disposed) {
        progress[index] = 0.5;
        _notify();
      }
      if (code == 0 && File(tmpPath).existsSync()) {
        if (File(finalPath).existsSync()) await File(finalPath).delete();
        await File(tmpPath).rename(finalPath);
        debugPrint('[DL] $index OK: $finalPath');
        // 內嵌封面（下載鏈本來就沒圖：YouTube 音源無圖 + ffmpeg -vn）。
        final art = await ArtworkEmbedder.instance.embedForFile(
          finalPath, title: item.name, artist: item.artist);
        debugPrint('[DL] $index artwork: $art');
        if (!_disposed) {
          localTracks.add(index);
          downloaded.add(index);
          progress[index] = 1.0;
          _notify();
        }
      } else {
        debugPrint('[DL] $index ffmpeg FAILED exit=$code stderr=$stderrOutput');
        if (!_disposed) {
          onMessage?.call('下載失敗: ${item.name} (exit=$code)', 3);
        }
      }
    } catch (e) {
      debugPrint('[DL] error: $e');
    } finally {
      if (!_disposed) {
        downloading.remove(index);
        _notify();
      }
    }
  }

  /// 就地訂閱：寫入 config（跟 Download 頁同一份 podcastSubscriptions）。
  /// 回傳要顯示的 SnackBar 訊息（null=無事發生）。
  String? subscribe() {
    final url = _subscribeUrl;
    if (url == null || url.isEmpty) return null;
    final cfg = ConfigService.instance.config;
    cfg.podcastSubscriptions[_title] = url;
    ConfigService.instance.save();
    subscribed = true;
    _notify();
    return '已訂閱「$_title」— Pipeline 也會抓它的新集數';
  }

  Future<void> downloadAll() async {
    // 跑一半再按一次 = 取消。
    if (downloadingAll) { downloadingAll = false; _notify(); return; }
    registerSpotifyUrl();
    final toDownload = <int>[];
    for (int i = 0; i < _items.length; i++) {
      if (!isLocal(i) && !isDownloading(i)) {
        toDownload.add(i);
      }
    }
    if (toDownload.isEmpty) return;
    downloadingAll = true;
    _notify();
    try {
      // Serial：跟音樂鏈路一致（YouTube 限流只能 serial），百首單可中途取消。
      for (final i in toDownload) {
        if (!downloadingAll) break;
        if (!isLocal(i)) await downloadTrack(i);
      }
    } finally {
      downloadingAll = false;
      _notify();
    }
  }

  /// 匯出歌單（format: 'm3u8' | 'csv' | 'jspf'）；回傳要顯示的訊息（含檔案位置）。
  /// 手機回傳給 Screen 走分享面板，桌面直接寫進匯出資料夾。
  Future<(String path, String kind)> exportPlaylist(String format) async {
    final path = format == 'csv'
        ? await PlaylistShare.exportCsv(_title)
        : format == 'jspf'
            ? await PlaylistShare.exportJspf(_title)
            : await PlaylistShare.exportM3u8(_title);
    return (path, format);
  }
}
