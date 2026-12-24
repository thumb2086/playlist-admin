import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import '../../services/config_service.dart';
import '../../services/lyrics_service.dart';
import '../../services/word_lyrics_service.dart';
import '../../services/player_controller.dart';

/// 同步歌詞頁的狀態與邏輯（Spotube LyricsViewModel 對應，Phase 4 試點）。
/// Page 只渲染此狀態並回送事件（切換 synced/plain、點行 seek、偏移調整、重試）。
class LyricsViewModel extends ChangeNotifier {
  LyricsViewModel({
    required String artist,
    required String track,
    String? album,
    int? durationSec,
  })  : _artist = artist,
        _track = track,
        _album = album,
        _durationSec = durationSec {
    _offsetSec =
        ConfigService.instance.config.lyricsOffsets[_offsetKey] ?? 0;
    _player.addListener(_onTrackChanged);
    _lineTimer =
        Timer.periodic(const Duration(milliseconds: 200), (_) => _updateLine());
  }

  final PlayerController _player = PlayerController.instance;

  LyricsResult? result;
  List<LyricLine> syncedLines = [];
  int currentLine = 0;
  bool loading = true;
  bool showSynced = true;
  // 逐字歌詞（Musixmatch richsync，Spotube 新版 word-sync 同款）：有資料時
  // 當前行改逐字卡拉 OK；抓取為背景補充，不影響行級歌詞先出場。
  List<MxLine>? wordLines;
  bool _wordFetched = false;

  String _artist;
  String _track;
  String? _album;
  int? _durationSec;
  double _offsetSec = 0;
  Timer? _lineTimer;

  /// 目前行變更時通知 Page 捲動（Page 持有 ScrollController 與行高 key）。
  void Function(int line)? onLineChanged;

  String get artist => _artist;
  String get track => _track;
  String? get album => _album;
  double get offsetSec => _offsetSec;

  String get _offsetKey => LyricsService.cacheKey(_artist, _track);

  String? _localLyricsPath() {
    final cp = _player.currentPlayingPath;
    if (cp == null) return null;
    final stem = cp
        .split(RegExp(r'[\\/]'))
        .last
        .replaceAll(RegExp(r'\.\w+$'), '');
    if (stem.isEmpty) return null;
    return '${ConfigService.instance.config.lyricsPath}${Platform.pathSeparator}$stem.lrc';
  }

  Future<void> fetch({bool retry = false}) async {
    if (!loading) {
      loading = true;
      notifyListeners();
    }
    try {
      final r = await LyricsService.instance.fetch(
        _artist, _track,
        album: _album,
        durationSec: _durationSec,
        interactive: true,
        localLrcPath: _localLyricsPath(),
        bypassNegativeCache: retry,
      ).timeout(const Duration(seconds: 20));
      result = r;
      loading = false;
      if (r?.hasSynced == true) {
        syncedLines = LyricsService.parseLrc(r!.syncedLyrics!);
        showSynced = true;
      } else {
        syncedLines = [];
      }
      notifyListeners();
      _updateLine();
      unawaited(_fetchWords());
    } catch (_) {
      // 失敗/逾時不可永遠轉圈。
      loading = false;
      notifyListeners();
    }
  }

  /// 背景補抓逐字歌詞（LRCLIB lyricsfile → Better Lyrics → Unison）；
  /// 失敗靜默，行級歌詞不受影響。
  Future<void> _fetchWords() async {
    if (_wordFetched) return;
    _wordFetched = true;
    final dur = _durationSec ?? _player.duration.inSeconds;
    try {
      final lines = await WordLyricsService.instance
          .fetch(
              title: _track,
              artist: _artist,
              album: _album,
              durationSec: dur)
          .timeout(const Duration(seconds: 20));
      if (lines != null && lines.isNotEmpty) {
        wordLines = lines;
        notifyListeners();
      }
    } catch (_) {}
  }

  /// 目前播放位置（含偏移），ms——逐字卡拉 OK 用。
  int get positionMs {
    var pos = _player.position +
        Duration(milliseconds: (_offsetSec * 1000).round());
    if (pos.isNegative) pos = Duration.zero;
    return pos.inMilliseconds;
  }

  /// 目前位置的逐字行（有逐字資料時回傳，UI 做逐字卡拉 OK）。
  MxLine? wordLineAt() {
    if (wordLines == null || syncedLines.isEmpty) return null;
    if (currentLine < 0 || currentLine >= syncedLines.length) return null;
    final posMs = positionMs;
    for (final l in wordLines!) {
      if (posMs >= l.startMs - 300 && posMs < l.endMs + 300) return l;
    }
    // 位置對不上逐字行（LRC 與 richsync 時間軸漂移）→ 取最接近且 ≤2 秒者。
    final lineStart = syncedLines[currentLine].time.inMilliseconds;
    MxLine? best;
    var bestDist = 1 << 30;
    for (final l in wordLines!) {
      final d = (lineStart - l.startMs).abs();
      if (d < bestDist) {
        bestDist = d;
        best = l;
      }
    }
    if (best != null && bestDist <= 2000) return best;
    return null;
  }

  void _onTrackChanged() {
    if (_player.title.isEmpty ||
        (_player.title == _track && _player.artist == _artist)) {
      return;
    }
    _track = _player.title;
    _artist = _player.artist;
    _album = _player.album.isNotEmpty ? _player.album : null;
    _durationSec =
        _player.duration.inSeconds > 0 ? _player.duration.inSeconds : null;
    _offsetSec =
        ConfigService.instance.config.lyricsOffsets[_offsetKey] ?? 0;
    currentLine = 0;
    wordLines = null;
    _wordFetched = false;
    fetch();
  }

  void _updateLine() {
    if (syncedLines.isEmpty || !showSynced) return;
    var pos = _player.position +
        Duration(milliseconds: (_offsetSec * 1000).round());
    if (pos.isNegative) pos = Duration.zero;
    final newLine = LyricsService.currentLine(syncedLines, pos);
    if (newLine != currentLine) {
      currentLine = newLine;
      notifyListeners();
      onLineChanged?.call(newLine);
    }
  }

  void setShowSynced(bool v) {
    if (showSynced == v) return;
    showSynced = v;
    notifyListeners();
    if (v) _updateLine();
  }

  void seekLine(LyricLine line) => _player.seek(line.time);

  Future<void> adjustOffset(double delta) async {
    final v = (_offsetSec + delta).clamp(-10.0, 10.0);
    _offsetSec = v;
    notifyListeners();
    try {
      ConfigService.instance.config.lyricsOffsets[_offsetKey] = v;
      await ConfigService.instance.save();
    } catch (_) {}
    _updateLine();
  }

  @override
  void dispose() {
    _player.removeListener(_onTrackChanged);
    _lineTimer?.cancel();
    super.dispose();
  }
}
