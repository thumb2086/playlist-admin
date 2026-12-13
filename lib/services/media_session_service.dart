import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';

import 'player_controller.dart';
import 'sync_client.dart';

/// Android 系統媒體控制（通知欄/鎖屏面板）橋接：
/// media_kit 本身不接系統 MediaSession，之前手機完全無法用系統面板控制。
/// 這裡用 audio_service 的 handler 把面板操作轉發給 PlayerController，
/// 曲目/播放狀態/進度透過監聽 PlayerController 即時同步過去。
class _MediaHandler extends BaseAudioHandler {
  final _ctrl = PlayerController.instance;

  _MediaHandler() {
    _ctrl.addListener(_sync);
    _sync();
  }

  Uri? _artUri() {
    final cp = _ctrl.coverPath;
    if (cp != null && cp.startsWith('http')) return Uri.tryParse(cp);
    if (cp != null && File(cp).existsSync()) return Uri.file(cp);
    final playing = _ctrl.currentPlayingPath;
    if (playing != null) {
      final stem = playing
          .split(RegExp(r'[\\/]'))
          .last
          .replaceAll(RegExp(r'\.\w+$'), '');
      final synced = SyncClient.localTrackCoverPath(stem);
      if (synced != null &&
          File(synced).existsSync() &&
          File(synced).lengthSync() > 0) {
        return Uri.file(synced);
      }
    }
    return null;
  }

  void _sync() {
    final c = _ctrl;
    if (c.title.isEmpty) {
      playbackState.add(playbackState.value.copyWith(
        controls: const [],
        playing: false,
        processingState: AudioProcessingState.idle,
      ));
      return;
    }
    mediaItem.add(MediaItem(
      id: c.currentPlayingPath ?? c.title,
      title: c.title,
      artist: c.artist.isEmpty ? null : c.artist,
      album: c.album.isEmpty ? null : c.album,
      duration: c.duration.inMilliseconds > 0 ? c.duration : null,
      artUri: _artUri(),
    ));
    playbackState.add(playbackState.value.copyWith(
      controls: [
        MediaControl.skipToPrevious,
        if (c.isPlaying) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
        MediaControl.stop,
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.skipToNext,
        MediaAction.skipToPrevious,
        MediaAction.seekForward,
        MediaAction.seekBackward,
      },
      playing: c.isPlaying,
      updatePosition: c.position,
      bufferedPosition: c.position,
      speed: 1.0,
      processingState: AudioProcessingState.ready,
    ));
  }

  @override
  Future<void> play() async {
    await MediaSessionService.ensureNotificationPermission();
    if (!_ctrl.isPlaying) await _ctrl.resume();
  }

  @override
  Future<void> pause() => _ctrl.pause();

  @override
  Future<void> skipToNext() async {
    _ctrl.next();
  }

  @override
  Future<void> skipToPrevious() async {
    _ctrl.previous();
  }

  @override
  Future<void> seek(Duration position) => _ctrl.seek(position);

  @override
  Future<void> stop() async {
    await _ctrl.stop();
    await super.stop();
  }

  @override
  Future<void> onTaskRemoved() async {
    // 從最近任務滑掉不停止播放（音樂 App 常規行為，服務繼續在前景）。
  }
}

/// 只在 Android 初始化（桌面走 Windows SMTC，不需要這支）。
class MediaSessionService {
  /// Android 13+ 通知權限：沒授權的話媒體通知在通知欄不會出現。
  /// 在第一幀後呼叫（需要 Activity 才能跳系統權限對話框）。
  static Future<void> requestNotificationPermission() async {
    if (kIsWeb || !Platform.isAndroid) return;
    // init 失敗過的話在這裡重試一次（第一次在 runApp 前，環境可能未就緒）。
    if (!_started) await init();
    await ensureNotificationPermission();
  }

  static bool _permSettingsOpened = false;

  /// 播放時確保通知權限：被拒絕就再次請求；永久拒絕則帶去系統設定頁。
  /// （只在第一幀請求時使用者若點了拒絕，後面就永遠沒有面板。）
  static Future<void> ensureNotificationPermission() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      final st = await Permission.notification.status;
      if (st.isGranted || st.isLimited) return;
      if (st.isPermanentlyDenied) {
        if (!_permSettingsOpened) {
          _permSettingsOpened = true;
          await openAppSettings();
        }
        return;
      }
      await Permission.notification.request();
    } catch (_) {}
  }

  static bool _started = false;

  static Future<void> init() async {
    if (_started || kIsWeb || !Platform.isAndroid) return;
    _started = true;
    try {
      await AudioService.init(
        builder: _MediaHandler.new,
        config: AudioServiceConfig(
          androidNotificationChannelId: 'com.thumb.playlistadmin.audio',
          androidNotificationChannelName: '音樂播放',
          androidNotificationOngoing: true,
          androidStopForegroundOnPause: false,
          androidShowNotificationBadge: true,
        ),
      );
    } catch (e) {
      // 不要靜默吞：init 失敗 = 系統面板永遠不會出現，至少 log 出來，
      // 且允許後續 requestNotificationPermission 時重試 init。
      _started = false;
      debugPrint('[media-session] init failed: $e');
    }
  }
}
