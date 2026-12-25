import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'audio_exts.dart';
import 'config_service.dart';
import 'favorites_service.dart';
import 'fs_paths.dart';
import 'json_cache_store.dart';
import 'playback_history.dart';
import 'spotify_scraper.dart';

/// R7 智慧歌單（規則式動態 m3u8；PLAN P2-3）。
///
/// 一份規則（[SmartPlaylistSpec]）＝「從哪個資料源挑歌＋可選歌手過濾＋上限」，
/// 存在 `<basePath>/data/smart_playlists.json`（JsonCacheStore），建立／更新／
/// 啟動時依規則掃描資料源，把結果寫成 `playlists/智慧-<安全名稱>.m3u8`。
///
/// 資料源：
/// - 常播＝播放歷史（playback_history）次數降序，0 次不入；
/// - 最愛＝_Favorites.m3u8（FavoritesService.load() 回絕對路徑正規化集合）；
/// - 隨機＝音樂庫隨機取樣（rng 可注入，測試可重現）。
///
/// ## 與既有機制的關係（已逐一查證）
/// - pipeline `_stepScrape`／`SpotifyScraper.cleanupStaleRemotePlaylists`：
///   只清「config.urlNames 上次遠端名單」內的殘留檔，智慧歌單永不入列 → 不影響。
/// - `LibraryOrganizer`：keep 集合含所有非 _unsorted m3u8 的 stem，智慧歌單條目
///   會保護對應音檔不被移入「未分類」——這是**特性**（動態歌單成員不散架）。
/// - `PlaylistParser.isInternalPlaylist`：「智慧-」非內部名 → 會出現在圖書館
///   與手機同步，屬預期。
/// - `LibraryViewModel.refresh(cleanOrphans: true)`：孤兒清理只該刪「遠端殘留」，
///   智慧歌單已另行以 `智慧-` 前綴保護（見 library_viewmodel 內說明）。
///
/// ## 檔名 stem 慣例說明（重要）
/// 本庫磁碟檔名實際慣例是「曲名 - 歌手」（下載命名 `'$title - $artist'`，
/// 見 spotify_scraper／file_renamer／metadata_enricher 三處一致）；
/// 舊註解（playback_sources）稱「歌手 - 曲名」的段落切分與此相反，屬歷史共業。
/// 因此：
/// - 條目一律寫**磁碟真實 stem**（不重排段序），任何慣例的檔名都解析得回去；
/// - artistFilter 採**全 stem 不分大小寫包含**——「第一個『 - 』前」的比對
///   是它的子集，且歌手在末段（真實慣例）時也命中；
/// - 播放歷史（title/artist 分欄）重組回 stem 時，正反兩種段序與
///   「title 唯一對應第一段」三種都試（實證見 [smartPlayCounts]）。

/// 智慧歌單 m3u8 檔名前綴（＝本功能寫／刪檔的唯一所有權標記）。
const String kSmartPlaylistPrefix = '智慧-';

/// 來源值（直接作為 UI 與 json 的字面值）。
const String kSmartSourceFrequent = '常播';
const String kSmartSourceFavorites = '最愛';
const String kSmartSourceRandom = '隨機';
const List<String> kSmartSources = [
  kSmartSourceFrequent,
  kSmartSourceFavorites,
  kSmartSourceRandom,
];

const int kSmartDefaultLimit = 50;
const int kSmartMaxLimit = 500;

/// 檔名是否屬於智慧歌單（供孤兒清理等機制放行）。
bool isSmartPlaylistFile(String fileName) =>
    fileName.startsWith(kSmartPlaylistPrefix);

/// 比對用正規化：各種空白（半形／全形／NBSP）壓成一格、去首尾、小寫。
/// 播放歷史的歌手欄實測會混入 NBSP（\u00a0），直接比對會全數 miss。
String _normMatch(String s) => s
    .replaceAll(RegExp(r'[\s\u00a0\u3000]+'), ' ')
    .trim()
    .toLowerCase();

/// 最愛集合（絕對路徑正規化）→ 檔名 stem（小寫）。
String _favStemOf(String entry) {
  var raw = entry.trim();
  try {
    raw = Uri.decodeComponent(raw);
  } catch (_) {}
  final base = raw.split(RegExp(r'[\\/]')).last;
  return base.replaceAll(RegExp(r'\.\w+$'), '').toLowerCase();
}

/// 一份智慧歌單規則。name 唯一（同名／消毒後同名＝覆蓋舊規則）。
class SmartPlaylistSpec {
  final String name;
  final String source; // kSmartSourceFrequent / kSmartSourceFavorites / kSmartSourceRandom
  final String? artistFilter; // 空＝不過濾
  final int limit;

  const SmartPlaylistSpec({
    required this.name,
    required this.source,
    this.artistFilter,
    this.limit = kSmartDefaultLimit,
  });

  /// 建立用工廠：trim、來源夾在合法值、上限夾在 1..kSmartMaxLimit。
  factory SmartPlaylistSpec.create({
    required String name,
    required String source,
    String? artistFilter,
    int? limit,
  }) {
    final f = (artistFilter ?? '').trim();
    return SmartPlaylistSpec(
      name: name.trim(),
      source: kSmartSources.contains(source) ? source : kSmartSourceRandom,
      artistFilter: f.isEmpty ? null : f,
      limit: (limit ?? kSmartDefaultLimit).clamp(1, kSmartMaxLimit),
    );
  }

  factory SmartPlaylistSpec.fromJson(Map<String, dynamic> j) =>
      SmartPlaylistSpec.create(
        name: (j['name'] as String?) ?? '',
        source: (j['source'] as String?) ?? kSmartSourceRandom,
        artistFilter: j['artistFilter'] as String?,
        limit: (j['limit'] as num?)?.toInt(),
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'source': source,
        'artistFilter': artistFilter,
        'limit': limit,
      };

  /// 檔名消毒（與 Spotify 遠端歌單同一套，含 NTFS ADS `:` 防護）。
  String get safeName => SpotifyScraper.safePlaylistName(name);

  /// 對應 m3u8 檔名（含前綴與副檔名）。
  String get fileName => '$kSmartPlaylistPrefix$safeName.m3u8';

  /// UI 列表用規則摘要（「常播・歌手含「周杰倫」・上限 50」）。
  String get summary {
    final parts = <String>[source];
    if (artistFilter != null && artistFilter!.isNotEmpty) {
      parts.add('歌手含「$artistFilter」');
    }
    parts.add('上限 $limit');
    return parts.join('・');
  }
}

/// 依規則選歌（純函式，可直接單測）。
///
/// [musicStems]＝磁碟真實 stem 清單；[playCounts]＝stem → 播放次數
/// （鍵為磁碟真實 stem，亦接受小寫鍵，查表不分大小寫）；[favorites]＝
/// FavoritesService.load() 的絕對路徑正規化集合（吃得到純 stem 也無妨）。
/// 行為：三者皆先套 artistFilter（全 stem 不分大小寫包含，見類註解），
/// 再依來源排序／交集／洗牌，最後截 [SmartPlaylistSpec.limit]。
List<String> evaluateSmartPlaylist(
  SmartPlaylistSpec spec,
  List<String> musicStems,
  Map<String, int> playCounts,
  Set<String> favorites, {
  Random? rng,
}) {
  var stems = List<String>.of(musicStems);
  final filter = spec.artistFilter ?? '';
  if (filter.isNotEmpty) {
    final f = _normMatch(filter);
    stems = stems.where((s) => _normMatch(s).contains(f)).toList();
  }
  final limit = spec.limit <= 0 ? kSmartDefaultLimit : spec.limit;
  List<String> picked;
  switch (spec.source) {
    case kSmartSourceFrequent:
      final scored = <({String stem, int count})>[];
      for (final s in stems) {
        final c = playCounts[s] ?? playCounts[s.toLowerCase()] ?? 0;
        if (c > 0) scored.add((stem: s, count: c));
      }
      // 次數降序；同分以 stem 字母序固定排序（結果可重現）。
      scored.sort((a, b) {
        final byCount = b.count.compareTo(a.count);
        if (byCount != 0) return byCount;
        return a.stem.toLowerCase().compareTo(b.stem.toLowerCase());
      });
      picked = scored.map((e) => e.stem).toList();
      break;
    case kSmartSourceFavorites:
      final favStems =
          favorites.map(_favStemOf).where((s) => s.isNotEmpty).toSet();
      picked =
          stems.where((s) => favStems.contains(_normMatch(s))).toList();
      break;
    default: // 隨機
      picked = List<String>.of(stems)..shuffle(rng ?? Random());
      break;
  }
  if (picked.length > limit) picked = picked.sublist(0, limit);
  return picked;
}

/// 智慧歌單 m3u8 內容（純函式）：`#EXTM3U`＋註解頭＋每筆
/// `#EXTINF:-1,<stem>` 與 `<musicRelDir>/<stem>.mp3`。
///
/// [musicRelDir]＝music 目錄相對 playlists 目錄的路徑（見
/// [smartMusicRelDir]），預設 `../music`（舊結構；新結構為 `../tracks`）。
/// 條目一律用**磁碟真實 stem**，App 內播放走 stem 索引解析（findLocalTrack），
/// 與檔案實際所在子資料夾（如 未分類/）無關；外部播放器跟隨相對路徑時，
/// 條目假設檔案位於 music 根層（未分類子資料夾內的檔案僅 App 內可播）。
String smartM3u8Content(String name, List<String> stems,
    {String musicRelDir = '../music'}) {
  final sb = StringBuffer('#EXTM3U\n');
  sb.writeln('# playlist-admin 智慧歌單自動生成：$name（每次啟動依規則更新）');
  for (final stem in stems) {
    sb.writeln('#EXTINF:-1,$stem');
    sb.writeln('$musicRelDir/$stem.mp3');
  }
  return sb.toString();
}

/// playlists 目錄 → music 目錄的相對路徑（如 `../tracks`、`../music`）。
/// 新結構（library/playlists ↔ library/tracks）與舊結構（playlists ↔ music）
/// 都算得出正確結果；共同前綴算不出時退回 `../<music 末段>`（絕不回空字串，
/// 避免條目黏在 playlists 目錄裡）。純函式，可單測。
String smartMusicRelDir(String playlistsPath, String musicPath) {
  final pl = playlistsPath
      .replaceAll('\\', '/')
      .split('/')
      .where((s) => s.isNotEmpty)
      .toList();
  final mu = musicPath
      .replaceAll('\\', '/')
      .split('/')
      .where((s) => s.isNotEmpty)
      .toList();
  int common = 0;
  while (common < pl.length &&
      common < mu.length &&
      pl[common].toLowerCase() == mu[common].toLowerCase()) {
    common++;
  }
  final ups = pl.length - common;
  if (ups > 0) {
    final down = mu.sublist(common).join('/');
    final rel = '${List.filled(ups, '..').join('/')}/$down';
    return rel;
  }
  // music 在 playlists 裡面（非常態）：直接相對下鑽。
  final down = mu.sublist(common).join('/');
  return down.isEmpty ? '../music' : down;
}

/// 播放歷史 →「stem → 次數」。鍵為磁碟真實 stem。
///
/// 歷史只存拆開的 title/artist 兩欄，且本 codebase 兩條記錄路徑段序相反
/// （詳情見類註解），因此每筆依序嘗試三種對應（實證 102 筆歷史：
/// ①56 筆、②0 筆、③25 筆，其餘為串流播放本庫無檔，正確排除）：
/// ① `'$title - $artist'`（曲名 - 歌手＝下載命名慣例）
/// ② `'$artist - $title'`（歌手 - 曲名＝舊慣例，留作備援）
/// ③ title 唯一對應某 stem 的第一段（artist 欄為空、被 NBSP 污染、
///    或佇列推進時 artist=title=第一段的髒資料都靠這條救回）
Map<String, int> smartPlayCounts(
    Iterable<PlaybackEntry> entries, List<String> musicStems) {
  // 同 stem 不同副檔名（mp3+m4a 過渡檔）先去重，同一首歌只算一次，
  // 也避免第一段唯一性被過渡檔誤判成歧義。
  final uniq = <String>[];
  final seenNorm = <String>{};
  for (final s in musicStems) {
    if (seenNorm.add(_normMatch(s))) uniq.add(s);
  }
  final byNorm = <String, String>{};
  for (final s in uniq) {
    byNorm.putIfAbsent(_normMatch(s), () => s);
  }
  // 第一段（曲名段）→ 唯一 stem；多首不同歌同段（歧義）不對應，避免播錯歌。
  final segCount = <String, int>{};
  for (final s in uniq) {
    final seg = _normMatch(s.split(' - ').first);
    segCount[seg] = (segCount[seg] ?? 0) + 1;
  }
  final byFirstSeg = <String, String>{};
  for (final s in uniq) {
    final seg = _normMatch(s.split(' - ').first);
    if (segCount[seg] == 1) byFirstSeg[seg] = s;
  }
  final counts = <String, int>{};
  for (final e in entries) {
    final t = _normMatch(e.title);
    final a = _normMatch(e.artist);
    if (t.isEmpty) continue;
    String? hit;
    if (a.isNotEmpty) {
      hit = byNorm['$t - $a'] ?? byNorm['$a - $t'];
    } else {
      hit = byNorm[t];
    }
    hit ??= byFirstSeg[t];
    if (hit == null || hit.isEmpty) continue;
    counts[hit] = (counts[hit] ?? 0) + 1;
  }
  return counts;
}

/// 智慧歌單服務：規則持久化（data/smart_playlists.json）＋m3u8 生成。
/// 可直接建構（測試用乾淨實例）；App 全域走 [instance]。
class SmartPlaylists {
  SmartPlaylists();

  static SmartPlaylists? _instance;
  static SmartPlaylists get instance => _instance ??= SmartPlaylists();

  /// JsonCacheStore：FileLock＋tmp 原子改名；file 於 load/save 前更新路徑。
  final JsonCacheStore _store = JsonCacheStore(file: File('smart_playlists.json'));

  List<SmartPlaylistSpec> _specs = [];
  bool _loaded = false;

  String get _specsFile {
    final cfg = ConfigService.instance.config;
    return joinPath(joinPath(cfg.basePath, 'data'), 'smart_playlists.json');
  }

  /// 載入規則（冪等；reload=true 強制重讀）。缺檔／壞檔回空清單。
  Future<List<SmartPlaylistSpec>> load({bool reload = false}) async {
    _store.file = File(_specsFile);
    final map = await _store.load(reload: reload);
    final raw = map['specs'];
    _specs = raw is List
        ? raw
            .whereType<Map<String, dynamic>>()
            .map(SmartPlaylistSpec.fromJson)
            .where((s) => s.name.isNotEmpty)
            .toList()
        : <SmartPlaylistSpec>[];
    _loaded = true;
    return List.unmodifiable(_specs);
  }

  Future<void> _persist() async {
    _store.file = File(_specsFile);
    await _store.save({'specs': _specs.map((s) => s.toJson()).toList()});
  }

  /// 建立／更新規則（同名或消毒後同名＝覆蓋）並立即生成 m3u8。
  /// 回傳生成條目數；生成失敗會拋出（規則已保存，啟動時會再試）。
  Future<int> upsert(SmartPlaylistSpec spec) async {
    if (!_loaded) await load();
    final safeLower = spec.safeName.toLowerCase();
    _specs.removeWhere((s) =>
        s.name == spec.name || s.safeName.toLowerCase() == safeLower);
    _specs.add(spec);
    await _persist();
    return generate(spec);
  }

  /// 刪除規則，並刪掉其生成的 m3u8（只刪 `智慧-` 前綴＝自己生成的檔）。
  Future<void> remove(String name) async {
    if (!_loaded) await load();
    final target = _specs.where((s) => s.name == name).firstOrNull;
    _specs.removeWhere((s) => s.name == name);
    await _persist();
    if (target == null) return;
    try {
      final f = File(joinPath(
          ConfigService.instance.config.playlistsPath, target.fileName));
      if (await f.exists()) await f.delete();
    } catch (_) {} // 刪檔失敗靜默：規則已刪，殘檔不會再被更新
  }

  /// 掃 musicPath（遞迴；audio_exts 判音檔）取磁碟真實 stem，字母序回傳。
  Future<List<String>> scanMusicStems() async {
    final stems = <String>[];
    try {
      final dir = Directory(ConfigService.instance.config.musicPath);
      if (!await dir.exists()) return stems;
      await for (final e in dir.list(recursive: true, followLinks: false)) {
        if (e is! File || !isAudioFile(e.path)) continue;
        final stem = e.uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');
        if (stem.isNotEmpty) stems.add(stem);
      }
    } catch (_) {}
    stems.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return stems;
  }

  /// 生成單一規則的 m3u8；回傳條目數。
  /// 資料源可注入（regenerateAll 掃一次共用；測試直接餵假資料）。
  Future<int> generate(
    SmartPlaylistSpec spec, {
    List<String>? musicStems,
    Map<String, int>? playCounts,
    Set<String>? favorites,
  }) async {
    final stems = musicStems ?? await scanMusicStems();
    final counts =
        playCounts ?? smartPlayCounts(PlaybackHistory.instance.entries, stems);
    final favs = favorites ?? await FavoritesService.load();
    final picked = evaluateSmartPlaylist(spec, stems, counts, favs);
    final cfg = ConfigService.instance.config;
    await Directory(cfg.playlistsPath).create(recursive: true);
    final file = File(joinPath(cfg.playlistsPath, spec.fileName));
    await file.writeAsString(
      smartM3u8Content(spec.name, picked,
          musicRelDir: smartMusicRelDir(cfg.playlistsPath, cfg.musicPath)),
      encoding: utf8,
      flush: true,
    );
    return picked.length;
  }

  /// 啟動背景用：全部規則重生成（資料源只掃一次）。
  /// 任何失敗靜默吞掉（舊 m3u8 留著，下次啟動再試）。
  Future<int> regenerateAll() async {
    try {
      final specs = await load(reload: true);
      if (specs.isEmpty) return 0;
      final stems = await scanMusicStems();
      final counts = smartPlayCounts(PlaybackHistory.instance.entries, stems);
      final favs = await FavoritesService.load();
      var total = 0;
      for (final spec in specs) {
        try {
          total += await generate(
            spec,
            musicStems: stems,
            playCounts: counts,
            favorites: favs,
          );
        } catch (_) {}
      }
      return total;
    } catch (_) {
      return 0;
    }
  }
}
