import 'dart:async';
import 'discord_rpc_service.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:media_kit/media_kit.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding;
import '../models/playlist_item.dart';
import '../services/config_service.dart';
import '../services/connectivity_service.dart';
import '../services/cover_cache.dart';
import '../services/silence_tail_service.dart';
import '../services/stream_server.dart';
import '../services/smtc_service.dart';
import '../services/playback_history.dart';
import '../services/metadata_reader.dart';
import '../services/lyrics_service.dart';
import '../services/lufs_service.dart';
import '../services/player_core.dart';
import '../services/queue_state.dart';
import '../services/jam_service.dart';
import '../services/jam_playback_port.dart';
import '../services/playback_sources.dart';
import '../services/log_manager.dart';
import '../services/snapshot_manager.dart';
import '../services/app_data_dir.dart';
import '../services/audio_device_restore.dart';
import '../services/json_cache_store.dart';
import '../services/queue_persistence.dart';
import '../services/sleep_timer.dart';
import '../services/startup_timing.dart';

/// Central playback controller: owns the MediaKit Player, queue, and all state.
/// Used by both PlayerBar (bottom bar) and the queue drawer / PlayerPage.
class PlayerController implements JamPlaybackPort {
  static PlayerController? _instance;
  static PlayerController get instance => _instance ??= PlayerController._();
  PlayerController._();

  final PlayerCore _core = PlayerCore();
  Player get _player => _core.player;
  final QueueStateData _q = QueueStateData();
  bool _isPlaying = false;
  /// R15 睡眠定時種類（取代純 _sleepEndsAt 判斷；分鐘制行為零改動）。
  SleepTimerKind _sleepKind = SleepTimerKind.off;

  /// 自動接歌（Spotube 式電台）：播到隊尾/單曲播完時，自動排相似歌曲繼續。
  /// 預設開（關掉 = 回到播完即停）。Podcast 單集播完不接歌。
  bool _autoplay = true;

  /// 目前播的是 Podcast 單集（playItem 單集分支設 true，音樂分支設 false）。
  bool _currentIsPodcast = false;
  bool _radioBusy = false;
  double _volume = 0.7;
  double _trackGainLinear = 1.0; // 目前曲目的響度增益（線性，1=不變）
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  String _title = '';
  String _artist = '';
  String? _coverPath;
  String _statusText = '';
  Timer? _smtcTimer;
  Timer? _sleepTimer;
  Timer? _volumeSaveTimer;
  DateTime? _sleepEndsAt;
  bool _prefetching = false;
  // ── 詳細面板（點縮圖彈出）的資料：來源 + 即時音訊參數 + 專輯 ──
  String _sourceKind = '';
  String _sourceDetail = '';
  double? _bitrateRaw; // mpv audio-bitrate：可能 bps 或 kbps，顯示端自適應
  int? _sampleRate;
  int? _channelCount;
  String? _audioFormat;
  String _album = '';

  /// 每次換歌重置音訊參數（舊值屬上一首）。
  void _resetAudioInfo() {
    _bitrateRaw = null;
    _sampleRate = null;
    _channelCount = null;
    _audioFormat = null;
    _album = '';
  }

  String get sourceKind => _sourceKind;
  String get sourceDetail => _sourceDetail;
  String get album => _album;
  int? get sampleRate => _sampleRate;
  int? get channelCount => _channelCount;
  String? get audioFormat => _audioFormat;

  /// 位元率 kbps：mpv 有時回 bps(>10000) 有時 kbps，自適應。
  double? get bitrateKbps {
    final b = _bitrateRaw;
    if (b == null || b <= 0) return null;
    return b > 10000 ? b / 1000.0 : b;
  }

  // Jam 命令閘門（Phase 3-J2）：狀態快照由 JamService 經埠推送（取代舊版
  // 直接欄位 + 直接 poll 模式判斷）；命令處理由 Jam 注入回呼，
  // 本類別不再直接呼叫 JamService 的 next/previous/togglePlay/seek。
  JamGateMode _jamGate = JamGateMode.none;
  ({void Function() next, void Function() previous, void Function() toggle,
    void Function(Duration pos) seek})? _jamHandlers;

  // PlaylistItem data for prefetch (query + isrc per queue slot).
  // Playback history scrobble state.
  String _recordedSongKey = '';
  // Cover art memory cache (path → bytes). LRU capped: unbounded growth
  // eats RAM the longer the app plays.
  final Map<String, Uint8List?> _artworkCache = {};
  static const int _artworkCacheMax = 50;
  void _artworkPut(String path, Uint8List? bytes) {
    _artworkCache.remove(path);
    _artworkCache[path] = bytes;
    while (_artworkCache.length > _artworkCacheMax) {
      _artworkCache.remove(_artworkCache.keys.first);
    }
  }

  // media_kit stream subscriptions: must cancel in dispose.
  final List<StreamSubscription> _playerSubs = [];
  DateTime _lastPositionNotify = DateTime.fromMillisecondsSinceEpoch(0);
  // mpv 開檔失敗旗標：誤導 completed → 自動跳歌的防護（見 completed listener）。
  bool _loadFailed = false;

  // ── R1 佇列持久化＋續播（PLAN P2-4）──
  // 調度器：形狀變化 debounce 寫、播放中位置 5 秒節流寫（見 queue_persistence.dart）。
  QueuePersistence? _queuePersist;
  /// 還原斷點（毫秒）：還原時記下，使用者按播放→開目前曲後 seek 一次即清零
  /// （只有該次生效；曲目播完自然接 next，任何其他開播路徑都會先清掉它）。
  int _restoredSeekMs = 0;

  // Getters
  Player get player => _player;
  bool get isPlaying => _isPlaying;
  bool get shuffle => _q.shuffle;
  /// R15 重複播放模式（取代舊 loop 旗標；all＝舊行為）。
  RepeatMode get repeatMode => _q.repeatMode;
  /// R15 睡眠定時種類（UI 圖示/提示用）。
  SleepTimerKind get sleepKind => _sleepKind;
  double get volume => _volume;
  Duration get position => _position;
  Duration get duration => _duration;
  String get title => _title;
  String get artist => _artist;
  String? get coverPath => _coverPath;
  int get index => _q.index;
  List<String> get queue => List.unmodifiable(_q.paths);
  List<String> get queueTitles => List.unmodifiable(_q.titles);

  /// 佇列第 i 首的封面；_q.items 只在有 item 時加入、可能與
  /// _q.titles 長度不一致，不一致時回 null（不要錯位貼圖）。
  String? queueCoverAt(int i) {
    if (i < 0 || i >= _q.titles.length) return null;
    if (_q.items.length != _q.titles.length) return null;
    return _q.items[i].coverUrl;
  }
  bool get hasTrack => _q.index >= 0 && _q.index < _q.paths.length;
  String get statusText => _statusText;
  DateTime? get sleepEndsAt => _sleepEndsAt;

  /// Get the currently playing file path, or null if none.
  String? get currentPlayingPath {
    if (!hasTrack || _q.index < 0 || _q.index >= _q.paths.length) return null;
    return _q.paths[_q.index];
  }
  String get sleepRemainingText {
    // R15：曲末／本輪播完＝固定文字（純函式 sleepKindLabel，可單測）。
    final label = sleepKindLabel(_sleepKind);
    if (label.isNotEmpty) return label;
    final end = _sleepEndsAt;
    if (end == null) return '';
    final left = end.difference(DateTime.now());
    if (left.isNegative) return '';
    final m = left.inMinutes.remainder(60);
    final h = left.inHours;
    return h > 0 ? '$h時$m分' : '$m分';
  }

  void setSleepTimer(Duration? duration) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepEndsAt = null;
    // R15：null＝取消（含取消曲末/本輪播完）；帶值＝固定分鐘制。
    _sleepKind = duration == null ? SleepTimerKind.off : SleepTimerKind.minutes;
    if (duration == null) { _notify(); return; }
    _sleepTimer = Timer(duration, () {
      if (_isPlaying) { _player.pause(); _isPlaying = false; _pushSmtc(); }
      _sleepEndsAt = null;
      _sleepKind = SleepTimerKind.off;
      _notify();
    });
    _sleepEndsAt = DateTime.now().add(duration);
    _notify();
  }

  /// R15「曲末停止」：這首自然播完就停（completed 與重複推進共用同一
  /// 權威點觸發；載入失敗不算播完、不消耗）。一次性：觸發後自動回 off。
  void setSleepTimerEndOfTrack() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepEndsAt = null;
    _sleepKind = SleepTimerKind.endOfTrack;
    _notify();
  }

  /// R15「本輪播完停止」：佇列播到盡頭（repeat=off 的尾曲/序尾停止點）就停。
  /// 從嚴 v1：只在 repeat=off 有意義——設定時若重複模式非 off，自動切 off
  /// （UI 端會提示「自動切為關」）。
  void setSleepTimerEndOfQueue() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepEndsAt = null;
    _sleepKind = SleepTimerKind.endOfQueue;
    if (_q.repeatMode != RepeatMode.off) {
      _q.repeatMode = RepeatMode.off; // 本輪播完只在重複關閉下有意義
    }
    _notify();
  }

  // ── 播放速度（Spotube 同款）：0.5~3.0x，跨曲持續（Podcast 連續聽不用重調）──
  double _rate = 1.0;
  double get playbackRate => _rate;

  Future<void> setPlaybackRate(double rate) async {
    _rate = rate;
    _notify();
    try { await _player.setRate(rate); } catch (_) {}
  }

  // ── 十段等化器（Spotube #3289 同款）：mpv volume 前級＋10 個峰值濾波器 ──
  static const List<double> eqFrequencies = [
    31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000,
  ];

  String _eqAfString() {
    final c = ConfigService.instance.config;
    if (!c.eqEnabled) return '';
    final parts = <String>[];
    if (c.eqPreamp != 0) parts.add('volume=${c.eqPreamp.toStringAsFixed(1)}dB');
    for (var i = 0; i < 10; i++) {
      final g = c.eqBands[i];
      if (g == 0) continue;
      parts.add(
          'equalizer=f=${eqFrequencies[i]}:t=o:w=1.0:g=${g.toStringAsFixed(1)}');
    }
    return parts.join(',');
  }

  /// 套用等化器到 mpv（af 屬性）；全 0 或關閉＝清除。
  Future<void> applyEqualizer() async {
    final af = _eqAfString();
    final p = _player.platform;
    if (p is NativePlayer) {
      try {
        await p.setProperty('af', af);
      } catch (_) {}
    }
  }

  /// 更新等化器設定（設定頁／播放器等化器面板呼叫），立即生效。
  Future<void> updateEqualizer(
      {bool? enabled, double? preamp, List<double>? bands, String? preset}) async {
    final c = ConfigService.instance.config;
    if (enabled != null) c.eqEnabled = enabled;
    if (preamp != null) c.eqPreamp = preamp.clamp(-12.0, 12.0);
    if (bands != null) {
      for (var i = 0; i < 10 && i < bands.length; i++) {
        c.eqBands[i] = bands[i].clamp(-12.0, 12.0);
      }
    }
    if (preset != null) c.eqPreset = preset;
    ConfigService.instance.save().ignore();
    await applyEqualizer();
  }

  bool get isEqualizerActive {
    try {
      final c = ConfigService.instance.config;
      return c.eqEnabled && c.eqBands.any((g) => g != 0);
    } catch (_) {
      return false;
    }
  }

  /// 「播放下一首」：插到目前曲目之後。隨機模式插隊會打亂順序，改附加到佇列尾。
  void playNext(String path, {String? title, PlaylistItem? item}) {
    if (_q.shuffle) {
      addToQueue(path, title: title, item: item);
      _statusText = '隨機播放中：已加到佇列尾';
      _notify();
      return;
    }
    final at = (_q.index + 1).clamp(0, _q.paths.length);
    _q.paths.insert(at, path);
    _q.titles.insert(at, title ?? _titleFromPath(path));
    if (item != null && at <= _q.items.length) _q.items.insert(at, item);
    _notify();
  }

  // ── 音訊輸出裝置（Spotube 同款：設定可選輸出裝置，桌面）──
  List<AudioDevice> audioDevices = const [];
  AudioDevice? audioDevice;
  /// 「裝置不存在」的日誌只記一次（裝置插回還原成功後重置）。
  bool _audioMissingLogged = false;

  /// mpv 初始化後才有 audio-device-list：設定頁開啟時呼叫。
  Future<void> refreshAudioDevices() async {
    try {
      final devs = _player.state.audioDevices;
      if (devs.isNotEmpty) {
        audioDevices = devs;
        audioDevice = _player.state.audioDevice;
        _notify();
      }
    } catch (_) {}
    // 設定頁開啟也是還原點：上次選的裝置還沒套上（例如啟動時清單太晚
    // 就緒）就在這裡補套。
    await _restoreAudioDevice();
  }

  Future<void> setAudioDevice(AudioDevice d) async {
    audioDevice = d;
    _notify();
    // 雙播放器都要設：crossfade 換機後輸出裝置才不會跳回系統預設
    // （原本只設 _player＝活動那顆，淡入交接後另一顆還在舊裝置）。
    for (final p in [_core.player, _core.other]) {
      try {
        await p.setAudioDevice(d);
      } catch (_) {}
    }
    // 持久化：下次啟動還原（Spotube #3295 audio output switching 補全）。
    ConfigService.instance.config.audioDeviceName = d.name;
    unawaited(ConfigService.instance.save());
  }

  /// 還原持久化的音訊輸出裝置；mpv 裝置清單非同步就緒，就緒前重試。
  Future<void> _restoreAudioDevice({int retries = 0}) async {
    final want = ConfigService.instance.config.audioDeviceName;
    if (want.isEmpty || audioDevice?.name == want) return;
    List<AudioDevice> devs;
    try {
      devs = _player.state.audioDevices;
    } catch (_) {
      return;
    }
    switch (audioDeviceRestoreStatus(want, devs)) {
      case AudioDeviceRestoreStatus.waiting:
        if (retries <= 0) return;
        await Future<void>.delayed(const Duration(milliseconds: 500));
        return _restoreAudioDevice(retries: retries - 1);
      case AudioDeviceRestoreStatus.found:
        _audioMissingLogged = false;
        await setAudioDevice(devs.firstWhere((e) => e.name == want));
      case AudioDeviceRestoreStatus.missing:
        // 上次選的裝置已被拔除（R3）：不覆寫 config 的選擇（使用者可能
        // 稍後插回），兩顆播放器先退回系統預設（mpv auto），並留下跡證。
        await _core.setAudioDeviceRaw('auto');
        if (!_audioMissingLogged) {
          _audioMissingLogged = true;
          LogManager.instance.info('上次選擇的音訊裝置不存在，本輪先以系統預設播放');
        }
    }
  }

  final _listeners = <VoidCallback>[];
  void addListener(VoidCallback fn) => _listeners.add(fn);
  void removeListener(VoidCallback fn) => _listeners.remove(fn);

  // Phase 3-J3 事件流（通知面）：trackChanged 以 _pushSmtc 為漏斗去重發送，
  // playingChanged 在 _notify 邊緣觸發，completed 在播完 listener 首行。
  // 命令面（next/prev/toggle/seek）走同步閘門，訂閱者不得以事件取代閘門。
  final StreamController<PlaybackEvent> _eventCtrl =
      StreamController<PlaybackEvent>.broadcast();
  @override
  Stream<PlaybackEvent> get events => _eventCtrl.stream;
  bool _lastEmitPlaying = false;
  String _lastEmitTrackKey = '\x00';

  void _emitTrackChanged() {
    final key = '$currentPlayingPath\x00$_title';
    if (key == _lastEmitTrackKey) return;
    _lastEmitTrackKey = key;
    if (!_eventCtrl.isClosed) {
      _eventCtrl.add(PlaybackEvent(PlaybackEventType.trackChanged,
          title: _title, isPlaying: _isPlaying));
    }
  }

  void _notify() {
    if (_isPlaying != _lastEmitPlaying) {
      _lastEmitPlaying = _isPlaying;
      if (!_eventCtrl.isClosed) {
        _eventCtrl.add(PlaybackEvent(PlaybackEventType.playingChanged,
            title: _title, isPlaying: _isPlaying));
      }
    }
    for (final fn in _listeners) {
      try { fn(); } catch (_) {}
    }
  }

  void init() {
    _volume = ConfigService.instance.config.volume.clamp(0.0, 1.0);
    // media_kit 音量刻度是 0~100（mpv），app 內部是 0~1（audioplayers 遷移遺跡）。
    // 不 ×100 的話 UI 顯示100%實際只有1%，再乘系統主音量 = 人耳聽不見的無聲播放。
    _player.setVolume(_volume * 100);
    unawaited(_core.raiseVolumeMax());
    // R17 啟動效能：LUFS 預載的 JSON 解析在 UI isolate 跑，實測 ~136ms，
    // 會與第一幀搶時間。GUI 挪到第一幀後再載；CLI／引擎沒有 Flutter
    // 綁定（WidgetsBinding.instance 會丟例外）→ catch 走舊路立即載。
    // 行為不變：預載仍在任何播放開始前完成（第一首歌遠晚於第一幀）。
    void scheduleLufsPreload() => unawaited(StartupTiming.track(
        'LUFS 預載', LufsService.instance.preloadAnalysis()));
    try {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => scheduleLufsPreload());
    } catch (_) {
      scheduleLufsPreload();
    }
    // 無縫換曲（Spotube Rust 引擎波次的使用者可感知收益）：mpv gapless-audio=weak
    // 讓連續播放不吃掉結尾、曲目之間無縫隙。
    final p = _player.platform;
    if (p is NativePlayer) {
      p.setProperty('gapless-audio', 'weak').catchError((_) {});
    }
    // 音訊輸出裝置：還原使用者上次的選擇（mpv 裝置清單非同步就緒，重試套用）。
    // R17 啟動計時：含 500ms×8 重試的完整還原鏈。
    unawaited(StartupTiming.track(
        '音訊裝置還原', _restoreAudioDevice(retries: 8)));
    _subscribePlayerEvents();
  // Attach SMTC: media buttons → PlayerController.
    // 無 Flutter 綁定（CLI/引擎無視窗模式）時 SMTC 的 method channel 不可用：
    // 跳過即可，播放本身不依賴它（實測引擎 init 曾因此 Null check 崩潰）。
    try {
      SmtcService.instance.attach(
        onPlayPause: togglePlay,
        onNext: next,
        onPrevious: previous,
        onStop: () { if (_isPlaying) { _player.pause(); _isPlaying = false; _notify(); } },
        onSeek: (pos) { seek(pos); },
      );
      // Periodic SMTC push.
      _smtcTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!_isPlaying) return;
        _pushSmtc();
      });
      // 啟動即推一次：沒播過歌時也要讓 flyout 顯示 app 名而非系統預設值。
      _pushSmtc();
    } catch (_) {
      _smtcTimer = null;
    }
    // Jam 埠注入（Phase 3-J1）：JamService 之後只經 JamPlaybackPort 驅動本類別。
    JamService.instance.attachPort(this);
    // ── R1 佇列持久化（PLAN P2-4）：還原上次佇列與斷點（不自動播放）──
    _initQueuePersistence();
  }

  // ── R1 佇列持久化＋續播 ──────────────────────────────────────────

  /// 建立持久化調度器、掛 _notify 監聽、背景還原上次佇列。
  /// basePath 空（還沒選資料夾的新機）→ 檔案落 AppDataDir，行為照常。
  void _initQueuePersistence() {
    final base = ConfigService.instance.config.basePath;
    final dir = base.isEmpty
        ? AppDataDir.dir
        : '$base${Platform.pathSeparator}data';
    _queuePersist = QueuePersistence(
      store: JsonCacheStore(
          file: File('$dir${Platform.pathSeparator}queue_state.json')),
      shapeSignature: _queueShapeSignature,
      buildState: _buildQueueStateMap,
    );
    addListener(_onPersistNotify);
    // R17 啟動計時：佇列還原（讀 queue_state.json＋setAll，不自動播放）。
    unawaited(StartupTiming.track('佇列還原', _restoreQueueFromDisk()));
  }

  /// 形狀簽章（R1 規格＋R12 排序版號＋R15 重複模式）：
  /// `paths.length|index|shuffle|title0|rev|repeat`。
  /// position tick 不會改變簽章 → 不觸發寫檔；此函式每個 notify 都會跑，
  /// 只做字串組裝，不做重活。R12：rev＝[QueueStateData.revision]——
  /// 互換「非目前曲」兩列時 length/index/shuffle/title0 都不變，
  /// 靠版號才觸發 debounce 存檔。R15：repeat＝repeatMode——切換重複
  /// 模式不改佇列形狀，靠它才觸發存檔（重開才記得住）。
  String _queueShapeSignature() {
    final t = _q.titles.isNotEmpty
        ? _q.titles.first
        : (_q.paths.isNotEmpty ? _q.paths.first : '');
    return '${_q.paths.length}|${_q.index}|${_q.shuffle}|$t|${_q.revision}|${_q.repeatMode.name}';
  }

  /// 組完整存檔內容：佇列（paths/titles/items/index/shuffle/shuffleOrder）
  /// ＋當下位置（savedAt/positionMs/durationMs），佇列寫檔時也帶當下位置。
  Map<String, dynamic> _buildQueueStateMap() {
    final m = _q.toJson();
    m['savedAt'] = DateTime.now().millisecondsSinceEpoch;
    m['positionMs'] = _position.inMilliseconds;
    m['durationMs'] = _duration.inMilliseconds;
    return m;
  }

  /// _notify 掛點：轉交調度器。空佇列不回報播放中
  /// （單曲直播無佇列可還原，位置寫檔只是白寫空檔）。
  void _onPersistNotify() {
    _queuePersist?.notify(playing: _isPlaying && _q.paths.isNotEmpty);
  }

  /// R9 關閉收尾：佇列＋斷點立即落檔（視窗 X／托盤離開的收尾路徑用）。
  /// 持久化未建立（引擎模式、建構初期）→ no-op；空佇列 no-op 由
  /// QueuePersistence.flushNow 內部處理。
  Future<void> flushQueueState() async {
    await _queuePersist?.flushNow();
  }

  /// 還原：讀 <basePath>/data/queue_state.json；壞檔／空佇列靜默跳過
  /// （新使用者行為不變）。還原佇列＋目前曲資訊，位置僅顯示；
  /// 斷點記進 [_restoredSeekMs]，使用者按播放時才開檔＋seek 一次。
  Future<void> _restoreQueueFromDisk() async {
    final persist = _queuePersist;
    if (persist == null) return;
    final Map<String, dynamic> m;
    try {
      m = await persist.loadFromDisk();
    } catch (_) {
      return;
    }
    final restored = QueueStateData.fromJson(m);
    if (restored.isEmpty) return;
    // 極罕見競態：讀檔期間使用者已自行開播 → 不覆蓋現況。
    if (_q.paths.isNotEmpty || _isPlaying) return;
    _q.shuffle = restored.shuffle; // 先設旗標：setAll 內部會重洗 shuffleOrder
    _q.repeatMode = restored.repeatMode; // R15：重複播放模式跟著還原
    // R13：純路徑佇列的 titles 由 titleFromPath 生成——舊版存檔是
    // 「歌手 - 曲名」舊段序的產物，會經 play()/交接流進播放歷史；
    // items 段的名稱是語意資料照舊，純路徑段一律用修正後慣例重導。
    final correctedTitles = List<String>.generate(
        restored.paths.length,
        (i) => i < restored.items.length
            ? restored.titles[i]
            : PlaybackSources.titleFromPath(restored.paths[i]));
    _q.setAll(restored.paths,
        newTitles: correctedTitles,
        newItems: restored.items,
        startIndex: restored.index < 0 ? 0 : restored.index);
    final idx = _q.index;
    if (idx >= 0 && idx < _q.paths.length) {
      _title = _q.titles[idx];
      _artist = PlaybackSources.artistFromPath(_q.paths[idx]);
      _album = '';
      _coverPath = null;
      if (idx < _q.items.length) {
        _coverPath = _q.items[idx].coverUrl;
        _album = _q.items[idx].album ?? '';
      }
      final posMs =
          m['positionMs'] is num ? (m['positionMs'] as num).toInt() : 0;
      final durMs =
          m['durationMs'] is num ? (m['durationMs'] as num).toInt() : 0;
      if (posMs > 0) {
        _position = Duration(milliseconds: posMs); // 僅顯示用
        _restoredSeekMs = posMs;
      }
      if (durMs > 0) _duration = Duration(milliseconds: durMs);
    }
    _isPlaying = false; // 不自動播放
    _notify(); // 佇列面板／player bar 經現有監聽自然顯示，不動 UI 檔
    _pushSmtc();
  }

  /// R1 續播：以既有播放路徑開目前曲（本機→曲庫→串流 fallback 照舊），
  /// open 完成後 seek 到斷點一次。seek 失敗＝從頭播，不視為錯誤。
  Future<void> _playRestoredCurrent(int seekMs) async {
    _restoredSeekMs = 0; // 只生效一次：先清，後面 open 路徑都會再清一次
    final idx = _q.index;
    if (idx < 0 || idx >= _q.paths.length) return;
    if (idx < _q.items.length) {
      await playItem(_q.items[idx]);
    } else {
      await play(_q.paths[idx], title: _q.titles[idx]);
    }
    if (seekMs <= 0) return;
    try {
      await _player.seek(Duration(milliseconds: seekMs));
      _position = Duration(milliseconds: seekMs);
      _notify();
    } catch (_) {} // 還原曲 seek 不可 seek（串流未緩衝等）：從頭播
  }

  /// 綁定活動播放器的事件流（init 與 crossfade 換機後都要重跑）。
  void _subscribePlayerEvents() {
    _playerSubs.add(_player.stream.completed.listen((_) async {
      // crossfade 進行中：自然結尾＝交接時刻（淡入中的播放器已是下一首）。
      if (_xfading) {
        _finishCrossfade();
        return;
      }
      if (!_eventCtrl.isClosed) {
        _eventCtrl.add(PlaybackEvent(PlaybackEventType.completed,
            title: _title, isPlaying: _isPlaying));
      }
      if (_jamGate == JamGateMode.follower) return;
      if (_jamGate == JamGateMode.host) {
        _jamHandlers?.next();
        return;
      }
      if (_loadFailed) {
        _loadFailed = false;
        _isPlaying = false;
        _notify();
        _pushSmtc();
        return;
      }
      // R15 睡眠「曲末停止」：這首自然播完（載入失敗不算播完、不消耗）
      // 就停——與重複模式的推進共用這個播放端權威點。
      if (_sleepKind == SleepTimerKind.endOfTrack) {
        _sleepKind = SleepTimerKind.off;
        _stopAtQueueEnd();
        return;
      }
      if (_q.paths.isNotEmpty) {
        // R15：推進判斷全走實例版 nextIndex（吃 repeatMode）——
        // all 繞圈、one 重播同曲、off 在序中/中曲前進；
        // off 播到盡頭（-1）→「本輪播完」睡眠壓制自動接歌後停，
        // 否則沿用自動接歌優先序（off 對映舊「關循環」行為）。
        final n = _q.nextIndex();
        if (n >= 0) {
          next(auto: true);
          return;
        }
        if (_sleepKind != SleepTimerKind.endOfQueue &&
            _autoplay &&
            _title.isNotEmpty &&
            !_currentIsPodcast &&
            _jamGate == JamGateMode.none) {
          await _playRadio();
          return;
        }
        _stopAtQueueEnd();
        return;
      }
      // 空佇列（單曲直撥）：repeat=all/one 重播同曲（＝舊 _loop=true 行為）。
      if (_q.repeatMode != RepeatMode.off) {
        _replayCurrent();
        return;
      }
      if (_autoplay &&
          _title.isNotEmpty &&
          !_currentIsPodcast &&
          _jamGate == JamGateMode.none) {
        await _playRadio();
        return;
      }
      _isPlaying = false;
      _notify();
      _pushSmtc();
    }));
    _playerSubs.add(_player.stream.position.listen((p) {
      _position = p;
      if (p > Duration.zero && _statusText.startsWith('播放錯誤')) {
        _statusText = '';
      }
      _maybeStartCrossfade(p);
      _checkPlaybackRecord(p);
      final now = DateTime.now();
      if (now.difference(_lastPositionNotify).inMilliseconds < 500) return;
      _lastPositionNotify = now;
      _notify();
    }));
    _playerSubs.add(_player.stream.duration.listen((d) {
      _duration = d;
      _notify();
    }));
    _playerSubs.add(_player.stream.audioParams.listen((p) {
      _sampleRate = p.sampleRate;
      _channelCount = p.channelCount;
      _audioFormat = p.format;
    }));
    _playerSubs.add(_player.stream.audioBitrate.listen((b) {
      _bitrateRaw = b;
    }));
    _playerSubs.add(_player.stream.error.listen((msg) {
      if (msg.isEmpty) return;
      LogManager.instance.info('[player] mpv error: $msg');
      final low = msg.toLowerCase();
      if (low.contains('.srt') || low.contains('external file') ||
          low.contains('sub') || low.contains('subtitle')) {
        return;
      }
      if (_position > Duration.zero) return;
      _loadFailed = true;
      _statusText = '播放錯誤: $msg';
      _isPlaying = false;
      _notify();
      _pushSmtc();
    }));
  }

  // ── Crossfade（Spotube #3291 同款）：曲末 N 秒雙播放器交叉淡入淡出 ──
  // 桌面限定 v1：淡入來源＝預取後的串流快取檔（yt-dlp 轉好的 mp3）或本機檔；
  // 手機（無 yt-dlp 預取）與 Podcast/Jam 自動跳過，走原本 next()。
  bool _xfading = false;
  Timer? _xfadeTimer;

  /// 智慧過渡：目前曲目的實際音樂結束點（結尾靜音起點，秒）。
  /// null＝未量到（串流、量測失敗、crossfade 關閉）→ 用全長（舊行為）。
  double? _musicEndSec;

  void _maybeStartCrossfade(Duration p) {
    final fadeSec = ConfigService.instance.config.crossfadeSec;
    // 智慧過渡：量到結尾靜音（音樂其實更早就結束）→ 以實際結束點為基準。
    // 防呆：只信「靜音長度 0.5～20 秒」的結果，異常值退回全長（舊行為）。
    var trackEnd = _duration;
    final me = _musicEndSec;
    if (_duration > Duration.zero && me != null) {
      final silenceTail = _duration.inMilliseconds / 1000 - me;
      if (silenceTail > 0.5 && silenceTail <= 20) {
        trackEnd = Duration(milliseconds: (me * 1000).round());
      }
    }
    if (_xfading) {
      // 使用者把進度拉回交叉區之外 → 取消淡入，無縫回到主播放器。
      if (fadeSec > 0 &&
          _duration > Duration.zero &&
          p < trackEnd - Duration(seconds: fadeSec) - const Duration(seconds: 1)) {
        _cancelCrossfade();
      }
      return;
    }
    if (kIsWeb || Platform.isAndroid || Platform.isIOS) return;
    if (fadeSec <= 0) return;
    if (_currentIsPodcast || _loadFailed || _jamGate != JamGateMode.none) {
      return;
    }
    if (_duration <= Duration.zero ||
        p.inMilliseconds * 2 <= _duration.inMilliseconds) {
      return;
    }
    if (p < trackEnd - Duration(seconds: fadeSec)) return;
    if (_q.paths.isEmpty) return;
    // R15：曲末／本輪播完睡眠生效中不淡入——淡入會在 completed 前搶播
    // 下一首，曲末停止就攔不住了（分鐘制照舊淡入：定時到的 pause 自然停）。
    if (_sleepKind == SleepTimerKind.endOfTrack ||
        _sleepKind == SleepTimerKind.endOfQueue) {
      return;
    }
    // R15：off 播到盡頭不淡入（沿用 _hasMore 語意）；one 恆可淡入（同曲）。
    if (_q.repeatMode != RepeatMode.one && !_hasMore()) return;

    final nextIdx = _q.nextIndex();
    if (nextIdx < 0 || nextIdx >= _q.paths.length) return;
    final target = _q.paths[nextIdx];
    // 可即播來源：本機檔案 或 預取好的串流快取（resolveToFile 產物）。
    var playable = '';
    if (File(target).existsSync()) {
      playable = target;
    } else {
      final cached = StreamServer.instance.findCached(target);
      if (cached != null) playable = cached;
    }
    if (playable.isEmpty) return;

    final fp = _core.other;
    _xfading = true;
    fp.setVolume(0);
    fp.open(Media(playable)).then((_) {
      if (!_xfading) {
        try { fp.stop(); } catch (_) {}
        return;
      }
      fp.play();
      var elapsed = 0;
      const stepMs = 100;
      _xfadeTimer?.cancel();
      _xfadeTimer = Timer.periodic(const Duration(milliseconds: stepMs), (t) {
        elapsed += stepMs;
        final f = (elapsed / (fadeSec * 1000)).clamp(0.0, 1.0);
        try {
          fp.setVolume(_volume * 100 * f);
          _player.setVolume(_volume * 100 * (1 - f));
        } catch (_) {}
        if (f >= 1.0) {
          t.cancel();
          // 淡入完成但主播放器還沒到結尾（少量誤差）→ 等 completed 交接。
          try { _player.setVolume(0); } catch (_) {}
        }
      });
    }).catchError((_) {
      _xfading = false;
    });
  }

  /// 交接：活動播放器換成淡入中的那顆，推進佇列狀態（不重複開檔）。
  void _finishCrossfade() {
    _xfadeTimer?.cancel();
    _xfadeTimer = null;
    final wasFading = _xfading;
    _xfading = false;
    if (!wasFading) return;
    final old = _player;
    try { old.stop(); } catch (_) {}
    try { old.setVolume(_volume * 100); } catch (_) {}
    _core.swapPlayer();
    // 重綁事件流到新活動播放器。
    for (final s in _playerSubs) {
      try { s.cancel(); } catch (_) {}
    }
    _playerSubs.clear();
    _subscribePlayerEvents();
    // 推進佇列（與 next() 同邏輯，但已由淡入播放器開好檔，不重複 resolve）。
    // R15：實例版 nextIndex 吃 repeatMode——one 交接同曲（n==from）、
    // all 照舊繞圈（shuffle 序尾重洗）、off 播到盡頭 -1 → 停（理論上
    // 淡入前已 gate，這是防護）。
    if (_q.paths.isEmpty) return;
    if (_q.shuffle && _q.shuffleOrder.isEmpty) _buildShuffleOrder();
    final from = _q.index;
    final pos = _q.shuffle ? _q.shuffleOrder.indexOf(_q.index) : -1;
    final n = _q.nextIndex();
    if (n < 0) {
      _stopAtQueueEnd();
      return;
    }
    _q.index = n;
    if (_q.shuffle &&
        n != from &&
        (pos < 0 || pos == _q.shuffleOrder.length - 1) &&
        _q.repeatMode == RepeatMode.all) {
      _buildShuffleOrder(); // 繞回開頭 → 重新洗牌（舊行為）
    }
    _title = _q.titles[_q.index];
    _artist = PlaybackSources.artistFromPath(_q.paths[_q.index]);
    if (_q.index < _q.items.length) {
      final item = _q.items[_q.index];
      _coverPath = item.coverUrl;
      _album = item.album ?? '';
    }
    _position = Duration.zero;
    _duration = Duration.zero;
    _sourceKind = '本機檔案';
    _sourceDetail = '';
    _statusText = '';
    _recordedSongKey = '';
    _isPlaying = true;
    _notify();
    _pushSmtc();
    _applyLoudnessFor(currentPlayingPath);
    _warmLyrics();
    _prefetchNext();
  }

  /// 取消淡入（手動切歌/暫停/拉回進度）：停掉淡入播放器、主播放器音量還原。
  void _cancelCrossfade() {
    _xfadeTimer?.cancel();
    _xfadeTimer = null;
    if (!_xfading) return;
    _xfading = false;
    try {
      _core.other.stop();
    } catch (_) {}
    try {
      _player.setVolume(_volume * 100);
    } catch (_) {}
  }



  /// Play a local file.
  Future<void> playFile(String path,
      {String? title, String? artist, String? coverUrl, String? album}) async {
    _restoredSeekMs = 0; // R1：另開任何曲＝斷點作廢（續播 seek 只吃一次）
    StreamServer.instance.stopActive();
    await _player.stop();
    _currentIsPodcast = false; // 本機檔一定是音樂（防 Podcast 後殘留旗標）
    _position = Duration.zero; // 開新檔歸零：error 判斷(見 listener)依賴它
    _statusText = ''; // 入口清殘留錯誤（playFile 不設 statusText，不清會帶到下一首）
    _resetAudioInfo();
    _sourceKind = '本機檔案';
    _sourceDetail = path.split(Platform.pathSeparator).last;
    _album = album ?? ''; // Spotify album 先佔位，ID3 讀到再覆蓋
    _title = title ?? _titleFromPath(path);
    _artist = artist ?? _artistFromPath(path);
    _coverPath = coverUrl;
    _recordedSongKey = '';
    _isPlaying = true;
    _notify();
    // Load embedded artwork if no cover URL provided.
    if (_coverPath == null) {
      _loadEmbeddedArtwork(path);
    }
    await _applyLoudnessFor(path);
    final uri = Uri.file(path).toString();
    await _player.open(Media(uri));
    _loadMusicEndFor(path);
    _pushSmtc();
    _warmLyrics();
  }

  /// 智慧過渡（Spotube #3295 smart transition）：本機檔載入後背景量
  /// 「實際音樂結束點」（結尾靜音起點）；crossfade 依它觸發，靜音段不再白等。
  /// 串流來源不量（臨時檔還在下載，量了不準）→ 維持全長行為。
  void _loadMusicEndFor(String path) {
    _musicEndSec = null;
    if (ConfigService.instance.config.crossfadeSec <= 0) return;
    final f = File(path);
    if (!f.existsSync()) return;
    SilenceTailService.instance.musicEndSec(path).then((v) {
      if (v != null && v.isFinite && v > 0) _musicEndSec = v;
    }).catchError((_) {});
  }

  /// True streaming: 開 local HTTP 端點讓 mpv 邊下邊播，不再等整首下載完
  /// （舊 resolveToFile = download-then-play，一首歌要卡 10~30 秒才出聲）。
  /// 下一首仍由 _prefetchNext 後台完整下載入快取，換歌不卡。
  /// 手機版改走 _playStreamDirect（無 yt-dlp，直連 youtube_explode 直鏈）。
  Future<void> playStream(String query,
      {String? title, String? artist, String? isrc, String? coverUrl, String? album}) async {
    _restoredSeekMs = 0; // R1：另開任何曲＝斷點作廢（續播 seek 只吃一次）
    _currentIsPodcast = false;
    // 離線防護：斷網時直接給明確訊息並停手，不讓 yt-dlp／串流管線白跑
    // 10–30 秒的連線錯誤（本機沒這首＝離線播不了）。探測有 30 秒快取，
    // 連續切歌不重複量。
    if (!await ConnectivityService.instance.probe()) {
      _title = title ?? PlaybackSources.titleFromPath(query);
      _artist = artist ?? '';
      _statusText = PlaybackSources.offlineStreamStatus(_title);
      _isPlaying = false;
      _notify();
      return;
    }
    await _player.stop();
    _position = Duration.zero; // 開新檔歸零（見 error listener）
    _resetAudioInfo();
    _album = album ?? '';
    _sourceKind = '線上串流（YouTube → 即時轉檔）';
    _title = title ?? query;
    _artist = artist ?? '';
    _coverPath = coverUrl;
    _recordedSongKey = '';
    _statusText = '';
    _isPlaying = true;
    _notify();
    await _applyLoudnessFor(null);
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      // 手機沒有 yt-dlp 執行檔，StreamServer 管線播不了：
      // 改走 youtube_explode 直鏈（Spotube 同款，純 Dart）。
      await _playStreamDirect(query);
      return;
    }
    try {
      await StreamServer.instance.start();
      // 來源細節要在 start() 之後記：之前取會拿到 port 0（server 未 bind）。
      _sourceDetail =
          StreamServer.instance.baseUrl.replaceFirst('http://', '');
      // 防御：清掉尾巴懸空分隔符（artsits 空時曾產生「title - 」→ 404）。
      final cleanQuery = PlaybackSources.cleanStreamQuery(query);
      final url =
          '${StreamServer.instance.baseUrl}/stream/${Uri.encodeComponent(cleanQuery.isEmpty ? query : cleanQuery)}';
      await _player.open(Media(url));
      _pushSmtc();
      _prefetchNext();
      _warmLyrics();
    } catch (e) {
      // 桌面管線（yt-dlp + cookies）掛了 → 改試直連（手機同款路徑）。
      // 宿舍網這類直鏈 403 的環境兩邊都會失敗，才報錯。
      final ok = await _playStreamDirect(query, fromDesktopFallback: true);
      if (!ok && _statusText.isEmpty) {
        // _playStreamDirect 失敗時自己會設具體指引：有就不蓋掉。
        _statusText = '串流錯誤: $e';
        _isPlaying = false;
        _notify();
        _pushSmtc();
      }
    }
  }

  /// 手機直連播放：youtube_explode 拿直鏈 → mpv 直接播，不經本地轉碼管線。
  /// 回傳是否成功（桌面管線失敗時拿它當 fallback）。
  ///
  /// 二段式：① 直連（免電腦，同 Spotube）；② 直連被擋（宿舍網這類 403）
  /// → 經電腦轉播（電腦有 cookies，區網 pipe 保證能播；需曾連線同步過）。
  /// [fromDesktopFallback] 為 true 時錯誤文案不提轉播（桌面用戶用不上）。
  Future<bool> _playStreamDirect(String query,
      {bool fromDesktopFallback = false}) async {
    final ok = await PlaybackSources.tryDirectOrRelay(
      query,
      isMobile: !kIsWeb && (Platform.isAndroid || Platform.isIOS),
      lastSyncHost: ConfigService.instance.config.lastSyncHost,
      token: ConfigService.instance.config.syncServerToken,
      open: (c) async {
        _sourceKind = c.kindLabel;
        _sourceDetail = c.sourceDetail;
        if (c.thumbnailUrl != null && (_coverPath ?? '').isEmpty) {
          _coverPath = c.thumbnailUrl;
        }
        await _player.open(Media(c.uri));
        _pushSmtc();
        _warmLyrics();
      },
    );
    if (ok) return true;
    _statusText = fromDesktopFallback
        ? '串流錯誤: 管線與直連都失敗（換首歌或檢查網路/cookies）'
        : '串流錯誤: 直連被擋且電腦轉播連不上（電腦開了同步開關？同 Wi-Fi？曾連線同步過？）';
    _isPlaying = false;
    _notify();
    _pushSmtc();
    return false;
  }


  /// 目前本機檔案對應的 .lrc 路徑（歌詞服務先讀它，抓到再回寫）。
  String? _localLyricsPath() {
    final cp = currentPlayingPath;
    if (cp == null) return null;
    final stem = cp
        .split(RegExp(r'[\\/]'))
        .last
        .replaceAll(RegExp(r'\.\w+$'), '');
    if (stem.isEmpty) return null;
    return '${ConfigService.instance.config.lyricsPath}${Platform.pathSeparator}$stem.lrc';
  }

  /// 歌詞預熱（設定「播放時預取歌詞」開才做）：開歌同時背景抓歌詞進快取，
  /// 打開歌詞頁直接顯示，不用等。Podcast 單集不抓（LRCLib 沒有 podcast）。
  /// LRCLib 有內建記憶體快取（200 首 LRU），重複開歌不重打。
  void _warmLyrics() {
    if (_currentIsPodcast) return;
    try {
      if (!ConfigService.instance.config.enableRetroactiveLyrics) return;
    } catch (_) {
      return;
    }
    final artist = _artist.trim();
    final title = _title.trim();
    if (artist.isEmpty || title.isEmpty) return;
    LyricsService.instance
        .fetch(artist, title,
            album: _album.isNotEmpty ? _album : null,
            durationSec: _duration.inSeconds > 0 ? _duration.inSeconds : null,
            interactive: true,
            localLrcPath: _localLyricsPath())
        .catchError((_) => null);
  }

  /// Smart play: local file if path exists, otherwise search music library, then stream.
  Future<void> play(String pathOrQuery,
      {String? title, String? artist, String? isrc, String? coverUrl, String? album}) async {
    _currentIsPodcast = false;
    if (File(pathOrQuery).existsSync()) {
      await playFile(pathOrQuery,
          title: title, artist: artist, coverUrl: coverUrl, album: album);
      return;
    }
    // Check music library for matching file.
    final local = await _findLocalTrack(pathOrQuery);
    if (local != null) {
      await playFile(local,
          title: title, artist: artist, coverUrl: coverUrl, album: album);
      return;
    }
    await playStream(pathOrQuery,
        title: title,
        artist: artist,
        isrc: isrc,
        coverUrl: coverUrl,
        album: album);
  }

  /// Play podcast show: look up RSS feed, get episodes, play latest.
  Future<void> playPodcastShow(String showName, {String? coverUrl}) async {
    _restoredSeekMs = 0; // R1：另開任何曲＝斷點作廢（續播 seek 只吃一次）
    StreamServer.instance.stopActive();
    await _player.stop();
    _currentIsPodcast = true; // 整個節目都是單集：播完不接音樂電台
    _position = Duration.zero; // 開新檔歸零（見 error listener）
    _title = showName;
    _artist = showName; // 舊版從不設 artist → 殘留上一首的歌手名
    _coverPath = coverUrl; // 呼叫端（Spotify 卡片）封面當保底
    _statusText = '載入 Podcast: $showName';
    _isPlaying = false;
    _notify();
    try {
      final r = await PlaybackSources.resolveLatestEpisode(showName, onStatus: (s) {
        _statusText = s;
        _notify();
      });
      if (r.cover != null) _coverPath = r.cover;
      final failure = r.failure;
      if (failure != null) {
        _statusText = failure;
        _notify();
        return;
      }
      final ep = r.ep!;
      _resetAudioInfo();
      _sourceKind = 'RSS 直連（Podcast）';
      _sourceDetail = Uri.tryParse(ep['url'] ?? '')?.host ?? '';
      _title = ep['title'] ?? showName;
      _artist = showName;
      _statusText = ''; // 標題已足夠；舊的「播放: …」會永久佔著狀態列（橘字）
      _notify();
      await _applyLoudnessFor(null);
      await _player.open(Media(ep['url']!));
      _isPlaying = true;
      _pushSmtc();

    } catch (e) {
      _statusText = '錯誤: $e';
    }
    _notify();
  }


  /// Play a PlaylistItem: direct RSS URL if available, else cache-first, else stream.
  Future<void> playItem(PlaylistItem item) async {
    _restoredSeekMs = 0; // R1：另開任何曲＝斷點作廢（續播 seek 只吃一次）
    StreamServer.instance.stopActive();
    await _player.stop();
    _currentIsPodcast = false; // 預設音樂；單集分支後面會改回 true
    _position = Duration.zero; // 開新檔歸零（見 error listener）
    _statusText = ''; // 入口清殘留錯誤（分支需要時會再設）
    _resetAudioInfo();
    _album = item.album ?? '';
    _title = item.name;
    _artist = item.artist;
    _coverPath = item.coverUrl;
    if (_coverPath == null || _coverPath!.isEmpty) {
      // 呼叫端沒帶圖 → 查封面快取（詳情頁 enrichment 寫入的）。
      // 播放列/SMTC 跟著有圖，不用每條播放路徑各自處理。
      try {
        final cache = await CoverCache.load();
        final e = cache[CoverCache.key(item.isrc, item.name, item.artist)];
        if (e is Map) {
          final c = e['c'] as String?;
          if (c != null && c.isNotEmpty) _coverPath = c;
          final a = e['a'] as String?;
          if (_album.isEmpty && a != null && a.isNotEmpty) _album = a;
        }
      } catch (_) {}
    }
    _recordedSongKey = '';
    _notify();

    // 分支查詢已搬入 ItemResolver；下列每分支的狀態操作與舊 playItem 逐字一致。
    final res = await _itemResolver.resolveItem(item);
    switch (res.kind) {
      case ItemResolutionKind.rssLocalEpisode:
        _statusText = ''; // 標題已足夠；舊的「播放: …」會永久蓋掉歌名顯示
        _sourceKind = 'RSS 直連（Podcast）';
        _sourceDetail = Uri.tryParse(item.audioUrl!)?.host ?? '';
        // 本機優先：podcasts\<節目>\ 已下載過 → 播檔案，不燒網路。
        _currentIsPodcast = true; // 單集播完不接音樂電台
        await playFile(res.path!,
            title: item.name, artist: item.artist, coverUrl: item.coverUrl);
        return;
      case ItemResolutionKind.rssDirect:
        _statusText = '';
        _sourceKind = 'RSS 直連（Podcast）';
        _sourceDetail = Uri.tryParse(item.audioUrl!)?.host ?? '';
        _isPlaying = true;
        _notify();
        // Cache RSS audio: play URL, cache in background.
        _itemResolver.cacheRssAudio(item);
        _currentIsPodcast = true;
        await _applyLoudnessFor(null);
        await _player.open(Media(item.audioUrl!));
        _pushSmtc();
        _notify();
        return;
      case ItemResolutionKind.streamCachedFile:
      case ItemResolutionKind.libraryFile:
        _currentIsPodcast = false;
        await playFile(res.path!,
            title: item.name, artist: item.artist, coverUrl: item.coverUrl);
        return;
      case ItemResolutionKind.directLocalEpisode:
        _currentIsPodcast = true;
        await playFile(res.path!,
            title: item.name, artist: item.artist, coverUrl: item.coverUrl);
        return;
      case ItemResolutionKind.resolvedEpisode:
        _statusText = '';
        await playItem(res.episode!);
        return;
      case ItemResolutionKind.streamFallback:
        // R2 離線守衛（與 playStream 同語意）：這首本機沒檔也沒快取，
        // 斷網時直接給明確訊息收手，不讓串流管線白跑 10~30 秒連線錯誤。
        // 探測有 30 秒快取，連續切歌不重複量。
        if (!await ConnectivityService.instance.probe()) {
          _statusText = PlaybackSources.offlineStreamStatus(item.name);
          _isPlaying = false;
          _notify();
          return;
        }
        // 4. Stream via YouTube.
        await playStream(item.audioQuery,
            title: item.name,
            artist: item.artist,
            isrc: item.isrc,
            coverUrl: item.coverUrl);
        return;
    }
  }

  /// 單集標題解析（public：PlaylistDetailPage 下載也走同一套判別）。
  /// 1) 已訂閱節目的 RSS（平行、feed 快取 10 分鐘）
  /// 2) showHint（Spotify episode 的 artist 位常是節目名）→ iTunes 搜節目
  ///    → 取前 3 個 feed 找該集 — 覆蓋「沒訂閱但歌單裡有」的單集。
  final EpisodeResolver _episodes = EpisodeResolver();

  Future<PlaylistItem?> findEpisodeByTitle(String title, {String? showHint}) =>
      _episodes.findEpisodeByTitle(title, showHint: showHint);

  /// show 提示對回訂閱 key（Spotify artist='科技浪' vs 訂閱 key='科技浪 Tech.wav'），
  /// 確保下載落在 pipeline 同一個 podcasts\<節目>\ 資料夾。Public：下載頁共用。
  String matchSubscribedShow(String hint) => PlaybackSources.matchSubscribedShow(
      hint, ConfigService.instance.config.podcastSubscriptions.keys);


  // 播放路徑 stem 索引（LocalTrackIndex 持有，30 秒 TTL）。
  final LocalTrackIndex _localTracks = LocalTrackIndex();
  late final ItemResolver _itemResolver = ItemResolver(_localTracks, _episodes);

  Future<void> _ensureStemIndex() => _localTracks.ensureFresh();

  Future<String?> _findLocalTrack(String query) =>
      _localTracks.findLocalTrack(query);


  /// Prefetch next track in background (download ahead of time).
  void _prefetchNext() {
    if (_prefetching || _q.paths.isEmpty || _q.index < 0) return;
    final nextIdx = _q.index + 1;
    if (nextIdx >= _q.paths.length) return;
    final nextQuery = _q.paths[nextIdx];
    // Only prefetch if not already cached locally.
    if (StreamServer.instance.findCached(nextQuery) != null) return;
    _prefetching = true;
    // timeout + 外層 catch 重置 flag：舊寫法失敗就卡死，預取永久停用。
    StreamServer.instance.start()
        .timeout(const Duration(seconds: 30))
        .then((_) => StreamServer.instance
            .resolveToFile(nextQuery)
            .timeout(const Duration(minutes: 5)))
        .then((_) { _prefetching = false; })
        .catchError((_) { _prefetching = false; });
  }

  void setQueue(List<String> paths, {List<String>? titles, int startIndex = 0, List<PlaylistItem>? items}) {
    _restoredSeekMs = 0; // R1：換新佇列＝舊斷點對不上新索引，作廢
    _q.setAll(paths,
        newTitles: titles ?? paths.map(_titleFromPath).toList(),
        newItems: items,
        startIndex: startIndex);
    _notify();
  }

  void addToQueue(String path, {String? title, PlaylistItem? item}) {
    _q.paths.add(path);
    _q.titles.add(title ?? _titleFromPath(path));
    if (item != null) _q.items.add(item);
    _notify();
  }

  void removeFromQueue(int index) {
    if (index < 0 || index >= _q.paths.length) return;
    _q.paths.removeAt(index);
    _q.titles.removeAt(index);
    if (index < _q.items.length) _q.items.removeAt(index);
    if (_q.index >= _q.paths.length) _q.index = _q.paths.length - 1;
    if (index < _q.index) _q.index--;
    _notify();
  }

  void clearQueue() {
    _q.clear();
    _restoredSeekMs = 0; // R1：佇列清空＝無還原曲可續播，斷點作廢
    if (_isPlaying) { _player.stop(); _isPlaying = false; }
    _title = '';
    _artist = '';
    _position = Duration.zero;
    _duration = Duration.zero;
    _statusText = '';
    _notify();
  }

  /// R12 手動排序：薄包裝 [QueueStateData.move]，直接吃 Flutter
  /// `ReorderableListView.onReorder` 的原始 (oldIndex, newIndex)
  /// （往下拖不必再減一，move 內部處理；也修掉舊版往下拖差一格的問題）。
  /// shuffle 開啟／越界／原地 → move 回 false，不通知（面板在 shuffle
  /// 下已換成不可拖的清單，這裡是保險）。
  void moveInQueue(int oldIndex, int newIndex) {
    if (_q.move(oldIndex, newIndex)) _notify();
  }

  /// R12「播放下一首」：把佇列第 [index] 列搬到正在播放曲的下一格
  /// （播完目前曲就接它）。正在播放那列／shuffle 開啟／越界 →
  /// move 內部 no-op 不通知。
  void playQueueNext(int index) {
    if (_q.move(index, _q.playNextIndex(index))) _notify();
  }

  void jumpTo(int index) {
    if (index < 0 || index >= _q.paths.length) return;
    _q.index = index;
    if (index < _q.items.length) {
      playItem(_q.items[index]);
    } else {
      play(_q.paths[index], title: _q.titles[index]);
    }
  }

  /// 隊列是否還有下一首（shuffle 視為永遠有：播完重洗）。
  bool _hasMore() {
    if (_q.paths.isEmpty) return false;
    if (_q.shuffle) return true;
    return _q.index < _q.paths.length - 1;
  }

  /// 電台：以目前歌曲為種子排相似歌曲（同歌單 → 同歌手 → 隨機），
  /// 接進新隊列繼續播。失敗（無曲庫）→ 保持停止，不洗狀態。
  Future<void> _playRadio() async {
    if (_radioBusy) return;
    _radioBusy = true;
    try {
      final seedTitle = _title;
      final seedArtist = _artist;
      if (seedTitle.isEmpty) {
        _isPlaying = false;
        _notify();
        _pushSmtc();
        return;
      }
      final queries = <String>[];
      final titles = <String>[];
      final seen = <String>{_radioNorm('$_title - $_artist')};
      // 1. 同歌單其他歌（snapshot 快照，順序保留）。
      try {
        final snapFile = File(SnapshotManager.resolvePath(
            ConfigService.instance.config.basePath));
        if (await snapFile.exists()) {
          final snap =
              jsonDecode(await snapFile.readAsString()) as Map<String, dynamic>;
          final pls = (snap['playlists'] as Map?) ?? {};
          String? hitList;
          for (final e in pls.entries) {
            final tracks = ((e.value as Map?)?? {})['tracks'];
            if (tracks is! List) continue;
            var found = false;
            for (final t in tracks) {
              if (t is! String) continue;
              if (_radioSeedIn(t, seedTitle, seedArtist)) {
                found = true;
                break;
              }
            }
            if (found) {
              hitList = e.key as String?;
              for (final t in tracks) {
                if (t is! String) continue;
                final k = _radioNorm(t);
                if (seen.contains(k)) continue;
                if (_radioSeedIn(t, seedTitle, seedArtist)) continue;
                seen.add(k);
                queries.add(t);
                titles.add(t);
                if (queries.length >= 25) break;
              }
              break;
            }
          }
          if (hitList != null) {
            LogManager.instance
                .info('[radio] 同歌單接歌：$hitList（${queries.length} 首）');
          }
        }
      } catch (_) {}
      // 2. 同歌手本機檔案。
      if (queries.length < 25) {
        final artistNorm = _radioNorm(seedArtist);
        if (artistNorm.length >= 2) {
          await _ensureStemIndex();
          final same = <String>[];
          for (final e in _localTracks.stemIndex.entries) {
            if (seen.contains(e.key)) continue;
            if (e.key.contains(artistNorm)) {
              seen.add(e.key);
              same.add(e.value);
            }
          }
          same.shuffle(Random());
          for (final p in same) {
            if (queries.length >= 25) break;
            queries.add(p);
            titles.add(_titleFromPath(p));
          }
        }
      }
      // 3. 隨機本機補滿。
      if (queries.length < 25) {
        await _ensureStemIndex();
        final rest = _localTracks.stemIndex.entries
            .where((e) => !seen.contains(e.key))
            .map((e) => e.value)
            .toList();
        rest.shuffle(Random());
        for (final p in rest) {
          if (queries.length >= 25) break;
          queries.add(p);
          titles.add(_titleFromPath(p));
        }
      }
      if (queries.isEmpty) {
        _isPlaying = false;
        _notify();
        _pushSmtc();
        return;
      }
      if (!_isPlaying) return; // 組裝期間使用者已手動暫停/切歌 → 不劫持
      LogManager.instance.info(
          '[radio] 電台啟動：$seedTitle（${queries.length} 首）');
      setQueue(queries, titles: titles, startIndex: 0);
      jumpTo(0);
    } finally {
      _radioBusy = false;
    }
  }

  /// 電台種子比對：曲名與（有歌手時）首都出現在候選裡，不分順序。
  static bool _radioSeedIn(String candidate, String title, String artist) {
    final c = _radioNorm(candidate);
    final nt = _radioNorm(title);
    if (nt.length < 2 || !c.contains(nt)) return false;
    final na = _radioNorm(artist);
    if (na.isEmpty) return true;
    if (na.length < 2) return true;
    return c.contains(na);
  }

  static String _radioNorm(String s) => s.toLowerCase().replaceAll(
      RegExp(r'[^a-z0-9\u4e00-\u9fff\u3400-\u4dbf\uf900-\ufadf\u3040-\u30ff\u31f0-\u31ff\uac00-\ud7a3\u1100-\u11ff\u0400-\u04ff\u0370-\u03ff\u0600-\u06ff\u0590-\u05ff]'),
      '');

  /// R15 權威停止點：佇列播完（repeat=off 的尾曲/序尾，或手動 next 抵達
  /// 盡頭）與睡眠「曲末/本輪播完」觸發共用——_isPlaying=false、position
  /// 留尾（不 seek）、不 pop 佇列、SMTC 更新；睡眠 endOfQueue 在此清旗標。
  void _stopAtQueueEnd() {
    _cancelCrossfade();
    if (_isPlaying) {
      try { _player.pause(); } catch (_) {}
      _isPlaying = false;
    }
    if (_sleepKind == SleepTimerKind.endOfQueue) {
      _sleepKind = SleepTimerKind.off;
      _sleepEndsAt = null;
    }
    _notify();
    _pushSmtc();
  }

  /// 單曲（無隊列）重播：completed/next/previous 共用，避免各處散落。
  /// ponytail: 未快取 pipe 串流回捲依賴 mpv 緩衝（串流快取預設開、可 seek）。
  void _replayCurrent() {
    _player.seek(Duration.zero);
    _player.play();
    _position = Duration.zero;
    _isPlaying = true;
    _notify();
    _pushSmtc();
  }

  /// R15：[auto]=true 表「自然播完的推進」（completed/crossfade 交接呼叫，
  /// one 模式＝重播同曲）；手動（按鈕／SMTC／熱鍵，auto=false）在 one
  /// 模式視為跳到下一首（Spotify 同款語意）。off 播到盡頭 → 停止。
  void next({bool auto = false}) {
    if (_jamGate != JamGateMode.none) {
      _jamHandlers?.next();
      return;
    }
    _cancelCrossfade(); // 手動切歌＝放棄交叉淡入，主播放器無縫接手
    if (_q.paths.isEmpty) {
      // 空佇列（單曲直撥）→ 重播這首；沒標題才只同步 SMTC。
      if (_title.isNotEmpty) {
        _replayCurrent();
      } else {
        _pushSmtc();
      }
      return;
    }
    if (_q.shuffle && _q.shuffleOrder.isEmpty) _buildShuffleOrder();
    final from = _q.index;
    final pos = _q.shuffle ? _q.shuffleOrder.indexOf(_q.index) : -1;
    // 手動 next 在 one 模式 → 用 all 語意前進（自然播完才重播同曲）。
    final n = _q.nextIndex(
        overrideMode:
            !auto && _q.repeatMode == RepeatMode.one ? RepeatMode.all : null);
    if (n < 0) {
      _stopAtQueueEnd(); // repeat=off 播到盡頭（含手動 next 抵達）
      return;
    }
    _q.index = n;
    // one 自然播完＝同曲重播（同款開播路徑，position 歸零）。
    if (auto && _q.repeatMode == RepeatMode.one && n == from) {
      _playQueueAt(n);
      return;
    }
    if (_q.shuffle &&
        n != from &&
        (pos < 0 || pos == _q.shuffleOrder.length - 1) &&
        _q.repeatMode == RepeatMode.all) {
      _buildShuffleOrder(); // 繞回開頭 → 重新洗牌（舊行為）
    }
    _playQueueAt(n);
  }

  /// 開播佇列第 [idx] 首（next/previous 共用：有 item 走 playItem，
  /// 沒有走 play，行為與舊碼一致）。
  void _playQueueAt(int idx) {
    if (idx < _q.items.length) {
      playItem(_q.items[idx]);
    } else {
      play(_q.paths[idx], title: _q.titles[idx]);
    }
  }

  void previous() {
    if (_jamGate != JamGateMode.none) {
      _jamHandlers?.previous();
      return;
    }
    _cancelCrossfade();
    if (_q.paths.isEmpty) {
      if (_title.isNotEmpty) _replayCurrent(); // 單曲 → 回到開頭
      return;
    }
    if (_q.shuffle && _q.shuffleOrder.isEmpty) _buildShuffleOrder();
    _q.index = QueueState.previousIndex(
        current: _q.index,
        length: _q.paths.length,
        shuffle: _q.shuffle,
        shuffleOrder: _q.shuffleOrder);
    _playQueueAt(_q.index);
  }

  void togglePlay() {
    if (_jamGate != JamGateMode.none) {
      // jam 中的本地 play/pause 都要廣播給房間，不能只動本機。
      _jamHandlers?.toggle();
      return;
    }
    if (_isPlaying) {
      _cancelCrossfade(); // 暫停＝放棄淡入，避免淡入播放器續播不同步
      _player.pause();
      _isPlaying = false;
    } else {
      // R1 續播：還原後首次按播放 → 開目前曲後 seek 到斷點（只此一次）。
      final restoredMs = _restoredSeekMs;
      if (restoredMs > 0) {
        unawaited(_playRestoredCurrent(restoredMs));
        _notify();
        _pushSmtc();
        return;
      }
      _player.play();
      _isPlaying = true;
    }
    _notify();
    _pushSmtc();
  }

  /// 播放（resume）— jam 房間房主/成員共用。
  Future<void> resume() async {
    if (_jamGate == JamGateMode.follower) {
      _jamHandlers?.toggle();
      return;
    }
    final restoredMs = _restoredSeekMs;
    if (restoredMs > 0) {
      await _playRestoredCurrent(restoredMs); // R1 續播：同 togglePlay
      return;
    }
    await _player.play();
    _isPlaying = true;
    _notify();
    _pushSmtc();
  }

  /// 暫停 — jam 房間房主/成員共用。
  Future<void> pause() async {
    if (_jamGate == JamGateMode.follower) {
      _jamHandlers?.toggle();
      return;
    }
    await _player.pause();
    _isPlaying = false;
    _notify();
    _pushSmtc();
  }

  /// 停止並清掉目前播放狀態（不碰佇列）。
  Future<void> stop() async {
    await _player.stop();
    _isPlaying = false;
    _notify();
    _pushSmtc();
  }

  /// 播放一個遠端 URL（jam 成員收到房主提供的串流 URL 時用）。
  /// 房主給的是 PC 解析的 googlevideo 直鏈：手機網路下常 403（宿舍網），
  /// 且失敗原本無聲無息（error listener 在 follower 閘門直接 return）。
  /// 手機改走自己的解析（直連→轉播→房主 URL 兜底），並把失敗寫進狀態列。
  Future<void> playJamUrl(String url,
      {String? title, String? artist, String? coverUrl}) async {
    _restoredSeekMs = 0; // R1：另開任何曲＝斷點作廢（續播 seek 只吃一次）
    StreamServer.instance.stopActive();
    await _player.stop();
    _currentIsPodcast = false;
    _title = title ?? '';
    _artist = artist ?? '';
    _coverPath = coverUrl;
    _recordedSongKey = '';
    _statusText = '';
    _isPlaying = true;
    _notify();
    await _applyLoudnessFor(null);
    // 手機：房主 URL 最後才試（通常已過期/被擋），先用自己的路。
    final jamOk = await PlaybackSources.tryJamCandidates(
      artist: _artist,
      title: _title,
      isMobile: !kIsWeb && (Platform.isAndroid || Platform.isIOS),
      lastSyncHost: ConfigService.instance.config.lastSyncHost,
      token: ConfigService.instance.config.syncServerToken,
      open: (c) async {
        _sourceKind = c.kindLabel;
        _sourceDetail = c.sourceDetail;
        await _player.open(Media(c.uri));
        _pushSmtc();
      },
    );
    if (jamOk) return;

    try {
      _sourceKind = '一起聽（房主串流）';
      _sourceDetail = Uri.tryParse(url)?.host ?? '';
      await _player.open(Media(url));
      _pushSmtc();
    } catch (e) {
      _statusText = '跟播失敗: $e（房主換首歌會重試）';
      _isPlaying = false;
      _notify();
      _pushSmtc();
    }
  }

  /// 本機 seek（jam 成員做 drift 校正用，不會送指令給房主）。
  // --- JamPlaybackPort（JamService 經此介面驅動播放器，不再直接 import 本類別） ---
  @override
  void setGateMode(JamGateMode mode) => _jamGate = mode;

  @override
  void registerJamHandlers({
    required void Function() onNext,
    required void Function() onPrevious,
    required void Function() onTogglePlay,
    required void Function(Duration pos) onSeek,
  }) {
    _jamHandlers = (next: onNext, previous: onPrevious, toggle: onTogglePlay, seek: onSeek);
  }

  @override
  Future<void> seekLocal(Duration pos) => jamSeekLocal(pos);

  Future<void> jamSeekLocal(Duration pos) async {
    if (pos.inMilliseconds < 0) return;
    await _player.seek(pos);
    _position = pos;
    _notify();
  }

  void toggleShuffle() {
    _q.shuffle = !_q.shuffle;
    if (_q.shuffle) _buildShuffleOrder();
    _notify();
  }

  /// Fisher-Yates shuffle: 產生完整的隨機播放順序，確保每首歌只播一次才重洗。
  void _buildShuffleOrder() => _q.rebuildShuffleOrder();

  /// R15 重複播放三態循環：off → all → one → off。
  void toggleRepeat() {
    _q.repeatMode = switch (_q.repeatMode) {
      RepeatMode.off => RepeatMode.all,
      RepeatMode.all => RepeatMode.one,
      RepeatMode.one => RepeatMode.off,
    };
    _notify();
  }

  bool get autoplay => _autoplay;
  void toggleAutoplay() { _autoplay = !_autoplay; _notify(); }

  Future<void> _applyEffectiveVolume() async {
    await _player.setVolume(
        (_volume * _trackGainLinear * 100).clamp(0.0, 1000.0));
  }

  /// Spotube 式響度增益：換歌瞬間取值（有分析用分析、沒量過用中位數 fallback 且不 boost），
  /// 背景量測本首+下一首存快取供下次。串流（無本機檔）只套 fallback。
  Future<void> _applyLoudnessFor(String? localPath) async {
    final target = LufsService.targetLufsForMode(
        ConfigService.instance.config.loudnessNormalization);
    if (target == null) {
      _trackGainLinear = 1.0;
      await _applyEffectiveVolume();
      return;
    }
    final cached = localPath == null
        ? null
        : LufsService.instance.cachedAnalysis(localPath);
    final gainDb = cached != null
        ? LufsService.normalizationGainDb(
            cached.integratedLufs, cached.peakDb, target)
        : LufsService.fallbackGainDb(
            LufsService.instance.recentLufsValues(), target);
    _trackGainLinear = LufsService.dbToGain(gainDb);
    await _applyEffectiveVolume();
    if (localPath != null) {
      unawaited(LufsService.instance.ensureAnalyzed(localPath));
      final next = _nextQueuePath();
      if (next != null) {
        unawaited(LufsService.instance.ensureAnalyzed(next));
      }
    }
  }

  String? _nextQueuePath() {
    if (_q.paths.isEmpty) return null;
    // R15：實例版吃 repeatMode——off 盡頭不預取（省流量）、one 回同曲。
    final n = _q.nextIndex();
    return n >= 0 ? _q.paths[n] : null;
  }

  Future<void> setVolume(double v) async {
    _volume = v.clamp(0.0, 1.0);
    await _applyEffectiveVolume(); // 使用者音量 × 目前曲目響度增益（見 init()）
    ConfigService.instance.config.volume = _volume;
    // 拖拽中每個 tick 都寫 config.json 會把滑桿拖到卡：debounce 500ms。
    _volumeSaveTimer?.cancel();
    _volumeSaveTimer =
        Timer(const Duration(milliseconds: 500), () => ConfigService.instance.save());
    _notify();
  }

  Future<void> seek(Duration pos) async {
    if (_jamGate != JamGateMode.none) {
      _jamHandlers?.seek(pos);
      return;
    }
    await _player.seek(pos);
    _position = pos;
    _notify();
    _pushSmtc();
  }

  void _pushSmtc() {
    _emitTrackChanged();
    if (_title.isEmpty) {
      try {
        SmtcService.instance.update(title: 'playlist-admin', playing: false);
      } catch (_) {} // headless（引擎）沒有 SMTC
      unawaited(DiscordRpcService.instance.update(
        title: 'playlist-admin', artist: '', playing: false));
      return;
    }
    try {
      SmtcService.instance.update(
        title: _title, artist: _artist, artworkUrl: _coverPath,
        playing: _isPlaying, position: _position, duration: _duration,
      );
    } catch (_) {} // headless（引擎）沒有 SMTC
    // Discord Rich Presence 與 SMTC 同步推送（未啟用時 service 內部直接略過）。
    unawaited(DiscordRpcService.instance.update(
      title: _title,
      artist: _artist,
      album: _album.isEmpty ? null : _album,
      playing: _isPlaying,
      position: _position,
      duration: _duration,
    ));
  }

  /// Scrobble: record track when listened to >=50% (capped at 4 min).
  void _checkPlaybackRecord(Duration position) {
    if (_title.isEmpty || _duration.inMilliseconds == 0) return;
    final stem = _title.toLowerCase();
    if (stem == _recordedSongKey) return;
    final thresholdMs = (_duration.inMilliseconds ~/ 2)
        .clamp(0, const Duration(minutes: 4).inMilliseconds);
    if (position.inMilliseconds < thresholdMs) return;
    _recordedSongKey = stem;
    PlaybackHistory.instance.record(_title, _artist, _duration);
  }

  /// Load embedded artwork from a local audio file in background.
  /// 世代 guard：快速切歌時慢查詢回來不可覆蓋新歌封面。
  int _artworkGen = 0;
  void _loadEmbeddedArtwork(String path) async {
    final gen = ++_artworkGen;
    if (_artworkCache.containsKey(path)) {
      final cached = _artworkCache[path];
      if (cached != null && gen == _artworkGen) {
        _coverPath = 'mem:${path.hashCode}';
        _notify();
      }
      return;
    }
    try {
      final meta = await MetadataReader.read(path);
      _artworkPut(path, meta.artwork);
      if (gen != _artworkGen) return; // 已切歌：丟棄過期結果
      if (meta.album != null && meta.album!.isNotEmpty) _album = meta.album!;
      if (meta.artwork != null && meta.artwork!.isNotEmpty) {
        _coverPath = 'mem:${path.hashCode}'; // 內嵌封面（回歸防護：不可漏）
        _pushSmtc();
      }
      _notify(); // 專輯/封面任一有值都讓面板拿得到
    } catch (_) {}
  }

  /// Get cached artwork bytes (for PlayerBar to display).
  Uint8List? getArtworkBytes([String? forPath]) {
    final cp = _coverPath;
    if (cp == null || !cp.startsWith('mem:')) return null;
    // 直查 path（呼叫方傳入當前曲目路徑可完全避開 hash 掃描）；
    // 不傳則 fallback 掃 hash（舊行為，相容）。
    if (forPath != null) return _artworkCache[forPath];
    for (final entry in _artworkCache.entries) {
      if ('mem:${entry.key.hashCode}' == cp) return entry.value;
    }
    return null;
  }

  String _titleFromPath(String path) => PlaybackSources.titleFromPath(path);

  String _artistFromPath(String path) => PlaybackSources.artistFromPath(path);

  void dispose() {
    for (final s in _playerSubs) {
      try { s.cancel(); } catch (_) {}
    }
    _playerSubs.clear();
    _smtcTimer?.cancel();
    _sleepTimer?.cancel();
    _volumeSaveTimer?.cancel();
    _queuePersist?.dispose(); // R1：清掉待觸發的佇列存檔去抖計時器
    removeListener(_onPersistNotify);
    if (_volumeSaveTimer != null) ConfigService.instance.save();
    _player.dispose();
  }
}
