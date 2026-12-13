import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import '../../services/config_service.dart';
import '../../services/lyrics_service.dart';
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
    } catch (_) {
      // 失敗/逾時不可永遠轉圈。
      loading = false;
      notifyListeners();
    }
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
