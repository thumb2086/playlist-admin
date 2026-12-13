import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import '../../models/podcast_episode.dart';
import '../../models/podcast_search_result.dart';
import '../../services/config_service.dart';
import '../../services/download_service.dart';
import '../../services/podcast_service.dart';

/// 下載工作項目（Phase 4 自 download_page 搬入，改公開命名）。
class DownloadJob {
  String title;
  double progress = 0;
  bool done = false;
  bool skipped = false;
  bool failed = false;
  bool cancelled = false;
  DownloadJob({required this.title});
}

/// Podcast 下載分頁狀態（Phase 4）：搜尋節目、讀取集數、單集/批次下載與日誌。
/// 搜尋框文字由 Screen 以值傳入；日誌捲動經 onLogsFlushed 回呼交還 Screen。
class PodcastDownloadViewModel extends ChangeNotifier {
  final _logs = <String>[];
  List<PodcastSearchResult> searchResults = [];
  List<PodcastEpisode> episodes = [];
  String podcastTitle = '';
  String currentRssUrl = '';
  bool loading = false;
  bool searching = false;
  bool showUrlInput = false;
  final Set<int> selected = {};
  int maxEpisodes = 100;
  final List<DownloadJob> jobs = [];
  // log 節流：下載進度每 chunk 一次 setState 會卡 UI，300ms 批量 flush。
  final _logPending = <String>[];
  Timer? _logFlushTimer;
  static const int _maxLogLines = 800;
  bool _disposed = false;

  /// 日誌 flush 後通知 Screen 捲動（ScrollController 歸 Screen）。
  void Function()? onLogsFlushed;

  Map<String, String> get history =>
      ConfigService.instance.config.podcastHistory;
  Map<String, String> get subscriptions =>
      ConfigService.instance.config.podcastSubscriptions;

  List<PodcastEpisode> get displayEpisodes =>
      episodes.take(maxEpisodes).toList();

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _logFlushTimer?.cancel();
    super.dispose();
  }

  void _saveHistory(String title, String url) {
    final cfg = ConfigService.instance.config;
    cfg.podcastHistory[title] = url;
    while (cfg.podcastHistory.length > 30) {
      cfg.podcastHistory.remove(cfg.podcastHistory.keys.first);
    }
    ConfigService.instance.save();
  }

  void toggleSubscription(String name, String rssUrl) {
    final cfg = ConfigService.instance.config;
    if (cfg.podcastSubscriptions.containsKey(name)) {
      cfg.podcastSubscriptions.remove(name);
      log('🔔 已取消訂閱: $name');
    } else {
      cfg.podcastSubscriptions[name] = rssUrl;
      log('🔔 已訂閱: $name');
    }
    ConfigService.instance.save();
    _notify();
  }

  bool isSubscribed(String name) => subscriptions.containsKey(name);

  void log(String msg) {
    _logPending.add(msg);
    if (_logFlushTimer?.isActive ?? false) return;
    _logFlushTimer = Timer(const Duration(milliseconds: 300), () {
      if (_disposed) {
        _logPending.clear();
        return;
      }
      _logs.addAll(_logPending);
      _logPending.clear();
      if (_logs.length > _maxLogLines) {
        _logs.removeRange(0, _logs.length - _maxLogLines);
      }
      _notify();
      onLogsFlushed?.call();
    });
  }

  List<String> get logs => _logs;

  void setShowUrlInput(bool v) {
    showUrlInput = v;
    _notify();
  }

  void setMaxEpisodes(int v) {
    maxEpisodes = v;
    _notify();
  }

  Future<void> searchPodcasts(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;
    searching = true;
    searchResults = [];
    episodes = [];
    podcastTitle = '';
    currentRssUrl = '';
    selected.clear();
    _notify();
    try {
      final results = await PodcastService.instance.searchPodcasts(q);
      if (_disposed) return;
      searchResults = results;
      searching = false;
      _notify();
      log('✅ 找到 ${results.length} 個節目');
    } catch (e) {
      log('❌ 搜尋失敗: $e');
      if (!_disposed) {
        searching = false;
        _notify();
      }
    }
  }

  Future<void> selectPodcast(PodcastSearchResult pod,
      {required void Function(String title) setSearchText}) async {
    loading = true;
    episodes = [];
    podcastTitle = '';
    currentRssUrl = pod.feedUrl;
    selected.clear();
    _notify();
    try {
      final result = await PodcastService.instance.fetchEpisodes(pod.feedUrl);
      if (_disposed) return;
      podcastTitle = result.title;
      episodes = result.episodes;
      maxEpisodes = result.episodes.length;
      loading = false;
      setSearchText(pod.title);
      searchResults = [];
      _notify();
      _refreshDiskNames();
      _saveHistory(pod.title, pod.feedUrl);
      log('✅ ${result.title}: ${result.episodes.length} 集');
    } catch (e) {
      log('❌ 讀取節目失敗: $e');
      if (!_disposed) {
        loading = false;
        _notify();
      }
    }
  }

  Future<void> fetchByUrl(String url) async {
    final u = url.trim();
    if (u.isEmpty) return;
    // YouTube 網址（頻道/影片/清單）→ 走 RAG 頻道訂閱，不當 RSS 解析。
    if (PodcastService.isYtChannelUrl(u)) {
      await _subscribeYtChannel(u);
      return;
    }
    loading = true;
    episodes = [];
    podcastTitle = '';
    currentRssUrl = u;
    selected.clear();
    _notify();
    try {
      final result = await PodcastService.instance.fetchEpisodes(u);
      if (_disposed) return;
      podcastTitle = result.title;
      episodes = result.episodes;
      maxEpisodes = result.episodes.length;
      loading = false;
      _notify();
      _refreshDiskNames();
      _saveHistory(result.title, u);
      log('✅ 找到 ${result.episodes.length} 集');
    } catch (e) {
      log('❌ 讀取 RSS 失敗: $e');
      if (!_disposed) {
        loading = false;
        _notify();
      }
    }
  }

  /// 貼 YouTube 頻道網址 → 解析頻道名 → 直接訂閱（冪等；無集數列表，
  /// 逐字稿由 Podcast 流程抓、自動進 RAG）。
  Future<void> _subscribeYtChannel(String url) async {
    loading = true;
    _notify();
    try {
      final title = await PodcastService.instance.resolveChannelTitle(url);
      if (_disposed) return;
      if (title == null || title.isEmpty) {
        log('❌ 無法解析 YouTube 頻道（檢查網址 / yt-dlp 是否安裝）');
        return;
      }
      final cfg = ConfigService.instance.config;
      if (cfg.podcastSubscriptions[title] == url) {
        log('📺 已訂閱過「$title」— 跑 Podcast 流程就會抓逐字稿進 RAG');
      } else {
        cfg.podcastSubscriptions[title] = url;
        ConfigService.instance.save();
        _saveHistory(title, url);
        log('📺 已訂閱 YouTube 頻道「$title」— 到 Pipeline 跑 Podcast 流程，逐字稿會自動進 RAG');
        _notify();
      }
    } finally {
      if (!_disposed) {
        loading = false;
        _notify();
      }
    }
  }

  /// 當前節目錄磁碟檔名快取：每列每 rebuild 都打 disk 太傷，
  /// 載入清單/下載完成時刷一次，列內純記憶體比對 + 慢速 fallback。
  /// EP 號也建成常駐 map（舊寫法 miss 時全目錄 listSync）。
  Set<String> _diskNames = {};
  Map<int, String> _epNumIndex = {};

  Future<void> _refreshDiskNames() async {
    final names = <String>{};
    final epMap = <int, String>{};
    final epRe = RegExp(r'EP(\d+)', caseSensitive: false);
    try {
      final dir = Directory(PodcastService.instance.podcastDir(podcastTitle));
      if (await dir.exists()) {
        await for (final f in dir.list()) {
          if (f is File) {
            final stem = File(f.path).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');
            names.add(stem.toLowerCase());
            final m = epRe.firstMatch(stem);
            if (m != null) {
              final n = int.tryParse(m.group(1)!);
              if (n != null) epMap.putIfAbsent(n, () => f.path);
            }
          }
        }
      }
    } catch (_) {}
    _diskNames = names;
    _epNumIndex = epMap;
    _notify();
  }

  bool isDownloaded(int index) {
    if (index >= episodes.length) return false;
    final ep = episodes[index];
    if (_diskNames.contains(PodcastService.normalizeFileName(ep.title).toLowerCase())) return true;
    // EP 號走常駐 map，不再全目錄掃描。
    final titleEp = RegExp(r'EP(\d+)', caseSensitive: false).firstMatch(ep.title);
    if (titleEp != null) {
      final n = int.tryParse(titleEp.group(1)!);
      if (n != null && _epNumIndex.containsKey(n)) return true;
    }
    return PodcastService.instance.isEpisodeDownloaded(ep.title, ep.audioUrl, podcastName: podcastTitle);
  }

  void cancelAllDownloads() {
    // 真取消：flag 會中斷底層 downloadEpisode 串流（殘檔自動清），
    // 不再只是改 UI 狀態讓底層照跑。
    for (final j in jobs) {
      if (!j.done && !j.failed) {
        j.cancelled = true;
        j.failed = true;
        log('⏹️ 已取消: ${j.title}');
      }
    }
    _notify();
  }

  /// 進度節流：每 chunk 都 setState 會卡 UI，變化夠大或完成才更新。
  void _jobProgress(DownloadJob job, double p) {
    if (_disposed) return;
    if (p < 1.0 && (p - job.progress).abs() < 0.02) return;
    job.progress = p;
    _notify();
  }

  Future<void> downloadEpisode(int index) async {
    if (currentRssUrl.isEmpty) return;
    if (isDownloaded(index)) { log('⏭️ 已有檔案: ${episodes[index].title}'); return; }
    final job = DownloadJob(title: episodes[index].title);
    jobs.add(job);
    _notify();
    try {
      // 回傳 false = 已存在跳過，不可打 ✅ 當新增。
      final fresh = await PodcastService.instance.downloadEpisode(currentRssUrl, index,
          (p) => _jobProgress(job, p),
          podcastName: podcastTitle,
          knownTitle: episodes[index].title,
          knownAudioUrl: episodes[index].audioUrl,
          isCancelled: () => job.cancelled);
      job.done = true;
      _diskNames.add(PodcastService.normalizeFileName(episodes[index].title).toLowerCase());
      log(fresh ? '✅ ${episodes[index].title}' : '⏭️ 已有檔案: ${episodes[index].title}');
    } catch (e) {
      job.failed = true;
      // 取消不算錯誤（cancelAllDownloads 已 log 過）。
      if (e is! DownloadCancelled) log('❌ ${episodes[index].title}: $e');
    }
    _notify();
  }

  Future<void> downloadSelected() async {
    if (selected.isEmpty || currentRssUrl.isEmpty) return;
    final indices = selected.toList()..sort();
    selected.clear();
    for (final idx in indices) {
      if (isDownloaded(idx)) { log('⏭️ 已有檔案: ${episodes[idx].title}'); continue; }
      final job = DownloadJob(title: episodes[idx].title);
      jobs.add(job);
      _notify();
      _downloadSingleInBg(idx, job);
      await Future.delayed(const Duration(milliseconds: 100));
    }
  }

  Future<void> _downloadSingleInBg(int idx, DownloadJob job) async {
    try {
      final fresh = await PodcastService.instance.downloadEpisode(currentRssUrl, idx,
          (p) => _jobProgress(job, p),
          podcastName: podcastTitle,
          knownTitle: episodes[idx].title,
          knownAudioUrl: episodes[idx].audioUrl,
          isCancelled: () => job.cancelled);
      job.done = true;
      _diskNames.add(PodcastService.normalizeFileName(episodes[idx].title).toLowerCase());
      log(fresh ? '✅ ${episodes[idx].title}' : '⏭️ 已有檔案: ${episodes[idx].title}');
    } catch (e) {
      job.failed = true;
      if (e is! DownloadCancelled) log('❌ ${episodes[idx].title}: $e');
    }
    _notify();
  }

  void clearCompletedJobs() {
    jobs.removeWhere((j) => j.done || j.failed);
    _notify();
  }

  void toggleSelect(int index) {
    if (selected.contains(index)) {
      selected.remove(index);
    } else {
      selected.add(index);
    }
    _notify();
  }

  void selectAll() {
    // displayEpisodes 恆為 episodes 的前綴：index 直接 0..n-1，
    // 舊寫法每集 indexOf 全表掃描 O(n²)。
    final count = displayEpisodes.length;
    final displayedIndices = Set<int>.from(List.generate(count, (i) => i));
    if (selected.containsAll(displayedIndices)) {
      selected.removeAll(displayedIndices);
    } else {
      selected.addAll(displayedIndices);
    }
    _notify();
  }
}

/// 歌曲下載分頁狀態（Phase 4）：單曲/YT 連結下載 + MP3 缺漏批次。
/// 輸入框文字由 Screen 以值傳入；日誌捲動經 onLogsFlushed 回呼交還 Screen。
class SongDownloadViewModel extends ChangeNotifier {
  SongDownloadViewModel() {
    WidgetsBinding.instance.addPostFrameCallback((_) { scanMissing('mp3'); });
  }

  final _logs = <String>[];
  bool running = false;
  double progress = 0;

  // MP3 batch state
  List<MissingFlacSong> mp3Missing = [];
  bool mp3Scanning = false;
  bool mp3Downloading = false;
  int mp3Current = 0;
  int mp3Total = 0;
  String mp3CurrentSong = '';
  final _logPending = <String>[];
  Timer? _logFlushTimer;
  static const int _maxLogLines = 800;
  bool _disposed = false;

  /// 日誌 flush 後通知 Screen 捲動（ScrollController 歸 Screen）。
  void Function()? onLogsFlushed;

  List<String> get logs => _logs;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _logFlushTimer?.cancel();
    super.dispose();
  }

  void log(String msg) {
    _logPending.add(msg);
    if (_logFlushTimer?.isActive ?? false) return;
    _logFlushTimer = Timer(const Duration(milliseconds: 300), () {
      if (_disposed) {
        _logPending.clear();
        return;
      }
      _logs.addAll(_logPending);
      _logPending.clear();
      if (_logs.length > _maxLogLines) {
        _logs.removeRange(0, _logs.length - _maxLogLines);
      }
      _notify();
      onLogsFlushed?.call();
    });
  }

  Future<void> startDownload(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;
    running = true;
    progress = 0;
    _logs.clear();
    _notify();
    try {
      await DownloadService.instance.downloadSong(songName: q, format: 'mp3',
        onLog: log, onProgress: (p) { progress = p; _notify(); });
    } catch (e) { log('❌ $e'); }
    if (!_disposed) {
      running = false;
      _notify();
    }
  }

  Future<void> startYtDownload(String url) async {
    final u = url.trim();
    if (u.isEmpty) return;
    running = true;
    progress = 0;
    _logs.clear();
    _notify();
    final cfg = ConfigService.instance.config;
    final outPath = '${cfg.libraryPath}\\${DateTime.now().millisecondsSinceEpoch}.mp3';
    try {
      await DownloadService.instance.downloadYouTube(url: u, outputPath: outPath, format: 'mp3',
        onLog: log, onProgress: (p) { progress = p; _notify(); });
    } catch (e) { log('❌ $e'); }
    if (!_disposed) {
      running = false;
      _notify();
    }
  }

  Future<void> scanMissing(String format) async {
    mp3Scanning = true;
    _notify();
    log('🔍 掃描歌單中，尋找缺漏的 ${format.toUpperCase()}...');
    try {
      final songs = await DownloadService.instance.listMissing(format, onLog: log);
      if (!_disposed) {
        mp3Missing = songs;
        mp3Scanning = false;
        _notify();
      }
      log('📋 找到 ${songs.length} 首缺少 ${format.toUpperCase()}');
    } catch (e) {
      log('❌ 掃描失敗: $e');
      if (!_disposed) {
        mp3Scanning = false;
        _notify();
      }
    }
  }

  Future<void> startBatch(String format) async {
    final songs = mp3Missing;
    if (songs.isEmpty) return;
    mp3Downloading = true;
    mp3Current = 0;
    mp3Total = songs.length;
    mp3CurrentSong = '';
    _notify();
    try {
      await DownloadService.instance.downloadBatch(format,
        songs: songs,
        onLog: log,
        onProgress: (current, total, song) {
          mp3Current = current + 1;
          mp3Total = total;
          mp3CurrentSong = song;
          _notify();
        },
      );
    } catch (e) {
      log('❌ $format 批次下載異常: $e');
    }
    if (!_disposed) {
      mp3Downloading = false;
      _notify();
    }
    scanMissing(format);
  }
}
