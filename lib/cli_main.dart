import 'dart:async';
import 'core/bootstrap.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ffi';
import 'package:media_kit/media_kit.dart';
import 'package:win32/win32.dart';
import 'package:ffi/ffi.dart';
import 'cli_usage.dart';
import 'cli_json.dart';
import 'models/config_model.dart';
import 'version.dart';
import 'services/config_service.dart';
import 'plugins/providers/lyrics_provider_registry.dart';
import 'services/audio_exts.dart';
import 'services/engine_api.dart';
import 'services/playlist_parser.dart';
import 'services/youtube_service.dart';
import 'services/player_controller.dart';
import 'services/crash_report.dart';
import 'services/favorites_service.dart';
import 'services/library_organizer.dart';
import 'services/library_doctor.dart';
import 'services/cookie_export.dart';
import 'services/artwork_embedder.dart';
import 'services/lyrics_service.dart';
import 'services/metadata_enricher.dart';
import 'services/upload_budget.dart';
import 'services/spotify_session.dart';
import 'services/stream_server.dart';
import 'services/traffic_estimator.dart';
import 'pipeline/pipeline_orchestrator.dart';
import 'pipeline/podcast_pipeline.dart';
import 'models/pipeline_step.dart';

const int maxPath = 260;

/// Decode filesystem path from Big5/CP950 to UTF-8
/// Windows filesystem stores Chinese filenames in Big5/CP950, but Dart reads as UTF-8
String _decodeFilePath(String path) {
  // ⚠ 每個 calloc 只能 free 一次。原本成功路徑 free 完又在 finally 再 free
  // → double free → STATUS_HEAP_CORRUPTION (0xC0000374)，Dart 層無錯誤訊息。
  // 現在只有 finally 負責釋放。
  try {
    final pathPtr = path.toNativeUtf16();
    final buffer = calloc<Uint16>(maxPath);
    try {
      final result = GetLongPathName(pathPtr, buffer.cast<Utf16>(), maxPath);
      if (result > 0 && result < maxPath) {
        return buffer.cast<Utf16>().toDartString(length: result.toInt());
      }
    } finally {
      free(buffer);
      free(pathPtr);
    }
  } catch (_) {
    // Fallback: try to decode as Big5/CP950 manually
    try {
      return _decodeBig5(path.codeUnits);
    } catch (_) {
      return path;
    }
  }
  return path;
}

/// Decode bytes as Big5/CP950 encoded text
String _decodeBig5(List<int> bytes) {
  final buffer = StringBuffer();
  for (int i = 0; i < bytes.length; i++) {
    final byte = bytes[i];
    if (byte < 0x80) {
      buffer.writeCharCode(byte);
    } else if (i + 1 < bytes.length) {
      final high = byte;
      final low = bytes[i + 1];
      final code = (high << 8) | low;
      try {
        final bytes2 = [high, low];
        const Utf8Decoder().convert(latin1.encode(
          String.fromCharCodes(bytes2)
        ));
        buffer.writeCharCode(code > 0x8080 ? code : bytes[i]);
        i++; // Skip next byte
      } catch (_) {
        buffer.writeCharCode(bytes[i]);
      }
    } else {
      buffer.writeCharCode(byte);
    }
  }
  return buffer.toString();
}

/// 把 pipeline 工作轉發給已在跑的引擎/GUI，並增量印出它的日誌。
/// 引擎是唯一狀態持有者：CLI 只是客戶端（M1/M2 前後端分離）。
Future<void> _forwardPipeline(int port, String target) async {
  final start =
      await ControlClient.call(port, 'POST', '/control/pipeline/start', {
    'target': target,
  });
  final err = start.body?['error'] as String?;
  if (start.status == 409) {
    print('已有管線在執行（$err）：用 playlist-admin status 或 GUI 查看進度。');
    return;
  }
  if (start.status != 200 || err != null) {
    print('引擎拒絕啟動（HTTP ${start.status}${err != null ? '：$err' : ''}）');
    return;
  }
  print('已交給引擎執行（127.0.0.1:$port），即時日誌如下（Ctrl+C 中止 CLI 不會停引擎）：');
  var printed = 0;
  while (true) {
    await Future<void>.delayed(const Duration(seconds: 2));
    final st = await ControlClient.call(
        port, 'GET', '/control/pipeline/status?from=$printed');
    if (st.status != 200 || st.body == null) {
      print('與引擎失聯（HTTP ${st.status}），停止顯示日誌。');
      return;
    }
    final logs = (st.body!['log'] as List?)?.cast<String>() ?? const <String>[];
    for (final l in logs) {
      print(l);
    }
    printed += logs.length;
    if (st.body!['running'] != true) {
      print('引擎管線結束。');
      return;
    }
  }
}

// Shared CLI engine — used by the Flutter app binary itself (main.dart
// dispatches CLI args here) and by `playlist-admin` (npm wrapper spawning
// the built exe). One engine, two surfaces.
Future<void> runCli(List<String> args) async {
  // 純輸出路徑（usage／唯讀 --json）不初始化 media_kit：它的註冊訊息
  // （package:...registered.）會污染 usage 與單行 JSON 輸出。
  // 六個唯讀命令都不碰播放器；其他命令（pipeline／podcast／play...）
  // 照舊初始化，行為不變（podcast 管線的 LUFS 檢查依賴 PlayerController）。
  const jsonReadOnlyCmds = {
    'status', 'check', 'estimate', 'playlists', 'misses', 'budget',
  };
  final skipMediaKit = args.isEmpty ||
      wantsHelp([args.first]) ||
      wantsCommandHelp(args) ||
      (args.contains('--json') && jsonReadOnlyCmds.contains(args.first));
  await bootstrapCli(mediaKit: !skipMediaKit);
  final cfg = ConfigService.instance.config;

  // 無參數／--help／-h／help → top-level usage（分組命令清單，exit 0）。
  if (args.isEmpty || wantsHelp([args.first])) {
    if (args.isNotEmpty &&
        args.first == 'help' &&
        args.length > 1 &&
        commandUsages.containsKey(args[1])) {
      printUsage(args[1]); // help <命令> → 直接跳該命令的說明
    } else {
      printTopUsage();
    }
    return;
  }

  final cmd = args[0];

  // 版本／環境資訊：讓 wrapper（cli/index.js）與使用者都能查。
  if (cmd == 'version' || cmd == '--version' || cmd == '-v') {
    if (wantsCommandHelp(args)) {
      printUsage('version');
      return;
    }
    final v = appVersion.startsWith('v') ? appVersion : 'v$appVersion';
    print('Engine  $v');
    print('Path    ${cfg.basePath}');
    return;
  }
  if (cmd == 'where') {
    if (wantsCommandHelp(args)) {
      printUsage('where');
      return;
    }
    print('BasePath ${cfg.basePath}');
    print('Music    ${cfg.musicPath}');
    print('Podcasts ${cfg.basePath}${Platform.pathSeparator}podcasts');
    return;
  }

  switch (cmd) {
    case 'engine': {
      // --help 攔截在任何副作用之前（不啟動伺服器）。
      if (wantsCommandHelp(args)) {
        printUsage('engine');
        return;
      }
      // 常駐引擎：持有控制面 API 與播放器，CLI/TUI/GUI/MCP 都當客戶端連它。
      // SMTC 在無視窗模式會被跳過（player_controller 已防護），播放照常。
      MediaKit.ensureInitialized();
      PlayerController.instance.init();
      final engine = EngineServer();
      final port = await engine.start();
      print('Engine 已啟動: http://127.0.0.1:$port');
      print('CLI 指令（pipeline/podcast/status）會自動轉發到這裡；Ctrl+C 結束。');
      await Completer<void>().future;
      break;
    }

    case 'pipeline':
      // --help 攔截在任何副作用之前（不 probe 引擎、不開管線）。
      if (wantsCommandHelp(args)) {
        printUsage('pipeline');
        return;
      }
      // 單步執行（--step）已停用：步驟之間有相依性（例如先抓取才能下載、
      // 先下載才能建清單），單跑一步容易留下不一致的半成品狀態。
      // 各步驟本身都是增量/可重跑，直接執行完整 pipeline 即可。
      if (args.any((a) => a == '--step' || a.startsWith('--step='))) {
        print('錯誤: pipeline 單步執行（--step）已停用。');
        print('請直接執行 playlist-admin pipeline 跑完整流程（各步驟皆為增量、可重跑）。');
        exit(1);
      }
      // 前後端分離（M1/M2）：有引擎或 GUI 的控制伺服器在跑就轉發，
      // 讓 CLI/TUI 與 GUI 操作同一份狀態；--local 強制本機執行。
      if (!args.contains('--local')) {
        final port = await ControlClient.probe();
        if (port != null) {
          await _forwardPipeline(port, 'music');
          break;
        }
      }
      final state = PipelineState();
      final orch = PipelineOrchestrator(
        config: cfg,
        onLog: (msg) => print(msg),
        onProgress: (c, t, s) {},
        state: state,
      );
      await orch.run();
      break;

    case 'podcast':
      // --help 攔截在任何副作用之前（不 probe 引擎、不開管線）。
      if (wantsCommandHelp(args)) {
        printUsage('podcast');
        return;
      }
      if (!args.contains('--local')) {
        final port = await ControlClient.probe();
        if (port != null) {
          await _forwardPipeline(port, 'podcast');
          break;
        }
      }
      final state = PipelineState();
      final pipeline = PodcastPipeline(
        onLog: (msg) => print(msg),
        onProgress: (c, t, s) {},
        state: state,
      );
      await pipeline.run();
      break;

    case 'check': {
      // --help 攔截在任何副作用之前（不掃庫）。
      if (wantsCommandHelp(args)) {
        printUsage('check');
        return;
      }
      // 只檢查、不下載：音樂缺幾首 / Podcast 缺幾集 / 磁碟夠不夠
      var what = args.length > 1 ? args[1] : 'all';
      if (what == '--json') what = 'all'; // check --json = check all --json
      final music = (what == 'all' || what == 'music')
          ? await TrafficEstimator.estimateMusic() : (missing: 0, bytes: 0);
      final pod = (what == 'all' || what == 'podcast')
          ? await TrafficEstimator.estimatePodcasts() : (episodes: 0, bytes: 0);
      final free = await TrafficEstimator.freeDiskBytes(cfg.basePath);
      if (wantsJson(args)) {
        print(jsonEncode(checkJson(
          what: what,
          musicMissing: music.missing,
          musicBytes: music.bytes,
          podcastEpisodes: pod.episodes,
          podcastBytes: pod.bytes,
          freeBytes: free,
          pyError: TrafficEstimator.pyError,
        )));
        break;
      }
      print('=== 檢查（不下載）===');
      if (what == 'all' || what == 'music') {
        print('音樂：缺 ${music.missing} 首，約 ${TrafficEstimator.fmt(music.bytes)}');
      }
      if (what == 'all' || what == 'podcast') {
        print('Podcast：缺 ${pod.episodes} 集，約 ${TrafficEstimator.fmt(pod.bytes)}');
        // 逐節目明細：總數對不上的話可以直接看是哪一節目的問題
        if (TrafficEstimator.pyError != null) {
          print('  ⚠ Python 委派未生效：${TrafficEstimator.pyError}');
        }
        for (final row in TrafficEstimator.podcastRows) {
          print(row);
        }
      }
      final total = music.bytes + pod.bytes;
      print('合計：約 ${TrafficEstimator.fmt(total)}');
      if (free >= 0) {
        final after = free - total;
        print('磁碟：剩 ${TrafficEstimator.fmt(free)} → 下載後約 ${TrafficEstimator.fmt(after < 0 ? 0 : after)}'
            '${after < 0 ? '  ⚠ 空間不足' : ''}');
      }
      break;
    }

    case 'estimate': {
      // --help 攔截在任何副作用之前（不掃庫）。
      if (wantsCommandHelp(args)) {
        printUsage('estimate');
        return;
      }
      // 下載前先看要花多少網路量 / 磁碟
      final music = await TrafficEstimator.estimateMusic();
      final pod = await TrafficEstimator.estimatePodcasts();
      final free = await TrafficEstimator.freeDiskBytes(cfg.basePath.isNotEmpty ? cfg.basePath : '.');
      if (wantsJson(args)) {
        print(jsonEncode(estimateJson(
          musicMissing: music.missing,
          musicBytes: music.bytes,
          podcastEpisodes: pod.episodes,
          podcastBytes: pod.bytes,
          freeBytes: free,
        )));
        break;
      }
      int total = music.bytes + pod.bytes;
      print('=== 下載用量預估 ===');
      print('音樂：缺 ${music.missing} 首，約 ${TrafficEstimator.fmt(music.bytes)}'
          '（平均 ${TrafficEstimator.fmt(TrafficEstimator.defaultMusicBytesPerTrack)}/首）');
      print('Podcast：${pod.episodes} 集，約 ${TrafficEstimator.fmt(pod.bytes)}');
      print('合計：約 ${TrafficEstimator.fmt(total)}');
      if (free >= 0) {
        final after = free - total;
        print('磁碟：剩 ${TrafficEstimator.fmt(free)} → 下載後約 ${TrafficEstimator.fmt(after < 0 ? 0 : after)}'
            '${after < 0 ? '  ⚠ 空間不足' : ''}');
      } else {
        print('磁碟：無法取得剩餘空間');
      }
      break;
    }

    case 'status':
      // --help 攔截在任何副作用之前（不 probe 引擎）。
      if (wantsCommandHelp(args)) {
        printUsage('status');
        return;
      }
      if (wantsJson(args)) {
        Map<String, dynamic>? engine;
        try {
          final port = await ControlClient.probe();
          if (port != null) {
            final st = await ControlClient.call(port, 'GET', '/control/state');
            final ps =
                await ControlClient.call(port, 'GET', '/control/pipeline/status');
            engine = engineStateJson(
              port: port,
              state: st.body ?? const {},
              pipeline: ps.body ?? const {},
            );
          }
        } catch (_) {}
        print(jsonEncode(statusJson(
          library: cfg.libraryPath,
          playlists: cfg.urlNames.length,
          downloaded: cfg.lastUpdated.length,
          engine: engine,
        )));
        break;
      }
      print('''Library: ${cfg.libraryPath}
Playlists: ${cfg.urlNames.length}
Downloaded: ${cfg.lastUpdated.length}''');
      // 有引擎/GUI 控制伺服器時，把它的即時狀態一起印出來（CLI 與 GUI 同步）。
      try {
        final port = await ControlClient.probe();
        if (port != null) {
          final st = await ControlClient.call(port, 'GET', '/control/state');
          final ps =
              await ControlClient.call(port, 'GET', '/control/pipeline/status');
          final s0 = st.body ?? const {};
          final p0 = ps.body ?? const {};
          final playing = s0['isPlaying'] == true ? '播放中' : '暫停';
          print('Control: http://127.0.0.1:$port');
          // hasTrack 以佇列為準（無佇列直播時為 false）：改用標題判斷。
          if ((s0['title'] as String? ?? '').isNotEmpty) {
            print('Player: ${s0['title']} - ${s0['artist']}（$playing）');
          }
          if (p0['running'] == true) {
            final pct = ((p0['progress'] as num? ?? 0) * 100).toStringAsFixed(0);
            print('Pipeline: ${p0['target']} $pct%');
          }
        }
      } catch (_) {}
      break;

    case 'play':
      // --help 攔截在任何副作用之前（不 probe 引擎、不播音）。
      if (wantsCommandHelp(args)) {
        printUsage('play');
        return;
      }
      if (args.length < 2) {
        print('Usage: playlist-admin play <歌曲名或關鍵字>');
        return;
      }
      {
        final q = args.sublist(1).join(' ').trim();
        // 有引擎/GUI 在跑就把播放交給它：同一個播放器、GUI 與 CLI 看到同一首。
        final port = await ControlClient.probe();
        if (port != null) {
          final r = await ControlClient.call(
              port, 'POST', '/control/play', {'query': q});
          if (r.status == 200) {
            print('已交給引擎/GUI 播放（127.0.0.1:$port）：$q');
            break;
          }
        }
        await _playCmd(q);
      }
      break;

    case 'playlists': {
      // --help 攔截在任何副作用之前（不掃歌單目錄）。
      if (wantsCommandHelp(args)) {
        printUsage('playlists');
        return;
      }
      // 歌單清單（TUI 的「歌單」檢視用）：名稱＋曲目數。
      final dir = Directory(cfg.playlistsPath);
      if (!await dir.exists()) {
        if (wantsJson(args)) {
          print(jsonEncode(playlistsJson(rows: const [])));
          break;
        }
        print('沒有歌單目錄：${cfg.playlistsPath}');
        break;
      }
      final rows = <String>[];
      final jsonRows = <Map<String, dynamic>>[];
      await for (final e in dir.list(followLinks: false)) {
        if (e is! File) continue;
        final name = e.uri.pathSegments.last;
        if (!name.toLowerCase().endsWith('.m3u8')) continue;
        if (PlaylistParser.isInternalPlaylist(name)) continue;
        final base =
            name.replaceAll(RegExp(r'\.m3u8$', caseSensitive: false), '');
        final items = PlaylistParser.loadLocalItems(cfg.playlistsPath, base);
        rows.add('$base  (${items.length})');
        jsonRows.add({'name': base, 'tracks': items.length});
      }
      if (wantsJson(args)) {
        print(jsonEncode(playlistsJson(rows: jsonRows)));
        break;
      }
      rows.sort();
      print('歌單 ${rows.length} 份：');
      for (final r in rows) print('  $r');
      break;
    }

    case 'search': {
      // --help 攔截在任何副作用之前（不掃庫）。
      if (wantsCommandHelp(args)) {
        printUsage('search');
        return;
      }
      // 搜尋音樂庫曲目與歌單名（TUI 搜尋用，輸出純文字）。
      final q = args.sublist(1).join(' ').trim().toLowerCase();
      if (q.isEmpty) {
        print('Usage: playlist-admin search <關鍵字>');
        return;
      }
      final hits = <String>[];
      final dir = Directory(cfg.musicPath);
      if (await dir.exists()) {
        await for (final f in dir.list(recursive: true, followLinks: false)) {
          if (f is! File || !isAudioFile(f.path)) continue;
          final stem =
              f.uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');
          if (stem.toLowerCase().contains(q)) hits.add(stem);
          if (hits.length >= 50) break;
        }
      }
      print('曲目 ${hits.length}${hits.length >= 50 ? '+' : ''}：');
      for (final h in hits) print('  $h');
      final pls = <String>{};
      final pdir = Directory(cfg.playlistsPath);
      if (await pdir.exists()) {
        await for (final f in pdir.list(followLinks: false)) {
          if (f is! File) continue;
          final name = f.uri.pathSegments.last;
          if (!name.toLowerCase().endsWith('.m3u8')) continue;
          if (PlaylistParser.isInternalPlaylist(name)) continue;
          final base =
              name.replaceAll(RegExp(r'\.m3u8$', caseSensitive: false), '');
          if (base.toLowerCase().contains(q)) pls.add(base);
        }
      }
      print('歌單 ${pls.length}：');
      for (final p0 in pls) print('  $p0');
      break;
    }

    case 'alias': {
      // --help 攔截在任何副作用之前。
      if (wantsCommandHelp(args)) {
        printUsage('alias');
        return;
      }
      // 搜尋別名（跨語言/異體標題）：list / set <歌名> <搜尋詞> / remove <歌名>
      final sub = args.length > 1 ? args[1] : 'list';
      if (sub == 'list') {
        final m = await YoutubeService.aliasesSnapshot();
        if (m.isEmpty) {
          print('（沒有別名）');
        }
        for (final e in m.entries) {
          print('  ${e.key}  →  ${e.value}');
        }
      } else if (sub == 'set' && args.length >= 4) {
        final to = args.sublist(3).join(' ');
        await YoutubeService.setAlias(args[2], to);
        print('已設定別名：${args[2]} → $to');
      } else if (sub == 'remove' && args.length >= 3) {
        await YoutubeService.removeAlias(args[2]);
        print('已移除別名：${args[2]}');
      } else {
        print('Usage: alias [list|set <歌名> <搜尋詞>|remove <歌名>]');
      }
      break;
    }

    case 'misses': {
      // --help 攔截在任何副作用之前。
      if (wantsCommandHelp(args)) {
        printUsage('misses');
        return;
      }
      // 搜尋失敗記錄：list / clear（清除後下次 pipeline 會重新嘗試）
      var sub = args.length > 1 ? args[1] : 'list';
      if (sub == '--json') sub = 'list'; // misses --json = misses list --json
      if (sub == 'list') {
        final l = await YoutubeService.missesList();
        if (wantsJson(args)) {
          print(jsonEncode(missesJson(misses: l)));
          break;
        }
        if (l.isEmpty) {
          print('（沒有記錄）');
        }
        for (final q in l) {
          print('  $q');
        }
      } else if (sub == 'clear') {
        await YoutubeService.clearMisses();
        print('已清除全部失敗記錄，下次 pipeline 會重新嘗試。');
      } else {
        print('Usage: misses [list|clear]');
      }
      break;
    }

    case 'sources': {
      // --help 攔截在任何副作用之前。
      if (wantsCommandHelp(args)) {
        printUsage('sources');
        return;
      }
      // 來源管理（provider 鏈）：list / enable <id> / disable <id>
      final reg = LyricsProviderRegistry.instance..ensureDefaults();
      final sub = args.length > 1 ? args[1] : 'list';
      if (sub == 'list') {
        print('歌詞來源（依 priority）：');
        for (final p in reg.all) {
          print('  ${p.enabled ? 'on ' : 'off'}  ${p.id.padRight(12)} ${p.displayName}  priority=${p.priority}');
        }
      } else if (sub == 'enable' || sub == 'disable') {
        final id = args.length > 2 ? args[2] : '';
        if (id.isEmpty || !reg.all.any((p) => p.id == id)) {
          print('Usage: sources $sub <id>（可用 id: ${reg.all.map((p) => p.id).join(', ')}）');
          return;
        }
        if (sub == 'disable') {
          if (!cfg.disabledSources.contains(id)) cfg.disabledSources.add(id);
        } else {
          cfg.disabledSources.remove(id);
        }
        await ConfigService.instance.save();
        print('$id 已$sub（設定頁「來源管理」同步）');
      } else {
        print('Usage: sources [list|enable <id>|disable <id>]');
      }
      break;
    }

    case 'organize':
      // --help 攔截在任何副作用之前（不動檔案）。
      if (wantsCommandHelp(args)) {
        printUsage('organize');
        return;
      }
      print('整理中：歌單外歌曲 → ${LibraryOrganizer.unsortedDirName}\\（歌單內原位）...');
      await LibraryOrganizer.organize(log: print);
      break;

    case 'artwork':
      // --help 攔截在任何副作用之前（不嵌封面）。
      if (wantsCommandHelp(args)) {
        printUsage('artwork');
        return;
      }
      if (args.length < 2 || args[1] != 'backfill') {
        print('Usage: dart cli_main.dart artwork backfill');
        return;
      }
      print('全庫內嵌封面（有圖跳過，Ctrl+C 中止，可重跑）...');
      try {
        await SpotifySession.instance.load();
      } catch (_) {}
      print(SpotifySession.instance.isLoggedIn
          ? 'Spotify 已登入：可搜尋缺漏封面'
          : '⚠️ Spotify 未登入：只嵌快取已有封面（先在 app 登入再重跑）');
      final stats = await ArtworkEmbedder.instance.backfill(
        onProgress: (done, total, file) {
          if (done % 50 == 0 || done == total) print('  [$done/$total] $file');
        },
      );
      print('完成：共 ${stats['total']} 首，'
          '已嵌 ${stats['embedded']}，已有圖跳過 ${stats['skipped']}，'
          '無封面 ${stats['noCover']}，失敗 ${stats['failed']}，'
          '補 album/date ${stats['tagged'] ?? 0}');
      break;

    case 'cookie':
      // --help 攔截在任何副作用之前（不開瀏覽器）。
      if (wantsCommandHelp(args)) {
        printUsage('cookie');
        return;
      }
      // YouTube 登入 cookie 的檢查與匯出。
      // Chrome 127+ 的 App-Bound Encryption 讓 yt-dlp --cookies-from-browser
      // 讀不到 cookie（實測 DPAPI 解密失敗），所以走 DevTools Protocol。
      final sub = args.length >= 2 ? args[1] : 'check';
      if (sub == 'check') {
        final r = CookieExport.inspect();
        if (r.path == null) {
          print('找不到 yt_cookies.txt');
          print('  預期位置: ${CookieExport.defaultOutPath()}');
        } else {
          print('cookie 檔  = ${r.path}');
          print('cookie 數  = ${r.total}');
          print('登入 cookie = ${r.auth} / ${CookieExport.authCookieCount}');
          if (r.auth >= 3) {
            print('狀態 = 已登入 ✅（額度較高，不容易被 IP 降權）');
          } else {
            if (r.generatedByYtDlp) {
              print('');
              print('⚠️  這個檔是 yt-dlp 寫的 → **不可能有登入 cookie**');
              print('');
              print('   Chrome 127+ 用 App-Bound Encryption，yt-dlp 解不開加密');
              print('   區塊，只能匯出 PREF / YSC / VISITOR_* 這類未加密 cookie；');
              print('   SID / SAPISID / LOGIN_INFO 全部讀不到。');
              print('');
              print('   檔案格式正常、也有內容，卻靜靜地少了登入身分 ——');
              print('   所以「明明有登入卻匯出不到」。');
              print('');
              print('   解法：`playlist-admin cookie export`（會開專用 Chrome 視窗，');
              print('   在那裡登入一次即可，之後全自動）。');
            }
            print('');
            print('狀態 = 匿名 ❌');
            print('  缺少: ${r.missing.take(6).join(", ")}…');
            print('');
            print('  匯出登入 cookie 的步驟：');
            print('  1) Chrome 開 https://www.youtube.com，確認右上角已登入');
            print('     （若顯示「登入」按鈕 → 先登入，否則匯出來的也只是訪客 cookie）');
            print('  2) 用擴充「Get cookies.txt LOCALLY」匯出 Netscape 格式');
            print('     ⚠️ 不要用 yt-dlp --cookies-from-browser（讀不到加密 cookie）');
            print('  3) 存成 ${CookieExport.defaultOutPath()}');
            print('  4) 重跑 `playlist-admin cookie check` 驗證');
            print('');
            print('  註：`cookie export` 在 Chrome 136+ 無法自動完成');
            print('      （Chrome 會忽略預設 profile 上的 --remote-debugging-port）。');
          }
        }
      } else if (sub == 'export') {
        // 專用 profile + DevTools Protocol：
        //   身分留在瀏覽器裡，程式只透過它自己的介面請它交出 cookie。
        //   不碰使用者的主 profile，也不 taskkill 使用者的 Chrome
        //   （2026-10-17 實測：動主 profile 會打斷使用者的登入工作階段）。
        print('這會開一個「專用」的 Chrome 視窗，不影響你平常的瀏覽器。');
        print('');
        final (ok, msg) = await CookieExport.interactiveExport(
          basePath: cfg.basePath,
          onStatus: print,
        );
        print('');
        print(msg);
        if (!ok) exit(1);
      } else {
        print('用法: playlist-admin cookie [check|export]');
      }
      break;

    case 'doctor':
      // --help 攔截在任何副作用之前（不掃庫）。
      if (wantsCommandHelp(args)) {
        printUsage('doctor');
        return;
      }
      // 全庫健康檢查：覆蓋率 / 音訊完整性 / 逐字稿品質 / 語言一致性 / STT 額度。
      // 這五項都是「pipeline 回報成功但資料其實是壞的」案例的獨立驗證標準。
      final verbose = args.contains('--verbose') || args.contains('-v');
      final fast = args.contains('--fast');
      print('檢查音訊庫（${fast ? "快速模式，只看大小不看可解碼長度" : "完整模式"}）...');
      final t0 = DateTime.now();
      final report = await LibraryDoctor.run(
        podcastsDir: '${cfg.basePath}${Platform.pathSeparator}podcasts',
        skipAudioProbe: fast,
        onProgress: (d, t) => print('  [$d/$t]'),
      );
      print('');
      print(LibraryDoctor.format(report, verbose: verbose));
      // 與 version 命令同款前綴正規化：APP_VERSION 可能帶 v（本地 define）
      // 或不帶（CI 從 tag 解析），統一顯示成 v 開頭。
      print('執行檔版本 = ${appVersion.startsWith('v') ? appVersion : 'v$appVersion'}');
      // R37：本機崩潰報告摘要（唯讀；不自動上報任何外部服務）
      final crashDir = '${cfg.basePath}${Platform.pathSeparator}data';
      final crashCount = CrashReporter.crashCount(crashDir);
      print('本機崩潰報告 = $crashCount 份'
          '${crashCount > 0 ? "（最後：${CrashReporter.lastCrashSummary(crashDir)}）" : ""}');
      print('耗時 ${(DateTime.now().difference(t0).inSeconds)} 秒');
      if (!args.contains('--no-stt')) {
        print('');
        print('STT 中轉額度：${await LibraryDoctor.probeStt()}');
      }
      break;

    case 'budget':
      // --help 攔截在任何副作用之前。
      if (wantsCommandHelp(args)) {
        printUsage('budget');
        return;
      }
      if (args.length >= 2 && args[1] == 'reset') {
        // 每天（或重開機後）設一次「今日基準」，之後的判定都以此為準
        // （寫入操作：不吃 --json，行為照舊）
        UploadBudget.markTodayBaseline();
        print('今日流量基準已設定（從現在起算）');
        print('  ${UploadBudget.todayText()}');
      } else if (args.length >= 2 && args[1] == 'today') {
        if (wantsJson(args)) {
          print(jsonEncode(budgetTodayJson(todayBytes: UploadBudget.todayBytes)));
          break;
        }
        print(UploadBudget.todayText());
      } else {
        if (wantsJson(args)) {
          final lim = UploadBudget.limitBytes;
          final net = UploadBudget.netUsedBytes;
          print(jsonEncode(budgetJson(
            dailyLimitBytes: UploadBudget.dailyLimitBytes,
            todayBytes: UploadBudget.todayBytes,
            limitBytes: lim,
            usedBytes: (lim != null && net >= 0) ? net : UploadBudget.usedBytes,
            usedIsEstimated: !(lim != null && net >= 0),
          )));
          break;
        }
        print(UploadBudget.describe());
        print('  ${UploadBudget.todayText()}');
        if (!UploadBudget.hasLimit) {
          print('  （未設 PA_UPLOAD_BUDGET_MB → 不限）');
        }
      }
      break;

    case 'lyrics':
      // --help 攔截在任何副作用之前（不建目錄、不下載）。
      if (wantsCommandHelp(args)) {
        printUsage('lyrics');
        return;
      }
      if (args.length < 2 || args[1] != 'download') {
        print('Usage: dart cli_main.dart lyrics download [--limit N]');
        return;
      }
      final limit = _getFlag(args, '--limit');
      print('批次下載全庫歌詞（LRCLib）→ 存 .lrc 到 lyrics/ 資料夾');
      if (limit > 0) print('限制: $limit 首');
      final lyricsDir = Directory('${cfg.basePath}${Platform.pathSeparator}${cfg.lyricsFolderName}');
      if (!lyricsDir.existsSync()) lyricsDir.createSync(recursive: true);

      final libDir = Directory(cfg.libraryPath);
      if (!libDir.existsSync()) {
        print('庫路徑不存在: ${cfg.libraryPath}');
        return;
      }

      final files = <File>[];
      await for (final e in libDir.list(recursive: true, followLinks: false)) {
        if (e is File && (e.path.toLowerCase().endsWith('.mp3') || e.path.toLowerCase().endsWith('.flac') || e.path.toLowerCase().endsWith('.m4a'))) {
          // Fix encoding: Windows file system uses Big5/CP950, decode to UTF-8
          files.add(File(_decodeFilePath(e.path)));
        }
      }

      if (files.isEmpty) {
        print('庫中無音樂檔');
        return;
      }

      print('全庫 ${files.length} 首音樂檔。開始下載歌詞…');
      if (limit > 0) print('限制: $limit 首');

      int success = 0, skipped = 0, failed = 0;
      for (int i = 0; i < files.length; i++) {
        if (limit > 0 && i >= limit) break;

        final file = files[i];
        final stem = file.uri.pathSegments.last.replaceAll(RegExp(r'\\.\\w+$'), '');
        final lrcPath = '${lyricsDir.path}${Platform.pathSeparator}$stem.lrc'; 

        if (File(lrcPath).existsSync()) {
          skipped++;
          continue;
        }

        String artist = '', track = '', album = '';
        final parts = stem.split(' - ');
        if (parts.length >= 2) {
          artist = parts[0].trim();
          track = parts[1].trim();
        } else {
          artist = stem;
          track = '';
        }

        try {
          final result = await LyricsService.instance.fetch(
            artist, track,
            album: album.isNotEmpty ? album : null,
          ).timeout(const Duration(seconds: 15)); 

          if (result != null && result.hasSynced) {
            await File(lrcPath).writeAsString(result.syncedLyrics!, flush: true);
            success++;
          } else if (result != null && result.hasPlain) {
            await File(lrcPath).writeAsString(result.plainLyrics!, flush: true);
            success++;
          } else {
            failed++;
          }
        } catch (e) {
          failed++;
        }

        await Future.delayed(const Duration(milliseconds: 200));
      }

      print('完成：成功 $success，跳過 $skipped，失敗 $failed');
      print('歌詞存放: ${lyricsDir.path}');
      break;

    case 'metadata':
      // --help 攔截在任何副作用之前（不重寫 ID3）。
      if (wantsCommandHelp(args)) {
        printUsage('metadata');
        return;
      }
      if (args.length < 2) {
        print('Usage: dart cli_main.dart metadata '
            '<enrich|artists|years|spotify>');
        print('  enrich    從 spotify_cache + cover_cache 補 album/date/'
            'title/artist 到 ID3');
        print('            （album/date 的來源是 artwork backfill 寫的快取，'
            '所以正常流程是 backfill → enrich，不要同時跑）');
        print('  artists   ID3 英文歌手名轉中文（ArtistNames 對照表內）');
        print('  years     用 Spotify getTrack 補年份（需登入，每首一次請求，'
            '慢；--limit N 可先試跑）');
        print('  spotify   全庫以 Spotify 為準重寫 title/artist/album/year');
        print('            （--all 全庫重寫、預設只修有問題的：'
            'album 空/等於曲名/無年份；--limit N 試跑）');
        return;
      }
      if (args[1] == 'spotify') {
        final all = args.contains('--all');
        var lim = 0;
        final li = args.indexOf('--limit');
        if (li > 0 && li + 1 < args.length) {
          lim = int.tryParse(args[li + 1]) ?? 0;
        }
        await MetadataEnricher(
          log: print,
          libraryPath: cfg.musicPath,
        ).correctFromSpotify(
          onlyProblems: !all,
          limit: lim,
          onProgress: (done, total, file) {
            if (done % 50 == 0 || done == total) {
              print('  [$done/$total] $file');
            }
          },
        );
        break;
      }
      if (args[1] == 'artists') {
        print('artist 英文名 → 中文（只轉對照表有的，日韓歐美不動）...');
        await MetadataEnricher(
          log: print,
          libraryPath: cfg.musicPath,
        ).localizeArtists(
          onProgress: (done, total) {
            if (done % 100 == 0 || done == total) {
              print('  [$done/$total]');
            }
          },
        );
        break;
      }
      if (args[1] == 'years') {
        // Spotify 只有 getTrack 查詢會回 albumOfTrack.date；searchTracks 不回。
        var lim = 0;
        final li = args.indexOf('--limit');
        if (li > 0 && li + 1 < args.length) {
          lim = int.tryParse(args[li + 1]) ?? 0;
        }
        await MetadataEnricher(
          log: print,
          libraryPath: cfg.musicPath,
        ).fillYearsFromSpotify(
          limit: lim,
          onProgress: (done, total, file) {
            if (done % 50 == 0 || done == total) {
              print('  [$done/$total] $file');
            }
          },
        );
        break;
      }
      if (args[1] != 'enrich' && args[1] != 'tags') {
        print('Usage: dart cli_main.dart metadata <enrich|artists|years>');
        return;
      }
      print('補 metadata（只讀本地 spotify_cache + cover_cache）...');
      await MetadataEnricher(
        log: print,
        libraryPath: cfg.musicPath,
      ).enrichAll(
        onProgress: (done, total) {
          if (done % 50 == 0 || done == total) print('  [$done/$total]');
        },
      );
      break;

    case 'favorite':
      // --help 攔截在任何副作用之前。
      if (wantsCommandHelp(args)) {
        printUsage('favorite');
        return;
      }
      await _favoriteCmd(args.sublist(1), cfg);
      break;

    default:
      stderr.writeln('未知命令: $cmd');
      print('可用命令: pipeline, podcast, status, favorite, play, organize, artwork, metadata');
      exit(1);
  }
}

/// CLI 播放：本機庫優先，找不到走本地串流端點（邊下邊播）。
/// 無 GUI／不碰 SmtcService（那需要 Flutter engine）；Ctrl+C 即停。
Future<void> _playCmd(String query) async {
  if (query.isEmpty) {
    print('Usage: playlist-admin play <歌曲名或關鍵字>');
    return;
  }
  final cfg = ConfigService.instance.config;

  // 本機音樂庫比對（stem 全等或互含）。
  String? local;
  try {
    final dir = Directory(cfg.musicPath);
    if (dir.existsSync()) {
      final lower = query.toLowerCase();
      for (final f in dir.listSync(recursive: true)) {
        if (f is! File || !f.path.toLowerCase().endsWith('.mp3')) continue;
        final stem = f.uri.pathSegments.last
            .replaceAll(RegExp(r'\.\w+$'), '')
            .toLowerCase();
        if (stem == lower || stem.contains(lower) || lower.contains(stem)) {
          local = f.path;
          break;
        }
      }
    }
  } catch (_) {}

  MediaKit.ensureInitialized();
  final player = Player();
  player.setVolume(70); // media_kit 0~100
  // mpv 內部 log 直通 CLI：定位「Failed to open」的真正理由。
  player.stream.log.listen((l) {
    if (l.prefix == 'cplayer' && l.text.contains('Exiting')) return;
    print('[mpvlog] ${l.prefix}: ${l.text}');
  });
  try {
    if (local != null) {
      print('播放（本機）: ${local.split(Platform.pathSeparator).last}');
      await player.open(Media(Uri.file(local).toString()));
    } else {
      await StreamServer.instance.start();
      final url =
          '${StreamServer.instance.baseUrl}/stream/${Uri.encodeComponent(query)}';
      print('播放（串流）: $query');
      await player.open(Media(url));
    }
    player.stream.error.listen((e) => print('[mpv] $e'));
    final dur = await player.stream.duration.first
        .timeout(const Duration(seconds: 20))
        .catchError((_) => Duration.zero);
    if (dur > Duration.zero) {
      print('時長: ${dur.inMinutes}:${(dur.inSeconds % 60).toString().padLeft(2, '0')}');
    }
    print('（播完自動結束 / Ctrl+C 隨時中止）');
    // 等單曲播完；開檔失敗(mpv error)→ 有回報地結束，不吊著等 completed。
    await Future.any([
      player.stream.completed.first,
      player.stream.error.first.then((e) => throw Exception('播放失敗: $e')),
    ]).timeout(const Duration(hours: 2));
    print('播放結束');
  } finally {
    try { await player.dispose(); } catch (_) {}
    try { await StreamServer.instance.stop(); } catch (_) {}
  }
}

Future<void> _favoriteCmd(List<String> args, AppConfig cfg) async {
  if (args.isEmpty || args[0] == 'list') {
    final favs = await FavoritesService.load();
    if (favs.isEmpty) {
      print('我的最愛 (Favorites): (空)');
      return;
    }
    print('我的最愛 (Favorites): ${favs.length} 首');
    final sorted = favs.toList()..sort();
    for (final f in sorted) {
      final name = File(f).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');
      print('  ★ $name');
    }
    return;
  }

  final action = args[0];
  if (args.length < 2) {
    print('Usage: dart cli_main.dart favorite toggle <song>');
    return;
  }
  final song = await _resolveSong(cfg, args[1]);
  if (song == null) {
    print('找不到歌曲: ${args[1]}');
    return;
  }
  if (action == 'toggle') {
    final nowFav = await FavoritesService.toggle(song);
    print('${nowFav ? '★ 已加入' : '☆ 已移除'}我的最愛: ${File(song).uri.pathSegments.last}');
  } else if (action == 'add') {
    final favs = await FavoritesService.load();
    final key = FavoritesService.normalize(File(song).absolute.path);
    if (!favs.contains(key)) await FavoritesService.toggle(song);
    print('★ 已加入我的最愛: ${File(song).uri.pathSegments.last}');
  } else if (action == 'remove') {
    final favs = await FavoritesService.load();
    final key = FavoritesService.normalize(File(song).absolute.path);
    if (favs.contains(key)) await FavoritesService.toggle(song);
    print('☆ 已移除我的最愛: ${File(song).uri.pathSegments.last}');
  } else {
    print('未知操作: $action');
  }
}

Future<String?> _resolveSong(AppConfig cfg, String query) async {
  final q = query.trim();
  final direct = File(q);
  if (direct.existsSync()) return direct.absolute.path;
  if (File('$q.mp3').existsSync()) return File('$q.mp3').absolute.path;
  final lib = cfg.libraryPath;
  // 庫路徑不存在時 list() 直接拋 FileSystemException：先檢查。
  if (lib.isEmpty || !await Directory(lib).exists()) return null;
  final lower = q.toLowerCase();
  await for (final e in Directory(lib).list(recursive: true, followLinks: false)) {
    if (e is File) {
      final low = e.path.toLowerCase();
      if (!(low.endsWith('.mp3') || low.endsWith('.m4a') || low.endsWith('.flac'))) continue;
      final stem = File(e.path).uri.pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');
      if (stem.toLowerCase() == lower || File(e.path).uri.pathSegments.last.toLowerCase() == lower) {
        return e.path;
      }
    }
  }
  return null;
}

void main(List<String> args) async {
  try {
    await runCli(args);
    exit(0);
  } catch (e) {
    print('CLI fail: $e');
    exit(1);
  }
}

int _getFlag(List<String> args, String flag) {
  final idx = args.indexOf(flag);
  if (idx >= 0 && idx + 1 < args.length) {
    return int.tryParse(args[idx + 1]) ?? 0;
  }
  return 0;
}
