import 'dart:async';
import 'dart:io';

import 'package:audiotags/audiotags.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'config_service.dart';
import 'fs_paths.dart';
import 'playback_sources.dart';
import 'youtube_service.dart';

/// 單曲下載服務（Spotube DownloadManager 同款語意）：搜尋評分 → 直鏈
/// → 4 分段 Range 下載（不支援則單線程）→ 暫存改名原子入庫。
/// 兩平台通用（不依賴 yt-dlp/ffmpeg）；封面寫 track_covers sidecar，
/// ID3 內嵌在桌面由 enricher 補（行動端無 ffmpeg，檔名攜帶歌手/標題）。
enum TrackDlState { waiting, running, done, failed, cancelled }

/// 列表排序（Spotube 同款）：下載中 → 排隊 → 失敗 → 已取消 → 完成。
int trackDlSort(TrackDlState s) => switch (s) {
      TrackDlState.running => 0,
      TrackDlState.waiting => 1,
      TrackDlState.failed => 2,
      TrackDlState.cancelled => 3,
      TrackDlState.done => 4,
    };

class TrackDlTask {
  final String query; // 'artist - title'
  final String title;
  final String artist;
  TrackDlState state = TrackDlState.waiting;
  double progress = 0;
  String error = '';
  bool cancelRequested = false;
  TrackDlTask(this.title, this.artist)
      : query = artist.trim().isEmpty
            ? title.trim()
            : '${artist.trim()} - ${title.trim()}';
}

class TrackDownloadService extends ChangeNotifier {
  TrackDownloadService._();
  static final instance = TrackDownloadService._();

  /// Spotube 同款：最多同時 4 首下載。
  static const int maxConcurrent = 4;

  static const int segmentCount = 4;
  static const Duration _connectTimeout = Duration(seconds: 30);
  static const Duration _requestTimeout = Duration(minutes: 5);

  final List<TrackDlTask> tasks = [];
  bool _running = false;
  bool _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 排入下載佇列（同 query 去重：已在佇列或已完成就跳過）。
  void enqueue(String title, String artist) {
    final t = TrackDlTask(title, artist);
    final same = tasks
        .where((e) => e.query == t.query)
        .toList();
    if (same.isNotEmpty &&
        same.any((e) => e.state != TrackDlState.failed &&
            e.state != TrackDlState.cancelled)) {
      return;
    }
    tasks.removeWhere((e) => e.query == t.query); // 失敗/取消重試：移除舊紀錄
    tasks.insert(0, t); // 最新的排最前面（UI 由上往下）
    _notify();
    unawaited(_pump());
  }

  /// 失敗/取消的任務重新排隊（Spotube retry）。
  void retry(TrackDlTask t) {
    if (t.state != TrackDlState.failed &&
        t.state != TrackDlState.cancelled) {
      return;
    }
    t
      ..state = TrackDlState.waiting
      ..progress = 0
      ..error = ''
      ..cancelRequested = false;
    _notify();
    unawaited(_pump());
  }

  /// 取消（下載中/排隊中）：排隊中直接轉 cancelled；下載中由串流迴圈偵測後中止。
  void cancel(TrackDlTask t) {
    if (t.state == TrackDlState.waiting) {
      t
        ..cancelRequested = true
        ..state = TrackDlState.cancelled;
      _notify();
    } else if (t.state == TrackDlState.running) {
      t.cancelRequested = true;
      _notify();
    }
  }

  /// 取消並從列表移除（Spotube remove）。
  void remove(TrackDlTask t) {
    cancel(t);
    tasks.remove(t);
    _notify();
  }

  /// 清除已完成（Spotube clearCompleted）。
  void clearCompleted() {
    tasks.removeWhere((t) => t.state == TrackDlState.done);
    _notify();
  }

  /// 依狀態排序的檢視（UI 用；tasks 本體維持插入序）。
  List<TrackDlTask> get sorted {
    final list = [...tasks];
    list.sort((a, b) {
      final c = trackDlSort(a.state).compareTo(trackDlSort(b.state));
      return c != 0 ? c : a.query.toLowerCase().compareTo(b.query.toLowerCase());
    });
    return list;
  }

  int get activeCount => tasks
      .where((t) =>
          t.state == TrackDlState.running || t.state == TrackDlState.waiting)
      .length;

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    try {
      while (true) {
        // 併發 4：找出 running 數，補滿 waiting。
        final running = tasks
            .where((t) =>
                t.state == TrackDlState.running &&
                !t.cancelRequested)
            .length;
        if (running >= maxConcurrent) break;
        TrackDlTask? next;
        for (final t in tasks) {
          if (t.state == TrackDlState.waiting && !t.cancelRequested) {
            next = t;
            break;
          }
        }
        if (next == null) break;
        next.state = TrackDlState.running;
        _notify();
        unawaited(_run(next).whenComplete(() {
          if (next!.state == TrackDlState.running) {
            next.state = TrackDlState.done;
          }
          _notify();
          unawaited(_pump());
        }));
      }
    } finally {
      _running = false;
    }
  }

  Future<void> _run(TrackDlTask task) async {
    try {
      task.progress = 0.02;
      // 已在庫裡就當完成（比對規則與播放同源：LocalTrackIndex）。
      final existing = await LocalTrackIndex().findLocalTrack(task.query);
      if (existing != null) {
        task.progress = 1;
        return;
      }
      final pick = await YoutubeService.instance.searchBest(task.query);
      if (pick == null) {
        throw Exception('搜尋不到符合的影片（避免下錯首歌）');
      }
      task.progress = 0.1;
      if (task.cancelRequested) throw Exception('已取消');
      final d = await YoutubeService.instance.getAudioDirect(
          pick.videoId,
          quality: ConfigService.instance.config.downloadQuality);
      if (d == null || d.url.isEmpty) {
        throw Exception('拿不到音訊串流');
      }
      final dir = Directory(ConfigService.instance.config.musicPath);
      if (!await dir.exists()) await dir.create(recursive: true);
      final safe = safeName(task.query);
      final tmpDir =
          Directory('${dir.path}${Platform.pathSeparator}.dl_tmp');
      if (!await tmpDir.exists()) await tmpDir.create(recursive: true);
      final staged =
          File('${tmpDir.path}${Platform.pathSeparator}'
              '${DateTime.now().millisecondsSinceEpoch}_${safe}.${d.ext}.part');

      // Spotube 同款：先探測大小與 Range 支援，4 分段併發，不支援則單線程。
      final probe = await _probe(d.url);
      if (probe.$1 > 0 && probe.$2) {
        await _downloadMultiSegment(d.url, staged, task, probe.$1);
      } else {
        await _downloadSingle(d.url, staged, task);
      }

      final target =
          File('${dir.path}${Platform.pathSeparator}$safe.${d.ext}');
      if (await target.exists()) {
        await staged.delete();
        task.progress = 1;
        return;
      }
      await staged.rename(target.path);
      // 嵌標籤（Rust lofty，audiotags 封裝；全平台）：title/artist＋封面縮圖。
      // 只對 m4a 生效（lofty 不支援 webm 容器）；失敗不影響下載完成判定。
      if (d.ext == 'm4a') {
        await _embedTags(target.path, task.title, task.artist);
      }
      await _saveCover(pick.videoId, safe);
      task.progress = 1;
    } catch (e) {
      task.state =
          '$e'.contains('已取消') ? TrackDlState.cancelled : TrackDlState.failed;
      task.error = '$e';
    }
  }

  /// HEAD 探測：content-length + Accept-Ranges（Spotube probeUrl 同款）。
  Future<(int, bool)> _probe(String url) async {
    try {
      final r = await http
          .head(Uri.parse(url))
          .timeout(_connectTimeout);
      final len = int.tryParse(r.headers['content-length'] ?? '') ?? 0;
      final ranges =
          (r.headers['accept-ranges'] ?? '').toLowerCase().contains('bytes');
      return (len, ranges);
    } catch (_) {
      return (0, false);
    }
  }

  Future<void> _downloadSingle(
      String url, File staged, TrackDlTask task) async {
    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse(url));
      final resp = await client.send(req).timeout(_connectTimeout);
      if (resp.statusCode != 200) throw Exception('HTTP ${resp.statusCode}');
      final total = resp.contentLength ?? 0;
      final sink = staged.openWrite();
      var received = 0;
      try {
        await for (final chunk in resp.stream) {
          if (task.cancelRequested) throw Exception('已取消');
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
  }

  /// 4 分段 Range 併發下載（Spotube executeMultiSegmentDownload 同款）：
  /// 每段寫獨立暫存檔，全段完成後依序串接。
  Future<void> _downloadMultiSegment(
      String url, File staged, TrackDlTask task, int total) async {
    final segSize = total ~/ segmentCount;
    final segFiles = <File>[];
    try {
      await Future.wait(List.generate(segmentCount, (i) async {
        final start = i * segSize;
        final end =
            i == segmentCount - 1 ? total - 1 : (i + 1) * segSize - 1;
        final f = File('${staged.path}.seg$i');
        segFiles.add(f);
        await _downloadSegment(url, f, task, start, end, i);
      }));
      if (task.cancelRequested) throw Exception('已取消');
      final sink = staged.openWrite();
      try {
        for (final f in segFiles) {
          await sink.addStream(f.openRead());
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
      // 大小核對（Spotube SIZE MISMATCH 檢查同款）。
      final written = await staged.length();
      if (written != total) throw Exception('大小不符（$written/$total）');
    } finally {
      for (final f in segFiles) {
        try {
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
    }
  }

  Future<void> _downloadSegment(String url, File out, TrackDlTask task,
      int start, int end, int segIndex) async {
    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse(url));
      req.headers['Range'] = 'bytes=$start-$end';
      final resp = await client.send(req).timeout(_connectTimeout);
      if (resp.statusCode != 206 && resp.statusCode != 200) {
        throw Exception('HTTP ${resp.statusCode}');
      }
      final segTotal = end - start + 1;
      final sink = out.openWrite();
      var received = 0;
      try {
        await for (final chunk in resp.stream) {
          if (task.cancelRequested) throw Exception('已取消');
          received += chunk.length;
          sink.add(chunk);
          if (segTotal > 0) {
            final p = received / segTotal;
            if (p - task.progress >= 0.08) {
              // 分段進度合併：每段佔 1/segmentCount，映射回 0.1~0.98。
              final overall = 0.1 +
                  ((segIndex + p) / segmentCount) * 0.88;
              task.progress = overall.clamp(0.1, 0.98);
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
  }

  /// 封面：YouTube 縮圖寫入 track_covers（與同步封面同路徑慣例，
  /// UI 的 CachedCover 立即有圖）。
  /// 嵌標籤＋封面進音檔（Spotube 本地下載同款體驗：檔案自帶正確 metadata）。
  /// audiotags 內含 Rust lofty（flutter_rust_bridge 預編譯，零本機工具鏈）。
  Future<void> _embedTags(String path, String title, String artist) async {
    try {
      List<Picture>? pic;
      try {
        final covers = Directory(joinPath(
            ConfigService.instance.config.cachePath, 'track_covers'));
        final cf = File(joinPath(
            covers.path, '${safeName(title).toLowerCase()}.img'));
        if (await cf.exists()) {
          pic = [
            Picture(
              bytes: await cf.readAsBytes(),
              mimeType: MimeType.jpeg,
              pictureType: PictureType.coverFront,
            ),
          ];
        }
      } catch (_) {}
      await AudioTags.write(
          path,
          Tag(
            title: title,
            trackArtist: artist,
            pictures: pic ?? <Picture>[],
          ));
    } catch (_) {
      // 標籤失敗＝檔案仍可用，靜默（enricher 之後也會補）。
    }
  }

  Future<void> _saveCover(String videoId, String safe) async {
    try {
      if (videoId.isEmpty) return;
      final thumb = await http
          .get(Uri.parse('https://i.ytimg.com/vi/$videoId/hqdefault.jpg'))
          .timeout(const Duration(seconds: 10));
      if (thumb.statusCode == 200 && thumb.bodyBytes.length > 100) {
        final covers = Directory(joinPath(
            ConfigService.instance.config.cachePath, 'track_covers'));
        if (!await covers.exists()) await covers.create(recursive: true);
        final coverFile =
            File(joinPath(covers.path, '${safe.toLowerCase()}.img'));
        if (!await coverFile.exists()) {
          await coverFile.writeAsBytes(thumb.bodyBytes, flush: true);
        }
      }
    } catch (_) {}
  }

  /// 檔名消毒：與桌面下載同慣例（非法字元→底線），並去掉 Windows 不允許的結尾點/空白。
  static String safeName(String s) {
    var out = s.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    out = out.replaceAll(RegExp(r'[.\s]+$'), '');
    return out.isEmpty ? '未命名' : out;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
