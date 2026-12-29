import 'dart:io';
import '../models/playlist.dart';

class AppConfig {
  static const String defaultDiscordAppId = '1537277062098980944';
  String basePath;
  String language;
  String audioFormat;
  int maxThreads;
  bool debugMode;
  bool enableMetadataEnrichment;
  bool enablePipelineLyricsDownload;
  String ffmpegPath;
  String lyricsFolderName;
  bool autoUpdateCheck;
  bool autoDownloadUpdate;
  String githubToken;
  bool enableRetroactiveLyrics;
  String theme;
  /// 主燈色（R43 配色調整）：green/cyan/ice/purple/gold，預設 green。
  String themeAccent;
  String skippedVersion;
  bool setupCompleted;
  String groqApiKey;
  /// Groq 端點基底：預設 = 推薦的自建 router（OpenAI 相容 /v1/*，轉錄與
  /// RAG 問答都走它）；手動清空存 '' = 改回官方 api.groq.com。
  static const String defaultGroqBaseUrl = 'https://groq.zixilive.dpdns.org';
  String groqBaseUrl;
  /// 逐字稿（STT）端點。預設走 CF 中轉（Worker 上限 100 MB，
  /// 不像 Vercel 卡在 4.5 MB）。設空字串 = 直連 api.groq.com。
  String sttBaseUrl;
  /// 走中轉時的 STT 認證 token（中轉只吃 ak_/ROUTER_TOKEN，不吃 gsk_）。
  String sttToken;
  int groqConcurrency;
  bool discordPresenceEnabled;
  String discordApplicationId;
  double volume;
  /// 統一響度模式（Spotube 式播放增益）：off / quiet(-23) / normal(-14) / loud(-11)
  String loudnessNormalization;
  bool streamCacheEnabled;
  int streamCacheMaxMb;
  String streamQuality; // low / standard / high 對應 yt-dlp format selector
  String downloadQuality; // low / standard / high：下載音質上限（Spotube 同款）
  int crossfadeSec; // 曲末交叉淡入淡出秒數（0=關；Spotube #3291 同款）
  bool eqEnabled; // 十段等化器（Spotube #3289 同款）
  double eqPreamp; // 前級 dB
  String eqPreset; // low / standard / high — yt-dlp format selector
  bool receiveBetaUpdates;
  /// R11 Scrobble（聽歌統計上報）：總開關（預設關）。填了哪個服務的
  /// 憑證就報哪個（兩個都填就都報）；不填任何 token＝零上報。
  bool scrobbleEnabled;
  String scrobbleLbToken; // ListenBrainz 使用者 token（listenbrainz.org/settings）
  String scrobbleLfmApiKey; // Last.fm API key（last.fm/api 申請）
  String scrobbleLfmSecret; // Last.fm shared secret（API 帳號頁）
  String scrobbleLfmSk; // Last.fm auth session key（使用者手動貼）
  /// R18：♥ 最愛同步 Last.fm（track.love／track.unlove）的獨立開關
  /// （預設關）。只在 scrobbleEnabled 開＋LFM 三欄齊時有作用；
  /// 是旗標非憑證，不進 DPAPI 敏感清單。
  bool scrobbleLove;
  bool syncServerEnabled; // 手機區網同步伺服器（電腦端開關，預設關）
  bool trayEnabled; // Windows 系統托盤圖示（預設開；其他平台自動 no-op）
  bool globalHotkeysEnabled; // 全域快捷鍵：Ctrl+Alt+P 播放/暫停、Ctrl+Alt+←/→ 切歌（預設開）
  String lastSyncHost; // 上次同步成功的電腦基址（完整 URL，手機經電腦轉播用；空=沒連過）
  String syncServerToken; // 遠端同步 token：電腦端驗證 + 手機連線時帶（空=不驗證，僅區網）
  String audioDeviceName; // mpv 音訊輸出裝置 id（空=auto 系統預設；Spotube #3295）
  List<String> syncLanHosts; // 配對時電腦回的區網基址清單（手機自動區網優先直連用）
  String syncRemoteUrl; // 遠端隧道網址：電腦端隧道服務寫入、手機配對兌換存入（區網不通時備援）
  /// Jam Relay WebSocket URL（可在設定頁修改；空=用內建預設）
  String jamRelayUrl;
  Map<String, String> podcastSubscriptions;
  Map<String, String> podcastHistory;
  Map<String, String> urlNames;
  Map<String, String> searchNames;
  Map<String, String> lastUpdated;
  Map<String, double> lyricsOffsets;
  /// 被停用的來源 provider id（歌詞等）。空 = 全部啟用。
  List<String> disabledSources;

  AppConfig({
    this.basePath = '',
    this.language = 'zh-TW',
    this.audioFormat = 'mp3',
    this.maxThreads = 4,
    this.debugMode = false,
    this.enableMetadataEnrichment = false,
    this.enablePipelineLyricsDownload = false,
    this.ffmpegPath = 'bin/ffmpeg.exe',
    this.lyricsFolderName = 'Lyrics',
    this.autoUpdateCheck = true,
    this.autoDownloadUpdate = false,
    this.githubToken = '',
    this.enableRetroactiveLyrics = false,
    this.theme = 'dark',
    this.themeAccent = 'green',
    this.skippedVersion = '',
    this.setupCompleted = false,
    this.groqApiKey = '',
    this.groqBaseUrl = defaultGroqBaseUrl,
    this.sttBaseUrl = defaultGroqBaseUrl,
    this.sttToken = '',
    this.groqConcurrency = 3,
    this.discordPresenceEnabled = true,
    this.discordApplicationId = defaultDiscordAppId,
    this.volume = 0.7,
    this.loudnessNormalization = 'normal',
    this.streamCacheEnabled = true,
    this.streamCacheMaxMb = 2048,
    this.streamQuality = 'standard',
    this.downloadQuality = 'high',
    this.crossfadeSec = 0,
    this.eqEnabled = false,
    this.eqPreamp = 0.0,
    List<double>? eqBands,
    this.eqPreset = 'Flat',
    this.receiveBetaUpdates = false,
    this.scrobbleEnabled = false,
    this.scrobbleLbToken = '',
    this.scrobbleLfmApiKey = '',
    this.scrobbleLfmSecret = '',
    this.scrobbleLfmSk = '',
    this.scrobbleLove = false,
    this.syncServerEnabled = false,
    this.trayEnabled = true,
    this.globalHotkeysEnabled = true,
    this.audioDeviceName = '',
    this.lastSyncHost = '',
    this.syncServerToken = '',
    List<String>? syncLanHosts,
    this.syncRemoteUrl = '',
    Map<String, String>? podcastSubscriptions,
        this.jamRelayUrl = '',
    Map<String, String>? podcastHistory,
    Map<String, String>? urlNames,
    Map<String, String>? searchNames,
    Map<String, String>? lastUpdated,
    Map<String, double>? lyricsOffsets,
    List<String>? disabledSources,
  })  : syncLanHosts = syncLanHosts ?? [],
        disabledSources = disabledSources ?? [],
        podcastSubscriptions = podcastSubscriptions ?? {},
        podcastHistory = podcastHistory ?? {},
        urlNames = urlNames ?? {},
        searchNames = searchNames ?? {},
        lastUpdated = lastUpdated ?? {},
        lyricsOffsets = lyricsOffsets ?? {},
        eqBands = eqBands ?? List.filled(10, 0.0);

  /// ISO 十段等化器（Spotube 同款：31.25Hz–16kHz），dB -12~+12；全 0＝沒作用。
  final List<double> eqBands;

  List<PlaylistConfig> get playlists =>
      urlNames.entries.map((e) => PlaylistConfig(url: e.key, name: e.value)).toList();

  /// 新結構資料根（快取/日誌/匯出集中放 data/）。
  String get dataPath => '$basePath${Platform.pathSeparator}data';

  /// Music library root — 新結構 library/tracks 優先，舊 music/native 相容。
  String get musicPath {
    final sep = Platform.pathSeparator;
    final nw = '$basePath${sep}library${sep}tracks';
    if (Directory(nw).existsSync()) return nw;
    final p = '$basePath${sep}music';
    if (Directory(p).existsSync()) return p;
    final legacy = '$basePath${sep}native';
    if (Directory(legacy).existsSync()) return legacy;
    return nw;
  }

  /// Legacy alias — same as musicPath.
  String get libraryPath => musicPath;

  String get playlistsPath {
    final sep = Platform.pathSeparator;
    final nw = '$basePath${sep}library${sep}playlists';
    if (Directory(nw).existsSync()) return nw;
    return '$basePath${sep}playlists';
  }

  String get exportPath {
    final sep = Platform.pathSeparator;
    final nw = '$basePath${sep}data${sep}exports';
    if (Directory(nw).existsSync()) return nw;
    return '$basePath${sep}exports';
  }

  String get lyricsPath {
    final sep = Platform.pathSeparator;
    final nw = '$basePath${sep}data${sep}lyrics';
    if (Directory(nw).existsSync()) return nw;
    return '$basePath${sep}$lyricsFolderName';
  }
  String get cachePath => '$basePath${Platform.pathSeparator}cache';
  String get spotifyCachePath => '$cachePath${Platform.pathSeparator}spotify';
  String get lufsCachePath => '$cachePath${Platform.pathSeparator}lufs';
  String get streamCachePath => '$cachePath${Platform.pathSeparator}stream';
  String get podcastsPath => '$basePath${Platform.pathSeparator}podcasts';
  String get toolsPath => '$basePath${Platform.pathSeparator}tools';

  /// Resolve ffmpeg path 的備忘：`where` 子行程與 WinGet 遞迴掃描只跑一次，
  /// 之後同 configPath 直接回快取值（設定頁改路徑會換 key 自動失效）。
  static String? _ffmpegMemoKey;
  static String? _ffmpegMemoValue;

  /// Resolve ffmpeg path — try config first, then PATH, then common locations.
  static String resolveFfmpeg(String configPath) {
    if (_ffmpegMemoKey == configPath && _ffmpegMemoValue != null) {
      return _ffmpegMemoValue!;
    }
    final result = _resolveFfmpegUncached(configPath);
    _ffmpegMemoKey = configPath;
    _ffmpegMemoValue = result;
    return result;
  }

  static String _resolveFfmpegUncached(String configPath) {
    if (configPath.isNotEmpty && File(configPath).existsSync()) return configPath;
    // Try the configured path relative to basePath.
    if (configPath.isNotEmpty) {
      final resolved = File(configPath);
      if (resolved.existsSync()) return resolved.absolute.path;
    }
    // Try PATH.
    try {
      final result = Process.runSync('where', ['ffmpeg']);
      if (result.exitCode == 0) {
        final lines = (result.stdout as String).trim().split('\n');
        if (lines.isNotEmpty && lines.first.trim().isNotEmpty) {
          return lines.first.trim();
        }
      }
    } catch (_) {}
    // Common Windows locations.
    final candidates = [
      r'C:\ffmpeg\bin\ffmpeg.exe',
      r'C:\tools\ffmpeg.exe',
      r'C:\Program Files\ffmpeg\bin\ffmpeg.exe',
      r'C:\Program Files (x86)\ffmpeg\bin\ffmpeg.exe',
    ];
    // WinGet package location.
    final userProfile = Platform.environment['LOCALAPPDATA'] ?? '';
    if (userProfile.isNotEmpty) {
      final wingetDir = Directory('$userProfile\\Microsoft\\WinGet\\Packages');
      if (wingetDir.existsSync()) {
        for (final d in wingetDir.listSync().whereType<Directory>()) {
          if (d.path.toLowerCase().contains('ffmpeg')) {
            for (final f in d.listSync(recursive: true).whereType<File>()) {
              if (f.path.toLowerCase().endsWith('ffmpeg.exe')) return f.path;
            }
          }
        }
      }
    }
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
    return 'ffmpeg'; // fallback to PATH
  }

  /// Getter that auto-resolves ffmpeg path.
  String get resolvedFfmpegPath => resolveFfmpeg(ffmpegPath);

  factory AppConfig.fromJson(Map<String, dynamic> json) => AppConfig(
        basePath: json['base_path'] as String? ?? '',
        language: json['language'] as String? ?? 'zh-TW',
        audioFormat: json['audio_format'] as String? ?? 'mp3',
        maxThreads: json['max_threads'] as int? ?? 4,
        debugMode: json['debug_mode'] as bool? ?? false,
        enableMetadataEnrichment: json['enable_metadata_enrichment'] as bool? ?? false,
        enablePipelineLyricsDownload: json['enable_pipeline_lyrics_download'] as bool? ?? false,
        ffmpegPath: json['ffmpeg_path'] as String? ?? 'bin/ffmpeg.exe',
        lyricsFolderName: json['lyrics_folder_name'] as String? ?? 'Lyrics',
        autoUpdateCheck: json['auto_update_check'] as bool? ?? true,
        autoDownloadUpdate: json['auto_download_update'] as bool? ?? false,
        githubToken: json['github_token'] as String? ?? '',
        enableRetroactiveLyrics: json['enable_retroactive_lyrics'] as bool? ?? false,
        theme: json['theme'] as String? ?? 'dark',
        themeAccent: json['theme_accent'] as String? ?? 'green',
        skippedVersion: json['skipped_version'] as String? ?? '',
        setupCompleted: json['setup_completed'] as bool? ?? false,
        groqApiKey: json['groq_api_key'] as String? ?? '',
        // key 缺席（舊設定檔）→ 吃推薦 router 預設；手動清空存的 '' 會保留。
        groqBaseUrl: json['groq_base_url'] as String? ?? defaultGroqBaseUrl,
        sttBaseUrl: json['stt_base_url'] as String? ?? defaultGroqBaseUrl,
        sttToken: json['stt_token'] as String? ?? '',
        groqConcurrency: json['groq_concurrency'] as int? ?? 3,
        discordPresenceEnabled: json['discord_presence_enabled'] as bool? ?? true,
        discordApplicationId: (json['discord_application_id'] as String?)
                ?.isNotEmpty == true
            ? json['discord_application_id'] as String
            : defaultDiscordAppId,
        volume: (json['volume'] as num?)?.toDouble() ?? 0.7,
        loudnessNormalization: json['loudness_normalization'] as String? ?? 'normal',
        streamCacheEnabled: json['stream_cache_enabled'] as bool? ?? true,
        streamCacheMaxMb: json['stream_cache_max_mb'] as int? ?? 2048,
        streamQuality: json['stream_quality'] as String? ?? 'standard',
        downloadQuality: json['download_quality'] as String? ?? 'high',
        crossfadeSec: json['crossfade_sec'] as int? ?? 0,
        eqEnabled: json['eq_enabled'] as bool? ?? false,
        eqPreamp: (json['eq_preamp'] as num?)?.toDouble() ?? 0.0,
        eqPreset: json['eq_preset'] as String? ?? 'Flat',
        receiveBetaUpdates: json['receive_beta_updates'] as bool? ?? false,
        scrobbleEnabled: json['scrobble_enabled'] as bool? ?? false,
        scrobbleLbToken: json['scrobble_lb_token'] as String? ?? '',
        scrobbleLfmApiKey: json['scrobble_lfm_api_key'] as String? ?? '',
        scrobbleLfmSecret: json['scrobble_lfm_secret'] as String? ?? '',
        scrobbleLfmSk: json['scrobble_lfm_sk'] as String? ?? '',
        scrobbleLove: json['scrobble_love'] as bool? ?? false,
        syncServerEnabled: json['sync_server_enabled'] as bool? ?? false,
        trayEnabled: json['tray_enabled'] as bool? ?? true,
        globalHotkeysEnabled: json['global_hotkeys_enabled'] as bool? ?? true,
        audioDeviceName: json['audio_device_name'] as String? ?? '',
        lastSyncHost: json['last_sync_host'] as String? ?? '',
        syncServerToken: json['sync_server_token'] as String? ?? '',
        syncLanHosts: (json['sync_lan_hosts'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [],
        syncRemoteUrl: json['sync_remote_url'] as String? ?? '',
        jamRelayUrl: json['jam_relay_url'] as String? ?? '',
        podcastSubscriptions: (json['podcast_subscriptions'] as Map<String, dynamic>?)?.map((k, v) => MapEntry(k, v as String)) ?? {},
        podcastHistory: (json['podcast_history'] as Map<String, dynamic>?)?.map((k, v) => MapEntry(k, v as String)) ?? {},
        urlNames: (json['url_names'] as Map<String, dynamic>?)?.map((k, v) => MapEntry(k, v as String)) ?? {},
        searchNames: (json['search_names'] as Map<String, dynamic>?)?.map((k, v) => MapEntry(k, v as String)) ?? {},
        lastUpdated: (json['last_updated'] as Map<String, dynamic>?)?.map((k, v) => MapEntry(k, v as String)) ?? {},
        lyricsOffsets: (json['lyrics_offsets'] as Map<String, dynamic>?)?.map((k, v) => MapEntry(k, (v as num).toDouble())) ?? {},
        disabledSources: (json['disabled_sources'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [],
      );

  Map<String, dynamic> toJson() => {
        'base_path': basePath,
        'language': language,
        'audio_format': audioFormat,
        'max_threads': maxThreads,
        'debug_mode': debugMode,
        'enable_metadata_enrichment': enableMetadataEnrichment,
        'enable_pipeline_lyrics_download': enablePipelineLyricsDownload,
        'ffmpeg_path': ffmpegPath,
        'lyrics_folder_name': lyricsFolderName,
        'auto_update_check': autoUpdateCheck,
        'auto_download_update': autoDownloadUpdate,
        'github_token': githubToken,
        'enable_retroactive_lyrics': enableRetroactiveLyrics,
        'theme': theme,
        'theme_accent': themeAccent,
        'skipped_version': skippedVersion,
        'setup_completed': setupCompleted,
        'groq_api_key': groqApiKey,
        'groq_base_url': groqBaseUrl,
        'stt_base_url': sttBaseUrl,
        'stt_token': sttToken,
        'groq_concurrency': groqConcurrency,
        'discord_presence_enabled': discordPresenceEnabled,
        'discord_application_id': discordApplicationId,
        'volume': volume,
        'loudness_normalization': loudnessNormalization,
        'stream_cache_enabled': streamCacheEnabled,
        'stream_cache_max_mb': streamCacheMaxMb,
        'stream_quality': streamQuality,
      'download_quality': downloadQuality,
      'crossfade_sec': crossfadeSec,
      'eq_enabled': eqEnabled,
      'eq_preamp': eqPreamp,
      'eq_bands': eqBands,
      'eq_preset': eqPreset,
        'receive_beta_updates': receiveBetaUpdates,
        'scrobble_enabled': scrobbleEnabled,
        'scrobble_lb_token': scrobbleLbToken,
        'scrobble_lfm_api_key': scrobbleLfmApiKey,
        'scrobble_lfm_secret': scrobbleLfmSecret,
        'scrobble_lfm_sk': scrobbleLfmSk,
        'scrobble_love': scrobbleLove,
        'sync_server_enabled': syncServerEnabled,
        'tray_enabled': trayEnabled,
        'global_hotkeys_enabled': globalHotkeysEnabled,
        'audio_device_name': audioDeviceName,
        'last_sync_host': lastSyncHost,
        'sync_server_token': syncServerToken,
        'sync_lan_hosts': syncLanHosts,
        'sync_remote_url': syncRemoteUrl,
        'jam_relay_url': jamRelayUrl,
        'podcast_subscriptions': podcastSubscriptions,
        'podcast_history': podcastHistory,
        'url_names': urlNames,
        'search_names': searchNames,
        'last_updated': lastUpdated,
        'lyrics_offsets': lyricsOffsets,
        'disabled_sources': disabledSources,
      };
}
