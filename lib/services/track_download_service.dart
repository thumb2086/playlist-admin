import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'config_service.dart';
import 'playback_sources.dart';
import 'youtube_service.dart';

/// 單曲下載（Spotube 同款，純 Dart）：搜尋評分 → youtube_explode 直鏈
/// → 串流寫檔 → 暫存改名入庫。兩平台都能用（不依賴 yt-dlp/ffmpeg）。
enum TrackDlState { waiting, running, done, failed }

class TrackDlTask {
  final String query; // 'artist - title'
  final String title;
  final String artist;
  TrackDlState state = TrackDlState.waiting;
  double progress = 0;
  String error = '';
  TrackDlTask(this.title, this.artist)
      : query = artist.trim().isEmpty
            ? title.trim()
            : '${artist.trim()} - ${title.trim()}';
}

class TrackDownloadService extends ChangeNotifier {
  TrackDownloadService._();
  static final instance = TrackDownloadService._();

  final List<TrackDlTask> tasks = [];
  bool _running = false;
  bool _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 排入下載佇列（同 query 去重：已在佇列或已完成就跳過）。
  void enqueue(String title, String artist) {
    final t = TrackDlTask(title, artist);
    if (tasks.any((e) => e.query == t.query &&
        e.state != TrackDlState.failed)) {
      return;
    }
    tasks.removeWhere((e) => e.query == t.query); // 失敗重試：移除舊紀錄
    tasks.insert(0, t); // 最新的排最前面（UI 由上往下）
    _notify();
    unawaited(_pump());
  }

  void clearFinished() {
    tasks.removeWhere((t) =>
        t.state == TrackDlState.done || t.state == TrackDlState.failed);
    _notify();
  }

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    try {
      while (true) {
        TrackDlTask? next;
        for (final t in tasks) {
          if (t.state == TrackDlState.waiting) {
            next = t;
            break;
          }
        }
        if (next == null) break;
        next.state = TrackDlState.running;
        _notify();
        await _run(next);
        next.state =
            next.state == TrackDlState.running ? TrackDlState.done : next.state;
        _notify();
      }
    } finally {
      _running = false;
    }
  }

  Future<void> _run(TrackDlTask task) async {
    try {
      task.progress = 0.02;
      // 已在庫裡就當完成（比對規則與播放同源：LocalTrackIndex）。
      final existing =
          await LocalTrackIndex().findLocalTrack(task.query);
      if (existing != null) {
        task.progress = 1;
        return;
      }
      final pick = await YoutubeService.instance.searchBest(task.query);
      if (pick == null) {
        throw Exception('搜尋不到符合的影片（避免下錯首歌）');
      }
      task.progress = 0.1;
      final d = await YoutubeService.instance.getAudioDirect(pick.videoId);
      if (d == null || d.url.isEmpty) {
        throw Exception('拿不到音訊串流');
      }
      final dir = Directory(ConfigService.instance.config.musicPath);
      if (!await dir.exists()) await dir.create(recursive: true);
      final safe = safeName(task.query);
      final tmp = File(
          '${dir.path}${Platform.pathSeparator}.dl_${DateTime.now().millisecondsSinceEpoch}.part');
      final client = http.Client();
      try {
        final req = http.Request('GET', Uri.parse(d.url));
        final resp =
            await client.send(req).timeout(const Duration(seconds: 30));
        if (resp.statusCode != 200) {
          throw Exception('HTTP ${resp.statusCode}');
        }
        final total = resp.contentLength ?? 0;
        final sink = tmp.openWrite();
        var received = 0;
        try {
          await for (final chunk in resp.stream) {
            received += chunk.length;
            sink.add(chunk);
            if (total > 0) {
              final p = received / total;
              if (p - task.progress >= 0.05) {
                task.progress = 0.1 + p * 0.88;
                _notify();
              }
            }
          }
        } finally {
          await sink.flush();
          await sink.close();
        }
      } finally {
        client.close();
      }
      final target =
          File('${dir.path}${Platform.pathSeparator}$safe.${d.ext}');
      if (await target.exists()) {
        await tmp.delete();
        task.progress = 1;
        return;
      }
      await tmp.rename(target.path);
      // 播放索引 30 秒 TTL 內自然刷新（LocalTrackIndex 各持有者自行過期）。
      task.progress = 1;
    } catch (e) {
      task.state = TrackDlState.failed;
      task.error = '$e';
    }
  }

  /// 檔名消毒：Windows/Android 都不能出現的字元與結尾點空白。
  static String safeName(String s) {
    var out = s
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    out = out.replaceAll(RegExp(r'[.\s]+$'), '');
    return out.isEmpty ? '未命名' : out;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
